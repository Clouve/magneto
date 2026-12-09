#!/usr/bin/env bash
# early-grep.test.sh: tests/lib/early-grep.sh, the check the tests use for pipes into a grep that stops early
# (D501-415, D501-431). Its controls pass; it flags a pipe into grep -q, one split after a trailing |, egrep, a path to
# grep, grep -l and an option after a quoted word that holds a |; it flags |& too, grep after timeout, sudo, nice,
# stdbuf or env with their own words, and a pipe split after a trailing | with a comment after it or a comment line
# between; it passes a clean file and a line marked "# no pipefail"; and it fails a file that isn't there, an empty
# file and a folder. No Docker. The bad lines are built with $P for the pipe, so this file holds none itself.
#
# Usage: bash tests/early-grep.test.sh
# shellcheck disable=SC2016,SC1003  # the sample files are shell text, written as it is
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FAILED=0
pass() { printf '  PASS %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }
# shellcheck source=lib/early-grep.sh
. "$HERE/lib/early-grep.sh" || { echo "FAIL tests/lib/early-grep.sh can't be sourced"; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
P='|'

# expect LABEL STATUS FILE: early_grep_lines gives STATUS for FILE.
expect() {
  local rc
  early_grep_lines "$3" > "$WORK/out"
  rc=$?
  if [ "$rc" = "$2" ]; then pass "$1"; else
    fail "$1 (status $rc, wanted $2)"
    while IFS= read -r l; do printf '       | %s\n' "$l"; done < "$WORK/out"
  fi
}
# file NAME LINE...: writes the lines to $WORK/NAME.
file() { local n="$1"; shift; printf '%s\n' "$@" > "$WORK/$n"; }

if out="$(early_grep_controls)"; then pass "its controls: every bad sample is flagged and no good one"
else fail "its controls: every bad sample is flagged and no good one"; printf '%s\n' "$out"; fi

file good.sh '#!/usr/bin/env bash' 'grep -q x <<< "$y"' "cmd $P$P grep -q x f" "grep -q x < <(cmd)" "cmd $P grep -c x"
expect "a file with no such pipe passes" 0 "$WORK/good.sh"
file bad.sh '#!/usr/bin/env bash' "docker logs c 2>&1 $P grep -q x"
expect "a pipe into grep -q fails" 1 "$WORK/bad.sh"
file split.sh 'if ! printf "%s\n" "$o" '"$P" '  grep -qF -- "$m"; then :; fi'
expect "a pipe split after a trailing | fails" 1 "$WORK/split.sh"
file slash.sh 'tar -tzf "$f" \' "  $P grep -qx needle"
expect "a pipe split after a backslash fails" 1 "$WORK/slash.sh"
file egrep.sh "cmd $P egrep -q x"
expect "egrep -q fails" 1 "$WORK/egrep.sh"
file path.sh "cmd $P /usr/bin/grep -q x"
expect "a path to grep fails" 1 "$WORK/path.sh"
file command.sh "cmd $P command grep -m1 x"
expect "command grep -m1 fails" 1 "$WORK/command.sh"
file l.sh "cmd $P grep -l x"
expect "grep -l fails" 1 "$WORK/l.sh"
file after.sh "cmd $P grep 'a${P}b' -q"
expect "-q after a quoted word that holds a | fails" 1 "$WORK/after.sh"
file quoted.sh "check 'label' '! grep -E \"^curl \" \"\$argv\" $P grep -qvE \" http://x\$\"'"
expect "a pipe inside a quoted eval string fails" 1 "$WORK/quoted.sh"
file stderr.sh "cmd $P& grep -q x"
expect "a pipe with stderr (|&) into grep -q fails" 1 "$WORK/stderr.sh"
file stderr-split.sh "cmd $P&" '  grep -q x'
expect "a pipe split after a trailing |& fails" 1 "$WORK/stderr-split.sh"
file timeout.sh "cmd $P timeout -s KILL 5 grep -q x"
expect "timeout with its own words before grep -q fails" 1 "$WORK/timeout.sh"
file sudo.sh "cmd $P sudo -u www-data grep -q x"
expect "sudo with its own words before grep -q fails" 1 "$WORK/sudo.sh"
file nice.sh "cmd $P nice -n 10 stdbuf -oL grep -m1 x"
expect "nice and stdbuf before grep -m1 fail" 1 "$WORK/nice.sh"
file env.sh "cmd $P env LC_ALL=C grep -q x"
expect "env with a setting before grep -q fails" 1 "$WORK/env.sh"
file runner-ok.sh "cmd $P timeout 5 grep -c x" "cmd $P$P sudo grep -q x f" "cmd $P nice sort  # then grep -q x"
expect "grep -c after timeout, || before sudo grep -q, and grep in a comment pass" 0 "$WORK/runner-ok.sh"
file split-comment.sh "cmd $P  # why" '  grep -q x'
expect "a pipe split after a trailing | with a comment after it fails" 1 "$WORK/split-comment.sh"
file split-comment-line.sh "cmd $P" '  # why' '' '  grep -q x'
expect "a pipe split by a comment line and a blank line fails" 1 "$WORK/split-comment-line.sh"
file split-comment-ok.sh "cmd $P  # why" '  sort'
expect "a pipe into sort split after a trailing | with a comment passes" 0 "$WORK/split-comment-ok.sh"
file split-marked.sh "cmd $P" '  grep -q x  # no pipefail: the sh in the container'
expect "a split pipe marked # no pipefail on its last line passes" 0 "$WORK/split-marked.sh"
file split-marked-early.sh "cmd $P  # no pipefail: the sh in the container" '  grep -q x'
expect "a # no pipefail after a trailing | doesn't count (the marker goes on the pipe's last line)" 1 \
  "$WORK/split-marked-early.sh"
file marked.sh "cmd $P grep -q x  # no pipefail: the sh in the container"
expect "a line marked # no pipefail passes" 0 "$WORK/marked.sh"
file comment.sh "# cmd $P grep -q x" 'true'
expect "a comment line passes" 0 "$WORK/comment.sh"
expect "a file that isn't there fails" 2 "$WORK/missing.sh"
: > "$WORK/empty.sh"
expect "an empty file fails" 2 "$WORK/empty.sh"
mkdir "$WORK/folder"
expect "a folder fails" 2 "$WORK/folder"

# early_grep_check reports through the caller's own functions: one line per file, and the offending lines.
out="$(early_grep_check pass fail "$WORK/good.sh" "$WORK/bad.sh" "$WORK/missing.sh")"
if [[ "$out" == *"PASS no line of good.sh"* && "$out" == *"FAIL no line of bad.sh"* \
  && "$out" == *"| docker logs c 2>&1 $P grep -q x"* && "$out" == *"FAIL the check for pipes into a grep that stops early can read missing.sh"* ]]
then pass "early_grep_check passes the clean file, fails the bad one with its line, and fails the missing one"
else fail "early_grep_check passes the clean file, fails the bad one with its line, and fails the missing one"; printf '%s\n' "$out"; fi

[ "$FAILED" = 0 ] && echo "early-grep: all passed"
exit "$FAILED"
