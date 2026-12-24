#!/usr/bin/env bash
# tests/lib/docker-log-wait.sh's docker_log_caught_up, against a fake docker whose log falls behind what the container
# printed (D503-2(c)).
#
# Docker copies a container's stdout and stderr into its log on its own, each stream in order. A test that reads
# `docker logs` once, the moment the app answers, can read it before lines the start printed have been copied: the
# Gibbon root-path test once missed its reap line that way under load. docker_log_caught_up writes a mark line into
# each of the container's two streams and reads the log until both marks are there, each on its own stream (the stdout
# mark through the signal writer's FIFO where the container has one, D503-570).
#
# The fake docker keeps what the "container" printed per stream. Each `docker logs` call copies one more line of
# stdout into the log, and one more line of stderr every second call, so the streams fall behind by different amounts
# (FAKE_STALL=1: neither moves). Fails when the helper returns before the start's lines are in the log,
# leaves its marks in the log it hands back, doesn't write both marks as PID 1's own user through /proc/1/fd/1 and
# /proc/1/fd/2 in a container with no signal writer, or doesn't write the stdout mark as root through the writer's FIFO
# (/run/clouve-signal/lines) in one that has it (FAKE_FIFO=1), or takes a stdout mark that reached the log on stderr
# (FAKE_PID1_FD1=2: an entrypoint that moved its stdout to stderr and runs no writer; FAKE_FIFO_TO=2: a writer whose
# stdout is stderr) as caught up, or doesn't give up with a message when the marks never come, can't be written or
# their write never returns (a stream nobody drains: it then has to stop at its limit, with timeout); or when an empty
# SINCE doesn't read the whole log, or docker_log_lines and docker_log_after (the line-count slices the Moodle and
# Odoo tests take around a restart) count or slice before the log has caught up, or give a count, or a slice after
# one, when the count couldn't be read (FAKE down file: every docker logs fails while it is there); or when
# docker_log_whole takes a log that may lack lines for a whole one, or any test or library reads a
# container's log once, with no wait and no reason given (D503-146, D503-1371); or when
# lib/signal-stream.sh or lib/stdout-check.sh misses a line that Docker copies late, or takes a log it couldn't read
# for one without the line (D503-1338).
#
# No Docker needed. Run: bash tests/docker-log-wait.test.sh

# shellcheck source-path=SCRIPTDIR disable=SC2016  # the bash -c checks take their text as "$1", on purpose
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
LIB="$ROOT/tests/lib/docker-log-wait.sh"

FAILED=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILED=1; }
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
# docker exec [-u USER] C CMD... | docker logs --since S C
s="$FAKE_STATE"
printf '%s\n' "$*" >> "$s/argv"
case "$1" in
  image) echo "sha256:$5"; exit 0 ;;   # docker image inspect -f FORMAT NAME: a made-up ID per name
  inspect)   # FAKE_RUNNING: what .State.Running says (the default true); FAKE_STOPS=1: true once, then false
    case "$*" in
      *'{{.Image}}'*) [ "${FAKE_RUNNING:-true}" = none ] && exit 1; echo "sha256:${FAKE_IMAGE:-new}"; exit 0 ;;
      *'{{.Created}}'*) date -u +%Y-%m-%dT%H:%M:%SZ; exit 0 ;;
    esac
    if [ "${FAKE_STOPS:-0}" = 1 ]; then
      if [ -e "$s/inspected" ]; then echo false; else : > "$s/inspected"; echo true; fi; exit 0
    fi
    [ "${FAKE_RUNNING:-true}" = none ] && { echo "Error: No such object" >&2; exit 1; }
    echo "${FAKE_RUNNING:-true}" ;;
  exec)
    shift; user=""
    [ "$1" = -u ] && { user="$2"; shift 2; }
    shift   # the container
    cmd="$*"
    if [[ "$cmd" == "stat -c %u /proc/1" ]]; then echo 33; exit 0; fi
    if [[ "$cmd" == "test -p /run/clouve-signal/lines" ]]; then [ "${FAKE_FIFO:-0}" = 1 ]; exit; fi
    printf '%s\n' "$user" >> "$s/exec-users"
    [ "${FAKE_EXEC_FAIL:-0}" = 1 ] && { echo "sh: can't create /proc/1/fd/1: Permission denied" >&2; exit 2; }
    [ "${FAKE_EXEC_HANG:-0}" = 1 ] && exec sleep 30   # a write into a PID 1 stream that nobody drains
    # the FIFO: the writer copies the line to its stdout, the container's (FAKE_FIFO_TO=2: a writer on stderr)
    m="$(grep -oE "printf '%s\\\\n' '[^']*' \| dd of=/run/clouve-signal/lines " <<< "$cmd" | sed -E "s/^printf '%s.n' '(.*)' .*/\1/")"
    [ -n "$m" ] && printf '%s\n' "$m" >> "$s/printed.${FAKE_FIFO_TO:-1}"
    for fd in 1 2; do
      m="$(grep -oE "echo '[^']*' > /proc/1/fd/$fd" <<< "$cmd" | sed -E "s/^echo '(.*)' > .*/\1/")"
      # FAKE_PID1_FD1=2: PID 1's fd 1 is its stderr, as in an entrypoint that ran exec 1>&2
      [ "$fd" = 1 ] && [ "${FAKE_PID1_FD1:-1}" = 2 ] && fd=2
      [ -n "$m" ] && printf '%s\n' "$m" >> "$s/printed.$fd"
    done
    exit 0
    ;;
  logs)
    calls=$(( $(cat "$s/log-calls" 2>/dev/null || echo 0) + 1 )); echo "$calls" > "$s/log-calls"
    [ -e "$s/down" ] && { echo "Error response from daemon: the fake docker's daemon is down" >&2; exit 1; }
    # FAKE_FAIL_READ=N: the read whose number is N fails, and no other
    [ "$calls" = "${FAKE_FAIL_READ:-0}" ] && { echo "Error response from daemon: a made-up failure" >&2; exit 1; }
    # FAKE_LOGS_FAIL_AFTER_WHOLE=1: once a read has given everything printed, the next read (the check of the marks'
    # streams) still answers, and every later read fails, as a docker logs does when the daemon doesn't answer
    if [ "${FAKE_LOGS_FAIL_AFTER_WHOLE:-0}" = 1 ] && [ -e "$s/whole" ]; then
      if [ -e "$s/after-whole" ]; then
        echo "Error response from daemon: the fake docker's daemon doesn't answer" >&2; exit 1
      fi
      : > "$s/after-whole"
    fi
    if [ "${FAKE_STALL:-0}" = 1 ]; then out=0 err=0; else out=$calls err=$(( calls / 2 )); fi
    head -n "$out" "$s/printed.1"
    head -n "$err" "$s/printed.2" >&2
    [ "$out" -lt "$(wc -l < "$s/printed.1")" ] || [ "$err" -lt "$(wc -l < "$s/printed.2")" ] || : > "$s/whole"
    ;;
esac
EOF
chmod +x "$work/bin/docker"

# fresh: a container that printed two lines on each stream, none of them in its log yet
fresh() {
  export FAKE_STATE="$work/$1"
  mkdir -p "$FAKE_STATE"
  printf 'Executing auto.php installer\nExecuted auto.php Successfully!\n' > "$FAKE_STATE/printed.1"
  printf "AH00558: apache2: Could not reliably determine the server's fully qualified domain name\n[clouve-www-data] auto.php: stopped 1 process(es) of www-data's that were still running\nAH00094: Command line: 'apache2 -D FOREGROUND'\n" \
    > "$FAKE_STATE/printed.2"
}

if [ ! -f "$LIB" ]; then
  fail "tests/lib/docker-log-wait.sh exists"
  echo; exit 1
fi
PATH="$work/bin:$PATH"
# shellcheck source=lib/docker-log-wait.sh
. "$LIB"

echo "A log that falls behind"
fresh lag
single="$(docker logs --since 0 app 2>&1)"
check "a single read right after the start (the old way) lacks the reap line: the race this closes" \
  test "$(grep -c 'clouve-www-data' <<< "$single")" -eq 0
fresh lag2
out="$(docker_log_caught_up app 2026-12-18T00:00:00Z 10; echo "rc=$?"; printf '%s\n' "$DOCKER_LOG")"
check "it returns 0" grep -qx 'rc=0' <<< "$out"
check "the log it hands back has every line the start printed, on both streams" \
  bash -c 'grep -qF "Executed auto.php Successfully!" <<< "$1" && grep -qF "[clouve-www-data] auto.php: stopped 1" <<< "$1" && grep -qF AH00094 <<< "$1"' _ "$out"
check "and none of its marks" bash -c '! grep -qF "clouve-test-log-mark" <<< "$1"' _ "$out"
check "it wrote one mark to /proc/1/fd/1 and one to /proc/1/fd/2, as PID 1's user" \
  bash -c '[ "$(cat "$1/exec-users")" = 33 ] && [ "$(grep -c "clouve-test-log-mark" "$1/printed.1")" = 1 ] && [ "$(grep -c "clouve-test-log-mark" "$1/printed.2")" = 1 ]' _ "$FAKE_STATE"
check "it read with --since as given" grep -qF 'logs --since 2026-12-18T00:00:00Z app' "$FAKE_STATE/argv"

echo "The whole log (SINCE empty)"
fresh whole
out="$(docker_log_caught_up app "" 10; echo "rc=$?"; printf '%s\n' "$DOCKER_LOG")"
check "it returns 0 with every line the start printed" \
  bash -c 'grep -qx "rc=0" <<< "$1" && grep -qF "[clouve-www-data] auto.php: stopped 1" <<< "$1" && grep -qF AH00094 <<< "$1"' _ "$out"
check "it read with no --since" bash -c 'grep -qx "logs app" "$1/argv" && ! grep -qF -- --since "$1/argv"' _ "$FAKE_STATE"

echo "Line counts and slices around a restart"
fresh lines
n="$(docker_log_lines app 2>"$work/lines.err")"; rc=$?
check "docker_log_lines returns 0 and counts every line printed, its two marks too (2 + 3 + 2 = 7)" \
  test "$rc:$n" = "0:7"
check "  and keeps docker_log_caught_up's own output off its answer" test ! -s "$work/lines.err"
fresh lines-empty
: > "$FAKE_STATE/printed.1"; : > "$FAKE_STATE/printed.2"
n="$(docker_log_lines app 2>/dev/null)"; rc=$?
check "a log that holds nothing but its marks counts 2" test "$rc:$n" = "0:2"
fresh lines-then-no-daemon
n="$(FAKE_LOGS_FAIL_AFTER_WHOLE=1 docker_log_lines app 2>/dev/null)"; rc=$?
check "docker_log_lines counts from the read that held its marks: a docker logs that fails after its stream check changes nothing" \
  test "$rc:$n" = "0:7"
printf 'Executed restart\n' >> "$FAKE_STATE/printed.1"
printf '[clouve-www-data] restart: stopped 2 process(es) of www-data\n' >> "$FAKE_STATE/printed.2"
after="$(docker_log_after app 0 2>/dev/null)"; rc=$?
check "docker_log_after returns 0 with the lines printed after the count, on both streams" \
  bash -c '[ "$2" = 0 ] && grep -qF "Executed restart" <<< "$1" && grep -qF "restart: stopped 2" <<< "$1"' _ "$after" "$rc"
check "  and none of its own marks" bash -c '[ "$(grep -c clouve-test-log-mark <<< "$1")" = 2 ]' _ "$after"
fresh slice
printf 'one\ntwo\n' > "$FAKE_STATE/printed.1"; : > "$FAKE_STATE/printed.2"
after="$(docker_log_after app 1 2>/dev/null)"
check "docker_log_after app 1 leaves out the first line and nothing else of what was printed" \
  bash -c 'grep -qx two <<< "$1" && ! grep -qx one <<< "$1" && ! grep -qF clouve-test-log-mark <<< "$1"' _ "$after"
fresh slice-stall
start=$SECONDS
after="$(FAKE_STALL=1 DOCKER_LOG_WAIT_SECONDS=2 docker_log_after app 0 2>"$work/slice.err")"; rc=$?
check "a slice whose marks never come returns non-zero and says so on stderr" \
  bash -c '[ "$1" != 0 ] && grep -qF "didn'"'"'t show the marks within 2 s" "$2"' _ "$rc" "$work/slice.err"
# Its limit, 2 s, not the default 60 s: under 20 s leaves a busy machine its slack (D503-717)
check "  after DOCKER_LOG_WAIT_SECONDS (2 s), not the default 60 s" test $((SECONDS - start)) -le 20

echo "A count that couldn't be read is no count, and a slice after no count is empty (D503-188's rule)"
# The log already holds an earlier start's lines. docker logs fails while the count waits, then answers again for the
# restart, as moodle-site-upgrade's restarts would read it: a count of 1 would slice the earlier start's lines in.
fresh count-down
: > "$FAKE_STATE/down"
n="$(DOCKER_LOG_WAIT_SECONDS=2 docker_log_lines app 2>/dev/null)"; rc=$?
check "docker_log_lines when every docker logs fails until its limit: no count, status 1" test "$rc:$n" = "1:"
rm -f "$FAKE_STATE/down"
printf 'Executed restart\n' >> "$FAKE_STATE/printed.1"
after="$(docker_log_after app "$n" 2>"$work/after-none.err")"; rc=$?
check "  docker_log_after after no count: nothing, status 1 (none of the earlier start's lines)" test "$rc:$after" = "1:"
check "  and it says why on stderr" grep -qF "no line count to slice the log of app after" "$work/after-none.err"
fresh count-noexec
: > "$FAKE_STATE/down"
n="$(FAKE_EXEC_FAIL=1 docker_log_lines app 2>/dev/null)"; rc=$?
check "docker_log_lines when the marks can't be written and the read fails: no count, status 1" test "$rc:$n" = "1:"
rm -f "$FAKE_STATE/down"
n="$(FAKE_EXEC_FAIL=1 docker_log_lines app 2>/dev/null)"; rc=$?
check "  and when the read works but holds no marks: no count either (it may lack the start's last lines)" \
  test "$rc:$n" = "1:"
fresh count-stall
n="$(FAKE_STALL=1 DOCKER_LOG_WAIT_SECONDS=2 docker_log_lines app 2>/dev/null)"; rc=$?
check "docker_log_lines when the marks never show in reads that work: no count, status 1" test "$rc:$n" = "1:"
fresh count-not-number
for skip in "" abc -1 "1 2" 08; do
  after="$(docker_log_after app "$skip" 2>/dev/null)"; rc=$?
  check "docker_log_after app '$skip': nothing, status 1" test "$rc:$after" = "1:"
done
check "  and it read no log for any of them" test ! -e "$FAKE_STATE/log-calls"

echo "A container with a signal writer (D503-570)"
fresh fifo
out="$(FAKE_FIFO=1 docker_log_caught_up app "" 10; echo "rc=$?"; printf '%s\n' "$DOCKER_LOG")"
check "it returns 0 with every line the start printed and none of its marks" \
  bash -c 'grep -qx "rc=0" <<< "$1" && grep -qF "[clouve-www-data] auto.php: stopped 1" <<< "$1" && grep -qF AH00094 <<< "$1" && ! grep -qF clouve-test-log-mark <<< "$1"' _ "$out"
check "  it wrote the stdout mark as root through the writer's FIFO, a line the writer copies, and the stderr mark to /proc/1/fd/2" \
  bash -c '[ "$(cat "$1/exec-users")" = 0 ] && grep -qF "dd of=/run/clouve-signal/lines " "$1/argv" && ! grep -qF "/proc/1/fd/1" "$1/argv" && grep -qE "^\[clouve-test\] clouve-test-log-mark-[0-9-]+ stdout$" "$1/printed.1" && grep -qE "^\[clouve-test\] clouve-test-log-mark-[0-9-]+ stderr$" "$1/printed.2"' _ "$FAKE_STATE"
fresh fifo-lines
n="$(FAKE_FIFO=1 docker_log_lines app 2>/dev/null)"; rc=$?
check "  docker_log_lines there counts every line printed, its two marks too" test "$rc:$n" = "0:7"
fresh fifo-on-stderr
out="$(FAKE_FIFO=1 FAKE_FIFO_TO=2 docker_log_caught_up app "" 10 2>&1; echo "rc=$?")"
check "a writer whose stdout is the container's stderr: the stdout mark reaches the log on stderr, so it returns 1 and says so" \
  bash -c 'grep -qx "rc=1" <<< "$1" && grep -qF "reached its log on stderr" <<< "$1"' _ "$out"

echo "A PID 1 whose stdout is its stderr, with no signal writer"
fresh moved
out="$(FAKE_PID1_FD1=2 docker_log_caught_up app "" 10; echo "rc=$?"; printf '%s\n' "$DOCKER_LOG")"
check "the mark it writes to /proc/1/fd/1 reaches the log on stderr, so it returns 1 and says so" \
  bash -c 'grep -qx "rc=1" <<< "$1" && grep -qF "reached its log on stderr" <<< "$1"' _ "$out"
check "  and the log it hands back has none of its marks" bash -c '! grep -qF "clouve-test-log-mark-" <<< "$1"' _ "$(grep -v 'reached its log' <<< "$out")"
n="$(FAKE_PID1_FD1=2 docker_log_lines app 2>/dev/null)"; rc=$?
check "  docker_log_lines there gives no count, status 1" test "$rc:$n" = "1:"

echo "A log that never catches up"
fresh stall
start=$SECONDS
out="$(FAKE_STALL=1 docker_log_caught_up app 0 2 2>&1; echo "rc=$?")"
check "it gives up after its limit: returns 1" grep -qx 'rc=1' <<< "$out"
check "  after its limit (2 s), not the default 60 s" test $((SECONDS - start)) -le 20
check "  and says the marks didn't show" grep -qF "didn't show the marks within 2 s" <<< "$out"

echo "Marks that can't be written"
fresh noexec
out="$(FAKE_EXEC_FAIL=1 docker_log_caught_up app 0 2 2>&1; echo "rc=$?")"
check "returns 1 and says so" bash -c 'grep -qx "rc=1" <<< "$1" && grep -qF "couldn'"'"'t write" <<< "$1"' _ "$out"

echo "docker_log_whole and whole_log (D503-146)"
fresh whole-running
docker_log_whole app 10 2> /dev/null; rc=$?
check "a running container's log: status 0, with every line the start printed" \
  bash -c '[ "$1" = 0 ] && grep -qF "[clouve-www-data] auto.php: stopped 1" <<< "$2" && grep -qF AH00094 <<< "$2"' _ "$rc" "$DOCKER_LOG"
fresh whole-stopped
echo 9 > "$FAKE_STATE/log-calls"   # Docker has copied everything of a stopped container
FAKE_RUNNING=false docker_log_whole app 10 2> /dev/null; rc=$?
check "a stopped container's log: status 0, read with no mark" \
  bash -c '[ "$1" = 0 ] && grep -qF AH00094 <<< "$2" && [ ! -e "$3/exec-users" ]' _ "$rc" "$DOCKER_LOG" "$FAKE_STATE"
fresh whole-stops
echo 9 > "$FAKE_STATE/log-calls"
FAKE_STOPS=1 FAKE_EXEC_FAIL=1 docker_log_whole app 2 2> /dev/null; rc=$?
check "a container that stops before the marks are written counts as stopped" test "$rc:$(grep -c AH00094 <<< "$DOCKER_LOG")" = "0:1"
# A stream whose last line isn't finished when the mark is written: Docker logs that text and the mark as one line.
fresh unfinished
printf 'password=SECRET' >> "$FAKE_STATE/printed.2"
docker_log_whole app 10 2> /dev/null; rc=$?
check "a line that wasn't finished when the mark was written stays, without the mark (D503-1339)" \
  bash -c '[ "$1" = 0 ] && grep -qx "password=SECRET" <<< "$2" && ! grep -qF clouve-test-log-mark <<< "$2"' _ "$rc" "$DOCKER_LOG"
echo 9 > "$FAKE_STATE/log-calls"
FAKE_RUNNING=false docker_log_whole app 10 2> /dev/null; rc=$?
check "  also once the container has stopped, with that mark in its log" \
  bash -c '[ "$1" = 0 ] && grep -qx "password=SECRET" <<< "$2" && ! grep -qF clouve-test-log-mark <<< "$2"' _ "$rc" "$DOCKER_LOG"
check "  and no line is left where a whole mark line was (2 + 4 lines)" test "$(grep -c '' <<< "$DOCKER_LOG")" = 6
fresh unfinished-lines
printf 'password=SECRET' >> "$FAKE_STATE/printed.2"
n="$(docker_log_lines app 2> /dev/null)"; rc=$?
check "  docker_log_lines counts that line and the mark on it as the one line the log has (2 + 4 + 1 = 7)" test "$rc:$n" = "0:7"
echo 'after the count' >> "$FAKE_STATE/printed.1"
after="$(docker_log_after app 6 2> /dev/null)"
check "  docker_log_after leaves none of its own marks on such a line" \
  bash -c '[ "$(grep -c clouve-test-log-mark <<< "$1")" -le 1 ]' _ "$after"
fresh whole-stall
out="$(FAKE_STALL=1 docker_log_whole app 1 2> "$work/whole.err")"; rc=$?
check "a running container whose log doesn't catch up: status 1, with the reason on stderr alone" \
  bash -c '[ "$1:$2" = "1:" ] && grep -qF "show the marks within 1 s" "$3"' _ "$rc" "$out" "$work/whole.err"
fresh whole-none
DOCKER_LOG=old; FAKE_RUNNING=none docker_log_whole app 1 2> /dev/null; rc=$?
check "no such container: status 1, and no log of an earlier read" test "$rc:$DOCKER_LOG" = "1:"
fresh whole-down
: > "$FAKE_STATE/down"
FAKE_RUNNING=false docker_log_whole app 1 2> /dev/null; rc=$?
check "a stopped container whose docker logs fails: status 1" test "$rc" = 1
out="$(FAILED=0; FAKE_RUNNING=false whole_log app 2> /dev/null; echo "failed=$FAILED")"
check "whole_log is a FAIL of the test's own when the log can't be read" \
  bash -c 'grep -qF "FAIL" <<< "$1" && grep -qx "failed=1" <<< "$1"' _ "$out"
fresh whole-log-ok
out="$(FAILED=0; whole_log app 2>&1; echo "failed=$FAILED")"
check "and prints nothing when it can" test "$out" = "failed=0"

echo "The two libraries that search a container's streams for lines that mustn't be there (D503-1338)"
# shellcheck source=lib/signal-stream.sh
. "$ROOT/tests/lib/signal-stream.sh"
# shellcheck source=lib/stdout-check.sh
. "$ROOT/tests/lib/stdout-check.sh"
stopped='[clouve-start] STOPPED app: a made-up reason'
# late NAME: fresh, with a line on stdout that isn't a signal line and a STOPPED line on stderr, both printed last
late() { fresh "$1"; echo 'a line of the app' >> "$FAKE_STATE/printed.1"; echo "$stopped" >> "$FAKE_STATE/printed.2"; }
# good NAME: fresh, with a STOPPED line alone on stdout, and none on stderr
good() { fresh "$1"; echo "$stopped" > "$FAKE_STATE/printed.1"; }
late stream-late
p="$(signal_stream_problems app 2> /dev/null)"; rc=$?
check "signal_stream_problems names both streams' last lines, which Docker hadn't copied yet when it was called" \
  bash -c '[ "$1" = 0 ] && grep -qxF "stdout: a line of the app" <<< "$2" && grep -qxF "stderr: $3" <<< "$2"' _ "$rc" "$p" "$stopped"
good stream-good
p="$(signal_stream_problems app 2> /dev/null)"; rc=$?
check "  and prints nothing for a log that keeps the rule" test "$rc:$p" = "0:"
good stream-stopped
p="$(FAKE_RUNNING=false signal_stream_problems app 2> /dev/null)"; rc=$?
check "  nor for a stopped container's, with no mark written" test "$rc:$p:$(cat "$FAKE_STATE/exec-users" 2> /dev/null)" = "0::"
good stream-stall
p="$(FAKE_STALL=1 DOCKER_LOG_WAIT_SECONDS=1 signal_stream_problems app 2> /dev/null)"; rc=$?
check "  a log that doesn't catch up is a problem, not a log that keeps the rule" \
  bash -c '[ "$1" = 0 ] && grep -q "^log: " <<< "$2"' _ "$rc" "$p"
good stream-down
: > "$FAKE_STATE/down"
p="$(FAKE_RUNNING=false signal_stream_problems app 2> /dev/null)"; rc=$?
check "  and so is a log that can't be read" bash -c '[ "$1" = 0 ] && grep -q "^log: " <<< "$2"' _ "$rc" "$p"
good stream-fails-later
p="$(FAKE_LOGS_FAIL_AFTER_WHOLE=1 signal_stream_problems app 2> /dev/null)"; rc=$?
check "  also when the read of one stream fails after the whole read" \
  bash -c '[ "$1" = 0 ] && grep -q "^log: " <<< "$2"' _ "$rc" "$p"
for r in 11 12; do   # read 10 is the whole one, 11 the stdout's, 12 the stderr's
  good "stream-fail-$r"; echo 9 > "$FAKE_STATE/log-calls"
  p="$(FAKE_RUNNING=false FAKE_FAIL_READ=$r signal_stream_problems app 2> /dev/null)"; rc=$?
  check "  and when only read $r of the three fails" bash -c '[ "$1" = 0 ] && grep -q "^log: " <<< "$2"' _ "$rc" "$p"
done
good stream-blank
printf '\n\n' > "$FAKE_STATE/printed.1"; echo 9 > "$FAKE_STATE/log-calls"
p="$(FAKE_RUNNING=false signal_stream_problems app 2> /dev/null; echo end)"
check "  empty lines alone on stdout are lines that break the rule, each of them" test "$p" = $'stdout: \nstdout: \nend'
good stream-empty
: > "$FAKE_STATE/printed.1"; echo 9 > "$FAKE_STATE/log-calls"
p="$(FAKE_RUNNING=false signal_stream_problems app 2> /dev/null)"; rc=$?
check "  and a stdout with nothing on it keeps the rule" test "$rc:$p" = "0:"
good stream-old
p="$(FAKE_IMAGE=older signal_stream_problems app older 2> /dev/null)"; rc=$?
check "  an old image: status 2, nothing printed, and no mark written" \
  test "$rc:$p:$(cat "$FAKE_STATE/exec-users" 2> /dev/null)" = "2::"
good stream-none
p="$(FAKE_RUNNING=none signal_stream_problems app 2> /dev/null)"; rc=$?
check "  no such container: status 2, nothing printed" test "$rc:$p" = "2:"

late streams-late
check "stdout_streams counts both streams' last lines, which Docker hadn't copied yet when it was called" \
  test "$(stdout_streams app '^\[clouve-start\] STOPPED ' 2> /dev/null)" = "0 1 3 ok"
good streams-good
check "  a STOPPED line alone on stdout: 1 0 0 ok" \
  test "$(stdout_streams app '^\[clouve-start\] STOPPED ' 2> /dev/null)" = "1 0 0 ok"
good streams-stopped
check "  a stopped container's: 1 0 0 stopped" \
  test "$(FAKE_RUNNING=false stdout_streams app '^\[clouve-start\] STOPPED ' 2> /dev/null)" = "1 0 0 stopped"
good streams-stall
check "  a log that doesn't catch up gives no counts: log-lag" \
  test "$(FAKE_STALL=1 DOCKER_LOG_WAIT_SECONDS=1 stdout_streams app '^x' 2> /dev/null)" = "log-lag"
good streams-down
: > "$FAKE_STATE/down"
check "  nor does a log that can't be read" test "$(FAKE_RUNNING=false stdout_streams app '^x' 2> /dev/null)" = "log-lag"
good streams-fails-later
check "  also when the read of one stream fails after the whole read" \
  test "$(FAKE_LOGS_FAIL_AFTER_WHOLE=1 stdout_streams app '^x' 2> /dev/null)" = "log-lag"
for r in 11 12; do
  good "streams-fail-$r"; echo 9 > "$FAKE_STATE/log-calls"
  check "  and when only read $r of the three fails" \
    test "$(FAKE_RUNNING=false FAKE_FAIL_READ=$r stdout_streams app '^x' 2> /dev/null)" = "log-lag"
done
good streams-unfinished
printf 'text of the app' >> "$FAKE_STATE/printed.1"
check "  text on stdout that isn't a signal line counts when a mark ends its line (D503-1339)" \
  test "$(stdout_streams app '^\[clouve-start\] STOPPED ' 2> /dev/null)" = "1 0 1 ok"

# single_reads FILE...: each docker logs in FILE that is neither printed for a look (--tail) nor given its reason in a
# comment "# docker logs: ..." above its statement (a statement goes on after a line that ends in \). Such a read may
# come before Docker has copied what the container printed. "docker logs fail..." is text, not a read.
single_reads() {
  awk 'FNR == 1 { why = 0 }
    /^[ \t]*#/ { why = /# docker logs: / ; next }
    /docker logs / && !/docker logs (--tail|fail)/ && !why { print FILENAME ":" FNR ": " $0 }
    !/\\$/ { why = 0 }' "$@"
}
echo "No single docker logs read in any test or library without its reason (D503-146, D503-1371)"
printf '%s\n' 'log="$(docker logs "$A" 2>&1)"' '# docker logs: read again until it is there' 'n="$(docker logs "$A")"' \
  'docker logs --tail 9 "$A"' '# docker logs in a comment' 'whole_log "$A"; docker logs "$A"' \
  '# docker logs: after whole_log' 'assert_eq label 0 \' '  "$(docker logs "$A")"' 'n="$(docker logs "$A")"' \
  'echo "docker logs failed"' > "$work/made"
check "the search finds the three single reads of eleven made-up lines" test "$(single_reads "$work/made" | cut -d: -f2 | xargs)" = "1 6 10"
reads=()
for f in "$ROOT"/tests/*.test.sh "$ROOT"/tests/lib/*.sh; do
  case "${f##*/}" in
    docker-log-wait.sh | docker-log-wait.test.sh) ;;   # the helper itself, and this test
    early-grep.sh | early-grep.test.sh | odoo-restart-count.test.sh | test-sh-checks.test.sh) ;;   # text and stand-ins, no container
    *) reads+=("$f") ;;
  esac
done
check "it looks through the tests and their libraries" test "${#reads[@]}" -gt 60
found="$(single_reads "${reads[@]}")"
if [ -z "$found" ]; then pass "none in ${#reads[@]} files"; else
  fail "none in ${#reads[@]} files: $(grep -c . <<< "$found") reads"; sed "s#^$ROOT/##; s/^/       /" <<< "$found" | cut -c1-160; fi
# kill_reads FILE...: each read of a container's log that follows a docker kill, with no docker wait for that container
# and no new start of it between them. docker kill returns once the signal is sent, so the last lines may not be in the
# log yet (D503-1388). A function that reads a log counts as a read where it is called, and one that ends right after
# such a kill as a kill, and one that starts a container as a start (D503-1393): each file with a kill is gone through
# twice, after the libraries. A read that is only printed
# for a look (--tail, or piped to tail) or followed (-f) doesn't count.
kill_reads() {
  local f
  for f in "$@"; do
    grep -q "docker kill" "$f" || continue
    awk 'FNR == 1 { nth++; target = ""; fn = ""; starts = 0 }
      /^[ \t]*#/ { next }
      /^[a-z_0-9]+\(\) *\{/ { fn = $1; sub(/\(.*/, "", fn); target = ""; starts = 0 }
      { line = $0; sub(/^[a-z_0-9]+\(\)/, "", line); read = 0; start = 0
        if (match(line, /docker kill ["$][^ ;]*/)) {
          target = substr(line, RSTART + 12, RLENGTH - 12); line = substr(line, RSTART + RLENGTH) }
        if (line !~ /\| *tail |--tail|logs -f/) read = line ~ /docker logs /
        n = split(line, word, /[^A-Za-z0-9_]+/)
        for (i = 1; i <= n; i++) {
          if (word[i] in starter) start = 1
          else if (word[i] in killer) target = killer[word[i]]
          if (word[i] in reader && line !~ /\| *tail /) read = 1 }
        if (line ~ /docker (start|restart|run) / && line !~ /--rm/) { starts = 1; if (index(line, target)) start = 1 }
        if (start) starts = 1
        if (start || (line ~ /docker wait / && index(line, target))) target = ""
        if (read && fn != "") reader[fn] = 1
        if (read && target != "" && nth == ARGC - 1) print FILENAME ":" FNR ": " $0 }
      /^\}/ || /^[a-z_0-9]+\(\) *\{.*\}$/ {
        if (fn != "" && starts) { starter[fn] = 1; delete reader[fn] } else if (fn != "" && target != "") killer[fn] = target
        target = ""; fn = ""; starts = 0 }' \
      "$ROOT"/tests/lib/*.sh "$f" "$f"
  done
}
echo "No log is read right after a docker kill, before a docker wait (D503-1388)"
cat > "$work/made" <<'EOF'
logs_of() { docker logs "$1" 2>&1; }
stopped_in() { logs_of "$1" | grep -m1 STOPPED; }
cut() {
  docker kill "$A" > /dev/null
}
plain() {
  docker kill "$A"
  log="$(docker logs "$A" 2>&1)"
}
after_wait() {
  docker kill "$A"
  docker wait "$A"
  whole_log "$A"
}
called() {
  cut
  whole_log "$A"
}
after_start() {
  docker kill "$A"
  logs_of "$A" | tail -n 9
  start_app
  whole_log "$A"
}
start_app() {
  docker run -d --name "$A" app
}
volume_look() {
  docker kill "$A"
  docker run --rm -v "$A-data:/v" alpine ls /v
  whole_log "$A"
}
other_wait() {
  docker kill "$A"
  docker wait "$B"
  whole_log "$A"
}
own_helper() {
  docker kill "$A"
  line="$(stopped_in "$A")"
}
library_helper() {
  docker kill "$A"
  sc_log_has "$A" "a line"
}
EOF
check "the search finds the six such reads of eight made-up functions" \
  test "$(kill_reads "$work/made" | cut -d: -f2 | xargs)" = "8 17 31 36 40 44"
found="$(kill_reads "${reads[@]}")"
if [ -z "$found" ]; then pass "none in ${#reads[@]} files"; else
  fail "none in ${#reads[@]} files: $(grep -c . <<< "$found") reads"; sed "s#^$ROOT/##; s/^/       /" <<< "$found" | cut -c1-160; fi
# Every test that calls whole_log has it, and a FAIL of its own to give (the libraries bring both).
missing="$(for f in "$ROOT"/tests/*.test.sh; do
  [ "${f##*/}" != docker-log-wait.test.sh ] || continue   # this test, which sources $LIB
  grep -qE '^[^#]*(whole_log|docker_log_unmark) ' "$f" || continue
  grep -qE '^ *\. .*lib/(docker-log-wait|limesurvey-test-lib|suitecrm-test-lib)\.sh"' "$f" || echo "${f##*/}"
done)"
check "every test that calls whole_log sources it${missing:+ (not: $(xargs <<< "$missing"))}" test -z "$missing"
# In the libs, the functions whose answer can rest on a line that isn't there.
for fn in "limesurvey ls_assert_hold" "limesurvey ls_assert_note" "suitecrm sc_count_secrets_in_log"; do
  body="$(sed -n "/^${fn#* }() {/,/^}/p" "$ROOT/tests/lib/${fn% *}-test-lib.sh")"
  check "${fn#* } reads it whole" \
    bash -c 'grep -qE "(whole_log|docker_log_whole) " <<< "$1" && ! grep -qF "docker logs " <<< "$1"' _ "$body"
done

echo "A mark write that never returns"
if command -v timeout > /dev/null; then
  fresh hang
  start=$SECONDS
  out="$(FAKE_EXEC_HANG=1 docker_log_caught_up app 0 2 2>&1; echo "rc=$?")"
  check "returns 1 and says the write didn't finish within its limit" \
    bash -c 'grep -qx "rc=1" <<< "$1" && grep -qF "couldn'"'"'t write a mark into app'"'"'s output (to PID 1'"'"'s fd 1) within 2 s" <<< "$1"' _ "$out"
  check "  after its limit (2 s), not the default 60 s" test $((SECONDS - start)) -le 20
else
  echo "  (skipped: no timeout command on this machine, so the helper can't bound docker exec)"
fi

echo "The tests that read a start's log once it answers use it (D503-2(c), D503-146)"
for t in gibbon-root-paths owncloud-domain-marker app-ops-password odoo-non-root moodle-site-upgrade \
    moodle-version-stamp moodle-root-paths; do
  f="$ROOT/tests/$t.test.sh"
  check "$t.test.sh sources tests/lib/docker-log-wait.sh and calls it" \
    bash -c 'grep -qxF ". \"\$SCRIPT_DIR/lib/docker-log-wait.sh\"" "$1" &&
      grep -qE "(^|[^_[:alnum:]])docker_log_(caught_up|lines|after) \"\\\$" "$1"' _ "$f"
done

echo
if [ "$FAILED" -eq 0 ]; then echo "All docker log wait checks passed."; else exit 1; fi
