#!/bin/bash

# ============================================================================
# SuiteCRM self-upgrade test: a site this image installed, upgraded by a later one
# ============================================================================
# tests/suitecrm-upgrade.test.sh starts from a site the earlier image made. That
# image gave the whole volume to www-data, lost+found included, and its folders
# had no set-group-ID bit. A site that this image installs is different on both
# counts, and every later version bump has to upgrade such a site. This test
# installs SuiteCRM with the image under test on a volume shaped like a new
# cluster disk (root's top folder, lost+found of root's with mode 700), and
# then starts the same image with a rehearsal package: SuiteCRM's own release
# zip with another VERSION in it, mounted where the image keeps its package.
# No newer SuiteCRM exists to test with, and SuiteCRM's upgrade commands treat
# such a zip as a newer release.
#
# plain          8.10.2, installed here, upgrades to the rehearsal 8.10.3. The
#                state folder is root's with mode 700, lost+found stays root's,
#                the files in media/ and public/media/, the markers and the
#                OAuth2 key are kept, the scheduler stays switched on, and the
#                log names the files that someone put at the top of the install
#                and in public/ before SuiteCRM's upgrade removes them.
# kill           The same upgrade, killed between SuiteCRM's two commands: the
#                next start goes back and upgrades.
# migration      A second bump, to a rehearsal 8.10.4 whose package has a
#                pre-upgrade migration: from 8.10 on, SuiteCRM's first command
#                changes the database. The upgrade is killed after that
#                command and then fails on a broken package: the way back loads
#                the dump, and the database is what it was (staff's pause file
#                keeps the background jobs still meanwhile). Another build then
#                upgrades to 8.10.4, which also proves the second bump.
# other-version  A backup is cut off, and an image with another version starts
#                (a roll-back): nothing had changed, so the site just starts.
# restore-swap   A way back that loads the dump, paused between dropping the
#                tables and loading the dump. Meanwhile www-data renames the
#                state folder and puts its own in its place, with a dump that
#                holds a client command. The way back loads the real dump from
#                the folder it checked, and the command never runs.
# remove-swap    A way back paused between removing the upgraded code in public/
#                and in public/legacy/. Meanwhile www-data swaps public/ for a
#                link to the image's own package. Root deletes nothing there.
# chown-swap     The same swap while the way back is paused before it gives the
#                install's folders back to www-data: the package's folders stay
#                root's.
# forged         www-data makes a state folder of its own, with a forged backup
#                whose dump holds a client command. A start moves it aside, and
#                staff put it back with the README's commands. The way back then
#                checks that dump before it drops a table: it is no whole dump of
#                the site, so nothing is dropped, and nothing in it runs.
# tmp-move       www-data moves tmp/, with root's state folder in it, into
#                public/legacy/ while the way back removes the upgraded code
#                there. The way back stops, the state folder and its backup are
#                still whole where tmp/ went, so are the skill's backups, and the
#                log doesn't say the state is kept. The next start says where
#                the state folder is and what staff do.
# tmp-race       The same move in the middle of emptying public/legacy/, after
#                www-data's first pass and before root hands over what is left:
#                root's folders in tmp/ (the state, the skill's backups) are
#                never handed to www-data or removed.
# locked-folder  www-data makes public/legacy/ a folder it can't write in (555)
#                while the way back is paused: the way back still empties it and
#                finishes, and the upgrade then runs.
# lost-found     www-data renames lost+found (root's, mode 700, on a cluster
#                disk) into cache/'s place while the way back is paused after
#                removing the code. The way back stops before it empties the
#                cache, with its reason, and the folder is still root's, mode
#                700, with its file.
# lost-found-top www-data renames lost+found into core/'s place, in the top
#                folder, while the way back is paused before it removes the
#                code. The way back stops, with its reason, and the folder is
#                still root's, mode 700, with its file.
# lost-found-race  www-data renames cache/ away and lost+found into its place
#                right after the way back checked cache/ and before it hands
#                the folder over (D503-602): the folder that was lost+found is
#                still root's, mode 700, with its file, and the cache that was
#                checked is the one emptied, read at the way back's next pause
#                (restored), before any later step removes what is left.
# load           A stop request while the way back is about to load the dump:
#                no copy of the database password is left for www-data. The
#                next start removes one that was left. While the dump loads,
#                its client runs as www-data.
#
# --image NAME=REF uses an image that is already built (suitecrm,
# suitecrm-mariadb); otherwise the test builds it and removes it at the end.
# Naming cases limits the run (migration needs plain). Everything the test makes
# is named sc-t-<pid>-self-* (SUITECRM_TEST_PREFIX changes the sc-t-<pid>- part), runs on a
# network with no way out and no published port, and is removed at the end
# unless --keep is given. Every password is made up. The rehearsal packages
# (about 500 MB each) are made in a temporary folder and removed. Needs Docker
# and python3. About 55 minutes.
#
# Usage: bash tests/suitecrm-self-upgrade.test.sh [--image NAME=REF]... [--keep] [CASE...]
# Exit status: 0 when every check passes, 1 when one fails, 2 when it can't run.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/suitecrm-test-lib.sh
. "$SCRIPT_DIR/lib/suitecrm-test-lib.sh"
SC_PREFIX="${SC_PREFIX}self-"
BASE=8.10.2
NEXT=8.10.3
AFTER=8.10.4
ALL_CASES=(plain kill migration other-version restore-swap remove-swap chown-swap forged tmp-move load tmp-race locked-folder lost-found lost-found-top lost-found-race)

usage() {
  sed -n 's/^# \{0,1\}//; /^Usage:/,/^Exit status/p' "${BASH_SOURCE[0]}" >&2
  exit 2
}
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image) sc_parse_image_option "${2:-}" || usage; shift ;;
    --keep) SC_KEEP=true ;;
    *)
      known=false
      for c in "${ALL_CASES[@]}"; do [ "$c" = "$1" ] && known=true; done
      [ "$known" = true ] || usage
      CASES+=("$1")
      ;;
  esac
  shift
done
[ "${#CASES[@]}" -gt 0 ] || CASES=("${ALL_CASES[@]}")
wants() { local c; for c in "${CASES[@]}"; do [ "$c" = "$1" ] && return 0; done; return 1; }

sc_need_docker
if ! command -v python3 >/dev/null 2>&1; then
  echo "This test needs python3." >&2
  exit 2
fi
trap sc_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
sc_remove_resources    # leftovers of a run that was killed
sc_workdir

echo "SuiteCRM self-upgrade: a site this image installed, $BASE to a rehearsal $NEXT and $AFTER"
if ! sc_image suitecrm || ! sc_image suitecrm-mariadb; then
  fail "the images build or are on this machine"
  exit 2
fi
APP_IMAGE="${SC_IMAGE[suitecrm]}"
DB_IMAGE="${SC_IMAGE[suitecrm-mariadb]}"

rand() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-pw-$(rand)"
ROOT_PW="root-pw-$(rand)"
OPS_PW="ops-pw-$(rand)"
ADMIN_PW="Adm1n-pw-$(rand)"
ADMIN_USER="admin@example.test"
NET="${SC_PREFIX}net"
docker network create --internal "$NET" >/dev/null

# --- the rehearsal packages -------------------------------------------------------
# make_package VERSION [MIGRATION FILE]: the image's release zip with VERSION in its VERSION file and, when a file
# is named, that file as a pre-upgrade migration in it.
make_package() {
  python3 -I - "$SC_WORK/release.zip" "$SC_WORK/SuiteCRM-$1.zip" "$1" "${2:--}" <<'PY'
import sys, zipfile
src, dst, version, extra = sys.argv[1:5]
with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED, compresslevel=1) as zout:
    for item in zin.infolist():
        data = zin.read(item.filename)
        if item.filename == 'VERSION':
            data = (version + '\n').encode()
        zout.writestr(item, data)
    if extra != '-':
        info = zipfile.ZipInfo('core/backend/PreUpgradeMigrations/Version20991231000000.php')
        info.external_attr = 0o100644 << 16
        with open(extra, 'rb') as handle:
            zout.writestr(info, handle.read())
PY
}
cat > "$SC_WORK/Version20991231000000.php" <<'PHP'
<?php

namespace App\PreUpgradeMigrations;

/**
 * Test only: a pre-upgrade migration, the kind SuiteCRM 8.10 runs in its first upgrade command.
 */
class Version20991231000000 extends BasePreUpgradeMigration
{
    public function getDescription(): string
    {
        return 'test: changes the database before the package is copied';
    }

    public function shouldRun(): bool
    {
        return true;
    }

    public function execute(): void
    {
        $connection = $this->container->get('doctrine')->getConnection();
        $connection->executeStatement('ALTER TABLE accounts ADD COLUMN sct_pre_upgrade_c INT NULL');
        $connection->executeStatement("INSERT INTO config (category, name, value) VALUES ('sct', 'pre_upgrade', 'ran')");
    }
}
PHP
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint cat "$APP_IMAGE" "/clouve/suitecrm/SuiteCRM-$BASE.zip" > "$SC_WORK/release.zip"
if make_package "$NEXT" && { ! wants migration || make_package "$AFTER" "$SC_WORK/Version20991231000000.php"; }; then
  pass "the rehearsal packages are made from the image's own release zip"
else
  fail "the rehearsal packages are made from the image's own release zip"
  exit 2
fi
rm -f "$SC_WORK/release.zip"
head -c 2048 /dev/urandom > "$SC_WORK/bad.zip"
echo 0000000000000000 > "$SC_WORK/other-build"
for v in "$NEXT" "$AFTER"; do echo "$v" > "$SC_WORK/VERSION-$v"; done
chmod 644 "$SC_WORK"/*.zip "$SC_WORK"/VERSION-* "$SC_WORK/other-build" 2>/dev/null
# with_package VERSION [ZIP]: the docker run options that give the image that version's package.
with_package() {
  echo "-v $SC_WORK/VERSION-$1:/clouve/suitecrm/app/VERSION:ro -v ${2:-$SC_WORK/SuiteCRM-$1.zip}:/clouve/suitecrm/SuiteCRM-$1.zip:ro"
}

app_of() { echo "${SC_PREFIX}$1-app"; }
db_of() { echo "${SC_PREFIX}$1-db"; }
data_of() { echo "${SC_PREFIX}$1-data"; }
dbdata_of() { echo "${SC_PREFIX}$1-dbdata"; }
db_start() {
  docker rm -f "$(db_of "$1")" >/dev/null 2>&1
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$(db_of "$1")" --network "$NET" --memory 1g --memory-swap 1g \
    -v "$(dbdata_of "$1"):/var/lib/mysql" \
    -e MYSQL_DATABASE=suitecrm -e MYSQL_USER=suitecrm -e "MYSQL_PASSWORD=$DB_PW" -e "MYSQL_ROOT_PASSWORD=$ROOT_PW" \
    "$DB_IMAGE" >/dev/null
  sc_wait_for 240 docker exec "$(db_of "$1")" healthcheck.sh --connect --innodb_initialized
}
# app_start CASE [docker run options...]
app_start() {
  local c="$1"
  shift
  stream_check "$(app_of "$c")"
  sc_save_log "$(app_of "$c")"
  docker rm -f "$(app_of "$c")" >/dev/null 2>&1
  # shellcheck disable=SC2068  # the options are words
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$(app_of "$c")" --network "$NET" --memory 2g --memory-swap 2g \
    -v "$(data_of "$c"):/var/www/html" \
    -e "DATABASE_HOST=$(db_of "$c")" -e DATABASE_PORT=3306 -e DATABASE_NAME=suitecrm -e DATABASE_USER=suitecrm \
    -e "DATABASE_PASSWORD=$DB_PW" -e SUITECRM_URL=https://crm.example.test -e "SUITECRM_ADMIN_USER=$ADMIN_USER" \
    -e "SUITECRM_ADMIN_PASSWORD=$ADMIN_PW" -e SUITECRM_INSTALL_DEMO_DATA=no -e "CLOUVE_OPS_PASSWORD=$OPS_PW" \
    $@ "$APP_IMAGE" >/dev/null
}
wait_up() {
  local a deadline=$((SECONDS + $2))
  a="$(app_of "$1")"
  while [ "$SECONDS" -lt "$deadline" ]; do
    sc_apache_serves "$a" && return 0
    sc_running "$a" || return 2
    sleep 2
  done
  return 1
}
in_app() { docker exec "$(app_of "$1")" bash -c "$2" 2>&1; }
sql() { sc_sql "$(db_of "$1")" suitecrm "$2"; }
# docker logs: for a line that must be there; a check that one is not there reads read_log's $log or calls whole_log first
app_log() { docker logs "$(app_of "$1")" 2>&1; }
# read_log CASE: the whole log of the case's app container into log
read_log() { whole_log "$(app_of "$1")"; log="$DOCKER_LOG"; }
show_log() { docker logs --tail "${2:-30}" "$(app_of "$1")" 2>&1 | sed 's/^/       | /'; }
db_version_row() { sql "$1" "SELECT value FROM config WHERE category='info' AND name='suitecrm_version'"; }
db_hash() {
  # shellcheck disable=SC2016  # the script is for the sh inside the container
  docker exec "$(db_of "$1")" sh -c 'MYSQL_PWD="${MARIADB_ROOT_PASSWORD:-$MYSQL_ROOT_PASSWORD}" mariadb-dump -uroot --skip-dump-date --skip-comments --skip-extended-insert --single-transaction suitecrm | LC_ALL=C sort | sha256sum | cut -d" " -f1' 2>/dev/null
}
admin_signs_in() {
  # shellcheck disable=SC2016  # the script is for the bash inside the container
  docker exec -e "T_U=$ADMIN_USER" -e "T_P=$ADMIN_PW" "$(app_of "$1")" bash -c '
    J="$(mktemp)"; B="$(mktemp)"; trap "rm -f \"$J\" \"$B\"" EXIT
    curl -s -o /dev/null -c "$J" http://127.0.0.1/
    curl -s -o /dev/null -b "$J" -c "$J" http://127.0.0.1/session-status
    X="$(awk "\$6==\"XSRF-TOKEN\"{print \$7}" "$J")"
    php -r "echo json_encode([\"username\" => getenv(\"T_U\"), \"password\" => getenv(\"T_P\")]);" > "$B"
    curl -s -b "$J" -c "$J" -H "Content-Type: application/json" -H "X-XSRF-TOKEN: $X" --data-binary "@$B" \
      http://127.0.0.1/login' 2>/dev/null
}
clone() {
  sc_copy_volume "${SC_PREFIX}base-data" "$(data_of "$1")" && sc_copy_volume "${SC_PREFIX}base-dbdata" "$(dbdata_of "$1")"
}
drop_case() {
  [ "${SC_KEEP:-false}" = true ] && return 0
  stream_check "$(app_of "$1")"
  sc_save_log "$(app_of "$1")"
  docker rm -f -v "$(app_of "$1")" "$(db_of "$1")" >/dev/null 2>&1
  docker volume rm -f "$(data_of "$1")" "$(dbdata_of "$1")" >/dev/null 2>&1
}
# site_is CASE VERSION: the site runs VERSION and holds what the installed site was given.
site_is() {
  local c="$1" want="$2"
  assert_eq "$c: VERSION, the database's record and SuiteCRM's own version command say $want" "$want $want $want" \
    "$(in_app "$c" 'cat /var/www/html/VERSION') $(db_version_row "$c") $(in_app "$c" 'cd /var/www/html && setpriv --reuid=www-data --regid=www-data --init-groups -- php bin/console suitecrm:version 2>/dev/null | grep -oE "[0-9]+\.[0-9]+\.[0-9]+" | tail -n 1')"
  assert_eq "$c: the files in media/ and public/media/ are there" "private file public file" \
    "$(in_app "$c" 'cd /var/www/html; cat media/documents/sct-private.txt public/media/images/sct-public.txt 2>&1 | xargs')"
  assert_eq "$c: the record is there" "Self Upgrade Ltd" "$(sql "$c" "SELECT name FROM accounts WHERE id='sct-self-1'")"
  assert_eq "$c: the image's markers are there, the OAuth2 key is closed, and lost+found is root's" \
    "www-data www-data www-data 600 root 700" \
    "$(in_app "$c" 'cd /var/www/html && stat -c %U .suitecrm_initialized .suitecrm_url | xargs; stat -c "%U %a" public/legacy/Api/V8/OAuth2/private.key lost+found | xargs' | xargs)"
  assert_eq "$c: every file is www-data's, the state folder and lost+found aside" "0" \
    "$(in_app "$c" 'cd /var/www/html && find . \( -path ./lost+found -o -path ./tmp/clouve-backup \) -prune -o ! -user www-data -print | wc -l')"
  assert_eq "$c: the state folder is root's, mode 700, and nothing in it is open to others" "root 700 0" \
    "$(in_app "$c" 'stat -c "%U %a" /var/www/html/tmp/clouve-backup | xargs; find /var/www/html/tmp/clouve-backup \( ! -user root -o -perm /go=rwx \) -print | wc -l' | xargs)"
  assert_eq "$c: nothing is left aside" "" "$(in_app "$c" 'ls -A /var/www/html/tmp/clouve-backup/aside 2>/dev/null')"
  assert_eq "$c: the scheduler is still switched on in SuiteCRM's settings" "on" \
    "$(in_app "$c" 'cd /var/www/html && setpriv --reuid=www-data --regid=www-data --init-groups -- php /clouve/suitecrm/installer/settings.php scheduler 2>/dev/null')"
  assert_contains "$c: the admin signs in" "$(admin_signs_in "$c")" '"login_success"'
}

# --- the installed site ------------------------------------------------------------
echo
echo "The $BASE site, installed by this image on new disks"
sc_new_disk "${SC_PREFIX}base-data"
sc_new_disk "${SC_PREFIX}base-dbdata"
db_start base || { fail "the database starts"; exit 1; }
app_start base
if wait_up base 400; then pass "SuiteCRM $BASE installs"; else fail "SuiteCRM $BASE installs"; show_log base 30; exit 1; fi
# What a customer's site has: files in the two media folders, a record, and two files someone put there by
# hand: one at the top of the install and a site-verification file in the web root.
in_app base 'cd /var/www/html && setpriv --reuid=www-data --regid=www-data --init-groups -- bash -c "
  mkdir -p media/documents public/media/images && echo \"private file\" > media/documents/sct-private.txt &&
  echo \"public file\" > public/media/images/sct-public.txt && echo stray > sct-stray.txt &&
  echo verify > public/sct-verify.html"' >/dev/null
sql base "INSERT INTO accounts (id, name, deleted) VALUES ('sct-self-1', 'Self Upgrade Ltd', 0)" >/dev/null
assert_eq "tmp/ has the set-group-ID bit, as on every volume this image installs, and lost+found is root's" \
  "www-data 2755 root 700" "$(in_app base 'cd /var/www/html && stat -c "%U %a" tmp lost+found | xargs')"
assert_eq "its scheduler is switched on" "on" \
  "$(in_app base 'cd /var/www/html && setpriv --reuid=www-data --regid=www-data --init-groups -- php /clouve/suitecrm/installer/settings.php scheduler 2>/dev/null')"
docker stop -t 30 "$(app_of base)" >/dev/null 2>&1
docker stop -t 60 "$(db_of base)" >/dev/null 2>&1
stream_check "$(app_of base)"
docker rm -f "$(app_of base)" "$(db_of base)" >/dev/null 2>&1

# --- plain ------------------------------------------------------------------------
if wants plain || wants migration; then
  echo
  echo "plain: $BASE to the rehearsal $NEXT"
  c=plain
  clone $c
  db_start $c || fail "$c: the database starts"
  app_start $c "$(with_package "$NEXT")"
  if wait_up $c 400; then pass "$c: the site comes up"; else fail "$c: the site comes up"; show_log $c 40; fi
  read_log "$c"
  assert_contains "$c: the log has the upgrade's finishing line" "$log" "[clouve-upgrade] DONE suitecrm $BASE -> $NEXT"
  assert_lacks "$c: and no failure line" "$log" "[clouve-upgrade] FAILED"
  site_is $c "$NEXT"
  gone="$(grep -F 'will be gone from the site' <<< "$log" | tail -n 1)"
  assert_contains "$c: before SuiteCRM's upgrade removed it, the log named the file at the top of the install" "$gone" " sct-stray.txt"
  assert_contains "$c: and the one in the web root" "$gone" " public/sct-verify.html"
  assert_eq "$c: both are in the backup's code archive" "2" \
    "$(in_app $c "tar -tzf /var/www/html/tmp/clouve-backup/$BASE-to-$NEXT/code.tar.gz | grep -cxE '\./(sct-stray\.txt|public/sct-verify\.html)'")"
  assert_eq "$c: no state is left, and no note of a skipped upgrade" "" \
    "$(in_app $c 'cd /var/www/html/tmp/clouve-backup && cat state upgrade-skipped 2>/dev/null')"
fi

# --- kill -------------------------------------------------------------------------
if wants kill; then
  echo
  echo "kill: the same upgrade, killed between SuiteCRM's two commands"
  c=kill
  clone $c
  db_start $c || fail "$c: the database starts"
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=upgrade:300
  sc_wait_log "$(app_of $c)" "test pause at upgrade" 240 || { fail "$c: the upgrade reaches the test's pause"; show_log $c; }
  docker kill "$(app_of $c)" >/dev/null
  app_start $c "$(with_package "$NEXT")"
  if wait_up $c 400; then pass "$c: the next start comes up"; else fail "$c: the next start comes up"; show_log $c 40; fi
  read_log "$c"
  assert_eq "$c: it went back once, then upgraded" "1 1" \
    "$(grep -c "^\[clouve-upgrade\] suitecrm $BASE -> $NEXT: phase restore" <<< "$log") $(grep -c "^\[clouve-upgrade\] DONE suitecrm $BASE -> $NEXT" <<< "$log")"
  site_is $c "$NEXT"
  drop_case $c
fi

# --- migration --------------------------------------------------------------------
if wants migration; then
  echo
  echo "migration: a second bump, to a rehearsal $AFTER whose first command changes the database"
  c=plain
  docker stop -t 30 "$(app_of $c)" >/dev/null 2>&1
  before="$(db_hash $c)"
  app_start $c "$(with_package "$AFTER")" -e CLOUVE_TEST_PAUSE=upgrade:300
  sc_wait_log "$(app_of $c)" "test pause at upgrade" 300 || { fail "$c: the upgrade reaches the test's pause"; show_log $c; }
  assert_eq "$c: SuiteCRM's first command has run the package's pre-upgrade migration: a new column and a new row" \
    "sct_pre_upgrade_c ran" "$(sql $c "SHOW COLUMNS FROM accounts LIKE 'sct_pre%'" | cut -f1) $(sql $c "SELECT value FROM config WHERE category='sct'")"
  # Staff's pause file: on this site the scheduler is switched on, and its jobs would write to the database as
  # soon as SuiteCRM runs again. With the file there, the database stays as the way back leaves it.
  in_app $c ': > /var/www/html/tmp/clouve-backup/loops-paused' >/dev/null
  docker kill "$(app_of $c)" >/dev/null
  # The next start has a broken package: the upgrade fails twice, and the old version has to be whole again.
  app_start $c "$(with_package "$AFTER" "$SC_WORK/bad.zip")"
  if wait_up $c 400; then pass "$c: the site comes up"; else fail "$c: the site comes up"; show_log $c 40; fi
  sc_wait_log "$(app_of $c)" "the scheduler stands still" 60 >/dev/null
  read_log "$c"
  assert_eq "$c: with staff's pause file there, neither background job runs" "0 1 1" \
    "$(in_app $c 'pgrep -u www-data -fc "messenger:consume|schedulers:run"') $(grep -c "the scheduler stands still" <<< "$log") $(grep -c "the Messenger worker stands still" <<< "$log")"
  assert_contains "$c: the way back saw that the database had changed and loaded the dump" "$log" "so the dump is loaded"
  assert_eq "$c: the column, the row and the record of the migration are gone" "  " \
    "$(sql $c "SHOW COLUMNS FROM accounts LIKE 'sct_pre%'" | cut -f1) $(sql $c "SELECT value FROM config WHERE category='sct'") $(sql $c "SELECT version FROM pre_upgrade_migration_versions WHERE version LIKE '%20991231000000%'")"
  assert_eq "$c: the database is, table for table and row for row, what it was before" "$before" "$(db_hash $c)"
  assert_contains "$c: the log has the failure line, and $NEXT runs" "$log" "[clouve-upgrade] FAILED suitecrm $NEXT -> $AFTER: "
  in_app $c 'rm -f /var/www/html/tmp/clouve-backup/loops-paused' >/dev/null
  if sc_wait_for 60 bash -c "[ -n \"\$(docker exec $(app_of $c) pgrep -u www-data -f 'messenger:consume internal-async')\" ]"; then
    pass "$c: without the pause file the Messenger worker runs again"
  else
    fail "$c: without the pause file the Messenger worker runs again"
  fi
  site_is $c "$NEXT"
  # Another build with a good package tries again by itself.
  app_start $c "$(with_package "$AFTER")" -v "$SC_WORK/other-build:/clouve/suitecrm/BUILD:ro"
  if wait_up $c 400; then pass "$c: another build with a good package comes up"; else fail "$c: another build with a good package comes up"; show_log $c 40; fi
  assert_contains "$c: it upgraded a second time" "$(app_log $c)" "[clouve-upgrade] DONE suitecrm $NEXT -> $AFTER"
  site_is $c "$AFTER"
  assert_eq "$c: one backup is kept, the newest" "$NEXT-to-$AFTER" \
    "$(in_app $c 'cd /var/www/html/tmp/clouve-backup && ls -d *-to-* | xargs')"
fi
wants plain || wants migration && drop_case plain

# --- other-version ----------------------------------------------------------------
if wants other-version; then
  echo
  echo "other-version: a backup is cut off, then an image with another version starts"
  c=other-version
  clone $c
  db_start $c || fail "$c: the database starts"
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=backup:300
  sc_wait_log "$(app_of $c)" "test pause at backup" 240 || { fail "$c: the backup reaches the test's pause"; show_log $c; }
  assert_eq "$c: the state says phase backup, to $NEXT" "backup $NEXT" \
    "$(in_app $c "sed -n 's/^phase=//p;s/^to=//p' /var/www/html/tmp/clouve-backup/state | xargs")"
  docker kill "$(app_of $c)" >/dev/null
  # The roll-back: the image as it is, with $BASE.
  app_start $c
  if wait_up $c 240; then pass "$c: the image with $BASE starts on the volume"; else fail "$c: the image with $BASE starts on the volume"; show_log $c 40; fi
  read_log "$c"
  assert_contains "$c: it says that the backup was cut off and that nothing had changed" "$log" "backup was cut off"
  assert_lacks "$c: and stops on nothing" "$log" "[clouve-upgrade] FAILED"
  assert_eq "$c: no state and no unfinished backup are left" "" \
    "$(in_app $c 'cd /var/www/html/tmp/clouve-backup && cat state 2>/dev/null; ls -d *.partial 2>/dev/null')"
  site_is $c "$BASE"
  drop_case $c
fi

# --- the way back, with www-data swapping folders under it ----------------------------
# cut_upgrade CASE: the upgrade to $NEXT stops between SuiteCRM's two commands, as after a kill. The next start
# goes back.
cut_upgrade() {
  clone "$1"
  db_start "$1" || fail "$1: the database starts"
  app_start "$1" "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=upgrade:300
  sc_wait_log "$(app_of "$1")" "test pause at upgrade" 300 || { fail "$1: the upgrade reaches the test's pause"; show_log "$1"; }
  docker kill "$(app_of "$1")" >/dev/null
}
# as_www CASE SCRIPT: runs a bash script as www-data in the case's app container.
as_www() { docker exec -u www-data "$(app_of "$1")" bash -c "$2" 2>&1; }
# on_volume CASE SCRIPT: runs a sh script on the case's volume (mounted at /v), as root, with no app container.
on_volume() { docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -v "$(data_of "$1"):/v" "$SC_SHAPER" sh -c "$2" 2>&1; }
# wait_stopped CASE SECONDS: 0 once the case's app container has stopped.
wait_stopped() { sc_wait_for "$2" bash -c "! [ \"\$(docker inspect --format '{{.State.Running}}' $(app_of "$1") 2>/dev/null)\" = true ]"; }
# package_tree CONTAINER: the owner and the number of entries of the image's own public/legacy, in a container
# that runs or has stopped.
package_tree() {
  local listing
  listing="$(docker cp "$1:/clouve/suitecrm/app/public/legacy" - 2>/dev/null | tar -tv --numeric-owner 2>/dev/null)"
  echo "$(head -n 1 <<< "$listing" | awk '{print $2}') $(grep -c . <<< "$listing")"
}

if wants restore-swap; then
  echo
  echo "restore-swap: www-data swaps the state folder while the way back is about to load the dump"
  c=restore-swap
  cut_upgrade $c
  # A record that changed after the backup, so that the way back loads the dump.
  sql $c "UPDATE accounts SET name = 'changed after the backup' WHERE id = 'sct-self-1'" >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=restore:60
  if sc_wait_log "$(app_of $c)" "test pause at restore" 300; then
    pass "$c: the way back dropped the tables and pauses before it loads the dump"
  else
    fail "$c: the way back dropped the tables and pauses before it loads the dump"; show_log $c
  fi
  # shellcheck disable=SC2016  # the script is for the bash inside the container
  as_www $c 'cd /var/www/html/tmp && mv clouve-backup clouve-backup.real && mkdir -p clouve-backup/'"$BASE-to-$NEXT"' &&
    printf "system touch /var/www/html/tmp/sct-swap-ran\nCREATE TABLE sct_forged (a INT);\n" | gzip > clouve-backup/'"$BASE-to-$NEXT"'/db.sql.gz &&
    echo swapped' | tail -n 1 | grep -qx swapped && pass "$c: www-data could swap the state folder for one of its own" ||
    fail "$c: www-data could swap the state folder for one of its own"
  wait_up $c 240 >/dev/null
  read_log "$c"
  assert_eq "$c: the client command in www-data's dump never ran" "absent" \
    "$(on_volume $c '[ -e /v/tmp/sct-swap-ran ] && echo present || echo absent')"
  assert_eq "$c: and nothing of that dump reached the database" "0" \
    "$(sql $c "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'suitecrm' AND table_name = 'sct_forged'")"
  assert_eq "$c: the way back loaded the real dump: the record is as the backup had it" "Self Upgrade Ltd" \
    "$(sql $c "SELECT name FROM accounts WHERE id = 'sct-self-1'")"
  assert_contains "$c: the log says the dump was loaded" "$log" "so the dump is loaded"
  drop_case $c
fi

if wants remove-swap; then
  echo
  echo "remove-swap: www-data swaps public/ for a link while the way back removes the upgraded code"
  c=remove-swap
  cut_upgrade $c
  fresh="$(docker create --name "${SC_PREFIX}fresh" "$APP_IMAGE" >/dev/null && package_tree "${SC_PREFIX}fresh"; docker rm -f "${SC_PREFIX}fresh" >/dev/null 2>&1)"
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=remove-listed:60
  if sc_wait_log "$(app_of $c)" "test pause at remove-listed" 300; then
    pass "$c: the way back pauses after the upgraded code in public/ is gone"
  else
    fail "$c: the way back pauses after the upgraded code in public/ is gone"; show_log $c
  fi
  as_www $c 'cd /var/www/html && mv public public.real && ln -s /clouve/suitecrm/app/public public' >/dev/null
  wait_up $c 240 >/dev/null
  assert_eq "$c: the image's own public/legacy is whole and root's" "$fresh" "$(package_tree "$(app_of $c)")"
  drop_case $c
fi

if wants chown-swap; then
  echo
  echo "chown-swap: www-data swaps public/ for a link before the way back gives the install's folders back"
  c=chown-swap
  cut_upgrade $c
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=removed:60
  if sc_wait_log "$(app_of $c)" "test pause at removed" 300; then
    pass "$c: the way back pauses after the upgraded code is gone"
  else
    fail "$c: the way back pauses after the upgraded code is gone"; show_log $c
  fi
  as_www $c 'cd /var/www/html && mv public public.real && ln -s /clouve/suitecrm/app/public public' >/dev/null
  wait_up $c 240 >/dev/null
  assert_eq "$c: the image's own public/legacy is still root's" "0/0" "$(package_tree "$(app_of $c)" | cut -d' ' -f1)"
  drop_case $c
fi

if wants forged; then
  echo
  echo "forged: a state folder www-data made, put back by staff with the README's commands"
  c=forged
  clone $c
  db_start $c || fail "$c: the database starts"
  # The first install made root's own tmp/clouve-backup. www-data can't write in it, but tmp/ is www-data's, so it can
  # rename the folder away, as in restore-swap.
  if docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -u 33:33 -v "$(data_of $c):/v" "$SC_SHAPER" \
    sh -c 'cd /v/tmp && mv clouve-backup clouve-backup.real && [ ! -e clouve-backup ]' >/dev/null 2>&1; then
    pass "$c: www-data renames root's state folder away"; else fail "$c: www-data renames root's state folder away"; fi
  # www-data's state folder: a state that asks for the way back, and a backup whose checksums www-data worked out.
  # shellcheck disable=SC2016  # the script is for the sh in the shaper container
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -u 33:33 -v "$(data_of $c):/v" "$SC_SHAPER" sh -c '
    B=/v/tmp/clouve-backup F=/v/tmp/clouve-backup/'"$BASE-to-$NEXT"' && mkdir -p "$F" /tmp/code && echo forged > /tmp/code/VERSION &&
    printf "system touch /var/www/html/tmp/sct-forged-ran\nCREATE TABLE sct_forged (a INT);\n" | gzip > "$F/db.sql.gz" &&
    tar -C /tmp/code -czf "$F/code.tar.gz" . &&
    printf "app=suitecrm\nfrom='"$BASE"'\nto='"$NEXT"'\nbuild=0000000000000000\nversion_file='"$BASE"'\ndatabase_version='"$BASE"'\ntables=1\nhad_uploads=no\nhad_public_media_upload=no\nhad_media=yes\nhad_public_media=yes\ncode_sha256=%s\ndatabase_sha256=%s\ndatabase_fingerprint=%064d\n" \
      "$(sha256sum < "$F/code.tar.gz" | cut -d" " -f1)" "$(sha256sum < "$F/db.sql.gz" | cut -d" " -f1)" 0 > "$F/complete" &&
    printf "phase=restore\nfrom='"$BASE"'\nto='"$NEXT"'\nbuild=0000000000000000\nattempts=1\nstep=finalize\n" > "$B/state"' >/dev/null 2>&1 ||
    fail "$c: www-data's state folder is on the volume"
  app_start $c "$(with_package "$NEXT")"
  sc_wait_log "$(app_of $c)" "SuiteCRM is not started" 240 >/dev/null || { fail "$c: the start waits for staff"; show_log $c; }
  aside="$(in_app $c 'cd /var/www/html/tmp && ls -d clouve-backup.untrusted-* | head -n 1')"
  # The README's commands, as written, with the folder's real name.
  awk '/^#### The state folder was moved aside/ { found = 1 } found && /^```bash/ { inside = 1; next } inside && /^```/ { exit } inside' \
    "$SC_REPO/apps/suitecrm/README.md" | sed "s/clouve-backup\.untrusted-<time>/$aside/g" > "$SC_WORK/put-back.sh"
  if [ "$(grep -c . "$SC_WORK/put-back.sh")" -ge 3 ]; then pass "$c: the README has the commands"; else fail "$c: the README has the commands"; fi
  docker exec -i "$(app_of $c)" bash -e < "$SC_WORK/put-back.sh" >/dev/null 2>&1
  assert_eq "$c: they put the folder back, root's" "root" "$(in_app $c 'stat -c %U /var/www/html/tmp/clouve-backup')"
  # The waiting start goes on by itself and runs the way back from that folder.
  wait_stopped $c 300 || wait_up $c 60 >/dev/null
  read_log "$c"
  assert_contains "$c: the waiting start went on and went back from the folder" "$log" "phase restore"
  assert_eq "$c: the client command in the forged dump never ran" "absent" \
    "$(on_volume $c '[ -e /v/tmp/sct-forged-ran ] && echo present || echo absent')"
  assert_eq "$c: and the dump's SQL after it never ran" "0" \
    "$(sql $c "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'suitecrm' AND table_name = 'sct_forged'")"
  assert_contains "$c: the way back stopped at that dump, before it dropped a table" "$log" "so no table was dropped"
  assert_eq "$c: the database was never emptied: the record is still there" "Self Upgrade Ltd" \
    "$(sql $c "SELECT name FROM accounts WHERE id = 'sct-self-1'")"
  drop_case $c
fi

if wants tmp-move; then
  echo
  echo "tmp-move: www-data moves tmp/, with root's state folder in it, into public/legacy/ during the way back"
  c=tmp-move
  cut_upgrade $c
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=remove-listed:60
  if sc_wait_log "$(app_of $c)" "test pause at remove-listed" 300; then
    pass "$c: the way back pauses before it empties public/legacy/"
  else
    fail "$c: the way back pauses before it empties public/legacy/"; show_log $c
  fi
  # The suitecrm skill's backups are root's too, in tmp/clouve-skill-backups/.
  in_app $c 'b=/var/www/html/tmp/clouve-skill-backups/20261116-100000 && mkdir -p -m 700 "$b" && chmod 700 "${b%/*}" && echo dump > "$b/db.sql.gz"' >/dev/null
  assert_eq "$c: www-data can move tmp/ into public/legacy/ and make a new tmp/" "moved" \
    "$(as_www $c 'cd /var/www/html && mv tmp public/legacy/sct-moved && mkdir tmp && echo moved' | tail -n 1)"
  wait_stopped $c 240 || wait_up $c 60 >/dev/null
  read_log "$c"
  assert_eq "$c: the state folder, its state and the backup are still whole where tmp/ went" "state $BASE-to-$NEXT code.tar.gz complete db.sql.gz" \
    "$(on_volume $c 'cd /v/public/legacy/sct-moved/clouve-backup 2>/dev/null && ls state && ls -d *-to-* && ls '"$BASE-to-$NEXT"'' | xargs)"
  assert_contains "$c: the way back stopped" "$log" "[clouve-upgrade] FAILED suitecrm $BASE -> $NEXT: going back to $BASE failed"
  assert_lacks "$c: and doesn't say that the state is kept" "$(grep -F 'FAILED' <<< "$log")" "The state is kept"
  assert_contains "$c: it says that the state folder is not in its place" "$(grep -F 'FAILED' <<< "$log")" "not at tmp/clouve-backup"
  assert_eq "$c: the skill's backups are still root's and whole there too" "0 dump" \
    "$(on_volume $c 'b=/v/public/legacy/sct-moved/clouve-skill-backups/20261116-100000; echo "$(stat -c "%u" "$b" 2>&1) $(cat "$b/db.sql.gz" 2>&1)"')"
  # The next start finds no VERSION. It says where the state folder is, and what staff do.
  app_start $c "$(with_package "$NEXT")"
  wait_stopped $c 120 || wait_up $c 30 >/dev/null
  read_log "$c"
  assert_contains "$c: the next start names the state folder where tmp/ went" "$log" "public/legacy/sct-moved/clouve-backup"
  assert_contains "$c: and says what staff do" "$log" "move the tmp/ that holds the state folder back"
  drop_case $c
fi

if wants load; then
  echo
  echo "load: a stop while the way back is about to load the dump, and the dump's client"
  c=load
  cut_upgrade $c
  sql $c "UPDATE accounts SET name = 'changed after the backup' WHERE id = 'sct-self-1'" >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=restore:60
  sc_wait_log "$(app_of $c)" "test pause at restore" 300 || { fail "$c: the way back reaches the pause before the load"; show_log $c; }
  assert_eq "$c: while it waits to load the dump, its client's options file is there, for www-data" "root www-data 640" \
    "$(in_app $c 'stat -c "%U %G %a" /run/clouve-www/db.cnf')"
  docker stop -t 60 "$(app_of $c)" >/dev/null
  assert_eq "$c: a stop request ends the start" "false 0" "$(docker inspect --format '{{.State.Running}} {{.State.ExitCode}}' "$(app_of $c)")"
  assert_eq "$c: and leaves no copy of the database password for www-data" "gone" \
    "$(docker cp "$(app_of $c):/run/clouve-www/db.cnf" - >/dev/null 2>&1 && echo there || echo gone)"
  # A copy that a kill left behind (planted here in the stopped container): the next start removes it before
  # anything else.
  mkdir -p "$SC_WORK/clouve-www" && echo left > "$SC_WORK/clouve-www/left-behind" && chmod 755 "$SC_WORK/clouve-www"
  docker cp "$SC_WORK/clouve-www" "$(app_of $c):/run/" >/dev/null
  docker start "$(app_of $c)" >/dev/null
  # docker logs: read again until the line is there
  sc_wait_for 300 bash -c "[ \"\$(docker logs $(app_of $c) 2>&1 | grep -c 'test pause at restore')\" -ge 2 ]" ||
    { fail "$c: the next start reaches the pause before the load"; show_log $c; }
  assert_eq "$c: the next start removed what was left in /run/clouve-www" "gone" \
    "$(in_app $c '[ -e /run/clouve-www/left-behind ] && echo there || echo gone')"
  # The dump's client runs as www-data. The dump in the backup gets a SLEEP after its first line, here, as root,
  # after the way back checked it, so that the client is still there to be seen.
  in_app $c 'cd /var/www/html/tmp/clouve-backup/'"$BASE-to-$NEXT"' && { gzip -dc db.sql.gz | head -n 1; echo "SELECT SLEEP(8);"; gzip -dc db.sql.gz | tail -n +2; } | gzip > db.sql.gz.new && mv db.sql.gz.new db.sql.gz' >/dev/null
  users=''
  for _ in $(seq 1 600); do
    users="$(docker exec "$(app_of $c)" ps -o user= -C mysql,mariadb 2>/dev/null | sort -u | xargs)"
    [ -n "$users" ] && break
    sc_running "$(app_of $c)" || break
    sleep 0.1
  done
  assert_eq "$c: the client that loads the dump runs as www-data" "www-data" "$users"
  if wait_up $c 400; then pass "$c: the way back finishes, and the upgrade then runs"; else fail "$c: the way back finishes, and the upgrade then runs"; show_log $c 30; fi
  assert_eq "$c: nothing is left in /run/clouve-www" "gone" "$(in_app $c '[ -e /run/clouve-www ] && echo there || echo gone')"
  drop_case $c
fi

if wants tmp-race; then
  echo
  echo "tmp-race: www-data moves tmp/ into public/legacy/ while root hands over what www-data couldn't remove there"
  c=tmp-race
  cut_upgrade $c
  # A folder of root's with a file in it in public/legacy/, which www-data can't remove, so that the way back hands
  # something over there. And the skill's backups.
  on_volume $c 'mkdir /v/public/legacy/sct-root-dir && echo root > /v/public/legacy/sct-root-dir/f && b=/v/tmp/clouve-skill-backups/20261116-100000 &&
    mkdir -p "$b" && chmod 700 "$b" "${b%/*}" && echo dump > "$b/db.sql.gz"' >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=clear-handover:60
  if sc_wait_log "$(app_of $c)" "test pause at clear-handover" 300; then
    pass "$c: the way back pauses before it hands over what www-data couldn't remove"
  else
    fail "$c: the way back pauses before it hands over what www-data couldn't remove"; show_log $c
  fi
  as_www $c 'cd /var/www/html && mv tmp public/legacy/sct-moved && mkdir tmp' >/dev/null
  wait_stopped $c 240 || wait_up $c 60 >/dev/null
  assert_eq "$c: the state folder and the skill's backups are root's and whole where tmp/ went" "0 700 state | 0 dump" \
    "$(on_volume $c 'm=/v/public/legacy/sct-moved; echo "$(stat -c "%u %a" "$m/clouve-backup" 2>&1) $(ls "$m/clouve-backup" 2>&1 | grep -x state) | $(stat -c "%u" "$m/clouve-skill-backups/20261116-100000" 2>&1) $(cat "$m/clouve-skill-backups/20261116-100000/db.sql.gz" 2>&1)"')"
  assert_contains "$c: the way back stopped and says that the state folder is not in its place" "$(app_log $c | grep -F FAILED)" "not at tmp/clouve-backup"
  drop_case $c
fi

if wants locked-folder; then
  echo
  echo "locked-folder: www-data makes public/legacy/ a folder it can't write in while the way back is paused"
  c=locked-folder
  cut_upgrade $c
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=remove-listed:60
  sc_wait_log "$(app_of $c)" "test pause at remove-listed" 300 || { fail "$c: the way back reaches the pause"; show_log $c; }
  as_www $c 'chmod 555 /var/www/html/public/legacy' >/dev/null
  if wait_up $c 400; then pass "$c: the way back empties it all the same, and the upgrade then runs"; else fail "$c: the way back empties it all the same, and the upgrade then runs"; show_log $c 30; fi
  read_log "$c"
  assert_eq "$c: it went back once, then upgraded" "1 1" \
    "$(grep -c "^\[clouve-upgrade\] suitecrm $BASE -> $NEXT: phase restore" <<< "$log") $(grep -c "^\[clouve-upgrade\] DONE suitecrm $BASE -> $NEXT" <<< "$log")"
  drop_case $c
fi

if wants lost-found; then
  echo
  echo "lost-found: www-data renames lost+found into cache/'s place while the way back is paused"
  c=lost-found
  cut_upgrade $c
  on_volume $c 'echo kept > /v/lost+found/sct-kept && chmod 600 /v/lost+found/sct-kept' >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=removed:60
  sc_wait_log "$(app_of $c)" "test pause at removed" 300 || { fail "$c: the way back reaches the pause after removing the code"; show_log $c; }
  assert_eq "$c: www-data can rename lost+found into cache/'s place, in the volume's top folder" "renamed" \
    "$(as_www $c 'cd /var/www/html && mv cache sct-cache && mv lost+found cache && echo renamed' | tail -n 1)"
  wait_stopped $c 240 || wait_up $c 60 >/dev/null
  read_log "$c"
  assert_eq "$c: the folder that was lost+found is still root's, mode 700, with its file" "0 700 kept" \
    "$(on_volume $c 'echo "$(stat -c "%u %a" /v/cache) $(cat /v/cache/sct-kept)"')"
  assert_contains "$c: the way back stopped before it emptied it, with the reason that names SuiteCRM's compiled cache" "$log" \
    "[clouve-upgrade] FAILED suitecrm $BASE -> $NEXT: going back to $BASE failed: SuiteCRM's compiled cache could not be removed"
  assert_contains "$c: and the state is kept for the next start" "$(grep -F 'FAILED' <<< "$log")" "The state is kept"
  drop_case $c
fi

# --- lost-found-top ---------------------------------------------------------------
if wants lost-found-top; then
  echo
  echo "lost-found-top: www-data renames lost+found into core/'s place before the way back removes the code"
  c=lost-found-top
  cut_upgrade $c
  on_volume $c 'echo kept > /v/lost+found/sct-kept && chmod 600 /v/lost+found/sct-kept' >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=restore:60
  sc_wait_log "$(app_of $c)" "test pause at restore" 300 || { fail "$c: the way back reaches the pause before it removes the code"; show_log $c; }
  assert_eq "$c: www-data can rename lost+found into core/'s place, in the volume's top folder" "renamed" \
    "$(as_www $c 'cd /var/www/html && mv core sct-core && mv lost+found core && echo renamed' | tail -n 1)"
  wait_stopped $c 240 || wait_up $c 60 >/dev/null
  read_log "$c"
  assert_eq "$c: the folder that was lost+found is still root's, mode 700, with its file" "0 700 kept" \
    "$(on_volume $c 'echo "$(stat -c "%u %a" /v/core) $(cat /v/core/sct-kept)"')"
  assert_contains "$c: the way back stopped, with the reason that names the code" "$log" \
    "[clouve-upgrade] FAILED suitecrm $BASE -> $NEXT: going back to $BASE failed: the upgraded code could not be removed"
  assert_contains "$c: and the state is kept for the next start" "$(grep -F 'FAILED' <<< "$log")" "The state is kept"
  drop_case $c
fi

# --- lost-found-race --------------------------------------------------------------
if wants lost-found-race; then
  echo
  echo "lost-found-race: www-data renames lost+found into cache/'s place between the way back's check and its hand-over"
  c=lost-found-race
  cut_upgrade $c
  on_volume $c 'echo kept > /v/lost+found/sct-kept && chmod 600 /v/lost+found/sct-kept && mkdir -p /v/cache/prod && echo old > /v/cache/prod/sct-old' >/dev/null
  app_start $c "$(with_package "$NEXT")" -e CLOUVE_TEST_PAUSE=clear-checked-cache:60,restored:120
  if sc_wait_log "$(app_of $c)" "test pause at clear-checked-cache" 300; then
    pass "$c: the way back pauses right after it checked cache/"
  else
    fail "$c: the way back pauses right after it checked cache/"; show_log $c
  fi
  assert_eq "$c: www-data renames cache/ away and lost+found into its place" "renamed" \
    "$(as_www $c 'cd /var/www/html && mv cache sct-cache && mv lost+found cache && echo renamed' | tail -n 1)"
  # The way back's next pause comes right after the cache step: what that step emptied is read there, before a later
  # step (the next try removes the top folder's other entries) can take it away.
  sc_wait_log "$(app_of $c)" "test pause at restored" 300 || { fail "$c: the way back goes on to its next pause"; show_log $c; }
  assert_eq "$c: the cache that was checked is the one emptied, and it is www-data's" "33 0" \
    "$(on_volume $c 'echo "$(stat -c %u /v/sct-cache 2>&1) $(find /v/sct-cache -mindepth 1 2>&1 | wc -l)"')"
  wait_stopped $c 240 || wait_up $c 120 >/dev/null
  assert_eq "$c: the folder that was lost+found is still root's, mode 700, with its file" "0 700 kept" \
    "$(on_volume $c 'echo "$(stat -c "%u %a" /v/cache) $(cat /v/cache/sct-kept 2>&1)"')"
  drop_case $c
fi

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sSuiteCRM self-upgrade checks passed.%s\n' "$SC_GREEN" "$SC_RESET"
  exit 0
fi
printf '%sSuiteCRM self-upgrade checks failed.%s\n' "$SC_RED" "$SC_RESET"
exit 1
