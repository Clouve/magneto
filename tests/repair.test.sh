#!/bin/bash
# ============================================================================
# Support's repair of a stopped site, installer/repair.sh in the Moodle, Gibbon and ownCloud images (design-kit d6 m4)
# ============================================================================
# When the install gate stops a start because one piece of a finished site is gone, and its STOPPED line says
# "Clouve support puts the missing piece back from the image", support runs the image's repair.sh as root in the
# waiting container. The cut-install tests run it for real, as each README gives it, on a real site (finished). This
# test runs each image's repair.sh with this checkout's installer files, as root with no network, with stand-ins for
# mysql (the site's database: what it answers, and a hook that runs during a query) and for perl (a hook that runs
# just before perl's write):
#
# moodle    config.php gone: a new one, www-data's, mode 644, that PHP reads back with the deployment's settings (a
#           password with quotes, a backslash, $ and a backtick, byte for byte); a link put at config.php just before
#           the write is left alone, and nothing is written through it; the rolesactive mark set again (UPDATE, or
#           INSERT when the row is gone), only with a record that the install finished; every refusal (nothing to put
#           back, the restore, the README's steps for a cut before 5.0.3, the database unreadable, not root, a setting
#           missing) writes nothing.
# gibbon    the same for config.php: Gibbon's variables read back by PHP, a new guid each time in Gibbon's form; a
#           folder, a link or an empty file at config.php is renamed aside, never followed or read, and a new
#           config.php written; a link put there just before the write is left alone; the refusals.
# owncloud  'installed' => false becomes true, or the line goes in after "$CONFIG = array (", and nothing else in
#           config.php changes, its owner, group and mode included; config.php swapped for a link while the database
#           is asked is never written through; a link at config.php from the start gets the restore; the refusals.
# Each: no password on any command line (the stand-ins record theirs) or in repair.sh's output. And on a site it would
# repair, -h or --help alone prints repair.sh's header with status 0, and any other argument is refused with status 2,
# with no call to the database or perl and nothing written (D503-1300; nextcloud's: tests/support-args.test.sh).
#
# Usage: bash tests/repair.test.sh [--image <app>=<ref>]... [moodle|gibbon|owncloud]...
# The images default to r0.clv.zone/e2eorg/<app>:latest (./build.sh <app> first). The containers are named
# ${REPAIR_TEST_PREFIX:-repair}-<pid>-<app>. Needs Docker. About a minute.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
APPS=(moodle gibbon owncloud)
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
    moodle | gibbon | owncloud) CASES+=("$1") ;;
    *) sed -n '/^#/!q; s/^# \{0,1\}//; /^Usage:/,$p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=("${APPS[@]}")

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

PREFIX="${REPAIR_TEST_PREFIX:-repair}-$$"
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local a
  for a in "${APPS[@]}"; do docker rm -f "$PREFIX-$a" > /dev/null 2>&1; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# What every app's check starts with, in the image as root: this checkout's installer files over the image's, the
# stand-ins, and the helpers. $1 is the image's installer folder. The stand-in mysql records its arguments in
# /t/argv, answers from /t/answers (sourced; $q is the query), says the database is down while /t/db-down exists, and
# runs /t/on-<name> once when /t/answers calls hook <name>; the stand-in perl runs /t/on-perl once, before a write
# that opens config.php with O_NOFOLLOW.
cat > "$WORK/common.sh" <<'EOF'
set -u
INST="$1"
was_exec=no; [ -x "$INST/repair.sh" ] && was_exec=yes
find /checkout-installer -maxdepth 1 -type f -exec cp {} "$INST/" \;
R="$INST/repair.sh"
mkdir -p /t/bin /t/outside
cat > /t/bin/mysql <<'M'
#!/bin/bash
printf '%s\n' "mysql $*" >> /t/argv
q="${*: -1}"
[ -e /t/db-down ] && { echo "ERROR 2002 (HY000): Can't connect" >&2; exit 1; }
hook() { if [ -e "/t/on-$1" ]; then . "/t/on-$1"; rm -f "/t/on-$1"; fi; }
. /t/answers
M
cat > /t/bin/perl <<'P'
#!/bin/bash
printf '%s\n' "perl $*" >> /t/argv
case "$*" in *O_NOFOLLOW*config.php*) if [ -e /t/on-perl ]; then . /t/on-perl; rm -f /t/on-perl; fi ;; esac
exec /usr/bin/perl "$@"
P
chmod 755 /t/bin/mysql /t/bin/perl
export PATH="/t/bin:$PATH"
# A password with both quotes, a backslash, a dollar and a backtick: the file must hold it as PHP reads it.
PW='p'"'"'a\s"s$x`y'
run() { out="$(bash "$R" 2>&1)"; rc=$?; }
# args WORD...: repair.sh given these words: its status, whether it printed its header, whether it said "Nothing was
# changed", and how many calls the stand-ins recorded.
args() {
  local o rc
  o="$(bash "$R" "$@" 2>&1)"; rc=$?
  echo "$rc $(grep -c '^repair.sh: support puts back' <<< "$o") $(grep -c 'Nothing was changed' <<< "$o")" \
    "$(cat /t/argv 2> /dev/null | wc -l)"
}
said() { grep -c "^\[clouve-repair\] $1" <<< "$out"; }
outside() { printf '%s %s' "$(cat /t/outside/target)" "$(ls -A /t/outside | tr '\n' ,)"; }
quiet() { echo "$(grep -cF -- "$PW" <<< "$out") $(grep -cF -- "$PW" < <(cat /t/argv 2> /dev/null))"; }
echo "repair-in-image $was_exec"
EOF

# --- moodle ---------------------------------------------------------------------------------------------------------
cat > "$WORK/moodle.sh" <<'EOF'
. /work/common.sh /clouve/moodle/installer
H=/var/www/html
cat > /t/answers <<'A'
case "$q" in
  *table_collation*) hook collation; echo utf8mb4_unicode_ci ;;
  *"table_name = 'mdl_config'"*) cat /t/has ;;
  *"SELECT value FROM mdl_config WHERE name = 'rolesactive'"*) cat /t/active ;;
  UPDATE* | INSERT*) printf '%s\n' "$q" >> /t/writes; echo 1 > /t/active ;;
  *) echo "unexpected query: $q" >&2; exit 1 ;;
esac
A
export DB_HOST=moodle-mysql DB_NAME=moodle DB_USER=moodle DB_PASSWORD="$PW" MOODLE_URL=https://moodle.example.test
fresh() {
  find "$H" -mindepth 1 -delete; mkdir -m 700 "$H/.clouve-state"; date > "$H/.clouve-state/installed"
  echo 1 > /t/has; echo 1 > /t/active; rm -f /t/on-* /t/writes /t/db-down /t/argv; echo outside > /t/outside/target
}
here() { ls -A "$H" | grep -v '^\.clouve-state$' | tr '\n' ,; }
# What PHP reads from the new config.php, without Moodle's setup.php.
READ='$s = file_get_contents("/var/www/html/config.php");
$s = str_replace("require_once(__DIR__ . \x27/lib/setup.php\x27);", "", $s, $n);
eval("?>" . $s);
echo $n, " ", ($CFG->dbpass === getenv("DB_PASSWORD") ? "same" : "differs"), " ", $CFG->dbhost, " ", $CFG->dbname, " ",
  $CFG->dbuser, " ", $CFG->prefix, " ", $CFG->dboptions["dbcollation"], " ", $CFG->wwwroot, " ", $CFG->dataroot;'

fresh; run
echo "write $rc $(said "config.php is back in /var/www/html, made from the deployment's settings") $(stat -c '%U:%G %a' "$H/config.php") $(php -l "$H/config.php" > /dev/null 2>&1 && echo parses)"
echo "write-read $(php -r "$READ" 2>&1)"
echo "write-quiet $(quiet)"
fresh; echo "args --help: $(args --help) $(here)"
fresh; echo "args -h: $(args -h) $(here)"
fresh; echo "args x: $(args x) $(here)"
fresh; echo "args --help x: $(args --help x) $(here)"
fresh; echo 'ln -s /t/outside/target /var/www/html/config.php' > /t/on-perl; run
echo "race $rc $(said 'Something was put at /var/www/html/config.php while this ran, so nothing was written') $(readlink "$H/config.php") $(outside)"
fresh; echo 0 > /t/active; run
echo "both-gone $rc $(said "config.php is gone, and so is the finished install in the site's database: there is nothing to put back") $(here)"
fresh; echo 0 > /t/active; rm "$H/.clouve-state/installed"; run
echo "both-gone-no-record $rc $(said "config.php is gone, and so is the finished install in the site's database, and this site has no record") $(here)"
fresh; echo 'echo not-a-collation; exit 0' > /t/on-collation; run
echo "collation $rc $(said "The collation of the site's tables can't be read, so nothing was changed") $(here)"
fresh; echo '<?php // the site' > "$H/config.php"; echo 0 > /t/active; run
echo "mark $rc $(said "The site's database marks Moodle's install as finished again (rolesactive 1)") $(cat /t/writes)"
fresh; echo '<?php // the site' > "$H/config.php"; : > /t/active; run
echo "mark-row $rc $(said "The site's database marks Moodle's install as finished again") $(cat /t/writes)"
fresh; echo '<?php // the site' > "$H/config.php"; echo 0 > /t/active; rm "$H/.clouve-state/installed"; run
echo "mark-no-record $rc $(said "This site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README.s steps for that (A first install that was stopped part way)") $(cat /t/writes 2> /dev/null | wc -l)"
fresh; echo '<?php // the site' > "$H/config.php"; echo 0 > /t/has; run
echo "table-gone $rc $(said "Moodle's settings table (mdl_config) is gone from the site's database: there is nothing to put back. Nothing was changed. The site needs the restore from a backup.") $(cat /t/writes 2> /dev/null | wc -l)"
fresh; echo '<?php // the site' > "$H/config.php"; run
echo "installed $rc $(said "config.php is there and the site's database marks Moodle's install as finished, so Moodle counts as installed and there is nothing to put back") $(cat /t/writes 2> /dev/null | wc -l)"
fresh; touch /t/db-down; run
echo "db-down $rc $(said "The site's database can't be read, so nothing was changed") $(here)"
fresh; out="$(env -u DB_PASSWORD bash "$R" 2>&1)"; rc=$?
echo "no-setting $rc $(said "DB_PASSWORD isn't set, so this isn't the Moodle container's own environment") $(here)"
fresh; out="$(runuser -u www-data -- bash "$R" 2>&1)"; rc=$?
echo "not-root $rc $(said 'Run this as root in the Moodle container. Nothing was changed.') $(here)"
EOF

# --- gibbon ---------------------------------------------------------------------------------------------------------
cat > "$WORK/gibbon.sh" <<'EOF'
. /work/common.sh /clouve/gibbon/installer
H=/var/www/html
cat > /t/answers <<'A'
case "$q" in
  *"table_name = 'gibbonPerson'"*) cat /t/has ;;
  "SELECT COUNT(*) FROM gibbonPerson") cat /t/people ;;
  *) echo "unexpected query: $q" >&2; exit 1 ;;
esac
A
export DB_HOST=gibbon-mysql DB_NAME=gibbon DB_USER=gibbon DB_PASSWORD="$PW"
fresh() {
  find "$H" -mindepth 1 -delete; mkdir -m 700 "$H/.clouve-state"; date > "$H/.clouve-state/installed"
  echo 1 > /t/has; echo 3 > /t/people; rm -f /t/on-* /t/db-down /t/argv; echo outside > /t/outside/target
}
here() { ls -A "$H" | grep -v '^\.clouve-state$' | sed 's/\.aside-[0-9TZ]*-[0-9]*$/.aside-X/' | tr '\n' ,; }
READ='include "/var/www/html/config.php";
echo ($databasePassword === getenv("DB_PASSWORD") ? "same" : "differs"), " $databaseServer $databaseUsername $databaseName ",
  (preg_match("/^[a-km-z02-9]{9}(-[a-km-z02-9]{4}){3}-[a-km-z02-9]{11}$/", $guid) ? "guid" : "no-guid"), " $caching ",
  (is_array($allowImpersonateUser) ? count($allowImpersonateUser) : "x");'
GUID='include "/var/www/html/config.php"; echo $guid;'

fresh; run
echo "write $rc $(said "config.php is back in /var/www/html, made from the deployment's settings, with a new guid (everyone signs in again)") $(stat -c '%U:%G %a' "$H/config.php") $(php -l "$H/config.php" > /dev/null 2>&1 && echo parses) $(here)"
echo "write-read $(php -r "$READ" 2>&1)"
echo "write-quiet $(quiet)"
g1="$(php -r "$GUID")"; rm "$H/config.php"; run; g2="$(php -r "$GUID")"
echo "guid-new $rc $([ -n "$g1" ] && [ "$g1" != "$g2" ] && echo differs)"
fresh; echo "args --help: $(args --help) $(here)"
fresh; echo "args -h: $(args -h) $(here)"
fresh; echo "args x: $(args x) $(here)"
fresh; echo "args --help x: $(args --help x) $(here)"
fresh; echo 'ln -s /t/outside/target /var/www/html/config.php' > /t/on-perl; run
echo "race $rc $(said 'Something was put at /var/www/html/config.php while this ran, so nothing was written') $(readlink "$H/config.php") $(outside)"
fresh; mkdir "$H/config.php"; echo kept > "$H/config.php/f"; run
a="$(ls -d "$H"/config.php.aside-* 2> /dev/null)"
echo "folder $rc $(said "What was at config.php (not a file with settings) is now /var/www/html/config.php.aside-") $(cat "$a/f" 2> /dev/null) $([ -f "$H/config.php" ] && [ ! -L "$H/config.php" ] && echo new-file) $(here)"
fresh; ln -s /t/outside/target "$H/config.php"; run
a="$(ls -d "$H"/config.php.aside-* 2> /dev/null)"
echo "link $rc $(readlink "$a") $([ -f "$H/config.php" ] && [ ! -L "$H/config.php" ] && echo new-file) $(outside)"
fresh; : > "$H/config.php"; run
echo "empty $rc $(said 'What was at config.php (not a file with settings) is now') $(here)"
fresh; echo 0 > /t/has; run
echo "both-gone $rc $(said "config.php is gone, and so are the people in the site's database: there is nothing to put back") $(here)"
fresh; echo 0 > /t/people; rm "$H/.clouve-state/installed"; run
echo "both-gone-no-record $rc $(said "config.php is gone, and so are the people in the site's database, and this site has no record that its first install finished on 5.0.3 or later. Nothing was changed. If the site never served, follow INSTALL-GATE.md's steps") $(here)"
fresh; printf '<?php\n$databaseServer = "x";\n' > "$H/config.php"; echo 0 > /t/people; run
echo "people-gone $rc $(said "The people in the site's database are gone: there is nothing to put back") $(here)"
fresh; printf '<?php\n$databaseServer = "x";\n' > "$H/config.php"; run
echo "installed $rc $(said "config.php is there and the site's database holds its people, so Gibbon counts as installed") $(here)"
fresh; touch /t/db-down; run
echo "db-down $rc $(said "The site's database can't be read, so nothing was changed") $(here)"
fresh; out="$(env -u DB_HOST bash "$R" 2>&1)"; rc=$?
echo "no-setting $rc $(said "DB_HOST isn't set, so this isn't the Gibbon container's own environment") $(here)"
fresh; out="$(runuser -u www-data -- bash "$R" 2>&1)"; rc=$?
echo "not-root $rc $(said 'Run this as root in the Gibbon container. Nothing was changed.') $(here)"
EOF

# --- owncloud -------------------------------------------------------------------------------------------------------
cat > "$WORK/owncloud.sh" <<'EOF'
. /work/common.sh /clouve/app/installer
C=/mnt/data/config/config.php
cat > /t/answers <<'A'
case "$q" in
  *"configkey = 'installedat'"*) hook installedat; cat /t/installedat ;;
  *"FROM information_schema.tables"*) [ ! -e /t/tables-down ] || exit 1; cat /t/tables ;;
  *) echo "unexpected query: $q" >&2; exit 1 ;;
esac
A
export OWNCLOUD_DB_HOST=owncloud-mariadb OWNCLOUD_DB_NAME=owncloud OWNCLOUD_DB_USERNAME=owncloud OWNCLOUD_DB_PASSWORD="$PW"
SITE="<?php
\$CONFIG = array (
  'instanceid' => 'ocabc123',
  'passwordsalt' => 'made-up-salt',
  'secret' => 'made-up-secret',
  'installed' => false,
  'dbtype' => 'mysql',
);"
fresh() {
  find /mnt/data -mindepth 1 -delete; mkdir -m 700 /mnt/data/.clouve-state; date > /mnt/data/.clouve-state/installed
  mkdir /mnt/data/config; printf '%s\n' "${1:-$SITE}" > "$C"; chown www-data:www-data /mnt/data/config "$C"; chmod 640 "$C"
  echo 1 > /t/installedat; rm -f /t/on-* /t/db-down /t/tables-down /t/argv; echo outside > /t/outside/target
  # every core table of the image's db_structure.xml, as a site ownCloud installed whole has them (D503-276)
  grep -oE '<name>\*dbprefix\*[a-z_]+</name>' /var/www/owncloud/db_structure.xml |
    sed -E 's/^<name>\*dbprefix\*/oc_/; s/<\/name>$//' > /t/tables
}
changed() { diff <(printf '%s\n' "${1:-$SITE}") "$C" | grep '^[<>]' | tr '\n' '|'; }

fresh; run
echo "write $rc $(said "config.php says 'installed' => true again; nothing else in it changed") $(stat -c '%U:%G %a' "$C") $(php -l "$C" > /dev/null 2>&1 && echo parses)"
echo "write-diff $(changed)"
echo "write-quiet $(quiet)"
fresh; echo "args --help: $(args --help) $(changed)"
fresh; echo "args -h: $(args -h) $(changed)"
fresh; echo "args x: $(args x) $(changed)"
fresh; echo "args --help x: $(args --help x) $(changed)"
NONE="$(grep -v "'installed'" <<< "$SITE")"
fresh "$NONE"; run
echo "none $rc $(changed "$NONE") $(sed -n 3p "$C")"
fresh; echo 'mv /mnt/data/config/config.php /t/config.was; ln -s /t/outside/target /mnt/data/config/config.php' > /t/on-installedat; run
echo "race $rc $(outside) $([ -L "$C" ] && echo "link $(readlink "$C")" || echo "file $(grep -c "'installed' => true" "$C")")"
fresh; mv "$C" /t/outside/target; ln -s /t/outside/target "$C"; run
echo "link $rc $(said "config.php is gone (or isn't a regular file), and with it the instance's secret and password salt: there is nothing to put back") $(readlink "$C") $(grep -c "'installed' => false" /t/outside/target)"
fresh; rm "$C"; run
echo "gone $rc $(said "config.php is gone (or isn't a regular file)") $(ls -A /mnt/data/config | tr '\n' ,)"
fresh; echo 0 > /t/installedat; run
echo "no-installedat $rc $(said "The site's database doesn't say that ownCloud's install ran (no installedat), so there is nothing to put back") $(changed)"
fresh; rm /mnt/data/.clouve-state/installed; run
echo "no-record $rc $(said "This site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README.s steps for that (A first install that was stopped part way)") $(changed)"
fresh "${SITE/false/true}"; run
echo "installed $rc $(said "config.php says 'installed' => true and the database has ownCloud's core tables, so ownCloud counts as installed and there is nothing to put back") $(changed "${SITE/false/true}") $(wc -l < /t/tables)"
fresh "${SITE/false/true}"; sed -i '/^oc_users$/d' /t/tables; run
echo "core-gone $rc $(said "config.php says 'installed' => true, but ownCloud's core tables oc_users are gone from the site's database, with the site's data in them: there is nothing to put back from the image") $(changed "${SITE/false/true}")$(cat /t/argv 2> /dev/null | grep -c 'CREATE')"
# a recorded site without oc_file_locks, one of the four tables repair.sh makes for a site with no record: the restore,
# never an empty table in place of the site's own (the gate's record says the install finished, so the table held data)
fresh "${SITE/false/true}"; sed -i '/^oc_file_locks$/d' /t/tables; run
echo "core-four-recorded $rc $(said "config.php says 'installed' => true, but ownCloud's core tables oc_file_locks are gone from the site's database, with the site's data in them: there is nothing to put back from the image") $(changed "${SITE/false/true}")$(cat /t/argv 2> /dev/null | grep -c 'CREATE')"
fresh "${SITE/false/true}"; touch /t/tables-down; run
echo "core-unread $rc $(said "config.php says 'installed' => true, and the site's database can't be read to check ownCloud's core tables, so nothing was changed") $(changed "${SITE/false/true}")"
fresh; touch /t/db-down; run
echo "db-down $rc $(said "The site's database can't be read, or has no oc_appconfig table, so nothing was changed") $(changed)"
fresh; out="$(env -u OWNCLOUD_DB_PASSWORD bash "$R" 2>&1)"; rc=$?
echo "no-setting $rc $(said "OWNCLOUD_DB_PASSWORD isn't set, so this isn't the ownCloud container's own environment") $(changed)"
fresh; out="$(runuser -u www-data -- bash "$R" 2>&1)"; rc=$?
echo "not-root $rc $(said 'Run this as root in the ownCloud container. Nothing was changed.') $(changed)"
EOF

# in_image APP: the app's check in its image; prints its result lines.
in_image() {
  # shellcheck disable=SC2086  # HOG_CPUSET's option is one word or none
  docker run --rm --name "$PREFIX-$1" --network none -u 0 ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --entrypoint bash \
    -v "$REPO/apps/$1/image/installer:/checkout-installer:ro" -v "$WORK:/work:ro" "${IMAGE[$1]}" "/work/$1.sh" 2>&1
}
# line KEY: what the check printed after "KEY " (a fixed string, matched at the line's start).
line() { awk -v k="$1 " 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' <<< "$OUT"; }

case_moodle() {
  echo "moodle: ${IMAGE[moodle]}"
  OUT="$(in_image moodle)"
  assert_eq "the image has repair.sh, executable" "yes" "$(line repair-in-image)"
  assert_eq "config.php gone, the mark there: a new config.php, www-data's, mode 644, that PHP parses" \
    "0 1 www-data:www-data 644 parses" "$(line write)"
  assert_eq "... PHP reads the deployment's settings back, the password byte for byte, and the table collation" \
    "1 same moodle-mysql moodle moodle mdl_ utf8mb4_unicode_ci https://moodle.example.test /var/moodledata" \
    "$(line write-read)"
  assert_eq "... and the password is on no command line and not in the output" "0 0" "$(line write-quiet)"
  assert_eq "--help alone, on a site it would repair: its header, status 0, no call, nothing written" "0 1 0 0 " \
    "$(line 'args --help:')"
  assert_eq "... and -h" "0 1 0 0 " "$(line 'args -h:')"
  assert_eq "a word it doesn't take: refused with status 2, no call, nothing written" "2 0 1 0 " "$(line 'args x:')"
  assert_eq "... and --help with a word after it" "2 0 1 0 " "$(line 'args --help x:')"
  assert_eq "a link put at config.php just before the write: left as it is, nothing written through it" \
    "1 1 /t/outside/target outside target," "$(line race)"
  assert_eq "config.php and the mark gone: the restore, nothing written" "1 1 " "$(line both-gone)"
  assert_eq "... with no record that the install finished: the README's steps or the restore" "1 1 " \
    "$(line both-gone-no-record)"
  assert_eq "a collation that isn't one: nothing written" "1 1 " "$(line collation)"
  assert_eq "the mark set to 0: set to 1 again with install.php's statement" \
    "0 1 UPDATE mdl_config SET value = '1' WHERE name = 'rolesactive'" "$(line mark)"
  assert_eq "... its row gone: put back" "0 1 INSERT INTO mdl_config (name, value) VALUES ('rolesactive', '1')" \
    "$(line mark-row)"
  assert_eq "... with no record that the install finished: the README's steps, nothing written" "1 1 0" \
    "$(line mark-no-record)"
  assert_eq "the settings table gone: the restore, nothing written" "1 1 0" "$(line table-gone)"
  assert_eq "an installed site: nothing to put back" "1 1 0" "$(line installed)"
  assert_eq "the database down: nothing written" "1 1 " "$(line db-down)"
  assert_eq "a setting missing: nothing written" "1 1 " "$(line no-setting)"
  assert_eq "run as www-data: refused, nothing written" "1 1 " "$(line not-root)"
}

case_gibbon() {
  echo "gibbon: ${IMAGE[gibbon]}"
  OUT="$(in_image gibbon)"
  assert_eq "the image has repair.sh, executable" "yes" "$(line repair-in-image)"
  assert_eq "config.php gone, the people there: a new config.php, www-data's, mode 644, that PHP parses" \
    "0 1 www-data:www-data 644 parses config.php," "$(line write)"
  assert_eq "... PHP reads the deployment's settings back, the password byte for byte, a guid in Gibbon's form" \
    "same gibbon-mysql gibbon gibbon guid 10 0" "$(line write-read)"
  assert_eq "... and the password is on no command line and not in the output" "0 0" "$(line write-quiet)"
  assert_eq "--help alone, on a site it would repair: its header, status 0, no call, nothing written" "0 1 0 0 " \
    "$(line 'args --help:')"
  assert_eq "... and -h" "0 1 0 0 " "$(line 'args -h:')"
  assert_eq "a word it doesn't take: refused with status 2, no call, nothing written" "2 0 1 0 " "$(line 'args x:')"
  assert_eq "... and --help with a word after it" "2 0 1 0 " "$(line 'args --help x:')"
  assert_eq "a second repair makes a new guid" "0 differs" "$(line guid-new)"
  assert_eq "a link put at config.php just before the write: left as it is, nothing written through it" \
    "1 1 /t/outside/target outside target," "$(line race)"
  assert_eq "a folder at config.php: renamed aside with what it holds, and a new config.php" \
    "0 1 kept new-file config.php,config.php.aside-X," "$(line folder)"
  assert_eq "a link at config.php: renamed aside, never followed, and a new config.php" \
    "0 /t/outside/target new-file outside target," "$(line link)"
  assert_eq "an empty config.php: renamed aside, and a new config.php" "0 1 config.php,config.php.aside-X," \
    "$(line empty)"
  assert_eq "config.php and gibbonPerson gone: the restore, nothing written" "1 1 " "$(line both-gone)"
  assert_eq "... no people and no record that the install finished: INSTALL-GATE.md's steps or the restore" "1 1 " \
    "$(line both-gone-no-record)"
  assert_eq "config.php there, the people gone: the restore, config.php left" "1 1 config.php," "$(line people-gone)"
  assert_eq "an installed site: nothing to put back" "1 1 config.php," "$(line installed)"
  assert_eq "the database down: nothing written" "1 1 " "$(line db-down)"
  assert_eq "a setting missing: nothing written" "1 1 " "$(line no-setting)"
  assert_eq "run as www-data: refused, nothing written" "1 1 " "$(line not-root)"
}

case_owncloud() {
  echo "owncloud: ${IMAGE[owncloud]}"
  OUT="$(in_image owncloud)"
  assert_eq "the image has repair.sh, executable" "yes" "$(line repair-in-image)"
  assert_eq "'installed' => false: true again, config.php keeps its owner, group and mode, and PHP parses it" \
    "0 1 www-data:www-data 640 parses" "$(line write)"
  assert_eq "... and that line is the only change" "<   'installed' => false,|>   'installed' => true,|" \
    "$(line write-diff)"
  assert_eq "... and the password is on no command line and not in the output" "0 0" "$(line write-quiet)"
  assert_eq "--help alone, on a site it would repair: its header, status 0, no call, nothing written" "0 1 0 0 " \
    "$(line 'args --help:')"
  assert_eq "... and -h" "0 1 0 0 " "$(line 'args -h:')"
  assert_eq "a word it doesn't take: refused with status 2, no call, nothing written" "2 0 1 0 " "$(line 'args x:')"
  assert_eq "... and --help with a word after it" "2 0 1 0 " "$(line 'args --help x:')"
  assert_eq "no installed line: one goes in after \$CONFIG = array (, and nothing else changes" \
    "0 >   'installed' => true,|   'installed' => true," "$(line none)"
  assert_eq "config.php swapped for a link while the database is asked: nothing written through the link" \
    "outside target," "$(line race | cut -d' ' -f2,3)"
  assert_eq "a link at config.php from the start: the restore, the link and what it points to left alone" \
    "1 1 /t/outside/target 1" "$(line link)"
  assert_eq "config.php gone: the restore, nothing written" "1 1 " "$(line gone)"
  assert_eq "no installedat in the database: nothing written" "1 1 " "$(line no-installedat)"
  assert_eq "no record that the install finished: the README's steps, nothing written" "1 1 " "$(line no-record)"
  assert_eq "an installed site (config.php and the core tables): nothing to put back" "1 1 " "$(line installed | sed 's/ [0-9]*$//')"
  if [ "$(line installed | awk '{ print $NF }')" -ge 20 ] 2> /dev/null; then
    pass "... the stand-in database has the image's core tables ($(line installed | awk '{ print $NF }'))"
  else fail "... the stand-in database has the image's core tables (got '$(line installed)')"; fi
  assert_eq "a recorded site without a core table (oc_users): the restore, nothing written or made" "1 1 0" "$(line core-gone)"
  assert_eq "... and without oc_file_locks, a table repair.sh makes only on a site with no record: the restore, nothing made" \
    "1 1 0" "$(line core-four-recorded)"
  assert_eq "the core tables can't be read: nothing changed" "1 1 " "$(line core-unread)"
  assert_eq "the database down: nothing written" "1 1 " "$(line db-down)"
  assert_eq "a setting missing: nothing written" "1 1 " "$(line no-setting)"
  assert_eq "run as www-data: refused, nothing written" "1 1 " "$(line not-root)"
}

for c in "${CASES[@]}"; do
  declare -F "case_$c" > /dev/null || fail "$c: this test has no case_$c"
  "case_$c"
done
if [ "$FAILED" = 0 ]; then echo "All repair checks passed"; else echo "Some repair checks FAILED"; exit 1; fi
