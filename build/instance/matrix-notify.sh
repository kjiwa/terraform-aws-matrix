#!/bin/sh
# Publishes a failed unit to the alarm topic, at most once every six hours for
# the same unit so a failing timer does not mail every tick.
#
#   matrix-notify UNIT
#
# Run by matrix-notify@.service, which a unit's OnFailure= starts. Sources
# /etc/tuwunel/instance.env, written by boot.
set -eu

readonly CONFIG_DIR="${CONFIG_DIR:-/etc/tuwunel}"
readonly INSTANCE_ENV="${INSTANCE_ENV:-$CONFIG_DIR/instance.env}"
readonly LIB_DIR="${LIB_DIR:-/usr/local/lib/matrix}"
readonly STAMP_DIR="${STAMP_DIR:-/run}"
readonly LOG_PREFIX="notify"
readonly QUIET_MINUTES=360

AWS_USE_DUALSTACK_ENDPOINT=true
export AWS_USE_DUALSTACK_ENDPOINT

# shellcheck source=matrix-lib.sh
. "$LIB_DIR/matrix-lib.sh"

# $1 = the unit. Succeeds when it was reported recently.
_recently_reported() {
  [ -n "$(find "$STAMP_DIR/matrix-notified-$1" -mmin "-$QUIET_MINUTES" 2>/dev/null)" ]
}

main() {
  [ "$#" -eq 1 ] || {
    echo "usage: matrix-notify UNIT" >&2
    exit 2
  }
  load_env
  require_value ALARM_TOPIC "${ALARM_TOPIC:-}"
  if _recently_reported "$1"; then
    log "$1 was reported recently; staying quiet."
    return 0
  fi
  aws sns publish --topic-arn "$ALARM_TOPIC" --region "$REGION" \
    --subject "matrix: $1 failed" \
    --message "$1 failed on $(hostname). Read its journal with: journalctl -u $1" >/dev/null ||
    fail "could not publish to $ALARM_TOPIC"
  : >"$STAMP_DIR/matrix-notified-$1"
}

main "$@"
