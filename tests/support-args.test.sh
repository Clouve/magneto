#!/bin/bash
# ============================================================================
# The arguments of two support scripts run as root on a customer's site (D503-1299, D503-1300)
# ============================================================================
# SuiteCRM's installer/release-scheduler.sh releases a held scheduler, and Nextcloud's installer/repair.sh puts back a
# missing piece. Neither takes an argument. -h or --help, alone, prints the script's header with status 0, and any
# other argument is refused with status 2 before anything is read or changed. Each case runs on a site the script would
# act on, in the app's image as root with no network, with this checkout's installer files over the image's:
#
# suitecrm   a held scheduler (tmp/clouve-backup/scheduler-held, root's folder) and a stand-in php that records each
#            call: the bare call releases it (the hold file gone, the setting written and read back: two calls);
#            --help, -h, a word, and --help with a word leave the hold and make no call.
# nextcloud  a recorded install whose version.php is gone, its config.php naming the image's version: the bare call
#            copies version.php from the image; the same four calls copy nothing.
#
# Moodle's, Gibbon's and ownCloud's repair.sh have the same cases in tests/repair.test.sh.
#
# usage      this test's own and tests/repair.test.sh's: a case name they don't take (suitcrm) prints their three
#            Usage lines on stderr, the header's end, and nothing more, with status 2 (D503-1337). No Docker.
#
# Usage: bash tests/support-args.test.sh [--image <app>=<ref>]... [usage|suitecrm|nextcloud]...
# The images default to r0.clv.zone/e2eorg/<app>:latest (./build.sh <app> first). The containers are named
# ${SUPPORT_ARGS_TEST_PREFIX:-support-args}-<pid>-<app>. Needs Docker. Under a minute.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
APPS=(suitecrm nextcloud)
declare -A IMAGE=()
for a in "${APPS[@]}"; do IMAGE[$a]="r0.clv.zone/e2eorg/$a:latest"; done
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      a="${2%%=*}"
      if [[ "${2:-}" != *=?* || -z "${IMAGE[$a]+x}" ]]; then echo "--image takes <app>=<ref>, <app> one of ${APPS[*]}" >&2; exit 2; fi
      IMAGE[$a]="${2#*=}"
      shift ;;
    usage | suitecrm | nextcloud) CASES+=("$1") ;;
    *) sed -n '/^#/!q; s/^# \{0,1\}//; /^Usage:/,$p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(usage "${APPS[@]}")

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

PREFIX="${SUPPORT_ARGS_TEST_PREFIX:-support-args}-$$"
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local a
  for a in "${APPS[@]}"; do docker rm -f "$PREFIX-$a" > /dev/null 2>&1; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# What both checks start with, in the image as root: this checkout's installer files over the image's, and the
# helper. $1 is the image's installer folder, $2 the script, $3 the first words of its header.
cat > "$WORK/common.sh" <<'EOF'
set -u
INST="$1" HEAD="$3"
find /checkout-installer -maxdepth 1 -type f -exec cp {} "$INST/" \;
S="$INST/$2"
mkdir -p /t/bin && chmod 755 /t /t/bin
# args WORD...: the script given these words: its status, whether it printed its header, and whether it said "Nothing
# was changed".
args() {
  local o rc
  o="$(bash "$S" "$@" 2>&1)"; rc=$?
  echo "$rc $(grep -c "^$HEAD" <<< "$o") $(grep -c 'Nothing was changed' <<< "$o")"
}
EOF

# --- suitecrm -------------------------------------------------------------------------------------------------------
cat > "$WORK/suitecrm.sh" <<'EOF'
. /work/common.sh /clouve/suitecrm/installer release-scheduler.sh "Releases the held scheduler"
# The stand-in php runs as www-data (sc_as_www keeps PATH): it records each call, and answers "on" for the setting once
# scheduler-setting.php has written it.
mkdir -p -m 777 /t/s
cat > /t/bin/php <<'P'
#!/bin/bash
printf '%s\n' "php $*" >> /t/s/calls
case "$*" in
  *scheduler-setting.php\ on*) : > /t/s/on ;;
  *settings.php\ scheduler*) [ -e /t/s/on ] && echo on ;;
esac
exit 0
P
chmod 755 /t/bin/php
export PATH="/t/bin:$PATH"
D=/var/www/html/tmp/clouve-backup
fresh() { rm -rf "$D" /t/s/calls /t/s/on; mkdir -p /var/www/html/tmp; mkdir -m 700 "$D"; : > "$D/scheduler-held"; }
state() { echo "$([ -e "$D/scheduler-held" ] && echo held || echo released) $(cat /t/s/calls 2> /dev/null | wc -l)"; }
fresh; echo "bare $(args) $(state)"
for w in --help -h x '--help x' on; do
  # shellcheck disable=SC2086  # the words split as given
  fresh; echo "args $w: $(args $w) $(state)"
done
EOF

# --- nextcloud ------------------------------------------------------------------------------------------------------
cat > "$WORK/nextcloud.sh" <<'EOF'
. /work/common.sh /clouve/nextcloud/installer repair.sh "repair.sh: support puts back"
H=/var/www/html
export NEXTCLOUD_DB_HOST=nextcloud-mariadb NEXTCLOUD_DB_NAME=nextcloud NEXTCLOUD_DB_USER=nextcloud
export NEXTCLOUD_DB_PASSWORD=pw
# shellcheck disable=SC2016  # PHP code
V="$(php -r 'require "/usr/src/nextcloud/version.php"; echo implode(".", $OC_Version);')"
fresh() {
  find "$H" -mindepth 1 -delete; chown www-data:www-data "$H"
  mkdir -m 700 "$H/_oc_upgrade"; date > "$H/_oc_upgrade/installed"
  mkdir "$H/config"
  printf "<?php\n\$CONFIG = array (\n  'installed' => true,\n  'version' => '%s',\n);\n" "$V" > "$H/config/config.php"
  chown -R www-data:www-data "$H/config"
}
state() { [ -e "$H/version.php" ] && echo version.php || echo none; }
fresh; echo "bare $(args) $(state)"
for w in --help -h x '--help x'; do
  # shellcheck disable=SC2086  # the words split as given
  fresh; echo "args $w: $(args $w) $(state)"
done
EOF

# in_image APP: the app's check in its image; prints its result lines.
in_image() {
  # shellcheck disable=SC2086  # HOG_CPUSET's option is one word or none
  docker run --rm --name "$PREFIX-$1" --network none -u 0 ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --entrypoint bash \
    -v "$REPO/apps/$1/image/installer:/checkout-installer:ro" -v "$WORK:/work:ro" "${IMAGE[$1]}" "/work/$1.sh" 2>&1
}
# line KEY: what the check printed after "KEY " (a fixed string, matched at the line's start).
line() { awk -v k="$1 " 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' <<< "$OUT"; }

case_suitecrm() {
  echo "suitecrm: ${IMAGE[suitecrm]}"
  OUT="$(in_image suitecrm)"
  assert_eq "no argument: the scheduler released, the setting written and read back" "0 0 0 released 2" "$(line bare)"
  assert_eq "--help alone: the header, status 0, the hold kept, no call" "0 1 0 held 0" "$(line 'args --help:')"
  assert_eq "... and -h" "0 1 0 held 0" "$(line 'args -h:')"
  assert_eq "a word it doesn't take: refused with status 2, the hold kept, no call" "2 0 1 held 0" "$(line 'args x:')"
  assert_eq "... --help with a word after it" "2 0 1 held 0" "$(line 'args --help x:')"
  assert_eq "... and on, a word the skill's own scheduler.sh takes" "2 0 1 held 0" "$(line 'args on:')"
}

case_nextcloud() {
  echo "nextcloud: ${IMAGE[nextcloud]}"
  OUT="$(in_image nextcloud)"
  assert_eq "no argument: version.php copied back from the image" "0 0 0 version.php" "$(line bare)"
  assert_eq "--help alone: the header, status 0, nothing copied" "0 1 0 none" "$(line 'args --help:')"
  assert_eq "... and -h" "0 1 0 none" "$(line 'args -h:')"
  assert_eq "a word it doesn't take: refused with status 2, nothing copied" "2 0 1 none" "$(line 'args x:')"
  assert_eq "... and --help with a word after it" "2 0 1 none" "$(line 'args --help x:')"
}

case_usage() {
  local t o rc n first last
  echo "usage: the tests' own, on a case name they don't take"
  for t in support-args repair; do
    o="$(bash "$SCRIPT_DIR/$t.test.sh" suitcrm 2>&1 > /dev/null)"; rc=$?
    n="$(grep -c '' <<< "$o")"; first="$(head -n 1 <<< "$o")"; last="$(tail -n 1 <<< "$o")"
    [[ $first == "Usage: bash tests/$t.test.sh "* ]] && first=usage-first
    [[ $last == *"Needs Docker."* ]] && last=docker-last
    assert_eq "$t.test.sh suitcrm: status 2 and its three Usage lines, nothing more" \
      "2 3 usage-first docker-last" "$rc $n $first $last"
  done
}

for c in "${CASES[@]}"; do
  declare -F "case_$c" > /dev/null || fail "$c: this test has no case_$c"
  "case_$c"
done
if [ "$FAILED" = 0 ]; then echo "All support-script argument checks passed"
else echo "Some support-script argument checks FAILED"; exit 1; fi
