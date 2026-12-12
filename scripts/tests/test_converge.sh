#!/bin/sh
# Tests build/instance/matrix-converge.sh against a fake S3, a fake Cognito and
# stub commands.
set -eu

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=support.sh
. "$HERE/support.sh"

readonly CLIENT_SECRET="cognito-client-secret"

# publish_release LABEL [BODY]: an artifact whose binary prints LABEL, and the
# pointer that names it. BODY replaces the binary's script.
publish_release() {
  mkdir -p "$FIXTURES/s3/artifacts"
  printf '%s\n' "${2:-#!/bin/sh
echo tuwunel $1}" >"$WORK/tuwunel"
  chmod 0755 "$WORK/tuwunel"
  gzip -c "$WORK/tuwunel" >"$FIXTURES/s3/artifacts/tuwunel-$1.gz"
  _publish_sum="$(shasum -a 256 "$FIXTURES/s3/artifacts/tuwunel-$1.gz")"
  RELEASE_SHA="${_publish_sum%% *}"
  printf '{"artifact_key":"artifacts/tuwunel-%s.gz","sha256":"%s"}' "$1" "$RELEASE_SHA" >"$FIXTURES/s3/artifacts/current.json"
}

# A deployment with one release and its configuration published.
published() {
  new_work
  publish_release one
  mkdir -p "$FIXTURES/s3/config"
  printf 'server_name = "chat.example.com"\n' >"$FIXTURES/s3/config/tuwunel.toml"
  printf '%s' "$CLIENT_SECRET" >"$FIXTURES/client-secret"
}

settled() {
  published
  run_script matrix-converge.sh
  : >"$FIXTURES/active"
  : >"$CALLS"
}

test_first_tick_installs_and_starts() {
  published
  run_script matrix-converge.sh
  assert_eq "first tick exits 0" 0 "$RUN_STATUS"
  assert_eq "the release is current" "$WORK/opt/$RELEASE_SHA" "$(readlink "$WORK/opt/current")"
  assert_eq "the binary is installed and runs" "tuwunel one" "$("$WORK/opt/current/tuwunel")"
  assert_eq "the config is installed" 'server_name = "chat.example.com"' "$(cat "$WORK/etc/tuwunel.toml")"
  assert_eq "the client secret comes from Cognito" "$CLIENT_SECRET" "$(cat "$WORK/etc/client_secret")"
  assert_eq "a registration secret exists" 64 "$(wc -c <"$WORK/etc/registration_secret" | tr -d ' ')"
  assert_eq "the secrets are not world readable" 0 \
    "$(find "$WORK/etc/client_secret" "$WORK/etc/registration_secret" -perm -004 | wc -l | tr -d ' ')"
  assert_eq "the service is enabled" 1 "$(count_calls '^systemctl enable tuwunel.service$')"
  assert_eq "the service is restarted once" 1 "$(count_calls '^systemctl restart tuwunel.service$')"
  assert_eq "the secret is in no argument list" 0 "$(grep -c "$CLIENT_SECRET" "$CALLS" || true)"
  clean_work
}

test_settled_tick_does_nothing() {
  settled
  _before="$(cat "$WORK/etc/registration_secret")"
  run_script matrix-converge.sh
  assert_eq "a settled tick exits 0" 0 "$RUN_STATUS"
  assert_eq "a settled tick does not restart" 0 "$(count_calls '^systemctl (restart|start)')"
  assert_eq "a settled tick downloads no artifact" 0 "$(count_calls 'artifacts/tuwunel-')"
  assert_eq "the registration secret is kept" "$_before" "$(cat "$WORK/etc/registration_secret")"
  clean_work
}

test_changed_config_restarts() {
  settled
  printf 'server_name = "other.example.com"\n' >"$FIXTURES/s3/config/tuwunel.toml"
  run_script matrix-converge.sh
  assert_eq "the new config is installed" 'server_name = "other.example.com"' "$(cat "$WORK/etc/tuwunel.toml")"
  assert_eq "a changed config restarts" 1 "$(count_calls '^systemctl restart tuwunel.service$')"
  clean_work
}

test_rotated_client_secret_restarts() {
  settled
  printf 'rotated' >"$FIXTURES/client-secret"
  run_script matrix-converge.sh
  assert_eq "the rotated secret is installed" rotated "$(cat "$WORK/etc/client_secret")"
  assert_eq "a rotated secret restarts" 1 "$(count_calls '^systemctl restart tuwunel.service$')"
  clean_work
}

test_restart_survives_a_failed_tick() {
  settled
  printf 'server_name = "other.example.com"\n' >"$FIXTURES/s3/config/tuwunel.toml"
  : >"$FIXTURES/fail-cognito-idp-describe-user-pool-client"
  run_script matrix-converge.sh
  assert_eq "the tick fails" 1 "$RUN_STATUS"
  assert_eq "no restart yet" 0 "$(count_calls '^systemctl restart')"
  rm -f "$FIXTURES/fail-cognito-idp-describe-user-pool-client"
  run_script matrix-converge.sh
  assert_eq "the next tick restarts" 1 "$(count_calls '^systemctl restart tuwunel.service$')"
  run_script matrix-converge.sh
  assert_eq "and only once" 1 "$(count_calls '^systemctl restart tuwunel.service$')"
  clean_work
}

test_new_release_switches_and_prunes() {
  settled
  _first="$RELEASE_SHA"
  publish_release two
  _second="$RELEASE_SHA"
  run_script matrix-converge.sh
  publish_release three
  _third="$RELEASE_SHA"
  run_script matrix-converge.sh
  assert_eq "the newest release is current" "$WORK/opt/$_third" "$(readlink "$WORK/opt/current")"
  assert_eq "the one it replaced is kept" 1 "$([ -d "$WORK/opt/$_second" ] && echo 1 || echo 0)"
  assert_eq "the one before is pruned" 0 "$([ -d "$WORK/opt/$_first" ] && echo 1 || echo 0)"
  assert_eq "each switch restarts" 2 "$(count_calls '^systemctl restart tuwunel.service$')"
  clean_work
}

test_stopped_service_is_started() {
  settled
  rm "$FIXTURES/active"
  run_script matrix-converge.sh
  assert_eq "a stopped service is started" 1 "$(count_calls '^systemctl start tuwunel.service$')"
  assert_eq "it is not restarted" 0 "$(count_calls '^systemctl restart')"
  clean_work
}

test_drain_leaves_the_service_alone() {
  settled
  : >"$WORK/drained"
  printf 'server_name = "other.example.com"\n' >"$FIXTURES/s3/config/tuwunel.toml"
  run_script matrix-converge.sh
  assert_eq "a drain tick exits 0" 0 "$RUN_STATUS"
  assert_eq "a drain tick leaves the service alone" 0 "$(count_calls '^systemctl (restart|start|enable)')"
  clean_work
}

test_checksum_mismatch_keeps_the_previous_release() {
  settled
  _kept="$(readlink "$WORK/opt/current")"
  publish_release two
  printf '{"artifact_key":"artifacts/tuwunel-two.gz","sha256":"%s"}' "$(printf '0%.0s' $(seq 1 64))" >"$FIXTURES/s3/artifacts/current.json"
  run_script matrix-converge.sh
  assert_eq "a checksum mismatch fails the tick" 1 "$RUN_STATUS"
  assert_eq "the previous release stays current" "$_kept" "$(readlink "$WORK/opt/current")"
  assert_eq "the service is not touched" 0 "$(count_calls '^systemctl (restart|start)')"
  clean_work
}

test_binary_that_does_not_run_is_not_installed() {
  published
  publish_release broken '#!/bin/sh
exit 1'
  run_script matrix-converge.sh
  assert_eq "a binary that fails fails the tick" 1 "$RUN_STATUS"
  assert_eq "nothing is made current" 0 "$([ -e "$WORK/opt/current" ] && echo 1 || echo 0)"
  assert_eq "the service is not started" 0 "$(count_calls '^systemctl (restart|start)')"
  clean_work
}

test_cognito_failure_changes_nothing() {
  settled
  publish_release two
  : >"$FIXTURES/fail-cognito-idp-describe-user-pool-client"
  _kept="$(readlink "$WORK/opt/current")"
  run_script matrix-converge.sh
  assert_eq "a Cognito failure fails the tick" 1 "$RUN_STATUS"
  assert_eq "the release does not switch" "$_kept" "$(readlink "$WORK/opt/current")"
  assert_eq "the service is not restarted" 0 "$(count_calls '^systemctl restart')"
  clean_work
}

test_client_without_a_secret_fails() {
  settled
  printf 'None' >"$FIXTURES/client-secret"
  run_script matrix-converge.sh
  assert_eq "a client with no secret fails the tick" 1 "$RUN_STATUS"
  assert_eq "the installed secret is kept" "$CLIENT_SECRET" "$(cat "$WORK/etc/client_secret")"
  clean_work
}

test_missing_pointer_fails() {
  published
  rm "$FIXTURES/s3/artifacts/current.json"
  run_script matrix-converge.sh
  assert_eq "a missing pointer fails the tick" 1 "$RUN_STATUS"
  assert_eq "nothing is started" 0 "$(count_calls '^systemctl')"
  clean_work
}

main() {
  test_first_tick_installs_and_starts
  test_settled_tick_does_nothing
  test_changed_config_restarts
  test_rotated_client_secret_restarts
  test_restart_survives_a_failed_tick
  test_new_release_switches_and_prunes
  test_stopped_service_is_started
  test_drain_leaves_the_service_alone
  test_checksum_mismatch_keeps_the_previous_release
  test_binary_that_does_not_run_is_not_installed
  test_cognito_failure_changes_nothing
  test_client_without_a_secret_fails
  test_missing_pointer_fails
  finish
}

main "$@"
