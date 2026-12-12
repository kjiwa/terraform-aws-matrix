#!/bin/sh
# Tests build/instance/matrix-notify.sh against stub commands.
set -eu

HERE="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"
# shellcheck source=support.sh
. "$HERE/support.sh"

readonly UNIT="matrix-converge.service"

test_failure_is_published() {
  new_work
  run_script matrix-notify.sh "$UNIT"
  assert_eq "a report exits 0" 0 "$RUN_STATUS"
  assert_eq "it publishes to the topic" 1 "$(count_calls '^aws sns publish --topic-arn arn:aws:sns:ca-central-1:123456789012:alarms --region ca-central-1')"
  assert_eq "it names the unit" 1 "$(count_calls "--subject matrix: $UNIT failed")"
  clean_work
}

test_repeat_report_is_quiet() {
  new_work
  run_script matrix-notify.sh "$UNIT"
  run_script matrix-notify.sh "$UNIT"
  assert_eq "a repeat exits 0" 0 "$RUN_STATUS"
  assert_eq "a repeat is not published" 1 "$(count_calls '^aws sns publish')"
  clean_work
}

test_another_unit_is_reported() {
  new_work
  run_script matrix-notify.sh "$UNIT"
  run_script matrix-notify.sh matrix-reconcile.service
  assert_eq "each unit is reported once" 2 "$(count_calls '^aws sns publish')"
  clean_work
}

test_publish_failure_fails() {
  new_work
  : >"$FIXTURES/fail-sns-publish"
  run_script matrix-notify.sh "$UNIT"
  assert_eq "a publish that fails fails the report" 1 "$RUN_STATUS"
  assert_eq "a failed publish is retried by the next report" 0 "$([ -e "$WORK/matrix-notified-$UNIT" ] && echo 1 || echo 0)"
  clean_work
}

test_unit_is_required() {
  new_work
  run_script matrix-notify.sh
  assert_eq "no unit is a usage error" 2 "$RUN_STATUS"
  clean_work
}

main() {
  test_failure_is_published
  test_repeat_report_is_quiet
  test_another_unit_is_reported
  test_publish_failure_fails
  test_unit_is_required
  finish
}

main "$@"
