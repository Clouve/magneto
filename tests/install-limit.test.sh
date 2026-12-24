#!/bin/bash
# ============================================================================
# The set-up's limit in the Moodle, Gibbon, ownCloud and Odoo images (D503-381)
# ============================================================================
# While a first install or its redo runs, the stand-in's set-up page answers the health check, so before 5.0.3's
# limit a set-up that hung kept the page up for good: the pod stayed ready and nothing alerted. For each image, a thin
# image of it whose install step is a stub that sleeps (Moodle's, Gibbon's and Odoo's installer/install.sh; ownCloud's
# installer/30-install.sh, which its first install's step sources, a child of the start from 5.0.3) starts on a new site
# with CLOUVE_INSTALL_LIMIT_SECONDS=30. The test checks that:
#   - the set-up page answers while the stub sleeps;
#   - at the limit the start stops with one STOPPED line (WORDS 38), "[clouve-start] STOPPED <app>: ...", the form
#     D503-361's alert matches, no sooner than the limit after the container started and at most 20 s after the
#     limit from the stub's first line. The stub writes half a line with no newline before it sleeps, as a step
#     killed mid-line would leave, and the STOPPED line still starts a line of its own (D503-573);
#   - then the stopped page answers ("<App> needs Clouve support"), the stub's sleep is gone and never woke, the
#     clouve-ops sshd runs where the image has one, S keeps installing (no installed) and the note holds the line's
#     reason;
#   - the container stops when asked (docker stop sends the image's stop signal: SIGWINCH for Moodle and Gibbon),
#     ending on it with status 0, not at docker's kill, and its next start redoes the install (WORDS 36's line) and
#     stops at the limit again;
#   - each STOPPED line is on the container's stdout and not its stderr, stdout holds nothing but signal lines, and
#     only the signal writer holds it, after the limit's kill and after the restart (tests/lib/stdout-check.sh,
#     D503-570): the kill spares the writer. The stub's half line stays on stderr.
# And a set-up that finishes in time (D503-540, RV-APPS1 r9 m1): ownCloud's and Odoo's real images, whose first installs
# take about 35 s and 15 s (D503-641), start on a new site with CLOUVE_INSTALL_LIMIT_SECONDS=60. The app answers within
# the limit, and 30 s after the limit it still answers itself (no X-Clouve-Standin), the container runs the same start,
# no STOPPED line was written (stdout holds only signal lines, and only the writer holds it), and no process still runs
# the start's script: the start ended the limit's watchdog (gate_limit_end). Left running, the watchdog (a subshell of
# the start's script, so its command line is the script's) outlives the exec: it takes ownCloud down at the limit, and
# in Odoo, which logs SIGUSR1 and goes on, it ends every process Odoo starts (a PDF report's wkhtmltopdf among them)
# every 5 s for good. Moodle's and Gibbon's installs take minutes, so standin.test.sh's static part checks their calls.
#
# Usage: bash tests/install-limit.test.sh [--image <name>=<ref>]... [moodle|gibbon|owncloud|odoo|owncloud-finished|odoo-finished]...
#   <name> is moodle, gibbon, owncloud, odoo or their databases' moodle-mysql, gibbon-mysql, owncloud-mariadb and
#   odoo-postgres; each defaults to r0.clv.zone/e2eorg/<name>:latest. All six cases by default. Names start with
#   INSTALL_LIMIT_TEST_PREFIX (default ilt)-<pid>; everything the run makes is removed at its end. Every docker run
#   takes HOG_CPUSET's cores when it is set. Needs Docker. About 20 minutes.
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# docker_log_caught_up and stdout_streams: the signal lines on stdout alone (D503-570)
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"

E=r0.clv.zone/e2eorg
declare -A IMG=([moodle]=$E/moodle:latest [gibbon]=$E/gibbon:latest [owncloud]=$E/owncloud:latest [odoo]=$E/odoo:latest
  [moodle-mysql]=$E/moodle-mysql:latest [gibbon-mysql]=$E/gibbon-mysql:latest
  [owncloud-mariadb]=$E/owncloud-mariadb:latest [odoo-postgres]=$E/odoo-postgres:latest)
APPS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == *=?* && -n "${IMG[${2%%=*}]+x}" ]] || { echo "--image takes <name>=<ref>, with a name above" >&2; exit 2; }
      IMG[${2%%=*}]="${2#*=}"
      shift
      ;;
    moodle | gibbon | owncloud | odoo | owncloud-finished | odoo-finished) APPS+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Needs Docker/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#APPS[@]} -gt 0 ] || APPS=(moodle gibbon owncloud odoo owncloud-finished odoo-finished)

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

LIMIT=30
PREFIX="${INSTALL_LIMIT_TEST_PREFIX:-ilt}-$$"
WORK="$(mktemp -d)"
RUNS=()
# end_run RUN: removes one case's containers (with their anonymous volumes), network, volumes and stub image. Each case
# ends with it, so no case's volumes wait for the run's end (NOTE-56, D503-838); the trap runs it again for every case.
end_run() {
  docker rm -f -v "$1-app" "$1-db" > /dev/null 2>&1
  docker network rm "$1-net" > /dev/null 2>&1
  docker volume rm -f "$1-v1" "$1-v2" "$1-v3" "$1-db_data" > /dev/null 2>&1
  docker rmi -f "$1-stub" > /dev/null 2>&1
}
cleanup() {
  local r
  for r in "${RUNS[@]}"; do end_run "$r"; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT

declare -A TITLE=([moodle]=Moodle [gibbon]=Gibbon [owncloud]=ownCloud [odoo]=Odoo)
declare -A PORT=([moodle]=80 [gibbon]=80 [owncloud]=8080 [odoo]=8069)
declare -A TOP=([moodle]=/var/www/html [gibbon]=/var/www/html [owncloud]=/mnt/data [odoo]=/var/lib/odoo)
declare -A STUB_AT=([moodle]=/clouve/moodle/installer/install.sh [gibbon]=/clouve/gibbon/installer/install.sh
  [owncloud]=/clouve/app/installer/30-install.sh [odoo]=/clouve/odoo/installer/install.sh)
declare -A DB_OF=([moodle]=moodle-mysql [gibbon]=gibbon-mysql [owncloud]=owncloud-mariadb [odoo]=odoo-postgres)

# stub_image APP: the app's image with its install step a stub that says so and sleeps (an executable for Moodle,
# Gibbon and Odoo; for ownCloud the file its first install's step sources, so the sleep is that step's child)
stub_image() {
  local d="$WORK/$1"
  mkdir -p "$d"
  if [ "$1" = owncloud ]; then
    printf '%s\n' '# shellcheck shell=bash' 'echo "stub install: sleeping"' "printf 'stub install: half a line'" \
      'sleep 100000' 'echo "stub install: woke"' > "$d/stub.sh"
  else
    printf '%s\n' '#!/bin/bash' 'echo "stub install: sleeping"' "printf 'stub install: half a line'" 'sleep 100000' \
      'echo "stub install: woke"' > "$d/stub.sh"
  fi
  printf 'FROM %s\nCOPY --chmod=755 stub.sh %s\n' "${IMG[$1]}" "${STUB_AT[$1]}" > "$d/Dockerfile"
  docker buildx build --builder default --load --pull=false --network none -q -t "$RUN-stub" "$d" > /dev/null
}

# new_site APP: a network, new cluster disks and the database
new_site() {
  local app="$1" v n=0
  docker network create "$RUN-net" > /dev/null || return 1
  for v in v1 v2 v3 db_data; do nd_make_new_disk "$RUN-$v" "$RUN" "$v" || return 1; done
  case "$app" in
    moodle | gibbon)
      docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$RUN-db" --network "$RUN-net" \
        -e MYSQL_DATABASE="$app" -e MYSQL_USER="$app" -e MYSQL_PASSWORD="${app}_password" \
        -e MYSQL_ROOT_PASSWORD=root_password -v "$RUN-db_data:/var/lib/mysql" "${IMG[${DB_OF[$app]}]}" > /dev/null ;;
    owncloud)
      docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$RUN-db" --network "$RUN-net" \
        -e MYSQL_DATABASE=owncloud -e MYSQL_USER=owncloud -e MYSQL_PASSWORD=owncloud_password \
        -e MYSQL_ROOT_PASSWORD=root_password -v "$RUN-db_data:/var/lib/mysql" "${IMG[owncloud-mariadb]}" \
        --max-allowed-packet=128M > /dev/null ;;
    odoo)
      docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$RUN-db" --network "$RUN-net" \
        -e POSTGRES_DB=postgres -e POSTGRES_USER=odoo -e POSTGRES_PASSWORD=odoo_password \
        -v "$RUN-db_data:/var/lib/postgresql" "${IMG[odoo-postgres]}" > /dev/null || return 1
      until docker exec "$RUN-db" pg_isready -U odoo > /dev/null 2>&1; do
        n=$((n + 1)); ((n < 60)) || return 1; sleep 2
      done ;;
  esac
}

# start_app APP [IMAGE] [LIMIT]: an image (the stub by default) on the site's disks, with a limit (30 s by default)
start_app() {
  local env=() vols=() image="${2:-$RUN-stub}" limit="${3:-$LIMIT}"
  case "$1" in
    moodle)
      env=(-e DB_HOST="$RUN-db" -e DB_NAME=moodle -e DB_USER=moodle -e DB_PASSWORD=moodle_password
        -e MOODLE_URL=http://localhost -e MOODLE_SITE_NAME="Sample Moodle Site" -e MOODLE_EMAIL=admin@example.invalid
        -e MOODLE_USERNAME=admin -e MOODLE_PASSWORD=Sample-Admin-1 -e CLOUVE_OPS_PASSWORD=Sample-Ops-1)
      vols=(-v "$RUN-v1:/var/www/html" -v "$RUN-v2:/var/moodledata") ;;
    gibbon)
      env=(-e GIBBON_HOST=localhost -e DB_HOST="$RUN-db" -e DB_NAME=gibbon -e DB_USER=gibbon
        -e DB_PASSWORD=gibbon_password -e GIBBON_URL=http://localhost -e "GIBBON_TITLE=Mr."
        -e "GIBBON_SYSTEM_NAME=Sample School" -e "GIBBON_ORGANISATION_NAME=Sample School" -e GIBBON_FIRSTNAME=Sample
        -e GIBBON_LASTNAME=Admin -e GIBBON_EMAIL=admin@example.invalid -e GIBBON_USERNAME=sample_admin
        -e "GIBBON_PASSWORD=Sample-Admin-1!" -e GIBBON_AUTOINSTALL=1 -e DEMO_DATA=N -e CLOUVE_OPS_PASSWORD=Sample-Ops-1)
      vols=(-v "$RUN-v1:/var/www/html") ;;
    owncloud)
      env=(-e OWNCLOUD_DB_TYPE=mysql -e OWNCLOUD_DB_HOST="$RUN-db" -e OWNCLOUD_DB_NAME=owncloud
        -e OWNCLOUD_DB_USERNAME=owncloud -e OWNCLOUD_DB_PASSWORD=owncloud_password -e OWNCLOUD_DOMAIN=localhost:8080
        -e OWNCLOUD_TRUSTED_DOMAINS=localhost -e OWNCLOUD_ADMIN_USERNAME=admin -e OWNCLOUD_ADMIN_PASSWORD=Sample-Admin-1
        -e OWNCLOUD_MYSQL_UTF8MB4=true -e OWNCLOUD_REDIS_ENABLED=false)
      vols=(-v "$RUN-v1:/mnt/data") ;;
    odoo)
      env=(-e ODOO_DB_HOST="$RUN-db" -e ODOO_DB_USER=odoo -e ODOO_DB_PASSWORD=odoo_password
        -e ODOO_MASTER_PASSWORD=Sample-Master-1 -e ODOO_DB_NAME=odoo -e ODOO_ADMIN_EMAIL=admin@example.com
        -e ODOO_ADMIN_PASSWORD=Sample-Admin-1 -e ODOO_URL=http://localhost:8069 -e CLOUVE_OPS_PASSWORD=Sample-Ops-1)
      vols=(-v "$RUN-v1:/var/lib/odoo" -v "$RUN-v2:/mnt/extra-addons") ;;
  esac
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$RUN-app" --network "$RUN-net" \
    -e CLOUVE_INSTALL_LIMIT_SECONDS="$limit" "${env[@]}" "${vols[@]}" "$image" > /dev/null
}

# at LINE_ERE: the epoch second of the app's first log line that matches (Docker's timestamps), or nothing
at() {
  local t
  # docker logs: the time of a line that wait_for has seen
  t="$(grep -m1 -E "^[^ ]+ ($1)" < <(docker logs --timestamps "$RUN-app" 2>&1 | sed 's/\x1b\[[0-9;]*m//g') | cut -d' ' -f1)"
  [ -z "$t" ] || date -d "$t" +%s
}
# wait_for ERE SECONDS [COUNT]: until the log holds COUNT (default 1) lines that match; status 1 when the time runs out
wait_for() {
  local end=$((SECONDS + $2))
  while ((SECONDS < end)); do
    # docker logs: read again until the line is there
    (($(docker logs "$RUN-app" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -cE "$1") >= ${3:-1})) && return 0
    sleep 2
  done
  return 1
}
# page APP: the answer on the app's port: status, X-Clouve-Standin and the page's <h1>
page() {
  local a
  a="$(docker exec "$RUN-app" curl -si -m 30 "http://localhost:${PORT[$1]}/" 2> /dev/null | tr -d '\r')"
  printf '%s %s %s' "$(sed -n '1s/^HTTP\/1\.[01] \([0-9]*\).*/\1/p' <<< "$a")" \
    "$(sed -n 's/^X-Clouve-Standin: //p' <<< "$a")" "$(sed -n 's/.*<h1>\(.*\)<\/h1>.*/\1/p' <<< "$a" | head -n 1)"
}
# inside APP: what the stopped container holds: the stub's sleep, an sshd, S's files and the note's reason
inside() {
  # shellcheck disable=SC2016  # runs in the container
  docker exec "$RUN-app" bash -c '
    n=0 s=0
    for d in /proc/[0-9]*; do
      [ "${d#/proc/}" != "$$" ] || continue  # this script, whose text names both
      c="$(tr "\0" " " < "$d/cmdline" 2> /dev/null)"
      [ "$c" != "sleep 100000 " ] || n=$((n + 1))
      case "$(cat "$d/comm" 2> /dev/null)" in sshd*) s=1 ;; esac
    done
    echo "sleeps $n"
    echo "sshd $s"
    echo "s $(ls "$1/.clouve-state" | tr "\n" " ")"
    grep "^reason=" "$1/.clouve-state/needs-attention"' _ "${TOP[$1]}" 2>&1
}

# finished APP: the real image's first install, under a limit it finishes within (D503-540)
# 120 s: the real first installs took 13 to 38 s in 41 runs; the limit is the test's choice, not a product
# timeout under test, so it leaves room for a loaded machine (D503-888)
FINISHED_LIMIT=120
declare -A EP_DIR=([owncloud]=/clouve/app [odoo]=/clouve/odoo)
# script_runs APP: how many processes in the container run the start's script (a shell with it as its first argument,
# so not Odoo's tini, which names it later). The path goes in two pieces, so this check's own command line doesn't hold it.
script_runs() {
  # shellcheck disable=SC2016  # runs in the container
  docker exec "$RUN-app" sh -c 'n=0
    for d in /proc/[0-9]*; do
      [ "${d#/proc/}" != "$$" ] || continue
      set -- "$1" "$2" "$(tr "\0" " " < "$d/cmdline" 2> /dev/null)"
      case "$3" in *sh" $1$2 "* | *sh" $1$2") n=$((n + 1)) ;; esac
    done
    echo "$n"' _ "${EP_DIR[$1]}" /installer/entrypoint.sh 2>&1
}
finished() {
  local app="$1" t0 started end p served="" s
  echo "$app: ${IMG[$app]}, its real first install, a limit of $FINISHED_LIMIT s"
  if ! new_site "$app" || ! start_app "$app" "${IMG[$app]}" "$FINISHED_LIMIT"; then
    fail "$app: the site and the start"; return
  fi
  started="$(docker inspect -f '{{.State.StartedAt}}' "$RUN-app")"
  t0="$(date -d "$started" +%s)"
  end=$((t0 + FINISHED_LIMIT))
  while (($(date +%s) < end)); do
    p="$(page "$app")"
    if [[ "$p" =~ ^[23][0-9][0-9]\ \  ]]; then served=$(($(date +%s) - t0)); break; fi
    sleep 2
  done
  if [ -n "$served" ]; then pass "$app: the first install finishes and $app answers itself within the limit ($served s)"
  else
    fail "$app: the first install finishes and $app answers itself within the limit (the page: $(page "$app"))"
    docker logs --tail 6 "$RUN-app" 2>&1 | sed 's/^/    | /'
    return
  fi
  s=$((end + 30 - $(date +%s)))
  ((s <= 0)) || sleep "$s"
  p="$(page "$app")"
  assert_eq "$app: ... 30 s after the limit it still answers itself, with no X-Clouve-Standin" "yes" \
    "$([[ "$p" =~ ^[23][0-9][0-9]\ \  ]] && echo yes || echo "no: '$p'")"
  assert_eq "$app: ... the container still runs the same start" "true $started" \
    "$(docker inspect -f '{{.State.Running}} {{.State.StartedAt}}' "$RUN-app" 2>&1)"
  whole_log "$RUN-app"
  # docker logs: after whole_log's read
  assert_eq "$app: ... and no STOPPED line was written" "0" \
    "$(docker logs "$RUN-app" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -c '^\[clouve-start\] STOPPED ')"
  docker_log_caught_up "$RUN-app" "" 60 > /dev/null 2>&1 || true
  assert_eq "$app: ... stdout holds nothing but signal lines, and only the writer holds it (D503-570)" "0 0 0 ok" \
    "$(stdout_streams "$RUN-app" '^\[clouve-start\] STOPPED ')"
  assert_eq "$app: ... and no process still runs the start's script: the limit's watchdog ended with the set-up" "0" \
    "$(script_runs "$app")"
  docker rm -f -v "$RUN-app" "$RUN-db" > /dev/null 2>&1
}

RUN=
for app in "${APPS[@]}"; do
  [ -z "$RUN" ] || end_run "$RUN"
  RUN="$PREFIX-$app"
  RUNS+=("$RUN")
  case "$app" in *-finished) finished "${app%-finished}"; continue ;; esac
  T="${TITLE[$app]}"
  echo "$app: ${IMG[$app]}, its install step a stub that sleeps, a limit of $LIMIT s"
  if ! stub_image "$app" || ! new_site "$app" || ! start_app "$app"; then
    fail "$app: the stub image, the site and the start"; continue
  fi
  if ! wait_for '^stub install: sleeping' 600; then
    fail "$app: the start reaches the install step"; docker logs --tail 8 "$RUN-app" 2>&1 | sed 's/^/    | /'; continue
  fi
  t0="$(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$RUN-app")" +%s)"
  ts="$(at 'stub install: sleeping')"
  assert_eq "$app: while the stub sleeps, the set-up page answers" "200 $app $T is being set up" "$(page "$app")"
  if ! wait_for '^\[clouve-start\] STOPPED ' $((LIMIT + 60)); then
    fail "$app: the set-up stops at its limit"
    echo "       no STOPPED line $((LIMIT + 60)) s after the stub began; the page: $(page "$app")"
    continue
  fi
  tstop="$(at '\[clouve-start\] STOPPED ')"
  if ((tstop - t0 >= LIMIT && tstop - ts <= LIMIT + 20)); then
    pass "$app: the set-up stops at its limit ($((tstop - t0)) s after the start, $((tstop - ts)) s after the stub began)"
  else
    fail "$app: the set-up stops at its limit (at least $LIMIT s after the start, at most $((LIMIT + 20)) after the stub)"
    echo "       $((tstop - t0)) s after the start, $((tstop - ts)) s after the stub began"
  fi
  sleep 5
  whole_log "$RUN-app"
  # docker logs: after whole_log's read
  log="$(docker logs "$RUN-app" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')"
  words="$T's first install didn't finish within $LIMIT seconds, so it was stopped and nothing more was changed. The \
site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs $T \
again from the start."
  # docker logs: each stream alone, after whole_log's read above
  out="$(docker logs "$RUN-app" 2> /dev/null)"
  # docker logs: the same for stderr
  err="$(docker logs "$RUN-app" 2>&1 > /dev/null)"
  assert_eq "$app: ... with one STOPPED line (WORDS 38), the form D503-361's alert matches, on stdout (D503-570)" \
    "[clouve-start] STOPPED $app: $words" "$(grep '^\[clouve-start\] STOPPED ' <<< "$out")"
  assert_eq "$app: ... which starts a line of its own; the stub's half line stays on stderr (D503-573)" "1 0 0" \
    "$(grep -c 'stub install: half a line' <<< "$err") $(grep -c 'stub install: half a line' <<< "$out") $(grep -c '.\[clouve-start\] STOPPED ' <<< "$out")"
  assert_eq "$app: ... the line on stdout alone, nothing but signal lines there, and only the writer holds it: the \
limit's kill spared it (D503-570)" "1 0 0 ok" "$(stdout_streams "$RUN-app" '^\[clouve-start\] STOPPED ')"
  assert_eq "$app: ... then the stopped page answers" "200 $app $T needs Clouve support" "$(page "$app")"
  st="$(inside "$app")"
  sshd=1; [ "$app" != owncloud ] || sshd=0
  assert_eq "$app: ... the stub's sleep is gone and never woke; the clouve-ops sshd runs where the image has one" \
    "sleeps 0|sshd $sshd|woke 0" "$(grep -E '^(sleeps|sshd) ' <<< "$st" | tr '\n' '|')woke $(grep -c '^stub install: woke' <<< "$log")"
  assert_eq "$app: ... S keeps installing, and the note holds the line's reason" \
    "s installing needs-attention |reason=$words" "$(grep -E '^(s |reason=)' <<< "$st" | sed 's/^reason=/|reason=/' | tr -d '\n')"
  # A wait that ignored the image's stop signal would end only at docker's kill, 20 s later, with status 137, so the
  # status tells the two apart. How long docker stop takes says nothing here: at a load of 45 it took 34 s with
  # status 0 (F-20, as F-19 in install-gate-lib)
  docker stop -t 20 "$RUN-app" > /dev/null 2>&1
  assert_eq "$app: ... it stops when asked ($(docker image inspect -f '{{.Config.StopSignal}}' "$RUN-stub" | sed 's/^$/SIGTERM/')): it ends on that signal with status 0, not at docker's kill" \
    "0" "$(docker inspect -f '{{.State.ExitCode}}' "$RUN-app")"
  docker start "$RUN-app" > /dev/null
  if wait_for "^\[clouve-start\] $T's first install on this volume was cut off" 600 &&
    wait_for '^\[clouve-start\] STOPPED ' $((LIMIT + 120)) 2; then
    pass "$app: ... its next start redoes the install (WORDS 36) and stops at the limit again"
    docker_log_caught_up "$RUN-app" "" 60 > /dev/null 2>&1 || true
    assert_eq "$app: ... both STOPPED lines on stdout alone, and one writer, the restart's, holds it (D503-570)" "2 0 0 ok" \
      "$(stdout_streams "$RUN-app" '^\[clouve-start\] STOPPED ')"
  else
    fail "$app: ... its next start redoes the install (WORDS 36) and stops at the limit again"
    docker logs --tail 6 "$RUN-app" 2>&1 | sed 's/^/    | /'
  fi
  docker rm -f -v "$RUN-app" "$RUN-db" > /dev/null 2>&1
done
[ -z "$RUN" ] || end_run "$RUN"
# every case removed its own volumes as it ended (the trap would remove them only at the run's end)
assert_eq "the run leaves none of its volumes" "0" \
  "$(docker volume ls -q -f label=com.docker.compose.project | grep -c "^$PREFIX-" || :)"

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
