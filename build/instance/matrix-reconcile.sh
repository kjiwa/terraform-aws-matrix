#!/bin/sh
# Keeps the homeserver in step with the identity provider. Every tick: make
# sure the service account (an admin that the homeserver's shared-secret
# registration creates, and whose token this script keeps) and the default room
# exist, then bring the accounts in line with the Cognito pool: deactivate each
# account whose person is gone or disabled, and give admin to exactly the
# members of the admin group. The room and the service account keep the names
# the instance env gives them. A read of either side that fails, or a pool with
# nobody in it, stops the tick before any change, because a deactivated account
# can never sign in again.
#
# Fires on matrix-reconcile.timer. Sources /etc/tuwunel/instance.env, written
# by boot.
set -eu

readonly CONFIG_DIR="${CONFIG_DIR:-/etc/tuwunel}"
readonly INSTANCE_ENV="${INSTANCE_ENV:-$CONFIG_DIR/instance.env}"
readonly LIB_DIR="${LIB_DIR:-/usr/local/lib/matrix}"
readonly LOCK_FILE="${LOCK_FILE:-/run/matrix-reconcile.lock}"
readonly LOG_PREFIX="reconcile"
readonly SERVICE_LOCALPART="matrix-service"
readonly PAGE_SIZE=100
readonly MAX_PAGES=100

# Set once the instance env is loaded and the work directory exists.
API_URL=""
WORK_DIR=""
TOKEN_FILE=""
# The last request and its response, set by _request.
API_METHOD=""
API_PATH=""
API_STATUS=""
API_BODY=""
# Set when this tick created the default room, and to its ID once it is known.
ROOM_CREATED=0
ROOM_ID=""

AWS_USE_DUALSTACK_ENDPOINT=true
export AWS_USE_DUALSTACK_ENDPOINT

# shellcheck source=matrix-lib.sh
. "$LIB_DIR/matrix-lib.sh"

_require_env() {
  load_env
  require_value USER_POOL_ID "${USER_POOL_ID:-}"
  require_value ADMIN_GROUP "${ADMIN_GROUP:-}"
  require_value ROOM_ALIAS "${ROOM_ALIAS:-}"
  require_value ROOM_NAME "${ROOM_NAME:-}"
  require_value SERVICE_NAME "${SERVICE_NAME:-}"
  require_value APP_PORT "${APP_PORT:-}"
  API_URL="http://127.0.0.1:$APP_PORT"
  TOKEN_FILE="$DATA_DIR/service-token"
}

# ---- homeserver API ----

# $1 = method, $2 = path, $3 = JSON body or empty. Authenticates as the service
# account when its token exists. The token and the body go through files, so
# neither is in an argument list.
_request() {
  API_METHOD="$1"
  API_PATH="$2"
  _request_data="$3"
  set -- -sS -m 30 -o "$WORK_DIR/response" -w '%{http_code}' -X "$API_METHOD"
  if [ -s "$TOKEN_FILE" ]; then
    (umask 077 && printf 'Authorization: Bearer %s\n' "$(cat "$TOKEN_FILE")" >"$WORK_DIR/auth")
    set -- "$@" -H "@$WORK_DIR/auth"
  fi
  if [ -n "$_request_data" ]; then
    printf '%s' "$_request_data" >"$WORK_DIR/request"
    set -- "$@" -H 'Content-Type: application/json' --data-binary "@$WORK_DIR/request"
  fi
  API_STATUS="$(curl "$@" "$API_URL$API_PATH")" ||
    fail "$API_METHOD $API_PATH: the homeserver did not answer"
  API_BODY="$(cat "$WORK_DIR/response")"
}

# $1 = the status that means success. Fails with what the homeserver said.
_expect() {
  [ "$API_STATUS" = "$1" ] || fail "$API_METHOD $API_PATH answered $API_STATUS: $API_BODY"
}

# The service starts a few seconds after a restart.
_wait_for_api() {
  _wait_tries=0
  until curl -sf -m 3 -o /dev/null "$API_URL/_matrix/client/versions"; do
    _wait_tries=$((_wait_tries + 1))
    [ "$_wait_tries" -lt 30 ] || fail "the homeserver is not answering at $API_URL"
    sleep 2
  done
}

# ---- service account and room ----

_random_hex() {
  od -An -tx1 -N"$1" /dev/urandom | tr -d ' \n'
}

# The MAC the shared-secret registration checks: HMAC-SHA1 over the nonce, the
# username, the password and "admin", separated by NUL bytes.
_register_mac() {
  printf '%s\0%s\0%s\0admin' "$1" "$SERVICE_LOCALPART" "$2" |
    openssl dgst -sha1 -hmac "$(cat "$CONFIG_DIR/registration_secret")" | awk '{ print $NF }'
}

_register_service_account() {
  _request GET /_synapse/admin/v1/register ""
  _expect 200
  _register_nonce="$(printf '%s' "$API_BODY" | jq -er '.nonce')" || fail "no registration nonce in: $API_BODY"
  _register_password="$(_random_hex 24)"
  _register_mac_value="$(_register_mac "$_register_nonce" "$_register_password")"
  _request POST /_synapse/admin/v1/register "$(jq -cn --arg nonce "$_register_nonce" \
    --arg username "$SERVICE_LOCALPART" --arg password "$_register_password" --arg mac "$_register_mac_value" \
    '{nonce: $nonce, username: $username, password: $password, admin: true, mac: $mac}')"
  _expect 200
  _register_token="$(printf '%s' "$API_BODY" | jq -er '.access_token')" || fail "no access token in the registration reply"
  (umask 077 && printf '%s' "$_register_token" >"$TOKEN_FILE.tmp.$$")
  mv -f "$TOKEN_FILE.tmp.$$" "$TOKEN_FILE"
  log "Registered $SERVICE_LOCALPART."
}

# A rejected token means the account exists and its token is lost, which only
# an operator can repair.
_ensure_service_account() {
  if [ -s "$TOKEN_FILE" ]; then
    _request GET /_matrix/client/v3/account/whoami ""
    [ "$API_STATUS" != 401 ] || fail "the $SERVICE_LOCALPART token was rejected; see Operations in the README"
    _expect 200
    return 0
  fi
  _register_service_account
}

_create_room() {
  _request POST /_matrix/client/v3/createRoom "$(jq -cn --arg alias "$ROOM_ALIAS" --arg name "$ROOM_NAME" \
    '{room_alias_name: $alias, name: $name, preset: "public_chat", visibility: "private"}')"
  _expect 200
  ROOM_CREATED=1
  log "Created #$ROOM_ALIAS."
}

_ensure_room() {
  _request GET "/_matrix/client/v3/directory/room/%23$ROOM_ALIAS%3A$SERVER_NAME" ""
  if [ "$API_STATUS" = 404 ]; then
    _create_room
  else
    _expect 200
  fi
  ROOM_ID="$(printf '%s' "$API_BODY" | jq -er '.room_id')" || fail "no room ID in: $API_BODY"
}

# $1 = the path of a value the service account may set, $2 = its JSON field,
# $3 = the wanted text. Writes only when the value differs, and treats a value
# that was never set as empty.
_converge_text() {
  _converge_path="$1"
  _request GET "$_converge_path" ""
  if [ "$API_STATUS" = 404 ]; then
    _converge_have=""
  else
    _expect 200
    _converge_have="$(printf '%s' "$API_BODY" | jq -r --arg field "$2" '.[$field] // ""')" ||
      fail "unexpected reply to GET $_converge_path: $API_BODY"
  fi
  [ "$_converge_have" != "$3" ] || return 0
  _request PUT "$_converge_path" "$(jq -cn --arg field "$2" --arg text "$3" '{($field): $text}')"
  _expect 200
  log "Set $2 at $_converge_path."
}

# Names are settings, not history: a renamed suite renames the room and the
# service account that created it.
_converge_names() {
  _converge_id="$(_encode "$ROOM_ID")"
  _converge_text "/_matrix/client/v3/rooms/$_converge_id/state/m.room.name" name "$ROOM_NAME"
  _converge_id="$(_encode "@$SERVICE_LOCALPART:$SERVER_NAME")"
  _converge_text "/_matrix/client/v3/profile/$_converge_id/displayname" displayname "$SERVICE_NAME"
}

# ---- people ----

# $1 = Cognito command and arguments after "cognito-idp". Prints the handles of
# the enabled users it lists.
_cognito_handles() {
  _cognito_json="$(aws cognito-idp "$@" --output json --region "$REGION")" ||
    fail "could not list users with: $*"
  printf '%s' "$_cognito_json" | jq -c '[.Users[] | select(.Enabled) | .Username]' ||
    fail "unexpected reply to: $*"
}

# Prints the active accounts as one JSON array of {name, admin}.
_matrix_accounts() {
  _matrix_all="[]"
  _matrix_from=""
  _matrix_pages=0
  while :; do
    _request GET "/_synapse/admin/v2/users?deactivated=false&limit=$PAGE_SIZE$_matrix_from" ""
    _expect 200
    _matrix_all="$(printf '%s' "$API_BODY" | jq -c --argjson all "$_matrix_all" '$all + [.users[] | {name, admin}]')" ||
      fail "unexpected reply to the user list: $API_BODY"
    _matrix_token="$(printf '%s' "$API_BODY" | jq -r '.next_token // empty')"
    [ -n "$_matrix_token" ] || break
    _matrix_pages=$((_matrix_pages + 1))
    [ "$_matrix_pages" -lt "$MAX_PAGES" ] || fail "the user list has more than $MAX_PAGES pages"
    _matrix_from="&from=$_matrix_token"
  done
  printf '%s\n' "$_matrix_all"
}

# $1 = a Matrix user ID, URL-encoded for a path.
_encode() {
  jq -rn --arg id "$1" '$id | @uri'
}

# $1 = "action user".
_apply() {
  _apply_user="${1#* }"
  _apply_path="$(_encode "$_apply_user")"
  case "$1" in
  "deactivate "*)
    _request POST "/_synapse/admin/v1/deactivate/$_apply_path" '{"erase": false}'
    ;;
  "grant "*)
    _request PUT "/_synapse/admin/v2/users/$_apply_path" '{"admin": true}'
    ;;
  "revoke "*)
    _request PUT "/_synapse/admin/v2/users/$_apply_path" '{"admin": false}'
    ;;
  "join "*)
    _request POST "/_synapse/admin/v1/join/%23$ROOM_ALIAS%3A$SERVER_NAME" "$(jq -cn --arg id "$_apply_user" '{user_id: $id}')"
    ;;
  esac
  _expect 200
  log "$1"
}

# Prints the changes that bring the accounts in line with the pool, one per line.
_plan_changes() {
  _plan_join=false
  [ "$ROOM_CREATED" != 1 ] || _plan_join=true
  printf '%s' "$3" | jq -r --argjson people "$1" --argjson admins "$2" --argjson join "$_plan_join" \
    --arg server "$SERVER_NAME" --arg service "$SERVICE_LOCALPART" -f "$LIB_DIR/matrix-reconcile.jq" ||
    fail "could not plan the changes"
}

_reconcile_people() {
  _reconcile_people_list="$(_cognito_handles list-users --user-pool-id "$USER_POOL_ID")"
  printf '%s' "$_reconcile_people_list" | jq -e 'length > 0' >/dev/null ||
    fail "the user pool lists nobody; changing nothing"
  _reconcile_admins="$(_cognito_handles list-users-in-group --user-pool-id "$USER_POOL_ID" --group-name "$ADMIN_GROUP")"
  _reconcile_accounts="$(_matrix_accounts)"
  _reconcile_plan="$(_plan_changes "$_reconcile_people_list" "$_reconcile_admins" "$_reconcile_accounts")"
  while IFS= read -r _reconcile_action; do
    [ -n "$_reconcile_action" ] || continue
    _apply "$_reconcile_action"
  done <<EOF
$_reconcile_plan
EOF
}

main() {
  _require_env
  ensure_jq
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/matrix-reconcile.XXXXXX")"
  trap 'rm -rf "$WORK_DIR"' EXIT
  _wait_for_api
  _ensure_service_account
  _ensure_room
  _converge_names
  _reconcile_people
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
