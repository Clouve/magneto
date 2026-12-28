#!/bin/bash
# ============================================================================
# The Education Kit's Moodle waits for Gibbon on its first start, and no longer than before on a restart
# ============================================================================
# Moodle reads Gibbon's users and enrolments from Gibbon's database, through views that Gibbon's own first start makes.
# Up to release 5.0.5 Moodle waited 60 tries for the database and 30 for the moodleUser view, 2 seconds apart, then
# started without the link. A slow Moodle install hid that; with a fast one, a Gibbon that is late would leave a kit
# without its link. So a start that installs Moodle (install or redo) now gives both waits 10 minutes together, behind the
# set-up page: as long as a launch waits, so a Gibbon that never comes fails the launch. A start of an installed site
# gives them 2 minutes together, so Moodle doesn't stay down because Gibbon is. Both go by the clock: when Gibbon's name is
# gone a try takes 8 seconds, so 60 tries took longer than the 10 minutes after which Kubernetes starts a container that
# doesn't answer again (D506-29).
# A Moodle that gave up goes on asking beside Apache (gibbon-late.sh). When Gibbon has answered three times in a
# row, it restarts once, and that start makes the link.
#
# Cases (default: all):
#   clock   without Docker, in seconds: the entrypoint's own lines, cut out of it and run on a clock of the test's that
#           each pause moves, with stand-ins for mysqladmin and mysql. Also which ways out of that part leave the watcher.
#   watch   without Docker, in seconds: gibbon-late.sh on such a clock, with stand-ins for mysql, sleep and kill.
#   late    the image with a real database, a new site: Gibbon's database starts 3 minutes after Moodle began to wait, and
#           its view comes after that. The set-up page answers all that time; then Moodle has the link and serves.
#   never   the same with no Gibbon at all: the set-up page answers for the 10 minutes, then today's error line, and
#           Moodle serves without the link. A restart with Gibbon still down waits its 2 minutes, and serves.
#           So does one whose Gibbon has lost its name too.
#   after   Gibbon comes when Moodle has given up and serves (a copy of the entrypoint gives up after 5 seconds): one
#           restart that nobody asked for, and then Moodle has the link.
#
# Usage: bash tests/moodle-gibbon-wait.test.sh [--image moodle=<ref>] [--image moodle-mysql=<ref>] [clock|watch|late|never|after]...
# The images default to r0.clv.zone/e2eorg/moodle:latest and moodle-mysql:latest (./build.sh moodle first). Containers,
# volumes and networks are named ${MOODLE_WAIT_TEST_PREFIX:-mgw}-<pid>-<case>. Every docker run takes HOG_CPUSET's cores
# when it is set. Needs Docker, but for clock and watch. The cases run side by side: about 16 minutes, 8 without never.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# docker_log_whole: a log read once Docker has copied everything the container printed so far (D503-146)
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
ENTRYPOINT="$REPO/apps/moodle/image/installer/entrypoint.sh"
WATCHER="$REPO/apps/moodle/image/installer/gibbon-late.sh"
RESTART_LINE="[clouve-start] Gibbon is ready now, so Moodle restarts once to make its link with it."
APP_IMAGE=r0.clv.zone/e2eorg/moodle:latest
DB_IMAGE=r0.clv.zone/e2eorg/moodle-mysql:latest
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        moodle=?*) APP_IMAGE="${2#moodle=}" ;;
        moodle-mysql=?*) DB_IMAGE="${2#moodle-mysql=}" ;;
        *) echo "--image takes moodle=<ref> or moodle-mysql=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    clock | watch | late | never | after) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^when it is set/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(clock watch late never after)
if [[ " ${CASES[*]} " =~ \ (late|never|after)\  ]]; then
  for image in "$APP_IMAGE" "$DB_IMAGE"; do
    docker image inspect "$image" > /dev/null 2>&1 || { echo "No image $image on this machine, or no Docker." >&2; exit 2; }
  done
fi

PREFIX="${MOODLE_WAIT_TEST_PREFIX:-mgw}-$$"
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local c
  for c in late never after; do
    docker rm -f "$PREFIX-$c-app" "$PREFIX-$c-db" "$PREFIX-$c-gibbon"
    docker volume rm -f "$PREFIX-$c-html" "$PREFIX-$c-data" "$PREFIX-$c-sql" "$PREFIX-$c-gibbon-sql"
    docker network rm "$PREFIX-$c"
  done > /dev/null 2>&1
  rm -rf -- "$WORK"
}
trap cleanup EXIT
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
is() { if [[ "$3" == "$2" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
between() { if [[ "$4" =~ ^[0-9]+$ ]] && (( $4 >= $2 && $4 <= $3 )); then pass "$1 ($4)"; else fail "$1: ${4:-nothing}, not $2 to $3"; fi; }
run() { docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} "$@"; }

# --- clock ----------------------------------------------------------------------------------------------------------
# wait_with NAME DECISION DATABASE_AT VIEW_AT TRY_TAKES [STOP_AT]: runs the entrypoint's Gibbon part with GATE_DECISION
# set to DECISION. Gibbon's database answers from second DATABASE_AT on and its view from VIEW_AT on ("never" for
# never); each try takes TRY_TAKES seconds and each pause what it asks for, on the shell's SECONDS, which only they move.
# A stop request comes at second STOP_AT. The set-up before it took START seconds. Writes $WORK/NAME.log, and .end: the exit status and the second it ended at.
wait_with() {
  local d="$WORK/$1.d"
  mkdir -p "$d/installed" "$d/bin" "$d/tmp"
  [ -z "${LINKED:-}" ] || echo 'then' > "$d/installed/.gibbon-integration-setup"
  # The stand-ins read the clock from $d/now, which in_bg writes before each try.
  cat > "$d/bin/mysqladmin" <<'SH'
#!/bin/bash
# stubborn: the first try hangs and takes no notice of TERM, as mysqladmin does; the next one finds the database
if [ "$DATABASE_AT" = stubborn ]; then [ ! -e "$D/hung" ] || exit 0; touch "$D/hung"; trap '' TERM; sleep 60; exit 1; fi
[ "$DATABASE_AT" != never ] && [ "$(cat "$D/now")" -ge "$DATABASE_AT" ]
SH
  cat > "$d/bin/mysql" <<'SH'
#!/bin/bash
case "$*" in
  *"FROM moodleUser LIMIT 1"*) echo "$MYSQL_PWD $*" > "$D/view-asked"; [ "$VIEW_AT" != never ] && [ "$(cat "$D/now")" -ge "$VIEW_AT" ] ;;
  *moodleUser*) exit 0 ;;
  # The link's SQL. It holds Gibbon's password, so where else that is while it loads: files, this environment, this command line.
  *) echo "$(grep -rlF Sample-Gibbon "$TMPDIR" | wc -l) $(env | grep -c Sample-Gibbon) $(grep -c Sample-Gibbon <<< "$*")" > "$D/seen"
    cat > "$D/sql"; [ -z "$SQL_FAILS" ] ;;
esac
SH
  # The watcher's stand-in: what it was started with.
  printf '#!/bin/bash\n{ cat; echo "args: $*"; env | grep -c Sample-Gibbon; } > "$D/watcher"\n' > "$d/bin/gibbon-late.sh"
  # Records what each try was given, then runs it.
  printf '#!/bin/bash\nw=""; for a in "$@"; do w+="$a "; case "$a" in mysql*) break ;; esac; done\necho "$w" >> "$D/bounds"\nexec %q "$@"\n' \
    "$(command -v timeout)" > "$d/bin/timeout"
  chmod 755 "$d"/bin/*
  {
    cat <<'SH'
set -e
unset SECONDS; SECONDS=${START:-0}   # a plain variable from here on: only pause and in_bg move it
stop_asked=0
now() { echo "$SECONDS" > "$D/now"; if [ -n "$STOP_AT" ] && [ "$SECONDS" -ge "$STOP_AT" ]; then stop_asked=1; fi; }
now
pause() { SECONDS=$((SECONDS + $1)); now; }
stopped() { [ "$stop_asked" = 1 ] || return 0; echo "asked to stop"; exit 0; }
in_bg() { local rc=0; "$@" || rc=$?; SECONDS=$((SECONDS + TRY_TAKES)); now; return "$rc"; }
safe_write() { printf '%s\n' "$2" > "$1"; }
reap_www_data() { :; }
stamp_folders() { :; }
gibbon_db_password=Sample-Gibbon-1; db_password=Sample-Db-1
SH
    # From the integration's heading to the upgrade check: both waits, and what follows them.
    sed -n '/^# MOODLE INTEGRATION SQL FROM ENVIRONMENT VARIABLES$/,/^# Check if an upgrade is needed/p' "$ENTRYPOINT"
    # What leaves the watcher, further down, and then the passwords go.
    sed -n '/^# A MOODLE THAT GAVE UP ON GIBBON$/,/^unset ops_password/p' "$ENTRYPOINT"
    # shellcheck disable=SC2016  # part.sh's own variables
    echo 'for i in $(seq 50); do [ -n "${gibbon_late:-}" ] && [ ! -s "$D/watcher" ] || break; sleep 0.1; done'
  } > "$d/part.sh"
  D="$d" DATABASE_AT="$3" VIEW_AT="$4" TRY_TAKES="$5" STOP_AT="${6:-}" GATE_DECISION="$2" PATH="$d/bin:$PATH" \
    INSTALLED_VERSIONS_PATH="$d/installed" MOODLE_INSTALL_PATH="$d/none" TIMESTAMP='then' MOODLE_PACKAGE_INSTALLER="$d/bin" \
    ENABLE_GIBBON_INTEGRATION="${KIT:-true}" SQL_FAILS="${SQL_FAILS:-}" \
    TMPDIR="$d/tmp" MOODLE_INTEGRATION_SQL_1="SELECT 'one \${GIBBON_DB_PASSWORD}';" MOODLE_INTEGRATION_SQL_2="SELECT 'two'; -- \$5" GIBBON_DB_HOST=gibbon-mysql GIBBON_DB_NAME="${GIBBON_NAME-gibbon}" GIBBON_DB_USER=gibbon \
    DB_HOST=db DB_NAME=moodle DB_USER=moodle "$(command -v timeout)" 100 bash "$d/part.sh" > "$WORK/$1.log" 2>&1
  echo "$? $(cat "$d/now")" > "$WORK/$1.end"
}
ended() { cut -d' ' -f2 "$WORK/$1.end"; }
# how NAME: the exit status, and whether the link was made: "0 linked", "0 no database", "0 no view" or "0 stopped".
how() {
  local s; s="$(cut -d' ' -f1 "$WORK/$1.end")"
  if [ -s "$WORK/$1.d/installed/.gibbon-integration-setup" ] && [ -s "$WORK/$1.d/sql" ]; then s+=" linked"; fi
  if grep -qxF '✗ Error: Gibbon database did not become ready in time' "$WORK/$1.log"; then s+=" no database"; fi
  if grep -qxF '✗ Error: Gibbon integration views not found' "$WORK/$1.log"; then s+=" no view"; fi
  if grep -qxF 'asked to stop' "$WORK/$1.log"; then s+=" stopped"; fi
  echo "$s"
}
# watcher NAME: whether that start left the watcher, with Gibbon's password on its stdin and nowhere else.
watcher() {
  case "$(paste -sd'|' "$WORK/$1.d/watcher" 2> /dev/null)" in
    '') echo none ;;
    'Sample-Gibbon-1|args: |0') echo watcher ;;
    *) echo "a watcher started with something else" ;;
  esac
}
tries() { grep -c "^  Waiting for Gibbon $2" "$WORK/$1.log"; }
clock() {
  local d
  is "the entrypoint has the part this case runs, with both waits" "1 1" \
    "$(sed -n '/^# MOODLE INTEGRATION SQL FROM ENVIRONMENT VARIABLES$/,/^# Check if an upgrade is needed/p' "$ENTRYPOINT" |
      awk '/mysqladmin .*GIBBON_DB_HOST/ {d++} /FROM moodleUser LIMIT 1/ {v++} END {print d + 0, v + 0}')"
  is "the set-up page and its limit end after it" "in order" "$(awk '/^# MOODLE INTEGRATION SQL FROM/ {a = NR} /^standin_stop$/ {b = NR} /^gate_limit_stop/ {c = NR}
    END {print (a && b > a && (!c || c > a)) ? "in order" : a " " b " " c}' "$ENTRYPOINT")"
  for d in install redo; do
    wait_with "$d-late" "$d" 180 200 0 &
    wait_with "$d-last" "$d" 300 590 0 &
    wait_with "$d-never" "$d" never never 0 &
    wait_with "$d-slow" "$d" never never 7 &
    wait_with "$d-no-view" "$d" 400 never 0 &
    wait_with "$d-at-the-end" "$d" 594 594 7 &
  done
  START=900 wait_with install-long-set-up install 1300 1310 0 &
  wait_with back-down installed never never 0 &
  wait_with back-slow installed never never 7 &
  wait_with back-slowest installed never never 10 &
  wait_with back-in-time installed 50 116 0 &
  wait_with back-at-the-end installed 114 114 7 &
  { local real; real="$(date +%s)"; wait_with back-stubborn installed stubborn 0 0; echo "$(($(date +%s) - real))" > "$WORK/back-stubborn.took"; } &
  wait_with back-too-late installed 121 121 0 &
  wait_with back-no-view installed 10 never 0 &
  wait_with stop-database install never never 0 100 &
  wait_with stop-view install 10 never 0 100 &
  KIT=false wait_with kit-off install 0 0 0 &
  LINKED=1 wait_with has-link installed never never 0 &
  GIBBON_NAME='' wait_with no-name install 0 0 0 &
  SQL_FAILS=1 wait_with sql-fails install 0 0 0 &
  wait
  for d in install redo; do
    is "$d: Gibbon's database after 3 minutes and its view after that: linked" "0 linked" "$(how "$d-late")"
    between "$d: it went on as soon as the view was there" 200 204 "$(ended "$d-late")"
    is "$d: the database after 5 minutes and the view just before the 10 minutes end: linked" "0 linked" "$(how "$d-last")"
    is "$d: no Gibbon: the same error line as before, and the start goes on" "0 no database" "$(how "$d-never")"
    between "$d: after 10 minutes" 600 602 "$(ended "$d-never")"
    is "$d: no Gibbon, and every try takes 7 seconds: the same" "0 no database" "$(how "$d-slow")"
    between "$d: after 10 minutes too" 600 610 "$(ended "$d-slow")"
    is "$d: the database comes and the view doesn't: its error line" "0 no view" "$(how "$d-no-view")"
    between "$d: the two waits share the 10 minutes" 600 602 "$(ended "$d-no-view")"
    is "$d: a database that comes with the last try, as the 10 minutes end, still has its view looked at once" "0 linked" "$(how "$d-at-the-end")"
  done
  is "a set-up of 15 minutes takes nothing from the wait after it: linked" "0 linked" "$(how install-long-set-up)"
  is "an installed site, Gibbon down: the error line, and the start goes on" "0 no database" "$(how back-down)"
  between "after 2 minutes" 120 122 "$(ended back-down)"
  is "its log says how long that can take" 1 "$(grep -cxF '  Waiting for Gibbon database... (attempt 60, up to 2 minutes in all)' "$WORK/back-down.log")"
  between "tries of 7 seconds each: the same" 120 129 "$(ended back-slow)"
  between "tries of 10 seconds, the most that one can take: the same" 120 132 "$(ended back-slowest)"
  is "... and it gave up too" "0 no database" "$(how back-slowest)"
  is "Gibbon back within the 2 minutes: linked" "0 linked" "$(how back-in-time)"
  is "Gibbon back with the last try, as they end: its view is still looked at once" "0 linked" "$(how back-at-the-end)"
  is "a try that hangs and takes no notice of TERM: the next one finds Gibbon" "0 linked" "$(how back-stubborn)"
  between "... after the 10 seconds that a try may take" 10 40 "$(cat "$WORK/back-stubborn.took")"
  is "Gibbon back too late: not linked, the next start tries again" "0 no database" "$(how back-too-late)"
  is "an installed site, no view: its error line" "0 no view" "$(how back-no-view)"
  between "... and the two waits share the 2 minutes" 120 122 "$(ended back-no-view)"
  is "a stop request ends the wait for the database" "0 stopped 100" "$(how stop-database) $(ended stop-database)"
  is "and the wait for the view" "0 stopped 100" "$(how stop-view) $(ended stop-view)"
  is "a start that gave up, on the database or on the view, leaves the watcher" "watcher watcher watcher watcher watcher" \
    "$(watcher install-never) $(watcher redo-never) $(watcher install-no-view) $(watcher back-down) $(watcher back-no-view)"
  is "a start that made the link leaves none, late or not" "none none none" "$(watcher install-late) $(watcher redo-last) $(watcher back-in-time)"
  is "nor does one with the integration off, one that has its link, or one that lacks a setting" "0 none|0 none|0 none" \
    "$(how kit-off) $(watcher kit-off)|$(cut -d' ' -f1 "$WORK/has-link.end") $(watcher has-link)|$(how no-name) $(watcher no-name)"
  is "nor one whose SQL failed: a restart wouldn't help" "1 0 none" \
    "$(grep -c '^✗ Error: Failed to configure Moodle integration' "$WORK/sql-fails.log") $(cut -d' ' -f1 "$WORK/sql-fails.end") $(watcher sql-fails)"
  is "nor one that was asked to stop" "none none" "$(watcher stop-database) $(watcher stop-view)"
  is "every try ends after 10 seconds, so a Gibbon that takes the connection and says nothing can't hold the start" \
    "-s KILL 10 mysqladmin |10 mysql " "$(LC_ALL=C sort -u "$WORK/install-late.d/bounds" | paste -sd'|')"
  is "... and so does the question after the link is made" "2 0 linked" "$(grep -c '^10 mysql ' "$WORK/back-at-the-end.d/bounds") $(how back-at-the-end)"
  is "the link's SQL: each part in its order, with Gibbon's password in its place" "SELECT 'one Sample-Gibbon-1';||SELECT 'two'; -- \$5||" \
    "$(tr '\n' '|' < "$WORK/install-late.d/sql")"
  is "while it loads, no file holds that password, nor do mysql's environment and command line (D506-50)" "0 0 0" "$(cat "$WORK/install-late.d/seen")"
  is "... and nothing is left in the temporary folder, also when the SQL fails" "" "$(ls "$WORK/install-late.d/tmp" "$WORK/sql-fails.d/tmp" | grep -v -e ':$' -e '^$')"
  is "no start's log holds Gibbon's password or Moodle's, whichever way it went" "" "$(cd "$WORK" && grep -lE 'Sample-(Gibbon|Db)' -- [!w]*.log)"
  short_entrypoint "$WORK/short"
  is "the case after can shorten the wait: one line of the entrypoint" "gibbon_wait_until=\$((SECONDS + 5))" \
    "$(diff "$ENTRYPOINT" "$WORK/short" | sed -n 's/^> *//p')"
  is "Gibbon's password reaches mysql in its environment, not on its command line" "Sample-Gibbon-1 0" \
    "$(cut -d' ' -f1 "$WORK/install-late.d/view-asked") $(cut -d' ' -f2- "$WORK/install-late.d/view-asked" | grep -c Sample)"
}

# short_entrypoint FILE: the entrypoint with a wait of 5 seconds, for the case after.
short_entrypoint() {
  sed 's/^\( *gibbon_wait_until=\$((SECONDS + \)gibbon_wait_minutes \* 60))$/\15))/' "$ENTRYPOINT" > "$1"
  chmod 755 "$1"
}

# --- watch ----------------------------------------------------------------------------------------------------------
# watch_with NAME VIEW_AT [MARKER_AT]: runs gibbon-late.sh on a clock that only its sleeps move. Gibbon's view answers from
# second VIEW_AT on ("never" for never), but not from second GONE_AT to BACK_AT when those are set, and the marker of a link
# is there from second MARKER_AT on. At second 3000 the clock ends a watcher that still watches. Writes $WORK/NAME.d/did: its
# questions, signals and sleeps, in order.
watch_with() {
  local d="$WORK/$1.d"
  mkdir -p "$d/installed" "$d/bin"
  echo 0 > "$d/now"
  [ "${3:-}" != 0 ] || touch "$d/installed/.gibbon-integration-setup"
  cat > "$d/bin/mysql" <<'SH'
#!/bin/bash
echo "asks" >> "$D/did"
echo "$MYSQL_PWD|$*" > "$D/asked"
now="$(cat "$D/now")"
[ -z "$GONE_AT" ] || [ "$now" -lt "$GONE_AT" ] || [ "$now" -ge "$BACK_AT" ] || exit 1
[ "$VIEW_AT" != never ] && [ "$now" -ge "$VIEW_AT" ]
SH
  cat > "$d/bin/sleep" <<'SH'
#!/bin/bash
now=$(($(cat "$D/now") + $1)); echo "$now" > "$D/now"
echo "sleeps $1" >> "$D/did"
env | grep -q Sample-Gibbon && echo "sleep has the password" >> "$D/did"
[ -z "$MARKER_AT" ] || [ "$now" -lt "$MARKER_AT" ] || touch "$D/installed/.gibbon-integration-setup"
[ "$now" -lt 3000 ] || { echo "still watching" >> "$D/did"; builtin kill -KILL "$PPID"; }
SH
  printf '#!/bin/bash\necho "$1 $2" >> "$D/bounds"\nexec %q "$@"\n' "$(command -v timeout)" > "$d/bin/timeout"
  chmod 755 "$d"/bin/*
  (
    timeout="$(command -v timeout)" # before the stand-in is found first
    kill() { echo "kill $*" >> "$D/did"; }
    export -f kill
    export D="$d" VIEW_AT="$2" MARKER_AT="${3:-}" GONE_AT="${GONE_AT:-}" BACK_AT="${BACK_AT:-}" INSTALLED_VERSIONS_PATH="$d/installed" PATH="$d/bin:$PATH" \
      GIBBON_DB_HOST=gibbon-mysql GIBBON_DB_NAME=gibbon GIBBON_DB_USER=gibbon
    "$timeout" 100 bash "$WATCHER" < <(echo Sample-Gibbon-1)
  ) > "$WORK/$1.log" 2>&1
  echo "$?" > "$WORK/$1.end"
}
did() { uniq -c "$WORK/$1.d/did" 2> /dev/null | awk '{n = $1; $1 = ""; sub(/^ /, ""); print n ":" $0}' | paste -sd'|'; }
asks() { grep -c '^asks$' "$WORK/$1.d/did"; }
watch() {
  watch_with w-never never &
  watch_with w-comes 200 &
  watch_with w-there never 0 &
  watch_with w-linked 200 100 &
  GONE_AT=220 BACK_AT=500 watch_with w-comes-twice 200 &
  wait
  is "watch: Gibbon never comes: asked every 10 seconds, no line, no signal, and it watches on" "299 0 1:still watching" \
    "$(asks w-never) $(grep -c clouve-start "$WORK/w-never.log") $(did w-never | tr '|' '\n' | grep -v 'asks$\|sleeps 10$')"
  is "watch: Gibbon comes: one line in the log, and nothing else" "$RESTART_LINE" "$(cat "$WORK/w-comes.log")"
  is "watch: at its third answer it asks no more, stops the container as a stop does, ends it after 30 seconds, and is done" \
    "22 0 kill -WINCH 1|sleeps 30|kill -TERM 1" "$(asks w-comes) $(cat "$WORK/w-comes.end") $(tail -n 3 "$WORK/w-comes.d/did" | paste -sd'|')"
  is "watch: a Gibbon that answers twice and is gone restarts nothing; when it stays, Moodle restarts once" "52 1 1" \
    "$(asks w-comes-twice) $(grep -cxF "$RESTART_LINE" "$WORK/w-comes-twice.log") $(grep -cxF 'kill -WINCH 1' "$WORK/w-comes-twice.d/did")"
  is "watch: a site that has its link: no question, no line, no signal" "0 0 0" \
    "$(asks w-there) $(wc -l < "$WORK/w-there.log") $(cat "$WORK/w-there.end")"
  is "watch: the link is made while it waits: it ends without a restart" "0 0 0" \
    "$(wc -l < "$WORK/w-linked.log") $(cat "$WORK/w-linked.end") $(grep -c kill "$WORK/w-linked.d/did")"
  is "watch: it asks the wait's own question, with the same limits, and the password in mysql's environment alone" \
    "10 mysql Sample-Gibbon-1|--connect-timeout=5 --skip-ssl -h gibbon-mysql -u gibbon gibbon -e SELECT 1 FROM moodleUser LIMIT 1; 0" \
    "$(sort -u "$WORK/w-comes.d/bounds") $(cat "$WORK/w-comes.d/asked") $(grep -c 'has the password' "$WORK/w-comes.d/did")"
}

# --- late, never and after -------------------------------------------------------------------------------------------------
# in_log CASE OPTIONS TEXT: how many lines of CASE's log hold TEXT (grep OPTIONS), once the log is whole; "unread" when it
# can't be read whole, so that a line that is missing from it isn't taken for one that wasn't printed.
in_log() {
  docker_log_whole "$PREFIX-$1-app" || { echo unread; return; }
  grep "$2" -- "$3" <<< "$DOCKER_LOG" || :
}
# keep_log CASE: its log, for a look when a check failed.
keep_log() { docker_log_whole "$PREFIX-$1-app" || :; printf '%s\n' "$DOCKER_LOG" > "$WORK/log-$1"; }
# line CASE TEXT COUNT SECONDS: waits until the log has the line COUNT times; prints yes, or how it ended.
line() {
  local end=$((SECONDS + $4)) s="$PREFIX-$1-app"
  while (( SECONDS < end )); do
    # docker logs: read again until the line is there
    [ "$(docker logs "$s" 2>&1 | grep -cF -- "$2")" -lt "$3" ] || { echo yes; return; }
    [ "$(docker inspect -f '{{.State.Running}}' "$s" 2> /dev/null)" = true ] || { echo ended; return; }
    sleep 1
  done
  echo timeout
}
# answers CASE: what port 80 answers with: set-up (the stand-in's header), or the status without it.
answers() {
  docker exec "$PREFIX-$1-app" curl -s -o /dev/null -D - --max-time 20 http://localhost/ 2>&1 |
    awk 'NR == 1 {s = $2} tolower($1) == "x-clouve-standin:" {s = "set-up"} END {print s}' | tr -d '\r'
}
# watchers CASE: how many watchers run in the container.
watchers() { docker exec "$PREFIX-$1-app" sh -c 'cat /proc/[0-9]*/cmdline 2> /dev/null | tr "\0" "\n" | grep -c "/gibbon-late\.sh$"'; }
restarts() { docker inspect -f '{{.RestartCount}}' "$PREFIX-$1-app"; }
linked() { docker exec "$PREFIX-$1-app" sh -c 'cat /var/www/html/clouve/installed/.gibbon-integration-setup 2> /dev/null | wc -l'; }
# kit CASE [DOCKER OPTIONS...]
kit() {
  local s="$PREFIX-$1"
  docker network inspect "$s" > /dev/null 2>&1 || docker network create "$s" > /dev/null
  run -d --name "$s-db" --network "$s" --network-alias moodle-mysql -e MYSQL_DATABASE=moodle -e MYSQL_USER=moodle \
    -e MYSQL_PASSWORD=Sample-Db-1 -e MYSQL_ROOT_PASSWORD=Sample-Root-1 -v "$s-sql:/var/lib/mysql" "$DB_IMAGE" > /dev/null
  run -d --name "$s-app" --network "$s" -e DB_HOST=moodle-mysql -e DB_NAME=moodle -e DB_USER=moodle -e DB_PASSWORD=Sample-Db-1 \
    -e MOODLE_URL=http://localhost -e MOODLE_SITE_NAME="Sample School" -e MOODLE_EMAIL=admin@example.invalid \
    -e MOODLE_USERNAME=admin -e MOODLE_PASSWORD=Sample-Admin-1 -e ENABLE_GIBBON_INTEGRATION=true -e GIBBON_DB_HOST=gibbon-mysql \
    -e GIBBON_DB_NAME=gibbon -e GIBBON_DB_USER=gibbon -e GIBBON_DB_PASSWORD=Sample-Gibbon-1 \
    -e MOODLE_INTEGRATION_SQL_1="INSERT INTO mdl_config (name, value) VALUES ('auth', 'manual,db') ON DUPLICATE KEY UPDATE value = 'manual,db';" \
    -v "$s-html:/var/www/html" -v "$s-data:/var/moodledata" "${@:2}" "$APP_IMAGE" > /dev/null
  is "$1: Moodle is installed and waits for Gibbon" yes "$(line "$1" 'Waiting for Gibbon database to be ready...' 1 900)"
}
# gibbon CASE: Gibbon's database. gibbon_view CASE: its view, which Gibbon's own first start makes last.
gibbon() {
  run -d --name "$PREFIX-$1-gibbon" --network "$PREFIX-$1" --network-alias gibbon-mysql -e MYSQL_DATABASE=gibbon -e MYSQL_USER=gibbon \
    -e MYSQL_PASSWORD=Sample-Gibbon-1 -e MYSQL_ROOT_PASSWORD=Sample-Root-1 -v "$PREFIX-$1-gibbon-sql:/var/lib/mysql" "$DB_IMAGE" > /dev/null
}
gibbon_view() {
  docker exec -e MYSQL_PWD=Sample-Gibbon-1 "$PREFIX-$1-gibbon" mysql -h127.0.0.1 -ugibbon gibbon -e \
    "CREATE TABLE person (id INT); INSERT INTO person VALUES (1); CREATE VIEW moodleUser AS SELECT id FROM person;"
}
# kit_setting CASE: the setting that the kit's SQL stores.
kit_setting() { docker exec -e MYSQL_PWD=Sample-Db-1 "$PREFIX-$1-db" mysql -h127.0.0.1 -umoodle -N moodle -e "SELECT value FROM mdl_config WHERE name = 'auth'"; }
late() {
  local s="$PREFIX-late" began=$SECONDS seen=""
  kit late; began=$SECONDS
  while (( SECONDS < began + 180 )); do seen+="$(answers late) "; sleep 10; done
  is "late: the set-up page answered for the 3 minutes" "set-up" "$(tr ' ' '\n' <<< "$seen" | sort -u | grep . | paste -sd' ')"
  gibbon late
  is "late: Moodle finds the database" yes "$(line late '✓ Gibbon database is ready' 1 120)"
  is "late: and waits for the view" yes "$(line late 'Waiting for Gibbon integration views... (attempt 3' 1 60)"
  gibbon_view late || fail "late: the view couldn't be made"
  is "late: Moodle has the link" yes "$(line late '✓ Moodle-to-Gibbon integration setup completed successfully!' 1 60)"
  is "late: and serves" yes "$(line late 'DONE!' 1 120)"
  is "late: with the kit's setting stored, the marker written, and no error line" "manual,db 1 0" \
    "$(kit_setting late) $(linked late) $(in_log late -c '✗ Error: Gibbon')"
  is "late: no watcher and no restart" "0 0" "$(watchers late) $(restarts late)"
  keep_log late
}
never() {
  local s="$PREFIX-never" began took seen=""
  # A Gibbon that is down: its name is there and nothing listens, as with a Kubernetes Service that has no ready pod. Without
  # the name mysqladmin takes 8 seconds for a try.
  docker network create "$s" > /dev/null
  run -d --name "$s-gibbon" --network "$s" --network-alias gibbon-mysql --entrypoint sleep "$APP_IMAGE" infinity > /dev/null
  kit never; began=$SECONDS
  while (( SECONDS < began + 590 )); do seen+="$(answers never) "; sleep 10; done
  is "never: the set-up page answered for the 10 minutes" "set-up" "$(tr ' ' '\n' <<< "$seen" | sort -u | grep . | paste -sd' ')"
  is "never: then today's error line" yes "$(line never '✗ Error: Gibbon database did not become ready in time' 1 60)"
  took=$((SECONDS - began))
  between "never: 10 minutes after the wait began" 595 625 "$took"
  is "never: and Moodle serves" yes "$(line never 'DONE!' 1 120)"
  is "never: without the link, and with one watcher" "0 1" "$(linked never) $(watchers never)"
  docker restart -t 30 "$s-app" > /dev/null; began=$SECONDS
  is "never: a restart with Gibbon still down serves too" yes "$(line never 'DONE!' 2 400)"
  between "never: after its 2 minutes" 110 240 "$((SECONDS - began))"
  is "never: which its log names" yes "$(line never ', up to 2 minutes in all)' 1 5)"
  docker rm -f "$s-gibbon" > /dev/null
  docker restart -t 30 "$s-app" > /dev/null; began=$SECONDS
  is "never: Gibbon's name is gone as well: a restart serves too" yes "$(line never 'DONE!' 3 400)"
  between "never: after its 2 minutes, whatever a try takes" 110 240 "$((SECONDS - began))"
  sleep 30 # three questions of the watcher's
  is "never: it watches on, and restarts nothing" "1 0 0" \
    "$(watchers never) $(restarts never) $(in_log never -cxF "$RESTART_LINE")"
  keep_log never
}
after() {
  local s="$PREFIX-after" short="$WORK/entrypoint-short.sh"
  short_entrypoint "$short"
  # Without it the case would wait the 10 minutes, and each check after that would fail for the wrong reason.
  [ "$(diff "$ENTRYPOINT" "$short" | grep -c '^>')" = 1 ] || { fail "after: the entrypoint's copy waits 5 seconds and not 10 minutes"; return; }
  kit after --restart unless-stopped -v "$short:/clouve/moodle/installer/entrypoint.sh:ro"
  is "after: Moodle gives up on Gibbon" yes "$(line after '✗ Error: Gibbon database did not become ready in time' 1 120)"
  is "after: and serves" yes "$(line after 'DONE!' 1 120)"
  is "after: without the link, with one watcher, which has Gibbon's password on no command line" "0 1 0" \
    "$(linked after) $(watchers after) $(docker exec "$s-app" sh -c 'cat /proc/[0-9]*/cmdline 2> /dev/null | tr "\0" "\n" | grep -c "^Sample-Gibbon"')"
  gibbon after
  is "after: Gibbon's database is there, and its view isn't: Moodle doesn't restart for that" "yes 0" \
    "$(for _ in $(seq 120); do docker exec -e MYSQL_PWD=Sample-Gibbon-1 "$s-gibbon" mysql -h127.0.0.1 -ugibbon gibbon -e 'SELECT 1' > /dev/null 2>&1 && { sleep 20; echo yes; break; }; sleep 1; done) $(restarts after)"
  gibbon_view after || fail "after: the view couldn't be made"
  is "after: the view is there: Moodle says that it restarts" yes "$(line after "$RESTART_LINE" 1 60)"
  is "after: and that start makes the link" yes "$(line after '✓ Moodle-to-Gibbon integration setup completed successfully!' 1 180)"
  is "after: and serves" yes "$(line after 'DONE!' 2 120)"
  sleep 30 # three questions, if a watcher were there
  is "after: the kit's setting is stored and the marker written, after one restart and one line, and nothing watches any more" "manual,db 1 1 1 0" \
    "$(kit_setting after) $(linked after) $(restarts after) $(in_log after -cxF "$RESTART_LINE") $(watchers after)"
  keep_log after
}

# run_case NAME COMMAND...: a case, and its last line, which only a case that got to its end has.
run_case() { local case_began=$SECONDS; "${@:2}"; echo "  ($1 took $((SECONDS - case_began)) s)"; }
for c in "${CASES[@]}"; do run_case "$c" "$c" > "$WORK/out-$c" 2>&1 & done
wait
FAILED=0
for c in "${CASES[@]}"; do
  # A case that dies (an unset variable) says no FAIL, and the checks it didn't get to are missing.
  tail -n 1 "$WORK/out-$c" | grep -qF "  ($c took " || echo "  FAIL $c died before its end" >> "$WORK/out-$c"
  echo "$c"; cat "$WORK/out-$c"
  if grep -q 'FAIL' "$WORK/out-$c" || ! grep -q 'PASS' "$WORK/out-$c"; then
    FAILED=1
    [ ! -f "$WORK/log-$c" ] || { echo "  the last lines of its log:"; tail -n 15 "$WORK/log-$c" | sed 's/^/    /'; }
  fi
done
if [ "$FAILED" = 0 ]; then echo "Moodle's wait for Gibbon: all passed."; else echo "Moodle's wait for Gibbon: FAILED."; fi
exit "$FAILED"
