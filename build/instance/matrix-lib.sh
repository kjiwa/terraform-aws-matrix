# Shared by the converge and reconcile scripts, which source it from the
# directory they run from. Callers own `set -eu`, LOG_PREFIX and INSTANCE_ENV.
# shellcheck shell=sh

log() {
  printf '%s\n' "[${LOG_PREFIX:-matrix}] $*"
}

fail() {
  printf '%s\n' "[${LOG_PREFIX:-matrix}] ERROR: $*" >&2
  exit 1
}

# $1 = variable name, $2 = its value.
require_value() {
  [ -n "$2" ] || fail "$1 missing from $INSTANCE_ENV"
}

load_env() {
  [ -f "$INSTANCE_ENV" ] || fail "$INSTANCE_ENV not found; boot incomplete"
  # shellcheck disable=SC1090
  . "$INSTANCE_ENV"
  require_value REGION "${REGION:-}"
  require_value DATA_DIR "${DATA_DIR:-}"
  require_value SERVER_NAME "${SERVER_NAME:-}"
}

# Not part of the AL2023 base image.
ensure_jq() {
  command -v jq >/dev/null 2>&1 && return 0
  log "Installing jq..."
  dnf install -y jq
}
