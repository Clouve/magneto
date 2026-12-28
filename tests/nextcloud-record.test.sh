#!/bin/bash
# ============================================================================
# Where Nextcloud keeps the install gate's record, and its move there (release 5.0.6, D506-120)
# ============================================================================
# Nextcloud's own check of its files (occ integrity:check-core, the admin's overview) ends with an exception at a folder
# that www-data can't read. The record's folder is root's alone, so it has a name that the check leaves out,
# _oc_upgrade, and a start moves the .clouve-state of an image from before 5.0.6 there (nc_move_old_record in
# installer/install-record.sh).
#
# move    the function alone, from this checkout, in the image's base with no network. Every record that can be in either folder, or
#         in both with either one written last: what counts afterwards, one folder of root's with mode 700, nothing under the
#         old name. The same with the start killed before each program that the move runs, and with what such a start left.
#         One old folder: the gate decides the same as it does under the old name, for every record, site and database.
#         A link, a file, www-data's folder or another mode at either name is moved aside and never read. A step that
#         fails ends the start.
# new     a new site: the check finds nothing and names a changed and an added file, the overview has no complaint, and
#         no address reads the record.
# old     a site that --image nextcloud-old's image (5.0.5's) installed: the check fails there. A start here that can't move
#         the record ends there and changes nothing. The next one moves it, times kept, before it looks whether it needs the
#         set-up page, and the check passes. Back on the old image the site serves, and forward again.
# stop    that image's site with version.php gone: stopped here, on the old image and here again, where the repair still
#         works, because the record that the first install finished came through.
# cut     a first install that the old image began and didn't end, begun again here and cut off again: the old image stops
#         on it and changes nothing, and this image goes on with it.
#
# Usage: bash tests/nextcloud-record.test.sh [--image <name>=<ref>]... [move|new|old|stop|cut]...
#   <name>: nextcloud, nextcloud-mariadb; default r0.clv.zone/e2eorg/<name>:latest (./build.sh nextcloud). nextcloud-old, an
#   image from 5.0.3 to 5.0.5, has no default: old, stop and cut need it and are left out without it.
#   move needs neither, only the image that the Dockerfile's FROM names. The cases run side by side, in about 1 minute.
#   Names start with ${NC_RECORD_TEST_PREFIX:-nc-record}-<pid>; the run removes everything it made. Needs Docker.
# Exit status: 0 when every check passes, 1 when one fails, 2 when it can't run (no Docker or image).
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
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == *=?* && -n "${IMG[${2%%=*}]+x}" ]] || { echo "--image takes <name>=<ref>, with a name above" >&2; exit 2; }
      IMG[${2%%=*}]="${2#*=}"
      shift ;;
    move | new | old | stop | cut) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/Needs Docker\.$/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(move new old stop cut)
docker info > /dev/null 2>&1 || { echo "This test needs Docker." >&2; exit 2; }

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "${2:0:400}" "${3:0:400}"; fi; }

PREFIX="${NC_RECORD_TEST_PREFIX:-nc-record}-$$"
cpus=() # with HOG_CPUSET set, every container runs on those cores alone (a run under load)
[ -z "${HOG_CPUSET:-}" ] || cpus=(--cpuset-cpus="$HOG_CPUSET")
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local c
  for c in new old stop cut; do
    docker rm -f "$PREFIX-$c-app" "$PREFIX-$c-db" > /dev/null 2>&1
    docker volume rm -f "$PREFIX-$c-v" "$PREFIX-$c-db_data" > /dev/null 2>&1
  done
  docker rm -f "$PREFIX-move" > /dev/null 2>&1
  rm -rf -- "$WORK"
}
trap cleanup EXIT
rand() { od -An -N10 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-$(rand)" ROOT_PW="root-$(rand)"
(umask 077
printf '%s\n' NEXTCLOUD_DB_HOST=127.0.0.1 NEXTCLOUD_DB_NAME=nextcloud NEXTCLOUD_DB_USER=nextcloud "NEXTCLOUD_DB_PASSWORD=$DB_PW" \
  NEXTCLOUD_URL=http://localhost NEXTCLOUD_ADMIN_USER=recordadmin NEXTCLOUD_ADMIN_EMAIL=admin@example.test \
  "NEXTCLOUD_ADMIN_PASSWORD=Aa1!-$(rand)" "CLOUVE_OPS_PASSWORD=ops-$(rand)" > "$WORK/app.env"
printf '%s\n' MYSQL_DATABASE=nextcloud MYSQL_USER=nextcloud "MYSQL_PASSWORD=$DB_PW" "MYSQL_ROOT_PASSWORD=$ROOT_PW" > "$WORK/db.env")

# ============================================================================
# move: the function alone
# ============================================================================
mkdir "$WORK/kit" "$WORK/kit/bin"
# Every program that changes something on the volume goes through this shim. With CUT=<n> the start is killed right before
# the n-th one runs, so CUT=1, 2, 3... are all the moments between two changes; with FAIL=<n> the n-th one fails instead.
cat > "$WORK/kit/bin/shim" <<'SH'
#!/bin/bash
me="${0##*/}"
if [ -n "${COUNT:-}" ] && { [ "$me" != dd ] || [[ "$*" == *of=* ]]; }; then
  echo x >> "$COUNT"
  n="$(wc -l < "$COUNT")"
  if [ "$n" = "${CUT:-}" ]; then kill -KILL "$START"; sleep 0.05; exit 137; fi
  if [ "$n" = "${FAIL:-}" ]; then exit 1; fi
fi
exec "/usr/bin/$me" "$@"
SH
for n in mv rm dd mkdir; do cp "$WORK/kit/bin/shim" "$WORK/kit/bin/$n"; done
cat > "$WORK/kit/one" <<'SH'
#!/bin/bash
# one TOP DO: a start's own shell, as entrypoint.sh has it: the gate, the record's functions, and DO
set -eu
export START=$$
. /i/install-gate.sh
. /i/install-record.sh
GATE_APP=nextcloud GATE_TITLE=Nextcloud GATE_TOP="$1" GATE_VOLUMES=("$1")
if [ "$2" = move ]; then
  nc_move_old_record || exit 1
  exit 0
fi
# decide under the name $2, with a site ($3: 0 installed, 1 not) and a database ($4: 0 empty, 1 not, 2 no answer) that are made up
# (names of their own: gate_decide has a db and an inst, which its functions would see)
name="$2" made_up_site="$3" made_up_db="$4"
gate_app_installed() { return "$made_up_site"; }
gate_db_empty() { return "$made_up_db"; }
if [ "$name" = _oc_upgrade ]; then nc_move_old_record > /dev/null || exit 1; else GATE_STATE_NAME="$name"; fi
r=0
gate_decide > /dev/null 2>&1 || r=$?
echo "$r ${GATE_DECISION:-none} $(cd "$1/$GATE_STATE_NAME" 2>/dev/null && ls | tr '\n' ' ')"
SH
cat > "$WORK/kit/move.sh" <<'SH'
#!/bin/bash
# In the container: prints one line for each thing that is wrong, and one "done <what> <how many>" line at the end of a part
set -u
part="$1"
T1=2026-12-01T01:00:00Z T2=2026-12-02T02:00:00Z
NEW=_oc_upgrade OLD=.clouve-state
export PATH="/kit/bin:$PATH"
work="$(/usr/bin/mktemp -d)"
# put TOP NAME FILES TIME: a record with FILES (i installed, g installing, l last-good, n a note; - for an empty folder; none
# when FILES is empty), each holding TIME, its folder last written at TIME
put() {
  local d="$1/$2" f
  [ -n "$3" ] || return 0
  /usr/bin/mkdir -m 700 "$d"
  for f in $(sed 's/./& /g' <<< "$3"); do
    case "$f" in i) echo "$4" > "$d/installed" ;; g) echo "$4" > "$d/installing" ;; l) echo "$4" > "$d/last-good" ;;
      n) printf 'reason=x\nsince=%s\nkind=repair\n' "$4" > "$d/needs-attention" ;; esac
  done
  touch -d "$4" "$d"
}
fresh() { /usr/bin/rm -rf "$work/top"; /usr/bin/mkdir "$work/top"; chown www-data "$work/top"; : > "$work/n"; }
# state TOP: every entry of the top folder, and what the record holds, with the time in each file
state() {
  (cd "$1" && for e in $(ls -A); do printf '%s:%s ' "$e" "$(stat -c %u:%a "$e")"; done
  cd "$NEW" 2>/dev/null && for f in $(ls -A); do
    case "$f" in .installed.* | .installing.* | .last-good.*) continue ;; esac  # a write that was cut off
    printf '%s=%s ' "$f" "$([ -f "$f" ] && grep -oE '2026-12-0[12]' "$f" | tail -c 2)"; done)
}
# want NEWFILES OLDFILES LAST: what has to count. LAST is new or old; the record of new has T1 or T2 by it.
want() {
  local n="$1" o="$2" last="$3" l e lt et out="" d="" dt
  [ -n "$n" ] || last=old
  if [ "$last" = new ]; then l="$n" e="$o"; else l="$o" e="$n"; fi
  if [ -n "$n" ]; then lt=2 et=1; else lt=2 et=2; fi
  if [[ "$l" == *[ig]* ]]; then
    [[ "$l" != *i* ]] || out+="installed=$lt "
    [[ "$l" != *g* ]] || out+="installing=$lt "
  elif [[ "$e" == *i* ]]; then out+="installed=$et "
  elif [[ "$e" == *g* ]]; then out+="installing=$et "; fi
  if [[ "$l" == *l* ]]; then out+="last-good=$lt "; elif [[ "$e" == *l* ]]; then out+="last-good=$et "; fi
  [[ "$l" != *n* ]] || out+="needs-attention=$lt "
  echo "$NEW:0:700 $out"
}
ALL=(- i g l n ig il in gl gn ln igl ign iln gln igln)
count=0
bad() { echo "WRONG $*"; }
make() { # make NEWFILES OLDFILES LAST
  fresh
  if [ "$3" = new ]; then put "$work/top" $NEW "$1" $T2; put "$work/top" $OLD "$2" $T1
  else put "$work/top" $NEW "$1" $T1; put "$work/top" $OLD "$2" $T2; fi
}
case "$part" in
  every) # every record in one folder or both
    for o in "${ALL[@]}"; do for n in "" "${ALL[@]}"; do for last in old new; do
      [ -n "$n" ] || [ "$last" = old ] || continue
      make "$n" "$o" "$last"
      out="$(/kit/one "$work/top" move 2>&1)" || bad "new '$n' old '$o' last $last: status $?"
      got="$(state "$work/top")"; w="$(want "$n" "$o" "$last")"
      [ "$got" = "$w" ] || bad "new '$n' old '$o' last $last: wanted $w, got $got"
      [ "$(grep -c '^\[clouve-start\] Moved the record' <<< "$out") $(wc -l <<< "$out")" = "1 1" ] || bad "new '$n' old '$o': it said $out"
      count=$((count + 1))
    done; done; done ;;
  cuts) # the same, killed before each change; then the next start. A cut may never leave less than the whole, so the end is the same
    for pair in "|igl|old" "|gn|old" "il|il|old" "il|n|old" "iln|n|old" "igl|n|old" "g|n|old" "gn|i|old" "g|il|old" "il|g|old" "ign|l|old" \
      "il|-|old" "n|il|old" "l|g|old" "il|g|new" "g|i|new" "n|il|new" "n|gl|new" "il|iln|new" "-|igl|new"; do
      IFS='|' read -r n o last <<< "$pair"
      w="$(want "$n" "$o" "$last")"
      for ((cut = 1; cut < 30; cut++)); do
        make "$n" "$o" "$last"
        rc=0; { COUNT="$work/n" CUT=$cut /kit/one "$work/top" move > /dev/null; } 2> /dev/null || rc=$?
        [ "$(wc -l < "$work/n")" -ge "$cut" ] || break
        [ "$rc" = 137 ] || bad "$pair cut $cut: the start wasn't killed (status $rc)"
        [ -e "$work/top/$OLD" ] || [ -e "$work/top/$NEW" ] || bad "$pair cut $cut: no record is left"
        # cut a second time, at the first change of the next start, and then let one through
        : > "$work/n"; { COUNT="$work/n" CUT=1 /kit/one "$work/top" move > /dev/null; } 2> /dev/null
        /kit/one "$work/top" move > /dev/null 2>&1 || bad "$pair cut $cut: the next start fails"
        got="$(state "$work/top")"
        [ "$got" = "$w" ] || bad "$pair cut $cut: wanted $w, got $got"
        count=$((count + 1))
      done
      [ "$cut" -gt 2 ] || bad "$pair: the shims saw $cut changes"
    done ;;
  fails) # each program that changes something fails once: the start ends with one line, and the next one gets there
    for pair in "|il|old" "il|n|old" "g|n|old" "il|il|new" "n|il|new"; do
      IFS='|' read -r n o last <<< "$pair"
      w="$(want "$n" "$o" "$last")"
      for ((f = 1; f < 30; f++)); do
        make "$n" "$o" "$last"
        rc=0; out="$(COUNT="$work/n" FAIL=$f /kit/one "$work/top" move 2>&1)" || rc=$?
        [ "$(wc -l < "$work/n")" -ge "$f" ] || break
        [ "$rc $(grep -c "^\[clouve-start\] ERROR: can't move the record of Nextcloud's install" <<< "$out")" = "1 1" ] || bad "$pair fail $f: status $rc, $out"
        /kit/one "$work/top" move > /dev/null 2>&1 || bad "$pair fail $f: the next start fails"
        [ "$(state "$work/top")" = "$w" ] || bad "$pair fail $f: wanted $w, got $(state "$work/top")"
        count=$((count + 1))
      done
      [ "$f" -gt 2 ] || bad "$pair: the shims saw $f changes"
    done ;;
  decide) # one old folder: the same decision, status and files as under the old name
    res=() seen=""
    for o in "" "${ALL[@]}"; do for site in 0 1; do for db in 0 1 2; do for other in no yes; do
      for name in $OLD $NEW; do
        fresh; put "$work/top" $OLD "$o" $T2; [ "$other" = no ] || echo x > "$work/top/index.php"
        res[${#res[@]}]="$(/kit/one "$work/top" "$name" "$site" "$db" 2>&1)"
      done
      [ "${res[0]}" = "${res[1]}" ] || bad "record '$o' site $site database $db other files $other: ${res[0]} under the old name, ${res[1]} now"
      seen+=" ${res[1]%% *}$(cut -d' ' -f2 <<< "${res[1]}") "
      res=(); count=$((count + 1))
    done; done; done; done
    echo "decisions $(tr ' ' '\n' <<< "$seen" | grep . | sort -u | tr '\n' ' ')" ;;
  aside) # what isn't root's folder with mode 700 is never read
    chk() { # chk WHAT WANT
      local got rc=0 out
      out="$(/kit/one "$work/top" move 2>&1)" || rc=$?
      got="$rc $(ls -A "$work/top" | sed -E 's/aside-[0-9TZ]+-[0-9]+/aside/' | LC_ALL=C sort | tr '\n' ' ')$(ls "$work/top/$NEW" 2>/dev/null | tr '\n' ' ')$(grep -c "WARNING: .* isn't a folder of root's with mode 700, so it is moved aside" <<< "$out")"
      [ "$got" = "$2" ] || bad "$1: wanted $2, got $got"
      count=$((count + 1))
    }
    fresh; chk "nothing there" "0 0"
    fresh; put "$work/top" $NEW il $T1; chk "the new folder alone" "0 $NEW installed last-good 0"
    [ "$(stat -c %Y "$work/top/$NEW")" = "$(date -d $T1 +%s)" ] || bad "the new folder alone was written"
    fresh; put "$work/top" $OLD i $T1; chown www-data "$work/top/$OLD"; chk "www-data's folder at the old name" "0 $OLD.aside 1"
    fresh; put "$work/top" $OLD i $T1; chmod 755 "$work/top/$OLD"; chk "root's folder with mode 755 at the old name" "0 $OLD.aside 1"
    fresh; echo x > "$work/top/$OLD"; chk "a file at the old name" "0 $OLD.aside 1"
    fresh; put "$work/top" real i $T1; ln -s real "$work/top/$OLD"; chk "a link to root's folder at the old name" "0 $OLD.aside real 1"
    fresh; ln -s nowhere "$work/top/$OLD"; chk "a link to nothing at the old name" "0 $OLD.aside 1"
    fresh; put "$work/top" $NEW il $T1; ln -s $NEW "$work/top/$OLD"; chk "a link at the old name to the new folder" "0 $OLD.aside $NEW installed last-good 1"
    fresh; put "$work/top" $OLD i $T1; put "$work/top" $NEW g $T2; chown www-data "$work/top/$NEW"
    chk "www-data's folder at the new name" "0 $NEW $NEW.aside installed 1"
    fresh; put "$work/top" $OLD i $T1; put "$work/top" real g $T2; ln -s real "$work/top/$NEW"
    chk "a link at the new name" "0 $NEW $NEW.aside real installed 1"
    [ "$(ls "$work/top/real")" = installing ] || bad "a link at the new name was followed"
    fresh; put "$work/top" $OLD i $T1; echo x > "$work/top/$NEW"; chk "a file at the new name" "0 $NEW $NEW.aside installed 1"
    fresh; put "$work/top" $OLD i $T1; put "$work/top" $NEW g $T2; chmod 755 "$work/top/$NEW"
    chk "root's folder with mode 755 at the new name" "0 $NEW $NEW.aside installed 1"
    fresh; put "$work/top" $OLD i $T1; ln -s nowhere "$work/top/$NEW"; chk "a link to nothing at the new name" "0 $NEW $NEW.aside installed 1"
    fresh; put "$work/top" $OLD i $T1; /usr/bin/mkdir "$work/out"; echo keep > "$work/out/f"; ln -s "$work/out" "$work/top/$OLD/.older"
    put "$work/top" $NEW l $T1; touch -d $T2 "$work/top/$OLD"; chk "a link inside the record" "0 $NEW installed last-good 0"
    [ "$(cat "$work/out/f")" = keep ] || bad "a link inside the record was followed" ;;
  left) # what a cut start left inside, .older with files in it, and two folders with the same time
    older() { put "$work/top/$1" .older il $T1; touch -d "$2" "$work/top/$1"; }
    for n in il g n ""; do for o in il g n ""; do for last in old new same; do
      [ -n "$n$o" ] || continue
      for where in $NEW $OLD; do
        fresh; t1=$T1 t2=$T2; [ "$last" = old ] || { t1=$T2 t2=$T1; }; [ "$last" != same ] || t2=$T2
        put "$work/top" $NEW "$n" $t1; put "$work/top" $OLD "$o" $t2
        [ ! -d "$work/top/$where" ] || older "$where" "$([ "$where" = $NEW ] && echo $t1 || echo $t2)"
        /kit/one "$work/top" move > /dev/null 2>&1 || bad "left-over in $where, new '$n' old '$o' last $last: status $?"
        got="$(state "$work/top" | sed 's/=[12]/=/g')"; w="$(want "$n" "$o" "${last/same/old}" | sed 's/=[12]/=/g')"
        [ -n "$o" ] || w="$(want "$n" "" new | sed 's/=[12]/=/g')"
        [ "$got" = "$w" ] || bad "left-over in $where, new '$n' old '$o' last $last: wanted $w, got $got"
        count=$((count + 1))
      done
    done; done; done ;;
esac
echo "done $part $count"
SH
chmod 755 "$WORK" "$WORK/kit" "$WORK/kit/bin" "$WORK"/kit/bin/* "$WORK/kit/one" "$WORK/kit/move.sh"

case_move() {
  local base out p
  base="$(sed -n 's/^FROM //p' "$REPO/apps/nextcloud/image/Dockerfile" | head -n 1)"
  docker image inspect "$base" > /dev/null 2>&1 || { docker pull -q "mirror.gcr.io/library/$base" > /dev/null 2>&1 && docker tag "mirror.gcr.io/library/$base" "$base"; }
  docker run -d --rm --name "$PREFIX-move" ${cpus[@]+"${cpus[@]}"} --network none -v "$WORK/kit:/kit:ro" -v "$REPO/apps/nextcloud/image/installer:/i:ro" \
    --entrypoint sleep "$base" 900 > /dev/null || { fail "move: a container of $base"; return; }
  for p in every cuts fails decide aside left; do
    docker exec "$PREFIX-move" /kit/move.sh "$p" > "$WORK/move.$p" 2>&1 &
  done
  # shellcheck disable=SC2046  # one word a job
  wait $(jobs -p)
  while IFS='|' read -r p least what; do
    out="$(cat "$WORK/move.$p")"
    if [[ "$(sed -n "s/^done $p //p" <<< "$out")" -ge "$least" ]] && ! grep -qvE "^(done $p [0-9]+|decisions .*)$" <<< "$out"; then
      pass "move: $what ($(sed -n "s/^done $p //p" <<< "$out"))"
    else
      fail "move: $what"; grep -vE "^done " <<< "$out" | head -n 8 | cut -c1-300 | sed 's/^/       /'
    fi
  done <<'PARTS'
every|500|every record in one folder or both: the right one counts, in one folder of root's, and one line says so
cuts|100|killed before any change, twice in a row: the next start ends with the same record
fails|20|a change that fails ends the start with one line, and the next start gets there
decide|200|one old folder: the gate decides as it did under the old name, and writes the same
left|80|what a cut start left inside goes at the next start, and with the same time on both folders the old name counts
aside|14|a link, a file, www-data's folder or another mode is moved aside, never read or followed
PARTS
  assert_eq "move: the decisions that were compared are all there are" "0install 0installed 0redo 0stop 1none" \
    "$(sed -n 's/^decisions //p' "$WORK/move.decide" | sed 's/ $//')"
}

# ============================================================================
# The sites
# ============================================================================
sql() { docker exec -e "MYSQL_PWD=$ROOT_PW" "$1-db" mariadb -uroot -N -B nextcloud -e "$2" 2>/dev/null; }
occ() { local s="$1"; shift; docker exec -u www-data "$s-app" php /var/www/html/occ "$@" 2>&1; }
# new_site SITE: its disks and database. There is no network: an install would ask the app store for three apps every time,
# and nothing here needs them (nextcloud-store.test.sh runs Nextcloud's check with them).
new_site() {
  local i
  nd_make_new_disk "$1-v" "$1" v && nd_make_new_disk "$1-db_data" "$1" db_data || return 1
  docker run -d --name "$1-db" ${cpus[@]+"${cpus[@]}"} --network none -v "$1-db_data:/var/lib/mysql" --env-file "$WORK/db.env" "${IMG[nextcloud-mariadb]}" > /dev/null || return 1
  for ((i = 0; i < 180; i++)); do
    [ "$(sql "$1" "SELECT 1")" = 1 ] && return 0
    sleep 0.5
  done
  return 1
}
# run_app SITE IMAGE: a new container on the site's disk, with RUN_ARGS
RUN_ARGS=()
run_app() {
  docker rm -f "$1-app" > /dev/null 2>&1
  docker run -d --name "$1-app" ${cpus[@]+"${cpus[@]}"} --network "container:$1-db" -v "$1-v:/var/www/html" --env-file "$WORK/app.env" ${RUN_ARGS[@]+"${RUN_ARGS[@]}"} "${IMG[$2]}" > /dev/null
}
# page SITE PATH [curl options]: the status that PATH answers with, and the stand-in's header when it is there
page() {
  local s="$1" p="$2"
  shift 2
  docker exec "$s-app" curl -s -m 20 -o /dev/null -D - --path-as-is -H 'Host: localhost' "$@" "http://127.0.0.1$p" 2>/dev/null | tr -d '\r' |
    awk 'NR == 1 { code = $2 } tolower($1) == "x-clouve-standin:" { by = " " $2 } END { print code by }'
}
# start_app SITE IMAGE: a new container; status 0 once Nextcloud serves
start_app() { run_app "$1" "$2" && serves "$1"; }
# serves SITE: status 0 once /status.php answers with 200, from Nextcloud itself
serves() {
  local i
  for ((i = 0; i < 1200; i++)); do
    [ "$(page "$1" /status.php)" = 200 ] && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$1-app" 2>/dev/null)" = true ] || break
    sleep 0.25
  done
  # docker logs: for the reader, after a failure
  docker logs --tail 6 "$1-app" 2>&1 | cut -c1-250 | sed 's/^/       log: /'
  return 1
}
# either page of the stand-in answers /status.php with 200 and its header
STOPPED="200 nextcloud"
# until_stopped SITE IMAGE: as start_app, until the note is there and the stopped page answers
until_stopped() {
  local i
  run_app "$1" "$2" || return 1
  for ((i = 0; i < 480; i++)); do
    if [ "$(page "$1" /status.php)" = "$STOPPED" ] && docker exec "$1-app" sh -c 'cat /var/www/html/.clouve-state/needs-attention /var/www/html/_oc_upgrade/needs-attention 2>/dev/null | grep -q .'; then
      whole_log "$1-app"
      if grep -q '^\[clouve-start\] STOPPED nextcloud: ' <<< "$DOCKER_LOG"; then return 0; fi
    fi
    sleep 0.25
  done
  return 1
}
# records SITE: the two names that are at the volume's top, each with its owner, mode and files
records() {
  docker exec "$1-app" sh -c 'cd /var/www/html && for d in .clouve-state* _oc_upgrade*; do [ -e "$d" ] || continue; echo "$d $(stat -c %u:%g:%a "$d") $(ls -A "$d" | tr "\n" " ")"; done'
}
in_record() { docker exec "$1-app" cat "/var/www/html/$2" 2>/dev/null; }
# core SITE: the check's exit status, and what it says in one line
core() { local out rc=0; out="$(occ "$1" integrity:check-core)" || rc=$?; echo "$rc $(tr -s ' \n' ' ' <<< "$out" | sed 's/ $//')"; }
# overview SITE: what the admin's overview says of the code's integrity
overview() {
  occ "$1" setupchecks --output=json | python3 -c 'import json, sys
for group in json.loads(sys.stdin.read().strip().splitlines()[-1]).values():
    for name, check in group.items():
        if name.endswith("CodeIntegrity"): print(check["severity"], check["description"])'
}
says() { whole_log "$1-app"; grep -cF "$2" <<< "$DOCKER_LOG"; }
MOVED="[clouve-start] Moved the record of Nextcloud's install from /var/www/html/.clouve-state to /var/www/html/_oc_upgrade, which Nextcloud's own integrity check leaves out"

case_new() {
  local s="$PREFIX-new" out p bad="" all=""
  new_site "$s" || { fail "new: the site's disks and database"; return; }
  start_app "$s" nextcloud || { fail "new: Nextcloud serves"; return; }
  assert_eq "new: one record, root's with mode 700, that says installed" "_oc_upgrade 0:0:700 installed " "$(records "$s")"
  assert_eq "new: nothing had to move" 0 "$(says "$s" "Moved the record")"
  assert_eq "new: occ integrity:check-core ends with 0 and names nothing" "0 " "$(core "$s")"
  assert_eq "new: the admin's overview has no complaint" "success No altered files" "$(overview "$s")"
  assert_eq "new: the upgrade's copy leaves the record alone" 1 "$(docker exec "$s-app" grep -cx '/_oc_upgrade/' /upgrade.exclude)"

  # The web: with the pretty addresses too, whose rules send what isn't there to index.php
  docker exec "$s-app" sh -c 'cd /var/www/html/_oc_upgrade && echo reason=x > needs-attention && cp needs-attention note.html'
  for p in /_oc_upgrade /_oc_upgrade/ /_oc_upgrade/installed /_oc_upgrade/last-good /_oc_upgrade/needs-attention /_oc_upgrade/note.html /_oc_upgrade//installed \
    /_oc_upgrade/./installed /core/../_oc_upgrade/installed /%5Foc_upgrade/installed /index.php/_oc_upgrade/installed \
    /_oc_upgrade/installed/x /index.php/../_oc_upgrade/installed; do
    out="$(docker exec "$s-app" curl -s -m 20 --path-as-is -w ' code=%{http_code}' -H 'Host: localhost' "http://127.0.0.1$p" 2>/dev/null)"
    all+="${out##*code=} "
    if grep -qE '20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z|reason=|Index of' <<< "$out" || [[ "${out##*code=}" != 40[34] ]]; then bad+="$p "; fi
  done
  assert_eq "new: no address reads the record (${all% })" "" "$bad"
  # the same page in a folder that www-data can read is served, so the check above can fail
  docker exec -u www-data "$s-app" sh -c 'mkdir /var/www/html/open_folder && echo reason=x > /var/www/html/open_folder/note.html'
  assert_eq "new: (a folder that isn't root's alone would be read)" "reason=x" \
    "$(docker exec "$s-app" curl -s -m 20 -H 'Host: localhost' http://127.0.0.1/open_folder/note.html)"
  docker exec "$s-app" sh -c 'cd /var/www/html && rm -r open_folder _oc_upgrade/needs-attention _oc_upgrade/note.html'

  docker exec -u www-data "$s-app" sh -c 'cd /var/www/html && cp -p status.php /tmp/status.php && echo "// changed" >> status.php && echo x > core/extra.php && echo y > extra-top.php'
  out="$(core "$s")"
  assert_eq "new: a changed core file and two that were added are named, and nothing else" "1 INVALID_HASH status.php EXTRA_FILE core/extra.php extra-top.php" \
    "${out%% *} $(grep -oE 'INVALID_HASH|EXTRA_FILE|FILE_MISSING|EXCEPTION|[a-zA-Z_./-]+\.(php|js|json|txt)|_oc_upgrade[^ ]*' <<< "$out" | awk '!s[$0]++' | tr '\n' ' ' | sed 's/ $//')"
  docker exec -u www-data "$s-app" sh -c 'cd /var/www/html && cp -p /tmp/status.php status.php && rm core/extra.php extra-top.php'
  assert_eq "new: and nothing once they are as they were" "0 " "$(core "$s")"
}

case_old() {
  local s="$PREFIX-old" t g out i
  new_site "$s" || { fail "old: the site's disks and database"; return; }
  start_app "$s" nextcloud-old || { fail "old: Nextcloud serves on the old image"; return; }
  assert_eq "old: the old image's record" ".clouve-state 0:0:700 installed " "$(records "$s")"
  if out="$(core "$s")"; [[ "$out" == "1 "*EXCEPTION*".clouve-state"* ]]; then pass "old: there the check ends at the record's folder (the fault)"; else
    fail "old: there the check ends at the record's folder (the fault) ($out)"; fi
  assert_eq "old: and the overview complains" error "$(overview "$s" | cut -d' ' -f1)"
  t="$(in_record "$s" .clouve-state/installed)" g="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

  # an mv that fails for the new name, first in the entrypoint's PATH
  printf '#!/bin/sh\ncase "$*" in *_oc_upgrade*) exit 1 ;; esac\nexec /usr/bin/mv "$@"\n' > "$WORK/mv"
  chmod 755 "$WORK/mv"
  RUN_ARGS=(-v "$WORK/mv:/usr/local/sbin/mv:ro")
  run_app "$s" nextcloud
  RUN_ARGS=()
  out="$(timeout 120 docker wait "$s-app")"
  whole_log "$s-app"
  assert_eq "old: a start that can't move the record ends with 1, right after the line that says so" \
    "1 [clouve-start] ERROR: can't move the record of Nextcloud's install from /var/www/html/.clouve-state to /var/www/html/_oc_upgrade, so the start ends here. Nothing on the site was changed, and the next start tries again." \
    "$out $(tail -n 1 <<< "$DOCKER_LOG")"
  assert_eq "old: and the old record is as it was" ".clouve-state $t" \
    "$(docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" -c 'cd /v && ls -d .clouve-state* _oc_upgrade* 2>/dev/null; cat .clouve-state/installed' | tr '\n' ' ' | sed 's/ $//')"

  # A stop's note in the old folder, its cause gone. The health check passes on it, so the page has to be up from the
  # start's first moment (nc_long_start): the move comes before that. The database is held still, so nothing after it runs.
  docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[nextcloud]}" -c 'umask 077 && echo reason=x > /v/.clouve-state/needs-attention'
  docker pause "$s-db" > /dev/null
  run_app "$s" nextcloud
  for ((i = 0; i < 120; i++)); do [ "$(page "$s" /status.php)" != "$STOPPED" ] || break; sleep 0.25; done
  assert_eq "old: with a stop's note in the old folder, the page is up before the database answers" "$STOPPED" "$(page "$s" /status.php)"
  docker unpause "$s-db" > /dev/null
  serves "$s" || { fail "old: Nextcloud serves on this image"; return; }
  assert_eq "old: the record moved" "_oc_upgrade 0:0:700 installed last-good " "$(records "$s")"
  assert_eq "old: one line says so" 1 "$(says "$s" "$MOVED")"
  assert_eq "old: it is the old record, with the time of the first install" "$t" "$(in_record "$s" _oc_upgrade/installed)"
  if [[ "$(in_record "$s" _oc_upgrade/last-good)" > "$g" ]]; then pass "old: last-good is this start's"; else fail "old: last-good is this start's"; fi
  assert_eq "old: the check ends with 0 and names nothing" "0 " "$(core "$s")"
  # The overview shows the last result that was stored, and Nextcloud's daily job checks again
  occ "$s" config:app:delete core oc.integritycheck.checker > /dev/null
  assert_eq "old: the overview has no complaint once the check has run" "success No altered files" "$(overview "$s")"
  g="$(in_record "$s" _oc_upgrade/last-good)"
  start_app "$s" nextcloud || { fail "old: the next start serves"; return; }
  assert_eq "old: the next start moves nothing" 0 "$(says "$s" "Moved the record")"

  start_app "$s" nextcloud-old || { fail "old: the way back: Nextcloud serves"; return; }
  assert_eq "old: the way back: Nextcloud serves, with a record of the old image's beside ours" \
    ".clouve-state 0:0:700 installed last-good _oc_upgrade 0:0:700 installed last-good " "$(records "$s" | tr -d '\n')"
  assert_eq "old: the way back: its log says that ours isn't read" 1 "$(says "$s" "[clouve-start] /var/www/html/_oc_upgrade looks like Nextcloud's state folder under another name.")"
  assert_eq "old: the way back: the admin's page answers" 200 "$(page "$s" /login)"
  t="$(in_record "$s" .clouve-state/installed)"
  start_app "$s" nextcloud || { fail "old: forward again: Nextcloud serves"; return; }
  assert_eq "old: forward again: one record" "_oc_upgrade 0:0:700 installed last-good " "$(records "$s")"
  assert_eq "old: forward again: the one that was written last" "$t" "$(in_record "$s" _oc_upgrade/installed)"
  assert_eq "old: forward again: the check ends with 0 and names nothing" "0 " "$(core "$s")"
}

case_stop() {
  local s="$PREFIX-stop" out line good
  new_site "$s" || { fail "stop: the site's disks and database"; return; }
  start_app "$s" nextcloud-old && start_app "$s" nextcloud-old || { fail "stop: Nextcloud serves on the old image, twice"; return; }
  good="$(in_record "$s" .clouve-state/last-good)"
  docker exec -u www-data "$s-app" rm /var/www/html/version.php
  until_stopped "$s" nextcloud || { fail "stop: this image stops"; return; }
  assert_eq "stop: this image stops, with its note in the record that moved" "_oc_upgrade 0:0:700 installed last-good needs-attention " "$(records "$s")"
  assert_eq "stop: the health check passes on it" 0 "$(docker exec "$s-app" sh -c /clouve/nextcloud/installer/healthcheck.sh > /dev/null 2>&1; echo $?)"
  line="puts the missing piece back from the image, which keeps everything on the site."
  assert_eq "stop: and offers the repair" 1 "$(says "$s" "$line")"

  until_stopped "$s" nextcloud-old || { fail "stop: the way back: the old image stops"; return; }
  assert_eq "stop: the way back: the old image stops too, and leaves only a note" ".clouve-state 0:0:700 needs-attention " "$(records "$s" | head -n 1)"
  until_stopped "$s" nextcloud || { fail "stop: forward again: this image stops"; return; }
  assert_eq "stop: forward again: one record, which still says installed" "_oc_upgrade 0:0:700 installed last-good needs-attention " "$(records "$s")"
  assert_eq "stop: forward again: it still offers the repair" 1 "$(says "$s" "$line")"
  assert_eq "stop: forward again: the note still has the last good start's time" "last_good=$good" "$(in_record "$s" _oc_upgrade/needs-attention | grep '^last_good=')"
  out="$(docker exec -u 0 "$s-app" /clouve/nextcloud/installer/repair.sh 2>&1)"
  assert_eq "stop: repair.sh puts version.php back" 1 "$(grep -c 'version.php is back, copied from the image' <<< "$out")"
  if start_app "$s" nextcloud; then pass "stop: and the next start serves"; else fail "stop: and the next start serves"; fi
  assert_eq "stop: the note is gone" "_oc_upgrade 0:0:700 installed last-good " "$(records "$s")"
}

# cut_install SITE IMAGE FOLDER [LINE]: a container of IMAGE, killed while the first install that FOLDER's record names is
# running, and not before the log has LINE
cut_install() {
  local i got=""
  run_app "$1" "$2" || return 1
  for ((i = 0; i < 1200; i++)); do
    if [ -n "${4:-}" ] && [ "$(says "$1" "$4")" = 0 ]; then sleep 0.1; continue; fi
    # shellcheck disable=SC2016  # for the container's sh
    got="$(docker exec "$1-app" sh -c 'cd /var/www/html && [ -e "$0/installing" ] && [ ! -e "$0/installed" ] && [ -e version.php ] && echo cut' "$3" 2>/dev/null)"
    [ "$got" != cut ] || break
    sleep 0.1
  done
  docker kill "$1-app" > /dev/null 2>&1
  [ "$got" = cut ]
}
case_cut() {
  local s="$PREFIX-cut" since again="[clouve-start] Nextcloud's first install on this volume was cut off on "
  new_site "$s" || { fail "cut: the site's disks and database"; return; }
  cut_install "$s" nextcloud-old .clouve-state || { fail "cut: the old image's first install is cut off"; return; }
  cut_install "$s" nextcloud _oc_upgrade "$again" || { fail "cut: this image begins the install again, and is cut off too"; return; }
  assert_eq "cut: the record moved, and the install began again" "1 1" "$(says "$s" "$MOVED") $(says "$s" "$again")"

  until_stopped "$s" nextcloud-old || { fail "cut: the way back: the old image stops"; return; }
  assert_eq "cut: the way back: the old image stops, with a note beside our record" ".clouve-state 0:0:700 needs-attention _oc_upgrade 0:0:700 installing " "$(records "$s" | tr -d '\n')"
  since="$(in_record "$s" _oc_upgrade/installing)"
  if start_app "$s" nextcloud; then pass "cut: forward again: this image installs Nextcloud and serves"; else fail "cut: forward again: this image installs Nextcloud and serves"; fi
  assert_eq "cut: forward again: it goes on from that record" 1 "$(says "$s" "$again${since%%T*} ${since:11:5} UTC,")"
  assert_eq "cut: one record, which says installed" "_oc_upgrade 0:0:700 installed " "$(records "$s")"
  assert_eq "cut: the check ends with 0 and names nothing" "0 " "$(core "$s")"
}

# ============================================================================
run=()
for c in "${CASES[@]}"; do
  need=()
  case "$c" in move) ;; new) need=(nextcloud nextcloud-mariadb) ;; *) need=(nextcloud nextcloud-mariadb nextcloud-old) ;; esac
  for n in ${need[@]+"${need[@]}"}; do
    if [ "$n" = nextcloud-old ] && [ -z "${IMG[$n]}" ]; then
      echo "left out: $c (it needs --image nextcloud-old=<ref>, an image from 5.0.3 to 5.0.5)"
      continue 2
    fi
    docker image inspect "${IMG[$n]}" > /dev/null 2>&1 || { echo "no image ${IMG[$n]}: build it first (./build.sh nextcloud), or name one with --image $n=<ref>" >&2; exit 2; }
  done
  run+=("$c")
done
[ ${#run[@]} -gt 0 ] || exit 2
echo "Nextcloud's install record"
pids=()
for c in "${run[@]}"; do
  (trap - EXIT; FAILED=0; "case_$c"; exit "$FAILED") > "$WORK/$c.out" 2>&1 &
  pids+=("$!")
done
for i in "${!run[@]}"; do
  wait "${pids[$i]}" || FAILED=1
  cat "$WORK/${run[$i]}.out"
done
if [ "$FAILED" = 0 ]; then echo "All checks passed."; else echo "Some checks failed."; fi
exit "$FAILED"
