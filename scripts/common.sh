#!/bin/sh
# Shared helpers for operator scripts. Sourcing scripts set LOG_PREFIX before
# sourcing. Callers own `set -eu`. Functions keep state in _func_var globals
# because POSIX sh has no `local`.
# shellcheck shell=sh

log() { printf '%s\n' "[${LOG_PREFIX:-script}] $*" >&2; }

die() {
  printf '%s\n' "[${LOG_PREFIX:-script}] ERROR: $*" >&2
  exit 1
}

require() {
  for _require_tool in "$@"; do
    command -v "$_require_tool" >/dev/null 2>&1 || die "missing required tool: $_require_tool"
  done
}

# Prints the caller's header comment (line 2 to the first non-comment line).
# $0 is the sourcing script, not this file.
usage() {
  awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0" >&2
  exit 2
}
