mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_instances" {
    defaults = { ids = ["i-0123456789abcdef0"] }
  }
  mock_data "aws_instance" {
    defaults = { private_dns = "ip-10-0-1-23.ca-central-1.compute.internal" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_region" {
    defaults = { region = "ca-central-1", name = "ca-central-1" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["ca-central-1a", "ca-central-1b"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0", insecure_value = "ami-0123456789abcdef0" }
  }
}

mock_provider "aws" {
  alias = "us_east_1"
}

override_resource {
  target          = aws_acm_certificate_validation.this
  override_during = plan
  values = {
    certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/11111111-aaaa-bbbb-cccc-dddddddddddd"
  }
}

override_resource {
  target          = aws_acm_certificate.this
  override_during = plan
  values = {
    arn = "arn:aws:acm:us-east-1:123456789012:certificate/11111111-aaaa-bbbb-cccc-dddddddddddd"
    domain_validation_options = [{
      domain_name           = "chat.example.com"
      resource_record_name  = "_abc.chat.example.com."
      resource_record_type  = "CNAME"
      resource_record_value = "_def.acm-validations.aws."
    }]
  }
}

override_resource {
  target          = aws_cloudfront_distribution.this
  override_during = plan
  values          = { domain_name = "d111111abcdef8.cloudfront.net" }
}

override_resource {
  target          = aws_cloudfront_response_headers_policy.this
  override_during = plan
  values          = { id = "rhp-0123456789" }
}

override_module {
  target = module.repoint
  outputs = {
    vpc_origin_ids = { app = "vo_0123456789abcdef" }
  }
}

override_module {
  target = module.error_pages
  outputs = {
    origin = {
      id                       = "matrix-error-pages"
      domain_name              = "matrix-error-pages.s3.ca-central-1.amazonaws.com"
      origin_access_control_id = "E2EXAMPLE"
    }
    path_pattern = "/_errors/*"
    custom_error_responses = [
      { error_code = 502, response_code = 502, response_page_path = "/_errors/502.html", error_caching_min_ttl = 10 },
    ]
  }
}

override_module {
  target = module.data_volume
  outputs = {
    volume_id          = "vol-0123456789abcdef0"
    volume_arn         = "arn:aws:ec2:ca-central-1:123456789012:volume/vol-0123456789abcdef0"
    volume_kms_key_arn = "arn:aws:kms:ca-central-1:123456789012:key/22222222-aaaa-bbbb-cccc-dddddddddddd"
  }
}

override_module {
  target = module.availability
  outputs = {
    sns_topic_arn                     = "arn:aws:sns:ca-central-1:123456789012:matrix-alerts"
    episodes_log_group_name           = "/matrix/episodes"
    spot_interruptions_log_group_name = "/matrix/spot-interruptions"
  }
}

variables {
  host = "chat.example.com"
  oidc = {
    issuer       = "https://cognito-idp.ca-central-1.amazonaws.com/ca-central-1_example"
    client_id    = "exampleclientid"
    user_pool_id = "ca-central-1_example"
  }
  alarm_email = "alerts@example.com"
}

run "defaults_plan" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = output.url == "https://chat.example.com/"
    error_message = "The url output is the host over https."
  }
  assert {
    condition     = aws_autoscaling_group.this.mixed_instances_policy[0].instances_distribution[0].on_demand_percentage_above_base_capacity == 0
    error_message = "The one instance runs on Spot."
  }
}

# ---- variable rejections ----

run "rejects_name_with_uppercase" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    name = "Matrix"
  }
  expect_failures = [var.name]
}

run "rejects_host_that_is_not_a_hostname" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    host = "https://chat.example.com"
  }
  expect_failures = [var.host]
}

run "rejects_issuer_without_https" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    oidc = {
      issuer       = "http://idp.example.com"
      client_id    = "exampleclientid"
      user_pool_id = "ca-central-1_example"
    }
  }
  expect_failures = [var.oidc]
}

run "rejects_user_pool_id_without_region" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    oidc = {
      issuer       = "https://idp.example.com"
      client_id    = "exampleclientid"
      user_pool_id = "example"
    }
  }
  expect_failures = [var.oidc]
}

run "rejects_alarm_email_that_is_not_an_address" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    alarm_email = "alerts"
  }
  expect_failures = [var.alarm_email]
}

run "rejects_title_with_markup" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    title = "<b>Chat</b>"
  }
  expect_failures = [var.title]
}

run "rejects_cross_account_backup_without_account_id" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    backup = { mode = "cross_account" }
  }
  expect_failures = [var.backup]
}

run "rejects_suite_without_theme_css" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    suite     = { name = "Acme", url = "https://acme.example.com/" }
    suite_css = "/* suite-kit 1 */\n:root { --nav-current: #e0e8f0; }\n"
  }
  expect_failures = [var.suite]
}

run "rejects_suite_without_suite_css" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    suite     = { name = "Acme", url = "https://acme.example.com/" }
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; --on-accent: #ffffff; }"
  }
  expect_failures = [var.suite_css]
}

run "rejects_suite_css_without_the_version_line" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    suite_css = ":root { --nav-current: #e0e8f0; }\n"
  }
  expect_failures = [var.suite_css]
}

run "rejects_theme_css_missing_a_token" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; }"
  }
  expect_failures = [var.theme_css]
}

run "rejects_font_weight_off_the_scale" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    fonts = [{ family = "Fixture Sans", weight = 450, woff2_base64 = "AAAA" }]
  }
  expect_failures = [var.fonts]
}

run "rejects_icon_svg_with_a_script" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    icon_svg = "<svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>"
  }
  expect_failures = [var.icon_svg]
}

# ---- edge ----

run "synapse_admin_paths_have_no_behavior" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = length([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern if strcontains(b.path_pattern, "_synapse")]) == 0
    error_message = "/_synapse/* carries tuwunel's admin and shared-secret APIs, so no behavior may route it to the instance."
  }
}

run "account_sheet_is_served_from_the_web_bucket_ahead_of_the_homeserver_paths" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }
  variables {
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; --on-accent: #ffffff; }"
  }

  assert {
    condition = (
      one([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.target_origin_id if b.path_pattern == "/_tuwunel/oidc/account.css"]) == "matrix-web"
      && toset(one([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.allowed_methods if b.path_pattern == "/_tuwunel/oidc/account.css"])) == toset(["GET", "HEAD"])
    )
    error_message = "With a theme, the homeserver's account stylesheet is read from the web bucket, where the build writes the brand's."
  }
  assert {
    condition = (
      index([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern], "/_tuwunel/oidc/account.css")
      < index([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern], "/_tuwunel/*")
    )
    error_message = "The account stylesheet's behavior comes before /_tuwunel/*, which would otherwise take it."
  }
}

run "no_account_sheet_behavior_without_a_theme" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = length([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern if b.path_pattern == "/_tuwunel/oidc/account.css"]) == 0
    error_message = "Without a theme the build writes no stylesheet, so the homeserver's own is served."
  }
}

run "homeserver_paths_go_to_the_vpc_origin_and_the_rest_to_the_web_bucket" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = (
      toset([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : b.path_pattern if b.target_origin_id == "matrix"])
      == toset(["/_matrix/*", "/_tuwunel/*", "/.well-known/matrix/*"])
    )
    error_message = "Exactly the three homeserver paths route to the VPC origin."
  }
  assert {
    condition = alltrue([
      for b in aws_cloudfront_distribution.this.ordered_cache_behavior :
      toset(b.allowed_methods) == toset(["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"])
      && b.viewer_protocol_policy == "redirect-to-https"
      && b.cache_policy_id == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      && b.origin_request_policy_id == "216adef6-5c7f-47e4-b989-5492eafa07d3"
      if b.target_origin_id == "matrix"
    ])
    error_message = "The homeserver behaviors allow every method, redirect to https, cache nothing and forward the viewer's request."
  }
  assert {
    condition     = aws_cloudfront_distribution.this.default_cache_behavior[0].target_origin_id == "matrix-web"
    error_message = "The default behavior serves Element from the web bucket."
  }
  assert {
    condition = (
      toset(aws_cloudfront_distribution.this.default_cache_behavior[0].allowed_methods) == toset(["GET", "HEAD", "OPTIONS"])
      && aws_cloudfront_distribution.this.default_cache_behavior[0].cache_policy_id == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"
      && aws_cloudfront_distribution.this.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    )
    error_message = "The web behavior is read-only, uncached and https-only, because Element's files are not fingerprinted."
  }
  assert {
    condition = (
      [for f in aws_cloudfront_distribution.this.default_cache_behavior[0].function_association : f.event_type] == ["viewer-request"]
      && alltrue([for b in aws_cloudfront_distribution.this.ordered_cache_behavior : length(b.function_association) == 0])
    )
    error_message = "Only the web behavior rewrites directory paths to their index.html."
  }
  assert {
    condition = alltrue([
      for b in concat(aws_cloudfront_distribution.this.ordered_cache_behavior, aws_cloudfront_distribution.this.default_cache_behavior) :
      b.response_headers_policy_id == "rhp-0123456789"
    ])
    error_message = "Every behavior carries the HSTS response headers policy."
  }
  assert {
    condition     = aws_cloudfront_distribution.this.aliases == toset(["chat.example.com"]) && aws_cloudfront_distribution.this.price_class == "PriceClass_100" && aws_cloudfront_distribution.this.http_version == "http2and3"
    error_message = "One distribution answers for the host alone."
  }
}

run "the_vpc_origin_waits_out_a_long_poll" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = alltrue([
      for o in aws_cloudfront_distribution.this.origin :
      o.vpc_origin_config[0].origin_read_timeout == 60 && o.vpc_origin_config[0].origin_keepalive_timeout == 60
      if o.origin_id == "matrix"
    ])
    error_message = "Matrix long-polls /sync for 30 s, so the VPC origin's read timeout must exceed CloudFront's 30 s default."
  }
}

run "dns_records_hold_the_certificate_validation_and_the_host_cname" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = toset(output.dns_records) == toset([
      { name = "_abc.chat.example.com", type = "CNAME", content = "_def.acm-validations.aws" },
      { name = "chat.example.com", type = "CNAME", content = "d111111abcdef8.cloudfront.net" },
    ])
    error_message = "The records are the certificate validation record and a CNAME from the host to the distribution."
  }
}

# ---- instance ----

run "the_instance_may_use_cognito_on_exactly_the_one_pool" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = (
      length([for s in data.aws_iam_policy_document.instance.statement : s if s.sid == "Cognito"]) == 1
      && [for s in data.aws_iam_policy_document.instance.statement : s if s.sid == "Cognito"][0].resources == toset(["arn:aws:cognito-idp:ca-central-1:123456789012:userpool/ca-central-1_example"])
      && [for s in data.aws_iam_policy_document.instance.statement : s if s.sid == "Cognito"][0].actions == toset(["cognito-idp:DescribeUserPoolClient", "cognito-idp:ListUsers", "cognito-idp:ListUsersInGroup"])
    )
    error_message = "The three Cognito actions apply to the one pool's ARN and nothing broader."
  }
  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.instance.statement :
      s.sid == "Cognito" || length([for a in s.actions : a if startswith(a, "cognito-idp:")]) == 0
    ])
    error_message = "No other statement grants Cognito."
  }
}

run "the_instance_is_told_who_it_serves" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = alltrue([
      for line in [
        "REGION='$REGION'",
        "BUCKET='$CONFIG_BUCKET'",
        "USER_POOL_ID='$USER_POOL_ID'",
        "CLIENT_ID='$CLIENT_ID'",
        "ADMIN_GROUP='$ADMIN_GROUP'",
        "SERVER_NAME='$SERVER_NAME'",
        "ROOM_ALIAS='$ROOM_ALIAS'",
        "ROOM_NAME='$ROOM_NAME'",
        "SERVICE_NAME='$SERVICE_NAME'",
        "DATA_DIR='$DATA_DIR'",
        "APP_PORT='$APP_PORT'",
        "ALARM_TOPIC='$ALARM_TOPIC'",
      ] : strcontains(base64decode(aws_launch_template.this.user_data), line)
    ])
    error_message = "instance.env carries exactly the values the converge and reconcile scripts read."
  }
  assert {
    condition = (
      strcontains(base64decode(aws_launch_template.this.user_data), "readonly SERVER_NAME='chat.example.com'")
      && strcontains(base64decode(aws_launch_template.this.user_data), "readonly ADMIN_GROUP='admins'")
      && strcontains(base64decode(aws_launch_template.this.user_data), "readonly ROOM_NAME='Everyone'")
      && strcontains(base64decode(aws_launch_template.this.user_data), "readonly SERVICE_NAME='Chat'")
      && strcontains(base64decode(aws_launch_template.this.user_data), "readonly DATA_DIR='/var/lib/tuwunel'")
    )
    error_message = "The rendered boot script names the host, the admin group, the room and the data directory."
  }
}

run "the_service_account_is_named_after_the_title" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    title = "Team chat"
  }

  assert {
    condition     = local.room_name == "Everyone" && local.service_name == "Team chat" && strcontains(base64decode(aws_launch_template.this.user_data), "readonly SERVICE_NAME='Team chat'")
    error_message = "The default room is always Everyone; without a suite the service account is named after the title."
  }
}

run "the_service_account_is_named_after_the_suite" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    title     = "Team chat"
    suite     = { name = "Acme", url = "https://acme.example.com/" }
    suite_css = "/* suite-kit 1 */\n:root { --nav-current: #e0e8f0; }\n"
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; --on-accent: #ffffff; }"
  }

  assert {
    condition     = local.service_name == "Acme" && strcontains(base64decode(aws_launch_template.this.user_data), "readonly SERVICE_NAME='Acme'")
    error_message = "With a suite the service account is named after the suite."
  }
}

run "the_user_data_hash_ignores_the_theme_and_the_releases" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    suite     = { name = "Acme", url = "https://acme.example.com/", apps = [{ name = "Chat", url = "https://chat.example.com/" }] }
    fonts     = [{ family = "Fixture Sans", weight = 400, woff2_base64 = "AAAA" }]
    icon_svg  = "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
    suite_css = "/* suite-kit 1 */\n:root { --nav-current: #e0e8f0; }\n"
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; --on-accent: #ffffff; }"
  }

  assert {
    condition     = strcontains(base64decode(aws_launch_template.this.user_data), "# ${local.config_hash}\n")
    error_message = "The boot script carries the config hash, so a change to it replaces the instance."
  }
  assert {
    condition     = alltrue([for key in keys(local.config_objects) : key == "tuwunel.toml" || startswith(key, "instance/")])
    error_message = "The hashed objects are the instance files and tuwunel.toml, none of the Element objects."
  }
  assert {
    condition     = local.config_hash == sha256(jsonencode({ for key, content in local.config_objects : key => md5(base64encode(content)) }))
    error_message = "The hash is a function of the instance files and tuwunel.toml alone, so a theme, font, icon or suite change reaches Element through the delivery pipeline and does not replace the instance."
  }
}

run "the_user_data_hash_follows_tuwunel_toml" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    oidc = {
      issuer       = "https://cognito-idp.ca-central-1.amazonaws.com/ca-central-1_example"
      client_id    = "otherclientid"
      user_pool_id = "ca-central-1_example"
    }
  }

  assert {
    condition     = strcontains(local.config_objects["tuwunel.toml"], "otherclientid")
    error_message = "tuwunel.toml is one of the hashed objects and carries the client id."
  }
  assert {
    condition     = local.config_hash == sha256(jsonencode({ for key, content in local.config_objects : key => md5(base64encode(content)) }))
    error_message = "A change to tuwunel.toml changes the hash, which replaces the instance."
  }
}

# ---- rendered configuration ----

run "tuwunel_toml_is_closed_to_the_world_and_signs_in_by_username" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = strcontains(local.tuwunel_toml, "server_name = \"chat.example.com\"")
    error_message = "The server name is the host."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "[global.federation]\nenable = false")
    error_message = "Federation is off."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "with_password = false")
    error_message = "Password login is off, so the identity provider is the only way in."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "userid_claims = [\"username\"]") && strcontains(local.tuwunel_toml, "unique_id_fallbacks = false")
    error_message = "A Matrix id derives from the username claim alone, with no fallback."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "grant_admin_to_first_user = false")
    error_message = "The first person to sign in is not an admin."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "registration_allowed_redirect_hosts = [\"chat.example.com\", \"io.element.android\"]")
    error_message = "Sign-in may return to the host and to Element X."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "auto_join_rooms = [\"#everyone:chat.example.com\"]")
    error_message = "Everyone joins the default room."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "displayname_suffix = \"\"")
    error_message = "New accounts keep their names as the identity provider gives them."
  }
  assert {
    condition     = strcontains(local.tuwunel_toml, "ip_lookup_strategy = 2")
    error_message = "The instance has no IPv4 route, so lookups prefer IPv6."
  }
  assert {
    condition     = !strcontains(local.tuwunel_toml, "client_secret = ") && !strcontains(local.tuwunel_toml, "shared_secret = ")
    error_message = "Secrets are files on the instance, never rendered into the delivery bucket."
  }
}

run "element_config_is_locked_to_this_homeserver" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition = (
      jsondecode(base64decode(local.element_objects["config.json"])).disable_custom_urls == true
      && jsondecode(base64decode(local.element_objects["config.json"])).default_server_config["m.homeserver"].base_url == "https://chat.example.com"
      && jsondecode(base64decode(local.element_objects["config.json"])).sso_redirect_options.immediate == true
    )
    error_message = "Element offers no other server, and signs in through the identity provider at once."
  }
}

run "brand_marks_only_the_app_on_this_host_as_current" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  variables {
    suite = {
      name = "Acme"
      url  = "https://acme.example.com/"
      apps = [
        { name = "Chat", url = "https://chat.example.com/" },
        { name = "Docs", url = "https://docs.example.com/login/" },
        { name = "Mail", url = "https://chat.example.com.evil.example/" },
      ]
    }
    suite_css = "/* suite-kit 1 */\n:root { --nav-current: #e0e8f0; }\n"
    theme_css = ":root { --bg: #ffffff; --surface: #ffffff; --text: #111111; --muted: #444444; --border: #888888; --accent: #1f5f8b; --on-accent: #ffffff; }"
  }

  assert {
    condition = [
      for app in jsondecode(base64decode(local.element_objects["brand.json"])).suite.apps : app.name if app.current
    ] == ["Chat"]
    error_message = "Only the app served from this host is current."
  }
  assert {
    condition     = jsondecode(base64decode(local.element_objects["config.json"])).logout_redirect_url == "https://acme.example.com/#/sign-out"
    error_message = "Signing out of Chat returns to the portal's sign-out."
  }
  assert {
    condition     = jsondecode(base64decode(local.element_objects["brand.json"])).colors.dark["on-accent"] == "#ffffff"
    error_message = "Element's accent surfaces take the brand's on-accent colour."
  }
}

run "element_config_has_no_sign_out_redirect_without_a_suite" {
  command = plan
  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  assert {
    condition     = !contains(keys(jsondecode(base64decode(local.element_objects["config.json"]))), "logout_redirect_url")
    error_message = "Without a suite there is no portal to return to."
  }
}
