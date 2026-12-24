#!/bin/bash

# ============================================================================
# logout.sh Test Script
# ============================================================================
# Verifies which registry logout.sh clears:
#   - With no argument, this machine's own rig's Harbor image host: the
#     RIG_REGISTRY_HOST that devenv/rig --env prints in the devenv checkout
#     next to magneto (r0.clv.zone on rig 0, r1.clv.zone on rig 1). So a plain
#     ./logout.sh on rig 1's machine never clears rig 0's credential.
#   - On a machine that isn't a rig, with no devenv/rig beside magneto, or with
#     a rig definition that names no host or a production one, a plain
#     ./logout.sh clears nothing, says why and how to name a registry, and
#     makes no docker call.
#   - A registry named as the argument is the one cleared, on any machine,
#     and devenv is never asked.
#   - -h or --help, alone, prints the help; more than one argument, or one
#     that isn't a registry's host, is refused with status 2, with no docker
#     call and devenv not asked (D503-1304).
#
# Runs a copy of logout.sh beside a stub devenv/rig, with `docker` stubbed on
# PATH and DOCKER_CONFIG pointing at an empty folder, so no credential of this
# machine is read or touched and no Docker daemon is needed.
#
# Usage: bash tests/logout.test.sh
# ============================================================================

set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       wanted: %q\n       in:     %q\n' "$3" "$2"; fi; }
assert_lacks() { if grep -qF -- "$3" <<< "$2"; then
  fail "$1"; printf '       did NOT want: %q\n' "$3"; else pass "$1"; fi; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/magneto" "$WORK/devenv" "$WORK/bin" "$WORK/docker-config" "$WORK/home"
cp "$SRC/logout.sh" "$WORK/magneto/logout.sh"

# docker stub: records each call in $CALLS.
cat > "$WORK/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >> "$CALLS"
exit 0
EOF
chmod +x "$WORK/bin/docker"

# devenv/rig stub beside the sandbox's magneto: it prints a rig definition whose RIG_REGISTRY_HOST is
# $FAKE_RIG_REGISTRY (r0.clv.zone, rig 0's, unless set), one with no RIG_REGISTRY_HOST with FAKE_RIG_NO_REGISTRY=1,
# or, with FAKE_RIG_FAILS=1, fails the way it does on a machine that isn't a rig. Each call is recorded in $RIG_LOG.
cat > "$WORK/devenv/rig" <<'EOF'
#!/bin/bash
echo "rig $*" >> "${RIG_LOG:-/dev/null}"
[ "$1" = "--env" ] || exit 2
if [ -n "${FAKE_RIG_FAILS:-}" ]; then
  echo "rig: this machine has no rig (stub's reason)" >&2
  echo "the stub's second stderr line" >&2
  exit 1
fi
printf 'RIG=rigX\nRIG_HOST=rigx.clouve.dev\n'
[ -n "${FAKE_RIG_NO_REGISTRY:-}" ] || printf 'RIG_REGISTRY_HOST=%s\n' "${FAKE_RIG_REGISTRY:-r0.clv.zone}"
EOF
chmod +x "$WORK/devenv/rig"

# run ARGS... -> sets RC, CALLS_TXT (docker calls), RIG_TXT (devenv/rig calls) and OUT_TXT. Call it directly.
run() {
  local state rc=0
  state="$(mktemp -d "$WORK/state.XXXX")"
  touch "$state/calls.log" "$state/rig.log"
  CALLS="$state/calls.log" RIG_LOG="$state/rig.log" PATH="$WORK/bin:$PATH" HOME="$WORK/home" \
    DOCKER_CONFIG="$WORK/docker-config" bash "$WORK/magneto/logout.sh" "$@" > "$state/out.log" 2>&1 || rc=$?
  CALLS_TXT="$(cat "$state/calls.log")"
  RIG_TXT="$(cat "$state/rig.log")"
  OUT_TXT="$(cat "$state/out.log")"
  RC="$rc"
}

# refused LABEL ARGS...: logout.sh clears nothing and says how to name a registry.
refused() {
  local label="$1"
  shift
  run "$@"
  if [ "$RC" -ne 0 ]; then pass "$label: exits non-zero"; else fail "$label: exits non-zero"; fi
  assert_eq "$label: no docker call at all" "" "$CALLS_TXT"
  assert_contains "$label: says how to name a registry" "$OUT_TXT" "./logout.sh <registry>"
}

echo "With no argument, this machine's own rig's image host"
run
assert_eq "rig 0's machine: exits 0" 0 "$RC"
assert_eq "... clears rig 0's image host" "docker logout r0.clv.zone" "$CALLS_TXT"
assert_contains "... which it learns from devenv/rig --env" "$RIG_TXT" "rig --env"
FAKE_RIG_REGISTRY=r1.clv.zone run
assert_eq "rig 1's machine: exits 0" 0 "$RC"
assert_eq "... clears rig 1's image host" "docker logout r1.clv.zone" "$CALLS_TXT"
assert_lacks "... and never names rig 0's" "$OUT_TXT$CALLS_TXT" "r0.clv.zone"
FAKE_RIG_REGISTRY=R1.Clv.Zone run
assert_eq "a host in mixed case: clears it in lower case" "docker logout r1.clv.zone" "$CALLS_TXT"

echo "With no argument and no rig: nothing is cleared"
FAKE_RIG_FAILS=1 refused "a machine that isn't a rig"
assert_contains "... with devenv's own reason, its first stderr line" "$OUT_TXT" "rig: this machine has no rig (stub's reason)"
assert_lacks "... and only that line" "$OUT_TXT" "second stderr line"
FAKE_RIG_NO_REGISTRY=1 refused "a rig definition with no RIG_REGISTRY_HOST"
assert_contains "... says so" "$OUT_TXT" "RIG_REGISTRY_HOST"
FAKE_RIG_REGISTRY='bad host!' refused "a RIG_REGISTRY_HOST that isn't a host name"
for reg in cr0.io demo.cr0.io registry.clouve.com; do
  FAKE_RIG_REGISTRY="$reg" refused "a rig definition naming the production registry $reg"
done
mv "$WORK/devenv/rig" "$WORK/devenv/rig.off"
refused "no devenv/rig beside magneto"
assert_contains "... says there is no devenv/rig, and where it looked" "$OUT_TXT" "$WORK/devenv/rig"
mv "$WORK/devenv/rig.off" "$WORK/devenv/rig"

echo "A registry named as the argument is the one cleared, on any machine"
FAKE_RIG_REGISTRY=r1.clv.zone run r0.clv.zone
assert_eq "rig 0's image host from rig 1's machine: exits 0" 0 "$RC"
assert_eq "... clears it" "docker logout r0.clv.zone" "$CALLS_TXT"
assert_eq "... and asks devenv nothing" "" "$RIG_TXT"
FAKE_RIG_FAILS=1 run cr0.io
assert_eq "prod's registry on a machine that isn't a rig: exits 0" 0 "$RC"
assert_eq "... clears it" "docker logout cr0.io" "$CALLS_TXT"
mv "$WORK/devenv/rig" "$WORK/devenv/rig.off"
run my.registry.io
assert_eq "another registry with no devenv/rig beside magneto: exits 0" 0 "$RC"
assert_eq "... clears it" "docker logout my.registry.io" "$CALLS_TXT"
mv "$WORK/devenv/rig.off" "$WORK/devenv/rig"

echo "Arguments: -h or --help alone prints the help; any other that isn't one registry's host is refused (2)"
for h in --help -h; do
  run "$h"
  assert_eq "$h: exits 0, no docker call, devenv not asked" "0||" "$RC|$CALLS_TXT|$RIG_TXT"
  assert_contains "$h: prints the help" "$OUT_TXT" "./logout.sh <registry>"
done
# args_refused LABEL ARGS...: status 2, no docker call, devenv not asked, and it says nothing was changed.
args_refused() {
  local label="$1"
  shift
  run "$@"
  assert_eq "$label: refused (2), no docker call, devenv not asked" "2||" "$RC|$CALLS_TXT|$RIG_TXT"
  assert_contains "$label: says nothing was changed" "$OUT_TXT" "Nothing was changed"
}
args_refused "a registry, then --help" r0.clv.zone --help
args_refused "--help, then a registry" --help r0.clv.zone
args_refused "two words" a b
args_refused "an option" --bogus
args_refused "a host with a space" "bad host"
args_refused "a URL" https://r0.clv.zone
args_refused "an empty argument" ""
run r0.clv.zone:5000
assert_eq "a host with a port: exits 0, clears it" "0|docker logout r0.clv.zone:5000" "$RC|$CALLS_TXT"

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All logout.sh tests passed.${NC}\n"
else
  printf "${RED}Some logout.sh tests FAILED.${NC}\n"
  exit 1
fi
