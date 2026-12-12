data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

locals {
  user_pool_arn = "arn:aws:cognito-idp:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:userpool/${var.oidc.user_pool_id}"
}

data "aws_iam_policy_document" "assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = var.name
  assume_role_policy = data.aws_iam_policy_document.assume_role.json

  tags = {
    Name = var.name
  }
}

data "aws_iam_policy_document" "instance" {
  statement {
    sid       = "EBSDescribe"
    effect    = "Allow"
    actions   = ["ec2:DescribeVolumes"]
    resources = ["*"]
  }

  # The volume is named by ARN, so it needs no tag condition. Its Project tag
  # is whatever the caller's default tags say, which need not be this name.
  statement {
    sid       = "EBSAttachDetachVolume"
    effect    = "Allow"
    actions   = ["ec2:AttachVolume", "ec2:DetachVolume"]
    resources = [module.data_volume.volume_arn]
  }

  # The instance side is constrained by tag.
  statement {
    sid       = "EBSAttachDetachInstance"
    effect    = "Allow"
    actions   = ["ec2:AttachVolume", "ec2:DetachVolume"]
    resources = ["arn:aws:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.name]
    }
  }

  # Read-only: the delivery pipeline is the only writer to this bucket.
  statement {
    sid     = "S3ConfigAndArtifacts"
    effect  = "Allow"
    actions = ["s3:GetObject"]
    resources = [
      "${aws_s3_bucket.delivery.arn}/config/*",
      "${aws_s3_bucket.delivery.arn}/artifacts/*",
    ]
  }

  statement {
    sid       = "S3ConfigBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.delivery.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["config/*", "artifacts/*"]
    }
  }

  # Only exists when the volume has a CMK. A re-keyed volume with no matching
  # grant fails to boot with CustomerKeyHasBeenRevoked.
  dynamic "statement" {
    for_each = module.data_volume.volume_kms_key_arn != null ? [1] : []
    content {
      sid    = "KMSDataVolume"
      effect = "Allow"
      actions = [
        "kms:Decrypt",
        "kms:DescribeKey",
        "kms:GenerateDataKeyWithoutPlaintext",
        "kms:ReEncryptFrom",
        "kms:ReEncryptTo",
      ]
      resources = [module.data_volume.volume_kms_key_arn]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["ec2.${data.aws_region.current.region}.amazonaws.com"]
      }
    }
  }

  # EC2 creates a grant on the key with this role's credentials to decrypt
  # the volume's data key for the attachment's life. Separate statement:
  # kms:ViaService and GrantIsForAWSResource cannot share one condition block.
  dynamic "statement" {
    for_each = module.data_volume.volume_kms_key_arn != null ? [1] : []
    content {
      sid       = "KMSDataVolumeCreateGrant"
      effect    = "Allow"
      actions   = ["kms:CreateGrant"]
      resources = [module.data_volume.volume_kms_key_arn]
      condition {
        test     = "Bool"
        variable = "kms:GrantIsForAWSResource"
        values   = ["true"]
      }
    }
  }

  # The converge reads the app client's secret, and the reconcile lists the
  # people and the admin group. All three are scoped to the one pool.
  statement {
    sid    = "Cognito"
    effect = "Allow"
    actions = [
      "cognito-idp:DescribeUserPoolClient",
      "cognito-idp:ListUsers",
      "cognito-idp:ListUsersInGroup",
    ]
    resources = [local.user_pool_arn]
  }

  statement {
    sid       = "Notify"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [module.availability.sns_topic_arn]
  }
}

resource "aws_iam_role_policy" "instance" {
  name   = var.name
  role   = aws_iam_role.instance.id
  policy = data.aws_iam_policy_document.instance.json
}

resource "aws_iam_instance_profile" "instance" {
  name = var.name
  role = aws_iam_role.instance.name
}
