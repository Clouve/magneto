#!/bin/bash
# ============================================================================
# Nextcloud's set-up page through every start that takes time (release 5.0.6, D506-12)
# ============================================================================
# Nextcloud's health check says healthy on purpose while an install or an upgrade runs, so nothing kills one half way.
# The platform then reads port 80, and takes a launch or an upgrade as finished unless the stand-in's set-up page
# answers there (its header X-Clouve-Standin). So whenever the check can pass before Apache has the port, the page has
# to be on it: from the start's first seconds until Apache takes over. A plain restart shows no page.
#
# Every case runs real containers on new cluster disks, the app in its database's network namespace, with no network of
# its own. A sampler runs the image's health check and then reads /status.php, over and over through the whole start (more
# than once a second), and the checks read its lines: once the page is up, port 80 is never closed but in the one
# hand-over to Apache, which is short; the page goes only after the start's last step; and no sample has the health
# check passing on a closed port. The one exception is a start with a cut-off restore: its check passes all the way, on
# purpose, so also in the hand-over's moment. A slow step is made with occ (OCC, which the hooks run) sleeping at one
# command. Some starts get a copy of one of the image's own files with a wait in it (slow_files): the official entrypoint, which then
# holds the init lock for a while in a plain start, and the stand-in, whose page then comes or goes late.
#
# first     a first launch: the page answers before the database does, and the same page through the last steps (the
#           first-install settings, in the before-starting hook), which take long; then a plain restart, which never
#           shows the page, and whose check never passes on a closed port, though the official entrypoint holds the init
#           lock for 1.5 s; then a plain start that dies, with root's note plain-start there, and the same container
#           started again after a stop's note; then a start with a restore that was cut off. In these two the check
#           passes from the first second, and the page answers before the database does. Last, a plain start that stops at
#           the install gate, with the stopped page.
# upgrade   a site that --image nextcloud-old's image (5.0.5's) installed, started on a newer version (the image under
#           test with a higher version.php): the page answers before the database does, through the official
#           entrypoint's copy and occ upgrade and slow post-upgrade steps. A stop (kill) during those steps, and the start
#           after it, which has the same version and finishes them behind the page.
# redo      a first install killed half way: the next start redoes it, with the page up before the database answers.
# cut       a first launch whose page dies during the install gets it again before its last steps, and is killed during
#           them, with half of an app on the disk (D506-37). The same container starts again, with a page that needs 5 s,
#           and the hook waits for it. The next start finds Nextcloud installed and finishes the steps in the hook, behind
#           the page: the half app goes, and it is never switched on. A docker stop
#           during those steps ends the start with no Apache. The start after that finishes them, and with a page that
#           needs 5 s to come up, they wait for it. A docker stop at the hand-over ends the start too.
# failed    the before-starting hook fails: the container ends with status 1, the page went with it, and Apache never ran.
#           The same when occ names an app while the database is away, or one that is off or that the database doesn't
#           know, and when the hook's note for root holds no app id.
# app       an app that is on and that occ can't load (D506-89): with files missing, as an update leaves it that is cut off
#           inside its copy, with a class that PHP refuses, and with a class missing, which occ's error names without a
#           file of the app's. The start stops as at the install gate: one STOPPED line that
#           names the app, the note, the stopped page, sshd up, no cron, no restart, and nothing changed on the site. The
#           next start checks again: it stops the same way, or, with the app repaired or its folder moved away, Nextcloud
#           serves and the note is gone.
# command   another command than the image's (id): it runs, and nothing is left on port 80.
#
# Usage: bash tests/nextcloud-page.test.sh [--image <name>=<ref>]... [first|upgrade|redo|cut|failed|app|command]...
#   <name>: nextcloud, nextcloud-mariadb, and nextcloud-old, the image the upgraded site was installed by; the first two
#   default to r0.clv.zone/e2eorg/<name>:latest (./build.sh nextcloud), and nextcloud-old to nextcloud's.
#   Names start with ${NC_PAGE_TEST_PREFIX:-nc-page}-<pid>; the run removes everything it made. Needs Docker. The cases run
#   side by side: about 3 minutes for all. NC_PAGE_KEEP_LOGS=<folder> keeps each start's samples and log there.
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"

E=r0.clv.zone/e2eorg
declare -A IMG=([nextcloud]=$E/nextcloud:latest [nextcloud-mariadb]=$E/nextcloud-mariadb:latest [nextcloud-old]="")
ALL_CASES=(first upgrade redo cut failed app command)
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == *=?* && -n "${IMG[${2%%=*}]+x}" ]] || { echo "--image takes <name>=<ref>, with a name above" >&2; exit 2; }
      IMG[${2%%=*}]="${2#*=}"
      shift ;;
    first | upgrade | redo | cut | failed | app | command) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^side by side/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=("${ALL_CASES[@]}")
[ -n "${IMG[nextcloud-old]}" ] || IMG[nextcloud-old]="${IMG[nextcloud]}"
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

PREFIX="${NC_PAGE_TEST_PREFIX:-nc-page}-$$"
NEWER="$PREFIX-newer:test"
WORK="$(mktemp -d)" || exit 2
chmod 755 "$WORK"
cpus=()
[ -z "${HOG_CPUSET:-}" ] || cpus=(--cpuset-cpus="$HOG_CPUSET")
cleanup() {
  local c
  for c in "${ALL_CASES[@]}"; do
    docker rm -f "$PREFIX-$c-app" "$PREFIX-$c-db" > /dev/null 2>&1
    docker volume rm -f "$PREFIX-$c-v" "$PREFIX-$c-db_data" > /dev/null 2>&1
  done
  docker rmi -f "$NEWER" > /dev/null 2>&1
  if [ -n "${NC_PAGE_KEEP_LOGS:-}" ]; then mkdir -p "$NC_PAGE_KEEP_LOGS" && cp "$WORK"/*.samples "$WORK"/*.log "$NC_PAGE_KEEP_LOGS/" 2>/dev/null; fi
  rm -rf -- "$WORK"
}
trap cleanup EXIT
rand() { od -An -N10 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-$(rand)" ROOT_PW="root-$(rand)"

mkdir -m 755 "$WORK/kit"
# occ, with a wait or a failure at one command (T_AT, a part of its arguments; T_DO: sleep, fail, app, forged).
# /tmp/kit-env in the container, when it is there, sets the T_ variables anew: a container that starts again keeps the ones
# it was made with
cat > "$WORK/kit/occ" <<'SH'
#!/bin/sh
if [ -f /tmp/kit-env ]; then . /tmp/kit-env; fi
case "$*" in
  *"${T_AT:-no such command}"*)
    echo "KIT at $T_AT" >&2
    # what a visitor gets as the command begins: 1 for the stand-in's page
    curl -s -m 5 -o /dev/null -D - -H 'Host: localhost' http://127.0.0.1/ | grep -c '^X-Clouve-Standin:' > /tmp/kit-page
    : > /tmp/kit-at
    [ "${T_DO:-sleep}" != fail ] || exit 7
    # what www-data's own code could leave for root in place of an app id
    if [ "${T_DO:-sleep}" = forged ]; then echo 'x;touch /tmp/ran' > /run/clouve/tmp/broken-app; exit 7; fi
    sleep "${T_SLEEP:-20}"
    if [ "${T_DO:-sleep}" = app ]; then
      printf 'An unhandled exception has been thrown:\nError: x in /var/www/html/custom_apps/demo_app/lib/A.php:3\n'
      exit 1
    fi ;;
esac
exec php /var/www/html/occ "$@"
SH
# demo STATE, as www-data: the app demo_app in custom_apps/. good; half: its autoloader asks for a file that isn't there, as
# Calendar's does when an update was cut off inside its copy; refused: a class that PHP refuses; class: a class of its own
# that isn't there, as in Team folders after the same, so that occ's error names no file of the app's, only that class
cat > "$WORK/kit/demo" <<'SH'
#!/bin/sh
cd /var/www/html/custom_apps && mkdir -p demo_app/appinfo demo_app/lib/AppInfo demo_app/lib/Command demo_app/lib/Folder demo_app/composer demo_app/vendor || exit 1
cat > demo_app/appinfo/info.xml <<'XML'
<?xml version="1.0"?>
<info><id>demo_app</id><name>Demo</name><summary>s</summary><description>d</description><version>1.0.0</version>
<licence>agpl</licence><author>a</author><namespace>DemoApp</namespace><category>tools</category>
<dependencies><nextcloud min-version="30" max-version="99"/></dependencies>
<commands><command>OCA\DemoApp\Command\Show</command></commands></info>
XML
cat > demo_app/lib/Command/Show.php <<'PHP'
<?php
namespace OCA\DemoApp\Command;
class Show extends \Symfony\Component\Console\Command\Command {
  public function __construct(private \OCA\DemoApp\Folder\Manager $manager) { parent::__construct("demo:show"); }
}
PHP
printf '<?php\nnamespace OCA\\DemoApp\\Folder;\nclass Manager {}\n' > demo_app/lib/Folder/Manager.php
# (with an autoloader of its own there, Nextcloud doesn't look for the app's classes in lib/ by itself)
cat > demo_app/composer/autoload.php <<'PHP'
<?php
require __DIR__ . '/../vendor/autoload.php';
\OC::$composerAutoloader->addPsr4('OCA\\DemoApp\\', __DIR__ . '/../lib/', true);
PHP
echo '<?php' > demo_app/vendor/autoload.php
body='public function __construct() { parent::__construct("demo_app"); } public function register(IRegistrationContext $c): void {} public function boot(IBootContext $c): void {}'
case "$1" in half) rm -r demo_app/vendor ;; refused) body='' ;; class) rm demo_app/lib/Folder/Manager.php ;; esac
cat > demo_app/lib/AppInfo/Application.php <<PHP
<?php
namespace OCA\DemoApp\AppInfo;
use OCP\AppFramework\App;
use OCP\AppFramework\Bootstrap\{IBootstrap, IBootContext, IRegistrationContext};
class Application extends App implements IBootstrap { $body }
PHP
SH
# one sample: "<seconds since the epoch> <health check's status> <what port 80 answers>"
cat > "$WORK/kit/sample" <<'SH'
#!/bin/sh
# In the app's container, over and over until it ends: the image's health check, then port 80, as the platform reads them.
while :; do
  /bin/sh -c /clouve/nextcloud/installer/healthcheck.sh > /dev/null 2>&1
  h=$?
  t=$(date +%s.%N)
  a=$(curl -s -m 8 -D - -H 'Host: localhost' http://127.0.0.1/status.php 2>/dev/null)
  c=$?
  case "$c:$a" in
    7:*) p=closed ;;
    0:*X-Clouve-Standin:*"is being set up"*) p=setup ;;
    0:*X-Clouve-Standin:*"needs Clouve support"*) p=stopped ;;
    0:*'"installed":true'*) p=app ;;
    *) p=other-$c ;;
  esac
  echo "${t%??????} $h $p"
  sleep 0.2
done
SH
# slow_files: two of the image's files with a wait in them, for the starts that mount them (SLOW_LOCK, SLOW_PAGE).
#   entrypoint.sh  the official entrypoint holds the init lock for T_LOCK seconds before it compares the versions
#   standin.sh     the page comes up after T_PAGE seconds, and goes after T_GO seconds (/tmp/kit-go: the wait has begun)
slow_files() {
  docker run --rm --network none --entrypoint cat "${IMG[nextcloud]}" /entrypoint.sh |
    sed 's/^\( *\)installed_version="0\.0\.0\.0"$/\1sleep "${T_LOCK:-0}"\n&/' > "$WORK/kit/entrypoint.sh"
  docker run --rm --network none --entrypoint cat "${IMG[nextcloud]}" /clouve/standin/standin.sh > "$WORK/kit/standin.sh"
  cat >> "$WORK/kit/standin.sh" <<'SH'
eval "real_$(declare -f standin_start)"
eval "real_$(declare -f standin_stop)"
if [ -f /tmp/kit-env ]; then . /tmp/kit-env; fi
standin_start() { sleep "${T_PAGE:-0}"; real_standin_start "$@"; }
standin_stop() { if [ -n "${T_GO:-}" ]; then : > /tmp/kit-go; sleep "$T_GO"; fi; real_standin_stop "$@"; }
SH
  chmod 755 "$WORK/kit/entrypoint.sh" "$WORK/kit/standin.sh"
  [ "$(grep -c 'T_LOCK' "$WORK/kit/entrypoint.sh")" = 1 ] && bash -n "$WORK/kit/entrypoint.sh" && bash -n "$WORK/kit/standin.sh"
}
SLOW_LOCK=(-v "$WORK/kit/entrypoint.sh:/entrypoint.sh:ro")
SLOW_PAGE=(-v "$WORK/kit/standin.sh:/clouve/standin/standin.sh:ro")
chmod 755 "$WORK/kit/occ" "$WORK/kit/sample" "$WORK/kit/demo"
(umask 077
printf '%s\n' NEXTCLOUD_DB_HOST=127.0.0.1 NEXTCLOUD_DB_NAME=nextcloud NEXTCLOUD_DB_USER=nextcloud "NEXTCLOUD_DB_PASSWORD=$DB_PW" \
  NEXTCLOUD_URL=http://localhost NEXTCLOUD_ADMIN_USER=pageadmin NEXTCLOUD_ADMIN_EMAIL=admin@example.test \
  "NEXTCLOUD_ADMIN_PASSWORD=Aa1!-$(rand)" "CLOUVE_OPS_PASSWORD=ops-$(rand)" OCC=/kit/occ > "$WORK/app.env"
printf '%s\n' MYSQL_DATABASE=nextcloud MYSQL_USER=nextcloud "MYSQL_PASSWORD=$DB_PW" "MYSQL_ROOT_PASSWORD=$ROOT_PW" > "$WORK/db.env")

db_sql() { docker exec -e "MYSQL_PWD=$ROOT_PW" "$1-db" mariadb -uroot -N -B -e "$2" 2>/dev/null; }

# new_site SITE: new disks and the database, up
new_site() {
  local i
  nd_make_new_disk "$1-v" "$1" v && nd_make_new_disk "$1-db_data" "$1" db_data || return 1
  docker run -d "${cpus[@]}" --name "$1-db" --network none -v "$1-db_data:/var/lib/mysql" --env-file "$WORK/db.env" \
    "${IMG[nextcloud-mariadb]}" > /dev/null || return 1
  for ((i = 0; i < 90; i++)); do
    [ "$(db_sql "$1" "SELECT 1")" = 1 ] && return 0
    sleep 1
  done
  return 1
}

# start_app SITE NAME IMAGE [docker run options...]: a new container on the site's disk, sampled from its first moment
# into NAME.samples. SAMPLER is the sampler's PID.
start_app() {
  local s="$1" name="$2" img="$3"
  shift 3
  docker rm -f "$s-app" > /dev/null 2>&1
  docker run -d "${cpus[@]}" --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" -v "$WORK/kit:/kit:ro" \
    --env-file "$WORK/app.env" "$@" "$img" > /dev/null || return 1
  sample_app "$s" "$name"
}
sample_app() {
  docker exec "$1-app" /kit/sample > "$WORK/$2.samples" 2>/dev/null &
  SAMPLER=$!
}
# end_samples SITE NAME: the sampler's end, and the container's log next to the samples
end_samples() {
  kill "$SAMPLER" 2>/dev/null
  wait "$SAMPLER" 2>/dev/null
  whole_log "$1-app"
  printf '%s\n' "$DOCKER_LOG" > "$WORK/$2.log"
}

# wait_for NAME WHAT SECONDS: status 0 once a sample of NAME says WHAT (setup, app, stopped)
wait_for() {
  local end=$((SECONDS + $3))
  while ! grep -q " $2\$" "$WORK/$1.samples"; do
    ((SECONDS < end)) || return 1
    sleep 0.3
  done
}
# wait_kit SITE SECONDS [FILE]: status 0 once occ is at T_AT's command (its sleep runs), or once FILE is there
wait_kit() {
  local end=$((SECONDS + $2))
  until docker exec "$1-app" test -e "${3:-/tmp/kit-at}" 2>/dev/null; do
    ((SECONDS < end)) || return 1
    sleep 0.3
  done
}
# wait_tables SITE: until Nextcloud's own install is well under way in the database
wait_tables() {
  local i
  for ((i = 0; i < 600; i++)); do
    [ "$(db_sql "$1" "SELECT COUNT(*) >= 20 FROM information_schema.tables WHERE table_schema = 'nextcloud'")" = 1 ] && return 0
    sleep 0.2
  done
  return 1
}
wait_ended() {
  local end=$((SECONDS + $2))
  while [ "$(docker inspect -f '{{.State.Running}}' "$1-app" 2>/dev/null)" = true ]; do ((SECONDS < end)) || return 1; sleep 0.5; done
  docker inspect -f '{{.State.ExitCode}}' "$1-app"
}
page_pid() { docker exec "$1-app" cat /run/clouve-standin/pid 2>/dev/null; }
kit_page() { docker exec "$1-app" cat /tmp/kit-page 2>/dev/null; }
PLAIN=/run/clouve/plain-start
plain_note() { docker exec "$1-app" sh -c "if [ -e $PLAIN ]; then stat -c '%U:%G %a' $PLAIN; else echo none; fi" 2>/dev/null; }
# app_left SITE: what the disk and the database say of Calendar: its folder, the start's note, and whether it is on
app_left() {
  docker exec "$1-app" sh -c 'cd /var/www/html/custom_apps && for f in calendar .clouve-installing-calendar; do if [ -e "$f" ]; then echo "$f"; fi; done' | paste -sd ' '
  db_sql "$1" "SELECT configvalue FROM nextcloud.oc_appconfig WHERE appid = 'calendar' AND configkey = 'enabled'"
}
marker() { db_sql "$1" "SELECT configvalue FROM nextcloud.oc_appconfig WHERE appid = 'clouve' AND configkey = '$2'"; }

# look NAME: what the samples of a start say, on one line:
#   order     what port 80 answered, in order, each change once (closed,setup,closed,app)
#   healthy-closed  how many samples had the health check passing while port 80 was closed, once the page was up; in a
#             start that never showed it, all of them
#   early     how many had it passing on a closed port before the page was up
#   gap       the longest time between the last answer of the page and the next answer of anything, in seconds
look() {
  awk '{ if ($3 != last) order = order (order ? "," : "") $3
         if ($3 == "closed" && $2 == 0) { if (page) bad++; else early++ }
         if (page && last == "closed" && $3 != "closed" && $1 - open > gap) gap = $1 - open
         if ($3 != "closed") { open = $1; if ($3 == "setup") page = 1 }
         last = $3 }
       END { if (!page) bad += early
             printf "order=%s healthy-closed=%d early=%d gap=%.1f samples=%d\n", order, bad, early, gap, NR }' "$WORK/$1.samples"
}
field() { sed -n "s/.*$2=\([^ ]*\).*/\1/p" <<< "$1"; }

# page_checks NAME WHAT [always]: the page is up until the hand-over, then the app; no healthy sample on a closed port, or,
# with always (a cut-off restore), a check that passes in every sample
page_checks() {
  local l order
  l="$(look "$1")"
  order="$(field "$l" order)"
  echo "       $2: $l"
  # the first samples may come before the page, and the hand-over's gap may fall between two samples
  if [[ "$order" =~ ^(closed,)?setup(,closed)?,app$ ]]; then pass "$2: the set-up page answers until Apache does, and port 80 is closed at most once after it, at the hand-over"
  else fail "$2: the set-up page answers until Apache does, and port 80 is closed at most once after it, at the hand-over ($order)"; fi
  if [ "${3:-}" = always ]; then
    assert_eq "$2: the health check passes all the way (a restart can't help)" 0 "$(awk '$2 != 0' "$WORK/$1.samples" | grep -c .)"
  else
    assert_eq "$2: the health check never passes on a closed port once the page is up" 0 "$(field "$l" healthy-closed)"
  fi
  if awk -v g="$(field "$l" gap)" 'BEGIN { exit !(g < 5) }'; then pass "$2: the hand-over is short (under 5 s)"; else fail "$2: the hand-over is short ($(field "$l" gap) s)"; fi
}

# asked_checks NAME WHAT: for a start that shows the page only when the hook asks for it: root answered, and the check
# didn't pass on a closed port before the page came either
asked_checks() {
  assert_eq "$2: the hook asked for the page, and it came (no warning in the log)" 0 "$(grep -c 'the set-up page was asked for and did not come' "$WORK/$1.log")"
  assert_eq "$2: the health check never passes on a closed port before the page is up" 0 "$(field "$(look "$1")" early)"
}

# page_before_db SITE NAME WHAT: with the database paused since before the start, the page answers; then the database goes on
page_before_db() {
  if wait_for "$2" setup 20; then pass "$3: the page answers before the database does"; else fail "$3: the page answers before the database does ($(look "$2"))"; fi
  docker unpause "$1-db" > /dev/null
}

case_first() {
  local s="$PREFIX-first" l
  new_site "$s" || { fail "first: the site's disks and database"; return; }
  docker pause "$s-db" > /dev/null
  start_app "$s" first "${IMG[nextcloud]}" -e "T_AT=app:install calendar" -e T_SLEEP=25
  page_before_db "$s" first "first launch"
  l="$(page_pid "$s")"
  if wait_kit "$s" 300; then pass "first launch: its last steps run (occ app:install waits)"; else fail "first launch: its last steps run"; fi
  assert_eq "first launch: one page from the first moment to the last steps, never started again" "stand-in ${l:-none}" "stand-in $(page_pid "$s")"
  wait_for first app 300 || fail "first launch: Nextcloud serves"
  end_samples "$s" first
  page_checks first "first launch"
  assert_eq "first launch: the page went only after the last step (clouve first_install_done is set)" 1 "$(marker "$s" first_install_done | grep -c .)"

  start_app "$s" restart "${IMG[nextcloud]}" "${SLOW_LOCK[@]}" -e T_LOCK=1.5
  wait_for restart app 120 || fail "plain restart: Nextcloud serves"
  assert_eq "plain restart: root's note plain-start is gone once Nextcloud serves" none "$(plain_note "$s")"
  end_samples "$s" restart
  l="$(look restart)"
  echo "       plain restart: $l"
  if [[ "$(field "$l" order)" =~ ^(closed,)?app$ ]]; then pass "plain restart: no page, only Nextcloud"; else fail "plain restart: no page, only Nextcloud ($l)"; fi

  assert_eq "plain restart: the health check never passes on a closed port, though the init lock is held for 1.5 s" 0 "$(field "$l" healthy-closed)"

  # a plain start that dies before Nextcloud serves leaves its note in the container, and the same container starts again
  docker pause "$s-db" > /dev/null
  start_app "$s" died "${IMG[nextcloud]}"
  if wait_kit "$s" 30 "$PLAIN"; then pass "a plain start: its note is there while Apache isn't"; else fail "a plain start: its note is there while Apache isn't"; fi
  docker exec -u www-data "$s-app" rm -f "$PLAIN" 2>/dev/null
  assert_eq "a plain start: www-data can't remove the note" "root:root 644" "$(plain_note "$s")"
  docker kill "$s-app" > /dev/null 2>&1
  docker wait "$s-app" > /dev/null 2>&1
  end_samples "$s" died
  docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" -c 'umask 077; echo reason=x > /v/_oc_upgrade/needs-attention'
  docker start "$s-app" > /dev/null
  sample_app "$s" note
  page_before_db "$s" note "a start after a stop"
  assert_eq "a start after a stop: the note plain-start of the start that died is gone" none "$(plain_note "$s")"
  wait_for note app 120 || fail "a start after a stop: Nextcloud serves"
  end_samples "$s" note
  page_checks note "a start after a stop"

  docker rm -f "$s-app" > /dev/null 2>&1
  docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" -c 'umask 077; mkdir -p /v/data/clouve-backups && chown root:root /v/data/clouve-backups && echo b > /v/data/clouve-backups/RESTORE-IN-PROGRESS'
  docker pause "$s-db" > /dev/null
  start_app "$s" restore "${IMG[nextcloud]}"
  page_before_db "$s" restore "a cut-off restore"
  wait_for restore app 120 || fail "a cut-off restore: Nextcloud serves"
  end_samples "$s" restore
  page_checks restore "a cut-off restore" always

  # a volume that holds a site's files and no config.php or record: a plain start that stops at the install gate
  docker rm -f "$s-app" > /dev/null 2>&1
  docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" -c 'cd /v && rm -rf _oc_upgrade data/clouve-backups config/config.php'
  start_app "$s" gate "${IMG[nextcloud]}"
  if wait_for gate stopped 60; then pass "a plain start that stops at the gate: the stopped page answers"; else fail "a plain start that stops at the gate: the stopped page answers ($(look gate))"; fi
  assert_eq "a plain start that stops at the gate: its note plain-start is gone" none "$(plain_note "$s")"
  end_samples "$s" gate
}

case_upgrade() {
  local s="$PREFIX-upgrade" newer
  mkdir -p "$WORK/newer"
  # shellcheck disable=SC2016  # version.php's own variables
  printf 'FROM %s\nRUN %s\n' "${IMG[nextcloud]}" \
    'f=/usr/src/nextcloud/version.php; sed -i -E "s/^\\\$OC_Version = .*/\\\$OC_Version = [35, 0, 9, 1];/; s/^\\\$OC_VersionString = .*/\\\$OC_VersionString = '"'35.0.9'"';/" $f && [ "$(php -r "require \"$f\"; echo implode(\".\", \$OC_Version), \" \", \$OC_VersionString;")" = "35.0.9.1 35.0.9" ]' > "$WORK/newer/Dockerfile"
  docker build -q --pull=false --network none -t "$NEWER" "$WORK/newer" > "$WORK/newer.log" 2>&1 || { fail "upgrade: the newer image: $(tail -n 3 "$WORK/newer.log")"; return; }
  new_site "$s" || { fail "upgrade: the site's disks and database"; return; }
  start_app "$s" old "${IMG[nextcloud-old]}"
  wait_for old app 400 || fail "upgrade: the old image installs and serves"
  end_samples "$s" old
  docker rm -f "$s-app" > /dev/null 2>&1

  docker pause "$s-db" > /dev/null
  start_app "$s" upgrade "$NEWER" -e "T_AT=db:add-missing-indices" -e T_SLEEP=20
  page_before_db "$s" upgrade upgrade
  if wait_kit "$s" 300; then pass "upgrade: its post-upgrade steps run (occ db:add-missing-indices waits)"; else fail "upgrade: its post-upgrade steps run"; fi
  wait_for upgrade app 300 || fail "upgrade: Nextcloud serves"
  end_samples "$s" upgrade
  page_checks upgrade upgrade
  assert_eq "upgrade: the page went only after the post-upgrade steps (their marker has the new version)" 35.0.9.1 "$(marker "$s" post_upgrade_done)"

  # cut off during those steps: their marker is gone, and the volume has this image's version already
  db_sql "$s" "DELETE FROM nextcloud.oc_appconfig WHERE appid = 'clouve' AND configkey = 'post_upgrade_done'"
  start_app "$s" upgrade-cut "$NEWER" -e "T_AT=db:add-missing-indices" -e T_SLEEP=100
  if wait_kit "$s" 120; then pass "upgrade cut off: the steps run again at the next start"; else fail "upgrade cut off: the steps run again at the next start"; fi
  docker kill "$s-app" > /dev/null 2>&1
  docker wait "$s-app" > /dev/null 2>&1
  end_samples "$s" upgrade-cut
  start_app "$s" upgrade-after "$NEWER" -e "T_AT=db:add-missing-indices" -e T_SLEEP=10
  wait_for upgrade-after app 200 || fail "after a cut-off upgrade: Nextcloud serves"
  end_samples "$s" upgrade-after
  page_checks upgrade-after "after a cut-off upgrade"
  asked_checks upgrade-after "after a cut-off upgrade"
  newer="$(marker "$s" post_upgrade_done)"
  assert_eq "after a cut-off upgrade: the steps are done" 35.0.9.1 "$newer"

  # an upgrade cut off in occ upgrade itself: config.php has the old version, and the volume the new code
  docker exec -u www-data "$s-app" sed -i "s/'version' => '35.0.9.1'/'version' => '35.0.2.2'/" /var/www/html/config/config.php
  start_app "$s" upgrade-half "$NEWER" -e "T_AT=upgrade --no-interaction" -e T_SLEEP=10
  wait_for upgrade-half app 200 || fail "an upgrade the hook finishes: Nextcloud serves"
  end_samples "$s" upgrade-half
  page_checks upgrade-half "an upgrade the hook finishes"
  asked_checks upgrade-half "an upgrade the hook finishes"
}

case_redo() {
  local s="$PREFIX-redo"
  new_site "$s" || { fail "redo: the site's disks and database"; return; }
  start_app "$s" redo-cut "${IMG[nextcloud]}"
  wait_tables "$s"
  docker kill "$s-app" > /dev/null 2>&1
  docker wait "$s-app" > /dev/null 2>&1
  end_samples "$s" redo-cut
  docker pause "$s-db" > /dev/null
  start_app "$s" redo "${IMG[nextcloud]}" -e "T_AT=app:install calendar" -e T_SLEEP=10
  page_before_db "$s" redo redo
  wait_for redo app 400 || fail "redo: Nextcloud serves"
  end_samples "$s" redo
  if grep -qF "so it is done again from the start" "$WORK/redo.log"; then pass "redo: the cut-off install is done again"; else fail "redo: the cut-off install is done again"; fi
  page_checks redo redo
}

case_cut() {
  local s="$PREFIX-cut" t rc
  new_site "$s" || { fail "cut: the site's disks and database"; return; }
  start_app "$s" cut-1 "${IMG[nextcloud]}" "${SLOW_PAGE[@]}" -e "T_AT=app:install calendar" -e T_SLEEP=200
  wait_tables "$s" || fail "cut: the install runs"
  docker exec "$s-app" kill -9 "$(page_pid "$s")"
  wait_kit "$s" 300 || fail "cut: the last steps run"
  assert_eq "a page that died during the install is back before the last steps" 1 "$(kit_page "$s")"
  # Half of Calendar, as an app:install that is cut off in its copy leaves it: enough for Nextcloud to take it for an app
  # (D506-37). The network is off here, so no start can fetch the whole one.
  docker exec -i -u www-data "$s-app" sh -c 'cd /var/www/html/custom_apps && mkdir -p calendar/appinfo && cat > calendar/appinfo/info.xml' <<'XML'
<?xml version="1.0"?>
<info><id>calendar</id><name>Calendar</name><summary>half</summary><description>half</description><version>1.0.0</version>
<licence>agpl</licence><author>test</author><namespace>Calendar</namespace><category>office</category><bugs>https://example.test</bugs>
<dependencies><nextcloud min-version="30" max-version="40"/></dependencies></info>
XML
  # the same container starts again, so root's answer of this start is still in /run
  docker exec -u 0 "$s-app" sh -c 'printf "%s\n" "T_PAGE=5" "T_AT=user:setting" "T_SLEEP=200" > /tmp/kit-env; rm -f /tmp/kit-at /tmp/kit-page'
  docker kill "$s-app" > /dev/null 2>&1
  docker wait "$s-app" > /dev/null 2>&1
  end_samples "$s" cut-1
  assert_eq "cut: killed in the last steps, before their marker" "" "$(marker "$s" first_install_done)"

  docker start "$s-app" > /dev/null
  wait_kit "$s" 120 || fail "cut: the same container starts again"
  assert_eq "the same container starts again: the hook waits for this start's page, whatever answer the last one left" 1 "$(kit_page "$s")"
  assert_eq "the same container starts again: the half app and its note are still there" "calendar .clouve-installing-calendar" "$(app_left "$s" | paste -sd ' ' | sed 's/ $//')"
  docker kill "$s-app" > /dev/null 2>&1

  start_app "$s" cut-2 "${IMG[nextcloud]}" -e "T_AT=app:install calendar" -e T_SLEEP=6
  if wait_kit "$s" 120; then pass "cut: the next start runs them again"; else fail "cut: the next start runs them again"; fi
  t=$SECONDS
  docker stop -t 90 "$s-app" > /dev/null 2>&1
  rc="$(docker inspect -f '{{.State.ExitCode}}' "$s-app")"
  end_samples "$s" cut-2
  if ((SECONDS - t < 80)) && [ "$rc" = 0 ] && ! grep -q ' app$' "$WORK/cut-2.samples"; then
    pass "a stop during the last steps: they end, and the start ends with status 0 and no Apache ($((SECONDS - t)) s)"
  else fail "a stop during the last steps: they end, and the start ends with status 0 and no Apache (status $rc, $((SECONDS - t)) s)"; fi
  assert_eq "half an app from a cut-off install: the next start says that it goes" 1 \
    "$(grep -c 'occ app:install calendar did not end, so the part of calendar in custom_apps is removed' "$WORK/cut-2.log")"
  db_sql "$s" "DELETE FROM nextcloud.oc_appconfig WHERE appid = 'clouve' AND configkey = 'first_install_done'"

  # the page needs 5 s to come up here, and the hook's first command under the lock is user:setting
  start_app "$s" cut-3 "${IMG[nextcloud]}" "${SLOW_PAGE[@]}" -e T_PAGE=5 -e "T_AT=user:setting" -e T_SLEEP=15
  if wait_kit "$s" 120; then pass "after a cut-off first launch: the steps run again"; else fail "after a cut-off first launch: the steps run again"; fi
  assert_eq "after a cut-off first launch: the hook's work waits until the page answers" 1 "$(kit_page "$s")"
  wait_for cut-3 app 200 || fail "after a cut-off first launch: Nextcloud serves"
  end_samples "$s" cut-3
  page_checks cut-3 "after a cut-off first launch"
  asked_checks cut-3 "after a cut-off first launch"
  assert_eq "after a cut-off first launch: the page went only after the last step" 1 "$(marker "$s" first_install_done | grep -c .)"
  assert_eq "half an app from a cut-off install: its folder and the note have gone, and it was never on" "" "$(app_left "$s" | tr -d '\n')"

  # a stop while the stand-in lets go of the port, which takes 6 s here
  start_app "$s" cut-4 "${IMG[nextcloud]}" "${SLOW_PAGE[@]}" -e T_GO=6
  wait_kit "$s" 120 /tmp/kit-go || fail "a stop at the hand-over: the hand-over begins"
  docker stop -t 30 "$s-app" > /dev/null 2>&1
  rc="$(docker inspect -f '{{.State.ExitCode}}' "$s-app")"
  end_samples "$s" cut-4
  assert_eq "a stop at the hand-over: the start ends with status 0 and no Apache" "0 0" "$rc $(grep -c ' app$' "$WORK/cut-4.samples")"
}

case_failed() {
  local s="$PREFIX-failed" rc l
  new_site "$s" || { fail "failed: the site's disks and database"; return; }
  start_app "$s" failed "${IMG[nextcloud]}" -e "T_AT=status --output=json" -e T_DO=fail
  rc="$(wait_ended "$s" 300)"
  end_samples "$s" failed
  assert_eq "a failure in the last steps: the container ends with status 1" 1 "$rc"
  assert_eq "a failure in the last steps: Apache never answered" 0 "$(grep -c ' app$' "$WORK/failed.samples")"
  if grep -q 'occ does not report the status, so Nextcloud is not started' "$WORK/failed.log"; then pass "a failure in the last steps: the log says why"; else fail "a failure in the last steps: the log says why"; fi

  # occ names an app, but by then the database is away: the app needn't be the cause, and the next start looks again
  db_sql "$s" "INSERT INTO nextcloud.oc_appconfig (appid, configkey, configvalue) VALUES ('demo_app', 'enabled', 'yes')"
  assert_eq "an app's error and no database: the app is on" yes "$(on_or_off "$s")"
  start_app "$s" nodb "${IMG[nextcloud]}" -e "T_AT=status --output=json" -e T_DO=app -e T_SLEEP=5
  if wait_kit "$s" 300; then docker pause "$s-db" > /dev/null; else fail "an app's error and no database: occ is at its status"; fi
  rc="$(wait_ended "$s" 120)"
  docker unpause "$s-db" > /dev/null
  end_samples "$s" nodb
  assert_eq "an app's error and no database: the container ends with status 1, and no line says STOPPED" "1 0" "$rc $(grep -c 'STOPPED' "$WORK/nodb.log")"
  # the same container again, with the hook's note for root still in its /run, and a failure that names no app
  echo T_DO=fail > "$WORK/kit-env"
  docker cp -q "$WORK/kit-env" "$s-app:/tmp/kit-env"
  docker start "$s-app" > /dev/null
  sample_app "$s" stale
  rc="$(wait_ended "$s" 120)"
  end_samples "$s" stale
  assert_eq "an app id that an earlier start of the container left: it doesn't count, and no line says STOPPED" "1 0" "$rc $(grep -c 'STOPPED' "$WORK/stale.log")"
  # the database answers, and the app that occ names is off, or the database doesn't know it: it can't be the cause
  for l in off unknown; do
    if [ "$l" = off ]; then db_sql "$s" "UPDATE nextcloud.oc_appconfig SET configvalue = 'no' WHERE appid = 'demo_app' AND configkey = 'enabled'"
    else db_sql "$s" "DELETE FROM nextcloud.oc_appconfig WHERE appid = 'demo_app'"; fi
    start_app "$s" "app-$l" "${IMG[nextcloud]}" -e "T_AT=status --output=json" -e T_DO=app -e T_SLEEP=0
    rc="$(wait_ended "$s" 300)"
    end_samples "$s" "app-$l"
    assert_eq "an error that names an app that is $l: the container ends with status 1, and no line says STOPPED" "1 0 1" \
      "$rc $(grep -c 'STOPPED' "$WORK/app-$l.log") $(grep -c 'occ said: An unhandled exception.*custom_apps/demo_app/' "$WORK/app-$l.log")"
  done
  start_app "$s" forged "${IMG[nextcloud]}" -e "T_AT=status --output=json" -e T_DO=forged
  rc="$(wait_ended "$s" 300)"
  end_samples "$s" forged
  assert_eq "a note for root that holds no app id: the container ends with status 1, no line says STOPPED, and nothing of it was run" "1 0 0" \
    "$rc $(grep -c 'STOPPED' "$WORK/forged.log") $(docker diff "$s-app" | grep -c '/tmp/ran')"
}

# untouched SITE: what a start that stops must leave as it is: the apps' files, and the whole database
untouched() {
  docker run --rm --network none -v "$1-v:/v:ro" --entrypoint sh "${IMG[nextcloud]}" -c 'cd /v/custom_apps && find . -type f -exec md5sum {} + | sort | md5sum'
  docker exec -e "MYSQL_PWD=$ROOT_PW" "$1-db" mariadb-dump -uroot --skip-dump-date --skip-extended-insert nextcloud 2>/dev/null | md5sum
}
note() { docker exec "$1-app" cat /var/www/html/_oc_upgrade/needs-attention 2>/dev/null; }
# runs SITE NAME: how many processes of the container have NAME for their program
runs() { docker exec "$1-app" sh -c 'grep -lx "$1" /proc/[0-9]*/comm 2>/dev/null | grep -c .' _ "$2"; }
# cron_runs SITE: how many crond or start-cron.sh it has. The stand-in is a busybox too, so its name alone doesn't tell
cron_runs() { docker exec "$1-app" sh -c 'for p in /proc/[0-9]*/cmdline; do { tr "\0" " " < "$p"; } 2>/dev/null; echo; done | grep -cE "^busybox crond |^/bin/bash [^ ]*/start-cron\.sh "'; }
on_or_off() { db_sql "$1" "SELECT configvalue FROM nextcloud.oc_appconfig WHERE appid = 'demo_app' AND configkey = 'enabled'"; }
# again SITE NAME: ends the stopped start's wait as the AI Assistant does it. The container starts again by itself, as on a
# cluster, and is sampled from its first moment into NAME.samples
again() {
  local n i
  n="$(docker inspect -f '{{.RestartCount}}' "$1-app")"
  docker exec "$1-app" kill -TERM 1
  for ((i = 0; i < 100; i++)); do
    [ "$(docker inspect -f '{{.RestartCount}} {{.State.Running}} {{.State.Restarting}}' "$1-app")" != "$((n + 1)) true false" ] || break
    sleep 0.2
  done
  kill "$SAMPLER" 2>/dev/null
  wait "$SAMPLER" 2>/dev/null
  sample_app "$1" "$2"
}
# stops SITE NAME WHAT RESTARTS: the start that is under way stops at demo_app
stops() {
  local l after
  if wait_for "$2" stopped 120; then pass "$3: the stopped page answers"; else fail "$3: the stopped page answers ($(look "$2"))"; return 1; fi
  after="$(wc -l < "$WORK/$2.samples")"
  sleep 12
  l="$(tail -n "+$((after + 2))" "$WORK/$2.samples" | awk '{ n++; if ($2 != 0 || $3 != "stopped") bad++ } END { printf "%s %d", (n > 15 ? "many" : n), bad }')"
  assert_eq "$3: from then on the page stays, and the health check passes" "many 0" "$l"
  assert_eq "$3: the container didn't start again" "true $4" "$(docker inspect -f '{{.State.Running}} {{.RestartCount}}' "$1-app")"
  assert_eq "$3: sshd runs, and neither cron nor Apache" "sshd yes, cron 0, Apache 0" \
    "sshd $([ "$(runs "$1" sshd)" -gt 0 ] && echo yes || echo no), cron $(cron_runs "$1"), Apache $(runs "$1" apache2)"
}

APP_LINE='[clouve-start] STOPPED nextcloud: the app demo_app keeps Nextcloud from starting'
case_app() {
  local s="$PREFIX-app" before since l
  new_site "$s" || { fail "app: the site's disks and database"; return; }
  start_app "$s" app-0 "${IMG[nextcloud]}"
  wait_for app-0 app 300 || { fail "app: Nextcloud serves"; end_samples "$s" app-0; return; }
  if docker exec -u www-data "$s-app" /kit/demo good && docker exec -u www-data "$s-app" php /var/www/html/occ app:enable demo_app > /dev/null 2>&1; then :; else fail "app: demo_app is on"; fi
  assert_eq "app: demo_app is on" yes "$(on_or_off "$s")"
  end_samples "$s" app-0

  start_app "$s" app-good "${IMG[nextcloud]}" --restart always
  if wait_for app-good app 120; then pass "an app that is whole: Nextcloud serves"; else fail "an app that is whole: Nextcloud serves"; fi
  assert_eq "an app that is whole: no note" "" "$(note "$s")"
  end_samples "$s" app-good
  assert_eq "an app that is whole: no line says STOPPED" 0 "$(grep -c 'STOPPED' "$WORK/app-good.log")"

  docker exec -u www-data "$s-app" /kit/demo half
  docker rm -f "$s-app" > /dev/null 2>&1
  before="$(untouched "$s")"
  start_app "$s" app-half "${IMG[nextcloud]}" --restart always
  if stops "$s" app-half "an app with files missing" 0; then
    assert_eq "an app with files missing: nothing changed in the apps' files or the database" "$before" "$(untouched "$s")"
    assert_eq "an app with files missing: the note, with the app and kind=app" "$APP_LINE reason since from to kind last_good app root:root 600" \
      "$(note "$s" | sed -n 's/^reason=/[clouve-start] STOPPED nextcloud: /p' | grep -oF "$APP_LINE") $(note "$s" | cut -d= -f1 | paste -sd ' ') $(note "$s" | sed -n 's/^kind=//p') $(docker exec "$s-app" stat -c '%U:%G %a' /var/www/html/_oc_upgrade/needs-attention)"
    since="$(note "$s" | sed -n 's/^since=//p')"
    again "$s" app-half-2
    stops "$s" app-half-2 "the next start, with nothing repaired" 1
    assert_eq "the next start, with nothing repaired: the note keeps the time of the first stop" "$since" "$(note "$s" | sed -n 's/^since=//p')"
    docker exec -u www-data "$s-app" /kit/demo good
    again "$s" app-repaired
  fi
  if wait_for app-repaired app 120 2> /dev/null; then pass "the app is repaired: Nextcloud serves after the next start"; else fail "the app is repaired: Nextcloud serves after the next start"; fi
  assert_eq "the app is repaired: the note is gone, and the app is still on" " yes" "$(note "$s") $(on_or_off "$s")"
  assert_eq "the app is repaired: cron runs again" 1 "$(cron_runs "$s")"
  end_samples "$s" app-repaired
  assert_eq "an app with files missing: one STOPPED line for each of the two starts, each with the app" "2 2" \
    "$(grep -cF 'STOPPED' "$WORK/app-repaired.log") $(grep -cF "$APP_LINE" "$WORK/app-repaired.log")"

  docker exec -u www-data "$s-app" /kit/demo refused
  start_app "$s" app-refused "${IMG[nextcloud]}" --restart always
  if stops "$s" app-refused "a class that PHP refuses" 0; then
    l="$(note "$s")"
    if [[ "$l" == *"$(sed 's/^.*nextcloud: //' <<< "$APP_LINE")"* ]]; then pass "a class that PHP refuses: the note names the app"; else fail "a class that PHP refuses: the note names the app ($l)"; fi
    docker exec -u www-data "$s-app" mv /var/www/html/custom_apps/demo_app /var/www/html/custom_apps/.demo_app.moved-aside
    again "$s" app-moved
  fi
  if wait_for app-moved app 120 2> /dev/null; then pass "its folder is moved away: Nextcloud serves after the next start"; else fail "its folder is moved away: Nextcloud serves after the next start"; fi
  assert_eq "its folder is moved away: the note is gone" "" "$(note "$s")"
  end_samples "$s" app-moved

  # a new copy beside the one that was moved away, and it was cut off too
  docker exec -u www-data "$s-app" /kit/demo class
  start_app "$s" app-class "${IMG[nextcloud]}" --restart always
  if stops "$s" app-class "a class of the app's is missing" 0; then
    l="$(note "$s")"
    if [[ "$l" == *"$(sed 's/^.*nextcloud: //' <<< "$APP_LINE")"* ]]; then pass "a class of the app's is missing: the note names the app"; else fail "a class of the app's is missing: the note names the app ($l)"; fi
  fi
  end_samples "$s" app-class
  assert_eq "a class of the app's is missing: occ's error names only the class" "1 0" \
    "$(grep -c 'occ said: .*Could not resolve OCA.DemoApp.Folder.Manager!' "$WORK/app-class.log") $(grep 'occ said: ' "$WORK/app-class.log" | grep -c 'custom_apps/')"
}

case_command() {
  local s="$PREFIX-command" rc
  new_site "$s" || { fail "command: the site's disks and database"; return; }
  docker run -d "${cpus[@]}" --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" -v "$WORK/kit:/kit:ro" \
    --env-file "$WORK/app.env" "${IMG[nextcloud]}" sh -c 'echo "port 80: $(curl -s -m 5 -o /dev/null -w %{http_code} http://127.0.0.1/)"; id -u' > /dev/null
  rc="$(wait_ended "$s" 300)"
  whole_log "$s-app"
  printf '%s\n' "$DOCKER_LOG" > "$WORK/command.log"
  assert_eq "another command: it runs after the install, as root, with nothing on port 80" "0 port 80: 000" \
    "$rc $(grep -o 'port 80: [0-9]*' "$WORK/command.log")"
}

slow_files || { echo "the image's /entrypoint.sh or standin.sh isn't as this test expects" >&2; exit 2; }
echo "Nextcloud's set-up page: ${IMG[nextcloud]} (upgraded from ${IMG[nextcloud-old]})"
pids=()
for c in "${CASES[@]}"; do
  ( trap - EXIT; exec > "$WORK/$c.out" 2>&1
    declare -F "case_$c" > /dev/null || fail "$c: this test has no case_$c"
    "case_$c"; exit "$FAILED" ) &
  pids+=("$!")
done
for i in "${!pids[@]}"; do
  wait "${pids[$i]}" || FAILED=1
  echo "${CASES[$i]}"
  cat "$WORK/${CASES[$i]}.out"
done
[ "$FAILED" = 0 ] && echo "All checks passed" || echo "Some checks failed"
exit "$FAILED"
