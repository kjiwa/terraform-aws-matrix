variable "name" {
  description = "Prefix for resource names, and the Project tag value the instance, its IAM conditions and the repoint Lambda key on."
  type        = string
  default     = "matrix"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,23}$", var.name))
    error_message = "name must be lowercase letters, digits and hyphens, start with a letter and have at most 24 characters, because it prefixes names with tight length limits such as IAM roles and the delivery bucket."
  }
}

variable "host" {
  description = "Fully qualified hostname the chat is served on. It is also the Matrix server name, so people are @handle:host, and it cannot change once anyone has signed in."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z][a-z0-9-]*[a-z0-9]$", var.host))
    error_message = "host must be a lowercase fully qualified hostname."
  }
}

variable "oidc" {
  description = "OIDC client people sign in with. issuer is the identity provider's issuer URL, client_id its app client and user_pool_id the Cognito pool the instance reads the client secret and the people from, so no secret passes through this module's inputs. Members of admin_group become Matrix admins."
  type = object({
    provider_name = optional(string, "Single sign-on")
    issuer        = string
    client_id     = string
    user_pool_id  = string
    admin_group   = optional(string, "admins")
  })

  validation {
    condition     = startswith(var.oidc.issuer, "https://")
    error_message = "oidc.issuer must be an https:// URL."
  }

  validation {
    condition     = length(var.oidc.client_id) > 0
    error_message = "oidc.client_id must not be empty."
  }

  validation {
    condition     = can(regex("^[a-z0-9-]+_[A-Za-z0-9]+$", var.oidc.user_pool_id))
    error_message = "oidc.user_pool_id must look like <region>_<id>, as Cognito prints it."
  }

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,128}$", var.oidc.admin_group))
    error_message = "oidc.admin_group must be a Cognito group name."
  }
}

variable "alarm_email" {
  description = "Address that receives the operational alarms: site down and recovered, backup failures, the AMI updater and the converge. Confirm the SNS subscription from the email after the first apply."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9._%+-]+@([a-z0-9-]+\\.)+[a-z]{2,}$", var.alarm_email))
    error_message = "alarm_email must be a plain email address."
  }
}

variable "title" {
  description = "Name of this application, on the error pages and the sign-in screen, and the default room's creator's name when there is no suite."
  type        = string
  default     = "Chat"

  validation {
    condition     = can(regex("^[^<>&\"'`$\\\\{}\\n]{1,40}$", var.title))
    error_message = "title must be 1 to 40 characters without markup, quotes, backslashes, braces or $, because it is written into pages and configuration."
  }
}

variable "data_volume_snapshot_id" {
  description = "Snapshot to create the data volume from when a deployment is first applied, for rebuilding from a backup. Null creates an empty volume."
  type        = string
  default     = null
}

variable "backup" {
  description = "Backup of the data volume through one AWS Backup plan: local, cross_region, cross_account or disabled. See the keel data-volume module for each mode."
  type = object({
    mode                  = optional(string, "local")
    schedule              = optional(string, "cron(0 3 * * ? *)")
    retention_days        = optional(number, 7)
    remote_retention_days = optional(number, 0)
    account_id            = optional(string)
    dest_vault_name       = optional(string)
  })
  default = {}

  validation {
    condition     = contains(["local", "cross_region", "cross_account", "disabled"], var.backup.mode)
    error_message = "backup.mode must be one of local, cross_region, cross_account or disabled."
  }

  validation {
    condition     = var.backup.mode != "cross_account" || can(regex("^[0-9]{12}$", var.backup.account_id))
    error_message = "backup.mode cross_account requires backup.account_id, a 12-digit AWS account ID, because Backup copies each recovery point into that account's vault."
  }
}

variable "backup_region" {
  description = "Destination region for off-site backup copies. The replica vault exists there only under cross_region."
  type        = string
  default     = "us-east-2"
}

variable "suite" {
  description = "Suite the chat belongs to (object): its name, its home url, and the apps listed after Home in the order given; every url is an https:// URL. It adds the suite bar to the page and names the service account that created the default room. null keeps Element as it ships."
  type = object({
    name = string
    url  = string
    apps = optional(list(object({
      name = string
      url  = string
    })), [])
  })
  default = null

  validation {
    condition = var.suite == null || try(alltrue([
      can(regex("^https://[^/\\s#][^\\s#]*$", var.suite.url)),
      alltrue([for url in var.suite.apps[*].url : can(regex("^https://[^/\\s]\\S*$", url))]),
    ]), false)
    error_message = "Every suite url must be an https:// URL and the home url must have no #."
  }

  validation {
    condition     = var.suite == null || try(alltrue([for name in concat([var.suite.name], var.suite.apps[*].name) : can(regex("^[^<>&\"'`$\\\\{}\\n]{1,40}$", name))]), false)
    error_message = "The suite and every app in it need a name of 1 to 40 characters without markup, quotes, backslashes, braces or $, because the bar shows it."
  }

  validation {
    condition     = var.suite == null || var.theme_css != null
    error_message = "theme_css is required when suite is set, because the suite kit reads its colours from the host page."
  }
}

variable "suite_css" {
  description = "The suite kit stylesheet (string) that sizes the bar; its first line must be /* suite-kit 1 */ and it must declare --nav-current, as the kit of passkey-portal v0.12.0 or later does. Required with suite."
  type        = string
  default     = null

  validation {
    condition     = var.suite_css == null || startswith(var.suite_css, "/* suite-kit 1 */")
    error_message = "suite_css must start with the line /* suite-kit 1 */, because that line names the kit version the bar is written for."
  }

  validation {
    condition     = var.suite_css == null || can(regex("--nav-current:", var.suite_css))
    error_message = "suite_css must declare --nav-current, because the bar's current link takes its colour from the kit."
  }

  validation {
    condition     = var.suite == null || var.suite_css != null
    error_message = "suite_css is required when suite is set, because the bar takes its styles from the kit."
  }
}

variable "fonts" {
  description = "Web fonts Element and the error pages serve and declare (list of objects); theme_css names the families it uses."
  type = list(object({
    family       = string
    weight       = number
    woff2_base64 = string
  }))
  default  = []
  nullable = false

  validation {
    condition     = alltrue([for font in var.fonts : can(regex("^[A-Za-z0-9 ._-]{1,40}$", font.family))])
    error_message = "Every fonts family must be 1 to 40 letters, digits, spaces, dots, underscores and hyphens, because it is written into a stylesheet and a file name."
  }

  validation {
    condition     = alltrue([for font in var.fonts : contains([100, 200, 300, 400, 500, 600, 700, 800, 900], font.weight)])
    error_message = "Every fonts weight must be a multiple of 100 from 100 to 900, because each file declares one static weight."
  }

  validation {
    condition     = alltrue([for font in var.fonts : can(regex("^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$", font.woff2_base64)) && length(font.woff2_base64) > 0])
    error_message = "Every fonts woff2_base64 must be non-empty valid base64, because it is uploaded as the file's bytes."
  }

  validation {
    condition     = length(distinct([for font in var.fonts : "${replace(lower(font.family), "/[^a-z0-9]+/", "-")}-${font.weight}"])) == length(var.fonts)
    error_message = "No two fonts entries may share a family and weight, because they would be served from the same file."
  }
}

variable "theme_css" {
  description = "Stylesheet whose :root colour tokens, and optional --font-body, restyle Element, the suite bar, the error pages and the homeserver's account pages. Null keeps the stock theme."
  type        = string
  default     = null

  validation {
    condition = var.theme_css == null || alltrue([
      for name in ["bg", "surface", "text", "muted", "border", "accent", "on-accent"] :
      can(regex(
        "^(#[0-9a-fA-F]{6}|light-dark\\(\\s*#[0-9a-fA-F]{6}\\s*,\\s*#[0-9a-fA-F]{6}\\s*\\))\\s*$",
        one(regexall("--${name}\\s*:\\s*([^;{}]*)", replace(var.theme_css, "/(?s)/\\*.*?\\*//", "")))[0]
      ))
    ])
    error_message = "theme_css must set --bg, --surface, --text, --muted, --border, --accent and --on-accent exactly once, to #rrggbb or light-dark(#rrggbb, #rrggbb): Element's colour scales are computed from them, and selectors are not read."
  }
}

variable "icon_svg" {
  description = "SVG markup for the suite bar and the error page icons. Null keeps them plain."
  type        = string
  default     = null

  validation {
    condition     = var.icon_svg == null || !can(regex("(?i)<([\\w.-]+:)?(script|foreignObject)|javascript:|\\son\\w+\\s*=", var.icon_svg))
    error_message = "icon_svg must not contain scripts, foreignObject or event handlers, because it is served from the application's own origin."
  }
}
