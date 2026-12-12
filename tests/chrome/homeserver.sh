#!/bin/sh
# Runs the module's own tuwunel configuration in a container, with password
# login on and no identity provider, and registers one person, so the chrome
# tests can sign in to Element. install.sh renders the configuration.
#
#   homeserver.sh start | stop | register HANDLE
#
# CHAT_WORK names the build directory (default tests/chrome/.work). `register`
# prints the new person's password. Each browser session needs its own person:
# a second sign-in as the same one asks for the first device's recovery key.
set -eu

readonly LOG_PREFIX="chrome-homeserver"
readonly CONTAINER="chat-test-tuwunel"
# tuwunel 2.1.0, the release the module installs (locals.tf).
readonly IMAGE="ghcr.io/matrix-construct/tuwunel@sha256:d63ce59869f341c09ee89e3a4e355147b18488f9293cc78bc9ab14ff2036f2b5"
readonly PORT=8008
readonly SECRET="chrome-test-registration-secret"

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly HERE
# shellcheck source=../../scripts/common.sh
. "$HERE/../../scripts/common.sh"

WORK="${CHAT_WORK:-$HERE/.work}"
readonly CONF="$WORK/homeserver"
readonly API="http://127.0.0.1:$PORT"

_wait_for_api() {
  _wait_tries=0
  until curl -sf -m 3 -o /dev/null "$API/_matrix/client/versions"; do
    _wait_tries=$((_wait_tries + 1))
    [ "$_wait_tries" -lt 40 ] || die "the homeserver did not answer: $(docker logs "$CONTAINER" 2>&1 | tail -n 20)"
    sleep 1
  done
}

# The MAC the shared-secret registration checks, as in build/instance/matrix-reconcile.sh.
_register_mac() {
  printf '%s\0%s\0%s\0notadmin' "$1" "$2" "$3" | openssl dgst -sha1 -hmac "$SECRET" | awk '{ print $NF }'
}

# $1 = the handle.
_register() {
  _register_nonce="$(curl -sf -m 10 "$API/_synapse/admin/v1/register" | jq -er .nonce)" || die "no registration nonce"
  _register_password="$(od -An -tx1 -N12 /dev/urandom | tr -d ' \n')"
  _register_body="$(jq -cn --arg nonce "$_register_nonce" --arg username "$1" --arg password "$_register_password" \
    --arg mac "$(_register_mac "$_register_nonce" "$1" "$_register_password")" \
    '{nonce: $nonce, username: $username, password: $password, admin: false, mac: $mac}')"
  curl -sf -m 10 -o /dev/null -H 'Content-Type: application/json' -d "$_register_body" "$API/_synapse/admin/v1/register" ||
    die "could not register $1"
  printf '%s\n' "$_register_password"
}

_start() {
  [ -f "$CONF/tuwunel.toml" ] || die "no $CONF/tuwunel.toml; run install.sh first"
  printf '%s' "$SECRET" >"$CONF/registration_secret"
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker run -d --name "$CONTAINER" -p "127.0.0.1:$PORT:8008" -v "$CONF:/etc/tuwunel:ro" \
    -e TUWUNEL_CONFIG=/etc/tuwunel/tuwunel.toml "$IMAGE" >/dev/null || die "could not start $IMAGE"
  _wait_for_api
}

_stop() {
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}

main() {
  [ "$#" -ge 1 ] || usage
  require curl docker jq openssl
  case "$1" in
  start) _start ;;
  stop) _stop ;;
  register)
    [ "$#" -eq 2 ] || usage
    _register "$2"
    ;;
  *) usage ;;
  esac
}

main "$@"
