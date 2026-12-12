#!/bin/sh
# Tests build/instance/matrix-spot-drain.sh against a fake IMDS and stub commands.
set -eu

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=support.sh
. "$HERE/support.sh"

readonly NOTICE=/latest/meta-data/spot/instance-action
readonly TOKEN=/latest/api/token

test_notice_stops_the_service() {
  new_work
  homeserver PUT "$TOKEN" 200 imds-token
  homeserver GET "$NOTICE" 200 '{"action":"terminate"}'
  run_script matrix-spot-drain.sh
  assert_eq "a notice exits 0" 0 "$RUN_STATUS"
  assert_eq "the service is stopped" 1 "$(count_calls '^systemctl stop tuwunel$')"
  assert_eq "the volume is flushed" 1 "$(count_calls '^sync$')"
  assert_eq "the drain is marked" 1 "$([ -e "$WORK/drained" ] && echo 1 || echo 0)"
  assert_eq "the notice is asked for with the token" 1 "$(count_calls 'GET /latest/meta-data/spot/instance-action')"
  clean_work
}

test_no_notice_keeps_polling() {
  new_work
  homeserver PUT "$TOKEN" 200 imds-token
  sequence GET "$NOTICE" 404 404 200
  run_script matrix-spot-drain.sh
  assert_eq "it drains once the notice comes" 0 "$RUN_STATUS"
  assert_eq "it polled three times" 3 "$(count_calls 'GET /latest/meta-data/spot/instance-action')"
  assert_eq "it waited between polls" 2 "$(count_calls '^sleep 5$')"
  assert_eq "it stopped nothing before the notice" 1 "$(count_calls '^systemctl stop')"
  clean_work
}

test_expired_token_is_fetched_again() {
  new_work
  homeserver PUT "$TOKEN" 200 imds-token
  sequence GET "$NOTICE" 401 200
  run_script matrix-spot-drain.sh
  assert_eq "an expired token is replaced" 2 "$(count_calls '^PUT /latest/api/token')"
  assert_eq "it then drains" 1 "$(count_calls '^systemctl stop tuwunel$')"
  clean_work
}

test_unreachable_imds_does_not_drain() {
  new_work
  sequence PUT "$TOKEN" 500 500 200
  sequence GET "$NOTICE" 200
  run_script matrix-spot-drain.sh
  assert_eq "it retries the token" 3 "$(count_calls '^PUT /latest/api/token')"
  assert_eq "it drains once it can ask" 1 "$(count_calls '^systemctl stop tuwunel$')"
  clean_work
}

main() {
  test_notice_stops_the_service
  test_no_notice_keeps_polling
  test_expired_token_is_fetched_again
  test_unreachable_imds_does_not_drain
  finish
}

main "$@"
