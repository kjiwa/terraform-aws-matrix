#!/bin/sh
# Builds a local branded Element the way delivery builds it: the module's
# element objects for tests/chrome/fixture.tfvars.json, applied to the pinned
# Element release by build/element/brand.mjs. CHAT_WORK names the directory it
# builds in (default tests/chrome/.work).
#
#   ./install.sh
set -eu

readonly LOG_PREFIX="chrome-install"
readonly KIT_URL="https://raw.githubusercontent.com/kjiwa/terraform-aws-passkey-portal"

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly HERE
readonly REPO_ROOT="$HERE/../.."
# shellcheck source=../../scripts/common.sh
. "$REPO_ROOT/scripts/common.sh"

WORK="${CHAT_WORK:-$HERE/.work}"
mkdir -p "$WORK"
WORK="$(cd -- "$WORK" && pwd)"
readonly WORK
readonly STAGE="$WORK/tf"

_sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    _sha256_of_out="$(sha256sum "$1")" || return 1
  else
    _sha256_of_out="$(shasum -a 256 "$1")" || return 1
  fi
  printf '%s\n' "${_sha256_of_out%% *}"
}

# Prints a local as JSON. Only the variables and locals are evaluated, so no
# provider is configured. Warnings share stdout with the result, which is the
# last line.
_console() {
  _console_out="$(printf 'jsonencode(%s)\n' "$1" | (cd "$STAGE" && terraform console -no-color 2>"$WORK/console.log"))" ||
    die "terraform console could not read $1: $(cat "$WORK/console.log")"
  printf '%s\n' "$_console_out" | tail -n 1 | jq -r 'fromjson'
}

fetch_kit() {
  _fetch_kit_ref="$(cat "$HERE/suite-kit.ref")"
  curl -fsSL --connect-timeout 10 --max-time 60 -o "$WORK/suite.css" \
    "$KIT_URL/$_fetch_kit_ref/web/suite.css" || die "could not fetch the suite kit at $_fetch_kit_ref"
  [ "$(head -n 1 "$WORK/suite.css")" = "/* suite-kit 1 */" ] || die "the fetched kit has no version line"
}

stage_module() {
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  for _stage_name in locals.tf variables.tf templates build; do
    ln -s "$REPO_ROOT/$_stage_name" "$STAGE/$_stage_name"
  done
  jq --rawfile css "$WORK/suite.css" '. + {suite_css: $css}' "$HERE/fixture.tfvars.json" >"$STAGE/terraform.tfvars.json"
}

fetch_element() {
  _fetch_release="$(_console local.releases.element)"
  _fetch_url="$(printf '%s\n' "$_fetch_release" | jq -r .url)"
  _fetch_want="$(printf '%s\n' "$_fetch_release" | jq -r .sha256)"
  _fetch_archive="$WORK/element.tar.gz"
  if [ ! -f "$_fetch_archive" ] || [ "$(_sha256_of "$_fetch_archive")" != "$_fetch_want" ]; then
    curl -fsSL --connect-timeout 10 --max-time 300 -o "$_fetch_archive" "$_fetch_url" ||
      die "could not fetch $_fetch_url"
  fi
  [ "$(_sha256_of "$_fetch_archive")" = "$_fetch_want" ] || die "checksum mismatch for $_fetch_url"
  rm -rf "${WORK:?}/web"
  mkdir -p "$WORK/web"
  tar -xzf "$_fetch_archive" -C "$WORK/web" --strip-components 1
}

write_objects() {
  _write_objects="$(_console local.element_objects)"
  rm -rf "${WORK:?}/brand"
  _write_keys="$(printf '%s\n' "$_write_objects" | jq -r 'keys[]')"
  while IFS= read -r _write_key; do
    case "$_write_key" in
    *..*) die "unsafe object name $_write_key" ;;
    esac
    mkdir -p "$(dirname "$WORK/brand/$_write_key")"
    printf '%s\n' "$_write_objects" | jq -r --arg key "$_write_key" '.[$key]' | base64 -d >"$WORK/brand/$_write_key"
  done <<EOF
$_write_keys
EOF
}

# The stub homeserver answers on this machine and has no SSO, so Element is
# pointed at it and left on its sign-in form instead of redirecting.
brand_element() {
  node "$REPO_ROOT/build/element/brand.mjs" "$WORK/web" "$WORK/brand"
  _brand_origin="http://localhost:${CHAT_PORT:-8080}"
  jq --arg origin "$_brand_origin" \
    '.default_server_config["m.homeserver"].base_url = $origin | .sso_redirect_options.immediate = false' \
    "$WORK/web/config.json" >"$WORK/web/config.json.tmp"
  mv -f "$WORK/web/config.json.tmp" "$WORK/web/config.json"
}

# The module's own tuwunel.toml, changed only to what a local test needs: this
# machine's name and origin, password login, and no identity provider. A second
# copy turns on tuwunel's own sign-in, which its account pages need.
write_homeserver_config() {
  _homeserver_host="$(_console var.host)"
  rm -rf "${WORK:?}/homeserver"
  mkdir -p "$WORK/homeserver"
  _console local.tuwunel_toml |
    sed -e "s|https://$_homeserver_host|http://localhost:${CHAT_PORT:-8080}|g" -e "s/$_homeserver_host/localhost/g" -e 's/with_password = false/with_password = true/' \
      -e 's/ip_lookup_strategy = 2/ip_lookup_strategy = 5/' -e '/^\[\[global.identity_provider\]\]/,$d' \
      >"$WORK/homeserver/tuwunel.toml"
  rm -rf "${WORK:?}/homeserver-native"
  mkdir -p "$WORK/homeserver-native"
  awk '{ print } /^\[global.authentication.oidc\]/ { print "native_auth = true" }' "$WORK/homeserver/tuwunel.toml" >"$WORK/homeserver-native/tuwunel.toml"
  grep -q '^native_auth = true$' "$WORK/homeserver-native/tuwunel.toml" || die "tuwunel.toml has no [global.authentication.oidc] section to turn native sign-in on in"
}

main() {
  require curl jq node sed tar terraform
  fetch_kit
  stage_module
  fetch_element
  write_objects
  brand_element
  write_homeserver_config
  log "built $WORK/web"
}

main "$@"
