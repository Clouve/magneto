#!/bin/bash
# ============================================================================
# Gibbon's install gate: a first install stopped part way runs again, nothing else installs, and no start serves the
# web installer (D503-218)
# ============================================================================
# Before 5.0.3 the entrypoint made clouve/installed/ before it ran install.sh, and installed whenever that folder was
# missing. A first start stopped while the code was copied or auto.php ran (restarted past the probe's budget, evicted,
# out of memory) left that folder, so every later start took the site for installed: without config.php, gibbon.php
# sent every page to installer/install.php, Gibbon's web installer, open to anyone; with config.php but part of the
# tables, the site had no admin. And www-data, which owns /var/www/html, could remove clouve/ and have the next start
# install over the site with the owner's password.
# Now the shared gate (installer/install-gate.sh; tests/install-gate-lib.test.sh) decides from root's record in
# /var/www/html/.clouve-state (design-kit 14.2 and 15.5), with Gibbon's own test (config.php, a regular file that
# isn't empty, and a person in gibbonPerson, which auto.php adds at its end) and its database check (no gibbon
# table). A cut first install is removed (the gibbon tables, and everything on the volume but the record and
# lost+found) and runs again; anything else that isn't installed stops, with its STOPPED line and note, and waits with
# sshd and no Apache. Apache denies /installer at every start (installer/apache-no-web-installer.conf).
#
# Cases (default: all):
#   unit         this checkout's installer files as root in the image, no database: Gibbon's own test and database
#                check on a stand-in database; the redo (waits, drops, checks, empties; stops with nothing removed on a
#                statement that doesn't end, a table left, a name it doesn't expect); upgrade.sh's ownership pass
#                leaves the record's folder root's, follows no link, and changes nothing outside when lib/ is swapped
#                for an outside link while its chown runs; Apache with the deny answers 403 at /installer/install.php;
#                the finish of a cut install sets the school years only while they are gibbon.sql's and no student is
#                enrolled (D503-921); the gate with the finish as its check (GATE_BEFORE_RECORD) and each database read
#                failing in turn records nothing, and the entrypoint names the finish only there (D503-920).
#   no-password  a first start with GIBBON_PASSWORD empty stops as the gate's other stops do (D503-665): one line that
#                names it, the note with that line's reason, and only the stand-in's stopped page answers (its
#                X-Clouve-Standin header); the note is the only thing written, and the database is as it was.
#   copy         the first start killed while the code is copied.
#   database     the first start killed while auto.php makes the tables, with CLOUVE_READY_DATABASE=off for that start
#                (tests/gibbon-ready-db.test.sh kills one that loads the ready-made database). auto.php runs under
#                ob_start(), so none of its lines reaches the log before it ends, and no log line marks a point inside
#                it: a root session in the database waits there for the first gibbon table, then holds FLUSH TABLES WITH
#                READ LOCK, and the kill comes once a statement of auto.php's waits on that lock. The lock goes when the
#                start is dead.
#   after-auto   the first start killed after auto.php finished, before the record says installed. That window is
#                school-year.sh and a few writes, under a second, so for this one start the test mounts a stand-in
#                over school-year.sh that waits, and kills the start while it waits. Every other start is the image's.
#                For each cut: the record holds installing; a start with no password stops the same way and changes
#                nothing else; the next start
#                says so in one line, installs again and serves (one admin, the version marker, the record installed);
#                /installer/install.php answers 403; a third start doesn't install and writes last-good.
#   finished     a finished site with data, then starts that www-data has prepared: clouve/installed/ removed (serves);
#                a forged .clouve-state with installing (moved aside, recorded); config.php removed while Apache runs
#                (GET / goes to the installer, which answers 403), then starts on it with root's record and with a
#                forged one (stop, twice each). No start installs or removes anything.
#   window       D503-275: a first install the 5.0.2 image started, cut after auto.php made the admin (createUser) and
#                before it marked them as staff and wrote the install's settings. That window is a few statements, so
#                for that one start the test mounts the 5.0.2 image's own auto.php with a wait after createUser over the
#                package's copy, and kills the start while it waits. The 5.0.2 image's next start served such a site:
#                the admin not staff, the settings as gibbon.sql ships them. This image's start on it serves, with
#                the admin marked as staff and the settings written; a second start changes nothing more. Every start
#                has the Education Kit's integration settings, so this image's also sets the school years from
#                today's date and makes the three Moodle views (D503-921).
#   mid-settings D503-892 (RV-KITRB1's rv-mid): a first install cut inside auto.php's settings loop, after the admin's
#                staff row and absolutePath, before systemName (this image's auto.php with CLOUVE_READY_DATABASE=off,
#                which does what 5.0.2's does, with a wait mounted over it for that start), its record then removed, as a
#                5.0.2 start left none.
#                This image's start records the site with the install's settings written.
#   staff-removed D503-892 (RV-KITRB1's rv-staff): a finished site whose school removed the admin's staff row and set
#                the timezone and statsCollection back to gibbon.sql's values, its record removed: this image's start
#                records it and changes none of that, with no line that says the install was cut.
#   views        D503-921: the Education Kit's Moodle views come from any start while their marker is missing. A first
#                install whose integration SQL fails serves without them and says the next start tries again; that
#                start, with the bundle's SQL, makes them; a third skips them. And an Education Kit site whose 5.0.2
#                first install was cut after auto.php ended (a stand-in over school-year.sh waits, for that start
#                alone), served again by 5.0.2 with no view: this image's start records it and makes them.
#   runbook      a site whose first install the 5.0.2 image started, killed while auto.php makes the tables (held
#                as in database), then
#                started again on 5.0.2 (it serves no Gibbon). A start on this image stops; the runbook's signs are
#                there; the commands for support in apps/gibbon/image/installer/INSTALL-GATE.md, run as written as root
#                in the waiting container, then a new container: it installs again and serves.
# Every STOPPED line, the no-password starts' included, is on the container's stdout and not its stderr, stdout holds
# nothing but signal lines, and only the signal writer holds it (tests/lib/stdout-check.sh; D503-570); a finished
# install leaves no STOPPED line there.
#
# Usage: bash tests/gibbon-cut-install.test.sh [--image gibbon=<ref>] [--image gibbon-mysql=<ref>]
#        [--image gibbon-old=<ref>] [<case>...]
# The images default to r0.clv.zone/e2eorg/gibbon:latest and gibbon-mysql:latest (./build.sh gibbon first); gibbon-old,
# the 5.0.2 image, to gibbon:2026.12.09. Containers, volumes and the network are named
# ${GIBBON_CUT_TEST_PREFIX:-gci}-<pid>-<case>. Every docker run takes HOG_CPUSET's cores when it is set.
# GIBBON_CUT_TEST_NETWORK=none is for a machine whose containers may join no Docker network: each MySQL runs without one,
# and its Gibbon shares its loopback. Needs Docker. About 20 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# stdout_streams: the container's stdout holds only signal lines, through the one writer (D503-570)
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"

APP_IMAGE=r0.clv.zone/e2eorg/gibbon:latest
DB_IMAGE=r0.clv.zone/e2eorg/gibbon-mysql:latest
OLD_IMAGE=r0.clv.zone/e2eorg/gibbon:2026.12.09
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        gibbon=?*) APP_IMAGE="${2#gibbon=}" ;;
        gibbon-mysql=?*) DB_IMAGE="${2#gibbon-mysql=}" ;;
        gibbon-old=?*) OLD_IMAGE="${2#gibbon-old=}" ;;
        *) echo "--image takes gibbon=<ref>, gibbon-mysql=<ref> or gibbon-old=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    unit | no-password | copy | database | after-auto | finished | window | mid-settings | staff-removed | runbook | views | \
      install-steps)
      CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/About 20 minutes/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(unit no-password copy database after-auto finished window mid-settings staff-removed runbook
  views install-steps)
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
IMAGES=("$APP_IMAGE" "$DB_IMAGE")
for c in "${CASES[@]}"; do [ "$c" != runbook ] && [ "$c" != window ] || IMAGES+=("$OLD_IMAGE"); done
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

PREFIX="${GIBBON_CUT_TEST_PREFIX:-gci}-$$"
RUNS=()
cleanup() {
  local run
  for run in "${RUNS[@]}"; do
    docker rm -f "$run-app" "$run-db" >/dev/null 2>&1
    docker network rm "$run-net" >/dev/null 2>&1
    docker volume rm -f "$run-db_data" "$run-gibbon_data" >/dev/null 2>&1
  done
  rm -f -- "$SCRATCH/school-year.sh" "$SCRATCH/auto.php" "$SCRATCH"/hold-*.out
  rmdir -- "$SCRATCH" 2>/dev/null
}
SCRATCH="$(mktemp -d)" || exit 2
chmod 755 "$SCRATCH"
trap cleanup EXIT

# The site's settings, all made up. Nothing here is a real account.
DB_ENV=(-e MYSQL_DATABASE=gibbon -e MYSQL_USER=gibbon -e MYSQL_PASSWORD=gibbon_password
  -e MYSQL_ROOT_PASSWORD=root_password)
REDO_LINE="[clouve-start] Gibbon's first install on this volume was cut off"
# stop_line GONE [restore]: a stop's whole line (WORDS 25 d6), for a site where GONE is what Gibbon's own test found
# gone; it ends with support's repair, or with "restore" the start of the dated restore sentence.
stop_line() {
  local end="Clouve support puts the missing piece back from the image, which keeps everything on the site."
  [ "${2:-}" = restore ] && end="Clouve support restores the deployment from its newest backup from before"
  echo "[clouve-start] STOPPED gibbon: $1, but this volume already holds a site, so it isn't installed again. An install \
would run the site's own files with the owner's password. Nothing was changed. $end"
}
GONE_CONFIG="config.php is gone or empty"
GONE_PEOPLE="the people in the site's database are gone"
PW_LINE="[clouve-start] STOPPED gibbon: GIBBON_PASSWORD is empty, so Gibbon isn't installed."
PW_WORDS="GIBBON_PASSWORD is empty, so Gibbon isn't installed. The first install sets the admin's password from it, and \
there is no default. Nothing was changed."

TEST_NETWORK="${GIBBON_CUT_TEST_NETWORK:-}"
new_site() {
  RUN="$PREFIX-$1"
  APP="$RUN-app"
  DB="$RUN-db"
  RUNS+=("$RUN")
  local net=(--network "$RUN-net")
  if [ "$TEST_NETWORK" = none ]; then
    net=(--network none "--add-host=$DB:127.0.0.1")
  else
    docker network create "$RUN-net" >/dev/null || return 1
  fi
  local key
  for key in db_data gibbon_data; do
    nd_make_new_disk "$RUN-$key" "$RUN" "$key" || return 1
  done
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$DB" "${net[@]}" "${DB_ENV[@]}" \
    -v "$RUN-db_data:/var/lib/mysql" "$DB_IMAGE" >/dev/null
}
end_site() {
  docker rm -f "$APP" "$DB" >/dev/null 2>&1
  docker network rm "$RUN-net" >/dev/null 2>&1
  docker volume rm -f "$RUN-db_data" "$RUN-gibbon_data" >/dev/null 2>&1
}
# start_app [IMAGE [PASSWORD]]: the Gibbon container on the site's volume, made again as a cluster does after a restart.
# START_MOUNTS: more docker run options for the next start_app, set only for after-auto's first start.
START_MOUNTS=()
# START_ENV: more -e options for start_app (the Education Kit's integration settings, D503-921).
START_ENV=()
start_app() {
  local net="$RUN-net"
  [ "$TEST_NETWORK" != none ] || net="container:$DB"
  docker rm -f "$APP" >/dev/null 2>&1
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$APP" --network "$net" \
    -e GIBBON_HOST=localhost -e DB_HOST="$DB" -e DB_NAME=gibbon -e DB_USER=gibbon -e DB_PASSWORD=gibbon_password \
    -e GIBBON_URL=http://localhost -e "GIBBON_TITLE=Mr." -e "GIBBON_SYSTEM_NAME=Sample School" \
    -e "GIBBON_ORGANISATION_NAME=Sample School" -e GIBBON_FIRSTNAME=Sample -e GIBBON_LASTNAME=Admin \
    -e GIBBON_EMAIL=admin@example.invalid -e GIBBON_USERNAME=sample_admin -e GIBBON_PASSWORD="${2-Sample-Admin-1!}" \
    -e GIBBON_AUTOINSTALL=1 -e DEMO_DATA=N -e CLOUVE_OPS_PASSWORD=Sample-Ops-1 \
    -v "$RUN-gibbon_data:/var/www/html" "${START_MOUNTS[@]}" "${START_ENV[@]}" "${1:-$APP_IMAGE}" >/dev/null
}
# docker logs: read after wait_for_start (docker_log_caught_up), or printed for a look
app_log() { docker logs "$APP" 2>&1; }
# wait_for_line TEXT SECONDS: follows the app's log until a line holds TEXT; status 1 when the container stops or the
# time runs out. Following, not polling, so a kill can come within a fraction of a second of the line.
wait_for_line() {
  # docker logs: followed until the line comes
  grep -m1 -qF -- "$1" < <(timeout "$2" docker logs -f "$APP" 2>&1)
}
# wait_for_start SECONDS: until DONE!, a STOPPED line (5 s more for the note), or the container stops. Prints done,
# gate-stop, exited <code> or timeout.
# caught_up WORD: prints WORD once the app's log holds everything its processes have printed (docker_log_caught_up,
# D503-146: a read the moment a start ends can miss its last lines), else log-lag, which no case takes for a result.
caught_up() { if docker_log_caught_up "$APP" "" 60 > /dev/null 2>&1; then echo "$1"; else echo log-lag; fi; }
wait_for_start() {
  local end=$((SECONDS + $1)) log
  while (( SECONDS < end )); do
    log="$(app_log)"
    if grep -qxF 'DONE!' <<< "$log"; then caught_up "done"; return; fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != true ]; then
      echo "exited $(docker inspect -f '{{.State.ExitCode}}' "$APP" 2>/dev/null)"; return
    fi
    if grep -q '^\[clouve-start\] STOPPED gibbon: ' <<< "$log"; then sleep 5; caught_up gate-stop; return; fi
    sleep 3
  done
  echo timeout
}
sql() { docker exec "$DB" mysql -ugibbon -pgibbon_password gibbon -N -B -e "$1" 2>/dev/null; }
# people: the rows in gibbonPerson, 0 when the table isn't there.
people() {
  if [ "$(sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'gibbon' AND table_name = 'gibbonPerson'")" = 1 ]; then
    sql "SELECT COUNT(*) FROM gibbonPerson"
  else
    echo 0
  fi
}
gibbon_tables() { sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'gibbon' AND table_name LIKE 'gibbon%'"; }
quiet_db() {
  local end=$((SECONDS + 240)) n
  while (( SECONDS < end )); do
    n="$(sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'gibbon' AND id <> CONNECTION_ID() AND command <> 'Sleep'")"
    [ "$n" = 0 ] && return 0
    sleep 2
  done
  return 1
}
# --- holding auto.php in its SQL -------------------------------------------------------
# auto.php runs under ob_start(): none of its lines reaches the log before it ends, so no log line marks a point
# inside it (a kill on "Run database installation of the config" came after its last table, at load 2 and at load
# 80). The database does. hold_at_first_table starts, in the background, a root session that waits inside MySQL for
# the first gibbon table (a procedure in a schema of its own, apps_cut_hold, which no check of the image reads), then
# takes FLUSH TABLES WITH READ LOCK. auto.php's next statement waits on that lock until the session ends.
# held_and_waiting then waits until the session holds the lock and a statement of the site's user waits on it, and
# release_hold ends the session. Status 1 from either when that doesn't come about.
HOLD_PID='' HOLD_ID='' HOLD_OUT=''
# Over TCP: the MySQL image's first run answers on its socket alone while it sets the database up, then restarts.
dbroot() { docker exec "$DB" mysql -h127.0.0.1 -uroot -proot_password -N -B -e "$1" 2>/dev/null; }
hold_at_first_table() {
  local end=$((SECONDS + 180))
  until [ "$(dbroot 'SELECT 1')" = 1 ]; do
    (( SECONDS < end )) || return 1
    sleep 1
  done
  HOLD_OUT="$SCRATCH/hold-$$-${RUN##*-}.out"
  HOLD_ID=
  : > "$HOLD_OUT"
  docker exec -i "$DB" mysql -h127.0.0.1 -uroot -proot_password -N -B --unbuffered > "$HOLD_OUT" 2>&1 <<'SQL' &
CREATE DATABASE apps_cut_hold;
DELIMITER //
CREATE PROCEDURE apps_cut_hold.first_table(IN secs INT)
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE t0 DATETIME(3) DEFAULT NOW(3);
  WHILE n = 0 AND TIMESTAMPDIFF(SECOND, t0, NOW(3)) < secs DO
    SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'gibbon' AND table_name LIKE 'gibbon%';
    IF n = 0 THEN DO SLEEP(0.002); END IF;
  END WHILE;
  IF n = 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'no gibbon table came'; END IF;
END//
DELIMITER ;
CALL apps_cut_hold.first_table(840);
FLUSH TABLES WITH READ LOCK;
SELECT CONCAT('held ', CONNECTION_ID());
DO SLEEP(1800);
SQL
  HOLD_PID=$!
}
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
    n="$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'gibbon' AND state = 'Waiting for global read lock'")"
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
on_volume() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh -v "$RUN-gibbon_data:/v" \
    "$APP_IMAGE" -c "$1" 2>/dev/null
}
# record_state: the owner and mode of the gate's folder and its files. The scheduled tasks keep their records there too
# (gibbon-cron.sh), and which ones are there depends on the hour, so one that is root's with mode 600 isn't listed.
record_state() {
  # shellcheck disable=SC2016  # runs in the container
  on_volume 'if [ -d /v/.clouve-state ] && [ ! -L /v/.clouve-state ]; then
      printf "%s " "$(stat -c %u:%a /v/.clouve-state)"
      for f in /v/.clouve-state/*; do [ -e "$f" ] || continue
        m="$(stat -c %u:%a "$f")"
        case "$m ${f##*/}" in "0:600 task-"* | "0:600 choice-"* | "0:600 tasks-site") continue ;; esac
        printf "%s" "${f##*/}"; [ "$m" = 0:600 ] || printf "(%s)" "$m"; printf " "; done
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
code() { docker exec "$APP" curl -s -o /dev/null -m 10 -w '%{http_code}' "http://localhost$1" 2>/dev/null; }
# where_to: the address GET / redirects to, if it does.
where_to() { docker exec "$APP" curl -s -o /dev/null -m 10 -w '%{redirect_url}' http://localhost/ 2>/dev/null; }
# standin_at PATH: the X-Clouve-Standin header that GET PATH on port 80 answers with, or nothing.
standin_at() {
  docker exec "$APP" curl -s -D - -o /dev/null -m 30 "http://localhost$1" 2>/dev/null | tr -d '\r' |
    sed -n 's/^[Xx]-[Cc]louve-[Ss]tandin: //p'
}
# standin_page TITLE: prints "200 gibbon 1 503" when GET /index.php (the health check's path) answers with 200, the
# stand-in's header and the page titled TITLE, and another path with 503.
standin_page() {
  local head
  head="$(docker exec "$APP" curl -si -m 30 http://localhost/index.php 2>/dev/null | tr -d '\r')"
  printf '%s %s %s %s' "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$head")" \
    "$(sed -n 's/^X-Clouve-Standin: //p' <<< "$head")" "$(grep -cF "<h1>$1</h1>" <<< "$head")" "$(code /modules/x.php)"
}
assert_serves() {
  local c tries=0
  c="$(code /)"
  # Apache starts just after the entrypoint's last line; until then nothing answers, or the stand-in, which isn't Gibbon.
  while [[ "$c" == 000 || -n "$(standin_at /)" ]] && (( tries++ < 15 )); do sleep 2; c="$(code /)"; done
  if [[ -n "$(standin_at /)" ]]; then fail "$1"; echo "       the stand-in still answers GET /"; return; fi
  if [[ "$c" == 200 || "$c" == 302 ]]; then pass "$1 ($c)"; else fail "$1"; printf '       GET / answered %s\n' "$c"; fi
  assert_eq "$1: Gibbon's web installer answers 403" "403" "$(code /installer/install.php)"
}
# serves_standin LABEL: in the waiting container only the stand-in's stopped page answers on port 80 (d6 m3).
serves_standin() { assert_eq "$1" "200 gibbon 1 503" "$(standin_page "Gibbon needs Clouve support")"; }
show_tail() { echo "    $1; the log's last lines:"; app_log | tail -n 15 | sed 's/^/    | /'; }
gibbon_version() {
  # shellcheck disable=SC2016  # runs in the container
  docker run --rm --network none --entrypoint sh "$APP_IMAGE" -c 'printf %s "$GIBBON_VERSION"'
}

# --- unit -------------------------------------------------------------------------
case_unit() {
  echo "unit: this checkout's installer files, as root in the image, no database"
  local out
  # shellcheck disable=SC2016  # runs in the container
  out="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none \
    -v "$REPO/apps/gibbon/image/installer:/checkout-installer:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    I=/checkout-installer
    [ -f "$I/install-record.sh" ] && [ -f "$I/install-gate.sh" ] || { echo "helper missing"; exit 0; }
    . "$I/root-paths.sh"; . "$I/install-gate.sh"; . "$I/install-record.sh"
    export GIBBON_INSTALL_PATH=/t/html GIBBON_PACKAGE_INSTALLER=$I
    GATE_APP=gibbon; GATE_TITLE=Gibbon; GATE_TOP=/t/html; GATE_VOLUMES=(/t/html)
    fresh() { rm -rf /t; mkdir -p /t/html /t/outside; chmod 700 /t/outside; }
    S=/t/html/.clouve-state
    # Gibbon'"'"'s own test and database check, on a stand-in database: /t/db is "fail", or "<gibbonPerson there 0|1>
    # <people> <gibbon tables>"
    _gb_sql() {
      local d; read -r -a d < /t/db
      [ "${d[0]}" = fail ] && return 1
      case "$1" in
        *"table_name = '"'"'gibbonPerson'"'"'"*) echo "${d[0]}" ;;
        *"FROM gibbonPerson"*) echo "${d[1]}" ;;
        *"LIKE '"'"'gibbon%'"'"'"*) echo "${d[2]}" ;;
      esac
    }
    own() { fresh; echo "$2" > /t/db
      case "$1" in config) echo "<?php" > /t/html/config.php ;; empty) : > /t/html/config.php ;;
        link) echo "<?php" > /t/outside/c; ln -s /t/outside/c /t/html/config.php ;; dir) mkdir /t/html/config.php ;; esac
      gate_app_installed; echo $?; }
    # gibbon_finish_cut_install (D503-275, D503-892, D503-921) on a stand-in client: its first call answers /t/signs
    # ("fail": the database cannot be read); its second, the school years and the enrolment count, answers YEARS
    # (default: gibbon.sql'"'"'s years as the image ships them, and no student enrolled; "fail": it cannot be read),
    # each year'"'"'s ID with three digits, as MySQL prints the ZEROFILL column (025 for 25); a
    # later call writes its SQL to /t/sql and answers 1 for each ROW_COUNT asked, or, with /t/write-fail, fails as a
    # write that MySQL refuses (D503-894)
    export GIBBON_PACKAGE_PATH="/clouve/$GIBBON_PATH"
    SHIPPED_ROWS="$(_gb_shipped_school_years)"; echo "shipped-years $? $(printf "%s" "$SHIPPED_ROWS" | tr "\t\n" ",|")"
    _gb_sql_in() {
      local n; n=$(( $(cat /t/read 2>/dev/null || echo 0) + 1 )); echo "$n" > /t/read
      if [ "$n" = 1 ]; then cat > /dev/null; [ "$(cat /t/signs)" = fail ] && return 1; cat /t/signs; return 0; fi
      if [ "$n" = 2 ]; then cat > /dev/null; [ "$(cat /t/years)" = fail ] && return 1
        sed -E "s/^([0-9])\t/00\1\t/; s/^([0-9]{2})\t/0\1\t/" /t/years; return 0; fi
      cat > /t/sql; [ ! -e /t/write-fail ] || return 1
      yes 1 | head -n "$(grep -c "SELECT ROW_COUNT" /t/sql)"
    }
    fin() { mkdir -p /t; rm -f /t/read /t/sql /t/write-fail; [ -z "${2:-}" ] || : > /t/write-fail; printf "%b\n" "$1" > /t/signs
      if [ -n "${YEARS+x}" ]; then printf "%s\n" "$YEARS"; else printf "%s\nenrolled\t0\n" "$SHIPPED_ROWS"; fi > /t/years
      GIBBON_ORGANISATION_NAME="O Brien School" GIBBON_EMAIL=a@b.c gibbon_finish_cut_install > /t/fin 2>&1
      echo "$? $([ -e /t/sql ] && echo wrote || echo none)"; }
    echo "finish-finished $(fin "1\t0")"
    echo "finish-cut $(fin "1\t1")"
    echo "finish-line $(grep -c "^\[clouve-start\] Gibbon.s first install, before 5.0.3, was cut before it finished, so this start finished it: the admin is a teaching staff member now; 11 of the install.s settings" /t/fin)"
    echo "finish-guards $(grep -c "^UPDATE gibbonSetting SET" /t/sql) $(grep -c "^UPDATE gibbonSetting SET .* AND value = " /t/sql) $(grep -c "NOT EXISTS (SELECT 1 FROM gibbonStaff WHERE gibbonPersonID = 1)" /t/sql) $(grep -c "^START TRANSACTION;" /t/sql) $(grep -c "^COMMIT;" /t/sql)"
    echo "finish-mode $(head -n 2 /t/sql | tr "\n" "|")"
    echo "finish-noperson $(fin "0\t1")"
    echo "finish-fail $(fin fail)"
    echo "finish-read-line $(grep -c "^\[clouve-start\] ERROR: this start can.t read whether Gibbon.s first install finished" /t/fin)"
    echo "finish-old-signs $(fin "1\t0\t1") $(grep -c "^\[clouve-start\] ERROR: this start can.t read whether Gibbon.s first install finished" /t/fin)"
    # the school years (D503-921): with gibbon.sql'"'"'s and no enrolment, the finish'"'"'s transaction holds what
    # school-year.sh makes from today'"'"'s date (its plan, in the image); else they stay, and one line says so
    want="$(. "$I/school-year.sh"; p="$(school_year_plan "$(TZ=America/Los_Angeles date +%F)" <<< "$SHIPPED_ROWS")"; school_year_sql <<< "$p" | grep -vxE "START TRANSACTION;|COMMIT;")"
    kept="^\[clouve-start\] Gibbon.s school years were left as they are: they aren.t the ones Gibbon ships with, or students are enrolled already. The school moves to a new year with Gibbon.s year rollover.$"
    yrs() { echo "$([ "$(grep -E "^(UPDATE|INSERT INTO) gibbonSchoolYear" /t/sql 2>/dev/null)" = "$want" ] && echo plan || echo "$(grep -cE "^(UPDATE|INSERT INTO) gibbonSchoolYear" /t/sql 2>/dev/null)") $(grep -c "; the school years were set from today.s date, as a first install sets them\.$" /t/fin) $(grep -c "$kept" /t/fin)"; }
    r="$(fin "1\t1")"; echo "finish-years $r $(yrs) $(grep -n "^COMMIT;" /t/sql | cut -d: -f1) $(wc -l < /t/sql)"
    r="$(YEARS="$(printf "%s\nenrolled\t3" "$SHIPPED_ROWS")" fin "1\t1")"; echo "finish-years-enrolled $r $(yrs)"
    r="$(YEARS="$(printf "%s\nenrolled\t0" "$(sed "s/\tCurrent\t/\tPast\t/" <<< "$SHIPPED_ROWS")")" fin "1\t1")"; echo "finish-years-changed $r $(yrs)"
    r="$(YEARS="$(printf "%s\n99\t2027-2028\tUpcoming\t5\t2027-08-10\t2028-06-29\nenrolled\t0" "$SHIPPED_ROWS")" fin "1\t1")"; echo "finish-years-added $r $(yrs)"
    r="$(YEARS=fail fin "1\t1")"; echo "finish-years-fail $r $(grep -c "^\[clouve-start\] ERROR: this start can.t read whether Gibbon.s first install finished" /t/fin)"
    # D503-937: a tool that fails is never "left as they are": gibbon.sql that can'"'"'t be read, or an awk (the
    # comparison'"'"'s) that exits 1 or isn'"'"'t there (127), ends the start with the can'"'"'t-finish line and writes nothing
    cant="^\[clouve-start\] ERROR: Gibbon.s first install, before 5.0.3, was cut before it finished, and this start couldn.t finish it, so it ends here"
    mkdir -p /tmp/awk1 /tmp/awk127; printf "#!/bin/sh\nexit 1\n" > /tmp/awk1/awk; printf "#!/bin/sh\nexit 127\n" > /tmp/awk127/awk
    chmod 755 /tmp/awk1/awk /tmp/awk127/awk
    r="$(GIBBON_PACKAGE_PATH=/nonexistent fin "1\t1")"; echo "finish-shipped-missing $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    r="$(PATH="/tmp/awk1:$PATH" fin "1\t1")"; echo "finish-tool-exit1 $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    r="$(PATH="/tmp/awk127:$PATH" fin "1\t1")"; echo "finish-tool-exit127 $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    # ... and the years'"'"' SQL: school-year.sh'"'"'s school_year_sql that prints a line and then fails (the pipe to grep
    # would hide it), or a date that exits 1 or isn'"'"'t there (127)
    mkdir -p /tmp/sy /tmp/date1 /tmp/date127; cat "$I/school-year.sh" > /tmp/sy/school-year.sh
    printf "school_year_sql() { echo \"UPDATE gibbonSchoolYear SET status = 0;\"; return 1; }\n" >> /tmp/sy/school-year.sh
    printf "#!/bin/sh\nexit 1\n" > /tmp/date1/date; printf "#!/bin/sh\nexit 127\n" > /tmp/date127/date; chmod 755 /tmp/date1/date /tmp/date127/date
    r="$(GIBBON_PACKAGE_INSTALLER=/tmp/sy fin "1\t1")"; echo "finish-sql-exit1 $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    r="$(PATH="/tmp/date1:$PATH" fin "1\t1")"; echo "finish-date-exit1 $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    r="$(PATH="/tmp/date127:$PATH" fin "1\t1")"; echo "finish-date-exit127 $r $(grep -c "$cant" /t/fin) $(grep -c "$kept" /t/fin)"
    r="$(YEARS="$SHIPPED_ROWS" fin "1\t1")"; echo "finish-years-odd $r $(grep -c "^\[clouve-start\] ERROR: this start can.t read whether Gibbon.s first install finished" /t/fin)"
    echo "finish-write-fail $(fin "1\t1" write-fail) $(grep -c "^\[clouve-start\] ERROR: Gibbon.s first install, before 5.0.3, was cut before it finished, and this start couldn.t finish it, so it ends here." /t/fin) $(grep -c "so this start finished it" /t/fin)"
    echo "own-finished $(own config "1 1 208")"
    echo "own-no-config $(own none "1 1 208")"
    echo "own-empty-config $(own empty "1 1 208")"
    echo "own-link-config $(own link "1 1 208")"
    echo "own-dir-config $(own dir "1 1 208")"
    echo "own-no-person $(own config "1 0 208")"
    echo "own-no-table $(own config "0 0 120")"
    echo "own-db-unread $(own config fail)"
    # what a stop would name as gone, and whether repair.sh can put it back (d6 m4, WORDS 25)
    why() { fresh; echo "$2" > /t/db
      case "$1" in config) echo "<?php" > /t/html/config.php ;; empty) : > /t/html/config.php ;;
        link) echo "<?php" > /t/outside/c; ln -s /t/outside/c /t/html/config.php ;; esac
      gate_app_installed > /dev/null; echo "${GATE_REPAIR:-unset}|${GATE_GONE:-unset}"; }
    echo "why-no-config $(why none "1 1 208")"
    echo "why-empty-config $(why empty "1 1 208")"
    echo "why-link-config $(why link "1 1 208")"
    echo "why-no-config-unread $(why none fail)"
    echo "why-no-config-no-person $(why none "1 0 208")"
    echo "why-no-person $(why config "1 0 208")"
    echo "why-no-table $(why config "0 0 120")"
    dbe() { echo "$1" > /t/db; gate_db_empty; echo $?; }
    echo "db-empty $(dbe "0 0 0") $(dbe "1 0 3") $(dbe fail)"
    # the redo on a stand-in database: /t/busy, /t/tables (name:type), /t/left, /t/calls as in Moodle'"'"'s test
    INSTALL_REDO_WAIT=4
    _gb_sql() {
      local b
      case "$1" in
        *processlist*) read -r b _ < /t/busy; [ "$(wc -w < /t/busy)" -gt 1 ] && sed -i "s/^[^ ]* //" /t/busy
          echo "busy:$b" >> /t/calls; echo "$b" ;;
        "SELECT COUNT(*)"*) echo "count" >> /t/calls; wc -w < /t/tables ;;
        "SELECT table_name"*) echo "list" >> /t/calls; tr " " "\n" < /t/tables | tr ":" "\t" ;;
        *DROP*) echo "drop $(tr "\n" " " <<< "$1" | grep -o "DROP .*" | sed "s/ *\$//")" >> /t/calls; cp /t/left /t/tables ;;
      esac
    }
    db() { echo "$1" > /t/busy; echo "$2" > /t/tables; echo "$3" > /t/left; }
    site() {
      fresh; : > /t/calls; mkdir -p /t/html/clouve/installed /t/html/uploads; echo "<?php" > /t/html/config.php
      : > /t/html/.htaccess; mkdir -m 700 /t/html/lost+found; ln -s /t/outside /t/html/out; : > /t/outside/keep
      mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installing; chmod 600 $S/installing
    }
    left() { echo "$(ls -A /t/html | tr "\n" " ")| $(ls -A /t/outside | tr "\n" " ")| $(ls -A $S | tr "\n" " ")"; }
    site; db "2 1 0" "gibbonPerson:BASE_TABLE gibbonSetting:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-wait $r $(tr "\n" "," < /t/calls)"; echo "redo-wait-left $(left)"; echo "redo-wait-lines $(grep -c "for the cut install.s database statements to end" /t/out)"
    site; db "0" "gibbonPerson:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-quiet $r $(grep -c "^\[clouve-start\] Gibbon.s first install on this volume was cut off on [0-9-]* [0-9:]* UTC, so it is done again from the start: the cut install.s tables and files are removed first\.$" /t/out)"
    site; db "0" "gibbonX:VIEW gibbonPerson:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-view $r $(grep "^drop" /t/calls | tr "\n" ",")"
    site; db "1" "gibbonPerson:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-busy $r $(grep -c "^drop" /t/calls)"; echo "redo-busy-left $(left)"
    site; db "0" "gibbonPerson:BASE_TABLE" "gibbonLate:BASE_TABLE"; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-late $r $(grep -c "still there after they were removed" /t/out)"; echo "redo-late-left $(left)"
    site; db "0" "gibbonA;DROP:BASE_TABLE" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-badname $r $(grep -c "^drop" /t/calls)"
    # upgrade.sh'"'"'s ownership pass, on a small package: the record'"'"'s folder stays root'"'"'s, as it was
    fresh; mkdir -p /t/pkg/lib; echo "<?php" > /t/pkg/index.php; echo x > /t/pkg/lib/a.php
    mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installed; chmod 600 $S/installed
    echo secret > /t/outside/secret; chmod 600 /t/outside/secret; ln -s /t/outside/secret /t/html/evil
    GIBBON_PACKAGE_PATH=/t/pkg bash "$I/upgrade.sh" > /t/out 2>&1; echo "upgrade $?"
    echo "upgrade-tree $(stat -c %U:%a /t/html/index.php /t/html/lib /t/html/lib/a.php | tr "\n" " ")"
    echo "upgrade-record $(stat -c %U:%a $S $S/installed | tr "\n" " ")"
    echo "upgrade-outside $(stat -c %U:%a /t/outside/secret) $(stat -h -c %U /t/html/evil 2>/dev/null || stat -c %U /t/html/evil)"
    # The same pass, with a stand-in chown first on PATH that, the first time it is called for something in lib/
    # (a path through lib/, or run from inside it), swaps lib/ for a link to an outside folder, as www-data could
    # between find'"'"'s read and chown'"'"'s call. Only the site'"'"'s own file may go to www-data.
    fresh; mkdir -p /t/pkg/lib /t/shim /t/outside2; echo "<?php" > /t/pkg/index.php; echo x > /t/pkg/lib/a.php
    mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installed; chmod 600 $S/installed
    echo y > /t/outside2/a.php; chmod 600 /t/outside2/a.php
    cat > /t/shim/chown <<"SHIM"
#!/bin/bash
if [ ! -e /t/swapped ]; then
  case " $* $(/bin/pwd -P) " in
    *" ./lib/"* | *" /t/html/lib "*) : > /t/swapped; mv /t/html/lib /t/html/lib.real && ln -s /t/outside2 /t/html/lib ;;
  esac
fi
exec /bin/chown "$@"
SHIM
    chmod 755 /t/shim/chown
    PATH="/t/shim:$PATH" GIBBON_PACKAGE_PATH=/t/pkg bash "$I/upgrade.sh" > /t/out 2>&1
    echo "race $([ -e /t/swapped ] && echo swapped || echo not-swapped) $(stat -c %U:%a /t/outside2/a.php) $(stat -c %U /t/html/lib.real/a.php 2>/dev/null)"
    # Apache with the deny: /installer answers 403, the rest is served
    no_web_installer; echo "deny-file $(stat -c %U:%a /etc/apache2/conf-enabled/clouve-no-web-installer.conf)"
    mkdir -p /var/www/html/installer; echo "<?php echo 1;" > /var/www/html/installer/install.php
    echo "<?php echo 1;" > /var/www/html/index.php; apache2ctl start >/dev/null 2>&1; sleep 2
    echo "deny $(curl -s -o /dev/null -w %{http_code} http://localhost/installer/install.php) $(curl -s -o /dev/null -w %{http_code} http://localhost/installer/) $(curl -s -o /dev/null -w %{http_code} http://localhost//installer/install.php) $(curl -s -o /dev/null -w %{http_code} http://localhost/index.php)"
    # D503-920: the gate'"'"'s decision with the finish as its check (GATE_BEFORE_RECORD), on a site cut inside
    # auto.php with no record. K is the database call that fails (1 and 2 the gate'"'"'s own test, 3 to 5 the finish:
    # its signs, the school years, its write; 0 none). Only 0 may record the site.
    _gb_sql() { local n; n=$(( $(cat /t/k) + 1 )); echo "$n" > /t/k; [ "$n" = "$K" ] && return 1
      case "$1" in *"table_name = '"'"'gibbonPerson'"'"'"*) echo 1 ;; *"FROM gibbonPerson"*) echo 1 ;; *) echo 0 ;; esac; }
    _gb_sql_in() { local n q; n=$(( $(cat /t/k) + 1 )); echo "$n" > /t/k; q="$(cat)"; [ "$n" = "$K" ] && return 1
      case "$q" in *registerGibbonSupport*"value = '"'"''"'"');"*) printf "1\t1\n" ;; *"FROM gibbonSchoolYear"*) printf "%s\nenrolled\t0\n" "$SHIPPED_ROWS" ;;
        *) printf "%s\n" "$q" > /t/sql; yes 1 | head -n "$(grep -c "SELECT ROW_COUNT" <<< "$q")" ;; esac; }
    gk() { local r=0; fresh; echo "<?php" > /t/html/config.php; echo 0 > /t/k; K=$1
      GATE_BEFORE_RECORD=gibbon_finish_cut_install; gate_decide > /t/gk 2>&1 || r=$?; GATE_BEFORE_RECORD=
      echo "$r $(cat /t/k) $([ -e $S/installed ] && echo recorded || echo none) $([ -e /t/sql ] && echo wrote || echo none) $(grep -c "^\[clouve-start\] ERROR: " /t/gk) $(grep -c "so this start finished it" /t/gk)"; }
    for k in 0 1 2 3 4 5; do echo "gate-k$k $(gk $k)"; done
  ' 2>&1)"
  if grep -qx "helper missing" <<< "$out"; then fail "the installer has install-record.sh and install-gate.sh"; return; fi
  pass "the installer has install-record.sh and install-gate.sh"
  line() { grep -m1 "^$1 " <<< "$out" | cut -d' ' -f2-; }
  assert_eq "Gibbon's own test: config.php and a person is a finished install" "0" "$(line own-finished)"
  assert_eq "a site cut inside auto.php before 5.0.3 is finished with nothing of the site's (D503-275): registerGibbonSupport \
written (a finished site, whatever its school changed since), still empty (cut), no admin, a database that can't be read \
(D503-892)" \
    "0 none|0 wrote|0 none|1 none" "$(line finish-finished)|$(line finish-cut)|$(line finish-noperson)|$(line finish-fail)"
  assert_eq "... an answer that isn't the two signs ends the start with the read line (D503-894)" "1 none 1" \
    "$(line finish-old-signs)"
  assert_eq "... a write MySQL refuses ends the start with its ERROR line and no finish line, before the record \
(D503-894)" "1 wrote 1 0" "$(line finish-write-fail)"
  assert_eq "... in one transaction: the staff row only where there is none, each setting only where it still holds \
gibbon.sql's value" "11 11 1 1 1" "$(line finish-guards)"
  assert_eq "... in Gibbon's own session mode (sql_mode ''), without which MySQL's strict mode refuses the staff row \
Gibbon's installer writes" "SET SESSION sql_mode = '';|START TRANSACTION;|" "$(line finish-mode)"
  assert_eq "... one line says what it did; a database it can't read ends the start with one line" "1 1" \
    "$(line finish-line) $(line finish-read-line)"
  assert_eq "gibbon.sql's school years, as the image ships them (D503-921)" \
    "0 25,2025-2026,Current,3,2025-05-19,2026-06-29|26,2026-2027,Upcoming,4,2026-08-10,2027-06-29" "$(line shipped-years)"
  assert_eq "... with those and no student enrolled, the finish's one transaction sets them as school-year.sh does from \
today's date, and its line says so (D503-921)" "0 wrote plan 1 0" "$(line finish-years | cut -d' ' -f1-5)"
  assert_eq "... before its COMMIT, the transaction's last line" "same" \
    "$(line finish-years | awk '{ print ($6 == $7) ? "same" : $6 " of " $7 }')"
  assert_eq "... with a student enrolled, the years the school added or changed: they stay, and one line says so" \
    "0 wrote 0 0 1|0 wrote 0 0 1|0 wrote 0 0 1" \
    "$(line finish-years-enrolled)|$(line finish-years-changed)|$(line finish-years-added)"
  assert_eq "... a read of the school years that fails, or answers without the enrolment count, ends the start with the \
read line, before any write" "1 none 1|1 none 1" "$(line finish-years-fail)|$(line finish-years-odd)"
  assert_eq "... gibbon.sql's years that can't be read, or the comparison's awk exiting 1 or not there (127): status 1, \
the can't-finish line, no write, never \"left as they are\" (D503-937)" "1 none 1 0|1 none 1 0|1 none 1 0" \
    "$(line finish-shipped-missing)|$(line finish-tool-exit1)|$(line finish-tool-exit127)"
  assert_eq "... school-year.sh's SQL that prints a line and fails, or a date that exits 1 or isn't there (127): \
status 1, the can't-finish line, no write (D503-937)" "1 none 1 0|1 none 1 0|1 none 1 0" \
    "$(line finish-sql-exit1)|$(line finish-date-exit1)|$(line finish-date-exit127)"
  assert_eq "the gate with the finish as GATE_BEFORE_RECORD, no read failing: the site is finished and recorded \
(D503-920)" "0 5 recorded wrote 0 1" "$(line gate-k0)"
  assert_eq "... each read of the gate's own test or of the finish, or the finish's write, failing: status 1, one ERROR \
line, no record (D503-920)" "1 1 none none 1 0|1 2 none none 1 0|1 3 none none 1 0|1 4 none none 1 0|1 5 none none 1 0" \
    "$(line gate-k1)|$(line gate-k2)|$(line gate-k3)|$(line gate-k4)|$(line gate-k5)"
  local ep="$REPO/apps/gibbon/image/installer/entrypoint.sh" hook
  hook="$(grep -n '^GATE_BEFORE_RECORD=gibbon_finish_cut_install$' "$ep" | cut -d: -f1)"
  assert_eq "the entrypoint names the finish as the gate's check, right before gate_decide, whose status 3 waits and any \
other but 0 ends the start, and calls it nowhere else (D503-920, D503-939)" \
    "gate_status=0|gate_decide || gate_status=\$?|case \"\$gate_status\" in|  0) ;;|  3) gate_wait ;;|  *) exit 1 ;;|esac||1" \
    "$( [ -n "$hook" ] && sed -n "$((hook + 1)),$((hook + 7))p" "$ep" | sed -E 's/^  3\) gate_wait [^;]+ ;;$/  3) gate_wait ;;/' |
      tr '\n' '|')|$(grep -v '^[[:space:]]*#' "$ep" | grep -c 'gibbon_finish_cut_install')"
  assert_eq "... no config.php: none" "1" "$(line own-no-config)"
  assert_eq "... an empty config.php (Gibbon's own test says not installed): none" "1" "$(line own-empty-config)"
  assert_eq "... a link at config.php: none (never followed)" "1" "$(line own-link-config)"
  assert_eq "... a folder at config.php: none" "1" "$(line own-dir-config)"
  assert_eq "... no person (auto.php cut before its end): none" "1" "$(line own-no-person)"
  assert_eq "... no gibbonPerson table: none" "1" "$(line own-no-table)"
  assert_eq "... a database that can't be read: can't tell" "2" "$(line own-db-unread)"
  assert_eq "a stop for config.php alone names it, and repair.sh puts it back (d6 m4)" "yes|$GONE_CONFIG" \
    "$(line why-no-config)"
  assert_eq "... the same for an empty config.php" "yes|$GONE_CONFIG" "$(line why-empty-config)"
  assert_eq "... and for a link at config.php" "yes|$GONE_CONFIG" "$(line why-link-config)"
  assert_eq "... and when the database can't be read (repair.sh reads it itself)" "yes|$GONE_CONFIG" \
    "$(line why-no-config-unread)"
  assert_eq "... config.php and the people gone: the restore" \
    "no|config.php and the people in the site's database are gone" "$(line why-no-config-no-person)"
  assert_eq "... the people gone: the restore" "no|$GONE_PEOPLE" "$(line why-no-person)"
  assert_eq "... no gibbonPerson table: the restore" "no|$GONE_PEOPLE" "$(line why-no-table)"
  assert_eq "the database check: no gibbon table, gibbon tables, can't be read" "0 1 2" "$(line db-empty)"
  assert_eq "the redo waits for the database, drops the tables, checks none is left" \
    "0 busy:2,busy:1,busy:0,list,drop DROP TABLE IF EXISTS \`gibbonPerson\`, \`gibbonSetting\`,count," \
    "$(line redo-wait | sed 's/drop SET FOREIGN_KEY_CHECKS = 0; /drop /')"
  assert_eq "... then empties the volume but the record and lost+found, follows no link, leaves installing" \
    ".clouve-state lost+found | keep | installing " "$(line redo-wait-left)"
  assert_eq "... saying once that it waits" "1" "$(line redo-wait-lines)"
  assert_eq "a quiet database: the redo line, with the install's start time" "0 1" "$(line redo-quiet)"
  assert_eq "a view is dropped as a view" "0 drop DROP VIEW IF EXISTS \`gibbonX\`,drop DROP TABLE IF EXISTS \`gibbonPerson\`," \
    "$(line redo-view)"
  assert_eq "a statement that doesn't end: nothing dropped" "1 0" "$(line redo-busy)"
  assert_eq "... and nothing removed" ".clouve-state .htaccess clouve config.php lost+found out uploads | keep | installing " \
    "$(line redo-busy-left)"
  assert_eq "a table left after the drop: the start stops" "1 1" "$(line redo-late)"
  assert_eq "... before it empties the volume" ".clouve-state .htaccess clouve config.php lost+found out uploads | keep \
| installing " "$(line redo-late-left)"
  assert_eq "a table name with anything but letters, digits and _: nothing dropped" "1 0" "$(line redo-badname)"
  assert_eq "upgrade.sh copies the package" "0" "$(line upgrade)"
  assert_eq "... gives the code to www-data, 755" "www-data:755 www-data:755 www-data:755 " "$(line upgrade-tree)"
  assert_eq "... leaves the record's folder and file root's, 700 and 600" "root:700 root:600 " "$(line upgrade-record)"
  assert_eq "... and follows no link" "root:600 www-data" "$(line upgrade-outside)"
  assert_eq "... and a folder swapped for a link while it runs can't send its chown outside (-execdir)" \
    "swapped root:600 www-data" "$(line race)"
  assert_eq "the deny is root's file, 644" "root:644" "$(line deny-file)"
  assert_eq "Apache denies /installer (install.php, the folder, with a doubled slash), serves the rest" "403 403 403 200" \
    "$(line deny)"
}

# volume_but_note: volume_listing without the record's folder and its note, and without the top folder's size (an
# entry made in it can change that), for "nothing changed but the note" checks.
volume_but_note() {
  volume_listing | grep -vE '^/v/\.clouve-state(/needs-attention)? ' | sed -E 's#^(/v [0-9]+ [0-9]+) [0-9]+$#\1#'
}
# sshd_runs: yes once a process named sshd runs in the container (within 20 s), else no.
sshd_runs() {
  for _ in {1..20}; do
    # shellcheck disable=SC2016  # runs in the container
    docker exec "$APP" sh -c 'for p in /proc/[0-9]*/comm; do [ "$(cat "$p" 2> /dev/null)" = sshd ] && exit 0; done
      exit 1' 2> /dev/null && { echo yes; return; }
    sleep 1
  done
  echo no
}
# pw_stopped LABEL BEFORE: the start with no admin password (got and log its wait's answer and its log) stopped as the
# gate's other stops do (D503-665): its line, on stdout alone; the note with that line's reason; only the stand-in's
# stopped page answers, so on-call finds both; nothing installed, and the volume as BEFORE but the note.
pw_stopped() {
  assert_eq "$1: the start stops and waits (D503-665)" "gate-stop" "$got"
  assert_contains "... with the line that names the variable" "$log" "$PW_LINE"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED gibbon: GIBBON_PASSWORD is empty')"
  # shellcheck disable=SC2016  # runs in the container
  assert_eq "... the note: its keys, kind=password (D503-910), and the line's reason" "reason since from to kind last_good |password|1|1 $PW_WORDS" \
    "$(note_keys) $(on_volume 'sed -n "s/^reason=//p" /v/.clouve-state/needs-attention')"
  serves_standin "... only the stand-in's stopped page answers on port 80, with its X-Clouve-Standin header"
  assert_eq "... the clouve-ops sshd runs, so the AI Assistant can read the note" "yes" "$(sshd_runs)"
  assert_eq "... and installs nothing" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_eq "... the volume is as it was but the note" "$2" "$(volume_but_note)"
}

# --- no-password ----------------------------------------------------------------------
case_no_password() {
  local before got log
  echo "no-password: a first start with GIBBON_PASSWORD empty"
  new_site no-password || { fail "no-password: the site's volume and database"; return; }
  before="$(volume_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a first start with no password" "$before"
  assert_eq "the record's folder holds only the note" "0:700 needs-attention " "$(record_state)"
  assert_eq "no gibbon table" "0" "$(gibbon_tables)"
}

# --- the cuts -------------------------------------------------------------------------
# case_cut CASE TEXT DELAY WHAT LATER: kills the first start DELAY seconds after the line holding TEXT and checks that
# the log has no LATER yet; or, with TEXT @first-table, kills it while a statement of auto.php's waits on the hold
# (above) and checks that some gibbon tables and no person were there. Then a start with no password, then two
# starts. The log is followed, not polled, so a DELAY of 0 kills within a fraction of a second of TEXT. Only lines
# that bash prints (install.sh's, the entrypoint's, the after-auto stand-in's) can mark a point: auto.php's come at
# its end.
case_cut() {
  local name="$1" text="$2" delay="$3" what="$4" later="$5" log got before tables
  echo "$name: the first start killed $what"
  new_site "$name" || { fail "$name: the site's volume and database"; return; }
  if [ "$text" = @first-table ]; then
    hold_at_first_table || { fail "$name: the database answers for the hold"; return; }
    START_ENV=(-e CLOUVE_READY_DATABASE=off)
  fi
  start_app || { fail "$name: the first start"; START_ENV=(); return; }
  START_ENV=()
  if [ "$text" = @first-table ]; then
    if ! held_and_waiting; then
      fail "$name: a statement of auto.php's waits on the hold"; sed 's/^/    hold: /' "$HOLD_OUT"
      app_log | tail -n 20 | sed 's/^/    /'
      release_hold; return
    fi
    assert_eq "while it installs, only the stand-in's set-up page answers on port 80 (d6 m3, WORDS 34)" \
      "200 gibbon 1 503" "$(standin_page "Gibbon is being set up")"
    docker kill "$APP" >/dev/null 2>&1
    tables="$(gibbon_tables)"
    pass "the start was killed $what (a statement of auto.php's waited on the hold)"
    if [ "${tables:-0}" -ge 1 ] 2>/dev/null; then pass "... with some gibbon tables made ($tables)"; else
      fail "... with some gibbon tables made"; echo "       actual: ${tables:-none}"; fi
    assert_eq "... and no person yet (auto.php adds the admin at its end)" "0" "$(people)"
    release_hold
  else
    if ! wait_for_line "$text" 600; then
      fail "$name: the install reached the cut point"; app_log | tail -n 20 | sed 's/^/    /'; return
    fi
    START_MOUNTS=()
    [ "$delay" = 0 ] || sleep "$delay"
    docker kill "$APP" >/dev/null 2>&1
    # docker kill returns once the signal is sent; after docker wait the log is whole (D503-1388)
    docker wait "$APP" >/dev/null 2>&1
    whole_log "$APP"; log="$DOCKER_LOG"
    if grep -qF -- "$later" <<< "$log"; then fail "the start was killed $what (the log already has \"$later\")"; else
      pass "the start was killed $what"; fi
  fi
  assert_eq "the record holds installing after the kill" "0:700 installing " "$(record_state)"
  assert_eq "... and no version marker: it comes after the install" "no" \
    "$(on_volume '[ -e /v/clouve/installed ] && echo yes || echo no')"
  quiet_db
  tables="$(gibbon_tables)"
  echo "    gibbon tables after the kill: $tables"

  before="$(volume_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a start with no password" "$before"
  assert_eq "... the record keeps installing, beside the note" "0:700 installing needs-attention " "$(record_state)"
  assert_eq "... the tables are as they were" "$tables" "$(gibbon_tables)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the next start: $got"
  assert_eq "the next start finishes" "done" "$got"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "... installs again" "1" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_contains "... and auto.php finishes" "$log" "Installer Finished!!!"
  assert_serves "the site serves"
  assert_eq "one admin" "1" "$(sql "SELECT COUNT(*) FROM gibbonPerson WHERE username = 'sample_admin'")"
  assert_eq "the version marker is there" "yes" \
    "$(on_volume "[ -f /v/clouve/installed/$GIBBON_VERSION ] && echo yes || echo no")"
  assert_eq "the record holds installed only, root's" "0:700 installed " "$(record_state)"
  if docker exec -u www-data "$APP" sh -c ': > /var/www/html/.clouve-state/installing' 2>/dev/null; then
    fail "www-data can't write in the record's folder"; else pass "www-data can't write in the record's folder"; fi
  if docker exec -u www-data "$APP" rmdir /var/www/html/.clouve-state 2>/dev/null; then
    fail "www-data can't remove the record's folder (it holds installed)"
  else
    pass "www-data can't remove the record's folder (it holds installed)"
  fi

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a third start finishes" "done" "$got"
  assert_eq "... doesn't install again" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_eq "... and writes last-good" "0:700 installed last-good " "$(record_state)"
  assert_serves "the site still serves"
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
  assert_eq "... no STOPPED line, nothing but signal lines on stdout, and only the writer holds it (D503-570)" \
    "0 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED gibbon: ')"
  sql "UPDATE gibbonSetting SET value = 'kept' WHERE scope = 'System' AND name = 'organisationNameShort'"
  docker exec -u www-data "$APP" sh -c 'echo kept > /var/www/html/uploads/clouve-cut-test'
  tables="$(gibbon_tables)"
  echo "    gibbon tables: $tables"
  assert_eq "the record holds installed" "0:700 installed " "$(record_state)"
  assert_serves "the site serves"

  kept() {
    assert_eq "$1: the setting is there" "kept" \
      "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'organisationNameShort'")"
    assert_eq "$1: as many gibbon tables as before" "$tables" "$(gibbon_tables)"
    assert_eq "$1: the uploaded file is there" "kept" "$(on_volume 'cat /v/uploads/clouve-cut-test')"
    assert_eq "$1: installs nothing" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
    assert_eq "$1: removes nothing" "0" "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  }
  # stopped LABEL [GONE [restore]]: the start logged the STOPPED line for GONE (config.php by default) and the note,
  # and only the stand-in answers.
  stopped() {
    assert_eq "$1: the start stops and waits" "gate-stop" "$got"
    assert_contains "$1: ... with the STOPPED line, which names what is gone and what support does (d6 m4)" "$log" \
      "$(stop_line "${2:-$GONE_CONFIG}" "${3:-}")"
    assert_eq "$1: ... the note's keys" "reason since from to kind last_good |repair|1|1" "$(note_keys)"
    assert_eq "$1: ... the STOPPED line on stdout alone, nothing but signal lines there, only the writer holds it (D503-570)" \
      "1 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED gibbon: ')"
    serves_standin "$1: ... and only the stand-in's stopped page answers on port 80"
    kept "$1"
  }

  docker exec -u www-data "$APP" mv /var/www/html/clouve /var/www/html/clouve-moved
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "clouve/ moved away: the start finishes" "done" "$got"
  kept "clouve/ moved away"
  assert_serves "clouve/ moved away: the site serves"
  assert_eq "... the marker is back" "yes" "$(on_volume "[ -f /v/clouve/installed/$GIBBON_VERSION ] && echo yes || echo no")"
  assert_eq "... and last-good is written" "0:700 installed last-good " "$(record_state)"

  docker exec -u www-data "$APP" sh -c 'cd /var/www/html && mv .clouve-state .x &&
    mkdir .clouve-state && echo forged > .clouve-state/installing'
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a forged record of www-data's, root's renamed away: the start finishes" "done" "$got"
  assert_contains "... moves the forged folder aside" "$log" "so it is moved aside to .clouve-state.aside-"
  assert_contains "... finds the site installed and records it" "$log" \
    "[clouve-start] Recorded that Gibbon is installed on this volume (/var/www/html/.clouve-state/installed)"
  assert_eq "... and warns once that the renamed folder looks like the state folder (WORDS 37)" "1" "$(grep -cxF \
    "[clouve-start] /var/www/html/.x looks like Gibbon's state folder under another name. It isn't read; a new one was made at /var/www/html/.clouve-state. Support can remove the old one." \
    <<< "$log")"
  kept "a forged record"
  assert_serves "a forged record: the site serves"

  # conf_print: config.php's owner, group, mode and the checksum of its database lines (never the text, which holds
  # the database password; the repair makes a new guid, so that line differs).
  conf_print() { docker exec -u 0 "$APP" sh -c 'stat -c "%U:%G %a" /var/www/html/config.php && grep "^\$database" /var/www/html/config.php | md5sum' 2>&1 | tr '\n' ' '; }
  local conf_was out r block
  conf_was="$(conf_print)"
  docker exec -u www-data "$APP" rm -f /var/www/html/config.php
  assert_eq "config.php removed while Apache runs: GET / goes to the web installer" "installer/install.php" \
    "$(where_to | grep -o 'installer/install.php')"
  assert_eq "... which answers 403" "403" "$(code /installer/install.php)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "config.php removed, root's record says installed"
  since="$(note_since)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "the start after it"
  assert_eq "the start after it: the note keeps the first stop's time" "$since" "$(note_since)"

  # Support's repair (d6 m4): INSTALL-GATE.md's command, as written, as root in the waiting container, then a restart.
  block="$(readme_repair_block)"
  r=0; out="$(docker exec -u 0 "$APP" bash -euc "$block" 2>&1)" || r=$?
  assert_eq "INSTALL-GATE.md's repair, run as written, puts config.php back" "0 1" \
    "$r $(grep -c '^\[clouve-repair\] config.php is back in /var/www/html' <<< "$out")"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "the start after the repair finishes" "done" "$got"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  kept "the repair"
  assert_serves "the repair: the site serves"
  # The settings are the site's again; the file is www-data's with mode 644, as Gibbon's installer writes it (the 755
  # it had before came from the image's chmod pass over the whole site at the install).
  assert_eq "... config.php has the site's database settings again, www-data's with mode 644" \
    "www-data:www-data 644 ${conf_was#* * }" "$(conf_print)"
  assert_eq "... and a new guid as Gibbon makes one" "1" \
    "$(docker exec -u 0 "$APP" grep -cE "^\\\$guid = '[a-km-z02-9]{9}-[a-km-z02-9]{4}-[a-km-z02-9]{4}-[a-km-z02-9]{4}-[a-km-z02-9]{11}';$" /var/www/html/config.php)"
  assert_eq "... the note is gone, and last-good written" "0:700 installed last-good " "$(record_state)"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/gibbon/installer/repair.sh 2>&1)" || r=$?
  assert_eq "repair.sh on an installed site changes nothing and says so" "1 1" \
    "$r $(grep -c 'there is nothing to put back' <<< "$out")"

  # The people gone: the stop says the restore, and repair.sh refuses.
  sql "RENAME TABLE gibbonPerson TO gibbonPerson_aside"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "gibbonPerson gone: the start stops and waits" "gate-stop" "$got"
  assert_contains "... and its line says the restore, dated (d5's sentence where no repair can)" "$log" \
    "$(stop_line "$GONE_PEOPLE" restore)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED gibbon: ')"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/gibbon/installer/repair.sh 2>&1)" || r=$?
  assert_eq "... repair.sh changes nothing and says the site needs the restore" "1 1" \
    "$r $(grep -c 'needs the restore from a backup' <<< "$out")"
  sql "RENAME TABLE gibbonPerson_aside TO gibbonPerson"

  docker exec -u www-data "$APP" rm -f /var/www/html/config.php
  docker exec -u www-data "$APP" sh -c 'cd /var/www/html && mv .clouve-state .y &&
    mkdir .clouve-state && echo forged > .clouve-state/installing'
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "config.php removed and a forged record"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "the start after it"
  assert_eq "the forged folder is aside, and root's new record holds only the note" "0:700 needs-attention " \
    "$(record_state)"
}

# --- runbook ------------------------------------------------------------------------
# readme_repair_block: the bash block in INSTALL-GATE.md's section "Putting back what a stop names".
readme_repair_block() {
  awk '/^### Putting back what a stop names$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/gibbon/image/installer/INSTALL-GATE.md"
}
readme_block() {
  awk '/^### A first install that was stopped part way$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/gibbon/image/installer/INSTALL-GATE.md"
}
case_runbook() {
  local log got block out r
  echo "runbook: a first install the 5.0.2 image started, killed while auto.php makes the tables"
  block="$(readme_block)"
  if [[ "$block" != *".clouve-state"* ]]; then fail "the runbook's section has its bash block"; return; fi
  new_site runbook || { fail "runbook: the site's volume and database"; return; }
  hold_at_first_table || { fail "runbook: the database answers for the hold"; return; }
  start_app "$OLD_IMAGE" || { fail "runbook: the first start"; release_hold; return; }
  if ! held_and_waiting; then
    fail "runbook: a statement of the 5.0.2 auto.php's waits on the hold"; sed 's/^/    hold: /' "$HOLD_OUT"
    app_log | tail -n 20 | sed 's/^/    /'
    release_hold; return
  fi
  docker kill "$APP" >/dev/null 2>&1
  echo "    the 5.0.2 start killed while auto.php made the tables: $(gibbon_tables) gibbon tables, $(people) person"
  release_hold
  quiet_db
  start_app "$OLD_IMAGE"
  got="$(wait_for_start 600)"
  echo "    the 5.0.2 image's next start: $got, GET / $(code /)"
  assert_eq "the 5.0.2 image wrote no record" "none" "$(record_state)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a start on this image stops and waits" "gate-stop" "$got"
  assert_contains "... with the STOPPED line, which names the people and the restore (no record says it finished)" \
    "$log" "$(stop_line "$GONE_PEOPLE" restore)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED gibbon: ')"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/gibbon/installer/repair.sh 2>&1)" || r=$?
  assert_eq "... repair.sh changes nothing there and points to these steps first" "1 1" \
    "$r $(grep -c "follow INSTALL-GATE.md's steps for a first install cut before 5.0.3" <<< "$out")"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_eq "... and leaves only the note" "0:700 needs-attention " "$(record_state)"
  serves_standin "... and only the stand-in's stopped page answers"
  assert_eq "the runbook's signs: config.php is there" "yes" "$(on_volume '[ -s /v/config.php ] && echo yes || echo no')"
  assert_eq "... but no person in the database" "0" "$(people)"

  if docker exec "$APP" bash -euc "$block"; then pass "the runbook's commands run as written, as root"; else
    fail "the runbook's commands run as written, as root"; fi
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the start after the commands: $got"
  assert_eq "the start after them finishes" "done" "$got"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_contains "... and auto.php finishes" "$log" "Installer Finished!!!"
  assert_serves "the site serves"
  assert_eq "one admin" "1" "$(sql "SELECT COUNT(*) FROM gibbonPerson WHERE username = 'sample_admin'")"
  assert_eq "the record holds installed, and the note is gone" "0:700 installed " "$(record_state)"
}

# --- window (D503-275) ----------------------------------------------------------------
# staff_of_admin: the admin's gibbonStaff rows (person 1), as type lines, or none.
staff_of_admin() { local t; t="$(sql "SELECT type FROM gibbonStaff WHERE gibbonPersonID = 1" | tr '\n' ' ' | sed 's/ $//')"; echo "${t:-none}"; }
# install_settings: the settings auto.php writes after createUser that gibbon.sql ships with other values, scope:name=value.
install_settings() {
  sql "SELECT CONCAT(scope, ':', name, '=', value) FROM gibbonSetting WHERE (scope = 'System' AND name IN
    ('absolutePath', 'systemName', 'organisationName', 'organisationEmail', 'country', 'currency', 'timezone'))
    OR (scope = 'Finance' AND name = 'email') ORDER BY scope, name" | tr '\n' '|'
}
# What a finished install with start_app's settings holds (auto.php's parsePostInstallSettings, from its environment).
WINDOW_SETTINGS="Finance:email=admin@example.invalid|System:absolutePath=/var/www/html|System:country=United States|\
System:currency=USD \$|System:organisationEmail=admin@example.invalid|System:organisationName=Sample School|\
System:systemName=Sample School|System:timezone=America/Los_Angeles|"
case_window() {
  local got log old_path n
  echo "window: a first install the 5.0.2 image started, cut after auto.php made the admin, before it marked them as \
staff and wrote the settings (D503-275)"
  # shellcheck disable=SC2016  # runs in the container
  old_path="$(docker run --rm --network none --entrypoint sh "$OLD_IMAGE" -c 'printf %s "$GIBBON_PATH"')"
  docker run --rm --network none --entrypoint cat "$OLD_IMAGE" "/clouve/$old_path/installer/auto.php" > "$SCRATCH/auto.php"
  n="$(grep -c '^\$installer->createUser(\$user);$' "$SCRATCH/auto.php")"
  [ "$n" = 1 ] || { fail "window: the 5.0.2 auto.php has its createUser line once (found $n)"; return; }
  sed -i 's|^\$installer->createUser(\$user);$|&\nfile_put_contents("/tmp/t-window", "at\\n"); sleep(900);|' "$SCRATCH/auto.php"
  chmod 644 "$SCRATCH/auto.php"
  new_site window || { fail "window: the site's volume and database"; return; }
  # An Education Kit site (D503-921): its integration settings on every start.
  ek_env || { fail "window: the Education Kit's bundle has its three integration SQL parts"; return; }
  START_MOUNTS=(-v "$SCRATCH/auto.php:/clouve/$old_path/installer/auto.php:ro")
  start_app "$OLD_IMAGE" || { fail "window: the first start"; START_MOUNTS=(); return; }
  START_MOUNTS=()
  local end=$((SECONDS + 900))
  until docker exec "$APP" test -f /tmp/t-window 2>/dev/null; do
    if (( SECONDS >= end )) || [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != true ]; then
      fail "window: the 5.0.2 auto.php reached its wait after createUser"; show_tail "the 5.0.2 start"; return
    fi
    sleep 1
  done
  docker kill "$APP" >/dev/null 2>&1
  quiet_db
  assert_eq "the kill came after createUser: one person" "1" "$(people)"
  assert_eq "... and before setPersonAsStaff: the admin isn't staff" "none" "$(staff_of_admin)"
  assert_eq "... and before the settings: absolutePath is gibbon.sql's" "" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'absolutePath'")"
  start_app "$OLD_IMAGE"
  got="$(wait_for_start 900)"
  echo "    the 5.0.2 image's next start: $got, GET / $(code /)"
  assert_eq "the 5.0.2 image wrote no record" "none" "$(record_state)"
  assert_eq "on 5.0.2 the admin is still not staff" "none" "$(staff_of_admin)"
  assert_eq "... and the site has no Moodle view, and gibbon.sql's school years (D503-921)" \
    "0 2025-2026 Current|2026-2027 Upcoming|" "$(views_made) $(school_years)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "this image's start: $got"
  assert_eq "a start on this image finishes" "done" "$got"
  assert_contains "... records the site" "$log" "Recorded that Gibbon is installed on this volume"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_serves "... serves"
  assert_eq "... the admin is marked as teaching staff" "Teaching" "$(staff_of_admin)"
  assert_eq "... the install's settings are written" "$WINDOW_SETTINGS" "$(install_settings)"
  assert_eq "... the school years are set as school-year.sh sets them from today's date (D503-921)" "$(want_years)" \
    "$(school_years)"
  assert_contains "... and the line that says what it finished says so" "$log" \
    "; the school years were set from today's date, as a first install sets them."
  assert_eq "... the Education Kit's three Moodle views and their marker are made (D503-921)" "3 yes" \
    "$(views_made) $(views_marker)"
  assert_eq "... one admin" "1" "$(sql "SELECT COUNT(*) FROM gibbonPerson WHERE username = 'sample_admin'")"
  assert_eq "... the record holds installed and last-good" "0:700 installed last-good " "$(record_state)"
  start_app
  got="$(wait_for_start 900)"
  assert_eq "a second start finishes" "done" "$got"
  assert_eq "... the admin has one staff row" "Teaching" "$(staff_of_admin)"
  assert_eq "... the settings are as they were" "$WINDOW_SETTINGS" "$(install_settings)"
  assert_eq "... and so are the school years" "$(want_years)" "$(school_years)"
  START_ENV=()
}

# --- the Moodle integration's views (D503-921) ---------------------------------------------------------------------
# ek_sql N: the Education Kit's GIBBON_INTEGRATION_SQL_N, from its bundle.
ek_sql() {
  python3 -I -c 'import sys, yaml
env = yaml.safe_load(open(sys.argv[1]))["services"]["gibbon"]["environment"]
sys.stdout.write(env["GIBBON_INTEGRATION_SQL_" + sys.argv[2]])' "$REPO/bundles/education-kit/clv-docker-compose.yml" "$1"
}
# ek_env: START_ENV for the Education Kit's integration settings, or 1 when its bundle doesn't have them.
ek_env() {
  local s1 s2 s3
  s1="$(ek_sql 1)" && s2="$(ek_sql 2)" && s3="$(ek_sql 3)" && [ -n "$s1" ] && [ -n "$s2" ] && [ -n "$s3" ] || return 1
  START_ENV=(-e ENABLE_MOODLE_INTEGRATION=true -e "GIBBON_INTEGRATION_SQL_1=$s1" -e "GIBBON_INTEGRATION_SQL_2=$s2"
    -e "GIBBON_INTEGRATION_SQL_3=$s3")
}
views_made() {
  sql "SELECT COUNT(*) FROM information_schema.views WHERE table_schema = 'gibbon' AND table_name IN ('moodleUser',
    'moodleCourse', 'moodleEnrolment')"
}
views_marker() { on_volume '[ -f /v/clouve/installed/.moodle-integration-setup ] && echo yes || echo no'; }
# school_years: the site's school years, "name status|..." in sequenceNumber order; want_years: what school-year.sh
# makes from gibbon.sql's years today (its plan, run in this image on this checkout's files).
school_years() { sql "SELECT name, status FROM gibbonSchoolYear ORDER BY sequenceNumber" | tr '\t\n' ' |'; }
want_years() {
  # shellcheck disable=SC2016  # runs in the container
  docker run --rm --network none -v "$REPO/apps/gibbon/image/installer:/ci:ro" --entrypoint bash "$APP_IMAGE" -c '
    . /ci/root-paths.sh; . /ci/install-gate.sh; . /ci/install-record.sh; . /ci/school-year.sh
    GIBBON_PACKAGE_PATH="/clouve/$GIBBON_PATH"
    school_year_plan "$(TZ=America/Los_Angeles date +%F)" <<< "$(_gb_shipped_school_years)" | cut -f2,3' |
    tr '\t\n' ' |'
}
case_views() {
  local got log
  echo "views: the Education Kit's Moodle views come from any start while their marker is missing (D503-921)"
  ek_env || { fail "views: the Education Kit's bundle has its three integration SQL parts"; return; }
  # A first install on this image whose integration SQL fails (a view of a table Gibbon hasn't), then the bundle's.
  new_site views || { fail "views: the site's volume and database"; return; }
  START_ENV=(-e ENABLE_MOODLE_INTEGRATION=true
    -e "GIBBON_INTEGRATION_SQL_1=CREATE OR REPLACE VIEW moodleUser AS SELECT username FROM noSuchTable;")
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "views: a first install whose integration SQL fails serves" "done" "$got"
  assert_contains "... and says the next start tries again" "$log" "  Continuing with startup. The next start tries again."
  assert_eq "... no view, no marker" "0 no" "$(views_made) $(views_marker)"
  ek_env
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "views: the next start, with the Education Kit's SQL, serves and installs nothing" "done 0" \
    "$got $(grep -c 'INITIALIZING Gibbon' <<< "$log")"
  assert_eq "... and makes the three views and their marker" "3 yes" "$(views_made) $(views_marker)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "views: a third start serves and doesn't run the SQL again" "done 1 0" \
    "$got $(grep -c 'Moodle integration already configured (marker file exists), skipping' <<< "$log") \
$(grep -c 'Executing SQL to create integration views' <<< "$log")"
  end_site
  # An Education Kit site whose first install the 5.0.2 image started, cut after auto.php ended (a stand-in over
  # school-year.sh waits, for that start alone), so before its school years and the integration SQL.
  printf '#!/bin/sh\necho "[test] school-year.sh stand-in: waiting"\nexec sleep 600\n' > "$SCRATCH/school-year.sh"
  chmod 755 "$SCRATCH/school-year.sh"
  new_site views502 || { fail "views: the 5.0.2 site's volume and database"; START_ENV=(); return; }
  START_MOUNTS=(-v "$SCRATCH/school-year.sh:/clouve/gibbon/installer/school-year.sh:ro")
  start_app "$OLD_IMAGE" || { fail "views: the 5.0.2 first start"; START_MOUNTS=(); START_ENV=(); return; }
  START_MOUNTS=()
  if ! wait_for_line "[test] school-year.sh stand-in: waiting" 900; then
    fail "views: the 5.0.2 first install reached school-year.sh"; show_tail "the 5.0.2 start"; START_ENV=(); return
  fi
  docker kill "$APP" >/dev/null 2>&1
  quiet_db
  assert_eq "views: the 5.0.2 cut came after auto.php (registerGibbonSupport written), before the views" "N 0" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'registerGibbonSupport'") $(views_made)"
  start_app "$OLD_IMAGE"
  got="$(wait_for_start 900)"
  assert_eq "views: the 5.0.2 image's next start serves it with no view" "done 0" "$got $(views_made)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "views: this image's start serves" "done" "$got"
  assert_contains "... records the site" "$log" "Recorded that Gibbon is installed on this volume"
  assert_eq "... and makes the three views and their marker" "3 yes" "$(views_made) $(views_marker)"
  START_ENV=()
}

# install-steps (D503-938): a first install whose school years or settings can't be written ends before the record,
# with its line, S/installing stays, and the next start installs again, with them. The school years: a stand-in over
# school-year.sh that fails, for one start. The settings: Gibbon's own Installer::setSetting, in a copy of the image's
# that fails for organisationHR alone, for one start, so auto.php is this image's as it is.
steps_record() { local r; r="$(record_state)"; echo "$(grep -qw installing <<< "$r" && echo installing) $(grep -qw installed <<< "$r" && echo installed)"; }
case_install_steps() {
  local got log ap n
  echo "install-steps: a first install whose school years or settings can't be written ends before the record (D503-938)"
  printf '#!/bin/sh\necho "[test] school-year.sh stand-in: failing" >&2\nexit 1\n' > "$SCRATCH/school-year-fail.sh"
  chmod 755 "$SCRATCH/school-year-fail.sh"
  new_site stepsyear || { fail "install-steps: the site's volume and database"; return; }
  START_MOUNTS=(-v "$SCRATCH/school-year-fail.sh:/clouve/gibbon/installer/school-year.sh:ro")
  start_app || { fail "install-steps: the first start"; START_MOUNTS=(); return; }
  START_MOUNTS=()
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "install-steps: a first install whose school-year.sh fails ends (status 1), S/installing, no record" \
    "exited 1|installing " "$got|$(steps_record)"
  assert_contains "... with its line" "$log" \
    "✗ Error: could not set the school years from the install date, so the install ends here. The next start installs again."
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "install-steps: the next start installs again and serves, recorded" "done 1| installed" \
    "$got $(grep -c 'INITIALIZING Gibbon' <<< "$log")|$(steps_record)"
  assert_eq "... with the school years set as school-year.sh sets them from today's date" "$(want_years)" "$(school_years)"
  end_site
  ap="$(docker run --rm --network none --entrypoint sh "$APP_IMAGE" -c 'printf %s "$GIBBON_PATH"')"
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" "/clouve/$ap/src/Install/Installer.php" > "$SCRATCH/Installer.php"
  # shellcheck disable=SC2016  # Gibbon's PHP, as Installer.php has it
  n="$(grep -c '^        error_log("Installer: set {\$name} in {\$scope} to {\$value}");$' "$SCRATCH/Installer.php")"
  assert_eq "install-steps: Gibbon's setSetting logs each setting in one line" "1" "$n"
  [ "$n" = 1 ] || return
  # shellcheck disable=SC2016  # Gibbon's PHP, as Installer.php has it
  sed -i 's|^        error_log("Installer: set {\$name} in {\$scope} to {\$value}");$|&\n        if ($name === "organisationHR") { return false; }|' "$SCRATCH/Installer.php"
  chmod 644 "$SCRATCH/Installer.php"
  new_site stepsset || { fail "install-steps: the second site's volume and database"; return; }
  START_MOUNTS=(-v "$SCRATCH/Installer.php:/clouve/$ap/src/Install/Installer.php:ro")
  start_app || { fail "install-steps: the second site's first start"; START_MOUNTS=(); return; }
  START_MOUNTS=()
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "install-steps: a first install whose auto.php can't write a setting ends (status 1), S/installing, no \
record" "exited 1|installing " "$got|$(steps_record)"
  assert_contains "... with auto.php's line" "$log" "Installer: settings failed, so the install ends here. The next start installs again."
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "install-steps: the next start installs again and serves, recorded" "done 1| installed" \
    "$got $(grep -c 'INITIALIZING Gibbon' <<< "$log")|$(steps_record)"
  assert_eq "... with the settings written (organisationHR 1, registerGibbonSupport N)" "1 N" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'organisationHR'") $(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'registerGibbonSupport'")"
  end_site
}

echo "Gibbon's install gate: $APP_IMAGE and $DB_IMAGE"
GIBBON_VERSION="$(gibbon_version)"
[ -n "$GIBBON_VERSION" ] || { echo "Can't read GIBBON_VERSION in $APP_IMAGE." >&2; exit 2; }
# mid-settings (D503-892; RV-KITRB1's probe rv-mid, 2026-12-21): a first install cut inside auto.php's settings loop,
# after absoluteURL and absolutePath, before systemName, its record removed, as a 5.0.2 start left none. With
# CLOUVE_READY_DATABASE=off this image's auto.php does what 5.0.2's does, so the cut needs no 5.0.2 image: a wait goes in
# before systemName's write, for that one start.
case_mid_settings() {
  local got log ap n
  echo "mid-settings: cut in auto.php's settings loop after absolutePath, no record, then a start on this image (D503-892)"
  ap="$(docker run --rm --network none --entrypoint sh "$APP_IMAGE" -c 'printf %s "$GIBBON_PATH"')"
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" "/clouve/$ap/installer/auto.php" > "$SCRATCH/auto-mid.php"
  n="$(grep -c '^        \$settingsFail = !\$installer->setSetting(\$key, \$value, \$scope) ?: \$settingsFail;$' "$SCRATCH/auto-mid.php")"
  assert_eq "mid-settings: auto.php writes the settings in one loop line" "1" "$n"
  [ "$n" = 1 ] || return
  sed -i 's|^        \$settingsFail = !\$installer->setSetting(\$key, \$value, \$scope) ?: \$settingsFail;$|        if ($key === "systemName") { file_put_contents("/tmp/t-window", "at\\n"); sleep(900); }\n&|' "$SCRATCH/auto-mid.php"
  chmod 644 "$SCRATCH/auto-mid.php"
  new_site midset || { fail "mid-settings: the site couldn't be set up"; return; }
  START_MOUNTS=(-v "$SCRATCH/auto-mid.php:/clouve/$ap/installer/auto.php:ro")
  START_ENV=(-e CLOUVE_READY_DATABASE=off)
  start_app || { fail "mid-settings: the first start"; START_MOUNTS=(); START_ENV=(); return; }
  START_MOUNTS=()
  START_ENV=()
  local end=$((SECONDS + 900))
  until docker exec "$APP" test -f /tmp/t-window 2>/dev/null; do
    if (( SECONDS >= end )) || [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != true ]; then
      fail "mid-settings: the wait in the settings loop was reached"; show_tail "first start"; return
    fi
    sleep 1
  done
  docker kill "$APP" >/dev/null 2>&1
  quiet_db
  assert_eq "mid-settings: the cut came after the admin's staff row" "Teaching" "$(staff_of_admin)"
  assert_eq "mid-settings: ... after absolutePath" "/var/www/html" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'absolutePath'")"
  assert_eq "mid-settings: ... before systemName, timezone and registerGibbonSupport" "Gibbon|Asia/Hong_Kong||" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name IN ('systemName', 'timezone', 'registerGibbonSupport') ORDER BY FIELD(name, 'systemName', 'timezone', 'registerGibbonSupport')" | tr '\n' '|')"
  on_volume 'rm -rf /v/.clouve-state'
  assert_eq "mid-settings: no record, as a 5.0.2 start left it" "none" "$(record_state)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "mid-settings: this image's start serves" "done" "$got"
  assert_contains "mid-settings: it records the site" "$log" "Recorded that Gibbon is installed on this volume"
  assert_contains "mid-settings: one line says what it finished" "$log" \
    "[clouve-start] Gibbon's first install, before 5.0.3, was cut before it finished, so this start finished it: "
  assert_eq "mid-settings: the install's settings are written (D503-275's Done when)" "$WINDOW_SETTINGS" "$(install_settings)"
}

# staff-removed (D503-892; RV-KITRB1's probe rv-staff, 2026-12-21): a finished site whose school removed the admin's
# staff row and set the timezone and statsCollection back to gibbon.sql's values, its record removed.
case_staff_removed() {
  local got log
  echo "staff-removed: a finished site whose school removed the admin's staff row and chose gibbon.sql's values; no record (D503-892)"
  new_site staffgone || { fail "staff-removed: the site couldn't be set up"; return; }
  start_app || { fail "staff-removed: the first start"; return; }
  got="$(wait_for_start 900)"
  assert_eq "staff-removed: the site installs" "done" "$got"
  [ "$got" = "done" ] || return
  sql "DELETE FROM gibbonStaff WHERE gibbonPersonID = 1"
  sql "UPDATE gibbonSetting SET value = 'Asia/Hong_Kong' WHERE scope = 'System' AND name = 'timezone'"
  sql "UPDATE gibbonSetting SET value = 'Y' WHERE scope = 'System' AND name = 'statsCollection'"
  docker stop -t 30 "$APP" >/dev/null 2>&1
  on_volume 'rm -rf /v/.clouve-state'
  assert_eq "staff-removed: no record, as a 5.0.2 start left it" "none" "$(record_state)"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "staff-removed: this image's start serves" "done" "$got"
  assert_contains "staff-removed: it records the site" "$log" "Recorded that Gibbon is installed on this volume"
  assert_eq "staff-removed: the school's removal of the staff row stays" "none" "$(staff_of_admin)"
  assert_eq "staff-removed: the school's timezone and statsCollection stay" "Asia/Hong_Kong|Y|" \
    "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name IN ('timezone', 'statsCollection') ORDER BY name DESC" | tr '\n' '|')"
  assert_eq "staff-removed: no line says the first install was cut" "0" "$(grep -c "was cut before it finished" <<< "$log")"
}

need_db=false
for c in "${CASES[@]}"; do [ "$c" = unit ] || need_db=true; done
if [ "$need_db" = true ]; then nd_shaper_ready || exit 2; fi
for c in "${CASES[@]}"; do
  START_ENV=()
  case "$c" in
    unit) case_unit ;;
    no-password) case_no_password; end_site ;;
    copy) case_cut copy "Copying Gibbon package from" 1 "while the code is copied" "Executing auto.php"; end_site ;;
    database) case_cut database @first-table 0 "while auto.php makes the tables" ""; end_site ;;
    after-auto)
      printf '#!/bin/sh\necho "[test] school-year.sh stand-in: waiting"\nexec sleep 600\n' > "$SCRATCH/school-year.sh"
      chmod 755 "$SCRATCH/school-year.sh"
      START_MOUNTS=(-v "$SCRATCH/school-year.sh:/clouve/gibbon/installer/school-year.sh:ro")
      case_cut after-auto "[test] school-year.sh stand-in: waiting" 0 "after auto.php, before the record says \
installed" "Marking installed version"; end_site ;;
    finished) case_finished; end_site ;;
    window) case_window; end_site ;;
    mid-settings) case_mid_settings; end_site ;;
    staff-removed) case_staff_removed; end_site ;;
    runbook) case_runbook; end_site ;;
    views) case_views; end_site ;;
    install-steps) case_install_steps ;;
  esac
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
