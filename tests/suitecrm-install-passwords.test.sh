#!/bin/bash
# ============================================================================
# SuiteCRM's installer and the two passwords it writes in clear text (release 5.0.6, D506-47)
# ============================================================================
# SuiteCRM's installer writes the owner's and the database's password to public/legacy/config_si.php and to PHP's session.
# Before 5.0.6 the first was on the volume, and it stayed there when the install was cut off. From 5.0.6 both are in
# /run/clouve-install, which goes with the container (apps/suitecrm/image/installer/lib.sh, sc_install_secrets_ready).
#
# Each case is a real first install whose database freezes (docker pause) while the installer makes its tables. There, and
# again once the install has been cut off, the test looks for the passwords themselves, not for a file's name: on the
# whole volume, in the container's /tmp, /run, /var/tmp and /var/log, and in its log. The owner's may be nowhere. The
# database's may be only in SuiteCRM's own settings files (.env.local and public/legacy/config.php), which every site has,
# and in root's options file in /run/clouve.
#   limit  the install runs past its time limit: the container waits for a person.
#   stop   the container is asked to stop (a deployment that is paused or deleted in its first minutes).
#   kill   the container is killed. Nothing was on the volume, so nothing stays there. Then the volume gets what an image
#          from before 5.0.6 leaves, the file with both passwords, and the next start removes it before the database
#          answers. The file comes back while that start waits, as a restore would bring it, and the start removes it
#          again although it stops at the install gate. It removes a link of that name too, and what the link names stays.
#          Once the reason for the stop is gone, the next start installs SuiteCRM.
#   fail   the database goes away, so SuiteCRM's installer fails and the start ends.
#
# --image NAME=REF uses an image that is already built (suitecrm, suitecrm-mariadb); otherwise the test builds it and
# removes it at the end. No password is on a command line: docker reads them from the test's environment, and grep from its
# stdin. Everything is named sc-t-<pid>-pw-* (SUITECRM_TEST_PREFIX changes the sc-t-<pid>- part), uses no Docker network and
# is removed at the end. SUITECRM_TEST_JOBS is how many cases run at once (default 2). Needs Docker. About 4 minutes.
#
# Usage: bash tests/suitecrm-install-passwords.test.sh [--image NAME=REF]... [limit|stop|kill|fail]...
# Exit status: 0 when every check passes, 1 when one fails, 2 without Docker.
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/suitecrm-test-lib.sh
. "$SCRIPT_DIR/lib/suitecrm-test-lib.sh"
SC_PREFIX="${SC_PREFIX}pw-"
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image) sc_parse_image_option "${2:-}" || exit 2; shift ;;
    limit | stop | kill | fail) CASES+=("$1") ;;
    *) sed -n 's/^# \(Usage: .*\)/\1/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ "${#CASES[@]}" -gt 0 ] || CASES=(limit stop kill fail)
sc_need_docker
WORK="$(mktemp -d)"
cleanup() {
  local c
  for c in "${CASES[@]}"; do docker unpause "$SC_PREFIX$c-db" > /dev/null 2>&1; done
  sc_cleanup
  rm -rf -- "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
sc_remove_resources
if ! sc_image suitecrm || ! sc_image suitecrm-mariadb; then echo "The images don't build, or aren't on this machine." >&2; exit 1; fi
APP_IMAGE="${SC_IMAGE[suitecrm]}" DB_IMAGE="${SC_IMAGE[suitecrm-mariadb]}"

rand() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }
SUITECRM_ADMIN_PASSWORD="Owner-$(rand)" DATABASE_PASSWORD="Db-$(rand)" MYSQL_ROOT_PASSWORD="Root-$(rand)"
MYSQL_PASSWORD="$DATABASE_PASSWORD" MYSQL_PWD="$MYSQL_ROOT_PASSWORD"
export SUITECRM_ADMIN_PASSWORD DATABASE_PASSWORD MYSQL_PASSWORD MYSQL_ROOT_PASSWORD MYSQL_PWD
pin=(${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"})

# In a case, N is its name's start: $N-app, $N-db, ${N}-data.
dbroot() { docker exec -e MYSQL_PWD "$N-db" mariadb -uroot -N -B -e "$1" 2> /dev/null; }
# installing: a new site whose installer has made its first tables when the database freezes.
installing() {
  local n=0
  sc_new_disk "$N-data" || return 1
  docker run "${pin[@]}" -d --name "$N-db" --network none --memory 1g -e MYSQL_DATABASE=suitecrm -e MYSQL_USER=suitecrm \
    -e MYSQL_PASSWORD -e MYSQL_ROOT_PASSWORD "$DB_IMAGE" > /dev/null || return 1
  sc_wait_for 180 docker exec "$N-db" healthcheck.sh --connect --innodb_initialized || return 1
  # The app shares the database's loopback: no Docker network.
  docker run "${pin[@]}" -d --name "$N-app" --network "container:$N-db" --memory 1g -v "$N-data:/var/www/html" \
    -e DATABASE_HOST=127.0.0.1 -e DATABASE_PORT=3306 -e DATABASE_NAME=suitecrm -e DATABASE_USER=suitecrm -e DATABASE_PASSWORD \
    -e SUITECRM_URL=https://crm.example.test -e SUITECRM_ADMIN_USER=admin@example.test -e SUITECRM_ADMIN_PASSWORD \
    -e SUITECRM_INSTALL_DEMO_DATA=no -e "CLOUVE_INSTALL_LIMIT_SECONDS=${1:-1800}" "$APP_IMAGE" > /dev/null || return 1
  until [ "$(dbroot "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'suitecrm'")" -ge 5 ] 2> /dev/null; do
    ((n++ < 900)) && sc_running "$N-app" || return 1
    sleep 0.2
  done
  docker pause "$N-db" > /dev/null
}
# holds PASSWORD PLACE...: the files that hold it, each below its place's name, without the ones that may. The search of the
# volume runs in a container of its own, so nothing is copied; the container's places are look's copies.
holds() {
  local pw="$1" may='^$' place
  shift
  [ "$pw" = "$SUITECRM_ADMIN_PASSWORD" ] || may='^(volume/\.env\.local|volume/public/legacy/config\.php|container/run/clouve/[^/]*)$'
  for place in "$@"; do
    case "$place" in
      volume) docker run "${pin[@]}" --rm -i --network none -v "$N-data:/volume:ro" --entrypoint grep "$APP_IMAGE" -rlaF -f - /volume <<< "$pw" | sed 's|^/||' ;;
      *) (cd "$WORK/$N" && grep -rlaF -f - "$place" <<< "$pw") ;;
    esac
  done | grep -vE "$may" | sort
}
# look: copies of the container's own places and of its log, for holds.
look() {
  local d="$WORK/$N"
  chmod -R u+rwX "$d" 2> /dev/null
  rm -rf -- "$d"
  mkdir -p "$d/container"
  docker export "$N-app" | tar -C "$d/container" -xf - --no-same-permissions --delay-directory-restore tmp run var/tmp var/log 2> /dev/null
  # The whole log: a password in a line that Docker hasn't copied yet would be missed
  whole_log "$N-app"
  printf '%s\n' "$DOCKER_LOG" > "$d/container/log"
}
# nowhere LABEL: neither password is where it may not be.
nowhere() {
  look
  assert_eq "$1" "owner's: none, database's: none" \
    "owner's: $(holds "$SUITECRM_ADMIN_PASSWORD" volume container | paste -sd' ' | sed 's/^$/none/'), database's: $(holds "$DATABASE_PASSWORD" volume container | paste -sd' ' | sed 's/^$/none/')"
}
# in_the_middle: while the installer runs, it has the passwords in its folder off the volume, so the search does find them.
in_the_middle() {
  look
  assert_eq "$1: while the installer runs, neither password is on the volume" "" \
    "$( { holds "$SUITECRM_ADMIN_PASSWORD" volume; holds "$DATABASE_PASSWORD" volume; } | sort -u | paste -sd' ')"
  assert_eq "$1: ... the installer has them in its own folder, which goes with the container" "container/run/clouve-install/config_si.php" \
    "$(holds "$SUITECRM_ADMIN_PASSWORD" container | grep -v '/sess_')"
  assert_eq "$1: ... which is closed to everyone but www-data" "700 www-data" "$(docker exec "$N-app" stat -c '%a %U' /run/clouve-install 2>&1)"
}

case_limit() {
  installing 120 || { fail "limit: the installer is at its tables"; return; }
  in_the_middle limit
  sc_wait_log "$N-app" "[clouve-start] STOPPED suitecrm: " 200 || { fail "limit: the install stops at its limit"; return; }
  assert_eq "limit: the container waits for a person" "true" "$(docker inspect -f '{{.State.Running}}' "$N-app")"
  nowhere "limit: neither password is left"
}
case_stop() {
  installing || { fail "stop: the installer is at its tables"; return; }
  in_the_middle stop
  docker stop -t 30 "$N-app" > /dev/null
  assert_eq "stop: the container ends on the request, not at docker's kill" "0" "$(docker inspect -f '{{.State.ExitCode}}' "$N-app")"
  nowhere "stop: neither password is left"
}
case_fail() {
  installing || { fail "fail: the installer is at its tables"; return; }
  in_the_middle fail
  docker kill "$N-db" > /dev/null
  docker wait "$N-db" > /dev/null
  timeout 120 docker wait "$N-app" > /dev/null
  whole_log "$N-app"
  assert_eq "fail: SuiteCRM's installer fails and the start ends" "1 1" \
    "$(docker inspect -f '{{.State.ExitCode}}' "$N-app") $(grep -c "SuiteCRM's installer failed" <<< "$DOCKER_LOG")"
  nowhere "fail: neither password is left"
}
case_kill() {
  installing || { fail "kill: the installer is at its tables"; return; }
  in_the_middle kill
  docker kill "$N-app" > /dev/null
  docker wait "$N-app" > /dev/null
  docker unpause "$N-db" > /dev/null
  # Users of the customer's in the database: the start stops at the install gate and changes nothing.
  dbroot "SET FOREIGN_KEY_CHECKS = 0; DROP TABLE IF EXISTS suitecrm.users; CREATE TABLE suitecrm.users (id VARCHAR(36)); INSERT INTO suitecrm.users VALUES ('a'), ('b'), ('c')"
  docker pause "$N-db" > /dev/null
  # What an image from before 5.0.6 leaves, and a link of the same name to a file that isn't the installer's.
  # shellcheck disable=SC2016  # runs in the container
  printf '%s\n%s\n' "$SUITECRM_ADMIN_PASSWORD" "$DATABASE_PASSWORD" |
    docker run "${pin[@]}" --rm -i --network none -v "$N-data:/v" --user www-data --entrypoint bash "$APP_IMAGE" -c '
      cd /v/public && rm -f legacy/config_si.php && cat > legacy/config_si.php && echo theirs > kept.txt && ln -s kept.txt config_si.php'
  look
  assert_eq "kill: (the volume has the file as an older image leaves it)" "volume/public/legacy/config_si.php" "$(holds "$SUITECRM_ADMIN_PASSWORD" volume)"
  docker start "$N-app" > /dev/null
  sc_wait_for 60 docker exec "$N-app" sh -c '[ ! -e /var/www/html/public/legacy/config_si.php ]'
  assert_eq "kill: the next start removes it before the database answers" "" "$(holds "$SUITECRM_ADMIN_PASSWORD" volume)"
  # shellcheck disable=SC2016  # runs in the container
  docker exec -i -u www-data "$N-app" sh -c 'cat > /var/www/html/public/legacy/config_si.php' <<< "$SUITECRM_ADMIN_PASSWORD"
  assert_eq "kill: (the file is back while the start waits)" "volume/public/legacy/config_si.php" "$(holds "$SUITECRM_ADMIN_PASSWORD" volume)"
  docker unpause "$N-db" > /dev/null
  sc_wait_log "$N-app" "[clouve-start] STOPPED suitecrm: " 120 || { fail "kill: the next start stops at the install gate"; return; }
  nowhere "kill: the next start stops at the install gate, and neither password is left"
  assert_eq "kill: ... the link of that name is gone, and the file it named stays" "gone theirs" \
    "$(docker exec "$N-app" sh -c 'cd /var/www/html/public && { [ -L config_si.php ] || echo gone; } && cat kept.txt' | xargs)"
  dbroot "DROP TABLE suitecrm.users"
  docker restart -t 30 "$N-app" > /dev/null
  sc_wait_for 400 sc_apache_serves "$N-app"
  assert_eq "kill: the start after it installs SuiteCRM" "installed" "$(docker exec "$N-app" ls /var/www/html/tmp/clouve-backup | grep -x installed)"
  nowhere "kill: ... and neither password is left"
  assert_eq "kill: ... and the installer's own file is SuiteCRM's again" "same" "$(docker exec "$N-app" sh -c '
    f=core/backend/Install/LegacyHandler/InstallHandler.php; cmp "/clouve/suitecrm/app/$f" "/var/www/html/$f" && echo same' 2>&1)"
}

echo "SuiteCRM's installer and its passwords: ${CASES[*]}"
for c in "${CASES[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge "${SUITECRM_TEST_JOBS:-2}" ]; do wait -n; done
  (s=$SECONDS; N="$SC_PREFIX$c"; declare -F "case_$c" > /dev/null || fail "$c: this test has no case_$c"
    "case_$c"; echo "  ($c took $((SECONDS - s)) s)"
    { docker unpause "$N-db"; docker rm -f -v "$N-app" "$N-db"; docker volume rm -f "$N-data"; rm -rf -- "${WORK:?}/$N"; } > /dev/null 2>&1) > "$WORK/$c.out" 2>&1 &
done
wait
bad=0
for c in "${CASES[@]}"; do
  cat "$WORK/$c.out"
  # A case that ends early has no last line.
  grep -q "^  ($c took " "$WORK/$c.out" || { echo "  FAIL $c: the case ended before its last line"; bad=1; }
  # And one that made no check at all has its last line too.
  grep -qF -- "$(pass "")" "$WORK/$c.out" || { echo "  FAIL $c: the case made no check that passed"; bad=1; }
  ! grep -q 'FAIL' "$WORK/$c.out" || bad=1
done
echo
if [ "$bad" = 0 ]; then echo "All checks passed."; else echo "Some checks failed."; exit 1; fi
