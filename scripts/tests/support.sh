#!/bin/sh
# Scratch environment for the instance script tests: a work directory, the stub
# commands first on PATH, and helpers to set fixtures and run a script from
# build/instance. Sourced after lib.sh. TEST_SHELL picks the shell that runs the
# scripts (default sh).
# shellcheck shell=sh

SUPPORT_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
STUBS="$SUPPORT_DIR/stubs"
INSTANCE_DIR="$SUPPORT_DIR/../../build/instance"

# Starts a clean scratch directory and exports where the stubs read and log.
new_work() {
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/matrix-test.XXXXXX")"
  FIXTURES="$WORK/fixtures"
  CALLS="$WORK/calls"
  mkdir -p "$FIXTURES/s3" "$WORK/etc" "$WORK/data" "$WORK/opt"
  : >"$CALLS"
  export FIXTURES CALLS
  write_env
}

clean_work() {
  rm -rf "$WORK"
}

# The settings boot writes for the scripts.
write_env() {
  cat >"$WORK/etc/instance.env" <<EOF
REGION='ca-central-1'
BUCKET='delivery-bucket'
USER_POOL_ID='ca-central-1_Example'
CLIENT_ID='client-1'
ADMIN_GROUP='admins'
SERVER_NAME='chat.example.com'
ROOM_ALIAS='everyone'
ROOM_NAME='Everyone'
SERVICE_NAME='Example'
DATA_DIR='$WORK/data'
APP_PORT='8008'
ALARM_TOPIC='arn:aws:sns:ca-central-1:123456789012:alarms'
EOF
}

# fixture KEY STATUS [BODY]: what the fake homeserver answers.
fixture() {
  printf '%s' "$2" >"$FIXTURES/$1.status"
  [ "$#" -lt 3 ] || printf '%s' "$3" >"$FIXTURES/$1.body"
}

# run_script NAME [ARG...]: runs build/instance/NAME; sets RUN_STATUS and RUN_OUT.
# shellcheck disable=SC2034 # read by the tests that source this file
run_script() {
  _run_script_name="$1"
  shift
  RUN_STATUS=0
  RUN_OUT="$(PATH="$STUBS:$PATH" CONFIG_DIR="$WORK/etc" OPT_DIR="$WORK/opt" LIB_DIR="$INSTANCE_DIR" \
    LOCK_FILE="$WORK/lock" DRAIN_MARKER="$WORK/drained" STAMP_DIR="$WORK" TMPDIR="$WORK" \
    "${TEST_SHELL:-sh}" "$INSTANCE_DIR/$_run_script_name" "$@" 2>&1)" || RUN_STATUS=$?
}

# count_calls REGEX: how many logged calls match.
count_calls() {
  grep -cE -- "$1" "$CALLS" || true
}

# homeserver METHOD PATH STATUS [BODY]: what the fake homeserver answers.
homeserver() {
  _homeserver_key="$1$(printf '%s' "$2" | tr -c 'A-Za-z0-9' _)"
  shift 2
  fixture "$_homeserver_key" "$@"
}

# sequence METHOD PATH STATUS...: the statuses the fake homeserver answers to the
# first, second, ... request; later requests get the last.
sequence() {
  _sequence_key="$1$(printf '%s' "$2" | tr -c 'A-Za-z0-9' _)"
  shift 2
  _sequence_n=0
  for _sequence_status in "$@"; do
    _sequence_n=$((_sequence_n + 1))
    printf '%s' "$_sequence_status" >"$FIXTURES/$_sequence_key.status.$_sequence_n"
  done
  printf '%s' "$_sequence_status" >"$FIXTURES/$_sequence_key.status"
}
