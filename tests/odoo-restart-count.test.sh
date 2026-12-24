#!/usr/bin/env bash
# odoo-non-root.test.sh's restart check (D503-188). It counts Odoo's start lines in the container's log before the
# SIGHUP, then waits for more. A count it couldn't read (docker logs failed) is no count. Until 5.0.3 a failed read
# counted 0, so the start line already in the log passed for the restart's, and "Odoo restarts in place" could pass
# with no restart. started_count, more_starts and hup_and_wait are taken from odoo-non-root.test.sh as they are, and
# run against a stub docker whose logs call fails at a chosen read; ssh_ops, running, healthy and
# docker_log_caught_up are stubs too. No daemon needed.
#
# Run: bash tests/odoo-restart-count.test.sh

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SRC="$ROOT/tests/odoo-non-root.test.sh"

FAILED=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILED=1; }
# check LABEL CMD...: CMD exits 0
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
not() { ! "$@"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
# docker logs C: the log in $STUB/log. The read whose number (counted in $STUB/reads) is STUB_FAIL_READ fails, as
# docker logs does when the daemon doesn't answer.
[ "$1" = logs ] || exit 0
n=$(( $(cat "$STUB/reads" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$STUB/reads"
if [ "$n" = "${STUB_FAIL_READ:-0}" ]; then
  echo "Error response from daemon: the stub doesn't answer" >&2
  exit 1
fi
cat "$STUB/log"
EOF
chmod +x "$work/bin/docker"
PATH="$work/bin:$PATH"
START_LINE="2026-12-19 05:00:00,000 1 INFO ? odoo: Odoo version 19.0-20251201"

# fresh NAME [FAIL_READ]: a container whose log holds one start line (the start before the restart)
fresh() {
  export STUB="$work/$1" STUB_FAIL_READ="${2:-0}"
  mkdir -p "$STUB"
  printf '%s\n' "$START_LINE" > "$STUB/log"
}

# The test's own definitions, as they are
fn() { awk -v n="$1" '$0 ~ "^" n "\\(\\) *\\{" { p = 1 } p { print } p && /^}/ { exit }' "$SRC"; }
defs="$(grep -E '^STARTED=' "$SRC"; fn started_count; fn more_starts; fn hup_and_wait)"
for f in started_count more_starts hup_and_wait; do
  grep -qE "^$f\\(\\) *\\{" <<< "$defs" || fail "odoo-non-root.test.sh defines $f"
done
eval "$defs"
# shellcheck disable=SC2034 # read by the functions taken from odoo-non-root.test.sh
APP=app RESTART_SECONDS=2
docker_log_caught_up() { return 0; }
running() { return 0; }
healthy() { return 0; }
# sleep, recorded: a wait shows as an event, not as time (D503-717)
sleep() { echo slept >> "$STUB/sleeps"; command sleep "$@"; }
# ssh_ops: the SIGHUP, recorded; with RESTARTS=1 Odoo starts again and logs a second start line
ssh_ops() {
  echo hup >> "$STUB/hups"
  [ "${RESTARTS:-0}" = 1 ] && printf '%s\n' "$START_LINE" >> "$STUB/log"
  return 0
}

echo "started_count and more_starts"
fresh count
check "started_count counts the start line in the log" test "$(started_count)" = 1
fresh count-fails 1
check "started_count prints nothing when docker logs fails" test -z "$(started_count)"
fresh more
printf '%s\n' "$START_LINE" >> "$STUB/log"
check "more_starts 1 with two start lines in the log" more_starts 1
check "  not more_starts 2" not more_starts 2
check "  not more_starts with no count before" not more_starts ""
more_starts "" 2> "$work/more.err"
check "  and quietly: no line on stderr (the inline restart case asks every 2 s for 180 s)" test ! -s "$work/more.err"
fresh more-fails 1
more_starts 0 2> "$work/more-after.err"
check "  not more_starts when the read after fails" test "$?" != 0
check "  and quietly: no line on stderr" test ! -s "$work/more-after.err"

echo "hup_and_wait"
fresh before-fails 1
hup_and_wait > "$work/out.1"
rc=$?
check "the count before the SIGHUP fails: it returns 1, and the old start line isn't taken for the restart's" \
  test "$rc" = 1
check "  without waiting (no sleep)" test ! -e "$STUB/sleeps"
check "  and without sending the SIGHUP" test ! -e "$STUB/hups"
check "  and says why" grep -qF "docker logs failed before the restart" "$work/out.1"
fresh restarts
RESTARTS=1 hup_and_wait > /dev/null
check "a SIGHUP after which Odoo logs a new start line: it returns 0" test "$?" = 0
fresh no-restart
hup_and_wait > /dev/null
check "a SIGHUP after which no new start line comes: it returns 1, after RESTART_SECONDS" test "$?" = 1

echo "The restart case outside hup_and_wait compares its counts the same way"
check "odoo-non-root.test.sh's inline restart case waits with more_starts \"\$started_before_count\"" \
  grep -qF 'if more_starts "$started_before_count" && healthy; then' "$SRC"
check "  and no comparison of a start count is left that a failed read could pass" \
  bash -c '! grep -qE "started_count\)\" -gt" "$1"' _ "$SRC"

echo
if [ "$FAILED" -eq 0 ]; then echo "All Odoo restart count checks passed."; else exit 1; fi
