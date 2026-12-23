#!/bin/bash
# ============================================================================
# ownCloud's install gate: a first install stopped part way runs again, and nothing else installs (D503-219)
# ============================================================================
# ownCloud's own start (upstream's 30-install.sh) installs whenever config.php doesn't say 'installed' => true. Before
# 5.0.3 a first start stopped during `occ maintenance:install` left part of the tables and such a config.php, and every
# later start ran the install again over them and failed (on a table that already exists, or "The username is already
# being used"): the site never worked. Now the wrapper decides first, with the shared gate (installer/install-gate.sh;
# tests/install-gate-lib.test.sh) and root's record in /mnt/data/.clouve-state (design-kit 14.2 and 15.5): ownCloud's
# own test is upstream's (config.php says 'installed' => true), its database check counts the tables with the site's
# prefix, installing is written after the password check and before the domain marker, and post-install.sh writes
# installed right after ownCloud's own install. A cut first install is removed and runs again; anything else that isn't
# installed stops, with its STOPPED line and note, and waits with no Apache.
#
# Cases (default: all):
#   unit         this checkout's installer files as root in the image, no database: ownCloud's own test (a regular
#                config.php with 'installed' => true; a link, a folder or the setting false don't count), the prefix
#                rule, the database check on a stand-in database, and the redo (waits, drops, checks, empties; stops
#                with nothing removed on a statement that doesn't end, a table left, a name it doesn't expect);
#                25-chown's chown_tree leaves the record's folder root's; post-install.sh records a finished install and ends the
#                start when ownCloud doesn't report itself installed. The image itself puts nothing in /mnt/data: a
#                Docker volume gets the image's files there, and the gate would take them for a used volume.
#   no-password  a first start with OWNCLOUD_ADMIN_PASSWORD empty stops as the gate's other stops do (D503-665): one
#                line that names it, the note with that line's reason, and only the stand-in's stopped page answers
#                (its X-Clouve-Standin header); the note is the only thing written, and the database is as it was.
#   install      the first start killed in `occ maintenance:install` while its second table waits on a hold the test
#                takes at its first (see cut_at_hold). The record
#                holds installing; a start with no password stops the same way and changes nothing else; the next
#                start says so in one line,
#                installs again and serves (status.php installed, the admin signs in, the record installed); a third
#                start doesn't install and writes last-good.
#   finished     a finished site with data, then starts that www-data has prepared: a forged .clouve-state with
#                installing (moved aside, recorded); 'installed' => true taken out of config.php, with root's record and
#                with a forged one (stop, twice each). No start installs or removes anything.
#   after-users  D503-276: a first install the 5.0.2 image started, held once oc_users (the 11th of the 22 core tables)
#                is there and killed before the admin is made, then started again on 5.0.2. MySQL.php makes no table
#                when oc_users is there, so that start finished the install with core tables missing, and config.php
#                says 'installed' => true. This image's start on it stops for support, its STOPPED line naming the
#                missing tables and the repair, and records nothing installed. repair.sh makes them as a first install
#                on this image does (core-tables.sql), and the next start serves the site and records it.
#   core-tables  installer/core-tables.sql, which repair.sh makes the four tables from, is what a first install on
#                this image makes: the four tables' SHOW CREATE TABLE, prefix and AUTO_INCREMENT counter left out.
#                OWNCLOUD_CORE_TABLES_PRINT=1 prints them instead, to write the file from.
#   runbook      a site whose first install the 5.0.2 image started, killed during the install (held at its first
#                table, as in install), then started again on 5.0.2 (it fails). A start on this image stops; the README's commands for support, run as written as
#                root in the waiting container, then a new container: it installs again and serves.
# Every STOPPED line, the no-password starts' included, is on the container's stdout and not its stderr, stdout holds
# nothing but signal lines (Apache's access log goes to stderr), and only the signal writer holds it
# (tests/lib/stdout-check.sh; D503-570); a finished install leaves no STOPPED line there.
#
# Usage: bash tests/owncloud-cut-install.test.sh [--image owncloud=<ref>] [--image owncloud-mariadb=<ref>]
#        [--image owncloud-old=<ref>] [<case>...]
# The images default to r0.clv.zone/e2eorg/owncloud:latest and owncloud-mariadb:latest (./build.sh owncloud first);
# owncloud-old, the 5.0.2 image, to owncloud:2026.12.09. Containers, volumes and the network are named
# ${OWNCLOUD_CUT_TEST_PREFIX:-oci}-<pid>-<case>. Every docker run takes HOG_CPUSET's cores when it is set. Needs Docker.
# About 15 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# stdout_streams: the container's stdout holds only signal lines, through the one writer (D503-570)
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"

APP_IMAGE=r0.clv.zone/e2eorg/owncloud:latest
DB_IMAGE=r0.clv.zone/e2eorg/owncloud-mariadb:latest
OLD_IMAGE=r0.clv.zone/e2eorg/owncloud:2026.12.09
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        owncloud=?*) APP_IMAGE="${2#owncloud=}" ;;
        owncloud-mariadb=?*) DB_IMAGE="${2#owncloud-mariadb=}" ;;
        owncloud-old=?*) OLD_IMAGE="${2#owncloud-old=}" ;;
        *) echo "--image takes owncloud=<ref>, owncloud-mariadb=<ref> or owncloud-old=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    unit | no-password | install | finished | after-users | core-tables | runbook) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^About 15/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(unit no-password install finished after-users core-tables runbook)
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
IMAGES=("$APP_IMAGE" "$DB_IMAGE")
for c in "${CASES[@]}"; do [ "$c" != runbook ] && [ "$c" != after-users ] || IMAGES+=("$OLD_IMAGE"); done
for image in "${IMAGES[@]}"; do
  docker image inspect "$image" >/dev/null 2>&1 || { echo "No image $image on this machine." >&2; exit 2; }
done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1"; printf '       wanted: %q\n' "$3"; fi; }

PREFIX="${OWNCLOUD_CUT_TEST_PREFIX:-oci}-$$"
RUNS=()
cleanup() {
  local run
  for run in "${RUNS[@]}"; do
    docker rm -f "$run-app" "$run-db" >/dev/null 2>&1
    docker network rm "$run-net" >/dev/null 2>&1
    docker volume rm -f "$run-db_data" "$run-owncloud_data" >/dev/null 2>&1
  done
  [ -z "$HOLD_OUT" ] || rm -f -- "$HOLD_OUT"
}
trap cleanup EXIT

# The site's settings, all made up. Nothing here is a real account.
REDO_LINE="[clouve-start] ownCloud's first install on this volume was cut off"
# stop_line GONE [restore|first]: a stop's whole line (WORDS 25 d6), for a site where GONE is what ownCloud's own test
# found gone; it ends with support's repair, with "restore" the start of the dated restore sentence, or with "first"
# the README's steps for a first install cut before 5.0.3 (a site with no record, RV-MKT1 r8 m3).
stop_line() {
  local end="Clouve support puts the missing piece back from the image, which keeps everything on the site."
  [ "${2:-}" = restore ] && end="Clouve support restores the deployment from its newest backup from before"
  [ "${2:-}" = first ] && end="$FIRST_END"
  echo "[clouve-start] STOPPED owncloud: $1, but this volume already holds a site, so it isn't installed again. An \
install would run the site's own files with the owner's password. Nothing was changed. $end"
}
GONE_SETTING="the installed setting in config.php is gone"
# The ending for a site with no record whose piece repair.sh puts back only with one (RV-MKT1 r8 m3, WORDS 25/26).
FIRST_END="There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the \
site never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that \
was stopped part way). If it did serve, Clouve support restores it from a backup."
STOP_LINE="$(stop_line "$GONE_SETTING")"
PW_LINE="[clouve-start] STOPPED owncloud: OWNCLOUD_ADMIN_PASSWORD is empty, so ownCloud isn't installed."
PW_WORDS="OWNCLOUD_ADMIN_PASSWORD is empty, so ownCloud isn't installed. The first install sets the admin's password \
from it, and there is no default. Nothing was changed."
INSTALL_LINE="Installing server database..."

new_site() {
  RUN="$PREFIX-$1"
  APP="$RUN-app"
  DB="$RUN-db"
  RUNS+=("$RUN")
  docker network create "$RUN-net" >/dev/null || return 1
  local key
  for key in db_data owncloud_data; do
    nd_make_new_disk "$RUN-$key" "$RUN" "$key" || return 1
  done
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$DB" --network "$RUN-net" \
    -e MYSQL_DATABASE=owncloud -e MYSQL_USER=owncloud -e MYSQL_PASSWORD=owncloud_password \
    -e MYSQL_ROOT_PASSWORD=root_password -v "$RUN-db_data:/var/lib/mysql" "$DB_IMAGE" --max-allowed-packet=128M \
    >/dev/null || return 1
  local end=$((SECONDS + 120))
  until docker exec "$DB" mariadb-admin ping -uroot -proot_password >/dev/null 2>&1; do
    (( SECONDS < end )) || return 1
    sleep 2
  done
  sleep 3
}
end_site() {
  docker rm -f "$APP" "$DB" >/dev/null 2>&1
  docker network rm "$RUN-net" >/dev/null 2>&1
  docker volume rm -f "$RUN-db_data" "$RUN-owncloud_data" >/dev/null 2>&1
}
# start_app [IMAGE [PASSWORD]]: the ownCloud container on the site's volume, made again as a cluster does.
start_app() {
  docker rm -f "$APP" >/dev/null 2>&1
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$APP" --network "$RUN-net" \
    -e OWNCLOUD_DB_TYPE=mysql -e OWNCLOUD_DB_HOST="$DB" -e OWNCLOUD_DB_NAME=owncloud \
    -e OWNCLOUD_DB_USERNAME=owncloud -e OWNCLOUD_DB_PASSWORD=owncloud_password -e OWNCLOUD_DOMAIN=localhost:8080 \
    -e OWNCLOUD_TRUSTED_DOMAINS=localhost -e OWNCLOUD_ADMIN_USERNAME=admin \
    -e OWNCLOUD_ADMIN_PASSWORD="${2-Sample-Admin-1}" -e OWNCLOUD_MYSQL_UTF8MB4=true -e OWNCLOUD_REDIS_ENABLED=false \
    -v "$RUN-owncloud_data:/mnt/data" "${1:-$APP_IMAGE}" >/dev/null
}
# docker logs: read after wait_for_start (docker_log_caught_up), or printed for a look
app_log() { docker logs "$APP" 2>&1; }
# docker logs: followed until the line comes
wait_for_line() { grep -m1 -qF -- "$1" < <(timeout "$2" docker logs -f "$APP" 2>&1); }
status() { docker exec "$APP" curl -s -m 10 http://localhost:8080/status.php 2>/dev/null; }
# wait_for_start SECONDS: until status.php says installed, a STOPPED line (5 s more for the note), or the container
# stops. Prints done, gate-stop, exited <code> or timeout.
# caught_up WORD: prints WORD once the app's log holds everything its processes have printed (docker_log_caught_up,
# D503-146: a read the moment a start ends can miss its last lines), else log-lag, which no case takes for a result.
caught_up() { if docker_log_caught_up "$APP" "" 60 > /dev/null 2>&1; then echo "$1"; else echo log-lag; fi; }
wait_for_start() {
  local end=$((SECONDS + $1)) log
  while (( SECONDS < end )); do
    if [[ "$(status)" == *'"installed":true'* ]]; then caught_up "done"; return; fi
    log="$(app_log)"
    if [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != true ]; then
      echo "exited $(docker inspect -f '{{.State.ExitCode}}' "$APP" 2>/dev/null)"; return
    fi
    if grep -q '^\[clouve-start\] STOPPED owncloud: ' <<< "$log"; then sleep 5; caught_up gate-stop; return; fi
    sleep 3
  done
  echo timeout
}
sign_in() {
  docker exec "$APP" curl -s -o /dev/null -m 20 -w '%{http_code}' -u "admin:Sample-Admin-1" \
    'http://localhost:8080/ocs/v1.php/cloud/user?format=json' 2>/dev/null
}
sql() { docker exec "$DB" mariadb -uowncloud -powncloud_password owncloud -N -B -e "$1" 2>/dev/null; }
oc_tables() { sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'owncloud' AND table_name LIKE 'oc\\_%'"; }
quiet_db() {
  local end=$((SECONDS + 240)) n
  while (( SECONDS < end )); do
    n="$(sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'owncloud' AND id <> CONNECTION_ID() AND command <> 'Sleep'")"
    [ "$n" = 0 ] && return 0
    sleep 2
  done
  return 1
}
on_volume() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh -v "$RUN-owncloud_data:/v" \
    "$APP_IMAGE" -c "$1" 2>/dev/null
}
record_state() {
  # shellcheck disable=SC2016  # runs in the container
  on_volume 'if [ -d /v/.clouve-state ] && [ ! -L /v/.clouve-state ]; then
      printf "%s " "$(stat -c %u:%a /v/.clouve-state)"
      for f in /v/.clouve-state/*; do [ -e "$f" ] || continue
        m="$(stat -c %u:%a "$f")"; printf "%s" "${f##*/}"; [ "$m" = 0:600 ] || printf "(%s)" "$m"; printf " "; done
    else printf none; fi'
}
note_keys() {
  # shellcheck disable=SC2016  # runs in the container
  on_volume 'n=/v/.clouve-state/needs-attention; [ -f "$n" ] || { echo none; exit; }
    printf "%s|%s|%s|%s" "$(cut -d= -f1 "$n" | tr "\n" " ")" "$(sed -n "s/^kind=//p" "$n")" \
      "$(sed -n "s/^since=//p" "$n" | grep -cE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")" \
      "$(sed -n "s/^last_good=//p" "$n" | grep -cE "^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z)?$")"'
}
note_since() { on_volume 'sed -n "s/^since=//p" /v/.clouve-state/needs-attention'; }
volume_listing() { on_volume 'find /v -printf "%p %U %m %s\n" | sort'; }
# serves_standin LABEL: in the waiting container only the stand-in's stopped page answers on port 8080 (d6 m3):
# /status.php, which the health check's command asks, with 200, the stand-in's header and the page without the AI
# Assistant (ownCloud has none), and another path with 503.
serves_standin() {
  local head
  head="$(docker exec "$APP" curl -si -m 30 http://localhost:8080/status.php 2>/dev/null | tr -d '\r')"
  assert_eq "$1" "200 owncloud 1 0 503" "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$head") \
$(sed -n 's/^X-Clouve-Standin: //p' <<< "$head") $(grep -cF '<h1>ownCloud needs Clouve support</h1>' <<< "$head") \
$(grep -c 'AI Assistant' <<< "$head") \
$(docker exec "$APP" curl -s -o /dev/null -m 30 -w '%{http_code}' http://localhost:8080/index.php/login 2>/dev/null)"
}
# The cut: ownCloud's install makes its tables one CREATE at a time, in db_structure.xml's order, and on MySQL makes
# them only when oc_users (the 11th of 22) isn't there (lib/private/Setup/MySQL.php). A kill that lands after oc_users
# leaves a site the 5.0.2 image's next start finishes with tables missing, and under this machine's load a kill on
# a poll's answer landed there (10:39 PM 12-19: 3 tables when asked, then the 5.0.2 restart finished). So the cut
# holds the database instead: hold_at_first_table, run before the start, opens a root session that waits for the
# first oc_ table and then takes FLUSH TABLES WITH READ LOCK, so the install's next CREATE waits on that lock.
# cut_at_hold waits until the session holds the lock and a statement of the site's user waits on it, kills the app,
# and ends the session (release_hold). Status 1 from either when that doesn't come about. hold_at_first_table
# after-drop, for a redo, waits first until the cut install's tables are gone (the redo drops them), all in the
# database: a poll from here comes too late at this machine's load (my round 9 run, 8:53 AM 12-20, load 53).
HOLD_PID='' HOLD_ID='' HOLD_OUT=''
# Over TCP: the MariaDB image's first run answers on its socket alone while it sets the database up, then restarts.
dbroot() { docker exec "$DB" mariadb -h127.0.0.1 -uroot -proot_password -N -B -e "$1" 2>/dev/null; }
# hold_at_first_table [after-drop] [TABLE]: as above, or once TABLE is there; after-drop first waits until the oc_
# tables are gone.
hold_at_first_table() {
  local end=$((SECONDS + 180)) after=0 where="table_name LIKE 'oc\\_%'"
  if [ "${1:-}" = after-drop ]; then after=1; shift; fi
  [ -z "${1:-}" ] || where="table_name = '$1'"
  until [ "$(dbroot 'SELECT 1')" = 1 ]; do
    (( SECONDS < end )) || return 1
    sleep 1
  done
  HOLD_OUT="$(mktemp)" || return 1
  HOLD_ID=
  docker exec -i "$DB" mariadb -h127.0.0.1 -uroot -proot_password -N -B --unbuffered > "$HOLD_OUT" 2>&1 <<SQL &
CREATE DATABASE apps_cut_hold;
DELIMITER //
CREATE PROCEDURE apps_cut_hold.first_table(IN secs INT, IN after_drop INT)
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE t0 DATETIME(3) DEFAULT NOW(3);
  -- after_drop: first until the oc_ tables are gone (a redo drops the cut install's), then until the table is there
  SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'owncloud' AND table_name LIKE 'oc\_%';
  WHILE after_drop = 1 AND n > 0 AND TIMESTAMPDIFF(SECOND, t0, NOW(3)) < secs DO
    DO SLEEP(0.002);
    SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'owncloud' AND table_name LIKE 'oc\_%';
  END WHILE;
  IF n > 0 AND after_drop = 1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'the oc_ tables stayed'; END IF;
  SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'owncloud' AND $where;
  WHILE n = 0 AND TIMESTAMPDIFF(SECOND, t0, NOW(3)) < secs DO
    SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'owncloud' AND $where;
    IF n = 0 THEN DO SLEEP(0.002); END IF;
  END WHILE;
  IF n = 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'no oc_ table came'; END IF;
END//
DELIMITER ;
CALL apps_cut_hold.first_table(840, $after);
FLUSH TABLES WITH READ LOCK;
SELECT CONCAT('held ', CONNECTION_ID());
DO SLEEP(1800);
SQL
  HOLD_PID=$!
}
# A statement that waits on FLUSH TABLES WITH READ LOCK shows as "Waiting for backup lock" on MariaDB (and as
# "Waiting for global read lock" on MySQL).
held_and_waiting() {
  local end=$((SECONDS + 900)) n
  while (( SECONDS < end )); do
    HOLD_ID="$(sed -n 's/^held \([0-9][0-9]*\)$/\1/p' "$HOLD_OUT")"
    [ -n "$HOLD_ID" ] && break
    kill -0 "$HOLD_PID" 2>/dev/null || return 1
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || return 1
    sleep 0.2
  done
  [ -n "$HOLD_ID" ] || return 1
  end=$((SECONDS + 60))
  while (( SECONDS < end )); do
    n="$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'owncloud' AND state LIKE 'Waiting for % lock'")"
    [ "${n:-0}" -ge 1 ] 2>/dev/null && return 0
    sleep 0.2
  done
  return 1
}
release_hold() {
  [ -z "$HOLD_ID" ] || dbroot "KILL $HOLD_ID" >/dev/null
  if [ -n "$HOLD_PID" ]; then
    kill -0 "$HOLD_PID" 2>/dev/null && [ -z "$HOLD_ID" ] && kill "$HOLD_PID" 2>/dev/null
    wait "$HOLD_PID" 2>/dev/null
  fi
  dbroot "DROP DATABASE IF EXISTS apps_cut_hold" >/dev/null
  [ -z "$HOLD_OUT" ] || rm -f -- "$HOLD_OUT"
  HOLD_PID='' HOLD_ID='' HOLD_OUT=''
}
# cut_at_hold NAME: the kill, once a statement of the install waits on the hold; then the hold ends.
cut_at_hold() {
  if ! held_and_waiting; then
    fail "$1: a statement of the install waits on the hold"; sed 's/^/    hold: /' "$HOLD_OUT"
    release_hold; return 1
  fi
  docker kill "$APP" >/dev/null 2>&1
  # docker kill returns once the signal is sent; after docker wait the log is whole (D503-1388)
  docker wait "$APP" >/dev/null 2>&1
  pass "$1: the start was killed while a statement of the install waited on the hold"
  echo "    oc_ tables at the kill: $(oc_tables)"
  release_hold
}
show_tail() { echo "    $1; the log's last lines:"; app_log | tail -n 15 | cut -c1-200 | sed 's/^/    | /'; }
# setup_page: what answers the health check's path, /status.php on port 8080, in the app's container: its status, its
# X-Clouve-Standin header and 1 when it is the set-up page (WORDS 34), else 0.
setup_page() {
  local h
  h="$(docker exec "$APP" curl -si -m 30 http://localhost:8080/status.php 2>/dev/null | tr -d '\r')"
  echo "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$h") $(sed -n 's/^X-Clouve-Standin: //p' <<< "$h")\
 $(grep -cF '<h1>ownCloud is being set up</h1>' <<< "$h")"
}

# --- unit -------------------------------------------------------------------------
case_unit() {
  echo "unit: this checkout's installer files, as root in the image, no database"
  local out
  # Apache's access log goes to stderr (D503-570): upstream's default, /dev/stdout, reaches stderr too once the
  # entrypoint's signal_start has moved Apache's stdout, so only the image's setting shows the intent
  assert_eq "the image sends Apache's access log to stderr (OWNCLOUD_ACCESSLOG_LOCATION=/dev/stderr; D503-570)" "1" \
    "$(docker image inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$APP_IMAGE" 2> /dev/null |
      grep -cx 'OWNCLOUD_ACCESSLOG_LOCATION=/dev/stderr')"
  # shellcheck disable=SC2016  # runs in the container
  out="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none \
    -v "$REPO/apps/owncloud/image/installer:/checkout-installer:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    I=/checkout-installer
    [ -f "$I/install-record.sh" ] && [ -f "$I/install-gate.sh" ] || { echo "helper missing"; exit 0; }
    . "$I/root-paths.sh"; . "$I/install-gate.sh"; . "$I/install-record.sh"
    OWNCLOUD_DATA_DIR=/t/data
    GATE_APP=owncloud; GATE_TITLE=ownCloud; GATE_TOP=/t/data; GATE_VOLUMES=(/t/data)
    fresh() { rm -rf /t; mkdir -p /t/data/config /t/outside; chmod 700 /t/outside; }
    S=/t/data/.clouve-state
    # the image'"'"'s own client with _oc_sql'"'"'s options, against a port nothing listens on: a connection error, never
    # one about an option (the image'"'"'s client is MySQL'"'"'s 8.0, which has no --skip-ssl)
    c="$(OWNCLOUD_DB_HOST=127.0.0.1:1 OWNCLOUD_DB_USERNAME=x OWNCLOUD_DB_PASSWORD=x _oc_sql "SELECT 1" 2>&1)"
    echo "client $(grep -ciE "unknown (option|variable)|unrecognized" <<< "$c") $(grep -cE "ERROR 200[23]" <<< "$c")"
    # the core tables, from db_structure.xml in the image, and a stand-in database for the own test (the one for the
    # redo is below): /t/tables holds name:type words, "fail" when it cannot be read; OWN_TABLES sets it (all of them
    # by default)
    CORE="$(grep -oE "<name>\*dbprefix\*[a-z_]+</name>" /var/www/owncloud/db_structure.xml | sed -E "s/^<name>\*dbprefix\*//; s/<\/name>\$//" | tr "\n" " ")"
    echo "core $(wc -w <<< "$CORE") $(cut -d" " -f11 <<< "$CORE")"
    all() { local t; for t in $CORE; do printf "%s%s:BASE_TABLE " "${1:-oc_}" "$t"; done; }
    _oc_sql() {
      grep -qx fail /t/tables 2>/dev/null && return 1
      case "$1" in "SELECT table_name FROM"*) tr " " "\n" < /t/tables | cut -d: -f1 | grep . ;; esac
    }
    own() { fresh; echo "${OWN_TABLES-$(all)}" > /t/tables
      if [ -n "${RECORDED:-}" ]; then mkdir -m 700 /t/data/.clouve-state; date -u +%Y-%m-%dT%H:%M:%SZ > /t/data/.clouve-state/installed; fi
      case "$1" in
        true) printf "<?php\n\$CONFIG = array (\n  '"'"'installed'"'"' => true,\n);\n" > /t/data/config/config.php ;;
        false) printf "<?php\n\$CONFIG = array (\n  '"'"'installed'"'"' => false,\n);\n" > /t/data/config/config.php ;;
        none) printf "<?php\n\$CONFIG = array (\n  '"'"'dbtype'"'"' => '"'"'mysql'"'"',\n);\n" > /t/data/config/config.php ;;
        link) printf "<?php\n  '"'"'installed'"'"' => true,\n" > /t/outside/c; ln -s /t/outside/c /t/data/config/config.php ;;
        dir) mkdir /t/data/config/config.php ;;
        linked-folder) rm -rf /t/data/config; mkdir /t/outside/cfg
          printf "<?php\n  '"'"'installed'"'"' => true,\n" > /t/outside/cfg/config.php; ln -s /t/outside/cfg /t/data/config ;;
      esac
      gate_app_installed; echo $?; }
    echo "own $(own true) $(own false) $(own none) $(own missing) $(own link) $(own dir) $(own linked-folder)"
    # what a stop would name as gone, and whether repair.sh can put it back (d6 m4, WORDS 25)
    why() { own "$1" > /dev/null; echo "${GATE_REPAIR:-unset}|${GATE_GONE:-unset}"; }
    echo "why-false $(why false)"
    echo "why-none $(why none)"
    echo "why-false-recorded $(RECORDED=1 why false)"
    echo "why-none-recorded $(RECORDED=1 why none)"
    echo "why-missing $(why missing)"
    echo "why-link $(why link)"
    echo "own-tables $(OWN_TABLES="$(all | cut -d" " -f1-11)" own true) $(OWN_TABLES=fail own true) $(OWN_TABLES="$(all my_pre_)" OWNCLOUD_DB_PREFIX=my_pre_ own true) $(OWNCLOUD_DB_PREFIX=my_pre_ own true)"
    echo "why-tables $(OWN_TABLES="$(all | cut -d" " -f1-20)" why true)"
    echo "why-tables-recorded $(OWN_TABLES="$(all | cut -d" " -f1-20)" RECORDED=1 why true)"
    # D503-276: the four core tables repair.sh makes (core-tables.sql), and the gate'"'"'s choice when they are missing
    without() { local t; for t in $CORE; do [[ " $1 " == *" $t "* ]] || printf "%s%s:BASE_TABLE " "${2:-oc_}" "$t"; done; }
    echo "why-four $(OWN_TABLES="$(without "vcategory vcategory_to_object privatedata file_locks")" why true)"
    echo "why-two $(OWN_TABLES="$(without "vcategory file_locks")" why true)"
    echo "why-four-more $(OWN_TABLES="$(without "vcategory credentials")" why true)"
    echo "why-four-recorded $(OWN_TABLES="$(without "vcategory vcategory_to_object privatedata file_locks")" RECORDED=1 why true)"
    echo "why-four-prefix $(OWN_TABLES="$(without privatedata my_pre_)" OWNCLOUD_DB_PREFIX=my_pre_ why true)"
    echo "repair-tables $(oc_repair_tables | tr "\n" " ")"
    # oc_make_tables against a stand-in that records each statement and fails the one naming MK_FAIL
    mk() {
      local r
      : > /t/made
      _oc_sql() { printf "%s\n" "$1" >> /t/made; [[ -z "${MK_FAIL:-}" || "$1" != *"$MK_FAIL"* ]] || { echo "ERROR 1142 (42000): CREATE command denied" >&2; return 1; }; }
      oc_make_tables "$1"; r=$?
      echo "$r|$(grep -c "^CREATE TABLE" /t/made)|$(grep -oE "^CREATE TABLE .[a-z_]+" /t/made | sed "s/^CREATE TABLE .//" | tr "\n" ",")|$(grep -c dbprefix /t/made)|${OC_MAKE_ERROR}"
    }
    echo "make $(mk "oc_vcategory oc_file_locks")"
    echo "make-fail $(MK_FAIL=oc_file_locks mk "oc_vcategory oc_file_locks oc_privatedata")"
    echo "make-prefix $(OWNCLOUD_DB_PREFIX=my_pre_ mk my_pre_privatedata)"
    echo "make-other $(mk oc_users)"
    echo "prefix $(oc_prefix) $(OWNCLOUD_DB_PREFIX=my_pre_ oc_prefix) $(OWNCLOUD_DB_PREFIX="x;DROP" oc_prefix; echo $?) $(OWNCLOUD_DB_PREFIX="a b" oc_prefix; echo $?)"
    # the stand-in database: /t/busy, /t/tables (name:type), /t/left, /t/calls; "fail" in /t/tables: can'"'"'t be read
    INSTALL_REDO_WAIT=4
    _oc_sql() {
      local b
      grep -qx fail /t/tables 2>/dev/null && return 1
      case "$1" in
        *processlist*) read -r b _ < /t/busy; [ "$(wc -w < /t/busy)" -gt 1 ] && sed -i "s/^[^ ]* //" /t/busy
          echo "busy:$b" >> /t/calls; echo "$b" ;;
        "SELECT COUNT(*)"*) echo "count:$(grep -o "LIKE .*" <<< "$1")" >> /t/calls; wc -w < /t/tables ;;
        "SELECT table_name"*) echo "list" >> /t/calls; tr " " "\n" < /t/tables | tr ":" "\t" ;;
        *DROP*) echo "drop $(tr "\n" " " <<< "$1" | grep -o "DROP .*" | sed "s/ *\$//")" >> /t/calls; cp /t/left /t/tables ;;
      esac
    }
    db() { echo "$1" > /t/busy; echo "$2" > /t/tables; echo "$3" > /t/left; }
    dbe() { fresh; : > /t/calls; db 0 "$1" ""; gate_db_empty; echo $?; }
    echo "db-empty $(dbe "") $(dbe "oc_users:BASE_TABLE") $(dbe fail)"; dbe "" > /dev/null; echo "db-like $(head -1 /t/calls)"
    site() {
      fresh; : > /t/calls; mkdir -p /t/data/files/admin /t/data/apps /t/data/sessions; echo x > /t/data/config/config.php
      : > /t/data/.owncloud_domain; mkdir -m 700 /t/data/lost+found; ln -s /t/outside /t/data/out; : > /t/outside/keep
      mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installing; chmod 600 $S/installing
    }
    left() { echo "$(ls -A /t/data | tr "\n" " ")| $(ls -A /t/outside | tr "\n" " ")| $(ls -A $S | tr "\n" " ")"; }
    site; db "2 1 0" "oc_users:BASE_TABLE oc_appconfig:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-wait $r $(tr "\n" "," < /t/calls)"; echo "redo-wait-left $(left)"
    site; db "0" "oc_users:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-quiet $r $(grep -c "^\[clouve-start\] ownCloud.s first install on this volume was cut off on [0-9-]* [0-9:]* UTC, so it is done again from the start: the cut install.s tables and files are removed first\.$" /t/out)"
    site; db "1" "oc_users:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-busy $r $(grep -c "^drop" /t/calls)"; echo "redo-busy-left $(left)"
    site; db "0" "oc_users:BASE_TABLE" "oc_late:BASE_TABLE"; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-late $r $(grep -c "still there after they were removed" /t/out)"; echo "redo-late-left $(left)"
    site; db "0" "oc_a;DROP:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-badname $r $(grep -c "^drop" /t/calls)"
    site; OWNCLOUD_DB_PREFIX="x;y"; db "0" "oc_users:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-badprefix $r $(grep -c "^drop" /t/calls) $(left)"; unset OWNCLOUD_DB_PREFIX
    # 25-chown.sh'"'"'s chown_tree: everything to www-data:root but the record'"'"'s folder
    fresh; mkdir -p /t/data/files; : > /t/data/files/a; mkdir -m 700 $S; : > $S/installed; chmod 600 $S/installed
    OWNCLOUD_VOLUME_ROOT=/t/data; eval "$(awk "/^chown_tree\\(\\) \\{\$/,/^\\}\$/" "$I/25-chown.sh")"; chown_tree /t/data
    echo "chown $(stat -c %U:%G /t/data /t/data/files/a | tr "\n" " ")| $(stat -c %U:%G:%a $S $S/installed | tr "\n" " ")"
    # post-install.sh, as upstream sources it after its install: a stand-in /usr/bin/owncloud says installed or not
    mkdir -p /clouve/app/installer; cp "$I/install-gate.sh" /clouve/app/installer/install-gate.sh
    pi() { rm -rf /mnt/data/.clouve-state; mkdir -p /mnt/data; mkdir -m 700 /mnt/data/.clouve-state
      date -u +%Y-%m-%dT%H:%M:%SZ > /mnt/data/.clouve-state/installing; chmod 600 /mnt/data/.clouve-state/installing
      printf "#!/bin/sh\nexit %s\n" "$2" > /usr/bin/owncloud; chmod 755 /usr/bin/owncloud
      (CLOUVE_FIRST_INSTALL="$1"; . "$I/post-install.sh"; echo after) > /t/pi 2>&1
      echo "$? $(grep -c "^after" /t/pi) $(ls /mnt/data/.clouve-state | tr "\n" " ")$(grep -c "^\[clouve-start\] ERROR: ownCloud doesn.t report itself installed" /t/pi)"; }
    echo "post-install $(pi 1 0)| $(pi 1 1)| $(pi "" 1)"
  ' 2>&1)"
  if grep -qx "helper missing" <<< "$out"; then fail "the installer has install-record.sh and install-gate.sh"; return; fi
  pass "the installer has install-record.sh and install-gate.sh"
  line() { grep -m1 "^$1 " <<< "$out" | cut -d' ' -f2-; }
  assert_eq "ownCloud's own test: installed true, false, no setting, no config.php, a link, a folder, a linked config \
folder" "0 1 1 1 1 1 1" "$(line own)"
  assert_eq "a stop for the installed setting on a site the gate recorded names it, and repair.sh puts it back (d6 m4)" \
    "yes|$GONE_SETTING" "$(line why-false-recorded)"
  assert_eq "... the same with no installed line" "yes|$GONE_SETTING" "$(line why-none-recorded)"
  assert_eq "... with no record (repair.sh writes it only with one): the README's first-install steps (RV-MKT1 r8 m3)" \
    "first|$GONE_SETTING" "$(line why-false)"
  assert_eq "... the same with no installed line" "first|$GONE_SETTING" "$(line why-none)"
  assert_eq "ownCloud's core tables: the image's db_structure.xml lists 22, oc_users the 11th" "22 users" "$(line core)"
  assert_eq "config.php installed, the own test also wants every core table (D503-276): 11 of them (cut after \
oc_users), a database that can't be read, the site's own prefix, another prefix's tables" "1 2 0 1" "$(line own-tables)"
  assert_eq "a stop for missing core tables names them; with no record (a first install cut before 5.0.3 may never \
have had them), the README's first-install steps (RV-MKT1 r8 m3)" \
    "first|2 of ownCloud's core tables aren't in the site's database (oc_comments_read_markers, oc_credentials)" \
    "$(line why-tables)"
  assert_eq "... on a site the gate recorded, the restore (their data went with them)" \
    "no|2 of ownCloud's core tables aren't in the site's database (oc_comments_read_markers, oc_credentials)" \
    "$(line why-tables-recorded)"
  assert_eq "core-tables.sql makes the four core tables a first install cut once oc_users was there leaves out (D503-276)" "vcategory vcategory_to_object privatedata file_locks " \
    "$(line repair-tables)"
  assert_eq "with no record and only those missing, the repair: they never held anything (D503-276)" \
    "yes|4 of ownCloud's core tables aren't in the site's database (oc_vcategory, oc_vcategory_to_object, \
oc_privatedata, oc_file_locks)" "$(line why-four)"
  assert_eq "... some of them, the repair" \
    "yes|2 of ownCloud's core tables aren't in the site's database (oc_vcategory, oc_file_locks)" "$(line why-two)"
  assert_eq "... the site's own prefix, the repair" \
    "yes|1 of ownCloud's core tables aren't in the site's database (my_pre_privatedata)" "$(line why-four-prefix)"
  assert_eq "... with another core table missing too, the README's first-install steps" \
    "first|2 of ownCloud's core tables aren't in the site's database (oc_vcategory, oc_credentials)" \
    "$(line why-four-more)"
  assert_eq "... on a site the gate recorded, the restore" \
    "no|4 of ownCloud's core tables aren't in the site's database (oc_vcategory, oc_vcategory_to_object, \
oc_privatedata, oc_file_locks)" "$(line why-four-recorded)"
  assert_eq "oc_make_tables sends a CREATE TABLE for each, with the site's prefix" \
    "0|2|oc_vcategory,oc_file_locks,|0|" "$(line make)"
  assert_eq "... stops at the first that fails and names it, with the client's error" \
    "1|2|oc_vcategory,oc_file_locks,|0|oc_file_locks (ERROR 1142 (42000): CREATE command denied)" "$(line make-fail)"
  assert_eq "... another prefix" "0|1|my_pre_privatedata,|0|" "$(line make-prefix)"
  assert_eq "... and refuses a table core-tables.sql doesn't have, sending nothing" \
    "1|0||0|oc_users (core-tables.sql doesn't have it)" "$(line make-other)"
  assert_eq "... config.php gone: the restore (its secret and salt went with it)" "no|config.php is gone" \
    "$(line why-missing)"
  assert_eq "... a link at config.php counts as gone (never followed)" "no|config.php is gone" "$(line why-link)"
  assert_eq "the prefix: oc_ by default, the site's own, none with anything but letters, digits and _" \
    "oc_ my_pre_ 1 1" "$(line prefix)"
  assert_eq "the image's own database client takes _oc_sql's options (a connection error, none about an option)" \
    "0 1" "$(line client)"
  assert_eq "the database check: no table, a table, can't be read" "0 1 2" "$(line db-empty)"
  assert_eq "... it counts the tables with the prefix, _ taken literally" "count:LIKE 'oc\\\\_%'" "$(line db-like)"
  assert_eq "the redo waits for the database, drops the tables, checks none is left" \
    "0 busy:2,busy:1,busy:0,list,drop DROP TABLE IF EXISTS \`oc_users\`, \`oc_appconfig\`,count:LIKE 'oc\\\\_%'," \
    "$(line redo-wait)"
  assert_eq "... then empties the volume but the record and lost+found, follows no link, leaves installing" \
    ".clouve-state lost+found | keep | installing " "$(line redo-wait-left)"
  assert_eq "a quiet database: the redo line, with the install's start time" "0 1" "$(line redo-quiet)"
  assert_eq "a statement that doesn't end: nothing dropped" "1 0" "$(line redo-busy)"
  assert_eq "... and nothing removed" ".clouve-state .owncloud_domain apps config files lost+found out sessions | keep \
| installing " "$(line redo-busy-left)"
  assert_eq "a table left after the drop: the start stops" "1 1" "$(line redo-late)"
  assert_eq "... before it empties the volume" ".clouve-state .owncloud_domain apps config files lost+found out \
sessions | keep | installing " "$(line redo-late-left)"
  assert_eq "a table name with anything but letters, digits and _: nothing dropped" "1 0" "$(line redo-badname)"
  assert_eq "a prefix ownCloud wouldn't take: nothing dropped or removed" "1 0 .clouve-state .owncloud_domain apps \
config files lost+found out sessions | keep | installing " "$(line redo-badprefix)"
  assert_eq "post-install.sh: installed is recorded and the start goes on; not installed: the start ends, installing \
kept, one line; no first install: nothing" "0 1 installed 0| 1 0 installing 1| 0 1 installing 0" "$(line post-install)"
  assert_eq "25-chown.sh gives the volume to www-data:root, but the record's folder and file stay root's (700, 600)" \
    "www-data:root www-data:root | root:root:700 root:root:600 " "$(line chown)"
  # A new Docker volume gets what the image holds at its path; a cluster's new disk doesn't. With anything there, the
  # gate finds the volume used and never installs (owncloud-domain-marker's plain volume, 4:13 PM 2026-12-19).
  assert_eq "the image puts nothing in /mnt/data, so a new Docker volume is as empty as a new disk" "" \
    "$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh "$APP_IMAGE" \
      -c 'ls -A /mnt/data' 2>&1)"
}

# volume_but_note: volume_listing without the record's folder and its note, and without the top folder's size (an
# entry made in it can change that), for "nothing changed but the note" checks.
volume_but_note() {
  volume_listing | grep -vE '^/v/\.clouve-state(/needs-attention)? ' | sed -E 's#^(/v [0-9]+ [0-9]+) [0-9]+$#\1#'
}
# pw_stopped LABEL BEFORE: the start with no admin password (got and log its wait's answer and its log) stopped as the
# gate's other stops do (D503-665): its line, on stdout alone; the note with that line's reason; only the stand-in's
# stopped page answers, so on-call finds both; nothing installed, and the volume as BEFORE but the note.
pw_stopped() {
  assert_eq "$1: the start stops and waits (D503-665)" "gate-stop" "$got"
  assert_contains "... with the line that names the variable" "$log" "$PW_LINE"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED owncloud: OWNCLOUD_ADMIN_PASSWORD is empty')"
  # shellcheck disable=SC2016  # runs in the container
  assert_eq "... the note: its keys, kind=password (D503-910), and the line's reason" "reason since from to kind last_good |password|1|1 $PW_WORDS" \
    "$(note_keys) $(on_volume 'sed -n "s/^reason=//p" /v/.clouve-state/needs-attention')"
  serves_standin "... only the stand-in's stopped page answers on port 8080, with its X-Clouve-Standin header"
  assert_eq "... and installs nothing" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... the volume is as it was but the note" "$2" "$(volume_but_note)"
}

# --- no-password ----------------------------------------------------------------------
case_no_password() {
  local before got log
  echo "no-password: a first start with OWNCLOUD_ADMIN_PASSWORD empty"
  new_site no-password || { fail "no-password: the site's volume and database"; return; }
  before="$(volume_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a first start with no password" "$before"
  assert_eq "the record's folder holds only the note" "0:700 needs-attention " "$(record_state)"
  assert_eq "no oc_ table" "0" "$(oc_tables)"
}

# --- install: the first start killed during the install -------------------------------
case_install() {
  local log got before tables
  echo "install: the first start killed in occ maintenance:install, once its first table is there"
  new_site install || { fail "install: the site's volume and database"; return; }
  hold_at_first_table || { fail "install: the hold's session"; release_hold; return; }
  start_app || { fail "install: the first start"; release_hold; return; }
  if ! wait_for_line "$INSTALL_LINE" 600; then
    fail "install: the install began"; show_tail "no install line"; release_hold; return
  fi
  if held_and_waiting; then
    assert_eq "while ownCloud's own install runs, the set-up page answers the health check's path (14.2 step 4)" \
      "200 owncloud 1" "$(setup_page)"
  fi
  cut_at_hold install || return
  whole_log "$APP"
  if grep -qF "Starting apache daemon" <<< "$DOCKER_LOG"; then fail "the start was killed during the install"; else
    pass "the start was killed during the install"; fi
  assert_eq "the record holds installing after the kill" "0:700 installing " "$(record_state)"
  quiet_db
  tables="$(oc_tables)"
  echo "    oc_ tables after the kill: $tables"

  before="$(volume_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a start with no password" "$before"
  assert_eq "... the record keeps installing, beside the note" "0:700 installing needs-attention " "$(record_state)"
  assert_eq "... the tables are as they were" "$tables" "$(oc_tables)"

  # The redo's own install, held once the redo has dropped the cut install's tables: the set-up page answers again.
  hold_at_first_table after-drop || { fail "install: the redo's hold's session"; release_hold; return; }
  start_app
  if wait_for_line "$REDO_LINE" 300 && wait_for_line "$INSTALL_LINE" 600 && held_and_waiting; then
    assert_eq "while the redo's install runs, the set-up page answers the health check's path" "200 owncloud 1" \
      "$(setup_page)"
  else
    fail "the redo's install was held"; sed 's/^/    hold: /' "$HOLD_OUT"; show_tail "the redo's start"
  fi
  release_hold
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the next start: $got"
  assert_eq "the next start serves an installed ownCloud" "done" "$got"
  assert_eq "... from Apache: the stand-in has ended" "200  0" "$(setup_page)"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "... installs again" "1" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... with no \"username is already being used\"" "0" "$(grep -c "already being used" <<< "$log")"
  assert_eq "the admin signs in" "200" "$(sign_in)"
  sleep 5
  assert_eq "the record holds installed only, root's" "0:700 installed " "$(record_state)"
  assert_contains "... and says so" "$log" "[clouve-start] ownCloud's first install has finished, and it is recorded"
  if docker exec -u www-data "$APP" sh -c ': > /mnt/data/.clouve-state/installing' 2>/dev/null; then
    fail "www-data can't write in the record's folder"; else pass "www-data can't write in the record's folder"; fi
  if docker exec -u www-data "$APP" rmdir /mnt/data/.clouve-state 2>/dev/null; then
    fail "www-data can't remove the record's folder (it holds installed)"
  else
    pass "www-data can't remove the record's folder (it holds installed)"
  fi

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a third start serves" "done" "$got"
  assert_eq "... doesn't install again" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... and writes last-good" "0:700 installed last-good " "$(record_state)"
  assert_eq "the admin still signs in" "200" "$(sign_in)"
}

# --- finished -----------------------------------------------------------------------
case_finished() {
  local log got tables since
  echo "finished: a finished site, then starts that www-data has prepared"
  new_site finished || { fail "finished: the site's volume and database"; return; }
  start_app || { fail "finished: the first start"; return; }
  got="$(wait_for_start 900)"
  assert_eq "the site installs" "done" "$got"
  [ "$got" = "done" ] || return
  sleep 5
  docker_log_caught_up "$APP" "" 60 > /dev/null 2>&1 || true
  assert_eq "... no STOPPED line, nothing but signal lines on stdout (no access log), only the writer holds it (D503-570)" \
    "0 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED owncloud: ')"
  sql "INSERT INTO oc_appconfig (appid, configkey, configvalue) VALUES ('clouve', 'cut_test', 'kept')"
  docker exec -u www-data "$APP" sh -c 'echo kept > /mnt/data/files/clouve-cut-test'
  tables="$(oc_tables)"
  echo "    oc_ tables: $tables"
  assert_eq "the record holds installed" "0:700 installed " "$(record_state)"

  kept() {
    assert_eq "$1: the row is there" "kept" \
      "$(sql "SELECT configvalue FROM oc_appconfig WHERE appid = 'clouve' AND configkey = 'cut_test'")"
    assert_eq "$1: as many oc_ tables as before" "$tables" "$(oc_tables)"
    assert_eq "$1: the file is there" "kept" "$(on_volume 'cat /v/files/clouve-cut-test')"
    assert_eq "$1: installs nothing" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
    assert_eq "$1: removes nothing" "0" "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  }
  # stopped NAME [LINE WHAT]: LINE, the STOPPED line, is the repair's unless the case gives another
  stopped() {
    assert_eq "$1: the start stops and waits" "gate-stop" "$got"
    assert_contains "$1: ... with the STOPPED line, which ${3:-names the setting and the repair (d6 m4)}" "$log" \
      "${2:-$STOP_LINE}"
    assert_eq "$1: ... the note's keys" "reason since from to kind last_good |repair|1|1" "$(note_keys)"
    assert_eq "$1: ... the STOPPED line on stdout alone, nothing but signal lines there, only the writer holds it (D503-570)" \
      "1 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED owncloud: ')"
    serves_standin "$1: ... and only the stand-in's stopped page answers on port 8080"
    kept "$1"
  }

  docker exec -u www-data "$APP" sh -c 'cd /mnt/data && mv .clouve-state .x &&
    mkdir .clouve-state && echo forged > .clouve-state/installing'
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a forged record of www-data's, root's renamed away: the start serves" "done" "$got"
  assert_contains "... moves the forged folder aside" "$log" "so it is moved aside to .clouve-state.aside-"
  assert_contains "... finds the site installed and records it" "$log" \
    "[clouve-start] Recorded that ownCloud is installed on this volume (/mnt/data/.clouve-state/installed)"
  assert_eq "... and warns once that the renamed folder looks like the state folder (WORDS 37)" "1" "$(grep -cxF \
    "[clouve-start] /mnt/data/.x looks like ownCloud's state folder under another name. It isn't read; a new one was made at /mnt/data/.clouve-state. Support can remove the old one." \
    <<< "$log")"
  kept "a forged record"

  # conf_print: config.php's owner, group, mode and checksum (never its text, which holds secrets).
  conf_print() { docker exec -u 0 "$APP" sh -c 'stat -c "%U:%G %a" /mnt/data/config/config.php && md5sum < /mnt/data/config/config.php' 2>&1 | tr '\n' ' '; }
  local conf_was conf_cut out r block
  conf_was="$(conf_print)"
  docker exec -u www-data "$APP" sed -i "s/'installed' => true/'installed' => false/" /mnt/data/config/config.php
  # www-data's sed -i writes a new file in www-data's group: the repair keeps the owner, group and mode it finds.
  conf_cut="$(conf_print)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "the installed setting taken out, root's record says installed"
  since="$(note_since)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "the start after it"
  assert_eq "the start after it: the note keeps the first stop's time" "$since" "$(note_since)"

  # Support's repair (d6 m4): the README's command, as written, as root in the waiting container, then a restart.
  block="$(readme_repair_block)"
  r=0; out="$(docker exec -u 0 "$APP" bash -euc "$block" 2>&1)" || r=$?
  assert_eq "the README's repair, run as written, puts the setting back" "0 1" \
    "$r $(grep -c "^\[clouve-repair\] config.php says 'installed' => true again" <<< "$out")"
  assert_eq "... and config.php's text is as before, its owner, group and mode as the repair found them" \
    "${conf_cut%% *} $(cut -d' ' -f2 <<< "$conf_cut") ${conf_was#* * }" "$(conf_print)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "the start after the repair serves" "done" "$got"
  kept "the repair"
  assert_eq "... the note is gone, and last-good written" "0:700 installed last-good " "$(record_state)"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/app/installer/repair.sh 2>&1)" || r=$?
  assert_eq "repair.sh on an installed site changes nothing and says so" "1 1" \
    "$r $(grep -c 'there is nothing to put back' <<< "$out")"

  # config.php gone: the stop says the restore, and repair.sh refuses.
  docker exec -u 0 "$APP" mv /mnt/data/config/config.php /mnt/data/config.php.aside-test
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "config.php gone: the start stops and waits" "gate-stop" "$got"
  assert_contains "... and its line says the restore, dated (d5's sentence where no repair can)" "$log" \
    "$(stop_line "config.php is gone" restore)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED owncloud: ')"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/app/installer/repair.sh 2>&1)" || r=$?
  assert_eq "... repair.sh changes nothing and says the site needs the restore" "1 1" \
    "$r $(grep -c 'needs the restore from a backup' <<< "$out")"
  docker exec -u 0 "$APP" mv /mnt/data/config.php.aside-test /mnt/data/config/config.php
  docker exec -u www-data "$APP" sed -i "s/'installed' => true/'installed' => false/" /mnt/data/config/config.php

  on_volume 'cd /v && chown -R 33:0 .clouve-state 2>/dev/null; true' >/dev/null
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  # root's record is set aside and a new one made, so the site has no record: the repair isn't promised (r9 m3)
  stopped "the record handed to www-data" "$(stop_line "$GONE_SETTING" first)" \
    "names the setting and, with no record, the steps for a first install cut before 5.0.3 (r9 m3)"
  assert_eq "the record handed to www-data is aside, and root's new record holds only the note" \
    "0:700 needs-attention " "$(record_state)"
}

# --- runbook ------------------------------------------------------------------------
# readme_repair_block: the bash block in apps/owncloud/README.md's section "Putting back what a stop names".
readme_repair_block() {
  awk '/^### Putting back what a stop names$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/owncloud/README.md"
}
readme_block() {
  awk '/^### A first install that was stopped part way$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/owncloud/README.md"
}
# --- after-users (D503-276) --------------------------------------------------------
# The 22 tables of db_structure.xml, in its order; MySQL.php makes them all, or none when oc_users is there.
CORE_TABLES=(appconfig storages mounts mimetypes filecache group_user group_admin groups preferences jobs users authtoken
  vcategory vcategory_to_object systemtag systemtag_object_mapping systemtag_group privatedata file_locks comments
  comments_read_markers credentials)
# core_missing: the core tables that aren't in the database, space-separated, or none.
core_missing() {
  local t have out=()
  have=" $(sql "SELECT table_name FROM information_schema.tables WHERE table_schema = 'owncloud'" | tr '\n' ' ') "
  for t in "${CORE_TABLES[@]}"; do [[ "$have" == *" oc_$t "* ]] || out+=("oc_$t"); done
  [ ${#out[@]} -gt 0 ] && echo "${out[*]}" || echo none
}
case_after_users() {
  local log got missing out r
  echo "after-users: a first install the 5.0.2 image started, cut once oc_users was there and before the admin, then \
started again on 5.0.2 (D503-276)"
  new_site afterusers || { fail "after-users: the site's volume and database"; return; }
  hold_at_first_table oc_users || { fail "after-users: the hold's session"; release_hold; return; }
  start_app "$OLD_IMAGE" || { fail "after-users: the first start"; release_hold; return; }
  if ! wait_for_line "$INSTALL_LINE" 600; then fail "after-users: the install began"; release_hold; return; fi
  cut_at_hold after-users || return
  quiet_db
  missing="$(core_missing)"
  assert_eq "the cut came once oc_users was there" "yes" "$([[ " $missing " != *" oc_users "* ]] && echo yes || echo no)"
  assert_eq "... and before the last core table" "yes" "$([ "$missing" != none ] && echo yes || echo no)"
  assert_eq "... and before the admin" "0" "$(sql "SELECT COUNT(*) FROM oc_users")"
  start_app "$OLD_IMAGE"
  got="$(wait_for_start 600)"
  missing="$(core_missing)"
  echo "    the 5.0.2 image's next start: $got; core tables missing: $missing"
  assert_eq "the 5.0.2 image's next start finishes the install (status.php says installed)" "done" "$got"
  assert_eq "... over a database that lacks core tables" "yes" "$([ "$missing" != none ] && echo yes || echo no)"
  assert_eq "... and wrote no record" "none" "$(record_state)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "gate-stop" ] || show_tail "this image's start: $got"
  assert_eq "a start on this image stops and waits" "gate-stop" "$got"
  assert_eq "... records nothing installed: only the note" "0:700 needs-attention " "$(record_state)"
  # where the kill falls decides how many: oc_vcategory, the first, is there when the cut comes after it
  assert_eq "... the tables missing are some or all of the four core-tables.sql makes" "yes" "$(t=0
    for x in $missing; do [[ " oc_vcategory oc_vcategory_to_object oc_privatedata oc_file_locks " == *" $x "* ]] || t=1
    done; [ "$missing" != none ] && [ "$t" = 0 ] && echo yes || echo "no: $missing")"
  assert_contains "... its line names the missing core tables and the repair, since they never held anything (D503-276)" \
    "$log" "$(stop_line "$(wc -w <<< "$missing") of ownCloud's core tables aren't in the site's database \
($(sed 's/ /, /g' <<< "$missing"))")"
  assert_eq "... installs nothing" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... and the tables are as the 5.0.2 start left them" "$missing" "$(core_missing)"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/app/installer/repair.sh 2>&1)" || r=$?
  [ "$r" = 0 ] || echo "    repair.sh: $out"
  assert_eq "repair.sh makes them and says so" "0 1" "$r $(grep -cF "[clouve-repair] Made ownCloud's core tables \
$missing, empty, as a first install on this image makes them." <<< "$out")"
  assert_eq "... every core table is there now" "none" "$(core_missing)"
  assert_eq "... each as a first install on this image makes it (core-tables.sql)" \
    "$(sed '/^--/d' "$REPO/apps/owncloud/image/installer/core-tables.sql")" "$(table_ddl)"
  assert_eq "... empty" "0 0 0 0" "$(sql "SELECT (SELECT COUNT(*) FROM oc_vcategory), (SELECT COUNT(*) FROM \
oc_vcategory_to_object), (SELECT COUNT(*) FROM oc_privatedata), (SELECT COUNT(*) FROM oc_file_locks)" | tr '\t' ' ')"
  assert_eq "... and the site's admin is still there" "1" "$(sql "SELECT COUNT(*) FROM oc_users")"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the start after repair.sh: $got"
  assert_eq "the start after it serves the site" "done" "$got"
  assert_eq "... installs nothing" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... and records it installed and good; the note is gone" "0:700 installed last-good " "$(record_state)"
}

# The four core tables a first install cut after oc_users can leave missing (D503-276), and their definitions as a
# first install made them: SHOW CREATE TABLE with the prefix as *dbprefix* and no AUTO_INCREMENT counter.
REPAIR_TABLES=(vcategory vcategory_to_object privatedata file_locks)
table_ddl() {
  local t
  for t in "${REPAIR_TABLES[@]}"; do
    docker exec "$DB" mariadb -uowncloud -powncloud_password owncloud -N -B -r -e "SHOW CREATE TABLE oc_$t" 2>/dev/null |
      sed -E '1s/^[^\t]*\t//; s/`oc_/`*dbprefix*/g; s/ AUTO_INCREMENT=[0-9]+//'
    printf ';\n\n'
  done
}
case_core_tables() {
  local got file
  echo "core-tables: installer/core-tables.sql against a first install on this image"
  new_site coretables || { fail "core-tables: the site's volume and database"; return; }
  start_app || { fail "core-tables: the start"; return; }
  got="$(wait_for_start 900)"
  [ "$got" = "done" ] || show_tail "the first install: $got"
  assert_eq "a first install on this image finishes" "done" "$got"
  if [ "${OWNCLOUD_CORE_TABLES_PRINT:-}" = 1 ]; then echo "----- core-tables.sql"; table_ddl; echo "-----"; return; fi
  file="$(sed '/^--/d' "$REPO/apps/owncloud/image/installer/core-tables.sql")"
  assert_eq "installer/core-tables.sql has the four tables as the install made them" "$(table_ddl)" "$file"
}

case_runbook() {
  local log got block out r
  echo "runbook: a first install the 5.0.2 image started, killed during the install"
  block="$(readme_block)"
  if [[ "$block" != *".clouve-state"* ]]; then fail "the README's section has its bash block"; return; fi
  new_site runbook || { fail "runbook: the site's volume and database"; return; }
  hold_at_first_table || { fail "runbook: the hold's session"; release_hold; return; }
  start_app "$OLD_IMAGE" || { fail "runbook: the first start"; release_hold; return; }
  if ! wait_for_line "$INSTALL_LINE" 600; then fail "runbook: the install began"; release_hold; return; fi
  cut_at_hold runbook || return
  quiet_db
  start_app "$OLD_IMAGE"
  got="$(wait_for_start 300)"
  log="$(app_log)"
  echo "    the 5.0.2 image's next start: $got"
  assert_eq "the 5.0.2 image's next start fails on it (status 1), as before 5.0.3" "exited 1" "$got"
  echo "    its last install line: $(grep -iE "already|exists|error|exception" <<< "$log" | tail -n 1 | cut -c1-160)"
  assert_eq "... and wrote no record" "none" "$(record_state)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a start on this image stops and waits" "gate-stop" "$got"
  assert_contains "... with the STOPPED line, which names the setting and the README's steps for a first install cut \
before 5.0.3, not the repair (RV-MKT1 r8 m3)" "$log" "$(stop_line "$GONE_SETTING" first)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED owncloud: ')"
  assert_eq "... and so does the note" "1" "$(docker exec -u 0 "$APP" cat /mnt/data/.clouve-state/needs-attention \
    2>/dev/null | grep -cxF "reason=${GONE_SETTING}, but this volume already holds a site, so it isn't installed again. \
An install would run the site's own files with the owner's password. Nothing was changed. $FIRST_END")"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/app/installer/repair.sh 2>&1)" || r=$?
  assert_eq "... repair.sh changes nothing there and points to these steps" "1 1" \
    "$r $(grep -c "follow the README's steps for that (A first install that was stopped part way)" <<< "$out")"
  assert_eq "... installs nothing" "0" "$(grep -cF "$INSTALL_LINE" <<< "$log")"
  assert_eq "... and leaves only the note" "0:700 needs-attention " "$(record_state)"

  if docker exec "$APP" bash -euc "$block"; then pass "the README's commands run as written, as root"; else
    fail "the README's commands run as written, as root"; fi
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the start after the commands: $got"
  assert_eq "the start after them serves an installed ownCloud" "done" "$got"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "the admin signs in" "200" "$(sign_in)"
  sleep 5
  assert_eq "the record holds installed, and the note is gone" "0:700 installed " "$(record_state)"
}

echo "ownCloud's install gate: $APP_IMAGE and $DB_IMAGE"
need_db=false
for c in "${CASES[@]}"; do [ "$c" = unit ] || need_db=true; done
if [ "$need_db" = true ]; then nd_shaper_ready || exit 2; fi
for c in "${CASES[@]}"; do
  case "$c" in
    unit) case_unit ;;
    no-password) case_no_password; end_site ;;
    install) case_install; end_site ;;
    finished) case_finished; end_site ;;
    after-users) case_after_users; end_site ;;
    core-tables) case_core_tables; end_site ;;
    runbook) case_runbook; end_site ;;
  esac
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
