locals {
  app_port             = 8008
  data_dir             = "/var/lib/tuwunel"
  data_volume_size_gib = 10

  # A change to a release is a module release: it changes desired.json, which
  # starts the build that delivers the new artifacts.
  releases = {
    tuwunel = {
      version = "2.1.0"
      url     = "https://github.com/matrix-construct/tuwunel/releases/download/v2.1.0/v2.1.0-release-default-aarch64-v8-linux-gnu-tuwunel.zst"
      sha256  = "9e657ae6b960b93b215f6926e91c02e22fe478576cea765d13a4812f54386049"
    }
    element = {
      version = "1.12.36"
      url     = "https://github.com/element-hq/element-web/releases/download/v1.12.36/element-v1.12.36.tar.gz"
      sha256  = "505a513b5d7957ddec9d6a443b683ec0bf2cf550b9297f4efffb32bde770be48"
    }
  }

  # The host is the Matrix server name, so a person is @handle:host.
  server_name = var.host
  room_alias  = "everyone"
  room_name   = "Everyone"

  # The service account created the room, so history reads "<suite> created this room".
  service_name = var.suite == null ? var.title : var.suite.name

  instance_files = {
    for file in fileset("${path.module}/build/instance", "*") :
    "instance/${file}" => file("${path.module}/build/instance/${file}")
  }

  # The converge writes the OIDC client secret and the registration secret into
  # /etc/tuwunel, so neither passes through Terraform state.
  tuwunel_toml = templatefile("${path.module}/templates/tuwunel.toml.tftpl", {
    server_name   = local.server_name
    data_dir      = local.data_dir
    port          = local.app_port
    room_alias    = local.room_alias
    provider_name = var.oidc.provider_name
    client_id     = var.oidc.client_id
    issuer        = var.oidc.issuer
  })

  # Comments go first so a commented-out declaration is not read.
  theme_declarations = regexall("--([A-Za-z0-9_-]+)\\s*:\\s*([^;{}]+)", var.theme_css == null ? "" : replace(var.theme_css, "/(?s)/\\*.*?\\*//", ""))
  theme_tokens       = { for name, values in { for d in local.theme_declarations : d[0] => trimspace(d[1])... } : name => values[length(values) - 1] }

  # A plain colour has one match and serves both schemes; light-dark() has two.
  theme_colors = {
    for scheme, index in { light = 0, dark = 1 } : scheme => {
      for name in ["bg", "text", "accent", "on-accent"] :
      name => element(regexall("#[0-9a-fA-F]{6}", local.theme_tokens[name]), index)
    } if var.theme_css != null
  }

  font_files = {
    for font in var.fonts :
    "${replace(lower(font.family), "/[^a-z0-9]+/", "-")}-${font.weight}.woff2" => font
  }

  element_config = merge({
    default_server_config = {
      "m.homeserver" = { base_url = "https://${local.server_name}", server_name = local.server_name }
    }
    brand                     = var.title
    disable_custom_urls       = true
    disable_guests            = true
    disable_3pid_login        = true
    default_federate          = false
    integrations_ui_url       = ""
    integrations_rest_url     = ""
    integrations_widgets_urls = []
    sso_redirect_options      = { immediate = true }
    setting_defaults          = { use_system_theme = true }
    branding = merge(
      { auth_footer_links = [] },
      var.theme_css == null ? {} : { welcome_background_url = "/brand/bg.svg" },
    )
    }, var.suite == null ? {} : {
    # Signing out of Chat ends the portal session too, as it does in Docs.
    logout_redirect_url = "${var.suite.url}#/sign-out"
  })

  # Read by build/element/brand.mjs. The bar's current link is the app on this host.
  element_brand = {
    icon   = var.icon_svg != null
    colors = var.theme_css == null ? null : local.theme_colors
    font   = lookup(local.theme_tokens, "font-body", null)
    fonts  = [for file, font in local.font_files : { family = font.family, weight = font.weight, file = file }]
    suite = var.suite == null ? null : {
      name = var.suite.name
      url  = var.suite.url
      apps = [for app in var.suite.apps : { name = app.name, url = app.url, current = split("/", app.url)[2] == local.server_name }]
    }
  }

  # Base64 because the fonts are not UTF-8.
  element_objects = merge(
    {
      "config.json" = base64encode(jsonencode(local.element_config))
      "brand.json"  = base64encode(jsonencode(local.element_brand))
    },
    var.theme_css == null ? {} : { "theme.css" = base64encode(var.theme_css) },
    var.suite == null ? {} : { "suite-kit.css" = base64encode(var.suite_css) },
    var.icon_svg == null ? {} : { "icon.svg" = base64encode(var.icon_svg) },
    { for file, font in local.font_files : "fonts/${file}" => font.woff2_base64 },
  )

  config_objects = merge(local.instance_files, { "tuwunel.toml" = local.tuwunel_toml })

  delivery_objects = merge(
    { for name, content in local.config_objects : name => base64encode(content) },
    { for name, content in local.element_objects : "element/${name}" => content },
  )
}
