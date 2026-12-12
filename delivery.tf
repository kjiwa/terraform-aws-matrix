# Build-and-deliver pipeline. Writing desired/desired.zip starts a CodeBuild
# project through EventBridge. The build fetches the pinned releases, brands
# Element into the web bucket and publishes the tuwunel binary plus a pointer
# to S3. There is no deploy stage: the instance's converge timer polls the
# pointer and pulls the binary itself, so the IPv6-only instance needs no
# inbound path or agent.
#
# S3 key layout, one bucket for everything:
#   desired/desired.zip  Terraform-written build source.
#   config/<key>         Terraform-rendered instance files, tuwunel.toml, and
#                        the Element brand objects under config/element/.
#   artifacts/           Build output: tuwunel-<version>.gz and current.json,
#                        which the instance polls. Never expired, because the
#                        pointer may reference an old binary.
locals {
  # The build's own scripts travel in desired.zip, so changing one is a
  # change to the zip and starts a build.
  build_element = {
    for file in fileset("${path.module}/build/element", "*") :
    "build/element/${file}" => file("${path.module}/build/element/${file}")
  }

  # Only the instance's own files: a new release, a new theme or a new font
  # reaches the instance through the delivery pipeline and must not replace
  # it. Depending on the objects orders the replacement after their upload.
  config_hash = sha256(jsonencode({
    for key, object in aws_s3_object.config : key => object.source_hash
    if !startswith(key, "element/")
  }))
}

resource "aws_s3_bucket" "delivery" {
  bucket = "${var.name}-delivery-${data.aws_caller_identity.current.account_id}"

  tags = {
    Name = "${var.name}-delivery"
  }
}

resource "aws_s3_bucket_ownership_controls" "delivery" {
  bucket = aws_s3_bucket.delivery.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "delivery" {
  bucket = aws_s3_bucket.delivery.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "delivery" {
  bucket = aws_s3_bucket.delivery.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "delivery_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.delivery.arn, "${aws_s3_bucket.delivery.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "delivery" {
  bucket = aws_s3_bucket.delivery.id
  policy = data.aws_iam_policy_document.delivery_bucket.json
}

# Feeds the EventBridge rule below, which narrows this stream to the one key
# that starts a build.
resource "aws_s3_bucket_notification" "delivery" {
  bucket      = aws_s3_bucket.delivery.id
  eventbridge = true
}

resource "aws_s3_bucket_lifecycle_configuration" "delivery" {
  bucket = aws_s3_bucket.delivery.id

  rule {
    id     = "abort-incomplete-multipart-upload"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Zipped, not raw JSON: CodeBuild's S3 source expects an archive and extracts
# it to $CODEBUILD_SRC_DIR. element_objects_sha256 makes a change to the brand
# objects change the zip, since the build reads those objects from config/.
data "archive_file" "desired" {
  type        = "zip"
  output_path = "${path.module}/desired.zip"

  source {
    filename = "desired.json"
    content = jsonencode({
      releases               = local.releases
      element_objects_sha256 = sha256(jsonencode(local.element_objects))
    })
  }

  dynamic "source" {
    for_each = local.build_element
    content {
      filename = source.key
      content  = source.value
    }
  }
}

# Written only after the trigger exists, so the first apply starts the first
# build without a manual step, and after the config objects, which the build
# reads.
resource "aws_s3_object" "desired" {
  bucket       = aws_s3_bucket.delivery.id
  key          = "desired/desired.zip"
  source       = data.archive_file.desired.output_path
  etag         = data.archive_file.desired.output_md5
  content_type = "application/zip"

  depends_on = [aws_cloudwatch_event_target.build, aws_s3_bucket_notification.delivery, aws_s3_object.config]
}

# One object per delivery key. The etag lets a plan repair an object edited in
# the bucket; it needs the decoded bytes, which Terraform cannot read for a
# binary file, so source_hash covers those.
resource "aws_s3_object" "config" {
  for_each = local.delivery_objects

  bucket = aws_s3_bucket.delivery.id
  key    = "config/${each.key}"

  content_base64 = each.value
  etag           = try(md5(base64decode(each.value)), null)
  source_hash    = md5(each.value)
}

# EventBridge, not polling: S3 notifications are on for the whole bucket and
# this rule narrows them to the one object that carries the desired release.
resource "aws_cloudwatch_event_rule" "build" {
  name        = "${var.name}-build"
  description = "Starts a build when desired/desired.zip is written."

  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["Object Created"]
    detail = {
      bucket = { name = [aws_s3_bucket.delivery.bucket] }
      object = { key = ["desired/desired.zip"] }
    }
  })

  tags = {
    Name = "${var.name}-build"
  }
}

resource "aws_cloudwatch_event_target" "build" {
  rule      = aws_cloudwatch_event_rule.build.name
  target_id = "codebuild"
  arn       = aws_codebuild_project.build.arn
  role_arn  = aws_iam_role.events.arn
}

resource "aws_cloudwatch_log_group" "build" {
  name              = "/aws/codebuild/${var.name}-build"
  retention_in_days = 30

  tags = {
    Name = "${var.name}-build"
  }
}

resource "aws_codebuild_project" "build" {
  name         = "${var.name}-build"
  description  = "Delivers the pinned tuwunel binary and the branded Element Web build to S3."
  service_role = aws_iam_role.build.arn

  source {
    type      = "S3"
    location  = "${aws_s3_bucket.delivery.bucket}/desired/desired.zip"
    buildspec = file("${path.module}/build/buildspec.yml")
  }

  artifacts {
    type = "NO_ARTIFACTS"
  }

  # ARM, so the build matches the arm64 instance and the AMI's tools.
  environment {
    type            = "ARM_CONTAINER"
    compute_type    = "BUILD_GENERAL1_SMALL"
    image           = "aws/codebuild/amazonlinux-aarch64-standard:3.0"
    privileged_mode = false

    environment_variable {
      name  = "BUCKET"
      value = aws_s3_bucket.delivery.bucket
    }
    environment_variable {
      name  = "ARTIFACT_PREFIX"
      value = "artifacts"
    }
    environment_variable {
      name  = "WEB_BUCKET"
      value = aws_s3_bucket.web.bucket
    }
  }

  logs_config {
    cloudwatch_logs {
      status     = "ENABLED"
      group_name = aws_cloudwatch_log_group.build.name
    }
  }

  tags = {
    Name = "${var.name}-build"
  }
}

data "aws_iam_policy_document" "build_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "build" {
  name               = "${var.name}-build"
  assume_role_policy = data.aws_iam_policy_document.build_assume.json

  tags = {
    Name = "${var.name}-build"
  }
}

data "aws_iam_policy_document" "build" {
  statement {
    sid       = "GetDesiredState"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.delivery.arn}/desired/*"]
  }

  statement {
    sid       = "ReadBrandObjects"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.delivery.arn}/config/element/*"]
  }

  statement {
    sid       = "WriteArtifacts"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.delivery.arn}/artifacts/*"]
  }

  statement {
    sid       = "ListBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.delivery.arn]
  }

  statement {
    sid       = "SyncWebBucket"
    effect    = "Allow"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.web.arn}/*"]
  }

  statement {
    sid       = "ListWebBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.web.arn]
  }

  statement {
    sid       = "Logs"
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [aws_cloudwatch_log_group.build.arn, "${aws_cloudwatch_log_group.build.arn}:*"]
  }
}

# The instance installs config/ as root, so a build must not write the
# prefixes it trusts. The allow statements above already omit them; the deny
# keeps a later edit from granting them by accident.
data "aws_iam_policy_document" "build_denies" {
  statement {
    sid     = "DenyWriteTrustedPrefixes"
    effect  = "Deny"
    actions = ["s3:PutObject"]
    resources = [
      "${aws_s3_bucket.delivery.arn}/config/*",
      "${aws_s3_bucket.delivery.arn}/desired/*",
    ]
  }
}

resource "aws_iam_role_policy" "build" {
  name   = "${var.name}-build"
  role   = aws_iam_role.build.id
  policy = data.aws_iam_policy_document.build.json
}

resource "aws_iam_role_policy" "build_denies" {
  name   = "${var.name}-build-denies"
  role   = aws_iam_role.build.id
  policy = data.aws_iam_policy_document.build_denies.json
}

data "aws_iam_policy_document" "events_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "events" {
  name               = "${var.name}-events"
  assume_role_policy = data.aws_iam_policy_document.events_assume.json

  tags = {
    Name = "${var.name}-events"
  }
}

data "aws_iam_policy_document" "events" {
  statement {
    sid       = "StartBuild"
    effect    = "Allow"
    actions   = ["codebuild:StartBuild"]
    resources = [aws_codebuild_project.build.arn]
  }
}

resource "aws_iam_role_policy" "events" {
  name   = "${var.name}-events"
  role   = aws_iam_role.events.id
  policy = data.aws_iam_policy_document.events.json
}
