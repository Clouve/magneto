#!/bin/bash
# tests/lib/apache-ready.sh's apache_ready CONTAINER [SECONDS] (release 5.0.3, F-KIT-7): the one rule the tests use for
# "Apache serves" now that the images' PID 1 changes. Up to 5.0.2 Apache is PID 1. From 5.0.3 tini is PID 1, the start-up
# is its child, and the start-up becomes Apache, so Apache serves when a process of root's whose parent is PID 1 is
# apache2. Each case runs in php:8.3-apache with no network:
#   1. today's shape: the image's own Apache as PID 1;
#   2. the new shape: a stand-in tini (bash under that name) as PID 1, and the image's Apache as its child;
#   3. shapes where neither holds, where the helper keeps looking for the whole wait and then returns 1:
#      - tini as PID 1 and a process of www-data's named apache2 whose parent is PID 1 (an orphan's parent is PID 1
#        under tini, and www-data could leave one);
#      - tini as PID 1 and a process of root's named apache2 whose parent isn't PID 1;
#      - a shell as PID 1 (a start-up before it becomes Apache) with a child of root's named apache2;
#      - tini as PID 1 and no apache2 at all;
#   4. Apache that starts during the wait: the helper returns 0 once it serves, not before;
#   5. a container that stops during the wait, and one that isn't there: status 2 at once.
# APACHE_READY_LOOK, run by the container's own sh (as a loop inside the container does), finds the same Apache.
# A wait of 0 seconds is one look. APACHE_PID is the serving Apache's PID (1 in today's shape, tini's apache2 child in
# the new one), and empty after a status of 1 or 2. Needs Docker and php:8.3-apache (pulled when missing).
#
# Usage: bash tests/apache-ready.test.sh
#   APACHE_READY_TEST_PREFIX names this run's containers (default apready-t-<pid>-).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/apache-ready.sh
. "$SCRIPT_DIR/lib/apache-ready.sh"
PREFIX="${APACHE_READY_TEST_PREFIX:-apready-t-$$-}"
IMAGE=php:8.3-apache
WAIT=4   # seconds of a wait that must run out

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'
FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=1; }
assert_eq() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; fi
}

WORK="$(mktemp -d)"
cleanup() {
  local ids
  mapfile -t ids < <(command docker ps -aq --filter "name=^$PREFIX")
  [ "${#ids[@]}" -eq 0 ] || command docker rm -f -v "${ids[@]}" >/dev/null 2>&1
  rm -rf "${WORK:?}"
}
trap cleanup EXIT

# The test counts the helper's looks through its `docker inspect` calls: one after each look that finds no Apache.
docker() {
  if [ "${1:-}" = inspect ] && [ -n "${LOOKS_FILE:-}" ]; then echo x >> "$LOOKS_FILE"; fi
  command docker "$@"
}
looks() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

docker image inspect "$IMAGE" >/dev/null 2>&1 || command docker pull -q "$IMAGE" >/dev/null || {
  echo "$IMAGE could not be pulled"; exit 1; }

# run NAME SCRIPT: a container of the image whose PID 1 runs SCRIPT with sh. Inside SCRIPT, /tmp/tini is bash under
# that name, and /tmp/apache2 is sleep under that name (a process named apache2 that isn't Apache).
run() {
  command docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --network none --name "$PREFIX$1" \
    --entrypoint sh "$IMAGE" -c "cp /bin/bash /tmp/tini && cp /bin/sleep /tmp/apache2 && $2" >/dev/null
}
# shape NAME: PID 1's name, then "name:uid:parent" for each process named apache2, sorted (what the case set up).
shape() {
  # shellcheck disable=SC2016  # the script is for the sh in the container
  command docker exec "$PREFIX$1" sh -c 'cat /proc/1/comm
    for d in /proc/[0-9]*; do
      [ "$(cat "$d/comm" 2>/dev/null)" = apache2 ] || continue
      u=$(awk "/^Uid:/{print \$2}" "$d/status" 2>/dev/null); p=$(awk "{print \$4}" "$d/stat" 2>/dev/null)
      echo "apache2:$u:$p"
    done | sort -u' 2>/dev/null | paste -sd ' '
}
# root_child NAME: the PIDs of the processes of root's named apache2 whose parent is PID 1.
root_child() {
  # shellcheck disable=SC2016  # the script is for the sh in the container
  command docker exec "$PREFIX$1" sh -c 'for d in /proc/[0-9]*; do
      [ "$(cat "$d/comm" 2>/dev/null)" = apache2 ] || continue
      [ "$(awk "/^Uid:/{print \$2}" "$d/status" 2>/dev/null)" = 0 ] && [ "$(awk "{print \$4}" "$d/stat" 2>/dev/null)" = 1 ] &&
        echo "${d#/proc/}"
    done' 2>/dev/null | paste -sd ' '
}
# settle NAME TEXT: waits (up to 30 s) until the shape starts with TEXT, so a case judges what it set up.
settle() {
  local i
  for ((i = 0; i < 150; i++)); do
    [[ "$(shape "$1")" == "$2"* ]] && return 0
    sleep 0.2
  done
  return 1
}
# timed NAME SECONDS: runs apache_ready on the container; prints "status seconds".
timed() {
  local start=$SECONDS rc
  apache_ready "$PREFIX$1" "$2"
  rc=$?
  echo "$rc $((SECONDS - start))"
}

echo "1. Today's shape: Apache is PID 1"
command docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --network none --name "${PREFIX}today" "$IMAGE" >/dev/null
apache_ready "${PREFIX}today" 60
assert_eq "apache_ready waits for Apache as PID 1 and returns 0" "0" "$?"
assert_eq "APACHE_PID is 1" "1" "$APACHE_PID"
assert_eq "the case is today's shape (PID 1 is apache2)" "apache2" "$(shape today | cut -d' ' -f1)"
apache_ready "${PREFIX}today" 0
assert_eq "a wait of 0 seconds is one look, and finds it" "0" "$?"

echo "2. The new shape: tini is PID 1, and Apache of root's is its child"
run tini 'exec /tmp/tini -c "apache2-foreground & wait"'
apache_ready "${PREFIX}tini" 60
assert_eq "apache_ready waits for Apache under tini and returns 0" "0" "$?"
pid="$APACHE_PID"
assert_eq "APACHE_PID is tini's apache2 child of root's" "$(root_child tini)" "$pid"
assert_eq "the look run inside the container (APACHE_READY_LOOK, for loops there) prints the same PID" "$pid" \
  "$(command docker exec -e "T_LOOK=$APACHE_READY_LOOK" "${PREFIX}tini" sh -c 'sh -c "$T_LOOK"' 2>/dev/null)"
s="$(shape tini)"
assert_eq "the case is the new shape (tini, then apache2 of root's whose parent is PID 1)" "tini apache2:0:1" \
  "$(cut -d' ' -f1-2 <<< "$s")"

echo "3. Shapes where Apache doesn't serve: the helper keeps looking, then returns 1"
# shellcheck disable=SC2016  # the scripts are for the sh in the container
run orphan 'exec /tmp/tini -c "setpriv --reuid=33 --regid=33 --clear-groups /tmp/apache2 infinity & wait"'
run grandchild 'exec /tmp/tini -c "sh -c \"/tmp/apache2 infinity; :\" & wait"'
run shell 'exec /bin/bash -c "/tmp/apache2 infinity & wait"'
run none 'exec /tmp/tini -c "sleep infinity & wait"'
settle orphan "tini apache2:33:1" || fail "the orphan case set up its shape"
assert_eq "the orphan case: tini, and apache2 of www-data's whose parent is PID 1" "tini apache2:33:1" "$(shape orphan)"
settle grandchild "tini apache2:0:" || fail "the grandchild case set up its shape"
gs="$(shape grandchild)"
if [[ "$gs" =~ ^tini\ apache2:0:([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" != 1 ]; then
  pass "the grandchild case: tini, and apache2 of root's whose parent isn't PID 1"
else
  fail "the grandchild case: tini, and apache2 of root's whose parent isn't PID 1 (got: $gs)"
fi
settle shell "bash apache2:0:1" || fail "the shell case set up its shape"
assert_eq "the shell case: bash as PID 1, and apache2 of root's whose parent is PID 1" "bash apache2:0:1" "$(shape shell)"
settle none "tini" || fail "the no-Apache case set up its shape"
assert_eq "the no-Apache case: tini, and no apache2" "tini" "$(shape none)"
for c in orphan grandchild shell none; do
  LOOKS_FILE="$WORK/looks-$c"
  read -r rc took <<< "$(timed "$c" "$WAIT")"
  n="$(looks "$LOOKS_FILE")"
  LOOKS_FILE=
  assert_eq "$c: apache_ready returns 1 when the wait runs out" "1" "$rc"
  APACHE_PID=stale
  apache_ready "$PREFIX$c" 0
  assert_eq "$c: one look (a wait of 0 seconds) returns 1, and APACHE_PID is empty" "1 " "$? $APACHE_PID"
  if [ "$took" -ge "$WAIT" ] && [ "$n" -ge 2 ]; then
    pass "$c: it looked for the whole wait ($n looks in $took s)"
  else
    fail "$c: it looked for the whole wait (got $n looks in $took s, wait $WAIT s)"
  fi
done

echo "4. Apache that starts during the wait"
run late 'exec /tmp/tini -c "until [ -e /tmp/go ]; do sleep 0.2; done; apache2-foreground & wait"'
LOOKS_FILE="$WORK/looks-late"
( apache_ready "${PREFIX}late" 60; echo "$? $APACHE_PID" > "$WORK/late.rc" ) &
job=$!
for ((i = 0; i < 300 && $(looks "$LOOKS_FILE") < 2; i++)); do sleep 0.1; done
if [ "$(looks "$LOOKS_FILE")" -ge 2 ] && kill -0 "$job" 2>/dev/null && [ ! -e "$WORK/late.rc" ]; then
  pass "it is still waiting after two looks with no Apache"
else
  fail "it is still waiting after two looks with no Apache (looks: $(looks "$LOOKS_FILE"))"
fi
command docker exec "${PREFIX}late" touch /tmp/go
wait "$job"
LOOKS_FILE=
read -r rc pid < "$WORK/late.rc"
assert_eq "it returns 0 once Apache serves" "0" "$rc"
assert_eq "and Apache does serve then (tini, then apache2 of root's whose parent is PID 1)" "tini apache2:0:1" \
  "$(shape late | cut -d' ' -f1-2)"
assert_eq "APACHE_PID is that Apache's" "$(root_child late)" "$pid"

echo "5. A container that stops during the wait, and one that isn't there"
run stops 'exec /tmp/tini -c "until [ -e /tmp/stop ]; do sleep 0.2; done"'
LOOKS_FILE="$WORK/looks-stops"
( s=$SECONDS; apache_ready "${PREFIX}stops" 60; echo "$? $((SECONDS - s))" > "$WORK/stops.rc" ) &
job=$!
for ((i = 0; i < 300 && $(looks "$LOOKS_FILE") < 2; i++)); do sleep 0.1; done
command docker exec "${PREFIX}stops" touch /tmp/stop
wait "$job"
LOOKS_FILE=
read -r rc took < "$WORK/stops.rc"
assert_eq "apache_ready returns 2 when the container stops" "2" "$rc"
if [ "$took" -lt 30 ]; then pass "and doesn't wait out the rest ($took s of 60)"; else fail "and doesn't wait out the rest ($took s of 60)"; fi
APACHE_PID=stale
apache_ready "${PREFIX}not-there" 30
assert_eq "apache_ready returns 2 for a container that isn't there, and APACHE_PID is empty" "2 " "$? $APACHE_PID"

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sapache_ready checks passed.%s\n' "$GREEN" "$RESET"
  exit 0
fi
printf '%sapache_ready checks failed.%s\n' "$RED" "$RESET"
exit 1
