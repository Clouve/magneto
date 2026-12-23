# shellcheck shell=bash
# stdout_check CONTAINER: in a running container, only the signal writer holds the container's stdout
# (installer/clouve-signal.sh, D503-570). As root in the container (docker exec -u 0, its sh):
#   exactly one process has the FIFO /run/clouve-signal/lines as its stdin: the writer;
#   the writer has no open file but its stdin, stdout and stderr;
#   its stdout is a pipe, and not PID 1's stderr, so the writer has the container's stdout and not its stderr;
#   no other process holds that pipe on any of its files, except tini as PID 1 (the Odoo image's: tini started with
#   stdout and runs only the entrypoint), allowed by its name and its PID together.
# Prints nothing and returns 0 when all of that holds. Otherwise it prints one line per problem, each starting with
# "       (" as the tests' notes do, and returns 1; also when the container can't be asked. Each image's test calls it
# once its start has come up, and after a stop, through stdout_streams (below). tests/clouve-signal.test.sh tests it, on
# processes that keep a copy of stdout. Needs sh, readlink and find in the container (all eight images have them).

# The check, run by the container's sh. Every process's files come from one find; a process that ends meanwhile is
# skipped. Pipes go nowhere near a grep that stops early.
# shellcheck disable=SC2016  # runs in the container
STDOUT_CHECK_SCRIPT='
f=/run/clouve-signal/lines
w=""
n=0
for p in /proc/[0-9]*; do
  [ "$(readlink "$p/fd/0" 2> /dev/null)" = "$f" ] || continue
  w="${p#/proc/}"
  n=$((n + 1))
done
if [ "$n" -ne 1 ]; then
  echo "$n processes have $f as their stdin, where the one signal writer should"
  exit 0
fi
fds="$(ls "/proc/$w/fd" 2> /dev/null | sort -n | tr "\n" " ")"
[ "$fds" = "0 1 2 " ] || echo "the writer ($w) has these files open: ${fds}where it should have only 0, 1 and 2"
t="$(readlink "/proc/$w/fd/1")"
case "$t" in
  pipe:\[*\]) ;;
  *) echo "the writer'"'"'s stdout is $t, not a pipe" ;;
esac
[ "$t" != "$(readlink /proc/1/fd/2)" ] || echo "the writer'"'"'s stdout is PID 1'"'"'s stderr ($t)"
pat="$(printf "%s" "$t" | sed "s/[][*?\\\\]/\\\\&/g")"
find /proc/[0-9]*/fd -mindepth 1 -maxdepth 1 -lname "$pat" 2> /dev/null | while IFS= read -r d; do
  p="${d#/proc/}"
  p="${p%%/*}"
  [ "$p" != "$w" ] || continue
  c="$(cat "/proc/$p/comm" 2> /dev/null)"
  [ "$p:$c" != 1:tini ] || continue
  echo "process $p ($c) holds the container'"'"'s stdout on its file ${d##*/}"
done
'

stdout_check() {
  local out rc=0
  out="$(docker exec -u 0 "$1" sh -c "$STDOUT_CHECK_SCRIPT" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "       (couldn't check who holds $1's stdout: docker exec exited $rc: ${out:0:200})"
    return 1
  fi
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | sed 's/^/       (/; s/$/)/'
  return 1
}

# stdout_streams CONTAINER ERE: what an image's test pins after a start. It reads the log once Docker has copied
# everything printed so far (docker_log_whole in tests/lib/docker-log-wait.sh, which the test sources), since a 0 for a
# line that isn't there yet would pass for a line that was never printed (D503-1338). It prints "log-lag" alone, with
# the reason on stderr, when the log couldn't be read whole. Otherwise it prints
# "<on stdout> <on stderr> <others> <check>": the lines that match ERE on the container's stdout and on its stderr,
# the lines on stdout that aren't signal lines (a lower-case tag in brackets and a space; docker_log_caught_up's marks
# are left out), and stdout_check's answer: ok, fails, or stopped when the container doesn't run (a stopped
# container's stdout can't be asked who holds it). A STOPPED line pinned "1 0 0 ok": on stdout alone, nothing else
# there, and only the writer holds stdout.
stdout_streams() {
  local out err chk
  docker_log_whole "$1" || { echo log-lag; return; }
  # docker logs: each stream alone, after the whole read
  out="$(docker logs "$1" 2> /dev/null)" || { echo log-lag; return; }
  # docker logs: the same for stderr
  err="$(docker logs "$1" 2>&1 > /dev/null)" || { echo log-lag; return; }
  if [ "$(docker inspect -f '{{.State.Running}}' "$1" 2> /dev/null)" != true ]; then
    chk=stopped
  elif stdout_check "$1" > /dev/null; then
    chk=ok
  else
    chk=fails
  fi
  printf '%s %s %s %s\n' "$(grep -cE -- "$2" <<< "$out")" "$(grep -cE -- "$2" <<< "$err")" \
    "$(docker_log_unmark <<< "$out" | grep -cvE '^(\[[a-z][a-z-]*\] |$)')" "$chk"
}
