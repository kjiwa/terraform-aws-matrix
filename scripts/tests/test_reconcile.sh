#!/bin/sh
# Tests build/instance/matrix-reconcile.sh against a fake homeserver, a fake
# Cognito and stub commands.
set -eu

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=support.sh
. "$HERE/support.sh"

readonly SERVER="chat.example.com"
readonly SERVICE_ID="@matrix-service:$SERVER"
readonly ROOM_NAME_PATH="/_matrix/client/v3/rooms/%21r%3Ax/state/m.room.name"
readonly SERVICE_NAME_PATH="/_matrix/client/v3/profile/%40matrix-service%3A$SERVER/displayname"
readonly MUTATING='^(POST|PUT|DELETE) '

# cognito_users NAME...: the enabled people the pool lists.
cognito_users() {
  _cognito_body=""
  for _cognito_name in "$@"; do
    _cognito_body="${_cognito_body:+$_cognito_body,}{\"Username\":\"$_cognito_name\",\"Enabled\":true}"
  done
  printf '{"Users":[%s]}' "$_cognito_body" >"$FIXTURES/cognito-list-users.json"
}

# cognito_admins NAME...: the admin group's members.
cognito_admins() {
  _admins_body=""
  for _admins_name in "$@"; do
    _admins_body="${_admins_body:+$_admins_body,}{\"Username\":\"$_admins_name\",\"Enabled\":true}"
  done
  printf '{"Users":[%s]}' "$_admins_body" >"$FIXTURES/cognito-list-users-in-group.json"
}

# accounts NAME:ADMIN...: the homeserver's active accounts, one page.
accounts() {
  _accounts_body=""
  for _accounts_entry in "$@"; do
    _accounts_body="${_accounts_body:+$_accounts_body,}{\"name\":\"@${_accounts_entry%%:*}:$SERVER\",\"admin\":${_accounts_entry#*:}}"
  done
  homeserver GET '/_synapse/admin/v2/users?deactivated=false&limit=100' 200 "{\"users\":[$_accounts_body],\"next_token\":null}"
}

# A settled homeserver: the service account has its token, the room exists and
# is named, the service account is named, alice is an admin and bob is not, and
# the pool agrees.
steady_state() {
  printf 'tok-existing' >"$WORK/data/service-token"
  homeserver GET /_matrix/client/versions 200 '{}'
  homeserver GET /_matrix/client/v3/account/whoami 200 "{\"user_id\":\"$SERVICE_ID\"}"
  homeserver GET "/_matrix/client/v3/directory/room/%23everyone%3A$SERVER" 200 '{"room_id":"!r:x"}'
  homeserver GET "$ROOM_NAME_PATH" 200 '{"name":"Everyone"}'
  homeserver GET "$SERVICE_NAME_PATH" 200 '{"displayname":"Example"}'
  accounts "$(printf 'alice:true')" "$(printf 'bob:false')" "matrix-service:true"
  cognito_users alice bob
  cognito_admins alice
}

test_steady_state_changes_nothing() {
  new_work
  steady_state
  run_script matrix-reconcile.sh
  assert_eq "steady state exits 0" 0 "$RUN_STATUS"
  assert_eq "steady state mutates nothing" 0 "$(count_calls "$MUTATING")"
  assert_eq "steady state authenticates as the service account" 1 "$(count_calls 'account/whoami auth=Authorization: Bearer tok-existing')"
  clean_work
}

test_a_stale_room_name_is_renamed() {
  new_work
  steady_state
  homeserver GET "$ROOM_NAME_PATH" 200 '{"name":"Example"}'
  homeserver PUT "$ROOM_NAME_PATH" 200 '{"event_id":"e1"}'
  run_script matrix-reconcile.sh
  assert_eq "a stale room name exits 0" 0 "$RUN_STATUS"
  assert_eq "the room is renamed once" 1 "$(count_calls '^PUT /_matrix/client/v3/rooms/%21r%3Ax/state/m.room.name body={"name":"Everyone"}')"
  assert_eq "only the name changes" 1 "$(count_calls "$MUTATING")"
  clean_work
}

test_an_unnamed_service_account_is_named() {
  new_work
  steady_state
  homeserver GET "$SERVICE_NAME_PATH" 200 '{"displayname":"matrix-service"}'
  homeserver PUT "$SERVICE_NAME_PATH" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "a stale service name exits 0" 0 "$RUN_STATUS"
  assert_eq "the service account is named for the suite" 1 "$(count_calls '^PUT /_matrix/client/v3/profile/%40matrix-service%3Achat.example.com/displayname body={"displayname":"Example"}')"
  assert_eq "only the name changes" 1 "$(count_calls "$MUTATING")"
  clean_work
}

test_a_missing_service_name_is_set() {
  new_work
  steady_state
  homeserver GET "$SERVICE_NAME_PATH" 404 '{"errcode":"M_NOT_FOUND"}'
  homeserver PUT "$SERVICE_NAME_PATH" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "an unset service name is set" 1 "$(count_calls '^PUT .*/displayname ')"
  clean_work
}

test_an_unreadable_room_name_fails_the_tick() {
  new_work
  steady_state
  homeserver GET "$ROOM_NAME_PATH" 500 '{"errcode":"M_UNKNOWN"}'
  accounts alice:true bob:false carol:false matrix-service:true
  run_script matrix-reconcile.sh
  assert_eq "a name read that fails fails the tick" 1 "$RUN_STATUS"
  assert_eq "it mutates nothing" 0 "$(count_calls "$MUTATING")"
  clean_work
}

test_first_run_registers_creates_room_and_joins() {
  new_work
  steady_state
  rm "$WORK/data/service-token"
  homeserver GET /_synapse/admin/v1/register 200 '{"nonce":"n1"}'
  homeserver POST /_synapse/admin/v1/register 200 '{"access_token":"tok-new"}'
  homeserver GET "/_matrix/client/v3/directory/room/%23everyone%3A$SERVER" 404 '{"errcode":"M_NOT_FOUND"}'
  homeserver POST /_matrix/client/v3/createRoom 200 '{"room_id":"!r:x"}'
  homeserver POST "/_synapse/admin/v1/join/%23everyone%3A$SERVER" 200 '{}'
  homeserver GET /_matrix/client/v3/account/whoami 200 "{\"user_id\":\"$SERVICE_ID\"}"
  run_script matrix-reconcile.sh
  assert_eq "first run exits 0" 0 "$RUN_STATUS"
  assert_eq "first run keeps the token" tok-new "$(cat "$WORK/data/service-token")"
  assert_eq "first run limits the token file to its owner" 1 "$(find "$WORK/data/service-token" -perm 600 | wc -l | tr -d ' ')"
  assert_eq "first run registers once" 1 "$(count_calls '^POST /_synapse/admin/v1/register ')"
  assert_eq "first run creates the room once" 1 "$(count_calls '^POST /_matrix/client/v3/createRoom ')"
  assert_eq "first run joins alice and bob" 2 "$(count_calls '^POST /_synapse/admin/v1/join/')"
  assert_eq "first run leaves the service account out of the joins" 0 "$(count_calls 'join/.*matrix-service')"
  clean_work
}

# The registration is accepted only with the HMAC the homeserver recomputes.
test_registration_signs_the_nonce_and_names() {
  new_work
  steady_state
  rm "$WORK/data/service-token"
  printf 'shared-secret' >"$WORK/etc/registration_secret"
  homeserver GET /_synapse/admin/v1/register 200 '{"nonce":"n1"}'
  homeserver POST /_synapse/admin/v1/register 200 '{"access_token":"tok-new"}'
  run_script matrix-reconcile.sh
  _signed_body="$(grep '^POST /_synapse/admin/v1/register ' "$CALLS" | sed 's/^[^ ]* [^ ]* body=//')"
  _signed_password="$(printf '%s' "$_signed_body" | jq -r .password)"
  _signed_want="$(printf '%s\000%s\000%s\000admin' n1 matrix-service "$_signed_password" | openssl dgst -sha1 -hmac shared-secret | awk '{ print $NF }')"
  assert_eq "registration sends the HMAC over nonce, user, password and admin" "$_signed_want" "$(printf '%s' "$_signed_body" | jq -r .mac)"
  assert_eq "registration asks for admin" true "$(printf '%s' "$_signed_body" | jq -r .admin)"
  assert_eq "registration names the service account" matrix-service "$(printf '%s' "$_signed_body" | jq -r .username)"
  clean_work
}

test_deleted_person_is_deactivated() {
  new_work
  steady_state
  accounts alice:true bob:false carol:false matrix-service:true
  homeserver POST "/_synapse/admin/v1/deactivate/%40carol%3A$SERVER" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "deactivation exits 0" 0 "$RUN_STATUS"
  assert_eq "carol is deactivated without erasing" 1 "$(count_calls '^POST /_synapse/admin/v1/deactivate/%40carol%3Achat.example.com body={"erase": false}')"
  assert_eq "only carol changes" 1 "$(count_calls "$MUTATING")"
  clean_work
}

test_disabled_person_is_deactivated() {
  new_work
  steady_state
  printf '{"Users":[{"Username":"alice","Enabled":true},{"Username":"bob","Enabled":false}]}' >"$FIXTURES/cognito-list-users.json"
  homeserver POST "/_synapse/admin/v1/deactivate/%40bob%3A$SERVER" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "a disabled person is deactivated" 1 "$(count_calls '^POST /_synapse/admin/v1/deactivate/%40bob%3A')"
  clean_work
}

test_admin_follows_the_group() {
  new_work
  steady_state
  cognito_admins bob
  homeserver PUT "/_synapse/admin/v2/users/%40alice%3A$SERVER" 200 '{}'
  homeserver PUT "/_synapse/admin/v2/users/%40bob%3A$SERVER" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "alice loses admin" 1 "$(count_calls '^PUT /_synapse/admin/v2/users/%40alice%3Achat.example.com body={"admin": false}')"
  assert_eq "bob gains admin" 1 "$(count_calls '^PUT /_synapse/admin/v2/users/%40bob%3Achat.example.com body={"admin": true}')"
  clean_work
}

test_handles_match_regardless_of_case() {
  new_work
  steady_state
  cognito_users Alice BOB
  cognito_admins Alice
  run_script matrix-reconcile.sh
  assert_eq "a differently cased handle is the same person" 0 "$(count_calls "$MUTATING")"
  clean_work
}

test_service_account_is_never_touched() {
  new_work
  steady_state
  cognito_admins
  run_script matrix-reconcile.sh
  assert_eq "alice loses admin, the service account does not" 1 "$(count_calls "$MUTATING")"
  assert_eq "no admin action names the service account" 0 "$(count_calls '/(deactivate|users|join)/.*matrix-service')"
  clean_work
}

test_empty_pool_changes_nothing() {
  new_work
  steady_state
  cognito_users
  run_script matrix-reconcile.sh
  assert_eq "an empty pool fails the tick" 1 "$RUN_STATUS"
  assert_eq "an empty pool mutates nothing" 0 "$(count_calls "$MUTATING")"
  clean_work
}

test_unreadable_pool_changes_nothing() {
  new_work
  steady_state
  : >"$FIXTURES/fail-cognito-idp-list-users"
  run_script matrix-reconcile.sh
  assert_eq "a pool read that fails fails the tick" 1 "$RUN_STATUS"
  assert_eq "a pool read that fails mutates nothing" 0 "$(count_calls "$MUTATING")"
  clean_work
}

test_unreadable_admin_group_changes_nothing() {
  new_work
  steady_state
  accounts alice:true bob:false carol:false
  : >"$FIXTURES/fail-cognito-idp-list-users-in-group"
  run_script matrix-reconcile.sh
  assert_eq "a group read that fails fails the tick" 1 "$RUN_STATUS"
  assert_eq "a group read that fails mutates nothing" 0 "$(count_calls "$MUTATING")"
  clean_work
}

test_rejected_token_fails_with_guidance() {
  new_work
  steady_state
  homeserver GET /_matrix/client/v3/account/whoami 401 '{"errcode":"M_UNKNOWN_TOKEN"}'
  run_script matrix-reconcile.sh
  assert_eq "a rejected token fails the tick" 1 "$RUN_STATUS"
  assert_eq "it points at the README" 1 "$(printf '%s\n' "$RUN_OUT" | grep -c 'see Operations in the README' || true)"
  assert_eq "a rejected token registers nothing" 0 "$(count_calls '^GET /_synapse/admin/v1/register')"
  clean_work
}

test_unregistrable_service_account_fails() {
  new_work
  steady_state
  rm "$WORK/data/service-token"
  homeserver GET /_synapse/admin/v1/register 200 '{"nonce":"n1"}'
  homeserver POST /_synapse/admin/v1/register 400 '{"errcode":"M_USER_IN_USE"}'
  run_script matrix-reconcile.sh
  assert_eq "an account that exists without its token fails the tick" 1 "$RUN_STATUS"
  assert_eq "it names the answer" 1 "$(printf '%s\n' "$RUN_OUT" | grep -c 'M_USER_IN_USE' || true)"
  assert_eq "it keeps no token" 0 "$([ -e "$WORK/data/service-token" ] && echo 1 || echo 0)"
  clean_work
}

test_homeserver_down_fails_after_waiting() {
  new_work
  steady_state
  : >"$FIXTURES/fail"
  run_script matrix-reconcile.sh
  assert_eq "a homeserver that never answers fails the tick" 1 "$RUN_STATUS"
  assert_eq "it waited" 29 "$(count_calls '^sleep 2$')"
  clean_work
}

test_failed_change_fails_the_tick() {
  new_work
  steady_state
  accounts alice:true bob:false carol:false
  homeserver POST "/_synapse/admin/v1/deactivate/%40carol%3A$SERVER" 500 '{"errcode":"M_UNKNOWN"}'
  run_script matrix-reconcile.sh
  assert_eq "a change the homeserver refuses fails the tick" 1 "$RUN_STATUS"
  clean_work
}

test_pages_of_accounts_are_followed() {
  new_work
  steady_state
  homeserver GET '/_synapse/admin/v2/users?deactivated=false&limit=100' 200 \
    "{\"users\":[{\"name\":\"@alice:$SERVER\",\"admin\":true}],\"next_token\":\"100\"}"
  homeserver GET '/_synapse/admin/v2/users?deactivated=false&limit=100&from=100' 200 \
    "{\"users\":[{\"name\":\"@bob:$SERVER\",\"admin\":false},{\"name\":\"@carol:$SERVER\",\"admin\":false}],\"next_token\":null}"
  homeserver POST "/_synapse/admin/v1/deactivate/%40carol%3A$SERVER" 200 '{}'
  run_script matrix-reconcile.sh
  assert_eq "the second page is read" 1 "$(count_calls 'from=100')"
  assert_eq "an account on the second page is deactivated" 1 "$(count_calls '^POST /_synapse/admin/v1/deactivate/%40carol')"
  clean_work
}

main() {
  test_steady_state_changes_nothing
  test_a_stale_room_name_is_renamed
  test_an_unnamed_service_account_is_named
  test_a_missing_service_name_is_set
  test_an_unreadable_room_name_fails_the_tick
  test_first_run_registers_creates_room_and_joins
  test_registration_signs_the_nonce_and_names
  test_deleted_person_is_deactivated
  test_disabled_person_is_deactivated
  test_admin_follows_the_group
  test_handles_match_regardless_of_case
  test_service_account_is_never_touched
  test_empty_pool_changes_nothing
  test_unreadable_pool_changes_nothing
  test_unreadable_admin_group_changes_nothing
  test_rejected_token_fails_with_guidance
  test_unregistrable_service_account_fails
  test_homeserver_down_fails_after_waiting
  test_failed_change_fails_the_tick
  test_pages_of_accounts_are_followed
  finish
}

main "$@"
