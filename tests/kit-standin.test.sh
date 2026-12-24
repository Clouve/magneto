#!/bin/bash
# ============================================================================
# The stand-in in the WordPress and Nextcloud images (D503-216, D503-217, D503-363)
# ============================================================================
# WordPress and Nextcloud take the same image/standin/ folder (standin.sh, answer.sh, page.html.tpl) and Dockerfile
# block as the Moodle, Gibbon, ownCloud and Odoo images. tests/standin.test.sh checks those four; this test runs that
# file's own checks, unchanged, on these two: it copies standin.test.sh with its list of apps set to wordpress and
# nextcloud, so every check APPS adds there reaches these images too. Among them (D503-363): the listener and an answer
# have no_new_privs (NoNewPrivs 1), a bounding set that holds only the capability to bind a port below 1024 (both
# images serve on 80), and no file the caller had open.
#
# static   the two copies are byte for byte the Moodle image's, each Dockerfile copies standin/ and adds busybox-static,
#          each entrypoint sources standin.sh, names its app, starts the set-up page for an install or a redo, and
#          stops the stand-in right before its exec, ending the set-up's limit on the line before.
# images   standin.test.sh's in-image checks, as root in each image with no network.
#
# Usage: bash tests/kit-standin.test.sh [--image <app>=<ref>]... [static|wordpress|nextcloud]...
# The images default to r0.clv.zone/e2eorg/<app>:latest (./build.sh <app> first). Containers are named
# ${KIT_STANDIN_TEST_PREFIX:-kit-standin}-<pid>-<app>. Needs Docker for the images. About a minute.
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC="$SCRIPT_DIR/standin.test.sh"
ARGS=()
CASES=()
# shellcheck disable=SC2016  # the usage's sed pattern
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == wordpress=?* || "${2:-}" == nextcloud=?* ]] || { echo "--image takes wordpress=<ref> or nextcloud=<ref>" >&2; exit 2; }
      ARGS+=(--image "$2")
      shift ;;
    static | wordpress | nextcloud) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^\${KIT/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf -- "$WORK"' EXIT

# The copy: standin.test.sh with only its list of apps (and the names its arguments take) changed. Each change is
# checked, so a standin.test.sh that no longer has the line fails here instead of testing the four images again.
copy="$WORK/standin-kit.test.sh"
ok=1
# shellcheck disable=SC2016  # sed's patterns and grep's text hold standin.test.sh's own $ words
sed -e 's/^APPS=(moodle gibbon owncloud odoo)$/APPS=(wordpress nextcloud)/' \
  -e "s|^REPO=\"\$(cd \"\$SCRIPT_DIR/..\" \&\& pwd)\"\$|REPO=$(printf '%q' "$REPO")|" \
  -e 's/^    static | moodle | gibbon | owncloud | odoo) CASES+=("\$1") ;;$/    static | wordpress | nextcloud) CASES+=("$1") ;;/' \
  -e 's/is the same in the four images/is the same in the two images and the four of standin.test.sh/' \
  "$SRC" > "$copy" || ok=0
grep -qx 'APPS=(wordpress nextcloud)' "$copy" || ok=0
grep -qxF "REPO=$(printf '%q' "$REPO")" "$copy" || ok=0
# shellcheck disable=SC2016  # standin.test.sh's text
grep -qx '    static | wordpress | nextcloud) CASES+=("$1") ;;' "$copy" || ok=0
if [ "$ok" != 1 ]; then
  printf "  ${RED}FAIL${NC} %s\n" "standin.test.sh has its repository line, its list of apps and its argument names where this test changes them"
  exit 1
fi
printf "  ${GREEN}PASS${NC} %s\n" "standin.test.sh's checks, with its list of apps set to wordpress and nextcloud"

FAILED=0
# The copies are the same as the four APPS images' (standin.test.sh's static case compares only the apps it lists).
for f in standin.sh answer.sh page.html.tpl; do
  if [ "$(for a in moodle gibbon owncloud odoo wordpress nextcloud; do md5sum < "$REPO/apps/$a/image/standin/$f"; done | sort -u | wc -l)" = 1 ]; then
    printf "  ${GREEN}PASS${NC} %s\n" "standin/$f is the same in the six images"
  else
    printf "  ${RED}FAIL${NC} %s\n" "standin/$f is the same in the six images"
    FAILED=1
  fi
done

STANDIN_TEST_PREFIX="${KIT_STANDIN_TEST_PREFIX:-kit-standin}" bash "$copy" "${ARGS[@]}" "${CASES[@]}" || FAILED=1
exit "$FAILED"
