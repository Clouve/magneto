#!/bin/bash
# ============================================================================
# Moodle's install gate: a first install stopped part way runs again, and nothing else installs (D503-212)
# ============================================================================
# Before 5.0.3 the entrypoint made clouve/installed/ before it ran install.sh, and a start installed only when that
# folder was missing. So a first start stopped during install.php (restarted past the probe's budget, evicted, out of
# memory) left config.php, part of the tables and that folder, and every later start took the site for installed: it
# never installed again and never served Moodle. And www-data, which owns /var/www/html, could remove clouve/ and
# config.php and have the next start install over the site with the owner's password.
# Now the shared gate (installer/install-gate.sh; tests/install-gate-lib.test.sh) decides from root's record in
# /var/www/html/.clouve-state (design-kit 14.2 and 15.5), with Moodle's own test (config.php, and rolesactive 1 in
# mdl_config) and its database check (no mdl_ table): installing is written after the password check and before the
# install's first write, installed after its last. A start that finds installing without installed logs one line, waits
# until the killed install's statements have ended in the database (Moodle sends a whole install.xml as one query, and
# MySQL goes on running it after the client is gone), drops the site's mdl_ tables, empties /var/www/html (the record
# and lost+found stay) and moodledata, and installs again. A site that holds something but no finished install, or whose
# record says installed while the own test finds none, is never installed: the start logs its STOPPED line, leaves the
# note and waits with sshd and no Apache.
#
# Cases (default: all):
#   unit         this checkout's installer files, as root in the image (mounted; the other cases run the image's
#                own), with no database: upgrade.sh's code_entries leaves the record's folder in place;
#                site_tree_to_www_data gives everything else to www-data, as chown -R and chmod -R did, follows no
#                link, and leaves the record's folder root's; Moodle's own test and database check on a stand-in
#                database; the redo on a stand-in database (it waits for busy connections, then drops, then checks, then
#                empties both volumes but the record and lost+found; it stops, with nothing removed, on a statement that
#                doesn't end, a table made after the drop, or a table name it doesn't expect).
#   no-password  a first start with MOODLE_PASSWORD empty stops as the gate's other stops do (D503-665): one line that
#                names it, the note with that line's reason, and only the stand-in's stopped page answers (its
#                X-Clouve-Standin header); the note is the only thing written, and the database is as it was.
#   install-xml  the first start killed while install.xml loads (after "-->System", before "install.xml: Success").
#   plugins      the first start killed while the plugins install (at the first plugin's "-->" line).
#                For both: the record holds installing after the kill; a start with no password stops the same way and
#                changes nothing else; the
#                next start says so in one line, installs again and serves (GET / answers 200 after Moodle's login
#                redirect, one admin, the stamp and the database at the image's version, the record installed, root's,
#                0:700); a third start doesn't install again and writes last-good.
#   finished     a finished site with data (a row in mdl_config, a file in moodledata), then starts that www-data has
#                prepared: clouve/installed/ removed (the start serves); a forged .clouve-state of www-data's with an
#                `installing` in it, root's renamed away (moved aside; the site is found installed and recorded); then
#                config.php removed, with root's record (stop) and with a forged one (stop), twice each. No start
#                installs or removes anything; a stop logs its STOPPED line, leaves the note, and only the stand-in's
#                stopped page answers (WORDS 34). A renamed record gets a new one and a warning that names it (WORDS 37).
#   runbook      a site whose first install the 5.0.2 image started and that was killed while the plugins install. A
#                start on this image doesn't install it: it stops, with the STOPPED line and the note. The README's
#                signs of such a site are there (rolesactive isn't 1, the admin has the placeholder password, no users but
#                guest and admin, no course), then the README's commands for support, taken from apps/moodle/README.md
#                and run as written as root in the waiting container, and a new container: it installs again and serves.
#   window       a first install the 5.0.2 image started, held in the database just after install.php set rolesactive
#                to 1 and before it applied its default settings (D503-277), then killed: such a site is found
#                installed, and the start applies the default settings, registerauth and the site's names it lacks,
#                and serves; Moodle then finds no admin setting without a value. A later start does nothing more.
# Every STOPPED line, the no-password starts' included, is on the container's stdout and not its stderr, stdout holds
# nothing but signal lines, and only the signal writer holds it (tests/lib/stdout-check.sh; D503-570); a finished
# install leaves no STOPPED line there.
#
# Usage: bash tests/moodle-cut-install.test.sh [--image moodle=<ref>] [--image moodle-mysql=<ref>]
#        [--image moodle-old=<ref>] [<case>...]
# The images default to r0.clv.zone/e2eorg/moodle:latest and moodle-mysql:latest (./build.sh moodle first);
# moodle-old, the 5.0.2 image the runbook and window cases start the cut site with, to moodle:2026.12.09. The containers, volumes
# and network are named ${MOODLE_CUT_TEST_PREFIX:-mci}-<pid>-<case>, so runs don't touch each other's. Every docker run
# takes HOG_CPUSET's cores when it is set (a B/bin/run-hog slot). Needs Docker. About 35 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# stdout_streams: the container's stdout holds only signal lines, through the one writer (D503-570)
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"

APP_IMAGE=r0.clv.zone/e2eorg/moodle:latest
DB_IMAGE=r0.clv.zone/e2eorg/moodle-mysql:latest
OLD_IMAGE=r0.clv.zone/e2eorg/moodle:2026.12.09
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        moodle=?*) APP_IMAGE="${2#moodle=}" ;;
        moodle-mysql=?*) DB_IMAGE="${2#moodle-mysql=}" ;;
        moodle-old=?*) OLD_IMAGE="${2#moodle-old=}" ;;
        *) echo "--image takes moodle=<ref>, moodle-mysql=<ref> or moodle-old=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    unit | no-password | install-xml | plugins | finished | runbook | window) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Needs Docker/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(unit no-password install-xml plugins finished runbook window)
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
IMAGES=("$APP_IMAGE" "$DB_IMAGE")
for c in "${CASES[@]}"; do [[ "$c" != runbook && "$c" != window ]] || { IMAGES+=("$OLD_IMAGE"); break; }; done
for image in "${IMAGES[@]}"; do
  docker image inspect "$image" >/dev/null 2>&1 || { echo "No image $image on this machine." >&2; exit 2; }
done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
PASSES=0
pass() { PASSES=$((PASSES + 1)); printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1"; printf '       wanted: %q\n' "$3"; fi; }
assert_not_contains() { if ! grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       did NOT want: %q\n' "$3"; fi; }

PREFIX="${MOODLE_CUT_TEST_PREFIX:-mci}-$$"
RUNS=()
STATUS3="$(mktemp)" && chmod 644 "$STATUS3" || exit 2  # the status 3 case's install-record.sh
cleanup() {
  rm -f -- "$STATUS3"
  local run
  for run in "${RUNS[@]}"; do
    docker rm -f "$run-app" "$run-db" >/dev/null 2>&1
    docker network rm "$run-net" >/dev/null 2>&1
    docker volume rm -f "$run-db_data" "$run-moodle_data" "$run-moodledata" >/dev/null 2>&1
  done
}
trap cleanup EXIT

# The site's settings, all made up. Nothing here is a real account.
DB_ENV=(-e MYSQL_DATABASE=moodle -e MYSQL_USER=moodle -e MYSQL_PASSWORD=moodle_password
  -e MYSQL_ROOT_PASSWORD=root_password)

# The line a start logs when it finds the record of an install that didn't finish, and the start of a stop's line.
REDO_LINE="[clouve-start] Moodle's first install on this volume was cut off"
# stop_line GONE [restore|first]: a stop's whole line (WORDS 25 d6), for a site where GONE is what Moodle's own test
# found gone; it ends with support's repair, with "restore" the start of the dated restore sentence, or with "first"
# the README's steps for a first install cut before 5.0.3 (a site with no record, RV-MKT1 r8 m3).
stop_line() {
  local end="Clouve support puts the missing piece back from the image, which keeps everything on the site."
  [ "${2:-}" = restore ] && end="Clouve support restores the deployment from its newest backup from before"
  [ "${2:-}" = first ] && end="$FIRST_END"
  echo "[clouve-start] STOPPED moodle: $1, but this volume already holds a site, so it isn't installed again. An install \
would run the site's own files with the owner's password. Nothing was changed. $end"
}
GONE_CONFIG="config.php is gone"
# The ending for a site with no record whose piece repair.sh puts back only with one (RV-MKT1 r8 m3, WORDS 25/26).
FIRST_END="There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the \
site never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that \
was stopped part way). If it did serve, Clouve support restores it from a backup."
GONE_MARK="the mark in the site's database that Moodle's install finished is gone"
GONE_TABLE="Moodle's settings table in the site's database is gone"
PW_LINE="[clouve-start] STOPPED moodle: MOODLE_PASSWORD is empty, so Moodle isn't installed."
PW_WORDS="MOODLE_PASSWORD is empty, so Moodle isn't installed. The first install sets the admin's password from it, and \
there is no default. Nothing was changed."

# new_site CASE: a network, the three volumes as new cluster disks and the database; sets RUN, APP and DB.
new_site() {
  RUN="$PREFIX-$1"
  APP="$RUN-app"
  DB="$RUN-db"
  RUNS+=("$RUN")
  docker network create "$RUN-net" >/dev/null || return 1
  local key
  for key in db_data moodle_data moodledata; do
    nd_make_new_disk "$RUN-$key" "$RUN" "$key" || return 1
  done
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$DB" --network "$RUN-net" "${DB_ENV[@]}" \
    -v "$RUN-db_data:/var/lib/mysql" "$DB_IMAGE" \
    >/dev/null
}
# end_site: removes the case's containers, network and volumes once its checks are done (the trap does it for a run
# that stops early).
end_site() {
  docker rm -f "$APP" "$DB" >/dev/null 2>&1
  docker network rm "$RUN-net" >/dev/null 2>&1
  docker volume rm -f "$RUN-db_data" "$RUN-moodle_data" "$RUN-moodledata" >/dev/null 2>&1
}
# start_app [IMAGE [PASSWORD]]: the Moodle container on the site's volumes, made again as a cluster does after a
# restart (IMAGE defaults to the image under test, PASSWORD to the admin's).
start_app() {
  docker rm -f "$APP" >/dev/null 2>&1
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$APP" --network "$RUN-net" \
    -e DB_HOST="$DB" -e DB_NAME=moodle -e DB_USER=moodle \
    -e DB_PASSWORD=moodle_password -e MOODLE_URL=http://localhost -e MOODLE_SITE_NAME="Sample Moodle Site" \
    -e MOODLE_EMAIL=admin@example.invalid -e MOODLE_USERNAME=admin -e MOODLE_PASSWORD="${2-Sample-Admin-1}" \
    -e CLOUVE_OPS_PASSWORD=Sample-Ops-1 \
    -v "$RUN-moodle_data:/var/www/html" -v "$RUN-moodledata:/var/moodledata" ${3:+-v "$3"} "${1:-$APP_IMAGE}" >/dev/null
}
# wait_for_line ERE SECONDS: polls the app's log every second until a line matches; status 1 if the container stops
# or the time runs out. The log is taken first and searched after.
wait_for_line() {
  local end=$((SECONDS + $2)) log
  while (( SECONDS < end )); do
    # docker logs: read again until the line is there
    log="$(docker logs "$APP" 2>&1)"
    grep -qE -- "$1" <<< "$log" && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || return 1
    sleep 1
  done
  return 1
}
# wait_for_start SECONDS: until the start's last line (DONE!), a STOPPED line (the container then waits; 5 s more
# for the note), or the container stops. Prints done, gate-stop, exited <code> or timeout.
# caught_up WORD: prints WORD once the app's log holds everything its processes have printed (docker_log_caught_up,
# D503-146: a read the moment a start ends can miss its last lines), else log-lag, which no case takes for a result.
caught_up() { if docker_log_caught_up "$APP" "" 60 > /dev/null 2>&1; then echo "$1"; else echo log-lag; fi; }
wait_for_start() {
  local end=$((SECONDS + $1)) log
  while (( SECONDS < end )); do
    # docker logs: read again until the line is there
    log="$(docker logs "$APP" 2>&1)"
    if grep -qxF 'DONE!' <<< "$log"; then caught_up "done"; return; fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" != true ]; then
      echo "exited $(docker inspect -f '{{.State.ExitCode}}' "$APP" 2>/dev/null)"; return
    fi
    if grep -q '^\[clouve-start\] STOPPED moodle: ' <<< "$log"; then sleep 5; caught_up gate-stop; return; fi
    sleep 3
  done
  echo timeout
}
# docker logs: read after wait_for_start (docker_log_caught_up), or printed for a look
app_log() { docker logs "$APP" 2>&1; }
# sql QUERY: one MySQL query's rows, tab-separated, no header.
sql() { docker exec "$DB" mysql -umoodle -pmoodle_password moodle -N -B -e "$1" 2>/dev/null; }
mdl_tables() { sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'moodle' AND table_name LIKE 'mdl\\_%'"; }
# on_volume COMMAND: a shell command as root on the site's volume (/v = /var/www/html), in a container of the app's
# image with no network, so it works while the app is stopped.
on_volume() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh -v "$RUN-moodle_data:/v" \
    "$APP_IMAGE" -c "$1" 2>/dev/null
}
# record_state: the record's folder (owner:mode, or "none") and the files in it, each followed by a space; a file
# that isn't root's with mode 600 has (owner:mode) after its name.
record_state() {
  # shellcheck disable=SC2016  # runs in the container
  on_volume 'if [ -d /v/.clouve-state ] && [ ! -L /v/.clouve-state ]; then
      printf "%s " "$(stat -c %u:%a /v/.clouve-state)"
      for f in /v/.clouve-state/*; do [ -e "$f" ] || continue
        m="$(stat -c %u:%a "$f")"; printf "%s" "${f##*/}"; [ "$m" = 0:600 ] || printf "(%s)" "$m"; printf " "; done
    else printf none; fi'
}
# note_keys: the stop note's keys in order, kind's value, and whether since is a UTC time and last_good one or empty.
note_keys() {
  # shellcheck disable=SC2016  # runs in the container
  on_volume 'n=/v/.clouve-state/needs-attention; [ -f "$n" ] || { echo none; exit; }
    printf "%s|%s|%s|%s" "$(cut -d= -f1 "$n" | tr "\n" " ")" "$(sed -n "s/^kind=//p" "$n")" \
      "$(sed -n "s/^since=//p" "$n" | grep -cE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")" \
      "$(sed -n "s/^last_good=//p" "$n" | grep -cE "^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z)?$")"'
}
note_since() { on_volume 'sed -n "s/^since=//p" /v/.clouve-state/needs-attention'; }
# volumes_listing: every entry of both volumes with its owner, mode and size, for "nothing changed" checks.
volumes_listing() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh \
    -v "$RUN-moodle_data:/v" -v "$RUN-moodledata:/d" "$APP_IMAGE" \
    -c 'find /v /d -printf "%p %U %m %s\n" | sort' 2>/dev/null
}
# standin_at PATH: the X-Clouve-Standin header that GET PATH on port 80 answers with, or nothing (Moodle answers, or
# nothing does).
standin_at() {
  docker exec "$APP" curl -s -D - -o /dev/null -m 30 "http://localhost$1" 2>/dev/null | tr -d '\r' |
    sed -n 's/^[Xx]-[Cc]louve-[Ss]tandin: //p'
}
# standin_page TITLE: GET / answered with 200, the stand-in's header and the page titled TITLE, and another path with
# 503: prints "200 moodle 1 503" when so.
standin_page() {
  local head
  head="$(docker exec "$APP" curl -si -m 30 http://localhost/ 2>/dev/null | tr -d '\r')"
  printf '%s %s %s %s' "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$head")" \
    "$(sed -n 's/^X-Clouve-Standin: //p' <<< "$head")" "$(grep -cF "<h1>$1</h1>" <<< "$head")" \
    "$(docker exec "$APP" curl -s -o /dev/null -m 30 -w '%{http_code}' http://localhost/login/index.php 2>/dev/null)"
}
# serves_standin LABEL: in the waiting container only the stand-in's stopped page answers on port 80 (d6 m3).
serves_standin() { assert_eq "$1" "200 moodle 1 503" "$(standin_page "Moodle needs Clouve support")"; }
http_status() {
  printf '%s %s' "$(docker exec "$APP" curl -s -o /dev/null -w '%{http_code}' http://localhost/)" \
    "$(docker exec "$APP" curl -s -L --max-redirs 5 -o /dev/null -w '%{http_code}' http://localhost/)"
}
# assert_get_root LABEL: GET / answers 200, or a redirect to a page on the site that answers 200.
assert_get_root() {
  local codes tries=0
  codes="$(http_status)"
  # Apache starts just after the entrypoint's last line; until then nothing answers, or the stand-in, which isn't Moodle.
  while [[ "$codes" == 000* || -n "$(standin_at /)" ]] && (( tries++ < 15 )); do
    sleep 2
    codes="$(http_status)"
  done
  if [[ -n "$(standin_at /)" ]]; then fail "$1"; echo "       the stand-in still answers GET /"; return; fi
  if [[ "$codes" == "200 200" || "$codes" =~ ^30[1-8]\ 200$ ]]; then pass "$1 ($codes)"; else
    fail "$1"; printf '       GET / then the end of its redirects: %s\n' "$codes"; fi
}
# image_version: the image's Moodle $version, from the package in the image.
image_version() {
  # shellcheck disable=SC2016  # runs in the container
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh "$APP_IMAGE" -c \
    'sed -nE "s/^[[:space:]]*\\\$version[[:space:]]*=[[:space:]]*([0-9]+).*/\\1/p" "/clouve/$MOODLE_PATH/public/version.php"' \
    2>/dev/null | head -1
}
# show_tail WHY: the last lines of the app's log, when a start stops or doesn't finish.
show_tail() { echo "    $1; the log's last lines:"; app_log | grep -v 'still waiting' | tail -n 15 | sed 's/^/    | /'; }

# quiet_db: waits (at most 240 s) until no connection of the site's database user but this one runs a statement: a
# killed install's last statement goes on in MySQL for a while.
quiet_db() {
  local end=$((SECONDS + 240)) n
  while (( SECONDS < end )); do
    n="$(sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = 'moodle' AND id <> CONNECTION_ID() AND command <> 'Sleep'")"
    [ "$n" = 0 ] && return 0
    sleep 2
  done
  return 1
}

# --- unit: install-record.sh in the image ----------------------------------------
case_unit() {
  echo "unit: this checkout's installer files, as root in the image, no database"
  local out
  # shellcheck disable=SC2016  # runs in the container
  out="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none \
    -v "$REPO/apps/moodle/image/installer:/checkout-installer:ro" \
    --entrypoint bash "$APP_IMAGE" -c '
    set -u
    I=/checkout-installer
    # upgrade.sh code_entries: what an install or upgrade removes or moves aside from the top of the code tree
    MOODLE_INSTALL_PATH=/t/html; INSTALL_STATE_NAME=.clouve-state
    eval "$(awk "/^code_entries\\(\\) \\{\$/,/^\\}\$/" "$I/upgrade.sh")"
    rm -rf /t; mkdir -p /t/html/clouve /t/html/lib; mkdir -m 700 /t/html/lost+found /t/html/.clouve-state
    : > /t/html/config.php; : > /t/html/index.php
    echo "entries $(code_entries | tr "\0" "\n" | sed "s#^/t/html/##" | sort | tr "\n" " ")"
    [ -f "$I/install-record.sh" ] && [ -f "$I/install-gate.sh" ] || { echo "helper missing"; exit 0; }
    . "$I/www-data.sh"; . "$I/stamp.sh"; . "$I/install-gate.sh"; . "$I/install-record.sh"
    export MOODLE_INSTALL_PATH=/t/html MOODLEDATA_PATH=/t/data TIMESTAMP=2026-12-19-10-00-00
    GATE_APP=moodle; GATE_TITLE=Moodle; GATE_TOP=/t/html; GATE_VOLUMES=(/t/html /t/data)
    fresh() { rm -rf /t; mkdir -p /t/html /t/data /t/outside; chmod 700 /t/outside; }
    S=/t/html/.clouve-state
    # the code tree to www-data
    fresh; mkdir -p /t/html/lib/sub; echo "<?php" > /t/html/lib/sub/a.php; chmod 600 /t/html/lib/sub/a.php
    echo secret > /t/outside/secret; chmod 600 /t/outside/secret; ln -s /t/outside/secret /t/html/evil
    ln -s /t/outside /t/html/lib/out; mkdir -m 700 $S; : > $S/installing; chmod 600 $S/installing
    site_tree_to_www_data; echo "tree $?"
    echo "tree-top $(stat -c %U:%a /t/html)"
    echo "tree-file $(stat -c %U:%a /t/html/lib/sub/a.php) $(stat -c %U:%a /t/html/lib/sub)"
    echo "tree-links $(stat -c %U /t/html/evil) $(stat -c %U /t/html/lib/out)"
    echo "tree-outside $(stat -c %U:%a /t/outside/secret) $(stat -c %U:%a /t/outside)"
    echo "tree-record $(stat -c %U:%a $S) $(stat -c %U:%a $S/installing)"
    # Moodle'"'"'s own test and database check, on a stand-in database: /t/db holds what it answers ("fail" for a
    # database that can'"'"'t be read; otherwise "<mdl_config there 0|1> <rolesactive> <mdl_ tables>")
    _mdl_sql() {
      local d; read -r -a d < /t/db
      [ "${d[0]}" = fail ] && return 1
      case "$1" in
        *"table_name = '"'"'mdl_config'"'"'"*) echo "${d[0]}" ;;
        *rolesactive*) [ "${d[1]}" = none ] || echo "${d[1]}" ;;
        *"COUNT(*)"*) echo "${d[2]}" ;;
      esac
    }
    own() { fresh; echo "$2" > /t/db; [ "$1" = config ] && : > /t/html/config.php
      [ "$1" = config-link ] && ln -s /t/outside/c /t/html/config.php
      gate_app_installed; echo $?; }
    echo "own-finished $(own config "1 1 400")"
    echo "own-no-config $(own none "1 1 400")"
    echo "own-config-link $(own config-link "1 1 400")"
    echo "own-cut $(own config "1 none 300")"
    echo "own-rolesactive-0 $(own config "1 0 300")"
    echo "own-no-table $(own config "0 none 10")"
    echo "own-db-unread $(own config "fail")"
    echo "own-db-unread-no-config $(own none "fail")"
    # what a stop would name as gone, and whether repair.sh can put it back (d6 m4, WORDS 25)
    why() { own "$@" > /dev/null; echo "${GATE_REPAIR:-unset}|${GATE_GONE:-unset}"; }
    why2() { fresh; echo "$2" > /t/db; [ "$1" = config ] && : > /t/html/config.php
      [ -n "${RECORDED:-}" ] && mkdir -m 700 "$S" && date -u +%Y-%m-%dT%H:%M:%SZ > "$S/installed"
      gate_app_installed > /dev/null
      echo "${GATE_REPAIR:-unset}|${GATE_GONE:-unset}"; }
    echo "why-no-config $(why2 none "1 1 400")"
    echo "why-no-config-unread $(why2 none "fail")"
    echo "why-no-config-no-mark $(why2 none "1 0 300")"
    echo "why-nothing $(why2 none "0 none 0")"
    echo "why-no-table $(why2 config "0 none 10")"
    echo "why-no-mark $(why2 config "1 none 300")"
    echo "why-mark-0 $(why2 config "1 0 300")"
    echo "why-no-mark-recorded $(RECORDED=1 why2 config "1 none 300")"
    echo "why-mark-0-recorded $(RECORDED=1 why2 config "1 0 300")"
    dbe() { echo "$1" > /t/db; gate_db_empty; echo $?; }
    echo "db-empty $(dbe "0 none 0") $(dbe "1 1 3") $(dbe "fail")"
    # the redo, with a stand-in database (its calls run in command substitutions, so its state is in files): /t/busy
    # holds the busy-connection counts to give, one a call (the last one repeats), /t/tables the tables there are,
    # /t/left the tables there are after a drop, and /t/calls what was asked, in order
    INSTALL_REDO_WAIT=4
    _mdl_sql() {
      local b
      case "$1" in
        *processlist*) read -r b _ < /t/busy; [ "$(wc -w < /t/busy)" -gt 1 ] && sed -i "s/^[^ ]* //" /t/busy
          echo "busy:$b" >> /t/calls; echo "$b" ;;
        "SELECT COUNT(*)"*) echo "count" >> /t/calls; wc -w < /t/tables ;;
        "SELECT table_name"*) echo "list" >> /t/calls; tr " " "\n" < /t/tables ;;
        *DROP*) echo "drop $(grep -o "DROP TABLE IF EXISTS .*" <<< "$1")" >> /t/calls; cp /t/left /t/tables ;;
      esac
    }
    db() { echo "$1" > /t/busy; echo "$2" > /t/tables; echo "$3" > /t/left; }
    site() {
      fresh; : > /t/calls; mkdir -p /t/html/clouve/installed /t/html/lib; : > /t/html/config.php; : > /t/html/.hidden
      mkdir -m 700 /t/html/lost+found /t/data/lost+found; mkdir /t/data/cache; : > /t/data/x; ln -s /t/outside /t/html/out
      : > /t/outside/keep; mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installing; chmod 600 $S/installing
    }
    left() { echo "$(ls -A /t/html | tr "\n" " ")| $(ls -A /t/data | tr "\n" " ")| $(ls -A /t/outside | tr "\n" " ")| $(ls -A $S | tr "\n" " ")"; }
    site; db "2 1 0" "mdl_config mdl_user" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-wait $r $(tr "\n" "," < /t/calls)"; echo "redo-wait-left $(left)"; echo "redo-wait-lines $(grep -c "for the cut install.s database statements to end" /t/out)"
    site; db "0" "mdl_config" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-quiet $r $(grep -c "for the cut install.s database statements to end" /t/out) $(grep -c "^\[clouve-start\] Moodle.s first install on this volume was cut off on [0-9-]* [0-9:]* UTC, so it is done again from the start: the cut install.s tables and files are removed first\.$" /t/out)"
    site; db "1" "mdl_config" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-busy $r $([ "$(grep -c "^busy:" /t/calls)" -ge 2 ] && echo asked-again) $(grep -c "^drop" /t/calls)"; echo "redo-busy-left $(left)"
    site; db "0" "mdl_config mdl_user" "mdl_late"; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-late $r $(grep -c "still there after they were removed" /t/out)"; echo "redo-late-left $(left)"
    site; db "0" "mdl_config mdl_x;DROP" ""; redo_cut_install > /t/out 2>&1; r=$?
    echo "redo-badname $r $(grep -c "^drop" /t/calls)"
  ' 2>&1)"
  assert_eq "an install or an upgrade leaves the record's folder in place (upgrade.sh's code_entries)" \
    "index.php lib " "$(grep -m1 '^entries ' <<< "$out" | cut -d' ' -f2-)"
  if grep -qx "helper missing" <<< "$out"; then
    fail "the installer has install-record.sh and install-gate.sh"
    return
  fi
  pass "the installer has install-record.sh and install-gate.sh"
  line() { grep -m1 "^$1 " <<< "$out" | cut -d' ' -f2-; }
  assert_eq "the code tree goes to www-data" "0" "$(line tree)"
  assert_eq "... its top folder (755)" "www-data:755" "$(line tree-top)"
  assert_eq "... a file and a folder in it (755)" "www-data:755 www-data:755" "$(line tree-file)"
  assert_eq "... links are given to www-data themselves" "www-data www-data" "$(line tree-links)"
  assert_eq "... and nothing they point to changes" "root:600 root:700" "$(line tree-outside)"
  assert_eq "... but the record's folder and its file stay root's, as they were" "root:700 root:600" "$(line tree-record)"
  assert_eq "Moodle's own test: config.php and rolesactive 1 is a finished install" "0" "$(line own-finished)"
  assert_eq "... no config.php: none" "1" "$(line own-no-config)"
  assert_eq "... a link at config.php counts as config.php (the database decides)" "0" "$(line own-config-link)"
  assert_eq "... config.php but no rolesactive (an install cut before 5.0.3): none" "1" "$(line own-cut)"
  assert_eq "... rolesactive 0: none" "1" "$(line own-rolesactive-0)"
  assert_eq "... no mdl_config table: none" "1" "$(line own-no-table)"
  assert_eq "... a database that can't be read: can't tell" "2" "$(line own-db-unread)"
  assert_eq "... no config.php: none, whatever the database" "1" "$(line own-db-unread-no-config)"
  assert_eq "a stop for config.php alone names it, and repair.sh puts it back (d6 m4)" "yes|config.php is gone" \
    "$(line why-no-config)"
  assert_eq "... the same when the database can't be read (repair.sh reads it itself)" "yes|config.php is gone" \
    "$(line why-no-config-unread)"
  assert_eq "... config.php and the finished install gone: the restore" \
    "no|config.php and the finished install in the site's database are gone" "$(line why-no-config-no-mark)"
  assert_eq "... no config.php and no table either: the restore" \
    "no|config.php and the finished install in the site's database are gone" "$(line why-nothing)"
  assert_eq "... the settings table gone: the restore" "no|$GONE_TABLE" "$(line why-no-table)"
  assert_eq "... the mark gone (no rolesactive row) on a site the gate recorded: repair.sh" "yes|$GONE_MARK" \
    "$(line why-no-mark-recorded)"
  assert_eq "... rolesactive 0 on a site the gate recorded: repair.sh" "yes|$GONE_MARK" "$(line why-mark-0-recorded)"
  assert_eq "... the mark gone with no record (repair.sh sets it only with one): the README's first-install steps \
(RV-MKT1 r8 m3)" "first|$GONE_MARK" "$(line why-no-mark)"
  assert_eq "... rolesactive 0 with no record: the same" "first|$GONE_MARK" "$(line why-mark-0)"
  assert_eq "the database check: no mdl_ table, mdl_ tables, can't be read" "0 1 2" "$(line db-empty)"
  assert_eq "the redo waits until no other connection of the site's database user runs a statement, then drops the \
tables and checks none is left" \
    "0 busy:2,busy:1,busy:0,list,drop DROP TABLE IF EXISTS \`mdl_config\`, \`mdl_user\`,count," "$(line redo-wait)"
  assert_eq "... and empties both volumes but the record and lost+found, follows no link, and leaves installing" \
    ".clouve-state lost+found | lost+found | keep | installing " "$(line redo-wait-left)"
  assert_eq "... saying once that it waits" "1" "$(line redo-wait-lines)"
  assert_eq "a quiet database: no wait, the redo line (with the install's start time and what goes)" "0 0 1" \
    "$(line redo-quiet)"
  assert_eq "a statement that doesn't end: the start asks again, then stops, nothing dropped" "1 asked-again 0" \
    "$(line redo-busy)"
  assert_eq "... and nothing removed" ".clouve-state .hidden clouve config.php lib lost+found out | cache lost+found x \
| keep | installing " "$(line redo-busy-left)"
  assert_eq "a table made after the drop: the start stops" "1 1" "$(line redo-late)"
  assert_eq "... before it empties the volumes" ".clouve-state .hidden clouve config.php lib lost+found out | cache \
lost+found x | keep | installing " "$(line redo-late-left)"
  assert_eq "a table name with anything but [a-z0-9_] after mdl_: nothing dropped" "1 0" "$(line redo-badname)"
}

# volumes_but_note: volumes_listing without the record's folder and its note, and without the top folder's size (an
# entry made in it can change that), for "nothing changed but the note" checks.
volumes_but_note() {
  volumes_listing | grep -vE '^/v/\.clouve-state(/needs-attention)? ' | sed -E 's#^(/v [0-9]+ [0-9]+) [0-9]+$#\1#'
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
# stopped page answers, so on-call finds both; nothing installed, and the volumes as BEFORE but the note.
pw_stopped() {
  assert_eq "$1: the start stops and waits (D503-665)" "gate-stop" "$got"
  assert_contains "... with the line that names the variable" "$log" "$PW_LINE"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED moodle: MOODLE_PASSWORD is empty')"
  # shellcheck disable=SC2016  # runs in the container
  assert_eq "... the note: its keys, and the line's reason" "reason since from to kind last_good |password|1|1 $PW_WORDS" \
    "$(note_keys) $(on_volume 'sed -n "s/^reason=//p" /v/.clouve-state/needs-attention')"
  serves_standin "... only the stand-in's stopped page answers on port 80, with its X-Clouve-Standin header"
  assert_eq "... the clouve-ops sshd runs, so the AI Assistant can read the note" "yes" "$(sshd_runs)"
  assert_eq "... and installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_eq "... the volumes are as they were but the note" "$2" "$(volumes_but_note)"
}

# --- no-password: a first start with no admin password ----------------------------
case_no_password() {
  local before got log
  echo "no-password: a first start with MOODLE_PASSWORD empty"
  new_site no-password || { fail "no-password: the site's volumes and database"; return; }
  before="$(volumes_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a first start with no password" "$before"
  assert_eq "the record's folder holds only the note" "0:700 needs-attention " "$(record_state)"
  assert_eq "no mdl_ table" "0" "$(mdl_tables)"

  # gate_decide's status 3, a check of the app's own that stopped the start. Moodle names no such check, so the image's
  # install-record.sh is mounted with one stand-in line that answers 3; the stop must still bring up the sshd (D503-1103).
  echo "  gate_decide's status 3: the start waits with the clouve-ops sshd up"
  docker run --rm --network none --entrypoint cat "$APP_IMAGE" /clouve/moodle/installer/install-record.sh \
    > "$STATUS3" || { fail "reads the image's install-record.sh"; return; }
  echo 'gate_decide() { _gate_stop_log "a stand-in check stopped it." "$(date -u +%FT%TZ)" - - -; return 3; }' >> "$STATUS3"
  start_app "" Sample-Admin-1 "$STATUS3:/clouve/moodle/installer/install-record.sh:ro"
  assert_eq "the start stops and waits" "gate-stop" "$(wait_for_start 300)"
  assert_eq "... for the stand-in's reason" "1" "$(app_log | grep -c 'STOPPED moodle: a stand-in check stopped it\.')"
  assert_eq "... the clouve-ops sshd runs, so the AI Assistant can read the note" "yes" "$(sshd_runs)"
}

# --- install-xml and plugins: the first start killed part way ----------------------
# case_cut CASE ERE WHAT LATER: kills the first start at the first line matching ERE, checks that the log has no
# line LATER yet (the cut came where it should), then a start with no password, then two starts.
case_cut() {
  local name="$1" ere="$2" what="$3" later="$4" log got before tables
  echo "$name: the first start killed $what"
  new_site "$name" || { fail "$name: the site's volumes and database"; return; }
  start_app || { fail "$name: the first start"; return; }
  if ! wait_for_line "$ere" 900; then
    fail "$name: the install reached the cut point"
    app_log | tail -n 20 | sed 's/^/    /'
    return
  fi
  assert_eq "while it installs, only the stand-in's set-up page answers on port 80 (d6 m3, WORDS 34)" \
    "200 moodle 1 503" "$(standin_page "Moodle is being set up")"
  docker kill "$APP" >/dev/null 2>&1
  # docker kill returns once the signal is sent; after docker wait the log is whole (D503-1388)
  docker wait "$APP" >/dev/null 2>&1
  whole_log "$APP"; log="$DOCKER_LOG"
  if grep -qF -- "$later" <<< "$log"; then
    fail "the start was killed $what (the log already has \"$later\")"
  else
    pass "the start was killed $what"
  fi
  assert_eq "the record holds installing after the kill: root's folder, mode 700, root's file, mode 600" \
    "0:700 installing " "$(record_state)"

  quiet_db
  tables="$(mdl_tables)"
  echo "    mdl_ tables after the kill: $tables"
  before="$(volumes_but_note)"
  start_app "" ""
  got="$(wait_for_start 300)"
  log="$(app_log)"
  pw_stopped "a start with no password" "$before"
  assert_eq "... the record keeps installing, beside the note" "0:700 installing needs-attention " "$(record_state)"
  assert_eq "... the tables are as they were" "$tables" "$(mdl_tables)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the next start: $got"
  echo "    the next start waited for the cut-off install's statements in the database: $(grep -cF -- \
    "[clouve-start] waiting up to 180 s for the cut install's database statements to end" <<< "$log")"
  assert_eq "the next start finishes" "done" "$got"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "... installs again" "1" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_contains "... and the install finishes" "$log" "Moodle installation completed successfully!"
  assert_get_root "the site serves: GET /"
  assert_eq "one admin" "1" "$(sql "SELECT COUNT(*) FROM mdl_user WHERE username = 'admin' AND deleted = 0")"
  assert_eq "the database is at the image's version" "$IMAGE_VERSION" \
    "$(sql "SELECT value FROM mdl_config WHERE name = 'version'" | cut -d. -f1)"
  assert_eq "the stamp records it" "$IMAGE_VERSION" "$(on_volume 'cat /v/clouve/installed/version')"
  assert_eq "the record holds installed only, root's" "0:700 installed " "$(record_state)"
  if docker exec -u www-data "$APP" sh -c ': > /var/www/html/.clouve-state/installing' 2>/dev/null; then
    fail "www-data can't write in the record's folder"
  else
    pass "www-data can't write in the record's folder"
  fi
  if docker exec -u www-data "$APP" rmdir /var/www/html/.clouve-state 2>/dev/null; then
    fail "www-data can't remove the record's folder (it holds installed)"
  else
    pass "www-data can't remove the record's folder (it holds installed)"
  fi

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the third start: $got"
  assert_eq "a third start finishes" "done" "$got"
  assert_eq "... doesn't install again" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_eq "... and finds no cut install" "0" "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "... and writes last-good" "0:700 installed last-good " "$(record_state)"
  assert_get_root "the site still serves: GET /"
}

# --- finished: a finished site, then starts that www-data prepared -------------------
case_finished() {
  local log got tables since
  echo "finished: a finished site, then starts that www-data has prepared"
  new_site finished || { fail "finished: the site's volumes and database"; return; }
  start_app || { fail "finished: the first start"; return; }
  got="$(wait_for_start 900)"
  assert_eq "the site installs" "done" "$got"
  [ "$got" = "done" ] || return
  assert_eq "... no STOPPED line, nothing but signal lines on stdout, and only the writer holds it (D503-570)" \
    "0 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED moodle: ')"
  sql "INSERT INTO mdl_config (name, value) VALUES ('clouve_cut_test', 'kept')"
  docker exec -u www-data "$APP" sh -c 'echo kept > /var/moodledata/clouve-cut-test'
  tables="$(mdl_tables)"
  echo "    mdl_ tables: $tables"
  assert_eq "the record holds installed, and its folder is root's, mode 700" "0:700 installed " "$(record_state)"

  # kept LABEL: the data and the tables are as they were, and nothing installed.
  kept() {
    assert_eq "$1: the row in mdl_config is there" "kept" \
      "$(sql "SELECT value FROM mdl_config WHERE name = 'clouve_cut_test'")"
    assert_eq "$1: as many mdl_ tables as before" "$tables" "$(mdl_tables)"
    assert_eq "$1: the file in moodledata is there" "kept" \
      "$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint cat -v "$RUN-moodledata:/d" \
        "$APP_IMAGE" /d/clouve-cut-test 2>/dev/null)"
    assert_eq "$1: installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
    assert_eq "$1: removes nothing" "0" "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  }
  # ops_sshd: 1 once an sshd runs in the app container (20 s at most), 0 otherwise.
  ops_sshd() {
    local i
    for ((i = 0; i < 40; i++)); do
      # shellcheck disable=SC2016  # the script is for the sh in the container
      docker exec "$APP" sh -c 'for p in /proc/[0-9]*; do [ "$(cat "$p/comm" 2>/dev/null)" = sshd ] && exit 0; done
        exit 1' 2>/dev/null && { echo 1; return; }
      sleep 0.5
    done
    echo 0
  }
  # stopped LABEL [GONE [restore]]: the start logged the STOPPED line for GONE (config.php by default) and the note,
  # and only the stand-in answers.
  stopped() {
    assert_eq "$1: the start stops and waits" "gate-stop" "$got"
    assert_contains "$1: ... with the STOPPED line, which names what is gone and what support does (d6 m4)" "$log" \
      "$(stop_line "${2:-$GONE_CONFIG}" "${3:-}")"
    assert_eq "$1: ... the note's keys" "reason since from to kind last_good |repair|1|1" "$(note_keys)"
    assert_eq "$1: ... the STOPPED line on stdout alone, nothing but signal lines there, only the writer holds it (D503-570)" \
      "1 0 0 ok" "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED moodle: ')"
    serves_standin "$1: ... and only the stand-in's stopped page answers on port 80"
    assert_eq "$1: ... and the clouve-ops sshd runs, for support and the AI Assistant" "1" "$(ops_sshd)"
    kept "$1"
  }

  docker exec -u www-data "$APP" rm -rf /var/www/html/clouve/installed
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "clouve/installed/ removed: the start finishes" "done" "$got"
  kept "clouve/installed/ removed"
  assert_get_root "clouve/installed/ removed: the site serves"
  assert_eq "... and last-good is written" "0:700 installed last-good " "$(record_state)"

  docker exec -u www-data "$APP" sh -c 'cd /var/www/html && mv .clouve-state .x &&
    mkdir .clouve-state && echo forged > .clouve-state/installing'
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a forged record of www-data's, root's renamed away: the start finishes" "done" "$got"
  assert_contains "... moves the forged folder aside" "$log" "so it is moved aside to .clouve-state.aside-"
  assert_contains "... finds the site installed and records it" "$log" \
    "[clouve-start] Recorded that Moodle is installed on this volume (/var/www/html/.clouve-state/installed)"
  assert_eq "... and warns once that the renamed folder looks like the state folder (WORDS 37)" "1" "$(grep -cxF \
    "[clouve-start] /var/www/html/.x looks like Moodle's state folder under another name. It isn't read; a new one was made at /var/www/html/.clouve-state. Support can remove the old one." \
    <<< "$log")"
  kept "a forged record"
  assert_get_root "a forged record: the site serves"

  # conf_print: config.php's owner, group, mode and checksum (never its text, which holds the database password).
  conf_print() { docker exec -u 0 "$APP" sh -c 'stat -c "%U:%G %a" /var/www/html/config.php && md5sum < /var/www/html/config.php' 2>&1 | tr '\n' ' '; }
  local conf_was out r block
  conf_was="$(conf_print)"
  docker exec -u www-data "$APP" rm -f /var/www/html/config.php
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

  # Support's repair (d6 m4): the README's command, as written, as root in the waiting container, then a restart.
  block="$(readme_repair_block)"
  out="$(docker exec -u 0 "$APP" bash -euc "$block" 2>&1)"; r=$?
  assert_eq "the README's repair, run as written, puts config.php back" "0 1" \
    "$r $(grep -c '^\[clouve-repair\] config.php is back in /var/www/html' <<< "$out")"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "the start after the repair finishes" "done" "$got"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  kept "the repair"
  assert_get_root "the repair: the site serves"
  assert_eq "... config.php is install.php's again once the start has set it: owner, mode and text" "$conf_was" "$(conf_print)"
  if [ "$conf_was" != "$(conf_print)" ]; then
    docker exec -u 0 "$APP" sh -c 'sed "s/dbpass.*/dbpass [not shown]/" /var/www/html/config.php' | sed 's/^/    now | /'
  fi
  assert_eq "... the note is gone, and last-good written" "0:700 installed last-good " "$(record_state)"
  out="$(docker exec -u 0 "$APP" /clouve/moodle/installer/repair.sh 2>&1)"; r=$?
  assert_eq "repair.sh on an installed site changes nothing and says so" "1 1" \
    "$r $(grep -c 'there is nothing to put back' <<< "$out")"

  # The site's code takes the mark away (rolesactive 0): the stop names it, and repair.sh sets it again.
  sql "UPDATE mdl_config SET value = '0' WHERE name = 'rolesactive'"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  stopped "rolesactive set to 0 by the site's code" "$GONE_MARK"
  out="$(docker exec -u 0 "$APP" bash -euc "$block" 2>&1)"; r=$?
  assert_eq "... the README's repair sets the mark again" "0 1" \
    "$r $(grep -c '^\[clouve-repair\] The site.s database marks Moodle.s install as finished again' <<< "$out")"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "... and the start after it finishes" "done" "$got"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  kept "the mark set again"

  # Moodle's settings table gone: the stop says the restore, and repair.sh refuses.
  sql "RENAME TABLE mdl_config TO mdl_config_aside"
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "mdl_config gone: the start stops and waits" "gate-stop" "$got"
  assert_contains "... and its line says the restore, dated (d5's sentence where no repair can)" "$log" \
    "$(stop_line "$GONE_TABLE" restore)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED moodle: ')"
  out="$(docker exec -u 0 "$APP" /clouve/moodle/installer/repair.sh 2>&1)"; r=$?
  assert_eq "... repair.sh changes nothing and says the site needs the restore" "1 1" \
    "$r $(grep -c 'needs the restore from a backup' <<< "$out")"
  sql "RENAME TABLE mdl_config_aside TO mdl_config"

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

# --- runbook: a site cut before 5.0.3, and the README's commands for support ---------
# readme_block: the bash block in apps/moodle/README.md's section "A first install that was stopped part way".
readme_block() {
  awk '/^### A first install that was stopped part way$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/moodle/README.md"
}
# readme_repair_block: the bash block in apps/moodle/README.md's section "Putting back what a stop names".
readme_repair_block() {
  awk '/^### Putting back what a stop names$/ { s = 1; next }
    s && /^##/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO/apps/moodle/README.md"
}
case_runbook() {
  local log got block out r
  echo "runbook: a first install the 5.0.2 image started, killed, then the README's commands for support"
  block="$(readme_block)"
  if [[ "$block" != *".clouve-state"* ]]; then
    fail "the README's section has its bash block"; return
  fi
  new_site runbook || { fail "runbook: the site's volumes and database"; return; }
  start_app "$OLD_IMAGE" || { fail "runbook: the first start"; return; }
  if ! wait_for_line '^-->[a-z]+_[a-z0-9_]+$' 900; then
    fail "runbook: the install reached the plugins"; app_log | tail -n 20 | sed 's/^/    /'; return
  fi
  docker kill "$APP" >/dev/null 2>&1
  assert_eq "the 5.0.2 image wrote no record" "none" "$(record_state)"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  assert_eq "a start on this image stops and waits" "gate-stop" "$got"
  assert_contains "... with the STOPPED line, which names the mark that the install finished and the README's steps for \
a first install cut before 5.0.3, not the repair (RV-MKT1 r8 m3)" "$log" "$(stop_line "$GONE_MARK" first)"
  assert_eq "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(stdout_streams "$APP" '^\[clouve-start\] STOPPED moodle: ')"
  assert_eq "... and so does the note" "1" "$(docker exec -u 0 "$APP" cat /var/www/html/.clouve-state/needs-attention \
    2>/dev/null | grep -cxF "reason=${GONE_MARK}, but this volume already holds a site, so it isn't installed again. An \
install would run the site's own files with the owner's password. Nothing was changed. $FIRST_END")"
  r=0; out="$(docker exec -u 0 "$APP" /clouve/moodle/installer/repair.sh 2>&1)" || r=$?
  assert_eq "... repair.sh changes nothing there and points to these steps" "1 1" \
    "$r $(grep -c 'follow the README.s steps for that (A first install that was stopped part way)' <<< "$out")"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_eq "... and leaves only the note" "0:700 needs-attention " "$(record_state)"
  assert_eq "the README's signs: rolesactive isn't 1" "no" \
    "$(sql "SELECT IF(COUNT(*) = 1, 'yes', 'no') FROM mdl_config WHERE name = 'rolesactive' AND value = '1'")"
  assert_eq "... the admin has Moodle's placeholder password" "adminsetuppending" \
    "$(sql "SELECT password FROM mdl_user WHERE username = 'admin'")"
  assert_eq "... no users but guest and admin" "admin,guest" \
    "$(sql "SELECT GROUP_CONCAT(username ORDER BY username) FROM mdl_user WHERE deleted = 0")"
  assert_eq "... no course but the site's" "0" "$(sql "SELECT COUNT(*) FROM mdl_course WHERE format <> 'site'")"

  if docker exec "$APP" bash -euc "$block"; then pass "the README's commands run as written, as root"; else
    fail "the README's commands run as written, as root"; fi
  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the start after the commands: $got"
  assert_eq "the start after them finishes" "done" "$got"
  assert_eq "... says in one line that the first install was cut off and is done again" "1" \
    "$(grep -cF -- "$REDO_LINE" <<< "$log")"
  assert_eq "... installs again" "1" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_contains "... and the install finishes" "$log" "Moodle installation completed successfully!"
  assert_get_root "the site serves: GET /"
  assert_eq "rolesactive is 1" "1" "$(sql "SELECT value FROM mdl_config WHERE name = 'rolesactive'")"
  assert_eq "the admin's password isn't the placeholder" "1" \
    "$(sql "SELECT COUNT(*) FROM mdl_user WHERE username = 'admin' AND password LIKE '\\$%'")"
  assert_eq "the stamp records the image's version" "$IMAGE_VERSION" "$(on_volume 'cat /v/clouve/installed/version')"
  assert_eq "the record holds installed, and the note is gone" "0:700 installed " "$(record_state)"
}

# --- window: an install cut between rolesactive and the default settings (D503-277) -----
# install.php (lib/installlib.php:484-506) sets rolesactive to 1, ends the upgrade flag (unset_config, a DELETE), then
# applies the default settings. hold_after_rolesactive starts a root session that waits for mdl_config, then puts a
# trigger on it that holds that DELETE (DO SLEEP) once rolesactive is 1: the install stops at the window's first write,
# with rolesactive committed and nothing after it. It runs in the background, with WIN_OUT made first, and its status
# says whether the trigger is in place. held_in_window then waits until the install's DELETE sleeps in it; a KILL of
# that statement rolls it back, and the flag stays set, as a cut there leaves it.
WIN_OUT=''
dbroot() { docker exec "$DB" mysql -h127.0.0.1 -uroot -proot_password -N -B -e "$1" 2>/dev/null; }
hold_after_rolesactive() {
  local end=$((SECONDS + 180))
  until [ "$(dbroot 'SELECT 1')" = 1 ]; do
    (( SECONDS < end )) || return 1
    sleep 1
  done
  docker exec -i "$DB" mysql -h127.0.0.1 -uroot -proot_password -N -B --unbuffered > "$WIN_OUT" 2>&1 <<'SQL' &
CREATE DATABASE apps_cut_hold;
DELIMITER //
CREATE PROCEDURE apps_cut_hold.config_table(IN secs INT)
BEGIN
  DECLARE n INT DEFAULT 0;
  DECLARE t0 DATETIME(3) DEFAULT NOW(3);
  WHILE n = 0 AND TIMESTAMPDIFF(SECOND, t0, NOW(3)) < secs DO
    SELECT COUNT(*) INTO n FROM information_schema.tables WHERE table_schema = 'moodle' AND table_name = 'mdl_config';
    IF n = 0 THEN DO SLEEP(0.05); END IF;
  END WHILE;
  IF n = 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'no mdl_config came'; END IF;
END//
CALL apps_cut_hold.config_table(900)//
CREATE TRIGGER moodle.apps_cut_window BEFORE DELETE ON moodle.mdl_config FOR EACH ROW
BEGIN
  IF OLD.name = 'upgraderunning' AND (SELECT value FROM moodle.mdl_config WHERE name = 'rolesactive') = '1' THEN
    DO SLEEP(1800);
  END IF;
END//
DELIMITER ;
SELECT 'armed';
SQL
  wait $! 2>/dev/null
  grep -qx armed "$WIN_OUT"
}
held_in_window() {
  local end=$((SECONDS + 900)) n
  while (( SECONDS < end )); do
    # The trigger runs as its definer, so the processlist names root: the sleep is found by its statement.
    n="$(dbroot "SELECT id FROM information_schema.processlist WHERE state = 'User sleep' AND info = 'DO SLEEP(1800)' LIMIT 1")"
    [ -n "$n" ] && { echo "$n"; return 0; }
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || return 1
    sleep 0.5
  done
  return 1
}
release_window() {
  [ -z "${1:-}" ] || dbroot "KILL $1" >/dev/null
  dbroot "DROP TRIGGER IF EXISTS moodle.apps_cut_window" >/dev/null
  dbroot "DROP DATABASE IF EXISTS apps_cut_hold" >/dev/null
  [ -z "$WIN_OUT" ] || rm -f -- "$WIN_OUT"
  WIN_OUT=''
}
# new_settings: what Moodle's admin/index.php asks before it sends the admin to the form of settings without a value
# (any_new_admin_settings), as www-data in the app: "none" or "some".
new_settings() {
  # shellcheck disable=SC2016  # PHP, for php
  docker exec -u www-data "$APP" php -r 'define("CLI_SCRIPT", true); require "/var/www/html/config.php";
    require_once $CFG->libdir . "/adminlib.php"; echo any_new_admin_settings(admin_get_root()) ? "some" : "none";' 2>/dev/null
}
case_window() {
  local log got id
  echo "window: a first install the 5.0.2 image started, cut after rolesactive and before the default settings"
  new_site window || { fail "window: the site's volumes and database"; return; }
  WIN_OUT="$(mktemp)" || { fail "window: a file for the hold's output"; return; }
  hold_after_rolesactive &
  local hold=$!
  start_app "$OLD_IMAGE" || { fail "window: the first start"; return; }
  wait "$hold" || { fail "window: the hold is in place once mdl_config is made"; [ -z "$WIN_OUT" ] || sed 's/^/    | /' "$WIN_OUT"; release_window; return; }
  if ! id="$(held_in_window)"; then
    fail "window: the install reached the window and waits in it"; app_log | tail -n 20 | sed 's/^/    | /'
    release_window; return
  fi
  docker kill "$APP" >/dev/null 2>&1
  release_window "$id"
  quiet_db
  assert_eq "the cut came in the window: rolesactive is 1" "1" "$(sql "SELECT value FROM mdl_config WHERE name = 'rolesactive'")"
  assert_eq "... registerauth isn't set" "0" "$(sql "SELECT COUNT(*) FROM mdl_config WHERE name = 'registerauth'")"
  assert_eq "... the site has no name yet" "" "$(sql "SELECT fullname FROM mdl_course WHERE format = 'site'")"
  assert_eq "... the 5.0.2 image wrote no record" "none" "$(record_state)"
  # The site sat for a while before this image came: the cut install's upgrade flag (now + 120 s) has run out.
  sql "UPDATE mdl_config SET value = UNIX_TIMESTAMP() - 60 WHERE name = 'upgraderunning'"

  start_app
  got="$(wait_for_start 900)"
  log="$(app_log)"
  [ "$got" = "done" ] || show_tail "the start on this image: $got"
  assert_eq "a start on this image finishes" "done" "$got"
  assert_eq "... installs nothing" "0" "$(grep -c 'INITIALIZING Moodle' <<< "$log")"
  assert_eq "... says once that the default settings are applied now" "1" \
    "$(grep -cF "[clouve-start] Moodle's first install on this volume stopped before it applied its default settings" <<< "$log")"
  assert_eq "... and that they are" "1" "$(grep -cxF "[clouve-start] Moodle's default settings are applied" <<< "$log")"
  assert_eq "registerauth is set" "1" "$(sql "SELECT COUNT(*) FROM mdl_config WHERE name = 'registerauth'")"
  assert_eq "Moodle finds no admin setting without a value" "none" "$(new_settings)"
  assert_eq "the site's names are the deployment's" "Sample Moodle Site|Sample Moodle Site" \
    "$(sql "SELECT CONCAT(fullname, '|', shortname) FROM mdl_course WHERE format = 'site'")"
  assert_eq "the upgrade flag is gone" "0" "$(sql "SELECT COUNT(*) FROM mdl_config WHERE name = 'upgraderunning'")"
  assert_eq "the admin's password is the deployment's, not reset" "1" \
    "$(sql "SELECT COUNT(*) FROM mdl_user WHERE username = 'admin' AND password LIKE '\$%'")"
  assert_get_root "the site serves: GET /"
  assert_eq "the record holds installed and last-good" "0:700 installed last-good " "$(record_state)"

  start_app
  got="$(wait_for_start 600)"
  log="$(app_log)"
  assert_eq "a later start finishes" "done" "$got"
  assert_eq "... and applies nothing" "0" "$(grep -c "default settings" <<< "$log")"
}

echo "Moodle's install gate: $APP_IMAGE and $DB_IMAGE"
IMAGE_VERSION="$(image_version)"
if [[ ! "$IMAGE_VERSION" =~ ^[0-9]{10}$ ]]; then
  echo "Can't read the Moodle \$version in $APP_IMAGE." >&2
  exit 2
fi
need_db=false
for c in "${CASES[@]}"; do [ "$c" = unit ] || need_db=true; done
if [ "$need_db" = true ]; then nd_shaper_ready || exit 2; fi
for c in "${CASES[@]}"; do
  before=$PASSES
  case "$c" in
    unit) case_unit ;;
    no-password) case_no_password; end_site ;;
    install-xml) case_cut install-xml '^-->System$' "while install.xml loads" "install.xml: Success"; end_site ;;
    plugins) case_cut plugins '^-->[a-z]+_[a-z0-9_]+$' "while the plugins install" \
      "Moodle installation completed successfully!"; end_site ;;
    finished) case_finished; end_site ;;
    runbook) case_runbook; end_site ;;
    window) case_window; end_site ;;
  esac
  # A case whose function is gone or renamed says no FAIL and makes no check.
  [ "$PASSES" -gt "$before" ] || fail "$c: the case made no check that passed"
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
