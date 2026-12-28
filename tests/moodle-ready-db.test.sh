#!/bin/bash
# ============================================================================
# Moodle's ready-made database: a new site gets from it exactly what Moodle's own installer makes, sooner, no two sites
# share a key, and every start that can't use it installs the way it did before (release 5.0.6)
# ============================================================================
# A first install used to have Moodle's installer make 499 tables and 12,000 rows one by one, most of the install's time
# on the listing's MySQL. The image now carries the result, moodle-ready.sql.gz, without any value of a site's own, and
# its record, moodle-ready.json (apps/moodle/ready-db/make.sh makes both; installer/ready-db.sh says when a start uses
# them; installer/ready-site.php makes each site's own values with Moodle's functions).
#
# Cases (default: all but time). Each installs sites of its own, and several run side by side.
#   record        the image's file, record and scripts are this checkout's; the record names the image's Moodle, its code, its
#                 MySQL series, the file and what is in it. It fails when Moodle was moved on and make.sh wasn't run.
#   make          make.sh gives the same file again, byte for byte.
#   make-refuses  an installer that also makes a procedure and an event, which the file can't hold: make.sh names them and
#                 writes nothing.
#   mark          mark.py on small made-up installs: it takes out what is a site's own, and stops at a value it doesn't
#                 know, one of the wrong kind, one that is missing and a line that the file must not have.
#   usable        ready_db_usable in the image, on a stand-in database: yes only when everything fits, and for each thing
#                 that doesn't, one line with the reason; nothing is written.
#   step          install.sh with stand-ins for Moodle's PHP, the load and the check: each step in its order, as the user it has
#                 to be, with the passwords it needs and no other, on no command line and in no environment; what a step
#                 leaves running is ended; a step that fails or runs out of time ends the install there; anything but
#                 "ready" for an argument does nothing.
#   checked       ready_db_checked, on a stand-in database: yes only for a dump that was read to its end without a marker, a
#                 site with an identifier that counts as installed, and files that could all be read and hold no marker. A
#                 search of the files that hangs ends at its limit.
#   load          ready_db_load on a real MySQL: all of it; status not 0 and nothing written over for a table that is there
#                 already, a file cut short, a load that leaves some tables full, some empty and some missing, a value too
#                 long for its column, a table or row too few, connections that are lost between two statements, and a load
#                 past its limit, which the count of tables and rows shares. When it returns, none of its clients still runs.
#                 While it runs, mysql alone has the password in its environment, and no command line has it.
#   load-orphans  the shell that runs ready_db_load ended with KILL, on stand-in clients that hang: every client ends with it,
#                 also when it was started but not yet tied to that shell.
#   same          two sites with the same details, one from the file and one with CLOUVE_READY_DATABASE=off: every table
#                 definition, row and stored file is the same but for what tests/lib/compare-installs-moodle.json lists
#                 (tests/lib/compare-installs.py). Then both are used: sign in, a course, an LTI tool, cron once, Moodle's own
#                 checks, and a restart. A third site, from the same file as the first, shares no key, key name, salt,
#                 identifier, password hash or task time with it. On that one ready-site.php then has to refuse a site
#                 in use, and names and passwords that Moodle's installer doesn't take, and to write nothing.
#   odd           the same comparison with quotes, $, a backslash, %, an emoji and Arabic in the names and the password, and with
#                 the MySQL server and PHP in another time zone.
#   bad-email     an email address that Moodle's installer doesn't take: both ways refuse it, and the start ends as before.
#   defaults, ip, localhost  the same with only the address and the password set, and for two hosts that can't be in an email
#                 address.
#   refused-http, refused-series, refused-code, refused-damaged  real first installs that can't use the file. Each is a
#                 working site made by Moodle's own installer.
#   other-table   a database that holds a table of something else: the site installs from the file and the table stays.
#   load-fails    a load that fails with some tables full, some empty and some missing: the same start clears it and
#                 Moodle's own installer makes the site.
#   load-cut      the start killed during the load (a root session in the database holds it there): the next start clears
#                 what is left and Moodle's own installer makes the site.
#   load-stop     the container asked to stop during the load: it ends, and neither the redo nor Moodle's own installer
#                 begins. The next start does both.
#   stop-fails    the container asked to stop during a load that then fails: it ends there, and the redo doesn't begin.
#   stop-late     the container asked to stop near the end of a first start, and of the next one: each ends there with
#                 status 0, before Apache starts, and the start after them serves the site.
#   load-frozen   the container frozen in the middle of the load, as when its node is lost: no lock is left behind, and the
#                 next start installs the site.
#   site-cut      the start killed inside ready-site.php, with the admin already made: as load-cut.
#   site-fails, site-hangs  ready-site.php failing, and going on past its limit: as load-fails. The failing one leaves a
#                 process of www-data's, which has ended before root clears the site.
#   site-marker, site-file, site-identifier, site-unfinished  ready-site.php ending well while a marker is left in the
#                 database or in a file, or the site has no identifier, or doesn't count as installed: as load-fails.
#   site-stamps   one of the four stamps for marking a PDF isn't the image that the file's row names: as load-fails.
#   not-cleared   a failed install whose tables can't all be removed: the start ends, and nothing is installed over them.
#                 Once the odd table is gone, the next start installs the site.
#   limit         the set-up's limit passing during the load: the start stops as it does in Moodle's own installer, and
#                 doesn't go on to that installer.
#   time          only when it is named: both ways side by side at the listing's limits (MySQL 0.5 CPU and 2 GB, Moodle 1
#                 and 2), and the database step has to be at least 60% shorter. Run it on a quiet machine.
# "A working site" is: DONE!, Moodle (not the stand-in) on port 80, S/installed and no S/installing, the scheduled tasks as
# the code has them, and one line that says which way it was installed.
#
# Usage: bash tests/moodle-ready-db.test.sh [--image moodle=<ref>] [--image moodle-mysql=<ref>] [--image mysql-other=<ref>]
#        [<case>...]
# The images default to r0.clv.zone/e2eorg/moodle:latest and moodle-mysql:latest (./build.sh moodle first), and
# mysql-other to mirror.gcr.io/library/mysql:9. Containers, volumes and networks are named
# ${MOODLE_READY_TEST_PREFIX:-mrd}-<pid>-<case>-..., and everything the run makes is removed at its end. Every docker run
# takes HOG_CPUSET's cores when it is set. MOODLE_READY_TEST_SITES is how many sites run at once (default 8, about 0.7 GB
# each). Needs Docker and python3. About 8 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
INSTALLER="$REPO/apps/moodle/image/installer"
MAKE="$REPO/apps/moodle/ready-db"
IN=/clouve/moodle/installer

APP_IMAGE=r0.clv.zone/e2eorg/moodle:latest
DB_IMAGE=r0.clv.zone/e2eorg/moodle-mysql:latest
OTHER_IMAGE=mirror.gcr.io/library/mysql:9
ALL=(record mark usable step checked load load-orphans make make-refuses same odd defaults ip localhost bad-email refused-http refused-series refused-code refused-damaged
  other-table load-fails load-cut load-stop stop-fails stop-late load-frozen site-cut site-fails site-hangs site-marker site-file site-stamps site-identifier
  site-unfinished not-cleared limit)
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        moodle=?*) APP_IMAGE="${2#moodle=}" ;;
        moodle-mysql=?*) DB_IMAGE="${2#moodle-mysql=}" ;;
        mysql-other=?*) OTHER_IMAGE="${2#mysql-other=}" ;;
        *) echo "--image takes moodle=<ref>, moodle-mysql=<ref> or mysql-other=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    time) CASES+=("$1") ;;
    *)
      if ! grep -qxF -- "$1" < <(printf '%s\n' "${ALL[@]}"); then
        sed -n 's/^# \{0,1\}//; /^Usage:/,/^each/p' "${BASH_SOURCE[0]}" >&2
        exit 2
      fi
      CASES+=("$1") ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=("${ALL[@]}")
if ! command -v docker > /dev/null 2>&1 || ! docker info > /dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
for image in "$APP_IMAGE" "$DB_IMAGE"; do
  docker image inspect "$image" > /dev/null 2>&1 || { echo "No image $image on this machine." >&2; exit 2; }
done
nd_shaper_ready || exit 2

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; : > "$SCRATCH/failed"; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

PREFIX="${MOODLE_READY_TEST_PREFIX:-mrd}-$$"
SCRATCH="$(mktemp -d)" || exit 2
chmod 755 "$SCRATCH"
# Made-up passwords. They go to docker by name, from the environment, so no command line has them.
export MYSQL_PASSWORD=sample-db-password MYSQL_ROOT_PASSWORD=sample-root-password DB_PASSWORD=sample-db-password
# shellcheck disable=SC2016  # sh -c's own
IMAGE_ENV="$(docker run --rm --network none --entrypoint sh "$APP_IMAGE" -c 'echo "$MOODLE_RELEASE $MOODLE_PATH"')"
read -r MOODLE_RELEASE MOODLE_PATH <<< "$IMAGE_ENV"
[ -n "$MOODLE_PATH" ] || { echo "$APP_IMAGE doesn't say which Moodle it has." >&2; exit 2; }
PACKAGE="/clouve/$MOODLE_PATH"

READY_LINE='[clouve-start] Moodle was installed from the ready-made database.'
OWN_LINE='[clouve-start] Moodle was installed by its own installer.'
FALLBACK_LINE="[clouve-start] Moodle couldn't be installed from the ready-made database, so what that left is removed and Moodle's own installer runs."
CUT_LINE="[clouve-start] Moodle's first install on this volume was cut off"
FIRST_LINE='Executing Moodle CLI installer at '
LOAD_LINE='Loading the ready-made database ...'
LAST_LINE='Moodle installation completed successfully!'
no_line() { echo "[clouve-start] Moodle's ready-made database isn't used: $1. Moodle's own installer makes the database."; }
# field KEY: KEY of this checkout's record.
field() { python3 -Ic 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$INSTALLER/moodle-ready.json" "$1" 2> /dev/null; }
TABLES="$(field tables)"
ROWS="$(field rows)"

# --- a site ------------------------------------------------------------------------------------------------------
# Each case runs in a shell of its own, with the sites it makes in RUNS. new_site and use_site set RUN, APP and DB.
RUNS=() RUN='' APP='' DB=''
use_site() { RUN="$PREFIX-$1" APP="$PREFIX-$1-app" DB="$PREFIX-$1-db"; }
cleanup() {
  local run
  for run in ${RUNS[@]+"${RUNS[@]}"}; do
    docker unpause "$run-frozen" > /dev/null 2>&1
    docker rm -f -v "$run-app" "$run-frozen" "$run-db" > /dev/null 2>&1
    docker network rm "$run-net" > /dev/null 2>&1
    docker volume rm -f "$run-html" "$run-data" > /dev/null 2>&1
  done
}
dock() { docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} "$@"; }
# new_site NAME: two empty disks for Moodle, and a new MySQL. DB_OPTS: more docker run options for it.
DB_OPTS=() SITE_DB_IMAGE="$DB_IMAGE"
new_site() {
  use_site "$1"
  RUNS+=("$RUN")
  docker network create "$RUN-net" > /dev/null || return 1
  nd_make_new_disk "$RUN-html" "$RUN" html && nd_make_new_disk "$RUN-data" "$RUN" data || return 1
  dock -d --name "$DB" --network "$RUN-net" --network-alias moodle-db -e MYSQL_DATABASE=moodle -e MYSQL_USER=moodle \
    -e MYSQL_PASSWORD -e MYSQL_ROOT_PASSWORD ${DB_OPTS[@]+"${DB_OPTS[@]}"} "$SITE_DB_IMAGE" > /dev/null
}
# start_app [docker run options...]: the Moodle container on the site's disks, made again as a cluster does after a restart.
# Its host is the container's own name in the network, so it has an address. Moodle's cron is held off in every one, so it
# can't write to a site while it is read. The settings that have a value here are set; the address always is.
HOST=learn.example.test ADDRESS=https://learn.example.test
SCHOOL="Sample School" SHORT=Sample FULL="Ada Lovelace" LOGIN=Ada_Lovelace EMAIL=admin@example.com ZONE=Asia/Riyadh
export MOODLE_PASSWORD='Sample-Admin-1!'
APP_OPTS=()
printf '#!/bin/sh\nexit 0\n' > "$SCRATCH/no-cron.sh"
chmod 755 "$SCRATCH/no-cron.sh"
start_app() {
  local named=() pair
  for pair in "MOODLE_SITE_NAME=$SCHOOL" "MOODLE_SHORTNAME=$SHORT" "MOODLE_FULLNAME=$FULL" "MOODLE_USERNAME=$LOGIN" \
    "MOODLE_EMAIL=$EMAIL" "MOODLE_TIMEZONE=$ZONE"; do
    [ -z "${pair#*=}" ] || named+=(-e "$pair")
  done
  docker rm -f "$APP" > /dev/null 2>&1
  dock -d --name "$APP" --network "$RUN-net" --network-alias "$HOST" -e MOODLE_HOST=moodle -e DB_HOST=moodle-db -e DB_NAME=moodle \
    -e DB_USER=moodle -e DB_PASSWORD -e "MOODLE_URL=$ADDRESS" -e MOODLE_PASSWORD ${named[@]+"${named[@]}"} \
    -v "$RUN-html:/var/www/html" -v "$RUN-data:/var/moodledata" -v "$SCRATCH/no-cron.sh:$IN/moodle-cron.sh:ro" ${APP_OPTS[@]+"${APP_OPTS[@]}"} "$@" "$APP_IMAGE" > /dev/null
}
running() { [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2> /dev/null)" = true ]; }
# wait_for_line TEXT SECONDS: until a line of the app's log holds TEXT.
# docker logs: followed until the line is there
wait_for_line() { grep -m1 -qF -- "$1" < <(timeout "$2" docker logs -f "$APP" 2>&1); }
# wait_for_start [SECONDS]: until DONE!, a STOPPED line or the container's end, and sets GOT (done, stopped, exited <code>
# or timeout) and LOG, the whole log (docker_log_caught_up where the container still runs).
GOT='' LOG=''
wait_for_start() {
  local end=$((SECONDS + ${1:-900}))
  GOT=timeout
  while ((SECONDS < end)); do
    # docker logs: read again below, once it has caught up
    LOG="$(docker logs "$APP" 2>&1)"
    if grep -qxF 'DONE!' <<< "$LOG"; then GOT="done"; break; fi
    if grep -qF '[clouve-start] STOPPED moodle: ' <<< "$LOG"; then GOT=stopped; break; fi
    if ! running; then GOT="exited $(docker inspect -f '{{.State.ExitCode}}' "$APP" 2> /dev/null)"; break; fi
    sleep 1
  done
  if running; then
    if docker_log_caught_up "$APP" "" 60; then LOG="$DOCKER_LOG"; else GOT="log-lag after $GOT"; fi
  else
    # docker logs: of a container that has ended, so all of it
    LOG="$(docker logs "$APP" 2>&1)"
  fi
}
lines() { grep -cF -- "$1" <<< "$LOG"; }
in_db() { MYSQL_PWD="$MYSQL_PASSWORD" docker exec -i -e MYSQL_PWD "$DB" "$@" 2> /dev/null; }
# Over TCP: the MySQL image's first run answers on its socket alone while it sets the database up, then restarts.
# Its stdin is empty: docker exec -i would read what a grep is to look through, when sql stands in that grep's arguments.
sql() { in_db mysql -h127.0.0.1 -umoodle --default-character-set=utf8mb4 moodle -N -B -e "$1" < /dev/null; }
dbroot() { MYSQL_PWD="$MYSQL_ROOT_PASSWORD" docker exec -e MYSQL_PWD "$DB" mysql -h127.0.0.1 -uroot -N -B -e "$1" 2> /dev/null; }
db_up() {
  local end=$((SECONDS + 240))
  until [ "$(dbroot 'SELECT 1')" = 1 ]; do
    ((SECONDS < end)) || return 1
    sleep 1
  done
}
# Nothing when docker exec fails: it says so on stdout, where the number is.
moodle_tables() { sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'moodle' AND table_name LIKE 'mdl\\_%'" | grep -xE '[0-9]+'; }
# setting NAME [PLUGIN]: a value as Moodle stores it.
setting() {
  if [ -n "${2:-}" ]; then sql "SELECT value FROM mdl_config_plugins WHERE plugin = '$2' AND name = '$1'"; else
    sql "SELECT value FROM mdl_config WHERE name = '$1'"; fi
}
on_volume() { dock --rm --network none --entrypoint sh -v "$RUN-html:/v" "$APP_IMAGE" -c "$1" 2> /dev/null; }
record_state() { on_volume 'cd /v/.clouve-state && for f in installing installed; do [ ! -e $f ] || printf "%s " $f; done'; }
show_tail() { echo "    the log's last lines:"; tail -n 25 <<< "$LOG" | cut -c1-300 | sed 's/^/    | /'; }
# page PATH: the status that GET PATH answers with, and the stand-in's name when it is the stand-in.
page() {
  docker exec "$APP" curl -s -o /dev/null -D - -m 60 -H "Host: ${ADDRESS#*://}" "http://localhost$1" 2> /dev/null | tr -d '\r' |
    sed -n 's/^HTTP\/[0-9.]* \([0-9]*\).*/\1/p; s/^[Xx]-[Cc]louve-[Ss]tandin: \(.*\)/standin-\1/p' | tr '\n' ' '
}
# php_in SCRIPT [ARGUMENT...]: a PHP file of this test in the site's container, as www-data.
php_in() {
  docker exec -i -u www-data "$APP" sh -c 'cat > /tmp/test.php && exec php /tmp/test.php "$@"' _ "${@:2}" < "$1" 2>&1
}
# visit PASSWORD [PATH...]: signs in through Moodle's own form as LOGIN (tests/lib/moodle-browser.py).
visit() { printf '%s' "$1" | python3 -I "$SCRIPT_DIR/lib/moodle-browser.py" "$APP" "$ADDRESS" "${LOGIN:-admin}" "${@:2}"; }
# sites_time: a second for the installs' window, as compare-installs.py takes it.
sites_time() { date -u +%Y-%m-%dT%H:%M:%S; }
# working_site LABEL WAY FROM: after wait_for_start, a working site that was installed WAY (ready or own) since FROM,
# in seconds. DRAWN: the task times it drew.
DRAWN=''
working_site() {
  local tries=0 p tasks loads=0 want_ready=0 want_own=1
  if [ "$2" = ready ]; then want_ready=1 want_own=0; fi
  assert_eq "$1: the start gets to DONE!" "done" "$GOT"
  [ "$GOT" = "done" ] || { show_tail; return 1; }
  assert_eq "$1: the log says once which way it was installed ($2), and how long the database step took" \
    "$want_ready $want_own 1" "$(lines "$READY_LINE") $(lines "$OWN_LINE") $(grep -cE '^\[clouve-start\] Moodle was installed .* The database step took [0-9]+ s\.$' <<< "$LOG")"
  # The measuring tool reads these: from "Executing" (or the load) to "completed", which comes once, and last.
  [ "$2" = own ] || loads=1
  p="$(grep -nF -e "$FIRST_LINE" -e "$LOAD_LINE" -e "$LAST_LINE" -e "$FALLBACK_LINE" <<< "$LOG" | sed "s/^[0-9]*:\(...\).*/\1/" | tr '\n' ' ')"
  case "$p" in
    "Exe Moo ") tries=0 ;;
    "Exe Loa Moo ") tries=1 ;;
    "Exe [cl Exe Moo " | "Exe Loa [cl Exe Moo ") tries=fallback ;;
    *) tries="$p" ;;
  esac
  if [ "$2" = own ] && [ "$(lines "$FALLBACK_LINE")" = 1 ]; then loads=fallback; fi
  assert_eq "$1: the log has the lines that the step is timed by, in their order" "$loads" "$tries"
  tries=0
  p="$(page /)"
  # Apache starts just after the entrypoint's last line; until then nothing answers, or the stand-in does.
  while [[ "$p" != "200 " && "$p" != "303 " ]] && ((tries++ < 30)); do sleep 1; p="$(page /)"; done
  assert_eq "$1: Moodle answers, with two accounts, $TABLES tables, an identifier and the record installed" "yes 2 $TABLES 1 1 installed " \
    "$([[ "$p" == "200 " || "$p" == "303 " ]] && echo yes || echo "$p") $(sql 'SELECT COUNT(*) FROM mdl_user') $(moodle_tables) $(setting rolesactive) $(setting siteidentifier | grep -cE '^[0-9A-Za-z]{32}[^ ]+$') $(record_state)"
  assert_eq "$1: no value was left out, in the database or in moodledata" "0 0" \
    "$(in_db mysqldump -h127.0.0.1 -umoodle --no-tablespaces moodle | grep -cF CLOUVE-PER-SITE) $(docker exec "$APP" grep -rlaF CLOUVE-PER-SITE /var/moodledata | wc -l)"
  tasks="$(php_in "$SCRIPT_DIR/lib/moodle-ready-tasks.php" /var/www/html "$3" "$(date +%s)")"
  DRAWN="${tasks##* }"
  assert_eq "$1: every scheduled task is as its code has it, and its first run follows" "1 yes" \
    "$(wc -l <<< "$tasks") $([[ "$tasks" =~ ^[1-9][0-9]+\ [1-9][0-9]+\ [0-9,]+$ ]] && echo yes || head -n 5 <<< "$tasks")"
}

# --- holding a statement of the site's user ------------------------------------------------------------------------
# hold_at_first_table starts, in the background, a root session that waits inside MySQL for the first mdl_ table and then
# takes FLUSH TABLES WITH READ LOCK (tests/gibbon-ready-db.test.sh has the same). The load's next statement waits on that
# lock until release_hold ends the session.
HOLD_PID='' HOLD_ID='' HOLD_OUT=''
hold_at_first_table() {
  db_up || return 1
  HOLD_OUT="$SCRATCH/hold-${RUN##*-}.out"
  : > "$HOLD_OUT"
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" docker exec -i -e MYSQL_PWD "$DB" mysql -h127.0.0.1 -uroot -N -B --unbuffered > "$HOLD_OUT" 2>&1 << 'SQL' &
CREATE DATABASE apps_ready_hold;
DELIMITER //
CREATE PROCEDURE apps_ready_hold.first_table(IN secs INT)
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE t0 DATETIME(3) DEFAULT NOW(3);
  WHILE n = 0 AND TIMESTAMPDIFF(SECOND, t0, NOW(3)) < secs DO
    SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'moodle' AND table_name LIKE 'mdl%';
    IF n = 0 THEN DO SLEEP(0.002); END IF;
  END WHILE;
  IF n = 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'no mdl_ table came'; END IF;
END//
DELIMITER ;
CALL apps_ready_hold.first_table(600);
FLUSH TABLES WITH READ LOCK;
SELECT CONCAT('held ', CONNECTION_ID());
DO SLEEP(1200);
SQL
  HOLD_PID=$!
}
# held_and_waiting: until the session holds the lock and a statement of the site's user waits on it.
held_and_waiting() {
  local end=$((SECONDS + 600))
  while ((SECONDS < end)); do
    HOLD_ID="$(sed -n 's/^held \([0-9][0-9]*\)$/\1/p' "$HOLD_OUT")"
    if [ -n "$HOLD_ID" ] && [ "$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'moodle' AND state = 'Waiting for global read lock'")" -ge 1 ] 2> /dev/null; then
      return 0
    fi
    kill -0 "$HOLD_PID" 2> /dev/null && running || return 1
    sleep 0.2
  done
  return 1
}
release_hold() {
  [ -n "$HOLD_PID" ] || return 0
  [ -z "$HOLD_ID" ] || dbroot "KILL $HOLD_ID" > /dev/null
  [ -n "$HOLD_ID" ] || kill "$HOLD_PID" 2> /dev/null
  wait "$HOLD_PID" 2> /dev/null
  dbroot "DROP DATABASE IF EXISTS apps_ready_hold" > /dev/null
  HOLD_PID='' HOLD_ID=''
}

# --- a changed file, script or limit --------------------------------------------------------------------------------
# changed_script NAME OLD NEW: this checkout's ready-site.php with OLD, which is in it once, replaced by NEW. SITE_MOUNT mounts
# it over the image's.
SITE_MOUNT=()
changed_script() {
  python3 -I - "$INSTALLER/ready-site.php" "$SCRATCH/$1.php" "$2" "$3" << 'PY' || return 1
import sys
source, out, old, new = sys.argv[1:]
text = open(source, encoding="utf-8").read()
assert text.count(old) == 1, "ready-site.php isn't what this test expects"
open(out, "w", encoding="utf-8").write(text.replace(old, new))
PY
  chmod 644 "$SCRATCH/$1.php"
  SITE_MOUNT=(-v "$SCRATCH/$1.php:$IN/ready-site.php:ro")
}
LAST_WRITE="set_config('rolesactive', 1);"
# made_up_file NAME: from the SQL on stdin, $SCRATCH/NAME.sql.gz and a record that names it, so only its content is wrong.
# READY_MOUNT mounts them over the image's.
READY_MOUNT=()
made_up_file() {
  gzip -n > "$SCRATCH/$1.sql.gz"
  sed "s/^  \"sha256\": \"[0-9a-f]*\"/  \"sha256\": \"$(python3 -Ic 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$SCRATCH/$1.sql.gz")\"/" \
    "$INSTALLER/moodle-ready.json" > "$SCRATCH/$1.json"
  chmod 644 "$SCRATCH/$1.sql.gz" "$SCRATCH/$1.json"
  READY_MOUNT=(-v "$SCRATCH/$1.sql.gz:$IN/moodle-ready.sql.gz:ro" -v "$SCRATCH/$1.json:$IN/moodle-ready.json:ro")
}
# mixed_sql: the file's SQL, which fails in two of its three clients: the second at a table's rows and the third at a table's
# definition, so some tables are full, one or more are empty and some are missing.
mixed_sql() {
  python3 -I - "$INSTALLER/moodle-ready.sql.gz" << 'PY'
import gzip, re, sys
text = gzip.open(sys.argv[1], "rt", encoding="utf-8", newline="\n").read()
names = re.findall(r"^CREATE TABLE `(\w+)` \($", text, re.M)
full = [n for n in names[1::3] if "INSERT INTO `%s` " % n in text]
rows, definition = full[len(full) // 2], names[2::3][len(names) // 6]
text = text.replace("INSERT INTO `%s` " % rows, "INSERT INTO `%s` (no_such_column) VALUES (1); INSERT INTO `%s` " % (rows, rows))
sys.stdout.write(text.replace("CREATE TABLE `%s` (\n" % definition, "CREATE TABLE `%s` (\n  no such column,\n" % definition))
PY
}

# --- cases -------------------------------------------------------------------------------------------------------
case_record() {
  local got series
  # shellcheck disable=SC2016  # runs in the container
  got="$(docker run --rm --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    for f in moodle-ready.sql.gz moodle-ready.json ready-db.sh ready-site.php install.sh entrypoint.sh install-record.sh; do
      cmp -s "/checkout/$f" "/clouve/moodle/installer/$f" && echo "$f same" || echo "$f differs"; done
    s="$(sha256sum < /clouve/moodle/installer/moodle-ready.sql.gz)"; echo "${s%% *}"
    gzip -dc /clouve/moodle/installer/moodle-ready.sql.gz | grep -c "^CREATE TABLE"' 2>&1
    docker run --rm -i --network none --entrypoint sh "$APP_IMAGE" < "$MAKE/source.sh" 2>&1)"
  assert_eq "record: the image has this checkout's file, record and scripts" 7 "$(grep -c ' same$' <<< "$got")"
  series="$(docker run --rm --network none --entrypoint mysqld "$DB_IMAGE" --version | sed -n 's/.*Ver \([0-9]*\.[0-9]*\)\..*/\1/p')"
  assert_eq "record: it names the image's Moodle, MySQL series, code, file and tables (else: run apps/moodle/ready-db/make.sh)" \
    "moodle $MOODLE_RELEASE $series $(sed -n 8,10p <<< "$got" | tr '\n' ' ')" "$(field app) $(field version) $(field mysql) $(field sha256) $TABLES $(field source) "
}

case_make() {
  mkdir "$SCRATCH/made"
  MOODLE_READY_PREFIX="$PREFIX-make" bash "$MAKE/make.sh" --image "$APP_IMAGE" --mysql "$DB_IMAGE" --out "$SCRATCH/made" > "$SCRATCH/made/log" 2>&1 || {
    fail "make: make.sh"
    tail -n 12 "$SCRATCH/made/log" | sed 's/^/       /'
    return
  }
  assert_eq "make: the same file again, byte for byte, and the same record but for its time" "same same" \
    "$(cmp -s "$SCRATCH/made/moodle-ready.sql.gz" "$INSTALLER/moodle-ready.sql.gz" && echo same || echo differs) $(diff <(grep -v '"made"' "$SCRATCH/made/moodle-ready.json") <(grep -v '"made"' "$INSTALLER/moodle-ready.json") > /dev/null && echo same || echo differs)"
}

# The installer of an image made for this: a table, a procedure and an event. (A trigger needs a right that Moodle's
# database user hasn't got while MySQL keeps its binary log, so Moodle's own installer couldn't make one either.)
case_make_refuses() {
  local image="$PREFIX-refuses" rc=0
  mkdir "$SCRATCH/refused"
  docker build -q -t "$image" - > /dev/null << DOCKERFILE || { fail "make-refuses: its image"; return; }
FROM $APP_IMAGE
RUN printf '%s\n' '<?php' \
  'foreach (\$argv as \$a) { if (str_starts_with(\$a, "--dbpass=")) { \$p = substr(\$a, 9); } }' \
  '\$db = new mysqli("127.0.0.1", "moodle", \$p, "moodle");' \
  '\$db->query("CREATE TABLE mdl_one (id INT PRIMARY KEY)");' \
  '\$db->query("CREATE PROCEDURE one_procedure() SELECT 1");' \
  '\$db->query("CREATE EVENT one_event ON SCHEDULE EVERY 1 DAY DO SELECT 1");' > "/clouve/\$MOODLE_PATH/admin/cli/install.php"
DOCKERFILE
  MOODLE_READY_PREFIX="$PREFIX-refuses" bash "$MAKE/make.sh" --image "$image" --mysql "$DB_IMAGE" --out "$SCRATCH/refused" > "$SCRATCH/refused.log" 2>&1 || rc=$?
  docker rmi "$image" > /dev/null 2>&1
  assert_eq "make-refuses: make.sh ends with status 1, names both, and writes nothing" \
    "1 ✗ Error: the ready-made file can hold tables and rows only, and Moodle's installer also makes: event one_event, procedure one_procedure " \
    "$rc $(grep -m1 'tables and rows only' "$SCRATCH/refused.log") $(ls "$SCRATCH/refused")"
}

case_mark() {
  local out
  mkdir -p "$SCRATCH/mark"
  out="$(python3 -I - "$MAKE/mark.py" "$SCRATCH/mark" << 'PY'
import gzip, json, subprocess, sys
tool, work = sys.argv[1:]
B64 = "QUJD" * 16 + "\n"
KEY = lambda c: "-----BEGIN PRIVATE KEY-----\n" + B64.replace("QUJD", c * 4) * 26 + "-----END PRIVATE KEY-----\n"
def q(v):
    if v is None or isinstance(v, int): return "NULL" if v is None else str(v)
    for a, b in (("\\", "\\\\"), ("'", "\\'"), ('"', '\\"'), ("\n", "\\n")): v = v.replace(a, b)
    return "'" + v + "'"
LETTER = {"a": "x", "b": "y"}
def site(k, **changes):
    """Everything that a throwaway install has, small: the tables that have a site's own value, one more, and an empty one."""
    c, t = LETTER[k], {"a": 1798401780, "b": 1798401790}[k]
    v = dict(address="https://%s.example.invalid" % k, host="%s.example.invalid" % k, email="%s@one.invalid" % k, username="%s_admin" % k,
             name="The %s's School" % k, shortname="School %s" % k, zone={"a": "UTC", "b": "Asia/Riyadh"}[k])
    v["from"], v["until"] = t, t + 9
    d = dict(id=c * 32 + v["host"], salt="badges%d" % (t + 1), cal=c * 60, noreply="noreply@" + v["host"], key=KEY(c), key2=KEY(c.upper()),
             kid={"a": "1", "b": "2"}[k] * 20, text='Use <a href="%s/x">it</a>' % v["address"], hash="$6$rounds=10000$" + c * 90, ip="127.0.0.1" if k == "a" else "UNKNOWN",
             zone="Europe/London" if k == "a" else "Asia/Riyadh", minute={"a": "7", "b": "41"}[k], when=t + 2, active="1", source="h" * 40,
             ident={"a": "a", "b": "b"}[k] * 40, plain="the same", big=1700000000, core="", extra="", end="", more_rows=[], more_columns="", without="-")
    d.update(changes)
    ev = lambda name, value, plugin: "a:4:{s:4:\"name\";s:%d:\"%s\";s:8:\"oldvalue\";N;s:5:\"value\";s:%d:\"%s\";s:6:\"plugin\";%s}" % (
        len(name), name, len(value.encode()), value, "N;" if plugin is None else 's:%d:"%s";' % (len(plugin), plugin))
    own = [("badges_defaultissuercontact", v["email"], None), ("badges_badgesalt", d["salt"], None), ("calendar_exportsalt", d["cal"], None),
           ("noreplyaddress", d["noreply"], None), ("timezone", d["zone"], None), ("auth_instructions", d["text"], "auth_shibboleth")]
    tables = [
        ("mdl_adminpresets", ["id", "site"], [[1, v["address"]], [2, v["address"]]]),
        ("mdl_config", ["id", "name", "value"], [[1, "siteidentifier", d["id"]], [2, "rolesactive", d["active"]], [3, "allversionshash", d["source"]],
            [4, "supportemail", v["email"]], [5, "auth_instructions", d["core"]], [6, "themerev", str(d["when"])], [7, "plain", d["plain"]]]
            + [[10 + n, name, value] for n, (name, value, plugin) in enumerate(own) if plugin is None]),
        ("mdl_config_log", ["id", "timemodified", "plugin", "name", "value"],
            [[n + 1, d["when"], plugin, name, value] for n, (name, value, plugin) in enumerate(own)] + [[9, d["when"], None, "auth_instructions", ""]]),
        ("mdl_config_plugins", ["id", "plugin", "name", "value"], [[1, "mod_lti", "privatekey", d["key"]], [2, "mod_lti", "kid", d["kid"]],
            [3, "enrol_lti", "lti_13_privatekey", d["key2"]], [4, "enrol_lti", "lti_13_kid", d["kid"]], [5, "auth_shibboleth", "auth_instructions", d["text"]],
            [6, "tool_mobile", "shownewsettings", str(d["when"] + 15552000)]] + d["more_rows"]),
        ("mdl_course", ["id", "fullname", "shortname", "timecreated"], [[1, v["name"], v["shortname"], d["when"]]]),
        ("mdl_empty", ["id"], []),
        ("mdl_logstore_standard_log", ["id", "other"], [[n + 1, ev(*o)] for n, o in enumerate(own)] + [[9, ev("plain", "é", None)]]),
        ("mdl_mnet_host", ["id", "wwwroot", "ip_address"], [[1, v["address"], d["ip"]], [2, "", ""]]),
        ("mdl_task_adhoc", ["id", "identityhash"], [[1, d["ident"]], [2, d["ident"][::-1]]]),
        ("mdl_task_scheduled", ["id", "classname", "minute", "hour", "nextruntime"], [[1, "\\core\\task\\one", d["minute"], "*", d["when"] + 60], [2, "\\core\\task\\two", "5", "*", d["when"] + 99]]),
        ("mdl_user", ["id", "username", "password", "email", "timecreated"], [[1, "guest", d["hash"], "root@localhost", d["when"]], [2, v["username"], d["hash"] + "z", v["email"], d["big"]]]),
    ]
    out = []
    for name, columns, rows in tables:
        out.append("/*!50503 SET character_set_client = utf8mb4 */;\nCREATE TABLE `%s` (" % name)
        out += ["  `%s` text," % column for column in columns]
        out.append("  PRIMARY KEY (`id`)%s\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci ROW_FORMAT=COMPRESSED COMMENT='x';" % (d["more_columns"] if name == "mdl_empty" else ""))
        out += ["INSERT INTO `%s` (%s) VALUES (%s);" % (name, ", ".join("`%s`" % x for x in columns), ",".join(q(x) for x in row)) for row in rows if d["without"] not in row]
    return v, "\n".join(out) + "\n" + d["extra"]
def run(label, **changes):
    args = []
    for k in "ab":
        v, dump = site(k, **{n: (c[k] if isinstance(c, dict) else c) for n, c in changes.items() if not (isinstance(c, dict) and k not in c)})
        json.dump(v, open("%s/%s.json" % (work, k), "w")); open("%s/%s.sql" % (work, k), "w").write(dump)
        args += ["--site", "%s/%s.json" % (work, k), "%s/%s.sql" % (work, k)]
    open(work + "/tasks", "w").write("\\core\\task\\one\tminute\n")
    import os
    if os.path.exists(work + "/out"): os.remove(work + "/out")
    r = subprocess.run([sys.executable, "-I", tool, "--mark", "MARK", "--source", "h" * 40, "--tasks", work + "/tasks", "--out", work + "/out"] + args, capture_output=True, text=True)
    said = " ".join((r.stdout + r.stderr).split()).replace("mark.py: ", "").replace("the two installs still differ, so a value of a site's own isn't known here (RULES: Site): ", "differ: ")
    print("%s: %d %s%s" % (label, r.returncode, said[:150], " WROTE" if r.returncode and os.path.exists(work + "/out") else ""))
run("whole")
out = open(work + "/out", encoding="utf-8").read()
for line in out.splitlines():
    if line.startswith(("INSERT", "SET")): print("| " + line)
print("tables", out.count("CREATE TABLE"), "lines that start with / or #:", sum(l[:1] in "/#-" for l in out.splitlines()))
run("an unknown value", plain={"a": "one", "b": "two"})
run("a row more in one", more_rows={"b": [[7, "x", "y", "z"]]})
run("another definition", more_columns={"b": ",\n  KEY `k` (`id`)"})
run("a cut key", key={"b": KEY("y")[:900]})
run("a whole key of one line", key={"b": KEY("y")[:93] + KEY("y")[-26:]})
run("a value that both lack", without="lti_13_kid")
run("another versions hash", source="i" * 40)
run("not finished", active="0")
run("no identifier", id="")
run("an identifier for another host", id={"a": "x" * 32 + "other.invalid"})
run("a salt from another time", salt="badges1700000000")
run("a short calendar salt", cal="x" * 59)
run("a no-reply address of another kind", noreply="root@localhost")
run("a text without the address", text="Use it")
run("another zone", zone="Asia/Riyadh")
run("a drawn minute that isn't a number", minute="R")
run("another kind of password hash", hash="$2y$10$" + "x" * 53)
run("a hash that isn't one", ident="zz")
run("a date in a longer value", plain="v1798401785")
run("the address in another place", plain="see https://a.example.invalid/")
# The same secret in both, which the comparison of the two can't see.
run("one key in both", plain=KEY("x"))
run("one password hash in both", plain="$6$rounds=10000$" + "x" * 90)
run("one hash of another kind in both", plain="$2y$10$" + "x" * 53)
run("a third kind", plain="$argon2id$v=19$" + "x" * 60)
run("a view", extra="CREATE VIEW v AS SELECT 1;\n")
run("a DEFINER", extra="/*!50013 DEFINER=`root`@`localhost` SQL SECURITY DEFINER */\n")
run("a table that a redo wouldn't drop", extra="CREATE TABLE `other` (\n  `id` int\n) ENGINE=InnoDB;\n")
run("a table in another tablespace", extra="CREATE TABLE `mdl_z` (\n  `id` int\n) /*!50100 TABLESPACE `t` */ ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;\n")
run("another collation", extra="CREATE TABLE `mdl_z` (\n  `id` int\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin ROW_FORMAT=COMPRESSED;\n")
run("a dump cut short", extra="CREATE TABLE `mdl_z` (\n  `id` int,\n")
run("a second row of a value", more_rows=[[7, "mod_lti", "kid", "1" * 20]])
PY
)"
  assert_eq "mark: what is in the file, and what it says to each thing that mustn't be" "$(cat "$SCRIPT_DIR/lib/moodle-ready-mark.expected")" "$out"
}

case_usable() {
  local out k
  # shellcheck disable=SC2016  # runs in the container
  out="$(dock --rm --name "$PREFIX-usable" --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    mkdir -p /t/i && cp /checkout/ready-db.sh /checkout/moodle-ready.json /checkout/moodle-ready.sql.gz /t/i/ && cp -a /t /t0
    . /t/i/ready-db.sh
    export MOODLE_PACKAGE_PATH="/clouve/$MOODLE_PATH"
    # (ready_db_usable has variables named version and collation, so these have other names.)
    server=8.4.7 sorts=utf8mb4_0900_ai_ci there=0
    _ready_db_client() { [[ "$*" == *"SELECT VERSION(), @@collation_database"* ]] && [ "$server" != fail ] && printf "%s\t%s\n" "$server" "$sorts"; }
    gate_db_empty() { return "$there"; }
    # The code is hashed for real where the case is about it; the other cases take the answer from the first.
    eval "real$(declare -f _ready_db_source)"
    source="$(real_ready_db_source "$MOODLE_PACKAGE_PATH")"
    _ready_db_source() { echo "$source"; }
    # try LABEL SETUP: ready_db_usable after SETUP, on everything as it should be
    try() {
      local out rc=0
      rm -rf /t && cp -a /t0 /t
      out="$(unset CLOUVE_READY_DATABASE; GATE_DECISION=install MOODLE_URL=https://learn.example.test; eval "$2"; before="$(find /t -type f -exec sha256sum {} + | sort)"
        ready_db_usable; rc=$?; [ "$before" = "$(find /t -type f -exec sha256sum {} + | sort)" ] || echo WROTE; exit $rc)" || rc=$?
      echo "$1|$rc|$out"
    }
    J=/t/i/moodle-ready.json
    try fits :
    try on "CLOUVE_READY_DATABASE=on"
    try empty-switch "CLOUVE_READY_DATABASE="
    for v in off OFF Off false False no 0; do try "switch $v" "CLOUVE_READY_DATABASE=$v"; done
    try redo "GATE_DECISION=redo"
    try no-decision "GATE_DECISION="
    try http "MOODLE_URL=http://learn.example.test"
    try capitals "MOODLE_URL=HTTPS://learn.example.test"
    try no-address "unset MOODLE_URL"
    try https-inside "MOODLE_URL=http://learn.example.test/https://"
    try no-file "rm /t/i/moodle-ready.sql.gz"
    try no-record "rm $J"
    try empty-record ": > $J"
    try other-app "sed -i s/\\\"moodle\\\"/\\\"gibbon\\\"/ $J"
    try other-version "sed -i s/\\\"version\\\":.*/\\\"version\\\":\ \\\"5.2\\\",/ $J"
    try no-hash "source="
    try no-source "sed -i /source/d $J; source="
    try damaged "printf x | dd of=/t/i/moodle-ready.sql.gz bs=1 seek=5000 conv=notrunc 2>/dev/null"
    try no-sum "sed -i /sha256/d $J"
    try mysql-8.0 "server=8.0.46"
    try mysql-8.40 "server=8.40.2"
    try mariadb "server=11.4.2-MariaDB"
    try no-version "server=fail"
    try odd-version "server=eight"
    try no-series "sed -i /mysql/d $J"
    try collation "sorts=utf8mb4_unicode_ci"
    try table "there=1"
    try unreadable "there=2"
    _ready_db_source() { real_ready_db_source "$@"; }
    try code :
    sed -i "s/^\(\$plugin->version *= *\)[0-9]*/\12026999999/" "$MOODLE_PACKAGE_PATH/public/mod/forum/version.php"
    try changed-code :
    rm "$MOODLE_PACKAGE_PATH/public/lib/classes/component.php"
    try no-code :
  ' 2>&1)"
  is() { assert_eq "usable: $1" "$1|$2|$3" "$(grep -F -- "$1|" <<< "$out" | grep "^$1|")"; }
  for k in fits on empty-switch code; do is "$k" 0 ""; done
  for k in off OFF Off false False no 0; do is "switch $k" 1 "$(no_line "CLOUVE_READY_DATABASE is $k")"; done
  for k in redo no-decision; do is "$k" 1 "$(no_line "an earlier try at this install was cut off")"; done
  for k in http capitals no-address https-inside; do is "$k" 1 "$(no_line "the site's address doesn't start with https://")"; done
  for k in no-file no-record empty-record; do is "$k" 1 "$(no_line "this image has no such file, or no record of it")"; done
  is other-app 1 "$(no_line "it was made for gibbon $MOODLE_RELEASE, and this is Moodle $MOODLE_RELEASE")"
  is other-version 1 "$(no_line "it was made for Moodle 5.2, and this is Moodle $MOODLE_RELEASE")"
  for k in no-hash no-source changed-code no-code; do is "$k" 1 "$(no_line "it wasn't made from this image's Moodle code")"; done
  for k in damaged no-sum; do is "$k" 1 "$(no_line "the file isn't the one its record names")"; done
  is mysql-8.0 1 "$(no_line "it was made on MySQL 8.4, and the database server is 8.0.46")"
  is mysql-8.40 1 "$(no_line "it was made on MySQL 8.4, and the database server is 8.40.2")"
  is mariadb 1 "$(no_line "it was made on MySQL 8.4, and the database server is 11.4.2-MariaDB")"
  for k in no-version odd-version; do is "$k" 1 "$(no_line "the database server's version can't be read")"; done
  is no-series 1 "$(no_line "it was made on MySQL , and the database server is 8.4.7")"
  is collation 1 "$(no_line "its tables have the collation utf8mb4_0900_ai_ci, and the database has utf8mb4_unicode_ci")"
  is table 1 "$(no_line "the database has an mdl_ table already")"
  is unreadable 1 "$(no_line "the database can't be read")"
}

# install_with NAME ARGUMENT...: the image's install.sh, in $SCRATCH/step's stand-ins, and what it did in $SCRATCH/step-NAME.
# FAIL is the step that fails, and how; NAMES are docker's options for the launch form's settings.
install_with() {
  printf '%s\n%s\n' Sample-Admin-1 Sample-Db-1 | dock --rm -i --name "$PREFIX-step-$1" --network none -v "$INSTALLER:/i:ro" -v "$SCRATCH/step:/s:ro" \
    -e FAIL="${FAIL:-}" ${NAMES[@]+"${NAMES[@]}"} -e CLOUVE_OPS_PASSWORD=Sample-Ops-1 -e DB_HOST=db -e DB_NAME=moodle -e DB_USER=moodle \
    -e MOODLE_INSTALL_PATH=/site -e MOODLEDATA_PATH=/data -e MOODLE_PACKAGE_INSTALLER=/pkg --entrypoint bash "$APP_IMAGE" /s/run.sh "${@:2}" \
    > "$SCRATCH/step-$1" 2>&1
}
step_stand_ins() {
  mkdir "$SCRATCH/step"
  cat > "$SCRATCH/step/run.sh" << 'SH'
mkdir -p /pkg /site/admin/cli /data
cp /i/install.sh /i/www-data.sh /i/site-user.sh /i/time-zone.php /i/site-names.php /s/ready-db.sh /s/ready-site.php /s/upgrade.sh /pkg/
cp /s/install.php /s/cfg.php /site/admin/cli/
chmod 755 /pkg/*.sh
: > /tmp/ran; chmod 666 /tmp/ran
printf '%s' "$FAIL" > /tmp/fail # as_site_user passes on no variable that it doesn't know
rc=0; bash /pkg/install.sh "$@" > /tmp/log 2>&1 || rc=$?
echo "status $rc"; cat /tmp/ran; sed 's/^/log: /' /tmp/log; echo "stdin left: $(tr '\n' '~')"
SH
  # step.sh WHAT: a line with who runs, how many of the start's three passwords its environment and all the command lines
  # hold, how many processes an earlier step left running, and what is on its stdin. One of www-data's leaves one itself.
  cat > "$SCRATCH/step/step.sh" << 'SH'
in="$(tr '\n' '~')"
echo "$1: $(id -un), $(env | grep -cE 'Sample-(Admin|Db|Ops)-1') in its environment, $(cat /proc/[0-9]*/cmdline 2> /dev/null | tr '\0' '\n' | grep -cE 'Sample-(Admin|Db|Ops)-1') on command lines, $(grep -lszx '77[7]' /proc/[0-9]*/cmdline | wc -l) left running, stdin: '$in'" >> /tmp/ran
[ "$(id -u)" = 0 ] || setsid -f sleep 777 > /dev/null 2>&1 < /dev/null
SH
  cat > "$SCRATCH/step/install.php" << 'PHP'
<?php
passthru('bash /s/step.sh install.php');
$own = array_filter($_SERVER['argv'], fn($a) => preg_match('/^--(skip|full|short|admin|dbpass)/', $a));
file_put_contents('/tmp/ran', '  ' . implode(' ', $own) . "\n", FILE_APPEND);
if (file_get_contents('/tmp/fail') === 'install hangs') {
    sleep(30);
}
exit(sscanf(file_get_contents('/tmp/fail'), 'install %d')[0] ?? 0);
PHP
  cat > "$SCRATCH/step/ready-site.php" << 'PHP'
<?php
passthru('bash /s/step.sh ready-site.php');
$names = array_map('getenv', ['MOODLE_SITE_NAME', 'MOODLE_SHORTNAME', 'MOODLE_USERNAME', 'MOODLE_EMAIL']);
file_put_contents('/tmp/ran', '  ' . implode(' ', array_slice($argv, 1)) . ' | ' . implode(' | ', $names) . "\n", FILE_APPEND);
if (file_get_contents('/tmp/fail') === 'site hangs') {
    sleep(30);
}
exit(sscanf(file_get_contents('/tmp/fail'), 'site %d')[0] ?? 0);
PHP
  printf '%s\n' '<?php' "passthru('bash /s/step.sh cfg.php');" > "$SCRATCH/step/cfg.php"
  printf '%s\n' '#!/bin/sh' 'echo copied >> /tmp/ran' > "$SCRATCH/step/upgrade.sh"
  cat > "$SCRATCH/step/ready-db.sh" << 'SH'
READY_DB_MARK=MARKER READY_DB_STEP_LIMIT=300
[[ "$FAIL" != *" hangs" ]] || READY_DB_STEP_LIMIT=3
ready_db_load() {
  bash /s/step.sh load
  echo "  the database's password: $DB_PASSWORD" >> /tmp/ran
  [ "$FAIL" != load ]
}
ready_db_checked() { bash /s/step.sh "check $1"; [ "$FAIL" != check ]; }
SH
  chmod -R a+rX "$SCRATCH/step"
}
case_step() {
  local NAMES=() k first pids=()
  local clean="0 in its environment, 0 on command lines, 0 left running, stdin: "
  # The load and the check are functions of install.sh, so they have the start's own environment, CLOUVE_OPS_PASSWORD
  # with it; the database's password is in a variable that isn't exported.
  local root="1 in its environment, 0 on command lines, 0 left running, stdin: "
  step_stand_ins
  install_with defaults ready & pids+=($!)
  install_with other later & pids+=($!)
  install_with two ready ready & pids+=($!)
  NAMES=(-e "MOODLE_SITE_NAME=The Acme School" -e MOODLE_SHORTNAME=Acme -e MOODLE_USERNAME=ada -e MOODLE_EMAIL=ada@example.com)
  install_with ready ready & pids+=($!)
  install_with own & pids+=($!)
  wait "${pids[@]}"
  pids=()
  FAIL="install 3" install_with install-fails ready & pids+=($!)
  FAIL="install hangs" install_with install-hangs ready & pids+=($!)
  FAIL=load install_with load-fails ready & pids+=($!)
  FAIL="site 4" install_with site-fails ready & pids+=($!)
  FAIL=check install_with check-fails ready & pids+=($!)
  FAIL="site hangs" install_with site-hangs ready & pids+=($!)
  wait "${pids[@]}"
  did() { grep -v -e '^log: ' -e '^stdin left' "$SCRATCH/step-$1"; }
  logged() { grep -cxE -- "log: $2" "$SCRATCH/step-$1"; }
  first="copied
install.php: www-data, $clean''
  --skip-database --dbpass=Sample-Db-1 --adminpass="
  local load="load: root, $root''
  the database's password: Sample-Db-1"
  local site="ready-site.php: www-data, $clean'Sample-Admin-1~'
  /site MARKER | The Acme School | Acme | ada | ada@example.com"
  assert_eq "step: ready: each step in its order, as its user, with only the password it needs, and what a step leaves running is ended" \
    "status 0
$first
$load
$site
check /data: root, $root''
cfg.php: www-data, $clean''" "$(did ready)"
  assert_eq "step: own: install.php alone makes the site" "status 0
copied
install.php: www-data, $clean''
  --fullname=The Acme School --shortname=Acme --adminuser=ada --adminemail=ada@example.com --dbpass=Sample-Db-1 --adminpass=Sample-Admin-1
cfg.php: www-data, $clean''" "$(did own)"
  assert_eq "step: defaults: ready-site.php gets the names that install.php would" "  /site MARKER | Moodle Site | Moodle Site | admin | admin@example.com" \
    "$(did defaults | grep MARKER)"
  assert_eq "step: ready and own end with the line that says which way it was" "1 1" \
    "$(logged ready '\[clouve-start\] Moodle was installed from the ready-made database\. The database step took [0-9]+ s\.') $(logged own '\[clouve-start\] Moodle was installed by its own installer\. The database step took [0-9]+ s\.')"
  assert_eq "step: install.php fails: the install ends there and says so" "status 1
$first|1" "$(did install-fails)|$(logged install-fails '✗ Error: install\.php --skip-database ended with status 3')"
  assert_eq "step: install.php hangs: the install ends at the step's limit and says so" "status 1
$first|1" "$(did install-hangs)|$(logged install-hangs "✗ Error: install\.php --skip-database didn't finish within 3 s")"
  assert_eq "step: the load fails: the install ends there" "status 1
$first
$load" "$(did load-fails)"
  assert_eq "step: ready-site.php fails: the install ends there and says so" "status 1
$first
$load
$site|1" "$(did site-fails)|$(logged site-fails '✗ Error: ready-site\.php ended with status 4')"
  assert_eq "step: ready-site.php hangs: the install ends at the step's limit and says so" "status 1
$first
$load
$site|1" "$(did site-hangs)|$(logged site-hangs "✗ Error: ready-site\.php didn't finish within 3 s")"
  assert_eq "step: the check fails: the install ends there" "status 1
$first
$load
$site
check /data: root, $root''" "$(did check-fails)"
  assert_eq "step: none of them says that Moodle was installed" 0 \
    "$(cat "$SCRATCH"/step-{install-fails,install-hangs,load-fails,site-fails,site-hangs,check-fails} | grep -cE 'Moodle was installed|completed successfully')"
  for k in "other later" "two ready ready"; do
    assert_eq "step: \"install.sh ${k#* }\" does nothing and leaves the passwords where they are" \
      "status 2|log: install.sh takes nothing or ready; it was given: ${k#* }. Nothing was done.|stdin left: Sample-Admin-1~Sample-Db-1~|" "$(tr '\n' '|' < "$SCRATCH/step-${k%% *}")"
  done
}

case_checked() {
  local out
  # shellcheck disable=SC2016  # runs in the container
  out="$(dock --rm --name "$PREFIX-checked" --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    . /checkout/site-user.sh; . /checkout/ready-db.sh
    DB_HOST=db DB_USER=u DB_NAME=d DB_PASSWORD=p
    mkdir /t-bin; PATH="/t-bin:$PATH"
    # mysqldump: DUMP, then its status. The site: what the check of its two settings answers.
    printf "%s\n" "#!/bin/sh" "[ ! -e /hang-dump ] || exec sleep 60" "printf \"\$DUMP\"; exit \"\$DUMP_STATUS\"" > /t-bin/mysqldump; chmod 755 /t-bin/mysqldump
    # mysqldump hangs once /hang-dump is there, and grep, the search of the files, once /hang is.
    printf "%s\n" "#!/bin/sh" "[ \"\$1\" != -rqaF ] || [ ! -e /hang ] || exec sleep 60" "exec $(command -v grep) \"\$@\"" > /t-bin/grep; chmod 755 /t-bin/grep
    _ready_db_client() { [ "$SITE" != none ] && echo "$SITE"; }
    # Every new disk has a lost+found, which only root can read.
    try() {
      local out rc=0
      rm -rf /data; mkdir -p /data/a/b; echo plain > /data/a/b/file; printf "\0\377binary" > /data/a/image
      export DUMP="INSERT one\nINSERT two\n" DUMP_STATUS=0; SITE=11
      eval "$2"; chown -R www-data:www-data /data; [ -L /data ] || mkdir -m 700 /data/lost+found; eval "${3:-:}"
      out="$(timeout 20 bash -c "$(declare -p SITE DB_HOST DB_USER DB_NAME DB_PASSWORD); . /checkout/site-user.sh; . /checkout/ready-db.sh; [ ! -e /hang ] && [ ! -e /hang-dump ] || READY_DB_STEP_LIMIT=1; $(declare -f _ready_db_client); ready_db_checked /data" 2>&1)" || rc=$?
      echo "$1|$rc|$out"
    }
    try good :
    try marker "DUMP=\"INSERT one\nINSERT x${READY_DB_MARK}y\nINSERT ${READY_DB_MARK}\n\""
    try binary-marker "DUMP=\"INSERT \\\\000\\\\377 ${READY_DB_MARK}\n\""
    try dump-fails "DUMP= DUMP_STATUS=2"
    try dump-cut "DUMP_STATUS=3"
    try not-installed "SITE=01"
    try no-identifier "SITE=10"
    try no-answer "SITE=none"
    try marker-file "echo a${READY_DB_MARK} > /data/a/b/deep"
    try marker-in-binary "printf \"\\0\\377${READY_DB_MARK}\\0\" > /data/a/image"
    try marker-hidden "mkdir /data/.x; echo ${READY_DB_MARK} > /data/.x/.y"
    try no-folder "rm -rf /data; ln -s /nowhere /data"
    try unreadable : "chown root /data/a/b; chmod 700 /data/a/b"
    try pipe "mkfifo /data/a/pipe"
    touch /hang
    try files-hang :
    rm /hang; touch /hang-dump
    try dump-hangs :
  ' 2>&1)"
  is() { assert_eq "checked: $1" "$1|$2|$3" "$(grep "^$1|" <<< "$out")"; }
  local base="✗ Error: the new site's database couldn't be checked, or still has a value that isn't the site's own"
  local site="✗ Error: the new site has no identifier of its own, or Moodle doesn't count as installed"
  local files="✗ Error: the new site's files couldn't be checked, or one has a value that isn't the site's own"
  is good 0 ""
  is pipe 0 ""
  is marker 1 "$base (2)"
  is binary-marker 1 "$base (1)"
  is dump-fails 1 "$base (unreadable)"
  is dump-cut 1 "$base (unreadable)"
  is not-installed 1 "$site (01)"
  is no-identifier 1 "$site (10)"
  is no-answer 1 "$site (unreadable)"
  is marker-file 1 "$files (0)"
  is marker-in-binary 1 "$files (0)"
  is marker-hidden 1 "$files (0)"
  is no-folder 1 "$files (2)"
  is unreadable 1 "$files (2)"
  is files-hang 1 "$files (124)"
  is dump-hangs 1 "$base (unreadable)"
}

case_load() {
  local out end ids='' how
  new_site load && db_up || { fail "load: its database"; return; }
  for how in all there short mixed small long fewer record lost late count uncounted; do dbroot "CREATE DATABASE d_$how"; done
  dbroot "CREATE TABLE d_there.mdl_user (theirs INT); INSERT INTO d_there.mdl_user VALUES (7)"
  mixed_sql | gzip > "$SCRATCH/load-mixed.gz"
  # Four small tables under the file's own SET lines, for what doesn't need the whole file. small loads; long has a value
  # too long for its column; fewer has a row less than its record says.
  for how in "small abc (3),(4)" "long abcdef (3),(4)" "fewer abc (3)"; do
    read -r out ids end <<< "$how"
    { gzip -dc "$INSTALLER/moodle-ready.sql.gz" | sed -n '/^CREATE/q; /^SET /p'
      printf 'CREATE TABLE `mdl_%s` (\n  `v` %s\n);\n%s' a 'varchar(5)' "INSERT INTO \`mdl_a\` (\`v\`) VALUES ('$ids');
" b int '' c int '' d int "INSERT INTO \`mdl_d\` (\`v\`) VALUES $end;
"; } | gzip > "$SCRATCH/load-$out.gz"
  done
  ids=''
  chmod 644 "$SCRATCH"/load-*.gz
  # shellcheck disable=SC2016  # runs in the container
  DB_PASSWORD="$MYSQL_ROOT_PASSWORD" dock -d --name "$APP" --network "$RUN-net" -v "$INSTALLER:/checkout:ro" \
    -v "$SCRATCH:/made:ro" -e DB_PASSWORD --entrypoint bash "$APP_IMAGE" -c '
      set -u
      p="$DB_PASSWORD"; unset DB_PASSWORD; DB_PASSWORD="$p"
      cp /checkout/ready-db.sh /checkout/moodle-ready.* /tmp/
      . /tmp/ready-db.sh
      DB_HOST=moodle-db DB_USER=root
      whole="$READY_DB_FILE"
      # The clients are gone when ready_db_load returns. What unzips for one ends on its own, right after it.
      count() { local c n=0; for c in /proc/[0-9]*/comm; do case " $* " in *" $(cat "$c" 2> /dev/null) "*) n=$((n + 1)) ;; esac; done; echo "$n"; }
      left() { local i n; n="$(count mysql mariadb timeout setpriv)"; for ((i = 0; i < 20; i++)); do [ "$(count gzip awk mawk)" != 0 ] || break; sleep 0.1; done; echo "$((n + $(count gzip awk mawk)))"; }
      try() { local rc=0; DB_NAME="$1"; ready_db_load < /dev/null > "/tmp/$1" 2>&1 || rc=$?; echo "$1 $rc, left running $(left)"; grep -e "^✗" -e "^Loaded" "/tmp/$1"; }
      try d_all; try d_there
      head -c 60000 "$whole" > /tmp/short.gz; READY_DB_FILE=/tmp/short.gz; try d_short
      READY_DB_FILE=/made/load-mixed.gz; try d_mixed
      says() { sed -i "s/\"tables\": \"[0-9]*\"/\"tables\": \"$1\"/; s/\"rows\": \"[0-9]*\"/\"rows\": \"$2\"/" "$READY_DB_RECORD"; }
      says 4 3
      for how in small long fewer; do READY_DB_FILE=/made/load-$how.gz; try "d_$how"; done
      says 5 3; READY_DB_FILE=/made/load-small.gz; try d_record
      # From here each client gets a table, then has to wait. (gzip and awk hold their output back, so a file that stops in
      # the middle would leave the clients without a first table.)
      table() { printf "CREATE TABLE \`%s\` (\n  a INT\n);\n" "$1"; }
      _ready_db_part() { table "mdl_a$1"; until [ -e /tmp/go ]; do sleep 0.1; done; table "mdl_b$1"; }
      try d_lost
      _ready_db_part() { table "mdl_a$1"; sleep 8; }
      READY_DB_STEP_LIMIT=3; try d_late
      # The clients take 8 s of 10, and then the second question of the count hangs: it gets the 2 s that are left, not 10 of its own.
      mkdir /tmp/bin; printf "#!/bin/sh\ncase \"\$*\" in *SUM\(n\)*) exec sleep 60 ;; esac\nexec /usr/bin/mysql \"\$@\"\n" > /tmp/bin/mysql; chmod 755 /tmp/bin/mysql
      READY_DB_STEP_LIMIT=10; s=$SECONDS; PATH="/tmp/bin:$PATH" try d_count; s=$((SECONDS - s))
      # And a count that MySQL refuses.
      _ready_db_part() { table "mdl_a$1"; }
      printf "#!/bin/sh\ncase \" \$* \" in *\" -e \"*) exit 5 ;; esac\nexec /usr/bin/mysql \"\$@\"\n" > /tmp/bin/mysql; PATH="/tmp/bin:$PATH" try d_uncounted
      if ((s < 14)); then echo "in time"; else echo "after $s s"; fi; echo finished' > /dev/null || { fail "load: its container"; return; }
  # The three connections end once each has made its table and waits for more, as when MySQL restarts between two statements.
  end=$((SECONDS + 400))
  until [ "$(wc -w <<< "$ids")" -eq 3 ] || ((SECONDS > end)) || ! running; do
    sleep 0.2
    [ "$(dbroot "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'd_lost'")" = 3 ] || continue
    ids="$(dbroot "SELECT id FROM information_schema.processlist WHERE db = 'd_lost' AND command = 'Sleep'")"
  done
  # The three clients wait now, each with its timeout. (PID 1 and its forks have the test's own variables.) --privileged:
  # without it root can't read another user's process. One that lives (it has memory) and can't be read is named (D506-124).
  # shellcheck disable=SC2016  # runs in the container
  how="$(docker exec --privileged "$APP" bash -c 'for p in /proc/[0-9]*; do
      n="$(cat "$p/comm" 2> /dev/null)"; [ "$n" != bash ] || continue
      e="$(tr "\0" "\n" 2> /dev/null < "$p/environ")" || e="$(tr "\0" "\n" 2> /dev/null < "$p/environ")" ||
        { ! grep -q "^VmSize:" "$p/status" 2> /dev/null || echo "unread $n"; }
      grep -q "^MYSQL_PWD=." <<< "$e" && echo "env $n"
      [ "$n" != timeout ] || echo "$n"
      tr "\0" "\n" < "$p/cmdline" 2> /dev/null | grep -qF -f <(tr "\0" "\n" < /proc/1/environ | sed -n "s/^DB_PASSWORD=//p") && echo "command line $n"
    done | sort | uniq -c | tr -s " " | tr "\n" ","')"
  assert_eq "load: only mysql holds the password, and no command line does" " 3 env mysql, 3 timeout," "$how"
  for how in $ids; do dbroot "KILL $how" > /dev/null; done
  docker exec "$APP" touch /tmp/go
  timeout 120 docker wait "$APP" > /dev/null
  # docker logs: of a container that has ended, so all of it
  out="$(docker logs "$APP" 2>&1)"
  assert_eq "load: what each load said and ended with, and that nothing of it still ran" \
    "d_all 0, left running 0
Loaded the ready-made database: $TABLES tables and $ROWS rows.
d_there 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_short 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_mixed 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_small 0, left running 0
Loaded the ready-made database: 4 tables and 3 rows.
d_long 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_fewer 1, left running 0
✗ Error: the ready-made database didn't load whole: it has 4 tables and 3 rows, and 4 tables and 2 rows are there
d_record 1, left running 0
✗ Error: the ready-made database didn't load whole: it has 5 tables and 3 rows, and 4 tables and 3 rows are there
d_lost 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_late 124, left running 0
✗ Error: the ready-made database didn't load within 3 s
d_count 1, left running 0
✗ Error: the ready-made database couldn't be counted in time: its load and the count have 10 s together
d_uncounted 1, left running 0
✗ Error: the ready-made database couldn't be counted (status 5)
in time
finished" "$out"
  # full_and_empty SCHEMA: how many of its tables have rows, and how many have none
  full_and_empty() {
    local t all full=0
    all="$(dbroot "SELECT table_name FROM information_schema.tables WHERE table_schema = '$1'")"
    full="$(dbroot "SELECT COUNT(*) FROM ($(sed "s/.*/(SELECT 1 FROM $1.& LIMIT 1)/; 2,\$s/^/UNION ALL /" <<< "$all")) x")"
    echo "$full $(($(wc -l <<< "$all") - full))"
  }
  assert_eq "load: a table that was there keeps its row" "7" "$(dbroot 'SELECT theirs FROM d_there.mdl_user')"
  out="$(full_and_empty d_mixed)"
  assert_eq "load: the mixed one leaves some tables full, some empty and some missing ($out of $TABLES)" "yes" \
    "$(read -r full empty <<< "$out"; ((full > 0 && empty > 0 && full + empty < TABLES)) && echo yes || echo no)"
  assert_eq "load: lost connections aren't made again, so nothing after them is written" "3 mdl_a0,mdl_a1,mdl_a2" \
    "$(wc -w <<< "$ids" | tr -d ' ') $(dbroot "SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM information_schema.tables WHERE table_schema = 'd_lost'")"
}

case_load_orphans() {
  use_site load-orphans
  # shellcheck disable=SC2016  # runs in the container
  assert_eq "load-orphans: no client outlives the shell that started it" \
    "3 clients hang, timeout above each
after the KILL: 0 processes
3 processes not tied yet
after the KILL: 0 processes, 0 clients" "$(timeout 120 docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --init --name "$APP" --network none \
      -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
      mkdir /tmp/bin /tmp/late
      printf "#!/bin/sh\necho x >> /tmp/began\nexec sleep 777\n" > /tmp/bin/mysql
      printf "#!/bin/sh\necho x >> /tmp/early\nsleep 2\nexec /usr/bin/setpriv \"\$@\"\n" > /tmp/late/setpriv
      chmod 755 /tmp/bin/mysql /tmp/late/setpriv
      count() { local p n=0; for p in /proc/[0-9]*/cmdline; do [[ "$(tr "\0" " " 2> /dev/null < "$p")" =~ $1 ]] && n=$((n + 1)); done; echo "$n"; }
      any="^(sleep 777|timeout|setpriv|gzip|m?awk|sh -c|/bin/sh /tmp)"
      load() { PATH="$1:$PATH" DB_HOST=x DB_USER=x DB_NAME=x DB_PASSWORD=x bash -c ". /checkout/ready-db.sh; ready_db_load" < /dev/null > /dev/null 2>&1 & }
      until_lines() { local i; for ((i = 0; i < 300; i++)); do [ "$(cat "$1" 2> /dev/null | wc -l)" = 3 ] && break; sleep 0.1; done; sleep 0.3; }
      gone() { local i; for ((i = 0; i < 50; i++)); do [ "$(count "$any")" = 0 ] && break; sleep 0.1; done; count "$any"; }
      load /tmp/bin; until_lines /tmp/began
      echo "$(count "^sleep 777") clients hang, timeout above $([ "$(count "^timeout")" = 3 ] && echo each)"
      kill -KILL "$!"; wait "$!" 2> /dev/null
      echo "after the KILL: $(gone) processes"
      rm /tmp/began; load /tmp/late:/tmp/bin; until_lines /tmp/early
      echo "$(count "^/bin/sh /tmp/late") processes not tied yet"
      kill -KILL "$!"; wait "$!" 2> /dev/null; sleep 3
      echo "after the KILL: $(gone) processes, $(cat /tmp/began 2> /dev/null | wc -l) clients"' 2>&1)"
}

# take SIDE NAME: the site's database and volumes, before anything asks Moodle for a page (its first page writes): the
# rows, the files outside the code, and a sum of the code's names, modes and owners.
take() {
  in_db mysqldump -h127.0.0.1 -umoodle --no-tablespaces --set-gtid-purged=OFF --skip-comments --routines --events --complete-insert \
    --skip-extended-insert --order-by-primary --hex-blob --tz-utc --default-character-set=utf8mb4 moodle > "$SCRATCH/$1.sql"
  dock --rm --network none --entrypoint tar -v "$RUN-html:/v/html:ro" -v "$RUN-data:/v/data:ro" "$APP_IMAGE" -C /v -cf - \
    html/config.php html/clouve html/.clouve-state data > "$SCRATCH/$1.tar"
  dock --rm --network none --entrypoint sh -v "$RUN-html:/v:ro" "$APP_IMAGE" -c \
    'cd /v && find . -path ./clouve -prune -o -path ./.clouve-state -prune -o ! -name config.php ! -name . -printf "%y %m %u:%g %s %l %P\n" | LC_ALL=C sort | sha256sum' > "$SCRATCH/$1.code"
}
# used LABEL FROM: what a school does first, on the site that use_site chose. Sets USED, one line that both ways have to share.
USED=''
used() {
  local first pages cron checks n="$1"
  first="$(php_in "$SCRIPT_DIR/lib/moodle-ready-use.php" /var/www/html)"
  assert_eq "$n: a course and an external tool can be made, both signing keys work, and the guest is as ever" "2 mod_lti-signs enrol_lti-signs guest-as-ever" "$(cut -d' ' -f1,3- <<< "$first")"
  pages="$(visit "$MOODLE_PASSWORD" "/course/view.php?id=2" "/mod/lti/launch.php?id=$(cut -d' ' -f2 <<< "$first")&triggerview=0" /mod/lti/certs.php /enrol/lti/jwks.php /report/status/index.php /user/profile.php)"
  assert_eq "$n: the admin signs in and sees the course, the tool's launch, the keys, the status report and the profile" "in 200 200 200 200 200 200 1 1 1 1" \
    "$(sed 's/ .*//' <<< "$pages" | tr '\n' ' ')$(sed -n 2p <<< "$pages" | grep -c 'Algebra') $(sed -n 4p <<< "$pages" | grep -cF "\"$(setting kid mod_lti)\"") $(sed -n 5p <<< "$pages" | grep -cF "\"$(setting lti_13_kid enrol_lti)\"") $(sed -n 7p <<< "$pages" | grep -cF "$FULL")"
  cron="$(docker exec -u www-data "$APP" php /var/www/html/admin/cli/cron.php --keep-alive=0 2>&1)"
  assert_eq "$n: cron runs to its end, with no failed task and none left that runs once" "1 0 0" \
    "$(grep -c '^Cron completed at' <<< "$cron") $(grep -ciE 'task failed|exception|^error' <<< "$cron") $(sql 'SELECT COUNT(*) FROM mdl_task_adhoc')"
  checks="$(docker exec -u www-data "$APP" php /var/www/html/admin/cli/checks.php 2>&1)"
  # Without how long ago something was: that differs by a second or two.
  USED="$({ sed -n 6p <<< "$pages" | sed 's/.*System status//'; tr '\n' '~' <<< "$checks"; } | sed -E 's/([0-9]+ (secs?|mins?|hours?) ?)+/SOME TIME /g')"
}

ALLOW="$SCRIPT_DIR/lib/compare-installs-moodle.json"
# GAP: set for a site whose host can't be in an email address (lib/moodle-ready-gap.py).
GAP=''
# two_ways LABEL NAME [used]: two sites with the same details, one each way, compared; with used, both are used after that.
two_ways() {
  local since until side problems from keys=() use=()
  since="$(sites_time)" from="$(date +%s)"
  new_site "$2-ready" && start_app || { fail "$1: the first site"; return; }
  new_site "$2-own" && start_app -e CLOUVE_READY_DATABASE=off || { fail "$1: the second site"; return; }
  for side in ready own; do
    use_site "$2-$side"
    wait_for_start
    take "$2-$side"
    until="$(sites_time)"
    working_site "$1, $side" "$side" "$from"
    keys+=("$DRAWN")
    printf '%s\n' "$DRAWN" > "$SCRATCH/$2-$side.draws"
    secrets > "$SCRATCH/$2-$side.secrets"
    assert_eq "$1, $side: the default theme's styles are made, so the first visitor doesn't wait for them" "yes" \
      "$(docker exec "$APP" sh -c 'ls /var/moodledata/localcache/theme/*/boost/css/' 2> /dev/null | grep -q '\.css$' && echo yes || echo no)"
    if [ "$side" = own ]; then
      assert_eq "$1, own: the log says why the file wasn't used" "1" "$(lines "$(no_line "CLOUVE_READY_DATABASE is off")")"
    else
      assert_eq "$1, ready: ... and has no line that it wasn't used" "0" "$(lines "database isn't used")"
    fi
  done
  if [ -n "$GAP" ]; then
    python3 -I "$SCRIPT_DIR/lib/moodle-ready-gap.py" "$SCRATCH/$2-ready.sql" "$SCRATCH/$2-own.sql" \
      "$INSTALLER/moodle-ready.sql.gz" > "$SCRATCH/$2-closed.sql" 2> "$SCRATCH/$2.gap" &&
      mv "$SCRATCH/$2-closed.sql" "$SCRATCH/$2-ready.sql"
    assert_eq "$1: the ready way has no no-reply address either, and only that row's number is missing" "" "$(cat "$SCRATCH/$2.gap")"
  fi
  problems="$(python3 -I "$SCRIPT_DIR/lib/compare-installs.py" --allow "$ALLOW" \
    --since "$since" --until "$until" "$SCRATCH/$2-ready.sql" "$SCRATCH/$2-own.sql" --files "$SCRATCH/$2-ready.tar" "$SCRATCH/$2-own.tar" 2>&1)"
  if grep -qE "^compared $TABLES tables, [0-9]{5} rows, .*, all allowed\$" <<< "$problems"; then
    pass "$1: both ways leave the same site ($problems)"
  else
    fail "$1: both ways leave the same site"
    head -n 40 <<< "$problems" | cut -c1-400 | sed 's/^/       /'
  fi
  assert_eq "$1: the code's files are the same" "$(cat "$SCRATCH/$2-own.code")" "$(cat "$SCRATCH/$2-ready.code")"
  assert_eq "$1: each site drew its own task times" "differ" "$([ "${keys[0]}" != "${keys[1]}" ] && echo differ || echo "the same: ${keys[0]}")"
  for side in ready own; do
    use_site "$2-$side"
    assert_eq "$1, $side: the admin signs in, and a wrong password doesn't" "in refused" "$(visit "$MOODLE_PASSWORD") $(visit "x$MOODLE_PASSWORD")"
    if [ "${3:-}" = used ]; then used "$1, $side"; use+=("$USED"); fi
  done
  [ "${3:-}" = used ] || return 0
  assert_eq "$1: Moodle's own checks say the same about both" "${use[1]}" "${use[0]}"
}
# secrets: each value of the site's that no other site may have, one a line. MySQL gives checksums, so none of them is printed.
secrets() {
  sql "SELECT 'identifier', SHA2(LEFT(value, 32), 256) FROM mdl_config WHERE name = 'siteidentifier'
    UNION ALL SELECT 'calendar salt', SHA2(value, 256) FROM mdl_config WHERE name = 'calendar_exportsalt'
    UNION ALL SELECT CONCAT(plugin, ' ', name), SHA2(value, 256) FROM mdl_config_plugins WHERE name IN ('privatekey', 'kid', 'lti_13_privatekey', 'lti_13_kid')
    UNION ALL SELECT CONCAT('password of account ', id), SHA2(password, 256) FROM mdl_user
    UNION ALL SELECT CONCAT('one-time task ', id), identityhash FROM mdl_task_adhoc
    ORDER BY 1"
}
# ready_site_says NAME=VALUE...: ready-site.php run once more in the site's container with those names, the password PASS.
ready_site_says() {
  local set=() pair
  for pair in "$@"; do set+=(-e "$pair"); done
  printf '%s\n' "$PASS" | docker exec -i -u www-data ${set[@]+"${set[@]}"} "$APP" php "$IN/ready-site.php" /var/www/html CLOUVE-PER-SITE 2>&1
}
case_same() {
  local id from one two draws before out PASS="$MOODLE_PASSWORD"
  local names=("MOODLE_SITE_NAME=$SCHOOL" "MOODLE_SHORTNAME=$SHORT" "MOODLE_USERNAME=$LOGIN" "MOODLE_EMAIL=$EMAIL")
  from="$(date +%s)"
  new_site same-two && start_app || { fail "same: the third site"; return; }
  two_ways "same" same used
  use_site same-ready
  id="$(setting siteidentifier)"
  assert_eq "same: the identifier's copies in moodledata are this site's" "1 2" \
    "$(docker exec "$APP" cat /var/moodledata/muc/config.php | grep -c "'$(printf '%s' "$id" | md5sum | cut -d' ' -f1)'") $(docker exec "$APP" sh -c 'cat /var/moodledata/cache/bootstrap.php; echo; cat /var/moodledata/localcache/bootstrap.php' | grep -cF "$id")"
  assert_eq "same: the site's own address is stored, with the container's" "$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$APP")" \
    "$(sql "SELECT ip_address FROM mdl_mnet_host WHERE wwwroot = '$ADDRESS'")"
  start_app
  wait_for_start
  assert_eq "same: a restart of the ready site installs nothing and keeps it" "done 0 0 $id in" \
    "$GOT $(lines "ready-made database") $(lines "$FIRST_LINE") $(setting siteidentifier) $(visit "$MOODLE_PASSWORD")"

  one="$(cat "$SCRATCH/same-ready.secrets")" draws="$(cat "$SCRATCH/same-ready.draws")"
  use_site same-two
  wait_for_start
  working_site "same, the third" ready "$from"
  two="$(secrets)"
  assert_eq "same: the first and the third have the same 11 kinds of keys, and share none of them" "11 11 0" \
    "$(cut -f1 <<< "$one" | sort -u | wc -l) $(comm -12 <(cut -f1 <<< "$one" | sort) <(cut -f1 <<< "$two" | sort) | wc -l) $(comm -12 <(sort <<< "$one") <(sort <<< "$two") | wc -l)"
  assert_eq "same: ... nor the task times that Moodle draws" "differ" "$([ "$draws" != "$DRAWN" ] && echo differ || echo "the same: $DRAWN")"

  settings() { in_db mysqldump -h127.0.0.1 -umoodle --no-tablespaces --skip-comments moodle mdl_config mdl_config_plugins mdl_user mdl_course mdl_mnet_host mdl_task_scheduled | sha256sum; }
  before="$(settings)"
  assert_eq "same: ready-site.php refuses a site in use, and writes nothing" \
    "✗ Error: the new site couldn't be set up: this isn't a copy that was just loaded (core\\exception\\coding_exception) same" \
    "$(ready_site_says "${names[@]}") $([ "$before" = "$(settings)" ] && echo same || echo changed)"
  # From here on it isn't a site any more, but a database that looks as if it had just been loaded.
  sql "UPDATE mdl_config SET value = '0' WHERE name = 'rolesactive'; UPDATE mdl_config SET value = '' WHERE name = 'siteidentifier'"
  assert_eq "same: ... or one whose identifier is still in moodledata" "✗ Error: the new site couldn't be set up: this isn't a copy that was just loaded (core\\exception\\coding_exception)" \
    "$(ready_site_says "${names[@]}")"
  docker exec "$APP" rm -f /var/moodledata/cache/bootstrap.php /var/moodledata/localcache/bootstrap.php
  # Only the database says so here: Moodle makes those two files again as soon as it runs with an identifier.
  sql "UPDATE mdl_config SET value = '1' WHERE name = 'rolesactive'"
  before="$(settings)"
  assert_eq "same: ... or one that counts as installed and has no identifier, and writes nothing" \
    "✗ Error: the new site couldn't be set up: this isn't a copy that was just loaded (core\\exception\\coding_exception) same" \
    "$(ready_site_says "${names[@]}") $([ "$before" = "$(settings)" ] && echo same || echo changed)"
  sql "UPDATE mdl_config SET value = '0' WHERE name = 'rolesactive'"
  before="$(settings)"
  out="$(for k in MOODLE_SITE_NAME= MOODLE_SHORTNAME= MOODLE_SHORTNAME=0 MOODLE_USERNAME= MOODLE_USERNAME=guest MOODLE_EMAIL= MOODLE_EMAIL=nobody; do ready_site_says "${names[@]}" "$k"; echo; done
    for PASS in '' admin 0; do ready_site_says "${names[@]}"; echo; done)"
  assert_eq "same: ... and each name, email and password that Moodle's installer doesn't take" "10 of 10 same" \
    "$(grep -cxF "✗ Error: the new site couldn't be set up: a name, the email or the password isn't one that Moodle's installer takes (core\\exception\\coding_exception)" <<< "$out") of $(grep -c . <<< "$out") $([ "$before" = "$(settings)" ] && echo same || echo changed)"
}
case_odd() {
  SCHOOL="St. O'Brien \"Test\" \$HOME \`id\` \\n 100% 🎓 مدرسة"
  SHORT="O'B \"T\" \$1 \\ % 🎓"
  FULL="Zoë O'Brien\\ \$1 %s 🎓 علي"
  LOGIN="Zoë_O'Brien"
  MOODLE_PASSWORD="Aa1'\"\$HOME\\n%s🎓مرحبا"
  DB_OPTS=(-e TZ=Asia/Kolkata)
  printf 'date.timezone = Asia/Kolkata\n' > "$SCRATCH/zone.ini"
  chmod 644 "$SCRATCH/zone.ini"
  APP_OPTS=(-v "$SCRATCH/zone.ini:/usr/local/etc/php/conf.d/zz-zone.ini:ro")
  # Until a zone is chosen, a new site's is PHP's own. The file was made with the image's PHP, and here a site has another.
  # The zone that is chosen takes its place in both ways, so only the logs of the settings still have it.
  python3 -I - "$ALLOW" > "$SCRATCH/odd.json" <<'PY'
import json, sys
allow = json.load(open(sys.argv[1]))
zone, why = r"(Europe/London|Asia/Kolkata)", "Moodle's default time zone is PHP's own, which this case changes."
for table, row, column, pattern in (
        ("mdl_config_log", {"id": "347"}, "value", zone),
        ("mdl_config_log", {"id": "1833"}, "oldvalue", zone),
        ("mdl_logstore_standard_log", {"objecttable": "config_log", "objectid": "347"}, "other",
         r'a:4:\{s:4:"name";s:8:"timezone";s:8:"oldvalue";N;s:5:"value";s:\d+:"' + zone + r'";s:6:"plugin";N;\}'),
        ("mdl_logstore_standard_log", {"objecttable": "config_log", "objectid": "1833"}, "other",
         r'\{"name":"timezone","oldvalue":"' + zone.replace("/", r"\\/") + r'","value":"Asia\\/Riyadh","plugin":null\}')):
    allow["rows"].append({"table": table, "where": row, "column": column, "kind": "pattern", "pattern": pattern, "must_differ": True, "why": why})
json.dump(allow, sys.stdout)
PY
  ALLOW="$SCRATCH/odd.json"
  two_ways "odd" odd
  local side stored=()
  for side in ready own; do
    use_site "odd-$side"
    stored+=("$(sql "SELECT HEX(CONCAT_WS('|', c.fullname, c.shortname, u.firstname, u.lastname, u.username)) FROM mdl_course c, mdl_user u WHERE c.format = 'site' AND u.id = 2")")
  done
  assert_eq "odd: both ways store what was typed" "$SCHOOL|$SHORT|Zoë O'Brien\\ \$1 %s 🎓|علي|$LOGIN" \
    "$(python3 -Ic 'import sys; a, b = (bytes.fromhex(x).decode() for x in sys.argv[1:]); print(a if a == b else a + " and " + b)' "${stored[@]}")"
}
case_defaults() { SCHOOL='' SHORT='' FULL='' LOGIN='' EMAIL='' ZONE=''; two_ways "defaults" defaults; }
case_ip() { GAP=yes HOST=ten.example.test ADDRESS=https://10.9.8.7; two_ways "ip" ip; }
case_localhost() { GAP=yes HOST=local.example.test ADDRESS=https://localhost; two_ways "localhost" localhost; }

case_bad_email() {
  EMAIL=nobody
  new_site bad-email && start_app || { fail "bad-email: the site"; return; }
  wait_for_start
  assert_eq "bad-email: both ways refuse it, and the start ends with nothing installed" "exited 1 1 0 installing " \
    "$GOT $(lines "$FALLBACK_LINE") $(lines "[clouve-start] Moodle was installed") $(record_state)"
}

# refused NAME WHY [docker run options...]: a real first install that can't use the file.
refused() {
  local from
  from="$(date +%s)"
  new_site "$1" && start_app "${@:3}" || { fail "$1: the site"; return; }
  wait_for_start
  working_site "$1" own "$from"
  assert_eq "$1: the log says why" "1 1" "$(lines "database isn't used") $(grep -cE -- "$2" <<< "$LOG")"
}
case_refused_http() { ADDRESS=http://learn.example.test; refused refused-http "the site's address doesn't start with https://\."; }
case_refused_series() {
  docker image inspect "$OTHER_IMAGE" > /dev/null 2>&1 || docker pull -q "$OTHER_IMAGE" > /dev/null || { fail "refused-series: no image $OTHER_IMAGE"; return; }
  # A newer series than the file's: Moodle's own installer refuses an older one too.
  SITE_DB_IMAGE="$OTHER_IMAGE"
  refused refused-series "it was made on MySQL 8\.4, and the database server is 9\."
}
case_refused_code() {
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" "$PACKAGE/public/mod/forum/version.php" > "$SCRATCH/version.now"
  python3 -I - "$SCRATCH/version.now" "$SCRATCH/version.php" << 'PY' || { fail "refused-code: the forum's version isn't where this test expects it"; return; }
import re, sys
text, n = re.subn(r"(?m)^(\$plugin->version\s*=\s*)(\d+)", lambda m: m[1] + str(int(m[2]) + 1), open(sys.argv[1]).read())
assert n == 1
open(sys.argv[2], "w").write(text)
PY
  chmod 644 "$SCRATCH/version.php"
  refused refused-code "it wasn't made from this image's Moodle code\." -v "$SCRATCH/version.php:$PACKAGE/public/mod/forum/version.php:ro"
}
case_refused_damaged() {
  head -c 50000 "$INSTALLER/moodle-ready.sql.gz" > "$SCRATCH/damaged.gz"
  chmod 644 "$SCRATCH/damaged.gz"
  refused refused-damaged "the file isn't the one its record names\." -v "$SCRATCH/damaged.gz:$IN/moodle-ready.sql.gz:ro"
}

case_other_table() {
  local from
  from="$(date +%s)"
  new_site other-table && db_up || { fail "other-table: its database"; return; }
  sql "CREATE TABLE school_notes (note VARCHAR(20)); INSERT INTO school_notes VALUES ('kept')"
  start_app
  wait_for_start
  working_site "other-table" ready "$from"
  assert_eq "other-table: the other table is as it was" "kept" "$(sql 'SELECT note FROM school_notes')"
}

# in_same_start NAME ERROR [docker run options...]: a site whose first try, from the file, fails with the line ERROR: the
# same start clears it and Moodle's own installer makes the site.
in_same_start() {
  local from
  from="$(date +%s)"
  new_site "$1" && start_app "${@:3}" || { fail "$1: the site"; return; }
  wait_for_start
  working_site "$1" own "$from"
  assert_eq "$1: the log says why the first try failed, and that it was cleared, once" "1 1 0" "$(lines "✗ Error: $2") $(lines "$FALLBACK_LINE") $(lines "$CUT_LINE")"
  assert_eq "$1: the admin signs in" "in" "$(visit "$MOODLE_PASSWORD")"
}
# in_next_start LABEL: starts again after a cut one, and checks that the site is installed again by Moodle's own installer.
in_next_start() {
  local from
  from="$(date +%s)"
  assert_eq "$1: the cut start leaves S/installing" "installing " "$(record_state)"
  start_app
  wait_for_start
  working_site "$1, the next start" own "$from"
  assert_eq "$1, the next start: the log says that the first try was cut off, and so the file isn't used" "1 1 0" \
    "$(lines "$CUT_LINE") $(lines "$(no_line "an earlier try at this install was cut off")") $(lines "$FALLBACK_LINE")"
}

case_load_fails() {
  made_up_file mixed < <(mixed_sql)
  in_same_start load-fails "the ready-made database didn't load (status 1)" "${READY_MOUNT[@]}"
}
# cut_load CASE COMMAND...: a load held after its first table, then the docker COMMAND that ends its container.
cut_load() {
  local name="$1" n
  shift
  new_site "$name" && hold_at_first_table && start_app || { fail "$name: the site"; return; }
  if ! held_and_waiting; then fail "$name: the load is held after its first table"; release_hold; return; fi
  "$@" "$APP" > /dev/null
  timeout 60 docker wait "$APP" > /dev/null
  release_hold
  sleep 5
  n="$(moodle_tables)"
  # docker logs: of a container that has ended, so all of it
  LOG="$(docker logs "$APP" 2>&1)"
  assert_eq "$name: the container has ended, part of the tables are there, and nothing else began" "ended yes 0 1" \
    "$(running && echo runs || echo ended) $( ((n > 0 && n < TABLES)) && echo yes || echo "$n") $(lines "$FALLBACK_LINE") $(lines "$FIRST_LINE")"
  sleep 5
  assert_eq "$name: ... and no more tables come" "$n" "$(moodle_tables)"
  in_next_start "$name"
}
case_load_cut() { cut_load load-cut docker kill; }
case_load_stop() { cut_load load-stop docker stop -t 60; }
# The request comes while the load is held, and only then the load fails: its connections are ended in MySQL. The 60 seconds
# for that count from the request: on a busy machine the site and the held load alone can take longer.
case_stop_fails() {
  local id n end
  new_site stop-fails && hold_at_first_table && start_app || { fail "stop-fails: the site"; return; }
  if ! held_and_waiting; then fail "stop-fails: the load is held after its first table"; release_hold; return; fi
  docker kill -s TERM "$APP" > /dev/null
  end=$((SECONDS + 60))
  while running && ((SECONDS < end)); do
    for id in $(dbroot "SELECT id FROM information_schema.processlist WHERE user = 'moodle'"); do dbroot "KILL $id" > /dev/null; done
    sleep 0.2
  done
  n="$(moodle_tables)"
  # docker logs: of a container that has ended, or else the check below fails
  LOG="$(docker logs "$APP" 2>&1)"
  assert_eq "stop-fails: the load failed, and the start ended there as it was asked to, with status 0" "1 1 ended 0" \
    "$(lines "✗ Error: the ready-made database didn't load (status 1)") $(lines "The container was asked to stop before Apache was started; stopping.") $(running && echo runs || echo ended) $(docker inspect -f '{{.State.ExitCode}}' "$APP")"
  release_hold
  assert_eq "stop-fails: nothing was cleared, Moodle's own installer didn't begin, and the next start is a redo" "0 1 yes installing " \
    "$(lines "$FALLBACK_LINE") $(lines "$FIRST_LINE") $( ((${n:-0} > 0 && n < TABLES)) && echo yes || echo "${n:-none}") $(record_state)"
}
# D506-36: the last look at a stop request used to come before the permissions, so one that came later was forgotten and
# Apache started. cron's start, one of the last steps before Apache's, waits here until the request is there. The 30 seconds
# to end in count from cron's start: the permissions of all of Moodle's files alone can take longer on a busy machine. First a
# SIGTERM in the site's first start, then a SIGWINCH, the image's own stop signal, in the next one.
case_stop_late() {
  local how
  printf '%s\n' '#!/bin/sh' '[ "$*" != "cron start" ] || until [ -e /tmp/go ]; do sleep 0.1; done' 'exit 0' > "$SCRATCH/service"
  chmod 755 "$SCRATCH/service"
  new_site stop-late || { fail "stop-late: the site"; return; }
  for how in TERM WINCH; do
    start_app -v "$SCRATCH/service:/usr/sbin/service:ro" || { fail "stop-late, $how: the start"; return; }
    if ! wait_for_line "Setting permissions for Moodle files" 600; then fail "stop-late, $how: the start gets to the permissions"; return; fi
    docker kill -s "$how" "$APP" > /dev/null
    if ! wait_for_line "Starting cron daemon for Moodle scheduled tasks..." 600; then fail "stop-late, $how: the start gets to cron"; return; fi
    docker exec "$APP" touch /tmp/go
    timeout 30 docker wait "$APP" > /dev/null
    # docker logs: of a container that has ended, or else the check below fails
    LOG="$(docker logs "$APP" 2>&1)"
    assert_eq "stop-late, $how: the start ended as it was asked to, with status 0 and before Apache started, and the site counts as installed" \
      "ended 0 1 1 installed " "$(running && echo runs || echo ended) $(docker inspect -f '{{.State.ExitCode}}' "$APP") $(lines "Starting cron daemon for Moodle scheduled tasks...") $(lines "The container was asked to stop before Apache was started; stopping.") $(record_state)"
  done
  start_app
  wait_for_start
  assert_eq "stop-late, the next start: it serves the site, and installs nothing" "done 0 0" "$GOT $(lines "$FIRST_LINE") $(lines "$LOAD_LINE")"
  assert_eq "stop-late, the next start: the admin signs in" "in" "$(visit "$MOODLE_PASSWORD")"
}
case_load_frozen() {
  local n=0 end
  new_site load-frozen && start_app || { fail "load-frozen: the site"; return; }
  end=$((SECONDS + 600))
  until ((${n:-0} >= 60)); do
    if ((SECONDS > end)) || ! running; then
      fail "load-frozen: the load doesn't get to 60 tables (${n:-none} are there)"
      # docker logs: to show where it was, after the FAIL
      LOG="$(docker logs "$APP" 2>&1)"
      show_tail
      return
    fi
    sleep 0.1
    n="$(moodle_tables)"
  done
  docker pause "$APP" > /dev/null
  docker rename "$APP" "$RUN-frozen"
  n=0
  # Until each statement that was under way has ended in MySQL.
  until [ "$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'moodle' AND command <> 'Sleep'")" = 0 ] || ((n++ > 100)); do sleep 0.2; done
  assert_eq "load-frozen: MySQL has the three connections, for a minute at most, with no transaction open and no table held" "3 60 0 0" \
    "$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'moodle' AND command = 'Sleep'") $(dbroot "SELECT GROUP_CONCAT(DISTINCT v.variable_value) FROM performance_schema.variables_by_thread v JOIN performance_schema.threads t USING (thread_id) WHERE v.variable_name = 'wait_timeout' AND t.processlist_user = 'moodle'") $(dbroot "SELECT COUNT(*) FROM information_schema.innodb_trx") $(dbroot "SELECT COUNT(*) FROM performance_schema.metadata_locks m JOIN performance_schema.threads t ON t.thread_id = m.owner_thread_id WHERE m.object_type = 'TABLE' AND t.processlist_user = 'moodle'")"
  assert_eq "load-frozen: part of the tables are there" "yes" "$(n="$(moodle_tables)"; ((n >= 60 && n < TABLES)) && echo yes || echo "$n")"
  in_next_start "load-frozen"
}

case_site_cut() {
  changed_script site-cut "$LAST_WRITE" 'fwrite(STDERR, "[test] all but the last write is done\n"); sleep(900);' || { fail "site-cut: its script"; return; }
  new_site site-cut && start_app "${SITE_MOUNT[@]}" || { fail "site-cut: the site"; return; }
  if ! wait_for_line "[test] all but the last write is done" 600; then fail "site-cut: ready-site.php waits before its end"; return; fi
  docker kill "$APP" > /dev/null
  assert_eq "site-cut: the kill left all the tables, the admin, and a Moodle that doesn't count as installed" "$TABLES 1 0" \
    "$(moodle_tables) $(sql "SELECT COUNT(*) FROM mdl_user WHERE username = '$LOGIN'") $(setting rolesactive)"
  in_next_start "site-cut"
}
# with_script NAME OLD NEW ERROR: in_same_start with a changed ready-site.php.
with_script() {
  changed_script "$1" "$2" "$3" || { fail "$1: its script"; return; }
  in_same_start "$1" "$4" "${SITE_MOUNT[@]}"
}
case_site_fails() {
  local at
  # It leaves a process of www-data's, out of its session. install.sh ends before its own reap, so the entrypoint's has to
  # end that one before root clears the site.
  # shellcheck disable=SC2016  # PHP code
  with_script site-fails "$LAST_WRITE" 'exec("setsid -f sleep 7777 > /dev/null 2>&1 < /dev/null"); throw new \moodle_exception("[test] made up, with a value");' "the new site couldn't be set up: the end of the install (core\\exception\\moodle_exception)"
  assert_eq "site-fails: what the error held isn't in the log" "0" "$(lines "[test] made up")"
  at="$(awk -v fallback="$FALLBACK_LINE" '/^\[clouve-www-data\] the install: stopped 1 process/ { printf "ended " }
    $0 == fallback { printf "cleared " }' <<< "$LOG")"
  assert_eq "site-fails: the process that it left was ended before the site was cleared" "ended cleared " "$at"
}
case_site_hangs() {
  sed 's/^READY_DB_STEP_LIMIT=300$/READY_DB_STEP_LIMIT=60/' "$INSTALLER/ready-db.sh" > "$SCRATCH/limit.sh"
  chmod 755 "$SCRATCH/limit.sh"
  changed_script site-hangs "$LAST_WRITE" 'sleep(900);' || { fail "site-hangs: its script"; return; }
  in_same_start site-hangs "ready-site.php didn't finish within 60 s" "${SITE_MOUNT[@]}" -v "$SCRATCH/limit.sh:$IN/ready-db.sh:ro"
}
case_site_marker() {
  with_script site-marker "\$DB->set_field('adminpresets', 'site', \$CFG->wwwroot, ['site' => \$mark]);" "" \
    "the new site's database couldn't be checked, or still has a value that isn't the site's own (2)"
}
case_site_file() {
  with_script site-file "$LAST_WRITE" "$LAST_WRITE mkdir(\"\$CFG->dataroot/temp/deep\"); file_put_contents(\"\$CFG->dataroot/temp/deep/x\", \"\\0a\$mark\");" \
    "the new site's files couldn't be checked, or one has a value that isn't the site's own (0)"
}
case_site_stamps() {
  with_script site-stamps "\$step = 'the stored files';" "\$step = 'the stored files'; \$DB->set_field('files', 'contenthash', sha1('another image'), ['filename' => 'smile.png']);" \
    "the new site couldn't be set up: the stored files (core\\exception\\coding_exception)"
}
case_site_identifier() {
  with_script site-identifier "$LAST_WRITE" "$LAST_WRITE set_config('siteidentifier', '');" \
    "the new site has no identifier of its own, or Moodle doesn't count as installed (10)"
}
case_site_unfinished() {
  with_script site-unfinished "$LAST_WRITE" "" "the new site has no identifier of its own, or Moodle doesn't count as installed (01)"
}

case_not_cleared() {
  # shellcheck disable=SC2016  # PHP code
  changed_script not-cleared "$LAST_WRITE" '$DB->change_database_structure("CREATE TABLE `mdl_Odd-one` (a INT)"); throw new \coding_exception("x");' ||
    { fail "not-cleared: its script"; return; }
  new_site not-cleared && start_app "${SITE_MOUNT[@]}" || { fail "not-cleared: the site"; return; }
  wait_for_start
  assert_eq "not-cleared: the start ends, with nothing installed over what is left" "exited 1 installing $((TABLES + 1)) 1" \
    "$GOT $(record_state)$(moodle_tables) $(lines "$FIRST_LINE")"
  assert_eq "not-cleared: the log says what is left" "1 1" \
    "$(lines "$FALLBACK_LINE") $(lines "a table in the site's database has a name the redo doesn't expect, so no table was removed")"
  # shellcheck disable=SC2016  # the backticks are SQL's
  sql 'DROP TABLE `mdl_Odd-one`'
  in_next_start "not-cleared"
}

case_limit() {
  local before
  # The limit runs out when the test says so: the watchdog's wait, the one sleep of 60 seconds in a start, lasts until
  # /tmp/over is there. Counted from the start, 60 seconds can be over before the load begins: with five sites and a busy
  # process on each of 4 cores the copy of the code took 3 minutes.
  printf '%s\n' '#!/bin/sh' '[ "$1" = 60 ] || exec /usr/bin/sleep "$@"' 'until [ -e /tmp/over ]; do /usr/bin/sleep 0.2; done' > "$SCRATCH/sleep"
  chmod 755 "$SCRATCH/sleep"
  new_site limit && hold_at_first_table && start_app -e CLOUVE_INSTALL_LIMIT_SECONDS=60 -v "$SCRATCH/sleep:/usr/local/bin/sleep:ro" || { fail "limit: the site"; return; }
  if ! held_and_waiting; then fail "limit: the load is held after its first table"; release_hold; return; fi
  before="$(moodle_tables)"
  docker exec "$APP" touch /tmp/over
  wait_for_start 300
  release_hold
  # What would go on after the stop gets the time to: the container waits 10 s more. The three statements that waited on
  # the hold end in MySQL now, whatever became of their clients, so there can be three tables more, and no other.
  sleep 10
  docker_log_caught_up "$APP" "" 60 && LOG="$DOCKER_LOG"
  assert_eq "limit: the start stops at the limit and waits, with S/installing" "stopped true installing " \
    "$GOT $(docker inspect -f '{{.State.Running}}' "$APP") $(record_state)"
  assert_eq "limit: ... its line says so, and neither the redo nor Moodle's own installer runs" "1 0 1 no more tables" \
    "$(lines "Moodle's first install didn't finish within 1 minute") $(lines "$FALLBACK_LINE") $(lines "$FIRST_LINE") $(n="$(moodle_tables)"; ((n <= before + 3)) && echo "no more tables" || echo "$before tables, then $n")"
}

case_time() {
  local side from took=()
  DB_OPTS=(--cpus 0.5 -m 2g --memory-swap 2g)
  from="$(date +%s)"
  new_site time-ready && db_up && new_site time-own && db_up || { fail "time: the databases"; return; }
  use_site time-ready; start_app --cpus 1 -m 2g --memory-swap 2g
  use_site time-own; start_app --cpus 1 -m 2g --memory-swap 2g -e CLOUVE_READY_DATABASE=off
  for side in ready own; do
    use_site "time-$side"
    wait_for_start 1800
    working_site "time, $side" "$side" "$from"
    took+=("$(sed -n 's/^\[clouve-start\] Moodle was installed .* The database step took \([0-9]*\) s\.$/\1/p' <<< "$LOG")")
  done
  if ((${took[0]:-999} * 100 <= ${took[1]:-0} * 40)); then
    pass "time: the database step took ${took[0]} s from the file and ${took[1]} s without it ($((100 - took[0] * 100 / took[1]))% shorter)"
  else
    fail "time: the database step took ${took[0]:-?} s from the file and ${took[1]:-?} s without it, which isn't 60% shorter"
  fi
}

# --- the run -----------------------------------------------------------------------------------------------------
echo "Moodle's ready-made database: $APP_IMAGE and $DB_IMAGE"
PIDS=()
finish() {
  # Each case's shell removes its own sites when it ends. A run that is stopped shows what its cases had said so far.
  local pid
  [ ${#PIDS[@]} = 0 ] || tail -n +1 "$SCRATCH"/*.out
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do kill "$pid" 2> /dev/null; done
  wait
  docker ps -aq --filter "name=^$PREFIX-" | xargs -r docker rm -f -v > /dev/null 2>&1 # a case that was stopped half way
  docker rmi "$PREFIX-refuses" > /dev/null 2>&1
  rm -rf -- "$SCRATCH"
}
trap finish EXIT
trap 'exit 130' INT TERM
# sites CASE: how many sites it has at once.
sites() { case "$1" in record | mark | usable | step | checked | load-orphans) echo 0 ;; same) echo 3 ;; odd | defaults | ip | localhost | make | make-refuses | time) echo 2 ;; *) echo 1 ;; esac; }
sites_max="${MOODLE_READY_TEST_SITES:-8}"
# sites_now: how many sites the cases that still run have.
sites_now() { local i n=0; for i in "${!PIDS[@]}"; do ! kill -0 "${PIDS[$i]}" 2> /dev/null || n=$((n + $(sites "${CASES[$i]}"))); done; echo "$n"; }
for c in "${CASES[@]}"; do
  while (($(sites_now) > 0 && $(sites_now) + $(sites "$c") > sites_max)); do sleep 1; done
  (
    trap 'release_hold; cleanup' EXIT
    trap 'exit 143' INT TERM
    t=$SECONDS
    declare -F "case_${c//-/_}" > /dev/null || fail "$c: this test has no case_${c//-/_}"
    "case_${c//-/_}"
    echo "  ($c took $((SECONDS - t)) s)"
  ) > "$SCRATCH/$c.out" 2>&1 &
  PIDS+=($!)
done
i=0
for c in "${CASES[@]}"; do
  wait "${PIDS[$i]}"
  i=$((i + 1))
  echo "$c:"
  cat "$SCRATCH/$c.out"
  # A case that dies (an unset variable) says no FAIL, and the checks it didn't get to are missing.
  tail -n 1 "$SCRATCH/$c.out" | grep -qF "  ($c took " || fail "$c: the case died before its end"
  # And one that made no check at all has its last line too.
  grep -qF -- "$(printf "  ${GREEN}PASS${NC} ")" "$SCRATCH/$c.out" || fail "$c: the case made no check that passed"
done
PIDS=()
if [ -e "$SCRATCH/failed" ]; then echo "FAILED"; exit 1; fi
echo "PASSED"
