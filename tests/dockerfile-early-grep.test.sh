#!/bin/bash

# ============================================================================
# No Dockerfile pipes into a grep that stops early
# ============================================================================
# A RUN line such as `busybox nc --help | grep -q x` fails the build at random
# when the stage's shell runs with pipefail: grep stops at its first match, the
# writer dies of SIGPIPE on its next write, and pipefail fails the RUN. A base
# image can turn pipefail on (odoo:19.0's SHELL is bash -xo pipefail), and a
# base that doesn't can start to, so the rule holds in every Dockerfile under
# apps/ and bundles/, whatever its shell: the grep reads all its input
# (grep -c ... > /dev/null). F-21 (D503-732): the Odoo image's build failed so.
# Each Dockerfile goes through tests/lib/early-grep.sh's early_grep_text, which
# joins a RUN's continued lines and leaves out comment lines.
#
# The other readers that stop before their input ends get the same rule
# (D503-890): head, a sed script with a q or Q command, an awk script with
# exit. The library is grep's rule, shared byte for byte with magneto-skills,
# strato and tunnel, so this test keeps its own pattern for them and runs it
# through the library's joining (early_grep_text reads EARLY_GREP_RE when it
# runs), with a probe for each form.
#
# SuiteCRM's Dockerfile has two such lines (php -m and apache2.conf, under
# php:8.3-apache's /bin/sh, without pipefail), and KIT's bundles change that
# file, so it is left out until they take grep -c there; the test then fails
# on the exemption, as a sign to remove it.
#
# Usage: bash tests/dockerfile-early-grep.test.sh [REPO_DIR]
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="${1:-$SCRIPT_DIR/..}"
# shellcheck source=tests/lib/early-grep.sh
. "$SCRIPT_DIR/lib/early-grep.sh"

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'
PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ${GREEN}PASS${RESET} $*"; }
fail() { FAIL=$((FAIL + 1)); echo "  ${RED}FAIL${RESET} $*"; }

# Left out, each with why (paths from REPO_DIR)
declare -A EXEMPT=(
  [apps/suitecrm/image/Dockerfile]="KIT's bundles change it; two lines under /bin/sh without pipefail (NOTE-51)"
)

if hits="$(early_grep_controls)"; then
  pass "the check flags its bad samples and none of its good ones"
else
  fail "the check flags its bad samples and none of its good ones"
  printf '%s\n' "$hits"
fi

# The check reads a Dockerfile's RUN lines: a probe with a continued RUN whose grep -q is on its second line
probe="$(mktemp)"
trap 'rm -f "$probe"' EXIT
printf '%s\n' 'FROM odoo:19.0' '# a comment line' 'RUN apt-get update \' "    && busybox nc --help 2>&1 | grep -q -- '-e PROG' \\" \
  '    && true' > "$probe"
early_grep_lines "$probe" > /dev/null
if [ $? = 1 ]; then
  pass "a probe Dockerfile with a continued RUN that pipes into grep -q is flagged"
else
  fail "a probe Dockerfile with a continued RUN that pipes into grep -q is flagged"
fi
printf '%s\n' 'FROM odoo:19.0' "RUN busybox nc --help 2>&1 | grep -c -- '-e PROG' > /dev/null" > "$probe"
early_grep_lines "$probe" > /dev/null
if [ $? = 0 ]; then
  pass "... and one whose grep -c reads all its input is not"
else
  fail "... and one whose grep -c reads all its input is not"
fi

# D503-890: head, sed with q or Q, awk with exit, after a | (with the library's runners, such as timeout 5, between)
q="'"
P='(^|[^|])[|]&?[[:space:]]*('"$EARLY_GREP_RUNNER"')*([^[:space:]|;&()<>]*/)?'
W="([[:space:]]+[^[:space:]|;&${q}\"]+)*[[:space:]]+"
EARLY_READER_RE="$P(head([[:space:]]|\$|[;&)|])"
EARLY_READER_RE+="|sed$W(-e[[:space:]]+)?(${q}([^${q}]*[;{0-9\$/])?[qQ]([0-9]*[;}[:space:]][^${q}]*)?${q}|[0-9\$]*[qQ]([[:space:]]|\$|[;&)|]))"
EARLY_READER_RE+="|[gm]?awk$W${q}([^${q}]*[^[:alnum:]_])?exit([^[:alnum:]_][^${q}]*)?${q})"
reader_lines() { EARLY_GREP_RE="$EARLY_READER_RE" early_grep_lines "$1"; }
# probe KIND LINE...: a probe Dockerfile of FROM and LINEs; bad ones must be flagged, good ones not
probe() {
  local kind="$1" rc; shift
  printf '%s\n' 'FROM odoo:19.0' "$@" > "$probe"
  reader_lines "$probe" > /dev/null; rc=$?
  if { [ "$kind" = bad ] && [ "$rc" = 1 ]; } || { [ "$kind" = good ] && [ "$rc" = 0 ]; }; then
    pass "a probe whose RUN $( [ "$kind" = bad ] && echo pipes || echo "doesn't pipe") into a reader that stops early is $( [ "$kind" = bad ] || echo "not ")flagged: ${*: -1}"
  else
    fail "a probe whose RUN $( [ "$kind" = bad ] && echo pipes || echo "doesn't pipe") into a reader that stops early is $( [ "$kind" = bad ] || echo "not ")flagged: ${*: -1} (status $rc)"
  fi
}
probe bad 'RUN cat /etc/os-release | head -n 1'
probe bad 'RUN apt-get update \' '    && dpkg -l | head -c 100 > /dev/null'
probe bad 'RUN ls /usr/lib | timeout 5 head'
probe bad "RUN cat /etc/os-release | sed -n '1p;q'"
probe bad "RUN cat /etc/os-release | sed '/^ID=/q'"
probe bad 'RUN cat /etc/os-release | sed 5q'
probe bad "RUN cat /etc/os-release | awk '/^ID=/ { print; exit }'"
probe bad "RUN cat /etc/os-release | awk -F= '\$1 == \"ID\" { print \$2; exit 0 }'"
probe good 'RUN head -n 1 /etc/os-release'
probe good "RUN cat /etc/os-release | sed 's/q/x/'"
probe good "RUN cat /etc/os-release | sed -n '/^ID=/p'"
probe good "RUN cat /etc/os-release | awk '{ print \$1 }'"
probe good "RUN cat /etc/os-release | awk '{ n++ } END { print n }' > /dev/null"
probe good "RUN cat /etc/os-release | tr -d x | sed -n '\$p' # no pipefail: a probe of the marker"

n=0
while IFS= read -r -d '' f; do
  rel="${f#"$REPO_DIR"/}"
  n=$((n + 1))
  hits="$(early_grep_lines "$f")"
  rc=$?
  if [ -n "${EXEMPT[$rel]+x}" ]; then
    if [ "$rc" = 1 ]; then
      pass "$rel is left out: ${EXEMPT[$rel]}"
    else
      fail "$rel is left out, but has no such line now: remove it from EXEMPT"
    fi
    continue
  fi
  case "$rc" in
    0) pass "$rel: no RUN pipes into a grep that stops early" ;;
    1) fail "$rel: no RUN pipes into a grep that stops early"
      while IFS= read -r line; do printf '       | %s\n' "$line"; done <<< "$hits" ;;
    *) fail "$rel: the check can read it" ;;
  esac
  hits="$(reader_lines "$f")"
  case "$?" in
    0) pass "$rel: no RUN pipes into head, sed q or awk exit (D503-890)" ;;
    1) fail "$rel: no RUN pipes into head, sed q or awk exit (D503-890)"
      while IFS= read -r line; do printf '       | %s\n' "$line"; done <<< "$hits" ;;
    *) fail "$rel: the reader check can read it" ;;
  esac
done < <(find "$REPO_DIR/apps" "$REPO_DIR/bundles" -name 'Dockerfile*' -type f -print0 | sort -z)
if [ "$n" -ge 10 ]; then pass "it read $n Dockerfiles"; else fail "it read $n Dockerfiles (at least 10 expected)"; fi
for rel in "${!EXEMPT[@]}"; do
  [ -f "$REPO_DIR/$rel" ] || fail "$rel is left out, but isn't there: remove it from EXEMPT"
done

echo
echo "dockerfile-early-grep: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
