# The data volume and its backups come straight from keel. The module has no
# wrapper because it would add nothing but a second copy of the variables.
module "data_volume" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/data-volume?ref=6b23abfdbdf410ff8f61351375926a6a440e0868" # v0.15.0

  name_prefix   = var.name
  az            = local.az
  size_gib      = local.data_volume_size_gib
  snapshot_id   = var.data_volume_snapshot_id
  backup        = merge(var.backup, { dest_vault_name = coalesce(var.backup.dest_vault_name, "${var.name}-backup") })
  backup_region = var.backup_region
}

locals {
  # Replaces the one instance in place: the data volume attaches to one
  # instance at a time, so a second cannot overlap it. Shared with the AMI
  # updater's forced refresh.
  refresh_preferences = {
    min_healthy_percentage = 0
    max_healthy_percentage = 100
  }
}

# Stock AL2023, not a baked image: patching is dnf-automatic (user_data) plus
# the keel ami-updater, which writes a launch template version for each new
# release. This seeds image_id when the template is created; the template then
# ignores image_id so that Terraform does not revert the updater's versions.
# insecure_value is the non-sensitive twin of value: an AMI ID is not a secret.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_launch_template" "this" {
  name_prefix   = "${var.name}-"
  image_id      = data.aws_ssm_parameter.al2023.insecure_value
  ebs_optimized = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.instance.arn
  }

  vpc_security_group_ids = [aws_security_group.app.id]

  # No key_name: the instance connect endpoint pushes ephemeral keys per
  # session.

  # AL2023's root device is /dev/xvda; the stock root volume is overridden
  # for gp3/encrypted/8GB.
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 8
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${path.module}/templates/user_data.sh.tftpl", {
    region          = data.aws_region.current.region
    ebs_volume_id   = module.data_volume.volume_id
    config_bucket   = aws_s3_bucket.delivery.bucket
    config_hash     = local.config_hash
    user_pool_id    = var.oidc.user_pool_id
    client_id       = var.oidc.client_id
    admin_group     = var.oidc.admin_group
    server_name     = local.server_name
    room_alias      = local.room_alias
    room_name       = local.room_name
    service_name    = local.service_name
    data_dir        = local.data_dir
    app_port        = local.app_port
    alarm_topic_arn = module.availability.sns_topic_arn
  }))

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  monitoring {
    enabled = false
  }

  # A burst beyond the baseline is throttled, not billed.
  credit_specification {
    cpu_credits = "standard"
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = var.name
      Project = var.name
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name = "${var.name}-root"
    }
  }

  lifecycle {
    create_before_destroy = true
    # The ami-updater owns the image: it writes a launch template version for
    # each new AMI.
    ignore_changes = [image_id]
  }
}

resource "aws_autoscaling_group" "this" {
  name = var.name

  # Never launch before the instance role's policy is current: Terraform
  # infers no ordering from the launch template to the policy, and a stale
  # AttachVolume grant wedges boot.
  depends_on = [aws_iam_role_policy.instance]

  min_size            = 1
  max_size            = 1
  desired_capacity    = 1
  vpc_zone_identifier = [aws_subnet.this.id]
  capacity_rebalance  = false

  mixed_instances_policy {
    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.this.id
        version            = aws_launch_template.this.latest_version
      }

      override {
        launch_template_specification {
          launch_template_id = aws_launch_template.this.id
          version            = aws_launch_template.this.latest_version
        }
        instance_requirements {
          memory_mib {
            min = 1024
            max = 2048
          }
          vcpu_count {
            min = 1
          }
          cpu_manufacturers     = ["amazon-web-services"]
          burstable_performance = "required"
        }
      }
    }

    instances_distribution {
      spot_allocation_strategy                 = "price-capacity-optimized"
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = 0
    }
  }

  tag {
    key                 = "Name"
    value               = var.name
    propagate_at_launch = true
  }

  # The instance's self-terminate permission is IAM-gated on
  # aws:ResourceTag/Project (iam.tf); this tag satisfies that condition.
  tag {
    key                 = "Project"
    value               = var.name
    propagate_at_launch = true
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = local.refresh_preferences.min_healthy_percentage
      max_healthy_percentage = local.refresh_preferences.max_healthy_percentage
    }
  }
}

module "ami_updater" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/ami-updater?ref=6b23abfdbdf410ff8f61351375926a6a440e0868" # v0.15.0

  name_prefix         = var.name
  asg_name            = aws_autoscaling_group.this.name
  launch_template_ids = { arm64 = aws_launch_template.this.id }
  instance_role_arns  = [aws_iam_role.instance.arn]
  alarm_topic_arn     = module.availability.sns_topic_arn

  # The group's own instance_refresh, so a forced refresh is the same in-place
  # replacement as any other.
  refresh_preferences = local.refresh_preferences
}
