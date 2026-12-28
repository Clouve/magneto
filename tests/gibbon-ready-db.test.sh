#!/bin/bash
# ============================================================================
# Gibbon's ready-made database: a new site gets from it exactly what Gibbon's own installer makes, sooner, and every
# start that can't use it installs the way it did before (release 5.0.6)
# ============================================================================
# A first install used to run gibbon.sql: 208 tables, then 414 ALTER TABLE statements that rebuild them, most of the
# install's time on the listing's MySQL. The image now carries the result, gibbon-ready.sql.gz, and its record,
# gibbon-ready.json (apps/gibbon/ready-db/make.sh makes both; installer/ready-db.sh says when a start uses them).
#
# Cases (default: all but time). Each installs sites of its own, and several run side by side.
#   record      the image's file and record are this checkout's; the record names the image's Gibbon, its gibbon.sql, its
#               MySQL series and the file. It fails when Gibbon was moved on and make.sh wasn't run.
#   make        apps/gibbon/ready-db/make.sh: the image gives this checkout's file again, byte for byte. A gibbon.sql with a
#               procedure and an event, a trigger, or a utf8mb4 table, is refused with their names, and nothing is written.
#   compare     tests/lib/compare-installs.py itself, on small made-up dumps and tar files: it passes only what the list
#               allows, and names each other difference, a value of the wrong kind, a key two sites share, and an entry
#               that finds nothing.
#   usable      ready_db_usable in the image, on a stand-in database: yes only when everything fits, and for each thing
#               that doesn't, one line with the reason; nothing is written.
#   load        ready_db_load on a real MySQL: all 208 tables; status not 0 and nothing written over for a table that is
#               there already, a file cut short, a load that leaves some tables full, some empty and some missing,
#               connections that are lost between two statements (MySQL restarted: the clients must not connect again
#               and go on), a load past its limit, and a file with a row or a table fewer than its record says. When it
#               returns, none of its clients still runs. The count of tables and rows shares the load's limit.
#   load-orphans the shell that runs ready_db_load ended with KILL, on stand-in clients that hang: every client ends with it,
#               and so does what unzips the file. One that ends before a client is tied to it leaves none either.
#   same        two sites with the same details, one from the file and one with CLOUVE_READY_DATABASE=off: every table
#               definition, every row and every stored file is the same but for what tests/lib/compare-installs-gibbon.json
#               lists (tests/lib/compare-installs.py). The admin signs in to both through Gibbon's own form, a wrong
#               password doesn't, and each log says which way the site was installed.
#   odd         the same with an apostrophe, both quotes, $, a backslash, %, an emoji and Arabic in the school's name, the
#               admin's name and the password, an https address, and a school and a MySQL server that aren't on UTC.
#               Only the emoji goes out of the names (D506-26).
#   emoji       the same with an emoji first in the school's and the admin's name, and in the middle of the last name: the
#               site has the names without it, and its page says so.
#   install-steps  install.sh by itself, with stand-ins for its steps: each argument, each step that fails or hangs, and what it
#               tells auto.php, whatever the container's environment says.
#   storable    gibbon_storable_names on 45 names, as the start runs it and straight, and where the start calls it.
#   refused     real first installs that can't use the file: another MySQL series (8.4), a gibbon.sql that isn't the
#               file's, a damaged file, and DEMO_DATA=Y. Each is a working site made by Gibbon's own installer.
#   other-table a database that holds a table of something else: the site installs from the file and the table stays.
#   language-fails  auto.php's update of the site's language failing after the load: auto.php ends there, and the same start
#               goes on as in load-fails.
#   load-fails  a load that fails with some tables full, some empty and some missing: the same start clears it and
#               Gibbon's own installer makes the site.
#   load-cut    the start killed during the load (a root session in the database holds it there): the next start clears
#               what is left and Gibbon's own installer makes the site.
#   load-stop   the same with a stop of the container (TERM, as a cluster ends a pod) instead of a kill.
#   load-frozen the start's node lost during the load, among the rows: the old container is frozen, so MySQL still has its
#               connections. The next start isn't held up by a lock of theirs, and MySQL drops them after a minute.
#   stop-fails  the container asked to stop during the load, which then fails: the start ends there and clears nothing.
#   stop-late   the container asked to stop in the last step of its start: the start ends there, and the next one serves the site.
#   auto-cut    the start killed inside auto.php, after the load.
#   auto-fails  auto.php failing after the load, with the admin already made and a process of its own left running: the same
#               start ends that, clears what is there, and Gibbon's own installer makes the site, with one admin.
#   auto-hangs  auto.php hanging after the load: it is ended at the step's limit (30 s here), and the same start goes on as
#               in auto-fails.
#   school-hangs the same with school-year.sh, the step after auto.php.
#   not-cleared a failed install whose tables can't all be removed: the start ends, and nothing is installed over them.
#               Once the odd table is gone, the next start installs the site.
#   limit       the set-up's limit passing during the load: the start stops as it does in Gibbon's own installer, and
#               doesn't go on to that installer.
#   time        only when it is named: both ways side by side at the listing's limits (MySQL 0.5 CPU and 1 GB, Gibbon 1
#               and 1), and the database step has to be at least 60% shorter. Run it on a quiet machine.
# "A working site" is: DONE!, Gibbon (not the stand-in) on port 80, one person, 208 gibbon tables, S/installed and no
# S/installing, and one line that says which way it was installed.
#
# Usage: bash tests/gibbon-ready-db.test.sh [--image gibbon=<ref>] [--image gibbon-mysql=<ref>] [--image mysql-other=<ref>]
#        [<case>...]
# The images default to r0.clv.zone/e2eorg/gibbon:latest and gibbon-mysql:latest (./build.sh gibbon first), and
# mysql-other to mirror.gcr.io/library/mysql:8.4. Containers, volumes and networks are named
# ${GIBBON_READY_TEST_PREFIX:-grd}-<pid>-<case>-..., and everything the run makes is removed at its end. Every docker run
# takes HOG_CPUSET's cores when it is set. GIBBON_READY_TEST_JOBS is how many cases run at once (default 6).
# GIBBON_READY_TEST_NETWORK=none is for a machine whose containers may join no Docker network: each MySQL runs without one,
# and its Gibbon shares its loopback. load-frozen is left out then, since the frozen Gibbon keeps port 80.
# Needs Docker and python3. About 10 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
INSTALLER="$REPO/apps/gibbon/image/installer"

APP_IMAGE=r0.clv.zone/e2eorg/gibbon:latest
DB_IMAGE=r0.clv.zone/e2eorg/gibbon-mysql:latest
OTHER_IMAGE=mirror.gcr.io/library/mysql:8.4
ALL=(record make compare usable install-steps storable load load-orphans same odd emoji refused other-table language-fails load-fails load-cut load-stop stop-fails stop-late load-frozen
  auto-cut auto-fails auto-hangs school-hangs not-cleared limit)
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        gibbon=?*) APP_IMAGE="${2#gibbon=}" ;;
        gibbon-mysql=?*) DB_IMAGE="${2#gibbon-mysql=}" ;;
        mysql-other=?*) OTHER_IMAGE="${2#mysql-other=}" ;;
        *) echo "--image takes gibbon=<ref>, gibbon-mysql=<ref> or mysql-other=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    time) CASES+=("$1") ;;
    *)
      if ! grep -qxF -- "$1" < <(printf '%s\n' "${ALL[@]}"); then
        sed -n 's/^# \{0,1\}//; /^Usage:/,/^Needs Docker and python3/p' "${BASH_SOURCE[0]}" >&2
        exit 2
      fi
      CASES+=("$1") ;;
  esac
  shift
done
if [ ${#CASES[@]} -eq 0 ]; then
  for c in "${ALL[@]}"; do [ "$c:${GIBBON_READY_TEST_NETWORK:-}" = load-frozen:none ] || CASES+=("$c"); done
fi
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

PREFIX="${GIBBON_READY_TEST_PREFIX:-grd}-$$"
SCRATCH="$(mktemp -d)" || exit 2
chmod 755 "$SCRATCH"
# Made-up passwords. They go to docker by name, from the environment, so no command line has them.
export MYSQL_PASSWORD=sample-db-password MYSQL_ROOT_PASSWORD=sample-root-password DB_PASSWORD=sample-db-password
# shellcheck disable=SC2016  # sh -c's own
IMAGE_ENV="$(docker run --rm --network none --entrypoint sh "$APP_IMAGE" -c 'echo "$GIBBON_VERSION $GIBBON_PATH"')"
read -r GIBBON_VERSION GIBBON_PATH <<< "$IMAGE_ENV"
[ -n "$GIBBON_PATH" ] || { echo "$APP_IMAGE doesn't say which Gibbon it has." >&2; exit 2; }
PACKAGE="/clouve/$GIBBON_PATH"

READY_LINE='[clouve-start] Gibbon was installed from the ready-made database.'
OWN_LINE='[clouve-start] Gibbon was installed by its own installer.'
FALLBACK_LINE="[clouve-start] Gibbon couldn't be installed from the ready-made database, so what that left is removed and Gibbon's own installer runs."
CUT_LINE="[clouve-start] Gibbon's first install on this volume was cut off"
no_line() { echo "[clouve-start] Gibbon's ready-made database isn't used: $1. Gibbon's own installer makes the database."; }

# --- a site ------------------------------------------------------------------------------------------------------
# Each case runs in a shell of its own, with the sites it makes in RUNS. new_site and use_site set RUN, APP and DB.
RUNS=() RUN='' APP='' DB=''
use_site() { RUN="$PREFIX-$1" APP="$PREFIX-$1-app" DB="$PREFIX-$1-db"; }
cleanup() {
  local run
  for run in ${RUNS[@]+"${RUNS[@]}"}; do
    docker rm -f -v "$run-app" "$run-frozen" "$run-db" > /dev/null 2>&1
    docker network rm "$run-net" > /dev/null 2>&1
    docker volume rm -f "$run-gibbon_data" > /dev/null 2>&1
  done
}
dock() { docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} "$@"; }
TEST_NETWORK="${GIBBON_READY_TEST_NETWORK:-}"
# app_network: the network of the site's Gibbon, where its MySQL answers as gibbon-db.
app_network() { if [ "$TEST_NETWORK" = none ]; then echo "container:$DB"; else echo "$RUN-net"; fi; }
# new_site NAME: an empty disk for Gibbon, and a new MySQL. DB_OPTS: more docker run options for it; DB_ARGS: mysqld's.
DB_OPTS=() DB_ARGS=() SITE_DB_IMAGE="$DB_IMAGE"
new_site() {
  use_site "$1"
  RUNS+=("$RUN")
  local net=(--network "$RUN-net" --network-alias gibbon-db)
  if [ "$TEST_NETWORK" = none ]; then
    net=(--network none --add-host=gibbon-db:127.0.0.1)
  else
    docker network create "$RUN-net" > /dev/null || return 1
  fi
  nd_make_new_disk "$RUN-gibbon_data" "$RUN" gibbon_data || return 1
  dock -d --name "$DB" "${net[@]}" -e MYSQL_DATABASE=gibbon -e MYSQL_USER=gibbon \
    -e MYSQL_PASSWORD -e MYSQL_ROOT_PASSWORD ${DB_OPTS[@]+"${DB_OPTS[@]}"} "$SITE_DB_IMAGE" ${DB_ARGS[@]+"${DB_ARGS[@]}"} > /dev/null
}
# start_app [docker run options...]: the Gibbon container on the site's disk, made again as a cluster does after a restart.
# The scheduled tasks are held off in every one, so none can write to a site while it is read.
SCHOOL="Sample School" FIRST=Sample LAST=Admin LOGIN=sample_admin INITIALS="" ADDRESS=http://localhost ZONE=America/Los_Angeles
export GIBBON_PASSWORD='Sample-Admin-1!'
printf '#!/bin/sh\nexit 0\n' > "$SCRATCH/no-cron.sh"
chmod 755 "$SCRATCH/no-cron.sh"
start_app() {
  docker rm -f "$APP" > /dev/null 2>&1
  dock -d --name "$APP" --network "$(app_network)" -e GIBBON_HOST=localhost -e DB_HOST=gibbon-db -e DB_NAME=gibbon \
    -e DB_USER=gibbon -e DB_PASSWORD -e "GIBBON_URL=$ADDRESS" -e "GIBBON_TITLE=$SCHOOL" \
    -e "GIBBON_SYSTEM_NAME=$SCHOOL" -e "GIBBON_ORGANISATION_NAME=$SCHOOL" -e "GIBBON_FIRSTNAME=$FIRST" \
    ${INITIALS:+-e "GIBBON_ORGANISATION_INITIALS=$INITIALS"} \
    -e "GIBBON_LASTNAME=$LAST" -e GIBBON_EMAIL=admin@example.invalid -e "GIBBON_USERNAME=$LOGIN" -e GIBBON_PASSWORD \
    -e "GIBBON_TIMEZONE=$ZONE" -e GIBBON_AUTOINSTALL=1 -e DEMO_DATA=N -v "$RUN-gibbon_data:/var/www/html" \
    -v "$SCRATCH/no-cron.sh:/clouve/gibbon/installer/gibbon-cron.sh:ro" "$@" "$APP_IMAGE" > /dev/null
}
running() { [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2> /dev/null)" = true ]; }
# wait_for_line TEXT SECONDS: until a line of the app's log holds TEXT.
# docker logs: it follows the log until the line is there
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
    if grep -qF '[clouve-start] STOPPED gibbon: ' <<< "$LOG"; then GOT=stopped; break; fi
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
sql() { in_db mysql -h127.0.0.1 -ugibbon gibbon -N -B -e "$1"; }
dbroot() { MYSQL_PWD="$MYSQL_ROOT_PASSWORD" docker exec -e MYSQL_PWD "$DB" mysql -h127.0.0.1 -uroot -N -B -e "$1" 2> /dev/null; }
db_up() {
  local end=$((SECONDS + 240))
  until [ "$(dbroot 'SELECT 1')" = 1 ]; do
    ((SECONDS < end)) || return 1
    sleep 1
  done
}
gibbon_tables() { sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'gibbon' AND table_name LIKE 'gibbon%'"; }
on_volume() { dock --rm --network none --entrypoint sh -v "$RUN-gibbon_data:/v" "$APP_IMAGE" -c "$1" 2> /dev/null; }
record_state() { on_volume 'cd /v/.clouve-state && for f in installing installed; do [ ! -e $f ] || printf "%s " $f; done'; }
show_tail() { echo "    the log's last lines:"; tail -n 25 <<< "$LOG" | sed 's/^/    | /'; }
# page PATH: the status that GET PATH answers with, and the stand-in's name when it is the stand-in.
page() {
  docker exec "$APP" curl -s -o /dev/null -D - -m 30 "http://localhost$1" 2> /dev/null | tr -d '\r' |
    sed -n 's/^HTTP\/[0-9.]* \([0-9]*\).*/\1/p; s/^[Xx]-[Cc]louve-[Ss]tandin: \(.*\)/standin-\1/p' | tr '\n' ' '
}
# working_site LABEL WAY [TIMES]: after wait_for_start, a working site that was installed WAY (ready or own), with auto.php having
# worked TIMES times (1).
working_site() {
  local tries=0 p want_ready=0 want_own=1
  if [ "$2" = ready ]; then want_ready=1 want_own=0; fi
  assert_eq "$1: the start gets to DONE!" "done" "$GOT"
  [ "$GOT" = "done" ] || { show_tail; return 1; }
  p="$(page /)"
  # Apache starts just after the entrypoint's last line; until then nothing answers, or the stand-in does.
  while [[ "$p" != "200 " && "$p" != "302 " ]] && ((tries++ < 30)); do sleep 1; p="$(page /)"; done
  assert_eq "$1: Gibbon answers, with one person, 208 tables and the record installed" "yes 1 208 installed " \
    "$([[ "$p" == "200 " || "$p" == "302 " ]] && echo yes || echo "$p") $(sql 'SELECT COUNT(*) FROM gibbonPerson') $(gibbon_tables) $(record_state)"
  assert_eq "$1: the log has the lines the step is timed by: today's last one ${3:-1} time(s), and a load's only with the file" \
    "${3:-1} $want_ready" "$(lines "Executed auto.php Successfully!") $([ "$2" = own ] && [ "$(lines "$FALLBACK_LINE")" = 1 ] && echo 0 || lines "Loading the ready-made database ...")"
  assert_eq "$1: the log says once which way it was installed ($2), and how long the database step took" \
    "$want_ready $want_own 1" "$(lines "$READY_LINE") $(lines "$OWN_LINE") $(grep -cE '^\[clouve-start\] Gibbon was installed .* The database step took [0-9]+ s\.$' <<< "$LOG")"
}
# sign_in PASSWORD: signs in through Gibbon's own form as LOGIN. Prints "in" or "refused", or what else came. The
# password goes to curl on stdin.
sign_in() {
  # shellcheck disable=SC2016  # the script is for the bash in the container
  printf '%s' "$1" | docker exec -i -e T_LOGIN="$LOGIN" "$APP" bash -c '
    J="$(mktemp)"; P="$(mktemp)"; trap "rm -f \"$J\" \"$P\"" EXIT
    cat > "$P"
    c() { curl -s -m 60 -b "$J" -c "$J" "$@"; }
    home="$(c http://localhost/index.php)"
    form="$(tr "\n" " " <<< "$home" | grep -oE "<form[^>]*login\.php.*" | sed "s/<\/form>.*//")"
    [ -n "$form" ] || { echo "no sign-in form"; exit; }
    more=()
    while IFS= read -r field; do
      name="$(sed -n "s/.* name=\"\([^\"]*\)\".*/\1/p" <<< "$field")"
      value="$(sed -n "s/.* value=\"\([^\"]*\)\".*/\1/p" <<< "$field")"
      [ -z "$name" ] || more+=(--data-urlencode "$name=$value")
    done < <(grep -oE "<input[^>]*type=\"hidden\"[^>]*>" <<< "$form")
    to="$(c -o /dev/null -w "%{redirect_url}" "${more[@]}" --data-urlencode "username=$T_LOGIN" --data-urlencode "password@$P" \
      "http://localhost/login.php")"
    home="$(c http://localhost/index.php)"
    case "$to|$(grep -c "logout\.php" <<< "$home")" in
      *loginReturn=fail1*"|0") echo refused ;;
      *loginReturn*) echo "the form sent it to $to" ;;
      *"|0") echo "not signed in, sent to $to" ;;
      *) echo in ;;
    esac'
}

# --- holding a statement of the site's user ------------------------------------------------------------------------
# hold_at_first_table starts, in the background, a root session that waits inside MySQL for the first gibbon table and
# then takes FLUSH TABLES WITH READ LOCK (tests/gibbon-cut-install.test.sh has the same). The load's next statement
# waits on that lock until release_hold ends the session.
HOLD_PID='' HOLD_ID='' HOLD_OUT=''
hold_at_first_table() {
  db_up || return 1
  HOLD_OUT="$SCRATCH/hold-${RUN##*-}.out"
  : > "$HOLD_OUT"
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" docker exec -i -e MYSQL_PWD "$DB" mysql -h127.0.0.1 -uroot -N -B --unbuffered > "$HOLD_OUT" 2>&1 << 'SQL' &
SELECT CONCAT('connection ', CONNECTION_ID());
CREATE DATABASE apps_ready_hold;
DELIMITER //
CREATE PROCEDURE apps_ready_hold.first_table(IN secs INT)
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
CALL apps_ready_hold.first_table(600);
FLUSH TABLES WITH READ LOCK;
SELECT CONCAT('held ', CONNECTION_ID());
DO SLEEP(1200);
SQL
  HOLD_PID=$!
}
# held_and_waiting: until the session holds the lock and a statement of the site's user waits on it. Otherwise it prints
# why not, with the end of the start's log, and returns 1.
held_and_waiting() {
  local end=$((SECONDS + 600)) why="nothing of the load waits on the hold after 600 s"
  while ((SECONDS < end)); do
    HOLD_ID="$(sed -n 's/^held \([0-9][0-9]*\)$/\1/p' "$HOLD_OUT")"
    if [ -n "$HOLD_ID" ] && [ "$(dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'gibbon' AND state = 'Waiting for global read lock'")" -ge 1 ] 2> /dev/null; then
      echo "  (the load is held, $(($(date +%s) - $(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$APP")" +%s))) s after the start)"
      return 0
    fi
    kill -0 "$HOLD_PID" 2> /dev/null || { why="the hold's own connection ended"; break; }
    running || { why="the container ended"; break; }
    # docker logs: read again and again until the line is there
    if [ -z "$HOLD_ID" ] && grep -qF '[clouve-start] STOPPED gibbon: ' < <(docker logs "$APP" 2>&1); then
      why="the start stopped before the load's first table"; break
    fi
    sleep 0.2
  done
  echo "    not held: $why; the hold said: $(paste -sd '|' "$HOLD_OUT")"
  # docker logs: for a look, with the times: a start that is slow moves on, one that hangs doesn't
  docker logs --timestamps --tail 25 "$APP" 2>&1 | cut -c1-160 | sed 's/^/    | /'
  return 1
}
release_hold() {
  [ -n "$HOLD_PID" ] || return 0
  # Its connection, also when it still waits for the first table: MySQL doesn't see that a client is gone
  local id
  id="$(sed -n 's/^connection \([0-9][0-9]*\)$/\1/p' "$HOLD_OUT")"
  if [ -n "$id" ]; then dbroot "KILL $id" > /dev/null; else kill "$HOLD_PID" 2> /dev/null; fi
  wait "$HOLD_PID" 2> /dev/null
  dbroot "DROP DATABASE IF EXISTS apps_ready_hold" > /dev/null
  HOLD_PID='' HOLD_ID=''
}

# changed_installer FILE CODE: the image's src/Install/Installer.php with CODE run after createUser() has made the admin.
changed_installer() {
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" "$PACKAGE/src/Install/Installer.php" > "$SCRATCH/$1" &&
    python3 -I - "$SCRATCH/$1" "$2" << 'PY'
import sys
path, code = sys.argv[1:]
text = open(path, encoding="utf-8").read()
start = text.index("public function createUser(")
old = "return $statement->execute($user);"
at = text.index(old, start)
assert at - start < 1500, "createUser() isn't what this test expects"
text = text[:at] + "$done = $statement->execute($user); " + code + " return $done;" + text[at + len(old):]
open(path, "w", encoding="utf-8").write(text)
PY
  chmod 644 "$SCRATCH/$1"
}
AFTER_LOAD='if (getenv("CLOUVE_READY_DATABASE_LOADED") === "yes")'
# made_up_file NAME: from the SQL on stdin, $SCRATCH/NAME.sql.gz and a record that names it, so only its content is wrong.
# READY_MOUNT mounts them over the image's.
READY_MOUNT=()
made_up_file() {
  gzip -n > "$SCRATCH/$1.sql.gz"
  sed "s/^  \"sha256\": \"[0-9a-f]*\"/  \"sha256\": \"$(python3 -Ic 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$SCRATCH/$1.sql.gz")\"/" \
    "$INSTALLER/gibbon-ready.json" > "$SCRATCH/$1.json"
  chmod 644 "$SCRATCH/$1.sql.gz" "$SCRATCH/$1.json"
  READY_MOUNT=(-v "$SCRATCH/$1.sql.gz:/clouve/gibbon/installer/gibbon-ready.sql.gz:ro"
    -v "$SCRATCH/$1.json:/clouve/gibbon/installer/gibbon-ready.json:ro")
}

# mixed_sql [name]: the file's SQL, made to fail in two of its three clients. The first one's tables get their rows; the
# second fails at the last of its tables that has rows, which stays empty; the third fails half way through its tables.
# With name, that empty table's name instead.
mixed_sql() {
  python3 -I - "$INSTALLER/gibbon-ready.sql.gz" "${1:-}" << 'PY'
import gzip, re, sys
text = gzip.open(sys.argv[1], "rt", encoding="utf-8", newline="\n").read()
names = re.findall(r"^CREATE TABLE `(\w+)` \($", text, re.M)
third = names[2::3]
def put(old, new):
    global text
    assert text.count(old) == 1, "the file isn't what this test expects: %r is there %d times" % (old, text.count(old))
    text = text.replace(old, new)
put("CREATE TABLE `%s` (\n" % third[len(third) // 2], "CREATE TABLE `%s` (\n  no such column,\n" % third[len(third) // 2])
last = [n for n in names[1::3] if "\nINSERT INTO `%s` " % n in text][-1]
put("\nINSERT INTO `%s` " % last, "\nINSERT INTO `%s` VALUES (no_such_value);\nINSERT INTO `%s` " % (last, last))
sys.stdout.write(last if sys.argv[2] == "name" else text)
PY
}

# sleepy_sql: the file's SQL with a statement of 20 s in each of its three clients, among their rows.
sleepy_sql() {
  python3 -I - "$INSTALLER/gibbon-ready.sql.gz" << 'PY'
import gzip, re, sys
text = gzip.open(sys.argv[1], "rt", encoding="utf-8", newline="\n").read()
names = re.findall(r"^CREATE TABLE `(\w+)` \($", text, re.M)
for k in range(3):
    mine = [n for n in names[k::3] if "\nINSERT INTO `%s` " % n in text]
    text = re.sub(r"^INSERT INTO `%s` .*\n" % mine[len(mine) // 2], lambda m: m[0] + "DO SLEEP(20);\n", text, count=1, flags=re.M)
sys.stdout.write(text)
PY
}

# --- cases -------------------------------------------------------------------------------------------------------
case_record() {
  local got series sum
  # shellcheck disable=SC2016  # runs in the container
  got="$(docker run --rm --network none -v "$INSTALLER:/checkout:ro" --entrypoint sh "$APP_IMAGE" -c '
    for f in gibbon-ready.sql.gz gibbon-ready.json ready-db.sh; do
      cmp -s "/checkout/$f" "/clouve/gibbon/installer/$f" && echo "$f same" || echo "$f differs"; done
    sha256sum < "/clouve/$GIBBON_PATH/gibbon.sql"; sha256sum < /clouve/gibbon/installer/gibbon-ready.sql.gz
    grep -c "^CREATE TABLE" "/clouve/$GIBBON_PATH/gibbon.sql"
    gzip -dc /clouve/gibbon/installer/gibbon-ready.sql.gz | grep -c "^CREATE TABLE"' 2>&1 | tr -d '-' | sed 's/ *$//')"
  assert_eq "record: the image has this checkout's file, record and script" \
    $'gibbonready.sql.gz same\ngibbonready.json same\nreadydb.sh same' "$(sed -n 1,3p <<< "$got")"
  series="$(docker run --rm --network none --entrypoint mysqld "$DB_IMAGE" --version | sed -n 's/.*Ver \([0-9]*\.[0-9]*\)\..*/\1/p')"
  sum="$(sed -n 4p <<< "$got")"
  assert_eq "record: it names the image's Gibbon, MySQL series, gibbon.sql and file (else: run apps/gibbon/ready-db/make.sh)" \
    "gibbon $GIBBON_VERSION $series $sum $(sed -n 5p <<< "$got")" \
    "$(python3 -Ic 'import json, sys; r = json.load(open(sys.argv[1])); print(*(r.get(k) for k in ("app", "version", "mysql", "source", "sha256")))' "$INSTALLER/gibbon-ready.json" 2>&1 | tail -n 1)"
  assert_eq "record: the file makes as many tables as gibbon.sql" "208 208" "$(sed -n 6,7p <<< "$got" | tr '\n' ' ' | sed 's/ $//')"
}

# changed_image NAME SQL: the Gibbon image with SQL at the end of its gibbon.sql, as $PREFIX-NAME
changed_image() {
  docker run --name "$PREFIX-$1-src" --network none -i --entrypoint sh "$APP_IMAGE" -c 'cat >> "/clouve/$GIBBON_PATH/gibbon.sql"' <<< "$2" &&
    docker commit "$PREFIX-$1-src" "$PREFIX-$1" > /dev/null
}
case_make() {
  local n pids=()
  # shellcheck disable=SC2016  # SQL
  changed_image make-more 'CREATE PROCEDURE `gibbonAdd`() SELECT 1;
CREATE EVENT `gibbonDaily` ON SCHEDULE EVERY 1 DAY DO SELECT 1;' &&
    changed_image make-trigger 'CREATE TRIGGER `gibbonBefore` BEFORE INSERT ON `gibbonPerson` FOR EACH ROW SET NEW.title = NEW.title;' &&
    changed_image make-wide 'CREATE TABLE `gibbonNote` (`a` int) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;' || fail "make: its three images"
  # MySQL refuses a trigger to Gibbon's user while the binary log is on, so make.sh would end before it looks for one.
  # This database lets it through.
  { docker run --name "$PREFIX-make-mysql-src" --network none "$DB_IMAGE" --version &&
    docker commit --change 'CMD ["mysqld", "--log-bin-trust-function-creators=1"]' "$PREFIX-make-mysql-src" "$PREFIX-make-mysql"; } > /dev/null || fail "make: its database"
  # make_it NAME IMAGE [DATABASE IMAGE]: what make.sh ends with, and what it wrote
  make_it() {
    mkdir -p "$SCRATCH/$1"
    bash "$REPO/apps/gibbon/ready-db/make.sh" --image "$2" --mysql "${3:-$DB_IMAGE}" --out "$SCRATCH/$1" > "$SCRATCH/$1.log" 2>&1
    echo "$? $(ls "$SCRATCH/$1" | tr '\n' ' ')" > "$SCRATCH/$1.rc"
  }
  # Two throwaway databases at a time.
  { make_it make-same "$APP_IMAGE"; make_it make-trigger "$PREFIX-make-trigger" "$PREFIX-make-mysql"; } & pids+=("$!")
  { make_it make-more "$PREFIX-make-more"; make_it make-wide "$PREFIX-make-wide"; } & pids+=("$!")
  wait "${pids[@]}"
  for n in make-more make-trigger make-wide make-mysql; do
    docker rm -f "$PREFIX-$n-src" > /dev/null 2>&1
    docker rmi "$PREFIX-$n" > /dev/null 2>&1
  done
  assert_eq "make: the image's own gibbon.sql gives this checkout's file and record again (but for the time in it), and the last line names Gibbon's version" \
    "0 gibbon-ready.json gibbon-ready.sql.gz  same same 1" \
    "$(cat "$SCRATCH/make-same.rc") $(cmp -s "$SCRATCH/make-same/gibbon-ready.sql.gz" "$INSTALLER/gibbon-ready.sql.gz" && echo same) $(
      diff <(grep -v '"made"' "$SCRATCH/make-same/gibbon-ready.json") <(grep -v '"made"' "$INSTALLER/gibbon-ready.json") && echo same) $(tail -n 1 "$SCRATCH/make-same.log" | grep -cF "for Gibbon $GIBBON_VERSION in ")"
  assert_eq "make: a procedure and an event in gibbon.sql: refused, both named, nothing written" \
    "1  | ✗ Error: gibbon.sql makes these too, and the file can't hold them, so nothing was written:   procedure gibbonAdd   event gibbonDaily" \
    "$(cat "$SCRATCH/make-more.rc") | $(tail -n 3 "$SCRATCH/make-more.log" | paste -sd ' ' -)"
  assert_eq "make: a trigger: refused and named, nothing written" \
    "1  | ✗ Error: gibbon.sql makes these too, and the file can't hold them, so nothing was written:   trigger gibbonBefore" \
    "$(cat "$SCRATCH/make-trigger.rc") | $(tail -n 2 "$SCRATCH/make-trigger.log" | paste -sd ' ' -)"
  assert_eq "make: a utf8mb4 table in it: refused, its line shown, nothing written" "1  | 1 1" \
    "$(cat "$SCRATCH/make-wide.rc") | $(grep -c "lines that the file must not have, so nothing was written" "$SCRATCH/make-wide.log") $(grep -c 'CHARSET=utf8mb4' "$SCRATCH/make-wide.log")"
}

case_compare() {
  local out
  mkdir -p "$SCRATCH/cmp"
  out="$(python3 -I - "$SCRIPT_DIR/lib/compare-installs.py" "$SCRATCH/cmp" << 'PY'
import base64, io, json, subprocess, sys, tarfile
tool, work = sys.argv[1:]
KEY = "-----BEGIN PRIVATE KEY-----\n%s-----END PRIVATE KEY-----\n"
def pem(byte): return KEY % base64.encodebytes(b"\x30\x82\x01\x00" + bytes([byte]) * 256).decode()
def sql(text): return "'" + text.replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n") + "'"
BASE = dict(auto=5, name="O'Brien, (a); \\ `b`", when="2026-12-27 10:00:05", hash="a" * 64, key=pem(1), n="3", extra="", link="x",
            mode=0o644, guid="g-1", body="same", more=None, table="")
def dump(o):
    return ("SET NAMES utf8mb4;\nCREATE TABLE `t` (\n  `id` int NOT NULL,\n  `name` text,\n  PRIMARY KEY (`id`)\n) ENGINE=InnoDB AUTO_INCREMENT=%d;\n"
            "INSERT INTO `t` (`id`, `name`, `time`, `hash`, `key`, `n`) VALUES (1,%s,'%s','%s',%s,%s);\n%s%s") % (
            o["auto"], sql(o["name"]), o["when"], o["hash"], sql(o["key"]), o["n"], o["extra"], o["table"])
def tar(o, path):
    with tarfile.open(path, "w") as t:
        for name, data in (("./a", o["body"]), ("./config.php", "x\n$guid = '%s';\ny\n" % o["guid"]), ("./new", o["more"])):
            if data is None: continue
            i = tarfile.TarInfo(name); i.size = len(data.encode()); i.mode = o["mode"]; i.mtime = 5 if o is A else 9
            t.addfile(i, io.BytesIO(data.encode()))
        i = tarfile.TarInfo("./l"); i.type = tarfile.SYMTYPE; i.linkname = o["link"]; t.addfile(i)
ALLOW = {"rows": [{"table": "t", "where": {"id": "1"}, "column": ["hash"], "kind": "sha256", "must_differ": True, "why": "w"},
                  {"table": "t", "column": "key", "kind": "pem-private-key", "must_differ": True, "why": "w"},
                  {"table": "t", "column": "time", "kind": "time", "why": "w"},
                  {"table": "t", "column": "n", "kind": "int", "min": 1, "max": 9, "why": "w"}],
         "files": [{"path": "config\\.php", "mask": r"^\$guid = '([^']*)';$", "kind": "pattern", "pattern": "g-[0-9]", "must_differ": True, "why": "w"}]}
A = BASE
def run(label, allow=ALLOW, raw=None, **changes):
    b = dict(BASE, when="2026-12-27 10:00:09", hash="b" * 64, key=pem(2), n="4", guid="g-2"); b.update(changes)
    for name, o in (("a", A), ("b", b)):
        with open("%s/%s.sql" % (work, name), "w") as f: f.write(raw if raw is not None and o is b else dump(o))
        tar(o, "%s/%s.tar" % (work, name))
    with open(work + "/list.json", "w") as f: json.dump(allow, f)
    r = subprocess.run([sys.executable, "-I", tool, "--allow", work + "/list.json", "--since", "2026-12-27T10:00:00", "--until",
                        "2026-12-27T10:01:00", work + "/a.sql", work + "/b.sql", "--files", work + "/a.tar", work + "/b.tar"],
                       capture_output=True, text=True)
    lines = [l for l in r.stdout.splitlines() if not l.startswith("compared ")]
    print("%s: %d %d %s" % (label, r.returncode, len(lines), (lines or [r.stderr.strip()])[0].replace(work + "/", "")[:70]))
def but(**k): return dict(ALLOW, **k)
run("allowed")
run("a name", name="O'Brian")
run("a counter", auto=6)
run("a row more", extra="INSERT INTO `t` (`id`, `name`, `time`, `hash`, `key`, `n`) VALUES (2,NULL,NULL,NULL,NULL,1);\n")
run("a table more", table="CREATE TABLE `u` (\n  `id` int,\n  PRIMARY KEY (`id`)\n) ENGINE=InnoDB;\n")
run("a view more", extra="CREATE VIEW v AS SELECT 1;\n")
run("a procedure more", extra="DELIMITER ;;\nCREATE DEFINER=`gibbon`@`%` PROCEDURE `p`()\nSELECT 1 ;;\nDELIMITER ;\n")
run("a shared hash", hash="a" * 64)
run("a hash of another kind", hash="b" * 63)
run("a shared key", key=pem(1))
run("a cut key", key=KEY % "MIIB\n")
run("a time outside", when="2026-12-27 10:02:00")
run("a number outside", n="10")
run("a file", body="other")
run("a file more", more="x")
run("a mode", mode=0o600)
run("a link", link="y")
run("a shared id", guid="g-1")
run("an id of another kind", guid="h-2")
run("an entry for nothing", but(rows=ALLOW["rows"] + [{"table": "t", "where": {"id": "9"}, "column": "n", "kind": "any", "why": "w"}]))
run("a file entry for nothing", but(files=ALLOW["files"] + [{"path": "gone", "kind": "any", "why": "w"}]))
run("an entry with no why", but(rows=[{"table": "t", "column": "n", "kind": "int"}]))
run("a dump cut short", raw=dump(BASE)[:60])
run("an empty dump", raw="")
PY
)"
  assert_eq "compare: what it says about each difference (status, problems, the first one)" \
"allowed: 0 0 
a name: 1 1 table t, id '1', name: \"O'Brien, (a); \\\\ \`b\`\" and \"O'Brian\"
a counter: 1 1 table t: the definitions differ: A: ) ENGINE=InnoDB AUTO_INCREMENT=5; 
a row more: 1 1 table t, id '2': only in B
a table more: 1 1 table u: only in B
a view more: 1 1 the other statements of the dumps differ (views, triggers, settings)
a procedure more: 1 1 the other statements of the dumps differ (views, triggers, settings)
a shared hash: 1 1 table t, id '1', hash: both sites have the same value, and each has to
a hash of another kind: 1 1 table t, id '1', hash: B isn't of the kind sha256: 'bbbbbbbbbbbbbbbbbb
a shared key: 1 1 table t, id '1', key: both sites have the same value, and each has to 
a cut key: 1 1 table t, id '1', key: B isn't of the kind pem-private-key: '-----BEGIN
a time outside: 1 1 table t, id '1', time: B isn't of the kind time: '2026-12-27 10:02:00'
a number outside: 1 1 table t, id '1', n: B isn't of the kind int: '10'
a file: 1 1 file a: the contents differ
a file more: 1 1 file new: only in B
a mode: 1 2 file a: file, mode 644, owner 0:0 and file, mode 600, owner 0:0
a link: 1 1 file l: link, mode 644, owner 0:0, to x and link, mode 644, owner 0:0,
a shared id: 1 1 file config.php: both sites have the same value, and each has to make 
an id of another kind: 1 1 file config.php: B isn't of the kind pattern: 'h-2'
an entry for nothing: 1 1 the list: nothing is at t, {'id': '9'}, n, so the entry has to go
a file entry for nothing: 1 1 the list: nothing is at gone, so the entry has to go
an entry with no why: 2 0 compare-installs: the list: an entry needs a kind from KINDS (and a pa
a dump cut short: 2 0 compare-installs: b.sql ends in" "$(sed -E '/^an empty dump/d; s/^(a dump cut short: .*ends in).*/\1/' <<< "$out")"
  assert_eq "compare: an empty dump can't be read" "an empty dump: 2 0" "$(sed -n 's/^\(an empty dump: 2 0\) .*/\1/p' <<< "$out")"
}

case_usable() {
  local out
  # shellcheck disable=SC2016  # runs in the container
  out="$(dock --rm --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    mkdir -p /t/i /t/p && cp /checkout/ready-db.sh /checkout/gibbon-ready.json /checkout/gibbon-ready.sql.gz /t/i/
    cp "/clouve/$GIBBON_PATH/gibbon.sql" /t/p/ && cp -a /t /t0
    . /t/i/ready-db.sh
    export GIBBON_PACKAGE_PATH=/t/p
    version=8.0.46 tables=0
    _gb_sql() { [ "$1" = "SELECT VERSION()" ] && [ "$version" != fail ] && echo "$version"; }
    gate_db_empty() { return "$tables"; }
    # try LABEL SETUP: ready_db_usable after SETUP, on everything as it should be
    try() {
      local out rc=0
      rm -rf /t && cp -a /t0 /t
      out="$(unset CLOUVE_READY_DATABASE; DEMO_DATA=N GATE_DECISION=install; eval "$2"; before="$(find /t -type f -exec sha256sum {} + | sort)"
        ready_db_usable; rc=$?; [ "$before" = "$(find /t -type f -exec sha256sum {} + | sort)" ] || echo WROTE; exit $rc)" || rc=$?
      echo "$1|$rc|$out"
    }
    J=/t/i/gibbon-ready.json
    try fits :
    try unset-demo "unset DEMO_DATA"
    try on "CLOUVE_READY_DATABASE=on"
    try empty-switch "CLOUVE_READY_DATABASE="
    for v in off OFF Off false False no 0; do try "switch $v" "CLOUVE_READY_DATABASE=$v"; done
    try redo "GATE_DECISION=redo"
    try no-decision "GATE_DECISION="
    try demo "DEMO_DATA=Y"
    try no-file "rm /t/i/gibbon-ready.sql.gz"
    try no-record "rm $J"
    try empty-record ": > $J"
    try other-app "sed -i s/\\\"gibbon\\\"/\\\"moodle\\\"/ $J"
    try other-version "sed -i s/\\\"version\\\":.*/\\\"version\\\":\ \\\"29.0.00\\\",/ $J"
    try changed-sql "echo >> /t/p/gibbon.sql"
    try no-sql "rm /t/p/gibbon.sql"
    try no-source "sed -i /source/d $J; rm /t/p/gibbon.sql"
    try damaged "printf x | dd of=/t/i/gibbon-ready.sql.gz bs=1 seek=5000 conv=notrunc 2>/dev/null"
    try no-sum "sed -i /sha256/d $J"
    try no-sum-unread "sed -i /sha256/d $J; rm /t/i/gibbon-ready.sql.gz; mkdir /t/i/gibbon-ready.sql.gz; touch /t/i/gibbon-ready.sql.gz/x"
    try mysql-8.4 "version=8.4.3"
    try mysql-8.01 "version=8.01.2"
    try mariadb "version=11.4.2-MariaDB"
    try no-version "version=fail"
    try odd-version "version=eight"
    try no-series "sed -i /mysql/d $J"
    try table "tables=1"
    try unreadable "tables=2"
  ' 2>&1)"
  is() { assert_eq "usable: $1" "$1|$2|$3" "$(sed -n "s/^$1|/&/p" <<< "$out")"; }
  local k
  for k in fits unset-demo on empty-switch; do is "$k" 0 ""; done
  for k in off OFF Off false False no 0; do is "switch $k" 1 "$(no_line "CLOUVE_READY_DATABASE is $k")"; done
  for k in redo no-decision; do is "$k" 1 "$(no_line "an earlier try at this install was cut off")"; done
  is demo 1 "$(no_line "DEMO_DATA is Y")"
  for k in no-file no-record empty-record; do is "$k" 1 "$(no_line "this image has no such file, or no record of it")"; done
  is other-app 1 "$(no_line "it was made for moodle $GIBBON_VERSION, and this is Gibbon $GIBBON_VERSION")"
  is other-version 1 "$(no_line "it was made for Gibbon 29.0.00, and this is Gibbon $GIBBON_VERSION")"
  for k in changed-sql no-sql no-source; do is "$k" 1 "$(no_line "it wasn't made from this image's gibbon.sql")"; done
  for k in damaged no-sum no-sum-unread; do is "$k" 1 "$(no_line "the file isn't the one its record names")"; done
  is mysql-8.4 1 "$(no_line "it was made on MySQL 8.0, and the database server is 8.4.3")"
  is mysql-8.01 1 "$(no_line "it was made on MySQL 8.0, and the database server is 8.01.2")"
  is mariadb 1 "$(no_line "it was made on MySQL 8.0, and the database server is 11.4.2-MariaDB")"
  for k in no-version odd-version; do is "$k" 1 "$(no_line "the database server's version can't be read")"; done
  is no-series 1 "$(no_line "it was made on MySQL , and the database server is 8.0.46")"
  is table 1 "$(no_line "the database has a gibbon table already")"
  is unreadable 1 "$(no_line "the database can't be read")"
}

case_load() {
  local out n ids='' rows fewer end short all_short='' last
  rows="$(sed -n 's/^  "rows": "\([0-9]*\)",$/\1/p' "$INSTALLER/gibbon-ready.json")"
  new_site load && db_up || { fail "load: its database"; return; }
  dbroot "CREATE DATABASE d_all; CREATE DATABASE d_there; CREATE TABLE d_there.gibbonPerson (theirs INT); \
    INSERT INTO d_there.gibbonPerson VALUES (7); CREATE DATABASE d_short; CREATE DATABASE d_row; CREATE DATABASE d_table; CREATE DATABASE d_mixed; CREATE DATABASE d_lost; CREATE DATABASE d_late; CREATE DATABASE d_uncounted; CREATE DATABASE d_count"
  mixed_sql | gzip > "$SCRATCH/mixed-load.gz"
  last="$(mixed_sql name)"
  chmod 644 "$SCRATCH/mixed-load.gz"
  # shellcheck disable=SC2016  # runs in the container
  DB_PASSWORD="$MYSQL_ROOT_PASSWORD" dock -d --name "$APP" --network "$(app_network)" -v "$INSTALLER:/checkout:ro" \
    -v "$SCRATCH/mixed-load.gz:/mixed.gz:ro" -e DB_PASSWORD --entrypoint bash "$APP_IMAGE" -c '
      set -u
      p="$DB_PASSWORD"; unset DB_PASSWORD; DB_PASSWORD="$p"
      . /checkout/ready-db.sh
      DB_HOST=gibbon-db DB_USER=root
      whole="$READY_DB_FILE"
      # The clients are gone when ready_db_load returns. What unzips for one ends on its own, right after it.
      count() { local c n=0; for c in /proc/[0-9]*/comm; do case " $* " in *" $(cat "$c" 2> /dev/null) "*) n=$((n + 1)) ;; esac; done; echo "$n"; }
      left() { local i n; n="$(count mysql mariadb timeout setpriv)"; for ((i = 0; i < 20; i++)); do [ "$(count gzip awk mawk)" != 0 ] || break; sleep 0.1; done; echo "$((n + $(count gzip awk mawk)))"; }
      try() { local rc=0; DB_NAME="$1"; ready_db_load < /dev/null > "/tmp/$1" 2>&1 || rc=$?; echo "$1 $rc, left running $(left)"; grep "^✗" "/tmp/$1"; }
      try d_all; try d_there
      head -c 40000 "$whole" > /tmp/short.gz; READY_DB_FILE=/tmp/short.gz; try d_short
      # without one table'"'"'s rows, then without one table that has none
      zcat "$whole" | grep -v "^INSERT INTO .gibbonINDescriptor. " | gzip > /tmp/row.gz; READY_DB_FILE=/tmp/row.gz; try d_row
      zcat "$whole" | awk "/^CREATE TABLE .gibbonActivityAttendance. /{ skip = 1 } !skip; /^\\)/{ skip = 0 }" | gzip > /tmp/table.gz
      READY_DB_FILE=/tmp/table.gz; try d_table
      READY_DB_FILE=/mixed.gz; try d_mixed
      # From here each client gets a stand-in for its part: one table, a wait, and one table more.
      _ready_db_part() { echo "CREATE TABLE gibbonFirst$1 (a INT);"; until [ -e /tmp/go ]; do sleep 0.1; done; echo "CREATE TABLE gibbonSecond$1 (a INT);"; }
      try d_lost
      _ready_db_part() { echo "CREATE TABLE gibbonFirst$1 (a INT);"; sleep 15; }
      READY_DB_STEP_LIMIT=3; try d_late
      # The clients take 8 s of 10, and then the second question of the count hangs: it gets the 2 s that are left, not 10 of its own.
      _ready_db_part() { echo "CREATE TABLE gibbonFirst$1 (a INT);"; sleep 8; }
      mkdir /tmp/bin; printf "#!/bin/sh\ncase \"\$*\" in *SUM\(n\)*) exec sleep 60 ;; esac\nexec /usr/bin/mysql \"\$@\"\n" > /tmp/bin/mysql; chmod 755 /tmp/bin/mysql
      READY_DB_STEP_LIMIT=10; s=$SECONDS; PATH="/tmp/bin:$PATH" try d_count; s=$((SECONDS - s))
      # And a count that MySQL refuses.
      _ready_db_part() { echo "CREATE TABLE gibbonFirst$1 (a INT);"; }
      printf "#!/bin/sh\ncase \" \$* \" in *\" -e \"*) exit 5 ;; esac\nexec /usr/bin/mysql \"\$@\"\n" > /tmp/bin/mysql; PATH="/tmp/bin:$PATH" try d_uncounted
      if ((s < 14)); then echo "in time"; else echo "after $s s"; fi; echo finished' > /dev/null || { fail "load: its container"; return; }
  # The three connections end once each has made its first table and waits for more, as when MySQL restarts between two
  # statements.
  end=$((SECONDS + 600))
  until [ "$(wc -w <<< "$ids")" -eq 3 ] || ((SECONDS > end)) || ! running; do
    if [ "$(dbroot "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'd_lost'")" = 3 ]; then
      ids="$(dbroot "SELECT id FROM information_schema.processlist WHERE db = 'd_lost' AND command = 'Sleep'")"
    fi
    sleep 0.2
  done
  for n in $ids; do dbroot "KILL $n" > /dev/null; done
  docker exec "$APP" touch /tmp/go
  timeout 120 docker wait "$APP" > /dev/null
  # docker logs: of a container that has ended, so all of it
  out="$(docker logs "$APP" 2>&1)"
  fewer="$(dbroot 'SELECT COUNT(*) FROM d_all.gibbonINDescriptor')"
  # No client fails on the file cut short, so only the count finds it.
  for n in $(dbroot "SELECT table_name FROM information_schema.tables WHERE table_schema = 'd_short'"); do
    all_short+="${all_short:+ UNION ALL }SELECT COUNT(*) AS n FROM d_short.$n"
  done
  short="$(dbroot "SELECT CONCAT(COUNT(*), ' tables and ', SUM(n), ' rows') FROM (${all_short:-SELECT 0 AS n}) AS c")"
  assert_eq "load: what each load said and ended with, and that nothing of it still ran" \
    "d_all 0, left running 0
d_there 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
d_short 1, left running 0
✗ Error: the ready-made database didn't load whole: it has 208 tables and $rows rows, and $short are there
d_row 1, left running 0
✗ Error: the ready-made database didn't load whole: it has 208 tables and $rows rows, and 208 tables and $((rows - fewer)) rows are there
d_table 1, left running 0
✗ Error: the ready-made database didn't load whole: it has 208 tables and $rows rows, and 207 tables and $rows rows are there
d_mixed 1, left running 0
✗ Error: the ready-made database didn't load (status 1)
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
    for t in $(dbroot "$(sed "s/.*/SELECT '&' FROM (SELECT 1 FROM $1.& LIMIT 1) x;/" <<< "$all")"); do full=$((full + 1)); done
    echo "$full $(($(wc -l <<< "$all") - full))"
  }
  assert_eq "load: the whole file makes all its tables, and 37 of them have rows" "37 171" "$(full_and_empty d_all)"
  assert_eq "load: a table that was there keeps its row" "7" "$(dbroot 'SELECT theirs FROM d_there.gibbonPerson')"
  out="$(full_and_empty d_mixed)"
  assert_eq "load: the mixed one leaves some tables full, some empty and some missing ($out of 208)" "yes" \
    "$(read -r full empty <<< "$out"; ((full > 0 && empty > 0 && full + empty < 208)) && echo yes || echo no)"
  assert_eq "load: ... the table whose rows failed is empty ($last), and the whole file has rows for it" "0 yes" \
    "$(dbroot "SELECT COUNT(*) FROM d_mixed.$last") $(dbroot "SELECT IF(COUNT(*) > 0, 'yes', 'no') FROM d_all.$last")"
  assert_eq "load: lost connections aren't made again, so nothing after them is written" "3 gibbonFirst0,gibbonFirst1,gibbonFirst2" \
    "$(wc -w <<< "$ids" | tr -d ' ') $(dbroot "SELECT GROUP_CONCAT(table_name ORDER BY table_name) FROM information_schema.tables WHERE table_schema = 'd_lost'")"
}

# two_ways LABEL NAME: two sites with the same details, one each way, compared.
two_ways() {
  local since until side problems
  since="$(date -u +%Y-%m-%dT%H:%M:%S)"
  new_site "$2-ready" && start_app || { fail "$1: the first site"; return; }
  new_site "$2-own" && start_app -e CLOUVE_READY_DATABASE=off || { fail "$1: the second site"; return; }
  for side in ready own; do
    use_site "$2-$side"
    wait_for_start
    # Read before anything asks Gibbon for a page: its first page writes a cache.
    in_db mysqldump -h127.0.0.1 -ugibbon --no-tablespaces --set-gtid-purged=OFF --skip-comments --routines --events --complete-insert \
      --skip-extended-insert --order-by-primary --hex-blob gibbon > "$SCRATCH/$2-$side.sql"
    dock --rm --network none --entrypoint tar -v "$RUN-gibbon_data:/v:ro" "$APP_IMAGE" -C /v -cf - . > "$SCRATCH/$2-$side.tar"
    until="$(date -u +%Y-%m-%dT%H:%M:%S)"
    working_site "$1, $side" "$side"
    if [ "$side" = own ]; then
      assert_eq "$1, own: the log says why the file wasn't used" "1" "$(lines "$(no_line "CLOUVE_READY_DATABASE is off")")"
    else
      assert_eq "$1, ready: ... and has no line that it wasn't used" "0" "$(lines "database isn't used")"
    fi
    assert_eq "$1, $side: the admin signs in, and a wrong password doesn't" "in refused" "$(sign_in "$GIBBON_PASSWORD") $(sign_in "x$GIBBON_PASSWORD")"
  done
  problems="$(python3 -I "$SCRIPT_DIR/lib/compare-installs.py" --allow "$SCRIPT_DIR/lib/compare-installs-gibbon.json" \
    --since "$since" --until "$until" "$SCRATCH/$2-ready.sql" "$SCRATCH/$2-own.sql" --files "$SCRATCH/$2-ready.tar" "$SCRATCH/$2-own.tar" 2>&1)"
  if grep -qE '^compared 208 tables, [0-9]{4,} rows, .*, all allowed$' <<< "$problems"; then
    pass "$1: both ways leave the same site ($problems)"
  else
    fail "$1: both ways leave the same site"
    head -n 40 <<< "$problems" | cut -c1-400 | sed 's/^/       /'
  fi
}
case_same() { two_ways "same" same; }
case_odd() {
  SCHOOL="St. O'Brien \"Test\" \$HOME \`id\` \\n 100% 🎓 مدرسة"
  FIRST="Zoë'\"\$1\\" LAST="%s علي 🎓"
  # No emoji in the user name: Clouve makes it without one, and the start cleans only the names.
  LOGIN="${FIRST}_%s علي"
  GIBBON_PASSWORD="Aa1'\"\$HOME\\n%s🎓مرحبا"
  ADDRESS=https://school.example.invalid ZONE=Asia/Kolkata DB_ARGS=(--default-time-zone=+05:30)
  two_ways "odd" odd
  local side
  for side in ready own; do
    use_site "odd-$side"
    assert_eq "odd, $side: the names are stored whole, without their emoji" "${SCHOOL/ 🎓/}|$FIRST|${LAST/ 🎓/}|$LOGIN" "$(stored_names)"
  done
}
# stored_names: the school's name, the admin's first and last name and the user name, as the database has them
stored_names() {
  python3 -Ic 'import sys; print(bytes.fromhex(sys.argv[1]).decode())' "$(sql "SELECT HEX(CONCAT_WS('|', s.value, p.firstName, p.surname, p.username))
    FROM gibbonSetting s, gibbonPerson p WHERE s.scope = 'System' AND s.name = 'organisationName'")"
}
case_emoji() {
  local side
  SCHOOL='🎉 Acme School' FIRST='🎉 Ada' LAST='Ada 🎉 Lee' LOGIN=ada_lee INITIALS='🎉'
  two_ways "emoji" emoji
  for side in ready own; do
    use_site "emoji-$side"
    assert_eq "emoji, $side: the names are stored without it" "Acme School|Ada|Ada Lee|ada_lee" "$(stored_names)"
    assert_eq "emoji, $side: initials of nothing but an emoji are Gibbon's default" "Gibbon" \
      "$(sql "SELECT value FROM gibbonSetting WHERE scope = 'System' AND name = 'organisationNameShort'")"
    assert_eq "emoji, $side: the page says the school's name" "1" \
      "$(docker exec "$APP" curl -sL -m 60 http://localhost/ | tr '\n' ' ' | grep -oE '<title>[^<]*' | grep -c 'Acme School')"
  done
}
case_install_steps() {
  local out
  # shellcheck disable=SC2016  # runs in the container
  out="$(dock --rm --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -u
    mkdir -p /t/bin /t/site/installer && cp -a /checkout /t/i
    export GIBBON_PACKAGE_INSTALLER=/t/i GIBBON_INSTALL_PATH=/t/site PATH="/t/bin:$PATH"
    # Stand-ins for the steps, and a limit of 2 s for those after a load.
    printf "#!/bin/sh\necho upgrade.sh\n" > /t/i/upgrade.sh
    printf "READY_DB_STEP_LIMIT=2\nready_db_load() { echo load; [ ! -e /t/load-fails ]; }\n" > /t/i/ready-db.sh
    printf "#!/bin/sh\necho \"\$1, loaded: [\$CLOUVE_READY_DATABASE_LOADED]\"\n[ ! -e /t/auto-waits ] || exec sleep 4\n" > /t/bin/php
    printf "#!/bin/sh\necho school-year.sh\n[ ! -e /t/years-wait ] || exec sleep 4\n[ ! -e /t/years-fail ]\n" > /t/i/school-year.sh
    chmod 755 /t /t/bin /t/site /t/site/installer /t/i /t/i/*.sh /t/bin/php
    try() {
      local label="$1" flag="$2" rc=0; shift 2
      [ -z "$flag" ] || touch "/t/$flag"
      out="$(printf "admin\ndb\n" | bash /t/i/install.sh "$@" 2>&1)" || rc=$?
      [ -z "$flag" ] || rm "/t/$flag"
      echo "$label: $rc: $(grep -E "^(install|upgrade|school-year)\.sh|^load|^auto\.php|^✗|^\[clouve-start\]" <<< "$out" | sed "s/ The database step took [0-9]* s\.$//" | paste -sd "|" -)"
    }
    try wrong "" redy; try two "" ready ready
    # The container says yes, and only install.sh may.
    export CLOUVE_READY_DATABASE_LOADED=yes
    try own ""; try own-slow auto-waits; try own-years years-fail
    export CLOUVE_READY_DATABASE_LOADED=
    try ready "" ready; try ready-load load-fails ready; try ready-auto auto-waits ready; try ready-years years-wait ready' 2>&1)"
  assert_eq "install-steps: what install.sh does with each argument, each step that fails or hangs, and the container's own word" \
    "wrong: 2: install.sh takes nothing or ready; it was given: redy. Nothing was done.
two: 2: install.sh takes nothing or ready; it was given: ready ready. Nothing was done.
own: 0: upgrade.sh|auto.php, loaded: []|school-year.sh|[clouve-start] Gibbon was installed by its own installer.
own-slow: 0: upgrade.sh|auto.php, loaded: []|school-year.sh|[clouve-start] Gibbon was installed by its own installer.
own-years: 1: upgrade.sh|auto.php, loaded: []|school-year.sh|✗ Error: could not set the school years from the install date, so the install ends here. The next start installs again.
ready: 0: upgrade.sh|load|auto.php, loaded: [yes]|school-year.sh|[clouve-start] Gibbon was installed from the ready-made database.
ready-load: 1: upgrade.sh|load
ready-auto: 124: upgrade.sh|load|auto.php, loaded: [yes]
ready-years: 1: upgrade.sh|load|auto.php, loaded: [yes]|school-year.sh|✗ Error: could not set the school years from the install date, so the install ends here." "$out"
}
case_storable() {
  local names typed want out
  # typed, a tab, and what Gibbon gets
  names="$(printf '%s\t%s\n' '🎉 Ada' 'Ada' 'Ada 🎉 Lee' 'Ada Lee' 'Acme 🎉 School' 'Acme School' '🎉 Acme School' 'Acme School' \
    '🎉' '' 'Zoë مدرسة 学校 ' 'Zoë مدرسة 学校 ' 'Ada👩‍👩‍👧Lee' 'Ada Lee' 'Ada 👍🏽' 'Ada' '🇬🇧 School' 'School' "O'Brien  &  Co" "O'Brien  &  Co" \
    'I ❤️ School' 'I ❤️ School' 'می‌خواهم' 'می‌خواهم' '𠮷野' '野' '👩‍❤️‍👩 Club' 'Club' '❤️‍🔥 Club' 'Club' 'Ada 🏳️‍🌈 Lee' 'Ada Lee' \
    'Ada 🎉🎉 🎉 Lee' 'Ada Lee' '👩‍⚕️ Ada' 'Ada' 'Ada 🏃‍♀️ Lee' 'Ada Lee' 'A → B' 'A → B' '100% \n $HOME `id` 🎉' '100% \n $HOME `id`' $'bad\xff \xf0 text' $'bad\xff \xf0 text' \
    'Acme🎉School' 'Acme School' 'Hi🎉, all' 'Hi, all' 'Hi 🎉, all' 'Hi, all' 'Hi 🎉 & all' 'Hi & all' 'Ça va 🎉 ?' 'Ça va ?' 'R🎉&🎉D' 'R&D' \
    'School (🎉)' 'School' 'Acme (🎉 🎉) School' 'Acme School' 'School [🎉 Club 🎉]' 'School [Club]' 'School ( ) 🎉' 'School ( )' '（🎉）学校' '学校' \
    '山𠮷田' '山田' '山 𠮷 田' '山 田' 'データ🎉センター' 'データセンター' 'Acme🎉学校' 'Acme学校' '서울🎉학교' '서울 학교' 'مدرسة🎉آدا' 'مدرسة آدا' '❤️🎉Ada' '❤️Ada' 'Club [🎉]' 'Club' 'हिन्दी🎉स्कूल' 'हिन्दी स्कूल' '1️⃣🎉Ada' '1️⃣Ada' \
    '𝓐𝓭𝓪' '' '𝓐𝓭𝓪 Lee' 'Lee')"
  while IFS=$'\t' read -r typed want; do echo "$want|$want"; done <<< "$names" > "$SCRATCH/storable.want"
  # Two of the six names each time. Then a name with none of them, straight to the PHP: as it came, spaces too. Then a PHP
  # that fails: the name stays. Then no name at all.
  # shellcheck disable=SC2016  # runs in the container
  out="$(dock --rm -i --network none -v "$INSTALLER:/checkout:ro" --entrypoint bash "$APP_IMAGE" -c '
    set -eu
    export GIBBON_PACKAGE_INSTALLER=/checkout
    . /checkout/install-record.sh
    while IFS=$(printf "\t") read -r typed _; do
      export GIBBON_FIRSTNAME="$typed" GIBBON_ORGANISATION_NAME="$typed"
      gibbon_storable_names
      printf "%s|%s\n" "$(printenv GIBBON_FIRSTNAME)" "$(printenv GIBBON_ORGANISATION_NAME)"
    done
    echo "straight: [$(printf " Ada  ❤️ " | php -n /checkout/storable-name.php)]"
    php() { return 1; }
    export GIBBON_LASTNAME="Ada 🎉"
    gibbon_storable_names; echo "failed: $GIBBON_LASTNAME"
    unset GIBBON_FIRSTNAME GIBBON_LASTNAME GIBBON_ORGANISATION_NAME
    gibbon_storable_names; echo "unset: ${GIBBON_FIRSTNAME-none}"' <<< "$names" 2>&1)"
  assert_eq "storable: the names, one with nothing to take out, a PHP that fails, and no name" \
    "$(cat "$SCRATCH/storable.want"; echo "straight: [ Ada  ❤️ ]"; echo "failed: Ada 🎉"; echo "unset: none")" "$out"
  assert_eq "storable: the start cleans the names once, before the gate decides and before any install" "gibbon_storable_names gate_decide install.sh install.sh" \
    "$(grep -oE '^gibbon_storable_names$|^gate_decide|^ +"\$GIBBON_PACKAGE_INSTALLER"/install\.sh' "$INSTALLER/entrypoint.sh" | sed 's#.*/##' | tr '\n' ' ' | sed 's/ $//')"
  assert_eq "storable: ... every name that auto.php and the finish of a cut install write as text" "0" \
    "$(grep -hoE 'GIBBON_(TITLE|FIRSTNAME|LASTNAME|SYSTEM_NAME|ORGANISATION_[A-Z]+)' "$INSTALLER/auto.php" "$INSTALLER/install-record.sh" | sort -u |
      while read -r typed; do sed -n '/^gibbon_storable_names()/,/^}/p' "$INSTALLER/install-record.sh" | grep -qw "$typed" || echo "$typed"; done | wc -l)"
}

case_refused() {
  if docker image inspect "$OTHER_IMAGE" > /dev/null 2>&1 || docker pull -q "$OTHER_IMAGE" > /dev/null; then
    SITE_DB_IMAGE="$OTHER_IMAGE" new_site refused-series && start_app || fail "refused: the site on another MySQL"
  else
    fail "refused: no image $OTHER_IMAGE"
  fi
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" "$PACKAGE/gibbon.sql" > "$SCRATCH/gibbon.sql"
  echo "-- not the gibbon.sql that the file was made from" >> "$SCRATCH/gibbon.sql"
  chmod 644 "$SCRATCH/gibbon.sql"
  new_site refused-source && start_app -v "$SCRATCH/gibbon.sql:$PACKAGE/gibbon.sql:ro" || fail "refused: the site with another gibbon.sql"
  head -c 50000 "$INSTALLER/gibbon-ready.sql.gz" > "$SCRATCH/damaged.gz"
  chmod 644 "$SCRATCH/damaged.gz"
  new_site refused-damaged && start_app -v "$SCRATCH/damaged.gz:/clouve/gibbon/installer/gibbon-ready.sql.gz:ro" || fail "refused: the site with a damaged file"
  new_site refused-demo && start_app -e DEMO_DATA=Y || fail "refused: the site with demo data"
  local name why n=0
  # The list is on descriptor 3: working_site's docker exec -i reads stdin, and took the rest of the list from there (D506-94).
  while IFS='|' read -r -u 3 name why; do
    n=$((n + 1))
    use_site "refused-$name"
    wait_for_start
    working_site "refused, $name" own
    assert_eq "refused, $name: the log says why" "1 1" "$(lines "database isn't used") $(grep -cE -- "$why" <<< "$LOG")"
  done 3<< 'WHY'
series|it was made on MySQL 8\.0, and the database server is 8\.4\.
source|it wasn't made from this image's gibbon\.sql\.
damaged|the file isn't the one its record names\.
demo|DEMO_DATA is Y\.
WHY
  assert_eq "refused: all four reasons" 4 "$n"
}

case_other_table() {
  new_site other-table && db_up || { fail "other-table: its database"; return; }
  sql "CREATE TABLE school_notes (note VARCHAR(20)); INSERT INTO school_notes VALUES ('kept')"
  start_app
  wait_for_start
  working_site "other-table" ready
  assert_eq "other-table: the other table is as it was" "kept" "$(sql 'SELECT note FROM school_notes')"
}

# in_same_start LABEL [TIMES]: after wait_for_start, a working site made by Gibbon's own installer in the start whose first
# try, from the file, failed.
in_same_start() {
  working_site "$1" own "${2:-1}"
  assert_eq "$1: the log says that the first try failed and was cleared, once" "1 0" "$(lines "$FALLBACK_LINE") $(lines "$CUT_LINE")"
}
# in_next_start LABEL: starts again after a cut one, and checks that the site is installed again by Gibbon's own installer.
in_next_start() {
  assert_eq "$1: the cut start leaves S/installing" "installing " "$(record_state)"
  start_app
  wait_for_start
  working_site "$1, the next start" own
  assert_eq "$1, the next start: the log says that the first try was cut off, and so the file isn't used" "1 1 0" \
    "$(lines "$CUT_LINE") $(lines "$(no_line "an earlier try at this install was cut off")") $(lines "$FALLBACK_LINE")"
}

# no_language_sql: the file's SQL with gibboni18n's column systemDefault under another name, so every table and row goes in and
# only auto.php's update of the language fails.
no_language_sql() {
  python3 -I - "$INSTALLER/gibbon-ready.sql.gz" << 'PY'
import gzip, re, sys
text = gzip.open(sys.argv[1], "rt", encoding="utf-8", newline="\n").read()
text, n = re.subn(r"(?ms)^CREATE TABLE `gibboni18n` \($.*?^\)", lambda m: m[0].replace("`systemDefault`", "`systemDefaultX`"), text)
assert n == 1 and "`systemDefaultX`" in text, "the file isn't what this test expects"
sys.stdout.write(re.sub(r"(?m)^INSERT INTO `gibboni18n` \(.*?\) VALUES", lambda m: m[0].replace("`systemDefault`", "`systemDefaultX`"), text))
PY
}
case_language_fails() {
  made_up_file no-language < <(no_language_sql)
  new_site language-fails && start_app "${READY_MOUNT[@]}" || { fail "language-fails: the site"; return; }
  wait_for_start
  in_same_start "language-fails"
  assert_eq "language-fails: the load worked, and auto.php ended at the language, before its next step" "1 1 1" \
    "$(lines "Loaded the ready-made database: 208 tables and ") $(lines "The ready-made database is loaded: set the language") $(lines "Connect database according to config file information.")"
}
case_load_fails() {
  made_up_file mixed < <(mixed_sql)
  new_site load-fails && start_app "${READY_MOUNT[@]}" || { fail "load-fails: the site"; return; }
  wait_for_start
  in_same_start "load-fails"
  assert_eq "load-fails: the log has the load's error, and auto.php ran once" "1 1" \
    "$(lines "✗ Error: the ready-made database didn't load (status 1)") $(lines "Executing auto.php installer")"
}

# cut_load CASE COMMAND...: a load held after its first table, then the docker COMMAND that ends its container.
cut_load() {
  local name="$1" n
  shift
  new_site "$name" && hold_at_first_table && start_app || { fail "$name: the site"; return; }
  if ! held_and_waiting; then fail "$name: the load is held after its first table"; release_hold; return; fi
  "$@" "$APP" > /dev/null
  release_hold
  sleep 5
  n="$(gibbon_tables)"
  assert_eq "$name: the container has ended, and part of the tables are there" "ended yes" \
    "$(running && echo runs || echo ended) $( ((n > 0 && n < 208)) && echo yes || echo "$n")"
  sleep 5
  assert_eq "$name: ... and no more come" "$n" "$(gibbon_tables)"
  in_next_start "$name"
}
case_load_cut() { cut_load load-cut docker kill; }
case_load_stop() { cut_load load-stop docker stop -t 30; }

# The container is asked to stop while the load waits, and then the load fails: its connections end, as when MySQL stops too.
case_stop_fails() {
  local id n=0 left
  new_site stop-fails && hold_at_first_table && start_app || { fail "stop-fails: the site"; return; }
  if ! held_and_waiting; then fail "stop-fails: the load is held after its first table"; release_hold; return; fi
  docker kill -s TERM "$APP" > /dev/null
  sleep 1
  # docker logs: asked again until the line is there
  until docker logs "$APP" 2>&1 | grep -F "the ready-made database didn't load" > /dev/null || ((n++ > 100)); do
    for id in $(dbroot "SELECT id FROM information_schema.processlist WHERE user = 'gibbon'"); do dbroot "KILL $id" > /dev/null; done
    sleep 0.3
  done
  release_hold
  wait_for_start 120
  left="$(gibbon_tables)"
  assert_eq "stop-fails: the start ends there, with nothing cleared and nothing installed" "exited 0 installing 1 0 0 0" \
    "$GOT $(record_state)$(lines "asked to stop before Apache was started") $(lines "$FALLBACK_LINE") $(lines "$CUT_LINE") $(lines "Executing auto.php installer")"
  assert_eq "stop-fails: ... what the load had made is still there ($left tables)" "yes" "$( ((left > 0 && left < 208)) && echo yes || echo no)"
}

# The container is asked to stop near the end of a start: the site is installed, and cron, the last step, is on its way.
case_stop_late() {
  local n=0 ended
  # Before /usr/sbin in PATH.
  # shellcheck disable=SC2016  # for the sh in the container
  printf '#!/bin/sh\nif [ "$*" = "cron start" ] && [ ! -e /tmp/cron-seen ]; then : > /tmp/cron-seen; echo "[test] cron starts"; sleep 4; fi\nexec /usr/sbin/service "$@"\n' > "$SCRATCH/slow-service.sh"
  chmod 755 "$SCRATCH/slow-service.sh"
  new_site stop-late && start_app -v "$SCRATCH/slow-service.sh:/usr/local/sbin/service:ro" || { fail "stop-late: the site"; return; }
  if ! wait_for_line "[test] cron starts" 600; then fail "stop-late: the start comes to its last step"; return; fi
  docker kill -s TERM "$APP" > /dev/null
  # Kubernetes gives it 30 s. (DONE! comes before cron, so wait_for_start would return at once.)
  while running && ((n++ < 30)); do sleep 1; done
  ended="$(running && echo "still running" || docker inspect -f 'exited {{.State.ExitCode}}' "$APP")"
  # docker logs: of a container that has ended, so all of it
  LOG="$(docker logs "$APP" 2>&1)"
  assert_eq "stop-late: the start ends with status 0 and says why, on a site that is installed" "exited 0 installed 1" \
    "$ended $(record_state)$(lines "asked to stop before Apache was started")"
  start_app || { fail "stop-late: the next start"; return; }
  wait_for_start
  assert_eq "stop-late: the next start serves the site, installs nothing, and the admin signs in" "done 0 in" \
    "$GOT $(lines "Executing auto.php installer") $(sign_in "$GIBBON_PASSWORD")"
}

case_load_orphans() {
  use_site load-orphans
  # shellcheck disable=SC2016  # runs in the container
  assert_eq "load-orphans: no client outlives the shell that started it" \
    "3 clients hang, timeout above each
after the KILL: 0 processes
3 processes not tied yet
after the KILL: 0 processes, 0 clients
3 mysqls not tied yet, under 3 timeouts
after the KILL: 0 processes, 0 clients
no time left: status 124
no time left: status 124" "$(timeout 120 docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --init --name "$APP" --network none \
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
      echo "after the KILL: $(gone) processes, $(cat /tmp/began 2> /dev/null | wc -l) clients"
      # The same moment one step later: timeout is tied and runs, and its mysql is not tied yet.
      mkdir /tmp/inner; printf "#!/bin/sh\ncase \"\$(cat /proc/\$PPID/comm)\" in timeout) echo x >> /tmp/early; sleep 2 ;; esac\nexec /usr/bin/setpriv \"\$@\"\n" > /tmp/inner/setpriv; chmod 755 /tmp/inner/setpriv
      rm -f /tmp/began /tmp/early; load /tmp/inner:/tmp/bin; until_lines /tmp/early
      echo "$(count "^/bin/sh /tmp/inner") mysqls not tied yet, under $(count "^timeout") timeouts"
      kill -KILL "$!"; wait "$!" 2> /dev/null; sleep 3
      echo "after the KILL: $(gone) processes, $(cat /tmp/began 2> /dev/null | wc -l) clients"
      # A client that starts when the time is up gets a second: timeout takes 0 for no limit.
      PATH="/tmp/bin:$PATH" DB_HOST=x DB_USER=x DB_NAME=x DB_PASSWORD=x timeout -s KILL 15 bash -c ". /checkout/ready-db.sh
        me=\$BASHPID; for load_end in \$SECONDS \$((SECONDS - 5)); do _ready_db_client \"\$me\" & wait \"\$!\"; echo \"no time left: status \$?\"; done" 2>&1' 2>&1)"
}

case_load_frozen() {
  local end n=0
  made_up_file sleepy < <(sleepy_sql)
  new_site load-frozen && start_app "${READY_MOUNT[@]}" || { fail "load-frozen: the site"; return; }
  sleeping() { dbroot "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'gibbon' AND $1"; }
  end=$((SECONDS + 300))
  until [ "$(sleeping "info LIKE 'DO SLEEP%'")" = 3 ]; do
    ((SECONDS < end)) && running || { fail "load-frozen: the three clients are among their rows"; return; }
    sleep 0.2
  done
  docker pause "$APP" > /dev/null
  docker rename "$APP" "$RUN-frozen"
  until [ "$(sleeping "command = 'Sleep'")" = 3 ] || ((n++ > 300)); do sleep 0.2; done
  assert_eq "load-frozen: MySQL still has the three connections, waiting for their next statement" "3" "$(sleeping "command = 'Sleep'")"
  in_next_start "load-frozen"
  n=0
  until [ "$(sleeping "command = 'Sleep' AND time > 40")" = 0 ] || ((n++ > 90)); do sleep 1; done
  assert_eq "load-frozen: MySQL drops the three connections after a minute" "0" "$(sleeping "command = 'Sleep' AND time > 40")"
}

case_auto_cut() {
  # shellcheck disable=SC2016  # PHP code
  changed_installer auto-cut.php "$AFTER_LOAD"' { file_put_contents("php://stderr", "[test] the admin is made\n"); sleep(900); }' || { fail "auto-cut: its Installer.php"; return; }
  new_site auto-cut && start_app -v "$SCRATCH/auto-cut.php:$PACKAGE/src/Install/Installer.php:ro" || { fail "auto-cut: the site"; return; }
  if ! wait_for_line "[test] the admin is made" 600; then fail "auto-cut: auto.php waits after the load"; return; fi
  docker kill "$APP" > /dev/null
  assert_eq "auto-cut: the kill left all the tables and one person" "208 1" "$(gibbon_tables) $(sql 'SELECT COUNT(*) FROM gibbonPerson')"
  in_next_start "auto-cut"
}

case_auto_fails() {
  changed_installer auto-fails.php "$AFTER_LOAD"' { exec("setsid -f sleep 7777 > /dev/null 2>&1 < /dev/null"); throw new \PDOException("[test] made up"); }' || { fail "auto-fails: its Installer.php"; return; }
  new_site auto-fails && start_app -v "$SCRATCH/auto-fails.php:$PACKAGE/src/Install/Installer.php:ro" || { fail "auto-fails: the site"; return; }
  wait_for_start
  in_same_start "auto-fails"
  assert_eq "auto-fails: auto.php failed after a load that worked, and ran again" "1 2" \
    "$(lines "Loaded the ready-made database: 208 tables and ") $(lines "Executing auto.php installer")"
  # auto.php also left a process of www-data's, out of its own session. The start ends it before root touches the volume.
  assert_eq "auto-fails: the process that auto.php left was ended, before anything was cleared" "ended, then cleared, none left" \
    "$(awk -v clear="$FALLBACK_LINE" 'index($0, "[clouve-www-data] the installer: stopped 1 process") && !n { n = 1; print "ended" } index($0, clear) { print "cleared" }' <<< "$LOG" |
      paste -sd, - | sed 's/,/, then /'), $(docker exec "$APP" pgrep -f 'sleep 7777' > /dev/null && echo "still there" || echo "none left")"
  assert_eq "auto-fails: the admin signs in" "in" "$(sign_in "$GIBBON_PASSWORD")"
}

case_auto_hangs() {
  # shellcheck disable=SC2016  # PHP code
  changed_installer auto-hangs.php "$AFTER_LOAD"' { file_put_contents("php://stderr", "[test] hanging\n"); while (true) { sleep(60); } }' || { fail "auto-hangs: its Installer.php"; return; }
  sed 's/^READY_DB_STEP_LIMIT=300$/READY_DB_STEP_LIMIT=30/' "$INSTALLER/ready-db.sh" > "$SCRATCH/ready-db-30.sh"
  chmod 644 "$SCRATCH/ready-db-30.sh"
  new_site auto-hangs && start_app -v "$SCRATCH/auto-hangs.php:$PACKAGE/src/Install/Installer.php:ro" \
    -v "$SCRATCH/ready-db-30.sh:/clouve/gibbon/installer/ready-db.sh:ro" || { fail "auto-hangs: the site"; return; }
  wait_for_start
  in_same_start "auto-hangs"
  assert_eq "auto-hangs: auto.php hung after the load" "1" "$(lines "[test] hanging")"
}

case_school_hangs() {
  sed 's/^READY_DB_STEP_LIMIT=300$/READY_DB_STEP_LIMIT=30/' "$INSTALLER/ready-db.sh" > "$SCRATCH/ready-db-30s.sh"
  # The first call, after the load, hangs. The next one is the image's own script.
  printf '#!/bin/bash\nif [ ! -e /tmp/hung ]; then : > /tmp/hung; echo "[test] the school year hangs"; exec sleep 7777; fi\nexec bash /school-year.sh "$@"\n' > "$SCRATCH/school-hangs.sh"
  chmod 755 "$SCRATCH/ready-db-30s.sh" "$SCRATCH/school-hangs.sh"
  new_site school-hangs && start_app -v "$INSTALLER/school-year.sh:/school-year.sh:ro" \
    -v "$SCRATCH/school-hangs.sh:/clouve/gibbon/installer/school-year.sh:ro" \
    -v "$SCRATCH/ready-db-30s.sh:/clouve/gibbon/installer/ready-db.sh:ro" || { fail "school-hangs: the site"; return; }
  wait_for_start
  # auto.php worked in both tries.
  in_same_start "school-hangs" 2
  assert_eq "school-hangs: the school year hung once, after a load that worked" "1 1" \
    "$(lines "[test] the school year hangs") $(lines "Loaded the ready-made database: 208 tables and ")"
}

case_not_cleared() {
  # shellcheck disable=SC2016  # PHP code
  changed_installer not-cleared.php "$AFTER_LOAD"' { $this->getPDO()->exec("CREATE TABLE `gibbon-odd` (a INT)"); throw new \PDOException("[test] made up"); }' ||
    { fail "not-cleared: its Installer.php"; return; }
  new_site not-cleared && start_app -v "$SCRATCH/not-cleared.php:$PACKAGE/src/Install/Installer.php:ro" || { fail "not-cleared: the site"; return; }
  wait_for_start
  assert_eq "not-cleared: the start ends, with nothing installed over what is left" "exited 1 installing 209 1" \
    "$GOT $(record_state)$(gibbon_tables) $(lines "Executing auto.php installer")"
  assert_eq "not-cleared: the log says what is left" "1 1" \
    "$(lines "$FALLBACK_LINE") $(lines "a table in the site's database has a name the redo doesn't expect, so no table was removed")"
  # shellcheck disable=SC2016  # the backticks are SQL's
  sql 'DROP TABLE `gibbon-odd`'
  in_next_start "not-cleared"
}

case_limit() {
  local before limit=120
  # The limit has to run out while the load is held, and the load begins only when Gibbon's files are copied: 15 s after
  # the start on a quiet machine, 70 s with four starts and four busy loops at once. A limit of 60 s stopped the copy there.
  new_site limit && hold_at_first_table && start_app -e CLOUVE_INSTALL_LIMIT_SECONDS="$limit" || { fail "limit: the site"; return; }
  if ! held_and_waiting; then fail "limit: the load is held after its first table"; release_hold; return; fi
  before="$(gibbon_tables)"
  wait_for_start 300
  release_hold
  # What would go on after the stop gets the time to: the container waits 10 s more. The three statements that waited on
  # the hold end in MySQL now, whatever became of their clients, so there can be three tables more, and no other.
  sleep 10
  docker_log_caught_up "$APP" "" 60 && LOG="$DOCKER_LOG"
  assert_eq "limit: the start stops at the limit and waits, with S/installing" "stopped true installing " \
    "$GOT $(docker inspect -f '{{.State.Running}}' "$APP") $(record_state)"
  assert_eq "limit: ... its line says so, and neither the redo nor Gibbon's own installer runs" "1 0 0 no more tables" \
    "$(lines "Gibbon's first install didn't finish within $((limit / 60)) minute") $(lines "$FALLBACK_LINE") $(lines "Executing auto.php installer") $(n="$(gibbon_tables)"; ((n <= before + 3)) && echo "no more tables" || echo "$before tables, then $n")"
}

case_time() {
  local side took=()
  DB_OPTS=(--cpus 0.5 -m 1g --memory-swap 1g)
  new_site time-ready && db_up && new_site time-own && db_up || { fail "time: the databases"; return; }
  # One after the other: side by side they would wait for the same disk.
  for side in ready own; do
    use_site "time-$side"
    if [ "$side" = ready ]; then start_app --cpus 1 -m 1g --memory-swap 1g; else
      start_app --cpus 1 -m 1g --memory-swap 1g -e CLOUVE_READY_DATABASE=off
    fi
    wait_for_start 1800
    working_site "time, $side" "$side"
    took+=("$(sed -n 's/^\[clouve-start\] Gibbon was installed .* The database step took \([0-9]*\) s\.$/\1/p' <<< "$LOG")")
  done
  if ((${took[0]:-999} * 100 <= ${took[1]:-0} * 40)); then
    pass "time: the database step took ${took[0]} s from the file and ${took[1]} s without it ($((100 - ${took[0]} * 100 / ${took[1]}))% shorter)"
  else
    fail "time: the database step took ${took[0]:-?} s from the file and ${took[1]:-?} s without it, which isn't 60% shorter"
  fi
}

# --- the run -----------------------------------------------------------------------------------------------------
echo "Gibbon's ready-made database: $APP_IMAGE and $DB_IMAGE"
PIDS=()
finish() {
  # Each case's shell removes its own sites when it ends.
  local pid
  for pid in ${PIDS[@]+"${PIDS[@]}"}; do kill "$pid" 2> /dev/null; done
  wait
  rm -rf -- "$SCRATCH"
}
trap finish EXIT
trap 'exit 130' INT TERM
jobs_max="${GIBBON_READY_TEST_JOBS:-6}"
for c in "${CASES[@]}"; do
  while (($(jobs -rp | wc -l) >= jobs_max)); do wait -n 2> /dev/null || sleep 1; done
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
  # A case that dies on the way (an unset variable, a number that isn't one) says neither PASS nor FAIL.
  grep -qE "^  \($c took [0-9]+ s\)$" "$SCRATCH/$c.out" || fail "$c: the case died before its end"
  # And one that made no check at all has its last line too.
  grep -qF -- "$(printf "  ${GREEN}PASS${NC} ")" "$SCRATCH/$c.out" || fail "$c: the case made no check that passed"
done
PIDS=()
if [ -e "$SCRATCH/failed" ]; then echo "FAILED"; exit 1; fi
echo "PASSED"
