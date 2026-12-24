#!/usr/bin/env bash
# The tests below name everything they make for one run (D503-149): their container and volume prefix and the tags of
# the images they build hold the run's PID ($$), so two runs at once on one machine don't remove each other's
# containers, volumes or images. Until 5.0.3 they used fixed names (appops-t-, db-zombies-t-, :nonroot-test) and removed
# every container with the prefix, a second run's included.
#
# Fails when a PREFIX= line or a clouve-test/ image tag in one of them lacks $$, and when any script under tests/ sets a
# fixed PREFIX="name-" or falls back to one, "${NAME_PREFIX:-name-}" (D503-1198). No Docker needed.
#
# Run: bash tests/test-run-names.test.sh

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
FAILED=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILED=1; }

for t in app-ops-password odoo-non-root ai-studio-page db-image-zombies moodle-ssh-host-keys nextcloud-mariadb odoo-init \
  ssh-host-keys; do
  f="$ROOT/tests/$t.test.sh"
  prefix="$(grep -E '^PREFIX=' "$f")"
  if [ "$(grep -c . <<< "$prefix")" -eq 1 ] && grep -qF '$$' <<< "$prefix"; then
    pass "$t: its container and volume prefix holds the run's PID ($prefix)"
  else
    fail "$t: its container and volume prefix holds the run's PID (${prefix:-no PREFIX= line})"
  fi
  tags="$(grep -oE 'clouve-test/[^"[:space:]]*' "$f")"
  if [ -z "$tags" ] && ! grep -qE '^[^#]*docker build ' "$f"; then
    pass "$t: it builds no image"
  elif [ -z "$tags" ]; then
    fail "$t: names the images it builds"
  elif grep -vqF '$$' <<< "$tags"; then
    fail "$t: every image it builds is tagged for the run"
    grep -vF '$$' <<< "$tags" | sed 's/^/       /'
  else
    pass "$t: every image it builds is tagged for the run ($(grep -c . <<< "$tags"))"
  fi
done

# prefixes FILE...: "own|fixed FILE:LINE TEXT" for each prefix a script sets to a name of its own (PREFIX=name-) or falls
# back to (${NAME_PREFIX:-name-}, wherever it stands; D503-1198). It is the run's own when the same word holds $$. A value
# with a slash is an image's or a path, never a container's name.
prefixes() {
  awk '/^[ \t]*#/ { next }
    { l = $0; n = 0
      while (match(l, /\$\{[A-Za-z_]*(PREFIX|prefix):?-[A-Za-z0-9][^}]*\}[^" \t\047]*/)) {
        print (index(substr(l, RSTART, RLENGTH), "$$") ? "own" : "fixed"), FILENAME ":" FNR, substr(l, RSTART, RLENGTH)
        l = substr(l, RSTART + RLENGTH); n++
      } }
    !n && match($0, /^[ \t]*(local[ \t]+|export[ \t]+)?(P|PREFIX|prefix|[A-Za-z_]+_PREFIX)=["\047]?[A-Za-z0-9][^" \t\047]*/) {
      t = substr($0, RSTART, RLENGTH); sub(/^[ \t]*/, "", t); rest = substr($0, RSTART + RLENGTH)
      if (rest !~ /^[ \t]+[A-Za-z]/ && t !~ /\//) print (index(t, "$$") ? "own" : "fixed"), FILENAME ":" FNR, t
    }' "$@"
}
made="$(mktemp)" || exit 2
trap 'rm -f -- "$made"' EXIT
while IFS='|' read -r want line; do
  printf '%s\n' "$line" > "$made"
  got="$(prefixes "$made" | cut -d' ' -f1)"
  if [ "$got" = "$want" ]; then pass "a made-up line: $line: ${want:-no prefix}"; else fail "a made-up line: $line: ${want:-no prefix} (got ${got:-none})"; fi
done << 'LINES'
fixed|PREFIX="${LS_TEST_PREFIX:-ls-img-t-}"
own|PREFIX="${LS_TEST_PREFIX:-ls-img-t-$$-}"
own|PREFIX="${REPAIR_TEST_PREFIX:-repair}-$$"
fixed|KEPT="${SUITECRM_TEST_PREFIX:-sc-t-}gold-kept-"
fixed|PREFIX="zz-t-"
fixed|  local prefix=zz-t-   # $$
own|PREFIX="zz-t-$$-"
|PREFIX="$1"
|P=cr0.io/team
|DB_PASSWORD=x TABLE_PREFIX=wp_ run
|# PREFIX="zz-t-"
LINES
# Two pass a fixed part on to a name that holds the PID all the same: new-disk-start makes its project's name with $$, and
# kit-standin hands its part to standin.test.sh, whose names end in -$$.
mapfile -t scripts < <(find "$ROOT/tests" -type f -name '*.sh' ! -name test-run-names.test.sh | sort)
found="$(prefixes "${scripts[@]}" | grep -vE '\$\{(NEW_DISK_PROJECT|KIT_STANDIN_TEST)_PREFIX:-')"
fixed="$(grep '^fixed ' <<< "$found" | sed "s#$ROOT/##")"
if [ "$(grep -c '^own ' <<< "$found")" -ge 25 ]; then pass "finds the scripts' prefixes ($(grep -c . <<< "$found"))"; else
  fail "finds the scripts' prefixes ($(grep -c . <<< "$found"))"; fi
if [ -z "$fixed" ]; then pass "no script in tests/ has a fixed prefix, or falls back to one"; else
  fail "no script in tests/ has a fixed prefix, or falls back to one"
  sed 's/^/       /' <<< "$fixed"
fi

echo
if [ "$FAILED" -eq 0 ]; then echo "All run name checks passed."; else exit 1; fi
