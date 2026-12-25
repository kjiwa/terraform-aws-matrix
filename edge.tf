locals {
  origin_id     = var.name
  web_origin_id = "${var.name}-web"

  # The homeserver's own paths. /_synapse/ is deliberately absent: tuwunel
  # serves its admin and shared-secret APIs there, and they must stay off the
  # internet, so a request for it falls through to the web bucket and 403s.
  homeserver_paths = ["/_matrix/*", "/_tuwunel/*", "/.well-known/matrix/*"]

  account_sheet_path = "/_tuwunel/oidc/account.css"

  caching_disabled = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
  all_viewer       = "216adef6-5c7f-47e4-b989-5492eafa07d3"
}

# CloudFront only accepts certificates issued in us-east-1. The caller
# publishes the validation records from the dns_records output.
resource "aws_acm_certificate" "this" {
  provider = aws.us_east_1

  domain_name       = var.host
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = {
    Name = "${var.name}-${var.host}"
  }
}

# Waits for the caller to publish the validation records.
resource "aws_acm_certificate_validation" "this" {
  provider = aws.us_east_1

  certificate_arn = aws_acm_certificate.this.arn
}

# The built Element Web, written by the delivery pipeline and read only by
# CloudFront through origin access control.
resource "aws_s3_bucket" "web" {
  bucket = "${var.name}-web-${data.aws_caller_identity.current.account_id}"

  tags = {
    Name = "${var.name}-web"
  }
}

resource "aws_s3_bucket_ownership_controls" "web" {
  bucket = aws_s3_bucket.web.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "web" {
  bucket = aws_s3_bucket.web.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "web" {
  bucket = aws_s3_bucket.web.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_cloudfront_origin_access_control" "web" {
  name                              = "${var.name}-web"
  description                       = "Element Web bucket of ${var.name}."
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_iam_policy_document" "web_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.web.arn, "${aws_s3_bucket.web.arn}/*"]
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

  statement {
    sid       = "AllowDistributionRead"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.web.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.this.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "web" {
  bucket = aws_s3_bucket.web.id
  policy = data.aws_iam_policy_document.web_bucket.json
}

# Only HSTS: tuwunel and Element set their own other headers, and a second set
# here would fight them. includeSubDomains binds every subdomain of the host,
# so each must serve HTTPS.
resource "aws_cloudfront_response_headers_policy" "this" {
  name    = "${var.name}-security-headers"
  comment = "HSTS for ${var.name} (${var.host})."

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 63072000
      include_subdomains         = true
      override                   = true
    }
  }
}

# The S3 REST endpoint does not serve index.html for directory paths, such as /
# and /mobile_guide/.
resource "aws_cloudfront_function" "index_rewrite" {
  name    = "${var.name}-index-rewrite"
  runtime = "cloudfront-js-2.0"
  comment = "Serve index.html for directory paths of ${var.host}."
  publish = true
  code    = file("${path.module}/functions/index-rewrite.js")

  # CloudFront refuses to delete a function a distribution still references.
  lifecycle {
    create_before_destroy = true
  }
}

data "aws_instances" "app" {
  filter {
    name   = "tag:aws:autoscaling:groupName"
    values = [aws_autoscaling_group.this.id]
  }

  instance_state_names = ["running"]
}

# CloudFront rejects a VPC origin that targets no real instance, and the
# group's id is unknown until it exists, so on the first apply the edge waits
# for it to launch one. The origin's domain_name must be the instance's private
# DNS name, which the repoint Lambda writes, so a plan matches the live
# distribution.
data "aws_instance" "app" {
  instance_id = try(data.aws_instances.app.ids[0], null)

  lifecycle {
    precondition {
      condition     = length(data.aws_instances.app.ids) > 0
      error_message = "Auto Scaling group ${var.name} has no running instance. Wait for the Auto Scaling group to launch an instance and apply again."
    }
  }
}

# The repoint Lambda rewrites only the VPC origin's domain name and VPC origin
# id, and round-trips every other origin, behavior and error response.
# Terraform owns all of it and reads those two values from the running instance
# and SSM, so a plan matches the live distribution.
resource "aws_cloudfront_distribution" "this" {
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  price_class     = "PriceClass_100"
  comment         = "${var.name} (${var.host})"

  aliases = [var.host]

  origin {
    origin_id = local.origin_id
    # Not used to route traffic: the vpc_origin_id does that over the private
    # connection.
    domain_name = data.aws_instance.app.private_dns

    # Matrix long-polls /sync for 30 s, so CloudFront's default 30 s read
    # timeout would answer 504. Both are the longest CloudFront's default quota
    # allows.
    vpc_origin_config {
      vpc_origin_id            = module.repoint.vpc_origin_ids["app"]
      origin_read_timeout      = 60
      origin_keepalive_timeout = 60
    }
  }

  origin {
    origin_id                = local.web_origin_id
    domain_name              = aws_s3_bucket.web.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.web.id
  }

  origin {
    origin_id                = module.error_pages.origin.id
    domain_name              = module.error_pages.origin.domain_name
    origin_access_control_id = module.error_pages.origin.origin_access_control_id
  }

  # Element's index.html, config.json and brand files change on deploy and are
  # not fingerprinted, so nothing is cached.
  default_cache_behavior {
    target_origin_id       = local.web_origin_id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id            = local.caching_disabled
    response_headers_policy_id = aws_cloudfront_response_headers_policy.this.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.index_rewrite.arn
    }
  }

  ordered_cache_behavior {
    path_pattern           = module.error_pages.path_pattern
    target_origin_id       = module.error_pages.origin.id
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true

    cache_policy_id            = local.caching_disabled
    response_headers_policy_id = aws_cloudfront_response_headers_policy.this.id
  }

  # The homeserver's account pages link this sheet, and the build writes the
  # brand's in its place; the homeserver's own has no theme and no dark mode.
  dynamic "ordered_cache_behavior" {
    for_each = var.theme_css == null ? [] : [local.account_sheet_path]
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = local.web_origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD"]
      cached_methods         = ["GET", "HEAD"]
      compress               = true

      cache_policy_id            = local.caching_disabled
      response_headers_policy_id = aws_cloudfront_response_headers_policy.this.id
    }
  }

  # AllViewer so the Authorization header, the Host and the query string reach
  # the homeserver untouched.
  dynamic "ordered_cache_behavior" {
    for_each = local.homeserver_paths
    content {
      path_pattern           = ordered_cache_behavior.value
      target_origin_id       = local.origin_id
      viewer_protocol_policy = "redirect-to-https"
      allowed_methods        = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods         = ["GET", "HEAD"]
      compress               = false

      cache_policy_id            = local.caching_disabled
      origin_request_policy_id   = local.all_viewer
      response_headers_policy_id = aws_cloudfront_response_headers_policy.this.id
    }
  }

  dynamic "custom_error_response" {
    for_each = module.error_pages.custom_error_responses
    content {
      error_code            = custom_error_response.value.error_code
      response_code         = custom_error_response.value.response_code
      response_page_path    = custom_error_response.value.response_page_path
      error_caching_min_ttl = custom_error_response.value.error_caching_min_ttl
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.this.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  tags = {
    Name = var.name
  }
}

module "error_pages" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/error-pages?ref=6b23abfdbdf410ff8f61351375926a6a440e0868" # v0.15.0

  name             = var.name
  distribution_arn = aws_cloudfront_distribution.this.arn
  title            = var.title
  # The pages need --focus, which theme_css may leave out and may replace.
  theme_css = var.theme_css == null ? null : "${var.theme_css}\n:where(:root) { --focus: var(--accent); }\n"
  suite     = var.suite == null ? null : { name = var.suite.name, url = var.suite.url }
  suite_css = var.suite == null ? null : var.suite_css
  icon_svg  = var.icon_svg
  fonts     = var.fonts
}

# Keeps the distribution's VPC origin pointed at the running instance.
module "repoint" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/vpc-origin-repoint?ref=6b23abfdbdf410ff8f61351375926a6a440e0868" # v0.15.0

  name             = var.name
  region           = data.aws_region.current.region
  asg_name         = aws_autoscaling_group.this.id
  distribution_id  = aws_cloudfront_distribution.this.id
  distribution_arn = aws_cloudfront_distribution.this.arn

  roles = {
    app = {
      origin_id = local.origin_id
      http_port = local.app_port
      primary   = true
    }
  }
}
