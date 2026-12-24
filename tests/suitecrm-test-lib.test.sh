#!/bin/bash

# ============================================================================
# The SuiteCRM test lib's image names
# ============================================================================
# tests/lib/suitecrm-test-lib.sh builds the images a test isn't given and
# removes them when the test ends. Two runs on one machine at once, each with
# its own SC_PREFIX, must not remove each other's images: a run that ends
# while another is still starting containers would take that run's image away
# ("Unable to find image" in the middle of its case).
#
# Checks, with three runs (processes that source the lib), B still going
# while C and A end. Each run does what the SuiteCRM test files do: after
# sourcing the lib, it appends its own part to SC_PREFIX
# (suitecrm-image.test.sh appends img-, suitecrm-entrypoint.test.sh ep-). A
# and B have one SUITECRM_TEST_PREFIX (the caller's or this test's) and differ in their
# parts, so a tag made from anything but SC_PREFIX as it is when the image is
# built fails here. C has B's part and its own SUITECRM_TEST_PREFIX, as two
# lanes running one test file do, so a lib that leaves that variable out of
# SC_PREFIX fails here:
#   - each run's database image carries its own prefix;
#   - C's differs from B's;
#   - C's and A's cleanups remove the images they built;
#   - and leave B's.
#
# Usage: bash tests/suitecrm-test-lib.test.sh
#   SUITECRM_LIB_TEST_PREFIX  the two runs' own parts start with it
#                             (default sc-lib-t-<pid>-)
# Needs Docker. It builds apps/suitecrm/image/mariadb (from the cache when
# it's there) and leaves no image or container of its own.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/lib/suitecrm-test-lib.sh"
# shellcheck source=lib/suitecrm-test-lib.sh
. "$LIB"
# shellcheck source=lib/early-grep.sh
. "$SCRIPT_DIR/lib/early-grep.sh"
early_grep_check pass fail "$SCRIPT_DIR/suitecrm-test-lib.test.sh" || fail "tests/lib/early-grep.sh is there and runs"

P="${SUITECRM_LIB_TEST_PREFIX:-sc-lib-t-$$-}"
PA="${P}a-"
PB="${P}b-"
# A and B share one SUITECRM_TEST_PREFIX: the caller's, or this test's default from the lib. Each is a process of its own,
# so the lib's default would give them two, and a tag that leaves out their own parts would pass. C's is that and its part.
export SUITECRM_TEST_PREFIX="${SUITECRM_TEST_PREFIX:-$SC_PREFIX}"
PC_ENV="${SUITECRM_TEST_PREFIX}${P}c-"
ref_a="" ref_b="" ref_c=""

# shellcheck disable=SC2329  # the EXIT trap runs it
cleanup() {
  [ -n "$ref_b" ] && docker rmi -f "$ref_b" >/dev/null 2>&1
  [ -n "$ref_c" ] && docker rmi -f "$ref_c" >/dev/null 2>&1
  [ -n "$ref_a" ] && docker rmi -f "$ref_a" >/dev/null 2>&1
}
trap cleanup EXIT

# build_db PART [cleanup]: a run that appends PART to SC_PREFIX after sourcing the lib, as the test files do, builds
# its database image and prints its name; with "cleanup" the run then ends, as a test's EXIT trap ends it.
build_db() {
  bash -c '
    . "$1"
    SC_PREFIX="${SC_PREFIX}$2"
    sc_image suitecrm-mariadb > /dev/null || exit 1
    echo "${SC_IMAGE[suitecrm-mariadb]}"
    [ "${3:-}" = cleanup ] && sc_cleanup
    exit 0' _ "$LIB" "$1" "${2:-}"
}

echo
echo "Three runs at once: B still going while C and A end"
ref_b="$(build_db "$PB")"
ref_c="$(SUITECRM_TEST_PREFIX="$PC_ENV" build_db "$PB" cleanup)"
ref_a="$(build_db "$PA" cleanup)"
if [ -z "$ref_a" ] || [ -z "$ref_b" ] || [ -z "$ref_c" ]; then
  fail "all three runs build apps/suitecrm/image/mariadb"
else
  pass "all three runs build apps/suitecrm/image/mariadb"
  if [[ "$ref_a" == *"$PA"* && "$ref_b" == *"$PB"* && "$ref_c" == *"$PC_ENV$PB"* ]]; then
    pass "each run's database image carries its own prefix ($ref_a, $ref_b, $ref_c)"
  else
    fail "each run's database image carries its own prefix"
    printf '       A: %s\n       B: %s\n       C: %s\n' "$ref_a" "$ref_b" "$ref_c"
  fi
  if [ "$ref_c" != "$ref_b" ]; then
    pass "C, with B's part and its own SUITECRM_TEST_PREFIX, gets another image than B"
  else
    fail "C, with B's part and its own SUITECRM_TEST_PREFIX, gets another image than B ($ref_c)"
  fi
  if docker image inspect "$ref_c" > /dev/null 2>&1; then
    fail "C's cleanup removes the image C built"
  else
    pass "C's cleanup removes the image C built"
  fi
  if docker image inspect "$ref_a" > /dev/null 2>&1; then
    fail "A's cleanup removes the image A built"
  else
    pass "A's cleanup removes the image A built"
  fi
  if docker image inspect "$ref_b" > /dev/null 2>&1; then
    pass "and leaves B's, which B is still using"
  else
    fail "and leaves B's, which B is still using"
  fi
fi

echo
if [ "$FAILED" -eq 0 ]; then
  echo "SuiteCRM test lib checks passed."
else
  echo "SuiteCRM test lib checks FAILED."
fi
exit "$FAILED"
