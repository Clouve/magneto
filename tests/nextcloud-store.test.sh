#!/bin/bash
# ============================================================================
# Nextcloud's three apps from the real app store (release 5.0.6, D506-37)
# ============================================================================
# The first start installs Calendar, Contacts and Team folders from the Nextcloud app store. This test does it with the
# store as it is today, so unlike the other Nextcloud tests it needs the internet, and it can turn red with no change
# here: when an app's new version no longer fits what first-apps.php knows of it.
#
# whole     a first start: the three apps are on, each copy passes the check, and no result of the check stays in Nextcloud
#           (not in its settings, not in Valkey), so the admin's overview page and the weekly check do their own.
# tables    after it, for all three apps at once, what an app:install leaves that was stopped after its last table: the
#           copy with its note, the tables, all empty, and nothing recorded of the app. The next start has to end with the
#           same apps, tables and migrations as the first one. When this fails with "The table with name ... already
#           exists", a new version makes a table without asking whether it is there: add it to TABLES in first-apps.php,
#           with the version. Only tables that such a migration makes may stand there.
# full      the first install's steps with a small disk for the apps: Nextcloud's copy goes on past what it can't write.
#           No app that is on may have files missing, and the sign-in page answers.
# update    an app:update of Calendar that is killed inside its copy (D506-89): the next start stops at Calendar, with its
#           note and the stopped page. Then the skill's repair: the folder is moved away, the container starts again,
#           and Calendar is installed again. It ends whole, with the same tables and migrations, and on for the same group.
# emptied   after it, the same without a small disk: Calendar's install ends well, and its code is empty.
#
# Usage: bash tests/nextcloud-store.test.sh [--image <name>=<ref>]... [site|full|update]...
#   site is whole and then tables, full is full and then emptied. The three run side by side, in about two minutes.
#   <name>: nextcloud, nextcloud-mariadb; default r0.clv.zone/e2eorg/<name>:latest (./build.sh nextcloud).
#   Names start with ${NC_STORE_TEST_PREFIX:-nc-store}-<pid>; the run removes everything it made. Needs Docker, both
#   images and the internet.
# Exit status: 0 when every check passes, 1 when one fails, 2 when it can't run (no Docker, image or app store).
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"

E=r0.clv.zone/e2eorg
declare -A IMG=([nextcloud]=$E/nextcloud:latest [nextcloud-mariadb]=$E/nextcloud-mariadb:latest)
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == *=?* && -n "${IMG[${2%%=*}]+x}" ]] || { echo "--image takes <name>=<ref>, with a name above" >&2; exit 2; }
      IMG[${2%%=*}]="${2#*=}"
      shift ;;
    site | full | update) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/internet\.$/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(site full update)
docker info > /dev/null 2>&1 || { echo "This test needs Docker." >&2; exit 2; }
for n in "${!IMG[@]}"; do
  docker image inspect "${IMG[$n]}" > /dev/null 2>&1 || { echo "no image ${IMG[$n]}: build it first (./build.sh nextcloud), or name one with --image $n=<ref>" >&2; exit 2; }
done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

PREFIX="${NC_STORE_TEST_PREFIX:-nc-store}-$$"
APPS=(calendar contacts groupfolders)
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local c
  for c in site full update; do
    docker rm -f "$PREFIX-$c-app" "$PREFIX-$c-db" > /dev/null 2>&1
    docker volume rm -f "$PREFIX-$c-v" "$PREFIX-$c-db_data" > /dev/null 2>&1
  done
  rm -rf -- "$WORK"
}
trap cleanup EXIT
rand() { od -An -N10 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-$(rand)" ROOT_PW="root-$(rand)"
(umask 077
printf '%s\n' NEXTCLOUD_DB_HOST=127.0.0.1 NEXTCLOUD_DB_NAME=nextcloud NEXTCLOUD_DB_USER=nextcloud "NEXTCLOUD_DB_PASSWORD=$DB_PW" \
  NEXTCLOUD_URL=http://localhost NEXTCLOUD_ADMIN_USER=storeadmin NEXTCLOUD_ADMIN_EMAIL=admin@example.test \
  "NEXTCLOUD_ADMIN_PASSWORD=Aa1!-$(rand)" "CLOUVE_OPS_PASSWORD=ops-$(rand)" > "$WORK/app.env"
printf '%s\n' MYSQL_DATABASE=nextcloud MYSQL_USER=nextcloud "MYSQL_PASSWORD=$DB_PW" "MYSQL_ROOT_PASSWORD=$ROOT_PW" > "$WORK/db.env")
mkdir "$WORK/kit" && cat > "$WORK/kit/occ" <<'SH'
#!/bin/bash
# occ, but an app:install of Calendar that ends well leaves its code empty, as a full disk can
php /var/www/html/occ "$@" || exit
if [[ "$*" == *"app:install calendar"* ]]; then find /var/www/html/custom_apps/calendar/js /var/www/html/custom_apps/calendar/lib -type f -exec truncate -s 0 {} +; fi
SH
cat > "$WORK/kit/cut-update" <<'SH'
#!/bin/sh
# app:update calendar, held inside its copy: the old folder is gone, and of the new one vendor/ isn't there yet
cd /var/www/html/custom_apps || exit 1
php /var/www/html/occ app:update calendar > /tmp/update.log 2>&1 &
p=$! end=$(($(date +%s) + 120))
while kill -0 "$p" 2>/dev/null && [ "$(date +%s)" -lt "$end" ]; do
  if [ -e calendar/l10n ] && [ ! -e calendar/vendor ]; then kill -STOP "$p"; break; fi
done
if [ -e calendar/l10n ] && [ ! -e calendar/vendor ]; then echo cut; else echo missed; cat /tmp/update.log; fi
SH
chmod 755 "$WORK/kit" "$WORK/kit/occ" "$WORK/kit/cut-update"

# The store has to answer from a container here. Without it every check below would only say that.
docker run --rm --name "$PREFIX-look" --entrypoint curl "${IMG[nextcloud]}" -fsS -m 20 -o /dev/null https://apps.nextcloud.com/api/v1/categories.json ||
  { echo "The app store (apps.nextcloud.com) doesn't answer from a container here, and this test needs it." >&2; exit 2; }

sql() { docker exec -e "MYSQL_PWD=$ROOT_PW" "$1-db" mariadb -uroot -N -B nextcloud -e "$2" 2>/dev/null; }
occ() { local s="$1"; shift; docker exec -u www-data "$s-app" php /var/www/html/occ "$@" 2>/dev/null; }

# new_site SITE: new disks and the database, up, with the way out that the app shares
new_site() {
  local i
  nd_make_new_disk "$1-v" "$1" v && nd_make_new_disk "$1-db_data" "$1" db_data || return 1
  docker run -d --name "$1-db" -v "$1-db_data:/var/lib/mysql" --env-file "$WORK/db.env" "${IMG[nextcloud-mariadb]}" > /dev/null || return 1
  for ((i = 0; i < 90; i++)); do
    [ "$(sql "$1" "SELECT 1")" = 1 ] && return 0
    sleep 1
  done
  return 1
}
# start_app SITE [docker run options...]: a new container on the site's disk; status 0 once Nextcloud serves
start_app() {
  local s="$1" i
  shift
  docker rm -f "$s-app" > /dev/null 2>&1
  docker run -d --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" --env-file "$WORK/app.env" "$@" "${IMG[nextcloud]}" > /dev/null || return 1
  for ((i = 0; i < 400; i++)); do
    [ "$(page "$s" /status.php)" = 200 ] && return 0
    if ! docker exec "$s-app" test ! -e /var/www/html/_oc_upgrade/needs-attention; then break; fi
    sleep 0.5
  done
  whole_log "$s-app"
  tail -n 5 <<< "$DOCKER_LOG" | cut -c1-250 | sed 's/^/       log: /'
  return 1
}
# page SITE PATH: Nextcloud's own status for PATH; nothing while the set-up page answers
page() {
  docker exec "$1-app" curl -s -m 20 -o /dev/null -D - -H 'Host: localhost' "http://127.0.0.1$2" 2>/dev/null |
    awk 'NR == 1 { code = $2 } tolower($1) == "x-clouve-standin:" { code = "" } END { print code }'
}
# app_state SITE: one line per app: whether it is on, its files and its migrations; then every table of the site, counted
app_state() {
  local a
  for a in "${APPS[@]}"; do
    echo "$a $(occ "$1" config:app:get "$a" installed_version --default-value=-): on=$(occ "$1" config:app:get "$a" enabled --default-value=no)," \
      "$(docker exec "$1-app" sh -c "find /var/www/html/custom_apps/$a -type f 2>/dev/null | wc -l") files," \
      "$(sql "$1" "SELECT COUNT(*) FROM oc_migrations WHERE app = '$a'") migrations"
  done
  sql "$1" "SELECT CONCAT(COUNT(*), ' tables, ', MD5(GROUP_CONCAT(table_name ORDER BY table_name))) FROM information_schema.tables WHERE table_schema = 'nextcloud'"
}
# no_result SITE WHAT: the check left no result, neither in the settings nor in Valkey
no_result() {
  assert_eq "$2: no result of the check stays in Nextcloud's settings" "" "$(sql "$1" "SELECT configkey FROM oc_appconfig WHERE configkey LIKE '%integritycheck%'")"
  assert_eq "$2: nor in Valkey" "PONG 0" \
    "$(docker exec "$1-app" valkey-cli -s /run/clouve/valkey/valkey.sock ping) $(docker exec "$1-app" valkey-cli -s /run/clouve/valkey/valkey.sock --scan | grep -c integritycheck)"
}

case_site() {
  local s="$PREFIX-site" a first
  new_site "$s" || { fail "the site's disks and database"; return; }
  start_app "$s" || { fail "whole: Nextcloud serves"; return; }
  first="$(app_state "$s")"
  sed 's/^/       /' <<< "$first"
  for a in "${APPS[@]}"; do
    if grep -qE "^$a [0-9.]+: on=yes, [1-9][0-9]* files" <<< "$first"; then pass "whole: $a is on"; else fail "whole: $a is on"; fi
  done
  assert_eq "whole: the sign-in page answers" 200 "$(page "$s" /login)"
  no_result "$s" whole
  # What Nextcloud's daily check does with a site as it comes from us: it mails the admins when it finds anything
  # (CheckCodeIntegrityJob). Then the result goes again, for the checks below.
  occ "$s" setupchecks > /dev/null
  assert_eq "whole: Nextcloud's own check of its code and of every app finds nothing" "[]" "$(occ "$s" config:app:get core oc.integritycheck.checker)"
  occ "$s" config:app:delete core oc.integritycheck.checker > /dev/null
  docker exec "$s-app" valkey-cli -s /run/clouve/valkey/valkey.sock flushall > /dev/null

  docker rm -f "$s-app" > /dev/null 2>&1
  for a in "${APPS[@]}"; do
    sql "$s" "DELETE FROM oc_migrations WHERE app = '$a'; DELETE FROM oc_appconfig WHERE appid = '$a'"
  done
  sql "$s" "DELETE FROM oc_appconfig WHERE appid = 'clouve' AND configkey = 'first_install_done'"
  docker run --rm --network none --user www-data -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" \
    -c 'cd /v/custom_apps && touch .clouve-installing-calendar .clouve-installing-contacts .clouve-installing-groupfolders'
  start_app "$s" || { fail "tables: Nextcloud serves"; return; }
  whole_log "$s-app"
  grep -E '\[nextcloud\]|already exists' <<< "$DOCKER_LOG" | grep -E 'app|table' | sed 's/^/       log: /'
  assert_eq "tables: Calendar's part was taken away, once" 1 "$(grep -cF '[nextcloud] occ app:install calendar did not end, so the part of calendar in custom_apps is removed.' <<< "$DOCKER_LOG")"
  assert_eq "tables: and so were its tables" 1 "$(grep -cE '^\[nextcloud\] the empty tables that occ app:install calendar left in the database are removed: oc_calendar_[a-z_, ]+$' <<< "$DOCKER_LOG")"
  assert_eq "tables: the same apps, tables and migrations as after the first start" "$first" "$(app_state "$s")"
  assert_eq "tables: the sign-in page answers" 200 "$(page "$s" /login)"
  assert_eq "tables: no note is left" "" "$(docker exec "$s-app" sh -c 'ls -A /var/www/html/custom_apps | grep "^\."')"
  no_result "$s" tables
}

# after_a_full_disk SITE LABEL WARNING: the start said WARNING of Calendar, and no app that is on has files missing
after_a_full_disk() {
  local s="$1" a on
  app_state "$s" | sed 's/^/       /'
  whole_log "$s-app"
  grep -E '\[nextcloud\] .*(app:install|copy of)|^first-apps|^Error' <<< "$DOCKER_LOG" | cut -c1-200 | sed 's/^/       log: /'
  assert_eq "$2: the start says that Calendar's install went wrong" 1 "$(grep -cE "^\[nextcloud\] WARNING: occ app:install calendar $3" <<< "$DOCKER_LOG")"
  for a in "${APPS[@]}"; do
    on="$(occ "$s" config:app:get "$a" enabled --default-value=no)"
    if [ "$on" = no ]; then
      assert_eq "$2: $a is off, and nothing of it is left" "" "$(docker exec "$s-app" sh -c "ls -A /var/www/html/custom_apps | grep -- '$a'")"
    else
      occ "$s" integrity:check-app "$a" > /dev/null
      assert_eq "$2: $a is on, and it is whole" 0 $?
    fi
  done
  assert_eq "$2: the sign-in page answers" 200 "$(page "$s" /login)"
  assert_eq "$2: so do the files, which ask for a sign-in" 401 "$(page "$s" /index.php/apps/files)"
}
case_full() {
  local s="$PREFIX-full"
  new_site "$s" || { fail "full: the site's disks and database"; return; }
  # The small disk can't be there from the start: the install gate takes a volume that has custom_apps/ for a site. So
  # Nextcloud is installed with the store out of reach, and the first-install steps run again, as after a cut-off start.
  # (Nextcloud asks DNS itself for the store's address, so a line in /etc/hosts would not do.)
  docker exec "$s-db" sh -c 'cp /etc/resolv.conf /tmp/resolv.conf && echo "nameserver 127.0.0.1" > /etc/resolv.conf'
  start_app "$s" || { fail "full: Nextcloud serves without the store"; return; }
  assert_eq "full: without the store no app is there" "" "$(docker exec "$s-app" sh -c 'ls -A /var/www/html/custom_apps')"
  docker exec "$s-db" sh -c 'cat /tmp/resolv.conf > /etc/resolv.conf'
  # (Nextcloud asks the store no more for 5 minutes after a request that failed: appstore-fetcher-lastFailure)
  sql "$s" "DELETE FROM oc_appconfig WHERE (appid = 'clouve' AND configkey = 'first_install_done') OR configkey LIKE 'appstore-fetcher%'"
  # Calendar needs about 100 MB, so 70 MB hold the names of all its files and the content of some. Which ones depends on
  # the order in which this machine's disk lists them: the install ends well, or stops at a migration that is empty.
  start_app "$s" --mount type=tmpfs,destination=/var/www/html/custom_apps,tmpfs-size=70m,tmpfs-mode=1777 || { fail "full: Nextcloud serves"; return; }
  after_a_full_disk "$s" full '(failed|ended well, but its copy in custom_apps did not pass the check)'
  # The first of the two, on every machine: occ empties Calendar's code after an install that ended well.
  sql "$s" "DELETE FROM oc_appconfig WHERE appid = 'clouve' AND configkey = 'first_install_done'"
  start_app "$s" -v "$WORK/kit:/kit:ro" -e OCC=/kit/occ || { fail "emptied: Nextcloud serves"; return; }
  after_a_full_disk "$s" emptied 'ended well, but its copy in custom_apps did not pass the check'
}

case_update() {
  local s="$PREFIX-update" first="" got i note=/var/www/html/_oc_upgrade/needs-attention apps=/var/www/html/custom_apps
  new_site "$s" || { fail "update: the site's disks and database"; return; }
  start_app "$s" -v "$WORK/kit:/kit:ro" || { fail "update: Nextcloud serves"; return; }
  occ "$s" app:enable --groups admin calendar > /dev/null
  assert_eq "update: Calendar is on for one group" '["admin"]' "$(occ "$s" config:app:get calendar enabled)"
  first="$(app_state "$s")"
  # The store has nothing newer than what the first start installed, so the installed copy gets a lower number. The copy
  # takes a tenth of a second, so the cut can come too late: then once more.
  got=missed
  for i in 1 2 3 4 5; do
    docker exec -u www-data "$s-app" sh -c "cd $apps/calendar/appinfo && sed -i 's#<version>[^<]*</version>#<version>0.0.1</version>#' info.xml"
    sql "$s" "UPDATE oc_appconfig SET configvalue = '0.0.1' WHERE appid = 'calendar' AND configkey = 'installed_version'"
    docker exec "$s-app" valkey-cli -s /run/clouve/valkey/valkey.sock flushall > /dev/null
    got="$(docker exec -u www-data "$s-app" /kit/cut-update)"
    [[ "$got" == missed* ]] || break
  done
  assert_eq "update: app:update is held inside its copy" cut "$got"
  docker kill "$s-app" > /dev/null
  assert_eq "update: Calendar is still on" '["admin"]' "$(sql "$s" "SELECT configvalue FROM oc_appconfig WHERE appid = 'calendar' AND configkey = 'enabled'")"

  docker rm -f "$s-app" > /dev/null 2>&1
  docker run -d --restart always --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" --env-file "$WORK/app.env" "${IMG[nextcloud]}" > /dev/null
  for ((i = 0; i < 240; i++)); do docker exec "$s-app" test -e "$note" 2> /dev/null && break; sleep 0.5; done
  sleep 3
  got="$(docker exec "$s-app" sed -n 's/^reason=\(the app [a-z]* keeps Nextcloud from starting\).*/\1/p' "$note" 2> /dev/null)"
  assert_eq "update: the next start stops, and its note names Calendar" "the app calendar keeps Nextcloud from starting, restarts 0" "$got, restarts $(docker inspect -f '{{.RestartCount}}' "$s-app")"
  got="$(docker exec "$s-app" curl -s -D - -H 'Host: localhost' http://127.0.0.1/ 2> /dev/null)"
  if [[ "$got" == *X-Clouve-Standin:*"needs Clouve support"* ]]; then pass "update: the stopped page answers"; else fail "update: the stopped page answers"; return; fi

  docker exec -u www-data "$s-app" mv "$apps/calendar" "$apps/.calendar.moved-aside"
  docker exec "$s-app" kill -TERM 1
  for ((i = 0; i < 240; i++)); do [ "$(page "$s" /status.php)" = 200 ] && break; sleep 0.5; done
  assert_eq "update: with the folder away, Nextcloud serves after the next start, and the note is gone" "200 gone" \
    "$(page "$s" /login) $(docker exec "$s-app" test -e "$note" && echo there || echo gone)"
  got="$(occ "$s" config:app:get calendar enabled)"
  occ "$s" app:disable calendar | sed 's/^/       occ: /'
  occ "$s" app:install calendar | sed 's/^/       occ: /'
  assert_eq "update: Calendar can be installed again, and it is whole" "yes 0" "$(occ "$s" config:app:get calendar enabled) $(occ "$s" integrity:check-app calendar > /dev/null; echo $?)"
  occ "$s" app:enable --groups admin calendar | sed 's/^/       occ: /'
  docker exec -u www-data "$s-app" rm -rf -- "$apps/.calendar.moved-aside"
  assert_eq "update: the group that it was on for is noted before, and set again after" '["admin"] ["admin"]' "$got $(occ "$s" config:app:get calendar enabled)"
  assert_eq "update: the same apps, files, tables and migrations as before" "$first" "$(app_state "$s")"
  assert_eq "update: the sign-in page answers" 200 "$(page "$s" /login)"
}

echo "Nextcloud's three apps from the app store: ${IMG[nextcloud]}"
pids=()
for c in "${CASES[@]}"; do
  ( trap - EXIT; "case_$c" > "$WORK/$c.out" 2>&1; exit "$FAILED" ) &
  pids+=("$!")
done
for i in "${!pids[@]}"; do
  wait "${pids[$i]}" || FAILED=1
  echo "${CASES[$i]}"
  cat "$WORK/${CASES[$i]}.out"
done
[ "$FAILED" = 0 ] && echo "All checks passed" || echo "Some checks failed"
exit "$FAILED"
