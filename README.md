# terraform-aws-matrix

Terraform module for self-hosting a [Matrix](https://matrix.org/) chat server, [tuwunel](https://github.com/matrix-construct/tuwunel), and a branded [Element Web](https://github.com/element-hq/element-web) on one AWS Spot instance, with sign-in through an Amazon Cognito user pool.

## What it builds

- An IPv6-only VPC with no NAT gateway. The instance has no public address and no inbound path except CloudFront's VPC origin and an EC2 Instance Connect Endpoint for break-glass SSH.
- One instance in an Auto Scaling group of one, on Spot. Amazon Linux 2023 on Graviton, kept current by the keel `ami-updater`.
- A CloudFront distribution with one ACM certificate. `/_matrix/*`, `/_tuwunel/*` and `/.well-known/matrix/*` go to the instance; everything else is Element Web from a private S3 bucket, and with `theme_css` set the homeserver's account stylesheet, `/_tuwunel/oidc/account.css`, is read from that bucket too. `/_synapse/*` has no behavior, so the admin and registration APIs are not reachable from the internet. CloudFront adds HSTS (two years, `includeSubDomains`).
- keel's `vpc-origin-repoint` and `error-pages`: the VPC origin follows the replacement instance after every Spot reclaim, and a reclaim or restart shows a static page instead of a bare 504.
- An uptime probe and an alarm, from `terraform-aws-status-page`, and one SNS topic that emails `alarm_email`. The probe requests `https://<host>/`, which is Element Web from S3, so it does not notice tuwunel alone being down.
- An encrypted EBS data volume with an AWS Backup plan (keel `data-volume`). The homeserver's database lives there.
- A CodeBuild project that downloads tuwunel, builds the branded Element Web and publishes both to S3. The instance polls S3 and installs the release itself, so it needs no route to GitHub.

The module has no provider, backend or DNS zone. The caller passes both AWS providers and publishes `dns_records` wherever the domain's DNS lives.

## Security model

- Accounts exist only through single sign-on. Password login and open registration are off, federation is off, and Element Web is locked to this homeserver: no guests, no custom server, no integrations.
- Matrix handles are Cognito usernames: `@handle:<host>`. Rooms are end-to-end encrypted by default, so the server stores ciphertext for them, but it holds account data, room membership and metadata.
- Push notifications on mobile go through Element's push gateway at `matrix.org`, which sees that a device should wake, not message content.
- A service account, `matrix-service`, is an administrator that keeps the homeserver in step with Cognito. Its token lives on the data volume at mode 0600. Reserve the handle `matrix-service` in the user pool; a person who signs in with that handle fails closed.
- The OIDC client secret and the registration secret are not inputs and not in state. The instance reads the client secret from Cognito with `DescribeUserPoolClient`, and generates the registration secret once on the data volume.

## Usage

```hcl
module "matrix" {
  source = "git::https://github.com/kjiwa/terraform-aws-matrix.git?ref=<commit sha>" # vX.Y.Z

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  host        = "chat.example.com"
  oidc        = { issuer = "https://cognito-idp.<region>.amazonaws.com/<pool id>", client_id = "<app client id>", user_pool_id = "<pool id>" }
  alarm_email = "alerts@example.com"
}
```

See [examples/minimal](examples/minimal). The user pool needs a confidential app client whose callback URL is `https://<host>/_tuwunel/sso/callback/cognito`. The callback does not depend on the client ID, so Terraform can create the client first.

The server name is `host`. Changing it later abandons every account, because a Matrix ID carries it.

## Suite

`suite`, `suite_css`, `theme_css`, `fonts` and `icon_svg` make Element Web one app among several. `suite` requires `theme_css`: the kit reads its colours from the host's tokens. The bar is written to the suite kit's markup: the home link, and a switcher that names the current app and lists Home and the apps, as in Docs and Mail. Element's own account button is worn as the bar's avatar at the top right, with two initials, and its menu hangs from the bar as in the other apps, so settings sit where they do there; Element's settings button at the bottom left is hidden. Element's outlines take the brand's `--border`, and the tab icon is the brand's. Element's account menu has no sign-out entry; a sign-out through Element returns to the suite's. The bar's behaviour is one small script, `build/element/suite-bar.js`. The homeserver's own account and sign-in pages, which Element X and Element's device settings open to manage sessions, take the theme, the font and the card layout, with the session list as cards on a phone; they carry no bar, because the homeserver writes their HTML. The build writes their stylesheet, `build/element/account.css` wrapped in the kit and the theme, to the path the pages link, and the distribution serves it in place of the homeserver's.

Phones open Element Web like any other browser: `build/element/mobile-web.js` sets the flag that stops Element redirecting iOS and Android browsers to its own mobile guide, and the build fails when a release no longer reads that flag. A mobile browser gets no notifications while the tab is in the background; the Element X app does, through the push gateway above. The tab's home-screen name is `title`, and the web manifest does not offer Element's own apps.

Element hard-codes white text on its accent surfaces, such as the tiles on its home page. The build overrides each one it finds with the brand's `--on-accent`, and fails when a release has none to find.

`tests/chrome` builds Element Web the way CodeBuild does and signs in to a real tuwunel running this module's configuration in Docker. In Chromium, at four widths in both colour schemes, it asserts that the bar clears the app, the switcher and the account menu hang from the bar at the kit's offsets, the avatar shows two initials, Element's outlines are the brand's border, nothing overflows, targets are 44px, the home tiles read at 4.5:1 and the page uses the brand's font and accent. Against a second tuwunel with its own sign-in on, it signs in to the account pages and asserts, for the sign-in, session list, session, sign-out, profile and error pages, the theme's canvas and card, the font, no overflow, 44px targets, 4.5:1 text and every session field on screen. On an iPhone profile it asserts that Element's mobile guide is not served and that the home-screen name is `title`. Run it with `npm --prefix tests/chrome ci && sh tests/chrome/install.sh && node --test build/element/palette.test.mjs tests/chrome/chrome.test.mjs`. `tests/chrome/suite-kit.ref` pins the kit it fetches.

## First apply

The certificate and the distribution each wait on DNS records that exist only after the step before.

1. Apply `aws_acm_certificate.this`, then publish the validation records. A targeted apply does not write outputs, so read them with `aws acm describe-certificate --region us-east-1`.
2. Apply everything. The edge waits for the Auto Scaling group to launch an instance, because CloudFront rejects a VPC origin with no real target. If `aws codebuild list-builds-for-project --project-name <name>-build` is empty, start a build with `aws codebuild start-build`. The instance installs the release within five minutes of the build finishing.
3. Publish the host CNAME from `dns_records`, and confirm the alarm email subscription.

The instance creates `matrix-service` and the default room, `#everyone`, named "Everyone", on its first successful tick. Everyone who signs in joins the room. Every tick also sets the room's name and the service account's display name, which is the suite's name, so a renamed suite renames them. New accounts keep their names as Cognito gives them: tuwunel's default 💕 suffix is off.

tuwunel's admin room is not encrypted, and Element warns about it. Leave it: the homeserver reads admin commands only from plaintext messages, so encrypting the room would silence it.

## Cost

Spot prices read for ca-central-1 on 2026-12-06 in the volume's zone, 10 GiB data volume, backups local. The instance is the cheapest arm64 Graviton type with 1 to 2 GiB of memory:

| Size | Spot per hour | Instance per month | Total per month |
|---|---|---|---|
| `t4g.micro`, 1 GiB | $0.0027 | $1.97 | about $3.60 |
| `t4g.small`, 2 GiB | $0.0068 | $4.96 | about $6.60 |

Either size adds the same $1.64: root volume $0.70, data volume $0.88, backup snapshots under $0.10 at this scale. CloudFront, CodeBuild, Lambda, S3 and SNS stay inside free tiers at this scale, apart from CodeBuild minutes during a build. A public IPv4 address is avoided, and there is no NAT gateway, load balancer or WAF. The measured bill replaces this table after a full billing month.

## Operations

- Offboarding: remove or disable the person in Cognito. The next reconcile, within five minutes, deactivates the account and ends its sessions. A deactivated handle can never sign in again, even if Cognito later recreates it. Matrix IDs are not reused.
- Administrators are the members of the Cognito group `oidc.admin_group`. Adding or removing a member grants or revokes admin at the next reconcile.
- A reconcile that cannot read Cognito or the homeserver, or that finds an empty user pool, changes nothing and fails, and the failure emails the alarm topic at most once every six hours.
- If the `matrix-service` token is rejected, the account exists and its token is lost. The reconcile stops and says so. The handle cannot be registered again, so restore the data volume from a backup.
- A new release is a change to the versions in `locals.tf`: the apply writes the build source and the instance installs the result.
- Restoring: set `data_volume_snapshot_id` to a snapshot of the data volume on a new deployment.
- Break-glass: open an EC2 Instance Connect Endpoint tunnel to the instance.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.15 |
| archive | >= 2.4 |
| aws | >= 6.45 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_acm_certificate.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/acm_certificate) | resource |
| [aws_acm_certificate_validation.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/acm_certificate_validation) | resource |
| [aws_autoscaling_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/autoscaling_group) | resource |
| [aws_cloudfront_distribution.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_distribution) | resource |
| [aws_cloudfront_function.index_rewrite](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_function) | resource |
| [aws_cloudfront_origin_access_control.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_origin_access_control) | resource |
| [aws_cloudfront_response_headers_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_response_headers_policy) | resource |
| [aws_cloudwatch_event_rule.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_rule) | resource |
| [aws_cloudwatch_event_target.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_target) | resource |
| [aws_cloudwatch_log_group.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_codebuild_project.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/codebuild_project) | resource |
| [aws_ec2_instance_connect_endpoint.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ec2_instance_connect_endpoint) | resource |
| [aws_egress_only_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/egress_only_internet_gateway) | resource |
| [aws_iam_instance_profile.instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_instance_profile) | resource |
| [aws_iam_role.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.build_denies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_internet_gateway.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/internet_gateway) | resource |
| [aws_launch_template.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/launch_template) | resource |
| [aws_route.ipv6_egress](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route) | resource |
| [aws_route_table.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table) | resource |
| [aws_route_table_association.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route_table_association) | resource |
| [aws_s3_bucket.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_lifecycle_configuration.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_lifecycle_configuration) | resource |
| [aws_s3_bucket_notification.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_notification) | resource |
| [aws_s3_bucket_ownership_controls.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_ownership_controls.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_ownership_controls) | resource |
| [aws_s3_bucket_policy.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_policy.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_public_access_block.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.delivery](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.web](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_object.config](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |
| [aws_s3_object.desired](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_object) | resource |
| [aws_security_group.app](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_security_group.eice](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/security_group) | resource |
| [aws_subnet.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/subnet) | resource |
| [aws_vpc.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc) | resource |
| [aws_vpc_endpoint.s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_endpoint) | resource |
| [aws_vpc_security_group_egress_rule.app_all_ipv6](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.app_s3](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_egress_rule.eice_ssh_to_app](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_egress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.app_from_cloudfront](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [aws_vpc_security_group_ingress_rule.app_ssh_from_eice](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/vpc_security_group_ingress_rule) | resource |
| [archive_file.desired](https://registry.terraform.io/providers/hashicorp/archive/latest/docs/data-sources/file) | data source |
| [aws_availability_zones.available](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/availability_zones) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_ec2_managed_prefix_list.cloudfront_origin_facing](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ec2_managed_prefix_list) | data source |
| [aws_iam_policy_document.assume_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.build](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.build_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.build_denies](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.delivery_bucket](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.events](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.events_assume](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.instance](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.web_bucket](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_instance.app](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/instance) | data source |
| [aws_instances.app](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/instances) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |
| [aws_ssm_parameter.al2023](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/ssm_parameter) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| alarm\_email | Address that receives the operational alarms: site down and recovered, backup failures, the AMI updater and the converge. Confirm the SNS subscription from the email after the first apply. | `string` | n/a | yes |
| host | Fully qualified hostname the chat is served on. It is also the Matrix server name, so people are @handle:host, and it cannot change once anyone has signed in. | `string` | n/a | yes |
| oidc | OIDC client people sign in with. issuer is the identity provider's issuer URL, client\_id its app client and user\_pool\_id the Cognito pool the instance reads the client secret and the people from, so no secret passes through this module's inputs. Members of admin\_group become Matrix admins. | ```object({ provider_name = optional(string, "Single sign-on") issuer = string client_id = string user_pool_id = string admin_group = optional(string, "admins") })``` | n/a | yes |
| backup | Backup of the data volume through one AWS Backup plan: local, cross\_region, cross\_account or disabled. See the keel data-volume module for each mode. | ```object({ mode = optional(string, "local") schedule = optional(string, "cron(0 3 * * ? *)") retention_days = optional(number, 7) remote_retention_days = optional(number, 0) account_id = optional(string) dest_vault_name = optional(string) })``` | `{}` | no |
| backup\_region | Destination region for off-site backup copies. The replica vault exists there only under cross\_region. | `string` | `"us-east-2"` | no |
| data\_volume\_snapshot\_id | Snapshot to create the data volume from when a deployment is first applied, for rebuilding from a backup. Null creates an empty volume. | `string` | `null` | no |
| fonts | Web fonts Element and the error pages serve and declare (list of objects); theme\_css names the families it uses. | ```list(object({ family = string weight = number woff2_base64 = string }))``` | `[]` | no |
| icon\_svg | SVG markup for the suite bar and the error page icons. Null keeps them plain. | `string` | `null` | no |
| name | Prefix for resource names, and the Project tag value the instance, its IAM conditions and the repoint Lambda key on. | `string` | `"matrix"` | no |
| suite | Suite the chat belongs to (object): its name, its home url, and the apps listed after Home in the order given; every url is an https:// URL. It adds the suite bar to the page and names the service account that created the default room. null keeps Element as it ships. | ```object({ name = string url = string apps = optional(list(object({ name = string url = string })), []) })``` | `null` | no |
| suite\_css | The suite kit stylesheet (string) that sizes the bar; its first line must be /* suite-kit 1 */ and it must declare --nav-current, as the kit of passkey-portal v0.12.0 or later does. Required with suite. | `string` | `null` | no |
| theme\_css | Stylesheet whose :root colour tokens, and optional --font-body, restyle Element, the suite bar, the error pages and the homeserver's account pages. Null keeps the stock theme. | `string` | `null` | no |
| title | Name of this application, on the error pages and the sign-in screen, and the default room's creator's name when there is no suite. | `string` | `"Chat"` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| alarm\_topic\_arn | ARN of the alarm topic: the site-down alarm, the AMI updater, the backup-failure rule and the converge notify it, and the callers' own alarms may too. |
| asg\_name | Auto Scaling group name, for instance refreshes and break-glass access. |
| dns\_records | Records to publish at the DNS host: the certificate validation records and a CNAME from the host to the distribution. |
| instance\_role\_arn | ARN of the instance's IAM role. |
| url | Address people open to chat. |
<!-- END_TF_DOCS -->
