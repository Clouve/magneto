# shellcheck shell=bash
# docker_log_unmark [MARK]: copies its stdin without the marks (without MARK alone when it is given). A mark's own line
# goes. A line that wasn't finished when the mark was written shares its line in Docker's log with the mark: that text
# stays, since it may be the line a test looks for (D503-1339).
docker_log_unmark() {
  local mark="\[clouve-test\] ${1:-clouve-test-log-mark-[0-9]+-[0-9]+} std(out|err)"
  LC_ALL=C sed -E "/^$mark\$/d; s/$mark//g"
}

# docker_log_caught_up CONTAINER SINCE [SECONDS]: reads CONTAINER's log from SINCE (a time docker logs --since takes;
# empty: the whole log) once Docker has copied everything its processes printed so far, into DOCKER_LOG.
#
# Docker copies a container's stdout and stderr into its log on its own, each stream in order. A read made the moment
# the app answers can come before lines the start printed are in the log: the Gibbon root-path test once missed its
# reap line that way under load (D503-2(c)). So this writes one mark line into each of the container's two streams and
# reads the log until both marks are there, each on its own stream: everything printed before them is there too.
# The stdout mark goes where the container's signal lines go (D503-570): through the signal writer's FIFO,
# /run/clouve-signal/lines, as root, in a container that has one (installer/clouve-signal.sh), as "[clouve-test] <mark>
# stdout", a line the writer copies. In a container without one it goes to /proc/1/fd/1 as PID 1's own user. The
# stderr mark goes to /proc/1/fd/2 the same way. A stdout mark that reaches the log on stderr (an entrypoint that moved
# its stdout to stderr and runs no writer) proves nothing about stdout, so that read fails. The marks are left out of
# DOCKER_LOG, which holds both streams. It returns 1, with a line that says why, when the marks can't be written,
# don't show within SECONDS (default DOCKER_LOG_WAIT_SECONDS, else 60) or show on the wrong stream; DOCKER_LOG then
# holds the last read.
# The marks stay in the container's own log: a later read sees them. They go wherever PID 1's stderr and the stdout
# above point: a PID 1 that sent them to a file would get the marks in that file, and no read would find them (no
# magneto image does that today). Each docker exec is bounded by SECONDS too, with timeout where the machine has it,
# so a write into a stream nobody drains can't hang the test. Needs sh in the container (a running one), and dd for
# the FIFO.
# On success DOCKER_LOG_LINES is how many lines the log had in that read, the marks' included.
# tests/docker-log-wait.test.sh tests it with a fake docker.

docker_log_caught_up() {
  local c="$1" since="$2" limit="${3:-${DOCKER_LOG_WAIT_SECONDS:-60}}" mark uid deadline rc=0 since_args=() bound=()
  local fifo=/run/clouve-signal/lines how out
  [ -z "$since" ] || since_args=(--since "$since")
  ! command -v timeout > /dev/null || bound=(timeout "$limit")
  mark="clouve-test-log-mark-$$-$RANDOM$RANDOM"
  if ${bound[@]+"${bound[@]}"} docker exec -u 0 "$c" test -p "$fifo" > /dev/null 2>&1; then
    how="through the signal writer"
    ${bound[@]+"${bound[@]}"} docker exec -u 0 "$c" sh -c "printf '%s\\n' '[clouve-test] $mark stdout' | \
dd of=$fifo bs=4096 oflag=nonblock conv=notrunc,nocreat status=none && echo '[clouve-test] $mark stderr' > /proc/1/fd/2" \
      > /dev/null 2>&1 || rc=$?
  else
    how="to PID 1's fd 1"
    uid="$(${bound[@]+"${bound[@]}"} docker exec -u 0 "$c" stat -c %u /proc/1 2> /dev/null)" || uid=""
    [[ "$uid" =~ ^[0-9]+$ ]] || uid=0
    ${bound[@]+"${bound[@]}"} docker exec -u "$uid" "$c" \
      sh -c "echo '[clouve-test] $mark stdout' > /proc/1/fd/1 && echo '[clouve-test] $mark stderr' > /proc/1/fd/2" \
      > /dev/null 2>&1 || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    DOCKER_LOG="$(docker logs ${since_args[@]+"${since_args[@]}"} "$c" 2>&1)"
    if [ "$rc" -eq 124 ] && [ "${#bound[@]}" -gt 0 ]; then
      echo "       (couldn't write a mark into $c's output ($how) within $limit s, so its log may lack the start's" \
        "last lines)"
    else
      echo "       (couldn't write a mark into $c's output ($how), so its log may lack the start's last lines)"
    fi
    return 1
  fi
  deadline=$((SECONDS + limit))
  while :; do
    DOCKER_LOG="$(docker logs ${since_args[@]+"${since_args[@]}"} "$c" 2>&1)"
    rc=$?
    if grep -qF "$mark stdout" <<< "$DOCKER_LOG" && grep -qF "$mark stderr" <<< "$DOCKER_LOG"; then
      DOCKER_LOG_LINES="$(grep -c '' <<< "$DOCKER_LOG")"
      DOCKER_LOG="$(docker_log_unmark "$mark" <<< "$DOCKER_LOG")"
      # Each mark on its own stream: the stdout alone, read after both marks are in the log, holds the stdout mark and
      # not the stderr one.
      if ! out="$(docker logs ${since_args[@]+"${since_args[@]}"} "$c" 2> /dev/null)"; then
        echo "       (Docker's log of $c had both marks, but its stdout alone couldn't be read to check where they are)"
        return 1
      fi
      if ! grep -qF "$mark stdout" <<< "$out" || grep -qF "$mark stderr" <<< "$out"; then
        echo "       (the mark written for $c's stdout ($how) reached its log on stderr, so nothing shows that its" \
          "stdout has caught up)"
        return 1
      fi
      return 0
    fi
    [ "$SECONDS" -lt "$deadline" ] || break
    sleep 0.2
  done
  DOCKER_LOG="$(docker_log_unmark "$mark" <<< "$DOCKER_LOG")"
  echo "       (Docker's log of $c didn't show the marks within $limit s; docker logs exited $rc)"
  return 1
}

# For tests that slice a container's log by line count (the lines before a restart, then the lines after them). Both
# print their answer, send docker_log_caught_up's line to stderr, and return its status.
# A count that couldn't be read is no count (D503-188's rule): a count from a failed read, or from a read that lacks
# the marks, would start the slice too early and put an earlier start's lines in it. So docker_log_lines prints nothing
# unless docker_log_caught_up returned 0, and docker_log_after takes only a count: given anything else, it reads
# nothing, prints nothing and returns 1. Every caller then fails on the empty slice or on the status.
# docker_log_lines CONTAINER: how many lines the log has once Docker has copied everything printed so far (the marks
# counted, as a later read has them), so a slice after it holds only what is printed after this call. The count comes
# from the read that held the marks, never from a second docker logs whose failure would count one line.
docker_log_lines() {
  docker_log_caught_up "$1" "" >&2 || return
  echo "$DOCKER_LOG_LINES"
}
# docker_log_after CONTAINER SKIP: the log after its first SKIP lines once Docker has copied everything printed so far,
# without this call's marks (they come after SKIP's lines, so leaving them out moves none of those).
docker_log_after() {
  local rc=0
  if ! [[ "$2" =~ ^(0|[1-9][0-9]*)$ ]]; then    # as docker_log_lines writes one
    echo "       (no line count to slice the log of $1 after, so nothing of it is read)" >&2
    return 1
  fi
  docker_log_caught_up "$1" "" >&2 || rc=$?
  tail -n +"$(($2 + 1))" <<< "$DOCKER_LOG"
  return "$rc"
}
# docker_log_whole CONTAINER [SECONDS]: the container's whole log so far, into DOCKER_LOG: a running container's through
# docker_log_caught_up; a stopped one's as it is, since Docker ends its copy before it says that the container stopped.
# A container that stops during the wait counts as stopped. Returns 1, with the reason on stderr, when the log may lack
# lines: a caller must not take the absence of a line from it.
docker_log_whole() {
  local running
  running="$(docker inspect --format '{{.State.Running}}' "$1" 2> /dev/null)" || running=""
  if [ "$running" = true ]; then
    docker_log_caught_up "$1" "" "${2:-}" >&2 && return 0
    running="$(docker inspect --format '{{.State.Running}}' "$1" 2> /dev/null)" || running=""
  fi
  if [ "$running" != false ]; then
    [ "$running" = true ] || { DOCKER_LOG=""; echo "       (no container $1 to read the log of)" >&2; }
    return 1
  fi
  DOCKER_LOG="$(docker logs "$1" 2>&1)" || { echo "       (docker logs $1 failed)" >&2; return 1; }
  DOCKER_LOG="$(docker_log_unmark <<< "$DOCKER_LOG")"
  return 0
}
# whole_log CONTAINER: docker_log_whole for a test's main shell: a log that couldn't be read whole is a FAIL of the
# test's own (its fail LABEL). Not inside $( ), where the FAIL would be lost: use docker_log_whole's status there.
whole_log() { docker_log_whole "$1" || fail "the log of $1 is read whole before it is searched"; }
