#!/bin/sh
# Polls IMDSv2 for the EC2 Spot interruption notice (issued about 2 minutes
# before reclaim) and, on notice, cleanly stops tuwunel.service so the data
# volume is quiescent when EC2 reclaims the instance. The volume stays attached
# to the dying instance and is reattached by the replacement, so there is no
# other drain work. Covers Spot reclaims only: ASG terminations (instance
# refresh, scale-in) do not emit this notice.
#
# Installed by boot as /usr/local/bin/matrix-spot-drain, run by
# matrix-spot-drain.service.
set -eu

readonly IMDS="${IMDS:-http://169.254.169.254/latest}"
readonly POLL_SECONDS="${POLL_SECONDS:-5}"
readonly DRAIN_MARKER="${DRAIN_MARKER:-/run/matrix-drained}"

log() {
  # stdout lands in the journal via the unit.
  echo "[spot-drain] $*"
}

imds_token() {
  curl -sf -m 2 -X PUT "$IMDS/api/token" \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 21600"
}

drain() {
  log "Spot interruption notice received; stopping tuwunel..."
  # Written before the stop so a converge tick that sees the unit stopped does
  # not start it again.
  : >"$DRAIN_MARKER" || log "could not write $DRAIN_MARKER; stopping anyway"
  systemctl stop tuwunel || log "systemctl stop failed; syncing anyway"
  sync
  log "Drain complete."
}

main() {
  _main_code=""
  _main_token=""
  log "Watching $IMDS/meta-data/spot/instance-action every ${POLL_SECONDS}s..."
  while :; do
    if [ -z "$_main_token" ]; then
      _main_token="$(imds_token)" || _main_token=""
    fi
    if [ -n "$_main_token" ]; then
      _main_code="$(curl -s -o /dev/null -w '%{http_code}' -m 2 \
        -H "X-aws-ec2-metadata-token: $_main_token" \
        "$IMDS/meta-data/spot/instance-action")" || _main_code=000
      case "$_main_code" in
      200)
        drain
        return 0
        ;;
      401) _main_token="" ;; # Token expired; refetch next loop.
      esac
    fi
    sleep "$POLL_SECONDS"
  done
}

main "$@"
