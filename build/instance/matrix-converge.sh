#!/bin/sh
# The deploy mechanism: a pull timer needs no agent or inbound path, and a Spot
# replacement converges itself. Every tick, under an exclusive lock: fetch the
# release pointer (current.json); if it names a release that is not installed,
# download, verify and unpack it beside the previous one; sync tuwunel.toml,
# the OIDC client secret and the registration secret; switch
# /opt/tuwunel/current atomically; restart tuwunel.service only when the
# release or a file it reads changed, or start it if it is not running
# (tuwunel.service is never enabled by boot). Any failure exits non-zero with
# the previous release still live.
#
# Fires on matrix-converge.timer. Sources /etc/tuwunel/instance.env, written by
# boot.
set -eu

readonly CONFIG_DIR="${CONFIG_DIR:-/etc/tuwunel}"
readonly INSTANCE_ENV="${INSTANCE_ENV:-$CONFIG_DIR/instance.env}"
readonly OPT_DIR="${OPT_DIR:-/opt/tuwunel}"
readonly LIB_DIR="${LIB_DIR:-/usr/local/lib/matrix}"
readonly LOCK_FILE="${LOCK_FILE:-/run/matrix-converge.lock}"
readonly DRAIN_MARKER="${DRAIN_MARKER:-/run/matrix-drained}"
readonly LOG_PREFIX="converge"
readonly SERVICE="tuwunel.service"
readonly SERVICE_USER="tuwunel"
readonly ARTIFACT_PREFIX="artifacts"
readonly CURRENT_LINK="$OPT_DIR/current"

# Exists from the moment the release or a file the service reads changes until
# the service has restarted, so a tick that fails in between still restarts it
# on the next one.
readonly RESTART_MARKER="$CONFIG_DIR/.restart-pending"

AWS_USE_DUALSTACK_ENDPOINT=true
export AWS_USE_DUALSTACK_ENDPOINT

# shellcheck source=matrix-lib.sh
. "$LIB_DIR/matrix-lib.sh"

_require_env() {
  load_env
  require_value BUCKET "${BUCKET:-}"
  require_value USER_POOL_ID "${USER_POOL_ID:-}"
  require_value CLIENT_ID "${CLIENT_ID:-}"
}

# ---- release ----

# Prints the pointer JSON after validating its fields.
_fetch_pointer() {
  _fetch_pointer_json="$(aws s3 cp "s3://$BUCKET/$ARTIFACT_PREFIX/current.json" - \
    --region "$REGION")" || fail "could not fetch $ARTIFACT_PREFIX/current.json"
  _fetch_pointer_key="$(printf '%s' "$_fetch_pointer_json" | jq -r '.artifact_key // empty')"
  _fetch_pointer_sha="$(printf '%s' "$_fetch_pointer_json" | jq -r '.sha256 // empty')"
  [ -n "$_fetch_pointer_key" ] || fail "current.json has no artifact_key"
  case "$_fetch_pointer_sha" in
  *[!0-9a-f]* | "") fail "current.json sha256 is not a hex digest" ;;
  esac
  [ "${#_fetch_pointer_sha}" -eq 64 ] || fail "current.json sha256 is not 64 characters"
  printf '%s\n' "$_fetch_pointer_json"
}

_file_sha256() {
  _file_sha256_out="$(sha256sum "$1")"
  printf '%s\n' "${_file_sha256_out%% *}"
}

# $1 = artifact key, $2 = expected sha256, $3 = destination release dir.
# Unpacks into a staging directory and renames it into place, so a failed
# download, checksum or unpack never leaves a partial release.
_install_release() {
  _install_release_work="$OPT_DIR/.incoming-$2"
  rm -rf "$_install_release_work"
  mkdir -p "$_install_release_work/release"
  log "Downloading $1..."
  aws s3 cp "s3://$BUCKET/$1" "$_install_release_work/tuwunel.gz" --region "$REGION" ||
    fail "could not download $1"
  _install_release_got="$(_file_sha256 "$_install_release_work/tuwunel.gz")"
  [ "$_install_release_got" = "$2" ] || fail "checksum mismatch for $1; discarding"
  gzip -dc "$_install_release_work/tuwunel.gz" >"$_install_release_work/release/tuwunel" ||
    fail "could not unpack $1"
  chmod 0755 "$_install_release_work/release/tuwunel"
  "$_install_release_work/release/tuwunel" --version >/dev/null || fail "$1 does not run"
  rm -rf "$3"
  mv "$_install_release_work/release" "$3"
  rm -rf "$_install_release_work"
}

# Repoints the link with a rename, which replaces it atomically; an in-place
# `ln -sfn` unlinks first and leaves a window with no current release.
_activate_release() {
  rm -f "$CURRENT_LINK.new"
  ln -s "$1" "$CURRENT_LINK.new"
  mv -T "$CURRENT_LINK.new" "$CURRENT_LINK"
}

# Keeps the new release and the one it replaced.
_prune_releases() {
  for _prune_releases_dir in "$OPT_DIR"/*; do
    [ -d "$_prune_releases_dir" ] && [ ! -L "$_prune_releases_dir" ] || continue
    [ "$_prune_releases_dir" = "$1" ] && continue
    [ "$_prune_releases_dir" = "$2" ] && continue
    rm -rf "$_prune_releases_dir"
    log "Pruned $_prune_releases_dir"
  done
}

# $1 = pointer JSON. Prints the directory its release lives in.
_release_dir() {
  printf '%s/%s\n' "$OPT_DIR" "$(printf '%s' "$1" | jq -r '.sha256')"
}

# $1 = pointer JSON, $2 = its release dir. Installs the release if it is new.
_ensure_release() {
  [ ! -d "$2" ] || return 0
  _install_release "$(printf '%s' "$1" | jq -r '.artifact_key')" "$(printf '%s' "$1" | jq -r '.sha256')" "$2"
}

# $1 = release dir.
_switch_release() {
  _switch_release_prev=""
  [ -L "$CURRENT_LINK" ] && _switch_release_prev="$(readlink "$CURRENT_LINK")"
  [ "$_switch_release_prev" != "$1" ] || return 0
  _activate_release "$1"
  log "Release ${1##*/} is now current."
  : >"$RESTART_MARKER"
  _prune_releases "$1" "$_switch_release_prev"
}

# ---- configuration ----

# $1 = destination, $2 = the staged file. Replaces the destination atomically as
# root:tuwunel 0640 and marks a restart pending when the content differs.
_install_file() {
  chown "root:$SERVICE_USER" "$2"
  chmod 0640 "$2"
  if [ -f "$1" ] && cmp -s "$2" "$1"; then
    rm -f "$2"
    return 0
  fi
  mv -f "$2" "$1"
  : >"$RESTART_MARKER"
  log "Updated ${1##*/}"
}

_sync_config() {
  _sync_config_tmp="$CONFIG_DIR/tuwunel.toml.tmp.$$"
  aws s3 cp "s3://$BUCKET/config/tuwunel.toml" "$_sync_config_tmp" --region "$REGION" ||
    fail "could not fetch config/tuwunel.toml"
  _install_file "$CONFIG_DIR/tuwunel.toml" "$_sync_config_tmp"
}

# The secret reaches the file through a pipe, so it is in no argument list.
_sync_client_secret() {
  _sync_secret_value="$(aws cognito-idp describe-user-pool-client --user-pool-id "$USER_POOL_ID" \
    --client-id "$CLIENT_ID" --query UserPoolClient.ClientSecret --output text --region "$REGION")" ||
    fail "could not read the app client's secret"
  case "$_sync_secret_value" in
  "" | None | null) fail "the app client has no secret" ;;
  esac
  _sync_secret_tmp="$CONFIG_DIR/client_secret.tmp.$$"
  (umask 077 && printf '%s' "$_sync_secret_value" >"$_sync_secret_tmp")
  _install_file "$CONFIG_DIR/client_secret" "$_sync_secret_tmp"
}

# Authenticates the reconcile script's account registration. It lives on the
# instance, so a replacement mints a new one.
_ensure_registration_secret() {
  [ -s "$CONFIG_DIR/registration_secret" ] && return 0
  _ensure_secret_tmp="$CONFIG_DIR/registration_secret.tmp.$$"
  (umask 077 && od -An -tx1 -N32 /dev/urandom | tr -d ' \n' >"$_ensure_secret_tmp")
  _install_file "$CONFIG_DIR/registration_secret" "$_ensure_secret_tmp"
}

# ---- service ----

_apply_service_state() {
  if [ -e "$RESTART_MARKER" ]; then
    log "Changes applied; restarting $SERVICE."
    systemctl enable "$SERVICE"
    systemctl restart "$SERVICE"
    rm -f "$RESTART_MARKER"
  elif ! systemctl is-active --quiet "$SERVICE"; then
    log "$SERVICE not running; starting it."
    systemctl enable "$SERVICE"
    systemctl start "$SERVICE"
  else
    log "No changes; $SERVICE already running."
  fi
}

_converge() {
  mkdir -p "$OPT_DIR" "$CONFIG_DIR"
  rm -rf "$OPT_DIR"/.incoming-*
  _converge_dir="$(_release_dir "$1")"
  _ensure_release "$1" "$_converge_dir"
  _sync_config
  _sync_client_secret
  _ensure_registration_secret
  _switch_release "$_converge_dir"
  # A drained instance is about to be reclaimed: a restart would reopen the
  # data volume the Spot drain just quiesced.
  if [ -e "$DRAIN_MARKER" ]; then
    log "Spot drain in progress; leaving $SERVICE alone."
    return 0
  fi
  _apply_service_state
}

main() {
  trap 'rm -rf "$OPT_DIR"/.incoming-*' EXIT
  _require_env
  ensure_jq
  _main_pointer="$(_fetch_pointer)"
  _converge "$_main_pointer"
}

# Exclusive, non-blocking lock: an overlapping invocation skips rather than
# queues behind an in-flight run.
(
  flock -n 9 || {
    log "another run is already in progress; exiting"
    exit 0
  }
  main "$@"
) 9>"$LOCK_FILE"
