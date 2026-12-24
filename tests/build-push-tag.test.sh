#!/bin/bash

# ============================================================================
# build.sh and its wrappers: a push to dev, UAT or prod needs a new dated --tag
# ============================================================================
# Without --tag, build.sh tags each image :<DATE> and :latest, and a push moves
# :latest, which every deployment that pins it pulls at its next restart.
# Rebuilt images reach UAT and prod only as dated tags, through a listing's new
# version (AJ, 2026-11-11), and never over a dated tag or :latest (4.5.6). So a
# push to dev's, UAT's or prod's registry needs --tag
# with a date (YYYY.MM.DD, with an optional suffix such as 2026.11.11-2 for a
# second build that day), or build.sh refuses it: one line, a non-zero exit,
# and no docker call at all. --tag latest is refused the same way, and so is a
# date that doesn't exist (2026.02.30), one outside 2000 to 2099, and a suffix
# after a dot (2026.11.11.2). Each wrapper passes its arguments on unchanged:
# one that holds a space stays one argument. That holds
# however the push gets there: build-uat.sh or build-prod.sh, or build.sh
# itself with REGISTRY set by hand to any project on UAT's or prod's Harbor, in
# any case, with a port or a scheme, in name, path and app-directory mode, and
# with --all. Each Harbor answers on two hosts: the one the wrappers push to
# (read from them here) and its externalURL host, which strato copies Harbor's
# whole Ingress rule to (strato cluster/k8s/manifests/clouve-<env>/harbor/
# values.yaml, cluster/k8s/actions/setup-harbor and upgrade-harbor): UAT
# demo.cr0.io and demo.reg.clouve.com, prod cr0.io and registry.clouve.com.
# When a strato checkout is next to this repo (or STRATO_DIR names one), the
# test also reads both hosts of each environment from those values files.
# Dev's Harbor (dev.cr0.io, dev.reg.clouve.com) follows the same rule since
# 4.5.6: a dev push without --tag would move dev's :latest.
# A dated tag that one of the target's images already has in the registry is
# refused too, before anything is built: build.sh looks every image up with
# docker buildx imagetools inspect, pushes only when each lookup says "not
# found", and refuses when a lookup finds the tag or fails for another reason.
# With --all it looks every target up before it builds any. No refusal echoes
# the tag that was typed. PUSH_NEEDS_DATED_TAG=1 turns both rules on for any
# registry. A local build (no --push), with or without --tag, works as before
# on any machine and tags the names the compose files run (r0.clv.zone/e2eorg),
# and so do pushes to the machine's own rig's registry (build-e2e.sh, and
# build.sh's push with no REGISTRY), which also re-push the E2E suite's fixture
# tag. That registry is the RIG_REGISTRY_HOST that devenv/rig --env prints, in
# the devenv checkout next to build.sh (a stub here): r0.clv.zone on rig 0's
# machine, r1.clv.zone on rig 1's. Every other rig's Harbor follows
# both rules, and so does every Harbor on a machine that isn't a rig or has no
# devenv/rig, where build.sh --push with no REGISTRY pushes nothing. A rig
# definition that names a host a production wrapper pushes to gets no
# exemption, and the production wrappers never ask devenv/rig. The retired
# registry.clouve.dev and r.clv.zone (rig 0's image host until 2026-12-03) are
# held to both rules like any other host.
# build-e2e.sh pushes to the e2eorg project on the machine's own rig and builds
# nothing on a machine that isn't a rig or has no devenv beside it.
# A push to a project that isn't Clouve's own sets the label io.clouve.signal=0
# on every image it builds (D503-1272); a push to Clouve's own projects or to
# gcr.io, and a local build, set no label.
#
# Runs copies of build.sh and the four wrappers against three fake apps in a
# temporary directory, with `docker` stubbed on PATH. Every docker call is
# recorded; nothing is built or pushed, and no Docker daemon is needed. The
# pushes that go ahead pass --skip-new-disk-check, so the new-disk gate (its own
# test is tests/new-disk-volumes.test.sh) stays out of the way.
#
# Usage: bash tests/build-push-tag.test.sh [path/to/magneto]
# ============================================================================

set -uo pipefail
umask 022   # build.sh refuses the fake apps when a stricter one made them (D504-88)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${1:-$SCRIPT_DIR/..}"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       wanted: %q\n' "$3"; fi; }
assert_lacks() { if grep -qF -- "$3" <<< "$2"; then
  fail "$1"; printf '       did NOT want: %q\n' "$3"; else pass "$1"; fi; }
count() { grep -cF -- "$2" <<< "$1"; }

# ============================================================================
# Sandbox: copies of build.sh and the wrappers, plus two fake apps
# ============================================================================
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
M="$WORK/magneto"
mkdir -p "$M/apps/alpha/image" "$M/apps/beta/image" "$M/apps/gamma/image/db" "$WORK/bin"
for f in build.sh build-uat.sh build-prod.sh build-dev.sh build-e2e.sh; do
  cp "$SRC/$f" "$M/$f"
  chmod +x "$M/$f"
done
printf 'FROM scratch\n' > "$M/apps/alpha/image/Dockerfile"
printf 'APP_IMAGE="alpha"\n' > "$M/apps/alpha/image/build.config"
printf 'FROM scratch\n' > "$M/apps/beta/image/Dockerfile"
printf 'APP_IMAGE="beta"\n' > "$M/apps/beta/image/build.config"
printf 'FROM scratch\n' > "$M/apps/gamma/image/Dockerfile"
printf 'FROM scratch\n' > "$M/apps/gamma/image/db/Dockerfile"
printf 'APP_IMAGE="gamma"\nDB_IMAGE="gamma-db"\nDB_NAME="DB"\n' > "$M/apps/gamma/image/build.config"

# docker stub: records each call; every builder exists, every call succeeds. buildx imagetools inspect finds the
# refs listed in the file $EXISTING; any other ref is "not found", or, with INSPECT_FAILS=1, the lookup fails the way
# a registry that refuses the login answers.
cat > "$WORK/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >> "$CALLS"
if [ "$1 $2 $3" = "buildx imagetools inspect" ]; then
  if [ -n "${EXISTING:-}" ] && grep -qxF -- "$4" "$EXISTING"; then echo "Name: $4"; exit 0; fi
  if [ -n "${INSPECT_FAILS:-}" ]; then echo "ERROR: unexpected status from HEAD request: 401 Unauthorized" >&2; exit 1; fi
  if [ -n "${INSPECT_SAYS:-}" ]; then echo "$INSPECT_SAYS" >&2; exit 1; fi
  echo "ERROR: $4: not found" >&2
  exit 1
fi
case "$1 $2" in
  "context show") echo default ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$WORK/bin/docker"

# devenv/rig stub beside the sandbox's magneto: build-e2e.sh and build.sh ask it for this machine's rig. It prints a
# rig definition whose RIG_REGISTRY_HOST is $FAKE_RIG_REGISTRY (r0.clv.zone, rig 0's, unless set), one with no
# RIG_REGISTRY_HOST with FAKE_RIG_NO_REGISTRY=1, or, with FAKE_RIG_FAILS=1, fails the way it does on a machine that
# isn't a rig: its reason on the first stderr line, and a second line build.sh's one-line refusal leaves out. Each
# call is recorded in $RIG_LOG.
mkdir -p "$WORK/devenv"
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

# run SCRIPT ARGS... -> sets RC, CALLS_TXT, OUT_TXT and RIG_TXT (the devenv/rig calls). Call it directly (not in
# $(...)). SCRIPT is relative to the sandbox's magneto folder, or, with RUN_DIR set, run as given from RUN_DIR (the
# app-directory mode).
run() {
  local script="$1" state rc=0
  shift
  state="$(mktemp -d "$WORK/state.XXXX")"
  if [ -n "${RUN_DIR:-}" ]; then
    (cd "$RUN_DIR" && CALLS="$state/calls.log" RIG_LOG="$state/rig.log" PATH="$WORK/bin:$PATH" bash "$script" "$@") \
      > "$state/out.log" 2>&1 || rc=$?
  else
    CALLS="$state/calls.log" RIG_LOG="$state/rig.log" PATH="$WORK/bin:$PATH" bash "$M/$script" "$@" \
      > "$state/out.log" 2>&1 || rc=$?
  fi
  touch "$state/calls.log" "$state/rig.log"
  CALLS_TXT="$(cat "$state/calls.log")"
  OUT_TXT="$(cat "$state/out.log")"
  RIG_TXT="$(cat "$state/rig.log")"
  RC="$rc"
}

DATE_TAG="$(date +%Y.%m.%d)"

# The registries, as the wrappers set them.
reg_of() { sed -n 's/^export REGISTRY=//p' "$SRC/$1"; }
UAT_REG="$(reg_of build-uat.sh)"
PROD_REG="$(reg_of build-prod.sh)"
DEV_REG="$(reg_of build-dev.sh)"
# build-e2e.sh pushes to the machine's rig: its RIG_REGISTRY_HOST (the stub's r0.clv.zone), project e2eorg.
E2E_REG="r0.clv.zone/e2eorg"
for v in UAT_REG PROD_REG DEV_REG E2E_REG; do
  if [ -z "${!v}" ]; then fail "read $v from its wrapper"; fi
done

# refused <label> SCRIPT ARGS...: exits non-zero with one line that names the fix, and calls no docker command.
refused() {
  local label="$1"
  shift
  run "$@"
  if [ "$RC" -ne 0 ]; then pass "$label: exits non-zero"; else fail "$label: exits non-zero"; fi
  assert_eq "$label: says why in one line" 1 "$(grep -c . <<< "$OUT_TXT")"
  assert_contains "$label: names the fix" "$OUT_TXT" "--push needs --tag <YYYY.MM.DD>"
  assert_eq "$label: no docker call at all" 0 "$(grep -c . <<< "$CALLS_TXT")"
}

# refused_norig <label> SCRIPT ARGS...: a push with no REGISTRY on a machine whose rig registry is unknown: exits
# non-zero with one line that names the fix (devenv/rig --set <rig> on a rig's own machine, or REGISTRY), never the
# build-<env>.sh wrappers (they push to dev, UAT or prod), and calls no docker command.
refused_norig() {
  local label="$1"
  shift
  run "$@"
  if [ "$RC" -ne 0 ]; then pass "$label: exits non-zero"; else fail "$label: exits non-zero"; fi
  assert_eq "$label: says why in one line" 1 "$(grep -c . <<< "$OUT_TXT")"
  assert_contains "$label: names devenv/rig --set" "$OUT_TXT" "devenv/rig --set <rig>"
  assert_contains "$label: names REGISTRY" "$OUT_TXT" "REGISTRY"
  assert_lacks "$label: never points to a production wrapper" "$OUT_TXT" "build-<env>.sh"
  assert_lacks "$label: never points to a wrapper at all" "$OUT_TXT" "wrapper"
  assert_eq "$label: no docker call at all" 0 "$(grep -c . <<< "$CALLS_TXT")"
}

# ============================================================================
# Scenarios
# ============================================================================
echo "build-uat.sh and build-prod.sh refuse a push without a dated --tag"
refused "uat alpha --push" build-uat.sh alpha --push
refused "prod alpha --push" build-prod.sh alpha --push
refused "uat --all --push" build-uat.sh --all --push
refused "uat alpha --push --skip-new-disk-check" build-uat.sh alpha --push --skip-new-disk-check
refused "prod alpha --push --tag latest" build-prod.sh alpha --push --tag latest
refused "uat alpha --push --tag=nightly" build-uat.sh alpha --push --tag=nightly
refused "uat alpha --tag 2026.11.1 --push" build-uat.sh alpha --tag 2026.11.1 --push
refused "uat apps/alpha --push (path mode through the wrapper)" build-uat.sh apps/alpha --push
refused "prod --tag 2026.11.11 --tag latest (the last --tag wins)" build-prod.sh alpha --push --tag 2026.11.11 --tag latest

echo "The dated tag is a real date, with only a '-' suffix"
# 2026.09.31 and 2026.08.32 hold an 08 or a 09, which bash reads as a bad octal number unless told base 10: an
# arithmetic error there would skip the whole check, and the push would go ahead.
for bad in 9999.99.99 2026.13.01 2026.00.10 2026.11.00 2026.02.30 2026.04.31 2026.06.31 2026.09.31 2026.11.31 \
           2026.08.32 2025.02.29 2100.02.29 2100.01.01 1999.12.31 2026.11.11.2 2026.11.11- 2026.11.11-a.b; do
  refused "uat --tag $bad" build-uat.sh alpha --push --tag "$bad" --skip-new-disk-check
  assert_lacks "uat --tag $bad: echoes nothing typed" "$OUT_TXT" "$bad"
done
refused "prod --tag=2026.02.30" build-prod.sh alpha --push --tag=2026.02.30 --skip-new-disk-check
for good in 2028.02.29 2000.02.29 2026.08.09 2026.09.08 2026.12.31-rc1; do
  run build-prod.sh alpha --push --tag "$good" --skip-new-disk-check
  assert_eq "prod --tag $good: exits 0" 0 "$RC"
  assert_contains "prod --tag $good: pushes that tag" "$CALLS_TXT" "--tag cr0.io/clouveinc327/alpha:$good"
done

echo "Every wrapper hands its arguments to build.sh unchanged"
for w in build-uat.sh build-prod.sh build-dev.sh build-e2e.sh; do
  assert_eq "$w ends with \"\$SCRIPT_DIR\"/build.sh \"\$@\"" '"$SCRIPT_DIR"/build.sh "$@"' "$(tail -n 1 "$SRC/$w")"
done
# One argument that holds a space stays one argument: build.sh finds no app of that name and calls no docker
# command. Split on the space, it would build and push alpha.
for w in build-dev.sh build-e2e.sh build-uat.sh; do
  run "$w" "alpha --push"
  if [ "$RC" -ne 0 ]; then pass "$w \"alpha --push\": exits non-zero"; else fail "$w \"alpha --push\": exits non-zero"; fi
  assert_eq "$w \"alpha --push\": no docker call" 0 "$(grep -c . <<< "$CALLS_TXT")"
done

echo "A push with a dated --tag goes ahead, with that tag only"
run build-uat.sh alpha --push --tag 2026.11.11 --skip-new-disk-check
assert_eq "uat --push --tag 2026.11.11: exits 0" 0 "$RC"
assert_contains "pushes demo.cr0.io/clouveinc8/alpha:2026.11.11" "$CALLS_TXT" "--tag demo.cr0.io/clouveinc8/alpha:2026.11.11"
assert_lacks "and no :latest" "$CALLS_TXT" "--tag demo.cr0.io/clouveinc8/alpha "
assert_eq "one build, pushed" 1 "$(count "$CALLS_TXT" "--push")"
run build-prod.sh alpha --tag=2026.11.11-2 --push --skip-new-disk-check
assert_eq "prod --tag=2026.11.11-2 --push: exits 0" 0 "$RC"
assert_contains "pushes cr0.io/clouveinc327/alpha:2026.11.11-2" "$CALLS_TXT" "--tag cr0.io/clouveinc327/alpha:2026.11.11-2"
run build-uat.sh --all --push --tag 2026.11.11 --skip-new-disk-check
assert_eq "uat --all --push --tag 2026.11.11: exits 0" 0 "$RC"
assert_eq "pushes all three apps' four images" 4 "$(grep -F -- "buildx build" <<< "$CALLS_TXT" | grep -cF -- ":2026.11.11")"

echo "build.sh refuses a push to UAT's or prod's registry however REGISTRY is set"
REGISTRY="$PROD_REG" refused "REGISTRY=$PROD_REG build.sh alpha --push" build.sh alpha --push
REGISTRY="$UAT_REG" refused "REGISTRY=$UAT_REG build.sh alpha --push" build.sh alpha --push
UAT_HOST="${UAT_REG%%/*}"
PROD_HOST="${PROD_REG%%/*}"
E2E_HOST="${E2E_REG%%/*}"
UPPER_PROD="$(printf '%s' "$PROD_HOST" | tr '[:lower:]' '[:upper:]')"
REGISTRY="$PROD_HOST/another-project" refused "another project on prod's Harbor" build.sh alpha --push
REGISTRY="$UPPER_PROD/clouveinc327" refused "prod's host in upper case" build.sh alpha --push
REGISTRY="$PROD_HOST:443/clouveinc327" refused "prod's host with a port" build.sh alpha --push
REGISTRY="https://$UAT_HOST/clouveinc8" refused "UAT's host with a scheme" build.sh alpha --push
REGISTRY="$UAT_HOST./clouveinc8" refused "UAT's host with a trailing dot" build.sh alpha --push
REGISTRY="registry.clouve.com/clouveinc327" refused "prod's externalURL host, registry.clouve.com" build.sh alpha --push
REGISTRY="demo.reg.clouve.com/clouveinc8" refused "UAT's externalURL host, demo.reg.clouve.com" build.sh alpha --push
# harbor_hosts ENV: the two hosts strato's values give that environment's Harbor (core, then externalURL).
STRATO="${STRATO_DIR:-$SRC/../strato}"
harbor_hosts() {
  local v="$STRATO/cluster/k8s/manifests/clouve-$1/harbor/values.yaml"
  [ -r "$v" ] || return 1
  sed -nE 's/^ +core: *([A-Za-z0-9.-]+).*/\1/p' "$v" | head -n 1
  sed -nE 's#^externalURL: *https?://([A-Za-z0-9.-]+).*#\1#p' "$v"
}
if harbor_hosts uat >/dev/null && harbor_hosts prod >/dev/null; then
  for env in uat prod; do
    for host in $(harbor_hosts "$env"); do
      REGISTRY="$host/any-project" refused "$env Harbor host $host (strato's values)" build.sh alpha --push
    done
  done
  for host in $(harbor_hosts develop); do
    REGISTRY="$host/clouveinc8" refused "dev Harbor host $host (strato's values)" build.sh alpha --push
  done
else
  echo "  - skipped the strato values check: no strato checkout at $STRATO"
fi
REGISTRY="$PROD_REG" refused "path mode: build.sh apps/alpha --push" build.sh apps/alpha --push
REGISTRY="$PROD_REG" RUN_DIR="$M/apps/alpha" refused "app-directory mode: ../../build.sh ./ --push" ../../build.sh ./ --push
REGISTRY="$PROD_REG" RUN_DIR="$M/apps/alpha" refused "app-directory mode, no target: ../../build.sh --push" \
  ../../build.sh --push
REGISTRY="$PROD_REG" refused "REGISTRY=$PROD_REG build.sh --all --push" build.sh --all --push
REGISTRY="$PROD_REG" run build.sh alpha --push --tag 2026.11.11
assert_eq "REGISTRY=$PROD_REG build.sh alpha --push --tag 2026.11.11: exits 0" 0 "$RC"
assert_contains "pushes $PROD_REG/alpha:2026.11.11" "$CALLS_TXT" "--tag $PROD_REG/alpha:2026.11.11"
assert_lacks "and no :latest" "$CALLS_TXT" "--tag $PROD_REG/alpha "
REGISTRY="$PROD_REG" run build.sh alpha
assert_eq "REGISTRY=$PROD_REG build.sh alpha (local): exits 0" 0 "$RC"
PUSH_NEEDS_DATED_TAG=1 refused "PUSH_NEEDS_DATED_TAG=1 build.sh alpha --push (any registry)" build.sh alpha --push

echo "Local builds, build.sh itself and build-dev.sh work as before"
run build-uat.sh alpha
assert_eq "uat alpha (local): exits 0" 0 "$RC"
assert_contains "tags :<DATE> locally" "$CALLS_TXT" "--tag demo.cr0.io/clouveinc8/alpha:$DATE_TAG"
assert_lacks "and pushes nothing" "$CALLS_TXT" "--push"
run build-prod.sh alpha --tag 2026.11.11
assert_eq "prod alpha --tag 2026.11.11 (local): exits 0" 0 "$RC"
run build.sh alpha --push
assert_eq "build.sh alpha --push on rig 0's machine: exits 0" 0 "$RC"
assert_contains "pushes :latest to rig 0's Harbor as before" "$CALLS_TXT" "--tag r0.clv.zone/e2eorg/alpha --provenance"
assert_contains "... which it learns from devenv/rig --env" "$RIG_TXT" "rig --env"
run build.sh alpha
assert_eq "build.sh alpha (local): asks devenv/rig nothing" "" "$RIG_TXT"
refused "build-dev.sh alpha --push (it would move dev's :latest)" build-dev.sh alpha --push
REGISTRY="$DEV_REG" refused "REGISTRY=$DEV_REG build.sh alpha --push" build.sh alpha --push
run build-e2e.sh alpha --push
assert_eq "build-e2e.sh alpha --push: exits 0" 0 "$RC"
assert_contains "pushes :latest to the rig's registry as before" "$CALLS_TXT" "--tag $E2E_REG/alpha --provenance"
FAKE_RIG_REGISTRY=r1.clv.zone run build-e2e.sh alpha --push
assert_eq "build-e2e.sh on rig 1's machine: exits 0" 0 "$RC"
assert_contains "build-e2e.sh on rig 1's machine pushes to rig 1's Harbor" "$CALLS_TXT" \
  "--tag r1.clv.zone/e2eorg/alpha --provenance"
assert_lacks "... and not to rig 0's" "$CALLS_TXT" "r0.clv.zone/"
FAKE_RIG_FAILS=1 run build-e2e.sh alpha --push
if [ "$RC" -ne 0 ]; then pass "build-e2e.sh on a machine that isn't a rig: exits non-zero"; else
  fail "build-e2e.sh on a machine that isn't a rig: exits non-zero"; fi
assert_eq "build-e2e.sh on a machine that isn't a rig: no docker call at all" "" "$CALLS_TXT"
mv "$WORK/devenv/rig" "$WORK/devenv/rig.off"
run build-e2e.sh alpha --push
if [ "$RC" -ne 0 ]; then pass "build-e2e.sh with no devenv/rig beside it: exits non-zero"; else
  fail "build-e2e.sh with no devenv/rig beside it: exits non-zero"; fi
assert_contains "build-e2e.sh with no devenv/rig beside it: says so" "$OUT_TXT" "devenv/rig"
assert_eq "build-e2e.sh with no devenv/rig beside it: no docker call at all" "" "$CALLS_TXT"
mv "$WORK/devenv/rig.off" "$WORK/devenv/rig"
REGISTRY="dev.reg.clouve.com/clouveinc8" refused "dev's externalURL host, dev.reg.clouve.com" build.sh alpha --push
echo "Every registry but the rig's follows both rules"
REGISTRY="evil-$PROD_HOST/x" refused "a host that only ends in prod's host is held to the rules like any other" \
  build.sh alpha --push
REGISTRY="harbor.new-env.example/proj" refused "a registry no list names yet (a new environment's Harbor)" \
  build.sh alpha --push
REGISTRY="$E2E_HOST.evil.com/x" refused "a host that only starts with the rig's isn't the rig's" build.sh alpha --push
REGISTRY="registry.clouve.dev/e2eorg" refused "the retired rig name registry.clouve.dev" build.sh alpha --push
REGISTRY="r.clv.zone/e2eorg" refused "the retired rig 0 image host r.clv.zone" build.sh alpha --push
REGISTRY="$(printf '%s' "$E2E_HOST" | tr '[:lower:]' '[:upper:]'):443/e2eorg" run build.sh alpha --push
assert_eq "the rig's host in upper case with a port: exits 0" 0 "$RC"

echo "build.sh's push goes to this machine's own rig, and only that rig's Harbor needs neither rule"
R1=r1.clv.zone
FAKE_RIG_REGISTRY="$R1" run build.sh alpha --push
assert_eq "build.sh alpha --push on rig 1's machine: exits 0" 0 "$RC"
assert_contains "... pushes :latest to rig 1's Harbor" "$CALLS_TXT" "--tag $R1/e2eorg/alpha --provenance"
assert_lacks "... and never names rig 0's r0.clv.zone" "$CALLS_TXT$OUT_TXT" "r0.clv.zone"
FAKE_RIG_REGISTRY="$R1" run build.sh gamma --push
assert_eq "build.sh gamma --push (an app and its db image) on rig 1's machine: exits 0" 0 "$RC"
assert_eq "... both images go to rig 1's Harbor" 2 "$(grep -cF -- "--tag $R1/e2eorg/gamma" <<< "$CALLS_TXT")"
assert_lacks "... and neither to rig 0's" "$CALLS_TXT$OUT_TXT" "r0.clv.zone"
FAKE_RIG_REGISTRY="$R1" run build.sh --all --push
assert_eq "build.sh --all --push on rig 1's machine: exits 0" 0 "$RC"
assert_eq "... all four images go to rig 1's Harbor" 4 "$(grep -F -- "buildx build" <<< "$CALLS_TXT" | grep -cF -- "--tag $R1/e2eorg/")"
assert_lacks "... and none to rig 0's" "$CALLS_TXT$OUT_TXT" "r0.clv.zone"
FAKE_RIG_REGISTRY="$R1" RUN_DIR="$M/apps/alpha" run ../../build.sh ./ --push
assert_eq "app-directory mode on rig 1's machine: exits 0" 0 "$RC"
assert_contains "... pushes to rig 1's Harbor" "$CALLS_TXT" "--tag $R1/e2eorg/alpha --provenance"
FAKE_RIG_REGISTRY="$R1" REGISTRY="r0.clv.zone/e2eorg" refused "rig 0's Harbor from rig 1's machine" \
  build.sh alpha --push
FAKE_RIG_REGISTRY="$R1" REGISTRY="R0.CLV.ZONE:443/e2eorg" refused "rig 0's Harbor from rig 1's machine, upper case" \
  build.sh alpha --push
REGISTRY="$R1/e2eorg" refused "rig 1's Harbor from rig 0's machine" build.sh alpha --push
FAKE_RIG_REGISTRY="R1.Clv.Zone" REGISTRY="$R1/e2eorg" run build.sh alpha --push
assert_eq "the machine's rig registry in mixed case: exits 0" 0 "$RC"
FAKE_RIG_REGISTRY="$R1" run build.sh alpha
assert_eq "build.sh alpha (local) on rig 1's machine: exits 0" 0 "$RC"
assert_contains "... tags the name the compose files run" "$CALLS_TXT" "--tag r0.clv.zone/e2eorg/alpha:$DATE_TAG"
assert_lacks "... and pushes nothing" "$CALLS_TXT" "--push"

echo "A machine that isn't a rig pushes nowhere by default and has no rig registry"
FAKE_RIG_FAILS=1 refused_norig "build.sh alpha --push on a machine that isn't a rig" build.sh alpha --push
assert_contains "... with devenv's own reason, its first stderr line" "$OUT_TXT" "rig: this machine has no rig (stub's reason)"
assert_lacks "... and only that line" "$OUT_TXT" "second stderr line"
FAKE_RIG_FAILS=1 refused_norig "build.sh --all --push on a machine that isn't a rig" build.sh --all --push
FAKE_RIG_FAILS=1 REGISTRY="r0.clv.zone/e2eorg" refused "rig 0's Harbor from a machine that isn't a rig" \
  build.sh alpha --push
FAKE_RIG_FAILS=1 REGISTRY="$R1/e2eorg" refused "rig 1's Harbor from a machine that isn't a rig" build.sh alpha --push
FAKE_RIG_FAILS=1 run build.sh alpha
assert_eq "build.sh alpha (local) on a machine that isn't a rig: exits 0" 0 "$RC"
FAKE_RIG_NO_REGISTRY=1 refused_norig "a rig definition with no RIG_REGISTRY_HOST" build.sh alpha --push
assert_contains "... says the definition names no RIG_REGISTRY_HOST" "$OUT_TXT" "RIG_REGISTRY_HOST"
FAKE_RIG_REGISTRY='bad host!' refused_norig "a RIG_REGISTRY_HOST that isn't a host name" build.sh alpha --push
mv "$WORK/devenv/rig" "$WORK/devenv/rig.off"
refused_norig "build.sh alpha --push with no devenv/rig beside it" build.sh alpha --push
assert_contains "... says there is no devenv/rig, and where it looked" "$OUT_TXT" "no $WORK/devenv/rig"
REGISTRY="r0.clv.zone/e2eorg" refused "rig 0's Harbor with no devenv/rig beside it" build.sh alpha --push
REGISTRY="$R1/e2eorg" refused "rig 1's Harbor with no devenv/rig beside it" build.sh alpha --push
run build.sh alpha
assert_eq "build.sh alpha (local) with no devenv/rig beside it: exits 0" 0 "$RC"
assert_contains "... tags the name the compose files run" "$CALLS_TXT" "--tag r0.clv.zone/e2eorg/alpha:$DATE_TAG"
run build-prod.sh alpha --push --tag 2026.11.11 --skip-new-disk-check
assert_eq "build-prod.sh with no devenv/rig beside it: exits 0 as before" 0 "$RC"
mv "$WORK/devenv/rig.off" "$WORK/devenv/rig"

echo "A rig definition that names a production wrapper's registry gets no exemption"
for reg in "$DEV_REG" "$UAT_REG" "$PROD_REG"; do
  host="${reg%%/*}"
  FAKE_RIG_REGISTRY="$host" REGISTRY="$reg" refused "a rig whose RIG_REGISTRY_HOST is $host: REGISTRY=$reg" \
    build.sh alpha --push
  FAKE_RIG_REGISTRY="$(printf '%s' "$host" | tr '[:lower:]' '[:upper:]')" refused_norig \
    "a rig whose RIG_REGISTRY_HOST is $host, upper case: no default push" build.sh alpha --push
done

echo "A rig definition that names any registry under clouve.com or cr0.io gets no exemption either"
# Each Harbor answers on a second host the wrappers don't name (strato's externalURL: dev.reg.clouve.com,
# demo.reg.clouve.com, registry.clouve.com), and an environment may bring more: build.sh takes no host under either
# production domain as a rig's.
for host in dev.reg.clouve.com demo.reg.clouve.com registry.clouve.com Registry.Clouve.COM clouve.com cr0.io \
    new.cr0.io harbor.new-env.clouve.com; do
  lc="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
  FAKE_RIG_REGISTRY="$host" REGISTRY="$lc/clouveinc8" refused "a rig whose RIG_REGISTRY_HOST is $host: REGISTRY=$lc/..." \
    build.sh alpha --push
  FAKE_RIG_REGISTRY="$host" refused_norig "a rig whose RIG_REGISTRY_HOST is $host: no default push" build.sh alpha --push
  assert_contains "... says it is a production registry" "$OUT_TXT" "production registry"
done
for host in xcr0.io clouve.com.rig.example notclouve.com; do
  FAKE_RIG_REGISTRY="$host" REGISTRY="$host/e2eorg" run build.sh alpha --push
  assert_eq "a rig registry only named like a production one ($host): exempt as the machine's rig's" 0 "$RC"
done

echo "The production wrappers never ask devenv/rig, and push as before on any machine"
for w in build-dev.sh build-uat.sh build-prod.sh; do
  FAKE_RIG_FAILS=1 run "$w" alpha --push --tag 2026.11.11 --skip-new-disk-check
  assert_eq "$w --push --tag on a machine that isn't a rig: exits 0" 0 "$RC"
  assert_eq "$w --push --tag: no devenv/rig call" "" "$RIG_TXT"
  FAKE_RIG_REGISTRY="$R1" refused "$w --push on rig 1's machine: needs a dated tag as before" "$w" alpha --push
  assert_eq "$w --push: no devenv/rig call" "" "$RIG_TXT"
done

echo "Only this machine's rig is exempt, whatever devenv/rigs/ holds"
# build.sh reads no rig definition itself: devenv/rig --env gives it the machine's own (devenv's lib/rig counts only
# rigN.env files and checks each one).
mkdir -p "$WORK/devenv/rigs"
printf 'RIG=rig7\nRIG_REGISTRY_HOST=registry.rig7.clouve.dev\n' > "$WORK/devenv/rigs/rig7.env"
printf 'RIG=rig1\nRIG_REGISTRY_HOST=stray.example\n' > "$WORK/devenv/rigs/rig1-old.env"
REGISTRY="registry.rig7.clouve.dev/e2eorg" refused "another rig's definition in devenv/rigs/" build.sh alpha --push
REGISTRY="stray.example/x" refused "a stray devenv/rigs/rig1-old.env" build.sh alpha --push
rm -rf "$WORK/devenv/rigs"
# The real rig definitions, when a devenv checkout is next to this repo: on each rig's machine, its own Harbor needs
# neither rule and is where a plain push goes, and every other rig's Harbor follows both.
DEVENV="$SRC/../devenv"
REAL_RIG_HOSTS="$(sed -nE 's/^RIG_REGISTRY_HOST="?([A-Za-z0-9.-]+)"?$/\1/p' "$DEVENV"/rigs/rig[0-9]*.env 2>/dev/null)"
if [ -n "$REAL_RIG_HOSTS" ]; then
  for host in $REAL_RIG_HOSTS; do
    FAKE_RIG_REGISTRY="$host" REGISTRY="$host/e2eorg" run build.sh alpha --push
    assert_eq "on the machine of the rig whose Harbor is $host (devenv's definitions): it needs neither rule" 0 "$RC"
    FAKE_RIG_REGISTRY="$host" run build.sh alpha --push
    assert_contains "on that machine, a plain push goes to $host" "$CALLS_TXT" "--tag $host/e2eorg/alpha --provenance"
    for other in $REAL_RIG_HOSTS; do
      [ "$other" = "$host" ] && continue
      FAKE_RIG_REGISTRY="$host" REGISTRY="$other/e2eorg" refused "on $host's rig, the other rig's Harbor $other" \
        build.sh alpha --push
    done
  done
else
  echo "  - skipped the devenv rig definitions check: no devenv checkout at $DEVENV"
fi

echo "Dev pushes need a dated tag too, and no image of the target may have it already"
run build-dev.sh alpha --push --tag 2026.11.13
assert_eq "build-dev.sh alpha --push --tag 2026.11.13: exits 0" 0 "$RC"
assert_contains "looks the tag up first" "$CALLS_TXT" "docker buildx imagetools inspect $DEV_REG/alpha:2026.11.13"
assert_contains "pushes $DEV_REG/alpha:2026.11.13" "$CALLS_TXT" "--tag $DEV_REG/alpha:2026.11.13"
assert_lacks "and no :latest" "$CALLS_TXT" "--tag $DEV_REG/alpha "
first_lookup="$(grep -n -F -- "imagetools inspect" <<< "$CALLS_TXT" | head -n 1 | cut -d: -f1)"
first_build="$(grep -n -F -- "buildx build" <<< "$CALLS_TXT" | head -n 1 | cut -d: -f1)"
if [ -n "$first_lookup" ] && [ -n "$first_build" ] && [ "$first_lookup" -lt "$first_build" ]; then
  pass "the lookup comes before the build"
else
  fail "the lookup comes before the build"
fi

# refused_existing LABEL SCRIPT ARGS...: exits non-zero, says why in a line that names the rule and not the typed tag,
# and builds nothing.
refused_existing() {
  local label="$1" tag
  shift
  run "$@"
  if [ "$RC" -ne 0 ]; then pass "$label: exits non-zero"; else fail "$label: exits non-zero"; fi
  assert_contains "$label: says the tag is already there" "$OUT_TXT" "already"
  assert_eq "$label: builds nothing" 0 "$(grep -cF -- "buildx build" <<< "$CALLS_TXT")"
  assert_eq "$label: prunes nothing" 0 "$(grep -cF -- "buildx prune" <<< "$CALLS_TXT")"
  for tag in "$@"; do
    case "$tag" in 20*) assert_lacks "$label: echoes nothing typed" "$OUT_TXT" "$tag" ;; esac
  done
}
EXISTING="$WORK/existing"
cat > "$EXISTING" <<EOT
$PROD_REG/alpha:2026.11.12
$UAT_REG/gamma-db:2026.11.12
$DEV_REG/alpha:2026.11.12
$E2E_REG/alpha:2026.10.12
EOT
export EXISTING
refused_existing "prod alpha --push --tag 2026.11.12 (4.5.5's tag on prod)" \
  build-prod.sh alpha --push --tag 2026.11.12 --skip-new-disk-check
refused_existing "uat gamma --push --tag 2026.11.12 (only its db image has the tag)" \
  build-uat.sh gamma --push --tag 2026.11.12 --skip-new-disk-check
assert_contains "uat gamma: looks up the app image" "$CALLS_TXT" "imagetools inspect $UAT_REG/gamma:2026.11.12"
assert_contains "uat gamma: looks up the db image" "$CALLS_TXT" "imagetools inspect $UAT_REG/gamma-db:2026.11.12"
refused_existing "dev alpha --push --tag 2026.11.12" build-dev.sh alpha --push --tag 2026.11.12
REGISTRY="$PROD_REG" refused_existing "REGISTRY=$PROD_REG build.sh alpha --push --tag 2026.11.12" \
  build.sh alpha --push --tag 2026.11.12
refused_existing "uat --all --push --tag 2026.11.12 (gamma's db image has it): no target is built" \
  build-uat.sh --all --push --tag 2026.11.12 --skip-new-disk-check
run build-uat.sh gamma --push --tag 2026.11.13 --skip-new-disk-check
assert_eq "uat gamma --push --tag 2026.11.13 (neither image has it): exits 0" 0 "$RC"
assert_eq "both of gamma's images are built" 2 "$(grep -cF -- "buildx build" <<< "$CALLS_TXT")"
INSPECT_SAYS='ERROR: context "x": not found' run build-prod.sh beta --push --tag 2026.11.13 --skip-new-disk-check
if [ "$RC" -ne 0 ]; then pass "an error that ends in \"not found\" but isn't about the image: exits non-zero"; else
  fail "an error that ends in \"not found\" but isn't about the image: exits non-zero"; fi
assert_eq "... and builds nothing" 0 "$(grep -cF -- "buildx build" <<< "$CALLS_TXT")"
INSPECT_SAYS="ERROR: $PROD_REG/beta:2026.11.13: manifest unknown: MANIFEST_UNKNOWN" \
  run build-prod.sh beta --push --tag 2026.11.13 --skip-new-disk-check
assert_eq "the registry's own MANIFEST_UNKNOWN for that image counts as not found: exits 0" 0 "$RC"
INSPECT_FAILS=1 run build-prod.sh beta --push --tag 2026.11.13 --skip-new-disk-check
if [ "$RC" -ne 0 ]; then pass "a lookup that fails (not \"not found\"): exits non-zero"; else fail "a lookup that fails (not \"not found\"): exits non-zero"; fi
assert_contains "a lookup that fails: says it couldn't check" "$OUT_TXT" "couldn't check"
assert_eq "a lookup that fails: builds nothing" 0 "$(grep -cF -- "buildx build" <<< "$CALLS_TXT")"
assert_lacks "a lookup that fails: echoes nothing typed" "$OUT_TXT" "2026.11.13"
run build-e2e.sh alpha --push --tag 2026.10.12
assert_eq "the rig: build-e2e.sh re-pushes the E2E fixture tag (exits 0)" 0 "$RC"
assert_eq "the rig: no lookup" 0 "$(grep -cF -- "imagetools inspect" <<< "$CALLS_TXT")"
FAKE_RIG_REGISTRY=r1.clv.zone REGISTRY="$E2E_REG" refused_existing \
  "rig 0's Harbor from rig 1's machine: the tag is looked up, and rig 0's fixture tag is refused" \
  build.sh alpha --push --tag 2026.10.12
assert_contains "... it looked rig 0's image up" "$CALLS_TXT" "imagetools inspect $E2E_REG/alpha:2026.10.12"
PUSH_NEEDS_DATED_TAG=1 refused_existing "PUSH_NEEDS_DATED_TAG=1 build-e2e.sh alpha --push --tag 2026.10.12" \
  build-e2e.sh alpha --push --tag 2026.10.12
unset EXISTING

echo "Clouve's own image label: 0 on a push to a project that isn't Clouve's own, untouched everywhere else (D503-1272)"
# labels N WANT LABEL: the last run exited 0 and made N builds, WANT of them with the label at 0, and no other --label.
labels() {
  local builds
  builds="$(grep -F -- "docker buildx build" <<< "$CALLS_TXT")"
  assert_eq "$3: exits 0" 0 "$RC"
  assert_eq "$3: $1 build(s)" "$1" "$(grep -c . <<< "$builds")"
  assert_eq "$3: $2 with the label at 0" "$2" "$(grep -cF -- " --label io.clouve.signal=0 " <<< "$builds")"
  assert_eq "$3: no other label" "$2" "$(grep -oF -- "--label" <<< "$builds" | grep -c .)"
}
T=2026.11.15
run build-e2e.sh gamma --push
labels 2 2 "build-e2e.sh gamma --push (an app and its db image)"
assert_contains "... and says so" "$OUT_TXT" "io.clouve.signal=0: r0.clv.zone/e2eorg isn't one of Clouve's own projects"
FAKE_RIG_REGISTRY="$R1" run build.sh gamma --push
labels 2 2 "build.sh gamma --push with no REGISTRY, rig 1's machine"
run build.sh --all --push
labels 4 4 "build.sh --all --push with no REGISTRY"
for reg in "$PROD_HOST/acme12" "$UAT_HOST/clouveinc80" "$UAT_HOST/clouveinc8x" "$UAT_HOST/acme/clouveinc8" \
    clouveinc8 clouveinc8/x gcr.io.example/clouve-e2e xgcr.io/clouve-e2e; do
  REGISTRY="$reg" run build.sh gamma --push --tag "$T"
  labels 2 2 "REGISTRY=$reg"
done
for w in build-dev.sh build-uat.sh build-prod.sh; do
  run "$w" gamma --push --tag "$T" --skip-new-disk-check
  labels 2 0 "$w gamma --push (Clouve's own project)"
  assert_lacks "... and says nothing about the label" "$OUT_TXT" "io.clouve.signal"
done
for reg in r0.clv.zone/clouveinc r0.clv.zone/clouveinc4 registry.clouve.com/clouveinc327 "https://$UAT_HOST:443/clouveinc8/" \
    gcr.io/clouve-e2e GCR.IO/clouve-e2e us.gcr.io/clouve-e2e; do
  REGISTRY="$reg" run build.sh gamma --push --tag "$T"
  labels 2 0 "REGISTRY=$reg"
done
run build.sh gamma
labels 2 0 "build.sh gamma (local, tagged r0.clv.zone/e2eorg)"
run build-e2e.sh gamma
labels 2 0 "build-e2e.sh gamma (local)"
assert_lacks "... and says nothing about the label" "$OUT_TXT" "io.clouve.signal"

echo ""
if [[ "$FAILED" -eq 0 ]]; then
  echo "All build push-tag tests passed."
else
  echo "Some build push-tag tests FAILED."
fi
exit "$FAILED"
