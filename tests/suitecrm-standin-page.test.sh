#!/bin/bash
# ============================================================================
# SuiteCRM's stopped page names the AI Assistant only where there is one
# (D503-1351, D503-1360)
# ============================================================================
# The AI Assistant is chosen at install, and only then does the platform set
# CLOUVE_OPS_PASSWORD. In the image, without a network: the entrypoint's own
# lines decide sc_has_assistant with the password, without it and with an
# empty one; lib.sh's sc_standin_page makes the page's files; and the page is
# read over HTTP. A page left from an earlier start with the assistant loses
# its line at the next start without it. The scripts come from this folder,
# not from the image, which gives PHP and the paths.
#
# Usage: bash tests/suitecrm-standin-page.test.sh [IMAGE]
#        (default: the image that build.sh suitecrm tags). About 5 seconds.
# ============================================================================
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG="${1:-suitecrm:latest}"
FAILED=0; PASSED=0
assert_eq() { if [ "$2" = "$3" ]; then PASSED=$((PASSED + 1)); echo "  PASS $1"; else FAILED=$((FAILED + 1)); echo "  FAIL $1"; echo "       expected: $2"; echo "       actual:   $3"; fi; }
if ! docker image inspect "$IMG" > /dev/null 2>&1; then echo "No image $IMG on this machine (./build.sh suitecrm, or give one)." >&2; exit 2; fi
out="$(docker run --rm -i --network none -u 0 -v "$REPO/apps/suitecrm/image/installer:/t:ro" --entrypoint bash "$IMG" -s 2>&1 <<'IN'
cd /t && . ./lib.sh
lines="$(grep -E '^(sc_ops_password=.*|sc_has_assistant=no|    sc_has_assistant=yes)$' entrypoint.sh)"
[ "$(wc -l <<< "$lines")" = 3 ] || echo "lines: $lines"
decide() {   # what the entrypoint does with this CLOUVE_OPS_PASSWORD
  unset sc_has_assistant
  sc_ops_password=${CLOUVE_OPS_PASSWORD-}
  eval "$(sed -n '/^sc_has_assistant=no$/,/^    sc_has_assistant=yes$/p' entrypoint.sh)"$'\nfi'
}
php -S 127.0.0.1:8099 standin-router.php > /dev/null 2>&1 & php=$!
for ((i = 0; i < 100; i++)); do (exec 3<> /dev/tcp/127.0.0.1/8099) 2> /dev/null && break; sleep 0.1; done
for how in set unset empty; do
  case $how in set) CLOUVE_OPS_PASSWORD=x ;; unset) unset CLOUVE_OPS_PASSWORD ;; empty) CLOUVE_OPS_PASSWORD='' ;; esac
  decide
  for page in attention restoring starting; do
    sc_standin_page $page
    echo "$how $page $(curl -s http://127.0.0.1:8099/ | sed -n 's/.*<h1>\(.*\)<\/h1><p>\(.*\)<\/p>.*/\1: \2/p')"
  done
done
kill "$php"
IN
)"
line() { sed -n "s/^$1 //p" <<< "$out"; }
said="SuiteCRM needs attention: SuiteCRM was not started, because the site has to be repaired first. Please contact support"
assert_eq "with the AI Assistant, the page sends people to it too" "$said, or ask the AI Assistant to look at it." "$(line 'set attention')"
assert_eq "without it, only to support" "$said." "$(line 'unset attention')"
assert_eq "an empty CLOUVE_OPS_PASSWORD is no AI Assistant" "$said." "$(line 'empty attention')"
assert_eq "the two other pages never name it" "6 0" "$(grep -cE '^(set|unset|empty) (restoring|starting) SuiteCRM is' <<< "$out") $(grep -E '^[a-z]+ (restoring|starting)' <<< "$out" | grep -c Assistant)"
[ "$FAILED" -eq 0 ] || sed 's/^/    | /' <<< "$out"
echo; echo "suitecrm-standin-page: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
