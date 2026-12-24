# shellcheck shell=bash
# signal_stream_problems CONTAINER [OLD_IMAGE...]: the stream rule of D503-570 (installer/clouve-signal.sh) over a
# container's whole log, from its first start on:
#   on its stdout, signal lines only: the upgrade's [clouve-upgrade] lines, the install gate's STOPPED lines, the wait
#   lines that Clouve's site-stopped alert counts, and the tests' own [clouve-test] marks (tests/lib/docker-log-wait.sh);
#   on its stderr, none of the lines an alert counts (a FAILED line, a STOPPED line, or one of the wait lines), and
#   none of the writer's own notes (installer/clouve-signal.sh): a line LOST, a line dropped for want of a tag, or a
#   writer that didn't start.
# Prints each line that breaks the rule, after the stream it is on ("stdout: ..." or "stderr: ..."), and nothing when
# the log keeps it. It reads the log once Docker has copied everything printed so far (docker_log_whole in
# tests/lib/docker-log-wait.sh, which the test or its library sources): a line that isn't there yet would pass for a
# line that was never printed (D503-1338). A log that couldn't be read whole is a problem of its own ("log: ...").
# Status 2, and nothing printed, when there is no such container or it runs one of the OLD_IMAGEs: an
# image from before the writer, which an upgrade case starts first, or was made before SIGNAL_STREAM_SINCE (seconds
# since 1970, set when this file is sourced: a leftover of an earlier run). The LimeSurvey and SuiteCRM tests call it,
# through their libraries' stream_check, before they remove a container. Needs docker and grep; the pipes go to greps
# that read their whole input.
SIGNAL_COUNTED='^\[(clouve-upgrade\] FAILED |clouve-start\] STOPPED |limesurvey\] LimeSurvey is not started\. The container stays up|suitecrm\] SuiteCRM is not started\. The container stays up)'
SIGNAL_ALLOWED='^\[(clouve-upgrade|clouve-start|clouve-test)\] '
SIGNAL_STREAM_SINCE="${SIGNAL_STREAM_SINCE:-$(date +%s)}"
signal_stream_problems() {
  local c="$1" id old made out err
  shift
  id="$(docker inspect -f '{{.Image}}' "$c" 2>/dev/null)" || return 2
  made="$(date -d "$(docker inspect -f '{{.Created}}' "$c" 2>/dev/null)" +%s 2>/dev/null)" || return 2
  [ "$made" -ge "$SIGNAL_STREAM_SINCE" ] || return 2
  for old in "$@"; do
    [ -n "$old" ] && [ "$id" = "$(docker image inspect -f '{{.Id}}' "$old" 2>/dev/null)" ] && return 2
  done
  if ! docker_log_whole "$c"; then
    echo "log: it couldn't be read whole, so nothing shows which lines aren't in it"
    return 0
  fi
  # The x keeps the empty lines at stdout's end, which $( ) drops and the rule doesn't allow.
  # docker logs: each stream alone, after the whole read
  if ! out="$(docker logs "$c" 2>/dev/null && printf x)" ||
    # docker logs: the same for stderr
    ! err="$(docker logs "$c" 2>&1 >/dev/null)"; then
    echo "log: its stdout and stderr couldn't be read on their own"
    return 0
  fi
  printf '%s' "${out%x}" | grep -Ev -- "$SIGNAL_COUNTED|$SIGNAL_ALLOWED" | sed 's/^/stdout: /'
  grep -E -- "$SIGNAL_COUNTED|^\[clouve-signal\] " <<< "$err" | sed 's/^/stderr: /'
  return 0
}
