#!/bin/bash
# ============================================================================
# installer/clouve-signal.sh, the signal writer (D503-570): only Clouve's signal lines reach a container's stdout
# ============================================================================
# bases: the file as root with no network in the bases the images build on that bring their own userland:
# php:8.3-apache (Moodle's and Gibbon's), Odoo's and ownCloud's (the FROM of apps/moodle, apps/odoo and apps/owncloud;
# a Docker Hub name is also looked for as mirror.gcr.io/library/<name>). Each case is a container whose PID 1 is a
# bash that sources the file and runs signal_start first, as the entrypoints do:
#   a signal line reaches stdout and not stderr; a plain echo after signal_start, and root's echo to /dev/stdout, land
#   on stderr; a process of www-data's that the start runs writes stderr through its stdout, /dev/stdout and
#   /proc/self/fd/1, and can open neither the FIFO nor the writer's /proc/<pid>/fd/1 (EACCES); its signal_line, with
#   the writer running, says LOST on stderr and never passes the line on as plain output (D503-673); a second signal_start
#   after an exec, as the LimeSurvey, SuiteCRM and Nextcloud entrypoints run again, keeps the one writer; only the
#   writer holds stdout (tests/lib/stdout-check.sh); the writer's environment is empty, where PID 1's holds the
#   passwords the container was started with;
#   then from root processes the start didn't run (docker exec), as gate steps write: a line with a newline and
#   control characters arrives as one clean line; a 5000-byte line is cut to 1000 bytes; two writers sending 200 lines
#   each at once give 400 whole lines; lines with a lower-case tag pass ([limesurvey], [suitecrm], [clouve-start]),
#   and any other is dropped with a note on stderr;
#   the writer killed: signal_line returns 0 within 2 s, says LOST on stderr and writes nothing to stdout, and the
#   FIFO is left with no reader; a docker restart then starts exactly one writer (the FIFO, not a pid file, says the
#   old one is gone), and so does a restart with the writer alive, and lines arrive after each (NEXT-60);
#   stdout-check fails on a container where processes kept a copy of stdout from before signal_start, naming each,
#   one of them a process named tini that isn't PID 1;
#   20 starts that write a signal line and end at once (PID 1 exits, and every process with it): each line reaches
#   stdout (signal_line waits until the writer has taken it), and each start finds its one writer right after
#   signal_start;
#   signal_start's wait for its writer, by what it does (D503-671): the writer's fork takes the FIFO as its stdin a
#   moment after signal_start's subshell returns, a window too short for a case to hit reliably (the 20 starts pass
#   without the wait in most runs), so a stand-in signal_writer_pids counts its calls: one that finds nothing for its
#   first 5 calls is called 6 times, and signal_start returns only then; one that never finds the writer is called 100
#   times, and signal_start returns after about 2 s, not before;
#   the programs the file starts (D503-771): stand-ins first on PATH write down how many names other than PATH, and
#   how many password names, each program was started with, from its own /proc/<pid>/environ (so a name that isn't a
#   shell name counts too, D503-887), and exec the real one. signal_start (twice), signal_writer_pids and a
#   signal_line that waits for a stopped writer run dd, env, find, mkdir, mkfifo, rm, setsid, sleep and timeout (no
#   id: a root start reads $EUID), each with PATH alone, while the control, a program the start runs itself, gets
#   the three passwords, X-CLOUVE-PASSWORD's odd name too. A start as uid 33 (not root) runs env and id the same way
#   (D503-889).
# apps: each of the eight app images (default r0.clv.zone/e2eorg/<app>:latest; the image's own files aren't used, the
# file is this checkout's) starts the writer twice, a line reaches stdout, stdout-check passes (the Odoo image under
# its own tini as PID 1, which stdout-check allows by name and PID), the writer's environment is empty, and the image
# has GNU dd, timeout, setsid, env, mkfifo and find; the programs case above passes in each image's own userland.
#
# Usage: bash tests/clouve-signal.test.sh [--base <ref>]... [--image <app>=<ref>]... [bases|apps]...
# Every docker run takes HOG_CPUSET's cores when it is set. Containers are named
# ${CLOUVE_SIGNAL_TEST_PREFIX:-apps-signal}-<pid>-<case>. Needs Docker. About 4 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
SIG="$REPO/apps/odoo/image/installer/clouve-signal.sh"
APPS=(moodle gibbon owncloud odoo limesurvey suitecrm wordpress nextcloud)
BASES=()
declare -A IMAGE=()
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASES+=("${2:?--base takes a reference}"); shift ;;
    --image) [[ "${2:-}" == *=?* ]] || { echo "--image takes <app>=<ref>" >&2; exit 2; }; IMAGE["${2%%=*}"]="${2#*=}"; shift ;;
    bases | apps) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Every docker run/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(bases apps)
for a in "${APPS[@]}"; do [ -n "${IMAGE[$a]:-}" ] || IMAGE[$a]="r0.clv.zone/e2eorg/$a:latest"; done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

if ! command -v docker > /dev/null 2>&1 || ! docker info > /dev/null 2>&1; then
  echo "Docker isn't running." >&2
  exit 2
fi
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"

RUN="${CLOUVE_SIGNAL_TEST_PREFIX:-apps-signal}-$$"
H="$(mktemp -d)"
chmod 755 "$H"
trap 'docker rm -f -v $(docker ps -aq --filter "name=$RUN-") > /dev/null 2>&1; rm -rf -- "$H"' EXIT
cp "$SIG" "$H/clouve-signal.sh"
chmod 644 "$H/clouve-signal.sh"

# The case's entrypoint (main.sh, then again.sh through an exec, as an entrypoint that runs again does)
cat > "$H/main.sh" << 'CASE'
#!/bin/bash
set -e
. /c/clouve-signal.sh
signal_start
signal_writer_pids > /tmp/writer-1
signal_line "[clouve-test] started"
echo "[clouve-test] a plain echo after signal_start"
echo "[clouve-test] root to /dev/stdout" > /dev/stdout
# A process of www-data's that the start runs, as the app's own are: what it tries, in /tmp/www-data (the library is
# copied where www-data can read it: /c is the test's own folder)
install -m 644 /c/clouve-signal.sh /tmp/clouve-signal.sh
W="$(head -n 1 /tmp/writer-1)" setpriv --reuid=33 --regid=33 --clear-groups bash -c '
  echo "[clouve-test] www-data stdout"
  ( echo "[clouve-test] www-data /dev/stdout" > /dev/stdout ) 2> /dev/null && echo "dev-stdout opened" > /tmp/www-data ||
    echo "dev-stdout refused" > /tmp/www-data
  ( echo "[clouve-test] www-data /proc/self/fd/1" > /proc/self/fd/1 ) 2> /dev/null && echo "self-fd1 opened" >> /tmp/www-data ||
    echo "self-fd1 refused" >> /tmp/www-data
  r="$( { echo "[clouve-test] www-data fifo" > /run/clouve-signal/lines; } 2>&1)"; echo "fifo $?: $r" >> /tmp/www-data
  r="$( { echo "[clouve-test] www-data writer fd1" > "/proc/$W/fd/1"; } 2>&1)"; echo "writer-fd1 $?: $r" >> /tmp/www-data
  . /tmp/clouve-signal.sh
  signal_line "[clouve-test] www-data signal_line"
'
exec bash /c/again.sh
CASE
cat > "$H/again.sh" << 'CASE'
#!/bin/bash
set -e
. /c/clouve-signal.sh
signal_start
signal_writer_pids > /tmp/writer-2
signal_line "[clouve-test] after the second start"
echo ready-main
exec sleep 600
CASE
# Processes that kept a copy of stdout from before signal_start: PID 1 (fd 7), a sleep, and a sleep named tini
cat > "$H/leak.sh" << 'CASE'
#!/bin/bash
exec 7>&1
. /c/clouve-signal.sh
signal_start
sleep 600 &
cp /bin/sleep /tmp/tini
/tmp/tini 600 &
echo ready-leak
exec sleep 600
CASE
# A start that writes a signal line and ends at once, as one with no admin password does
cat > "$H/exit.sh" << 'CASE'
#!/bin/bash
. /c/clouve-signal.sh
signal_start
signal_line "[clouve-test] the last line, with $(signal_writer_pids | wc -l) writer"
exit 1
CASE
# The apps' case
cat > "$H/app.sh" << 'CASE'
#!/bin/bash
set -e
. /c/clouve-signal.sh
signal_start
signal_start
signal_line "[clouve-test] in the image"
echo ready-app
exec sleep 600
CASE
# The programs the file starts (D503-771): a stand-in for each, first on PATH, writes "<name> <how many names besides
# PATH> <how many names hold PASSWORD> <CONTROL>" to /tmp/env-seen, both counts read from its own /proc/<pid>/environ
# (D503-887: bash's compgen -e misses a name that isn't a shell name), and execs the real program. setsid's and env's
# stdin is the FIFO, so each stand-in moves its stdin aside while it counts (its count's subshell is then no second
# reader), and the case waits until the FIFO's one reader is the writer itself before it stops the writer (F-22). The
# writer is stopped while a signal_line waits for it, so the wait's sleep runs; the control is a program the start runs
# itself, with
# its whole environment.
# seen.sh is the stand-in's text, for the two cases below: @NAME@ the program, @REAL@ its path, @ENV@ the real env's. It
# writes its line, then hands the program what it was given itself: bash would add PWD and SHLVL, so a stand-in that
# was given nothing but PATH (or nothing) starts the program with the same through exec -c.
cat > "$H/seen.sh" << 'CASE'
#!/bin/bash
exec {i}<&0 0< /dev/null
given() { tr '\0' '\n' < "/proc/$$/environ"; }
n="$(given | grep -vc '^PATH=')"
echo "@NAME@ $n $(given | grep -c PASSWORD) ${CONTROL:-}" >> /tmp/env-seen
if [ "$n" = 0 ]; then
  p=(); if given | grep -q '^PATH='; then p=("PATH=$PATH"); fi
  exec -c @ENV@ "${p[@]}" @REAL@ "$@" 0<&$i {i}<&-
fi
exec @REAL@ "$@" 0<&$i {i}<&-
CASE
cat > "$H/env.sh" << 'CASE'
#!/bin/bash
set -e
mkdir -p /tmp/bin
renv="$(command -v env)"
for c in dd env find id mkdir mkfifo rm setsid sleep timeout; do
  real="$(command -v "$c")"
  sed "s#@NAME@#$c#; s#@REAL@#$real#; s#@ENV@#$renv#" /c/seen.sh > "/tmp/bin/$c"
  chmod 755 "/tmp/bin/$c"
done
: > /tmp/env-seen
# the case's own waits use the real sleep: a stand-in would log this script's sleep as one of the file's programs
nap="$(command -v sleep)"
PATH="/tmp/bin:$PATH"
. /c/clouve-signal.sh
signal_start
# signal_start returns once a process reads the FIFO, which here can still be a stand-in on the way to the writer:
# wait until the one reader is the writer itself (its arguments name clouve-signal-writer), then stop it (F-22)
for _ in $(seq 500); do
  w="$(signal_writer_pids)"
  if [ "$(wc -w <<< "$w")" = 1 ]; then
    a="$(tr '\0' ' ' < "/proc/$w/cmdline" 2> /dev/null || :)"
    [[ "$a" != *clouve-signal-writer* ]] || break
  fi
  w=
  "$nap" 0.02
done
[ -n "$w" ] || { echo "no single writer after signal_start: $(signal_writer_pids | tr '\n' ' ')" >&2; exit 1; }
kill -STOP "$w"
signal_line "[clouve-test] a line while the writer is stopped"
kill -CONT "$w"
signal_start
CONTROL=1 rm -f /tmp/nothing
PATH="${PATH#/tmp/bin:}"
echo ready-env
exec sleep 600
CASE
# The same as uid 33 (D503-889): a start that isn't root names its user with id through _signal_bare, writes its ERROR
# line and starts no writer. Stand-ins for env and id; the control is an id the case runs itself.
cat > "$H/env33.sh" << 'CASE'
#!/bin/bash
set -e
mkdir -p /tmp/bin33
renv="$(command -v env)"
for c in env id; do
  real="$(command -v "$c")"
  sed "s#@NAME@#$c#; s#@REAL@#$real#; s#@ENV@#$renv#" /c/seen.sh > "/tmp/bin33/$c"
  chmod 755 "/tmp/bin33/$c"
done
: > /tmp/env-seen
PATH="/tmp/bin33:$PATH"
. /c/clouve-signal.sh
signal_start
CONTROL=1 id -u > /dev/null
PATH="${PATH#/tmp/bin33:}"
echo ready-env33 >&2
exec sleep 600
CASE
chmod 755 "$H"/*.sh

# run NAME IMAGE ENTRYPOINT ARGS...: a detached case container as root (RUN_USER's uid when set) with no network, this
# checkout's file at /c, and three made-up passwords in its environment, as a deployment's container has its own; one
# has a name that isn't a shell name, which Docker and Kubernetes allow and bash passes on (D503-887)
run() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$RUN-$1" --network none -u "${RUN_USER:-0}" \
    -v "$H:/c:ro" -e CLOUVE_OPS_PASSWORD=made-up-ops-password -e DB_PASSWORD=made-up-db-password \
    -e X-CLOUVE-PASSWORD=made-up-odd-password --entrypoint "$3" "$2" "${@:4}" > /dev/null
}
# environ NAME: the writer's environment's names and PID 1's names of the two passwords, "writer: <names> | pid 1: <names>"
# shellcheck disable=SC2016  # runs in the container
environ() { ex "$1" 'echo "writer: $(tr "\0" "\n" < /proc/$(signal_writer_pids)/environ | cut -d= -f1 | tr "\n" " ")| pid 1: $(tr "\0" "\n" < /proc/1/environ | grep -oE "^(CLOUVE_OPS|DB)_PASSWORD" | sort | tr "\n" " ")"'; }
# ready NAME LINE COUNT: waits (60 s) until the container's stderr has LINE COUNT times; status 1 if it never does
ready() {
  local i log
  for i in $(seq 1 60); do
    # docker logs: read again until the line is there
    log="$(docker logs "$RUN-$1" 2>&1 > /dev/null)"
    [ "$(grep -cx "$2" <<< "$log")" -lt "$3" ] || return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$RUN-$1" 2> /dev/null)" = true ] || [ "$i" -lt 5 ] || break
    sleep 1
  done
  echo "       ($RUN-$1 didn't print $2 within 60 s; its log:)"
  docker logs --tail 8 "$RUN-$1" 2>&1 | sed 's/^/    | /'
  return 1
}
# streams NAME: once the log has caught up, OUT and ERR hold the container's stdout and stderr, without the marks
streams() {
  docker_log_caught_up "$RUN-$1" "" 60 || echo "       (the log of $RUN-$1 may lack lines)"
  # docker logs: each stream alone, after docker_log_caught_up's read
  OUT="$(docker logs "$RUN-$1" 2> /dev/null)"
  # docker logs: the same for stderr
  ERR="$(docker logs "$RUN-$1" 2>&1 > /dev/null)"
  OUT="$(docker_log_unmark <<< "$OUT")"
  ERR="$(docker_log_unmark <<< "$ERR")"
}
count() { grep -cxF -- "$2" <<< "$1"; }
# ex NAME CMD: runs CMD (bash) as root in the container, with the file sourced
ex() { docker exec -u 0 "$RUN-$1" bash -c ". /c/clouve-signal.sh; $2"; }
writers() { ex "$1" 'signal_writer_pids | wc -l'; }
# env33_case NAME IMAGE LABEL: the programs case as uid 33 (env33.sh) in IMAGE (D503-889)
env33_case() {
  local r
  RUN_USER=33 run "$1" "$2" bash /c/env33.sh
  if ! ready "$1" ready-env33 1; then fail "$3the uid 33 programs case's start came up"; return; fi
  r="$(docker exec -u 0 "$RUN-$1" cat /tmp/env-seen)"
  assert_eq "$3as uid 33, the control: an id the start runs itself gets the three passwords" "1" \
    "$(awk '$1 == "id" && $2 > 3 && $3 == 3 && $4 == 1' <<< "$r" | wc -l)"
  assert_eq "$3as uid 33, signal_start starts env and id, each with PATH alone (D503-889)" "env id | 0" \
    "$(awk 'NF == 3 { print $1 }' <<< "$r" | sort -u | tr '\n' ' ' | sed 's/ $//') | $(awk 'NF == 3 && ($2 != 0 || $3 != 0)' <<< "$r" | wc -l)"
  streams "$1"
  assert_eq "$3... its ERROR line names the user and says the writer didn't start" "1" \
    "$(grep -c '^\[clouve-signal\] ERROR: the signal writer didn.t start (it runs as [^ ]*, not root)' <<< "$ERR")"
}
# env_case NAME IMAGE LABEL: the programs case (env.sh) in IMAGE
env_case() {
  local r
  run "$1" "$2" bash /c/env.sh
  if ! ready "$1" ready-env 1; then fail "$3the programs case's start came up"; return; fi
  r="$(ex "$1" 'cat /tmp/env-seen')"
  assert_eq "$3the control: a program the start runs itself gets the three passwords, the odd name's too (the stand-ins see them)" "1" \
    "$(awk '$1 == "rm" && $2 > 3 && $3 == 3 && $4 == 1' <<< "$r" | wc -l)"
  assert_eq "$3signal_start, signal_writer_pids and signal_line start dd, env, find, mkdir, mkfifo, rm, setsid, sleep and timeout, each with PATH alone: no other name, so no password (D503-771, D503-887)" \
    "dd env find mkdir mkfifo rm setsid sleep timeout | 0" \
    "$(awk 'NF == 3 { print $1 }' <<< "$r" | sort -u | tr '\n' ' ' | sed 's/ $//') | $(awk 'NF == 3 && ($2 != 0 || $3 != 0)' <<< "$r" | wc -l)"
  streams "$1"
  assert_eq "$3... and the line the stopped writer took after reaches stdout" "1" \
    "$(count "$OUT" "[clouve-test] a line while the writer is stopped")"
  docker rm -f -v "$RUN-$1" > /dev/null 2>&1
}
check_stdout() {
  local r
  if r="$(stdout_check "$RUN-$1")"; then pass "$2"; else fail "$2"; printf '%s\n' "$r"; fi
}

# base_of APP: the FROM of the app's Dockerfile, or its mirror.gcr.io name when only that is on this machine
base_of() {
  local b
  b="$(sed -n 's/^FROM \([^ ]*\).*/\1/p' "$REPO/apps/$1/image/Dockerfile" | head -n 1)"
  if ! docker image inspect "$b" > /dev/null 2>&1 && [[ "$b" != */* ]] &&
    docker image inspect "mirror.gcr.io/library/$b" > /dev/null 2>&1; then
    b="mirror.gcr.io/library/$b"
  fi
  echo "$b"
}
if [ ${#BASES[@]} -eq 0 ]; then
  for a in moodle odoo owncloud; do BASES+=("$(base_of "$a")"); done
fi

base_case() {
  local img="$1" n="$2" t0 w1 w2 r ms long
  echo "bases: $img"
  if ! docker image inspect "$img" > /dev/null 2>&1; then
    fail "$img is on this machine (docker pull it, or mirror.gcr.io/library/<name> for a Docker Hub one)"
    return
  fi
  run "$n" "$img" bash /c/main.sh
  ready "$n" ready-main 1 || { fail "the case's start came up"; return; }
  streams "$n"
  assert_eq "a signal line reaches stdout and not stderr" "1 0" \
    "$(count "$OUT" "[clouve-test] started") $(count "$ERR" "[clouve-test] started")"
  assert_eq "a plain echo after signal_start, and root's echo to /dev/stdout, land on stderr" "0 1 0 1" \
    "$(count "$OUT" "[clouve-test] a plain echo after signal_start") $(count "$ERR" "[clouve-test] a plain echo after signal_start") $(count "$OUT" "[clouve-test] root to /dev/stdout") $(count "$ERR" "[clouve-test] root to /dev/stdout")"
  assert_eq "a process of www-data's that the start runs writes stderr through its stdout" "0 1" \
    "$(count "$OUT" "[clouve-test] www-data stdout") $(count "$ERR" "[clouve-test] www-data stdout")"
  assert_eq "... and nothing it writes to /dev/stdout or /proc/self/fd/1 reaches stdout" "0" \
    "$(grep -c 'www-data /dev/stdout\|www-data /proc/self/fd/1' <<< "$OUT")"
  r="$(ex "$n" 'cat /tmp/www-data')"
  assert_eq "... it can't open the FIFO (EACCES)" "1" "$(grep -c '^fifo 1: .*Permission denied' <<< "$r")"
  assert_eq "... nor the writer's /proc/<pid>/fd/1 (EACCES)" "1" "$(grep -c '^writer-fd1 1: .*Permission denied' <<< "$r")"
  assert_eq "... and neither of those writes reached stdout" "0" "$(grep -c 'www-data fifo\|www-data writer fd1' <<< "$OUT")"
  assert_eq "... its signal_line, with the writer running, says LOST on stderr, and the line is nowhere else (D503-673)" \
    "1 0 0" "$(count "$ERR" "[clouve-signal] LOST [clouve-test] www-data signal_line") $(count "$ERR" \
    "[clouve-test] www-data signal_line") $(grep -c 'www-data signal_line' <<< "$OUT")"
  w1="$(ex "$n" 'cat /tmp/writer-1 | tr "\n" " "')"
  w2="$(ex "$n" 'cat /tmp/writer-2 | tr "\n" " "')"
  if [[ "$w1" =~ ^[0-9]+\ $ ]] && [ "$w1" = "$w2" ] && [ "$(writers "$n")" = 1 ]; then
    pass "a second signal_start after an exec keeps the one writer (PID $w1)"
  else
    fail "a second signal_start after an exec keeps the one writer (first: $w1, second: $w2, now $(writers "$n"))"
  fi
  assert_eq "... and a line after it reaches stdout" "1" "$(count "$OUT" "[clouve-test] after the second start")"
  check_stdout "$n" "only the writer holds the container's stdout (stdout-check)"
  assert_eq "the writer's environment is empty, where PID 1's has the container's passwords" \
    "writer: | pid 1: CLOUVE_OPS_PASSWORD DB_PASSWORD " "$(environ "$n")"
  env_case "$n-env" "$img" ""

  # From root processes the start didn't run, as a gate step writes
  # shellcheck disable=SC2016  # runs in the container
  ex "$n" 'signal_line "$(printf "[clouve-test] ctl one\ntwo\tthree\033four\177five")"'
  # shellcheck disable=SC2016  # runs in the container
  ex "$n" 'signal_line "[clouve-test] long $(head -c 5000 /dev/zero | tr "\0" x)"'
  # shellcheck disable=SC2016  # runs in the container
  r="$(ex "$n" 'pad="$(head -c 100 /dev/zero | tr "\0" x)"
    for w in 1 2; do ( for i in $(seq 1 200); do signal_line "[clouve-test] w$w $i $pad"; done ) & done; wait' 2>&1)"
  # shellcheck disable=SC2016  # runs in the container
  ex "$n" 'for l in "[limesurvey] a wait line" "[suitecrm] a wait line" "[clouve-start] a gate line" "no tag" \
    "[Clouve] upper case" "[clouve1] a digit" "[clouve-start]no space" " [clouve-test] a space first"; do signal_line "$l"; done'
  streams "$n"
  assert_eq "a line with a newline, a tab, an escape and a DEL arrives as one clean line, on stdout only" "1 1 0 0" \
    "$(count "$OUT" "[clouve-test] ctl onetwothreefourfive") $(grep -c 'ctl one' <<< "$OUT") $(grep -c '^five' <<< "$OUT") $(grep -c 'ctl one' <<< "$ERR")"
  long="$(grep '^\[clouve-test\] long ' <<< "$OUT")"
  assert_eq "a 5000-byte line is cut to 1000 bytes" "1 1000" "$(grep -c '' <<< "$long") ${#long}"
  assert_eq "two writers sending 200 lines each at once: 400 whole lines on stdout, none lost" "400 400 0" \
    "$(grep -cE '^\[clouve-test\] w[12] [0-9]{1,3} x{100}$' <<< "$OUT") $(grep -cE ' w[12] ' <<< "$OUT") $(grep -c LOST <<< "$r")"
  assert_eq "... in order for each writer" "ok" \
    "$(for w in 1 2; do grep -E "^\[clouve-test\] w$w " <<< "$OUT" | cut -d' ' -f3 | tr '\n' ' '; echo; done |
      awk '{ if (NF != 200) bad = 1; for (i = 1; i <= NF; i++) if ($i != i) bad = 1 } END { print bad ? "out of order" : "ok" }')"
  assert_eq "lines with a lower-case tag and a space pass: [limesurvey], [suitecrm], [clouve-start]" "1 1 1" \
    "$(count "$OUT" "[limesurvey] a wait line") $(count "$OUT" "[suitecrm] a wait line") $(count "$OUT" "[clouve-start] a gate line")"
  assert_eq "... any other is dropped, with a note on stderr: no tag, upper case, a digit, no space, a space first" "0 5" \
    "$(grep -cE 'no tag|upper case|a digit|no space|a space first' <<< "$OUT") $(grep -cE '^\[clouve-signal\] a line with no tag was dropped: (no tag|\[Clouve\] upper case|\[clouve1\] a digit|\[clouve-start\]no space| \[clouve-test\] a space first)$' <<< "$ERR")"

  # The writer killed
  # shellcheck disable=SC2016  # runs in the container
  ex "$n" 'kill $(signal_writer_pids)'
  sleep 1
  # shellcheck disable=SC2016  # runs in the container
  r="$(ex "$n" 's=$(date +%s%N); signal_line "[clouve-test] after the kill"; echo "rc $? ms $((($(date +%s%N) - s) / 1000000))"
    _signal_alive && echo alive || echo "no reader"; [ -p "$SIGNAL_FIFO" ] && echo fifo' 2> "$H/err-$n")"
  ms="$(sed -n 's/^rc 0 ms \([0-9]*\)$/\1/p' <<< "$r")"
  if [ -n "$ms" ] && ((ms <= 2000)); then pass "the writer killed: signal_line returns 0 within 2 s ($ms ms)"; else
    fail "the writer killed: signal_line returns 0 within 2 s ($(head -n 1 <<< "$r"))"; fi
  assert_eq "... says LOST on stderr" "[clouve-signal] LOST [clouve-test] after the kill" "$(cat "$H/err-$n")"
  streams "$n"
  assert_eq "... and writes nothing to stdout" "0" "$(grep -c 'after the kill' <<< "$OUT")"
  assert_eq "... and the FIFO is left there with no reader, as a docker restart finds it" "no reader|fifo" \
    "$(tail -n 2 <<< "$r" | tr '\n' '|' | sed 's/|$//')"
  if stdout_check "$RUN-$n" > /dev/null; then fail "... and stdout-check fails with no writer"; else
    pass "... and stdout-check fails with no writer"; fi

  # docker restart, first with the writer gone, then with it alive (NEXT-60)
  for t0 in "with the writer gone" "with the writer alive"; do
    docker restart -t 2 "$RUN-$n" > /dev/null
    if ! ready "$n" ready-main "$([ "$t0" = "with the writer gone" ] && echo 2 || echo 3)"; then
      fail "a docker restart $t0: the start comes up"
      continue
    fi
    ex "$n" 'signal_line "[clouve-test] after a restart"'
    streams "$n"
    assert_eq "a docker restart $t0: exactly one writer, and lines arrive" "1 $([ "$t0" = "with the writer gone" ] && echo 1 || echo 2)" \
      "$(writers "$n") $(count "$OUT" "[clouve-test] after a restart")"
    check_stdout "$n" "... and only it holds stdout (stdout-check)"
  done
  docker rm -f -v "$RUN-$n" > /dev/null 2>&1

  run "$n-leak" "$img" bash /c/leak.sh
  if ready "$n-leak" ready-leak 1; then
    if r="$(stdout_check "$RUN-$n-leak")"; then fail "stdout-check fails when processes kept a copy of stdout"
    else pass "stdout-check fails when processes kept a copy of stdout"; fi
    assert_eq "... naming the writer's extra file, PID 1, the sleep and the sleep named tini that isn't PID 1" "1 1 1 1" \
      "$(grep -c 'the writer .* has these files open: 0 1 2 7 ' <<< "$r") $(grep -c 'process 1 (sleep) holds' <<< "$r") $(grep -cE 'process [0-9]+ \(sleep\) holds' <<< "$r" | awk '{ print ($1 >= 2) ? 1 : 0 }') $(grep -cE 'process [0-9]+ \(tini\) holds' <<< "$r")"
  else
    fail "the leak case's start came up"
  fi
  docker rm -f -v "$RUN-$n-leak" > /dev/null 2>&1

  local got=0
  for _ in {1..20}; do
    r="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --name "$RUN-$n-exit" --network none -u 0 \
      -v "$H:/c:ro" --entrypoint bash "$img" /c/exit.sh 2> /dev/null)"
    [ "$r" != "[clouve-test] the last line, with 1 writer" ] || got=$((got + 1))
  done
  assert_eq "20 starts that write a line and end at once: every line reaches stdout, each start with its writer found" \
    "20" "$got"

  # signal_start's wait (D503-671): a stand-in signal_writer_pids that finds nothing for its first FIND calls (0: never)
  # and the writer after; signal_start's stdout is stderr once it moves it, so the counts come out there
  # shellcheck disable=SC2016  # runs in the container
  r="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --name "$RUN-$n-wait" --network none -u 0 \
    -v "$H:/c:ro" --entrypoint bash "$img" -c '
    . /c/clouve-signal.sh
    for find in 5 0; do
      rm -rf /run/clouve-signal; echo 0 > /tmp/calls
      signal_writer_pids() {
        local c; c=$(($(cat /tmp/calls) + 1)); echo "$c" > /tmp/calls
        if ((find > 0 && c > find)); then echo 1; fi
      }
      t0=${EPOCHREALTIME/./}; signal_start; t1=${EPOCHREALTIME/./}
      echo "wait-$find $(cat /tmp/calls) $(( (t1 - t0) / 1000 ))" >&2
    done' 2>&1)"
  assert_eq "signal_start waits for its writer: a writer found at the 6th look, and it returns right then (D503-671)" \
    "6" "$(sed -n 's/^wait-5 \([0-9]*\) .*/\1/p' <<< "$r")"
  ms="$(sed -n 's/^wait-0 [0-9]* \([0-9]*\)$/\1/p' <<< "$r")"
  assert_eq "... a writer never found: 100 looks, and it returns after about 2 s, not before" "100 yes" \
    "$(sed -n 's/^wait-0 \([0-9]*\) .*/\1/p' <<< "$r") $([[ "$ms" =~ ^[0-9]+$ ]] && ((ms >= 1900 && ms < 60000)) && echo yes || echo "no ($ms ms)")"
}

app_case() {
  local a="$1" img="${IMAGE[$1]}" r
  if ! docker image inspect "$img" > /dev/null 2>&1; then
    fail "$a: $img is on this machine (./build.sh $a first, or --image $a=<ref>)"
    return
  fi
  if [ "$a" = odoo ]; then
    run "app-$a" "$img" /usr/bin/tini -- bash /c/app.sh
  else
    run "app-$a" "$img" bash /c/app.sh
  fi
  ready "app-$a" ready-app 1 || { fail "$a: the case's start came up"; return; }
  streams "app-$a"
  assert_eq "$a: signal_start twice keeps one writer, and a line reaches stdout and not stderr" "1 1 0" \
    "$(writers "app-$a") $(count "$OUT" "[clouve-test] in the image") $(count "$ERR" "[clouve-test] in the image")"
  if [ "$a" = odoo ]; then
    check_stdout "app-$a" "$a: only the writer holds stdout, and tini as PID 1 (stdout-check)"
  else
    check_stdout "app-$a" "$a: only the writer holds stdout (stdout-check)"
  fi
  assert_eq "$a: the writer's environment is empty" "writer: | pid 1: CLOUVE_OPS_PASSWORD DB_PASSWORD " \
    "$(environ "app-$a")"
  r="$(docker exec -u 0 "$RUN-app-$a" sh -c 'dd --version | head -n 1; for c in timeout setsid env mkfifo find; do command -v "$c" > /dev/null && echo "$c"; done' 2>&1)"
  # shellcheck disable=SC2001  # one line of several
  assert_eq "$a: GNU dd, timeout, setsid, env, mkfifo and find" "dd (coreutils)|timeout|setsid|env|mkfifo|find" \
    "$(sed 's/^\(dd (coreutils)\).*/\1/' <<< "$r" | tr '\n' '|' | sed 's/|$//')"
  docker rm -f -v "$RUN-app-$a" > /dev/null 2>&1
  env_case "app-$a-env" "$img" "$a: "
  env33_case "app-$a-env33" "$img" "$a: "
}

for c in "${CASES[@]}"; do
  case "$c" in
    bases) i=0; for b in "${BASES[@]}"; do base_case "$b" "base$i"; i=$((i + 1)); done ;;
    apps) echo "apps"; for a in "${APPS[@]}"; do app_case "$a"; done ;;
  esac
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%bAll signal writer checks passed.%b\n' "$GREEN" "$NC"
else
  printf '%bSome signal writer checks failed.%b\n' "$RED" "$NC"
  exit 1
fi
