# The recorder (probe, alarm topic, episodes and Spot logs) lives in the
# status-page modules. The topic it creates is the one alarm topic: the
# converge, the AMI updater and the backup alerts notify it. The probe requests
# https://<host>/, which the web bucket answers.
module "availability" {
  source = "git::https://github.com/kjiwa/terraform-aws-status-page.git//modules/availability?ref=7ae32b62eeb3896169348570a73b2c4d2bebd6a2" # v0.18.0

  name_prefix      = var.name
  metric_namespace = var.name
  primary_domain   = var.host
  asg_name         = aws_autoscaling_group.this.name
  alert_email      = var.alarm_email
  active           = true

  # There is no status page or dashboard to read LatencyMs.
  latency_metric_enabled = false

  alarm_publishers = concat(module.ami_updater.alarm_names, module.host_alarms.alarm_names)
}

# The instance publishes no disk metrics, so only the backup-failure rule and
# the saved queries apply.
module "host_alarms" {
  source = "git::https://github.com/kjiwa/terraform-aws-status-page.git//modules/host-alarms?ref=7ae32b62eeb3896169348570a73b2c4d2bebd6a2" # v0.18.0

  name_prefix      = var.name
  metric_namespace = var.name
  alarm_topic_arn  = module.availability.sns_topic_arn
  backup_enabled   = var.backup.mode != "disabled"

  episodes_log_group_name           = module.availability.episodes_log_group_name
  spot_interruptions_log_group_name = module.availability.spot_interruptions_log_group_name

  host_metrics_enabled = false
}
