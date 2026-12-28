#!/bin/bash
# ============================================================================
# The stand-in: a static page on the app's port while the site is stopped or being set up (design-kit 14.2, d6 m3)
# ============================================================================
# Moodle, Gibbon, ownCloud and Odoo ship the same three files in image/standin/ (standin.sh, answer.sh,
# page.html.tpl), copied to /clouve/standin with a static busybox. While a start waits at the install gate
# (install-gate.sh's gate_wait), and while a first install or its redo runs, the stand-in answers on the app's port:
# GET or HEAD of / and of the health check's path with 200 and the page (WORDS 34), everything else with 503 and
# Retry-After, every answer with X-Clouve-Standin: <app>. busybox nc listens as nobody through setpriv, with only the
# capability to bind a port below 1024 (Moodle's and Gibbon's 80), and each answer runs as nobody with no capability
# and an empty environment. Nothing in an answer comes from the request.
#
# static   the four copies are the same; each Dockerfile copies standin/ and adds busybox-static; each entrypoint
#          sources standin.sh, sets STANDIN_APP to its app, starts the set-up page for an install or a redo and stops
#          the stand-in before its exec, ending the set-up's limit on the line before (ownCloud: its pre-server hook,
#          D503-540). Between that stop and the exec only comments, the last look for a stop request (stopped,
#          D506-36) and ownCloud's removal of an old Apache's pid file may stand, and a copy of each entrypoint with
#          another command there has to fail. gate_wait starts the stopped page.
# images   each image's own files, as root in the image (--network none; SYS_PTRACE added only so the test can read
#          an answer's environment), with the STANDIN_ settings its entrypoint sets: the stopped page (/, the health
#          check's path, HEAD, another path, a POST with a body, IPv6, a request with a script in its path), who runs
#          the listener and an answer and with what capabilities and environment, a client that sends nothing, the
#          set-up page, standin_stop freeing the port, a start and stop under set -e as the entrypoints run (the
#          start goes on), settings that aren't valid, and a port that is taken. Round 9 (RV-MKT1 r8): the listener
#          and an answer have no_new_privs and a bounding set of at most the low-port capability, and neither sees a
#          file the caller had open (m2); five POSTs with a 3000-byte body on a raw socket each get the whole 503,
#          since answer.sh reads the body first (n1); ownCloud's pre-server hook ends the stand-in (m1). Round 10
#          (RV-APPS1 r9 m2, D503-541): a pid file that names a process other than the stand-in, standin_stop leaves
#          that process running and removes the file.
#
# Usage: bash tests/standin.test.sh [--image <app>=<ref>]... [static|moodle|gibbon|owncloud|odoo]...
# The images default to r0.clv.zone/e2eorg/<app>:latest (./build.sh <app> first). The containers are named
# ${STANDIN_TEST_PREFIX:-standin}-<pid>-<app>. Needs Docker for the images. About 2 minutes.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
APPS=(moodle gibbon owncloud odoo)
declare -A IMAGE=()
for a in "${APPS[@]}"; do IMAGE[$a]="r0.clv.zone/e2eorg/$a:latest"; done
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      a="${2%%=*}"
      if [[ "${2:-}" != *=?* || -z "${IMAGE[$a]+x}" ]]; then echo "--image takes <app>=<ref>, <app> one of ${APPS[*]}" >&2; exit 2; fi
      IMAGE[$a]="${2#*=}"
      shift ;;
    static | moodle | gibbon | owncloud | odoo) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Needs Docker/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(static "${APPS[@]}")

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
check() { if "${@:2}" > /dev/null 2>&1; then pass "$1"; else fail "$1"; fi; }

PREFIX="${STANDIN_TEST_PREFIX:-standin}-$$"
WORK="$(mktemp -d)" || exit 2
cleanup() {
  local a
  for a in "${APPS[@]}"; do docker rm -f "$PREFIX-$a" > /dev/null 2>&1; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# May stand between standin_stop and the exec: awk's condition for such a line
BETWEEN='/^ *#/ || /^ *stopped$/ || /^ *pgrep -x apache2 > \/dev\/null \|\| rm -f -- "[^"]*"$/'
# stop_then_exec FILE [limit]: every standin_stop in FILE is followed by its exec (Odoo: by the line that gives it its
# default command), with nothing between them but the lines above. A stop that an if holds alone (ownCloud's, on a start
# that installs nothing) has none. With "limit", gate_limit_end is on the line before each stop that an exec follows. One
# such line is enough for the others when an unindented gate_limit_end, which every start runs, comes before them
# (Nextcloud's, which ends the limit before its hooks).
stop_then_exec() {
  awk -v limit="${2:-}" "
    s && ($BETWEEN) { next }"'
    s { if (/^ *(exec |\[ \$# -gt 0 \] \|\| set -- )/) { n++; if (ends) right++; else if (limit != "" && !every) bad = 1 } else if (!/^ *fi$/) bad = 1
        s = 0 }
    /^ *gate_limit_start / { every = 0 }
    /^ *gate_limit_end$/ { g = NR } /^gate_limit_end$/ { every = 1 }
    /^ *standin_stop$/ { s = 1; ends = (g && NR - g == 1) }
    END { exit !(n && !s && !bad && (limit == "" || right)) }' "$1"
}
# another_command FILE: FILE once for each of its stops that an exec follows, with another command right before that exec.
# Prints how many of these copies stop_then_exec takes, or "no copy" when FILE has no such stop.
another_command() {
  local line taken="no copy"
  while read -r line; do
    sed "${line}i sleep 1" "$1" > "$WORK/another.sh"
    [ "$taken" != "no copy" ] || taken=0
    ! stop_then_exec "$WORK/another.sh" || taken=$((taken + 1))
  done < <(awk "s && ($BETWEEN) { next }"'
    s && /^ *(exec |\[ \$# -gt 0 \] \|\| set -- )/ { print NR } { s = 0 } /^ *standin_stop$/ { s = 1 }' "$1")
  echo "$taken"
}

case_static() {
  local a f ep df p
  echo "static: the copies, the Dockerfiles and the entrypoints"
  for f in standin.sh answer.sh page.html.tpl; do
    check "standin/$f is the same in the four images" \
      test "$(for a in "${APPS[@]}"; do md5sum < "$REPO/apps/$a/image/standin/$f"; done | sort -u | wc -l)" = 1
  done
  for a in "${APPS[@]}"; do
    df="$REPO/apps/$a/image/Dockerfile"
    ep="$REPO/apps/$a/image/installer/entrypoint.sh"
    check "$a: the Dockerfile copies standin/ to /clouve/standin" grep -qx 'COPY standin /clouve/standin' "$df"
    check "$a: ... and adds a static busybox there" grep -qF 'cp "$(command -v busybox)" /clouve/standin/busybox' "$df"
    check "$a: the entrypoint sources the stand-in" grep -qx '\. /clouve/standin/standin\.sh' "$ep"
    check "$a: ... names its app" grep -qx "STANDIN_APP=$a" "$ep"
    check "$a: ... starts the set-up page for an install or a redo" grep -qE '^ *standin_start setup$' "$ep"
    check "$a: ... and stops the stand-in right before its exec" stop_then_exec "$ep"
    assert_eq "$a: ... where another command would be found" 0 "$(another_command "$ep")"
    # A set-up that finished ends its limit's watchdog there; without it, the watchdog outlives the exec and takes the
    # working site down at the limit, with no STOPPED line (D503-540). ownCloud's pre-server hook ends both too (below).
    check "$a: ... and ends the set-up's limit on the line before that stop (D503-540)" stop_then_exec "$ep" limit
  done
  # The stopped page sends people to the AI Assistant only where there is one: CLOUVE_OPS_PASSWORD is set only then
  # (D503-1351). The entrypoint's own lines run here with it, without it and with an empty one.
  for a in "${APPS[@]}" wordpress nextcloud; do
    ep="$REPO/apps/$a/image/installer/entrypoint.sh"
    f="$(grep -E '^(unset .*ops_password.*|ops_password=.*|STANDIN_ASSISTANT=.*|if .*STANDIN_ASSISTANT=yes; fi)$' "$ep")"
    assert_eq "$a: the page names the AI Assistant only when CLOUVE_OPS_PASSWORD is set" \
      "$([ "$a" = owncloud ] && echo 'no no no' || echo 'yes no no')" \
      "$(for p in x '' unset; do
        if [ "$p" = unset ]; then env -u CLOUVE_OPS_PASSWORD bash -uc "$f"$'\necho $STANDIN_ASSISTANT'
        else CLOUVE_OPS_PASSWORD="$p" bash -uc "$f"$'\necho $STANDIN_ASSISTANT'; fi; done 2>&1 | paste -sd ' ')"
  done
  # SuiteCRM and LimeSurvey have pages of their own (standin-router.php). LimeSurvey's never names the assistant;
  # SuiteCRM's does when a file says so, which lib.sh makes when the entrypoint found the password (D503-1360).
  # tests/suitecrm-standin-page.test.sh runs both in the image.
  check "limesurvey: its page never names the AI Assistant" test "$(grep -cE '^ *(\$text|\. |echo).*AI Assistant' \
    "$REPO/apps/limesurvey/image/installer/standin-router.php")" = 0
  check "owncloud: the Dockerfile puts the hook that ends the stand-in in upstream's pre-server steps" grep -qx \
    'COPY installer/standin-stop.sh /etc/pre_server.d/10-clouve-standin-stop.sh' "$REPO/apps/owncloud/image/Dockerfile"
  check "owncloud: ... which sources the stand-in and stops it" awk \
    '/^\. \/clouve\/standin\/standin\.sh$/ { s = 1 } s && /^standin_stop$/ { ok = 1 } END { exit !ok }' \
    "$REPO/apps/owncloud/image/installer/standin-stop.sh"
  check "owncloud: ... and ends the set-up's limit on the line before (D503-540)" awk \
    '/^gate_limit_end$/ { g = NR } /^standin_stop$/ && g && NR - g == 1 { ok = 1 } END { exit !ok }' \
    "$REPO/apps/owncloud/image/installer/standin-stop.sh"
  check "owncloud: the wrapper keeps the set-up page through ownCloud's own install and redo" grep -qx \
    'if \[ "\$GATE_DECISION" != install \] && \[ "\$GATE_DECISION" != redo \]; then' \
    "$REPO/apps/owncloud/image/installer/entrypoint.sh"
  # Another command than the image's: its exec replaces the shell that holds the limit's trap, so the limit and the page
  # end first, or the limit kills the command with no STOPPED line (D503-1104).
  check "owncloud: another command's exec comes after the set-up's limit and the stand-in end (D503-1104)" awk \
    "s && ($BETWEEN) { next }"'
      /^ *exec "\$ORIGINAL_ENTRYPOINT" "\$@"$/ { n++; if (!s) bad = 1 }
      { s = 0 } /^ *gate_limit_end$/ { g = NR } /^ *standin_stop$/ { s = (g && NR - g == 1) } END { exit !(n == 1 && !bad) }' \
    "$REPO/apps/owncloud/image/installer/entrypoint.sh"
  check "install-gate.sh's gate_wait starts the stopped page" \
    grep -qE '^ +standin_start stopped$' "$REPO/apps/moodle/image/installer/install-gate.sh"
}

# The check that runs in the image, as root: the entrypoint's STANDIN_ settings, then one line per result.
cat > "$WORK/in-image.sh" <<'EOF'
set -u
eval "$(grep -E '^STANDIN_(APP|TITLE|PORT|PATHS|ASSISTANT)=' "$1")"
. /clouve/standin/standin.sh
P=$STANDIN_PORT
u="http://127.0.0.1:$P"
head_of() { curl -si -m 30 "$@" 2>/dev/null | tr -d '\r'; }
status_of() { sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p'; }
hdr() { sed -n "s/^$1: //p"; }
set_asst=$STANDIN_ASSISTANT; said=""
for STANDIN_ASSISTANT in yes no; do
  standin_start stopped > /dev/null; said+=" $(head_of "$u/" | grep -c 'or ask the AI Assistant why it stopped')"; standin_stop
done
echo "assistant$said"; STANDIN_ASSISTANT=$set_asst
standin_start stopped
echo "start-status $?"
h="$(head_of "$u/")"
echo "root $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h") $(hdr Cache-Control <<< "$h") $(grep -cF "<h1>$STANDIN_TITLE needs Clouve support</h1>" <<< "$h") $(grep -c 'ask the AI Assistant why it stopped' <<< "$h")"
for p in $STANDIN_PATHS; do h="$(head_of "$u$p?x=1")"; echo "probe $p $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h")"; done
h="$(head_of "$u/clouve-standin-other")"
echo "other $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h") $(hdr Retry-After <<< "$h") $(tail -n 1 <<< "$h")"
# HEAD by hand, so the bytes after the headers can be counted (curl -I never reads a body).
exec 4<> "/dev/tcp/127.0.0.1/$P"; printf 'HEAD / HTTP/1.1\r\nHost: x\r\n\r\n' >&4; h="$(timeout 30 cat <&4 | tr -d '\r')"; exec 4>&-
echo "head $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h") $(sed '1,/^$/d' <<< "$h" | wc -c)"
h="$(head_of -d "a=$(head -c 3000 /dev/zero | tr '\0' x)" "$u/")"; echo "post $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h")"
# The same on a raw socket, as a browser's form does: curl reads the answer before it finishes sending, which hides a
# reset. Without the drain of the body, the kernel resets a connection with unread bytes, and the answer is lost.
good=0
for i in 1 2 3 4 5; do
  exec 4<> "/dev/tcp/127.0.0.1/$P"
  { printf 'POST /clouve-standin-form HTTP/1.1\r\nHost: x\r\nContent-Length: 3000\r\n\r\n'; head -c 3000 /dev/zero | tr '\0' x; } >&4
  timeout 30 cat <&4 > "/tmp/post-$i" 2> /dev/null && [ "$(head -n 1 "/tmp/post-$i" | tr -d '\r')" = "HTTP/1.1 503 Service Unavailable" ] &&
    [ "$(tail -n 1 "/tmp/post-$i")" = "$STANDIN_TITLE needs Clouve support" ] && good=$((good + 1))
  exec 4>&-
done
echo "post-raw $good"
if grep -q '^00000000000000000000000000000001 ' /proc/net/if_inet6 2>/dev/null; then
  echo "ipv6 $(curl -s -o /dev/null -m 30 -w '%{http_code}' "http://[::1]:$P/")"
else echo "ipv6 no-ipv6"; fi
echo "reflect $(curl -s -m 30 "$u/%3Cscript%3Eclouve" | grep -c clouve)"
# Who a process runs as: its real, effective, saved and file-system uids, then its gids, from its status file (a
# process that changed its uid can have a /proc folder of root's).
ids() { awk '/^Uid:/ { u = $2 "/" $3 "/" $4 "/" $5 } /^Gid:/ { g = $2 "/" $3 "/" $4 "/" $5 } END { print u, g }' "/proc/$1/status"; }
echo "listener $(ids "$STANDIN_PID") $(sed -n 's/^CapEff:\t*//p' /proc/$STANDIN_PID/status) $(tr '\0' '\n' < /proc/$STANDIN_PID/environ | grep -c .)"
priv() { echo "$(sed -n 's/^NoNewPrivs:\t*//p' "/proc/$1/status") $(sed -n 's/^CapBnd:\t*//p' "/proc/$1/status")"; }
echo "listener-priv $(priv "$STANDIN_PID")"
# A client that connects and sends nothing holds one answer open: who runs it, then it ends by itself.
exec 3<> "/dev/tcp/127.0.0.1/$P"
sleep 1
a=""
for d in /proc/[0-9]*; do
  [ "$(cat "$d/comm" 2>/dev/null)" = busybox ] && grep -q answer.sh "$d/cmdline" 2>/dev/null &&
    [ "$(sed -n 's/^PPid:\t*//p' "$d/status")" = "$STANDIN_PID" ] && a="${d#/proc/}"
done
echo "answer $( [ -n "$a" ] && echo "$(ids "$a") $(sed -n 's/^CapEff:\t*//p' /proc/$a/status) $(tr '\0' '\n' < /proc/$a/environ | grep -c .)" || echo none)"
echo "answer-priv $( [ -n "$a" ] && priv "$a" || echo none)"
# answer.sh's read -t 10 lets the client go. 30 s leaves load its slack (D503-717): an answer with no limit on its read
# is still there at the 60 s poll's end
s=$SECONDS; while [ -n "$a" ] && [ -e "/proc/$a" ] && (( SECONDS - s < 60 )); do sleep 0.5; done
echo "slow-client $( [ -n "$a" ] && [ ! -e "/proc/$a" ] && echo ended || echo still-there) $(( SECONDS - s <= 30 ))"
exec 3>&-
standin_stop
echo "stop $(_standin_listening "$P" && echo listening || echo free) ${STANDIN_PID:-none}"
standin_start setup
h="$(head_of "$u/")"
echo "setup $(status_of <<< "$h") $(hdr X-Clouve-Standin <<< "$h") $(grep -cF "<h1>$STANDIN_TITLE is being set up</h1>" <<< "$h") $(grep -cF "The page will show $STANDIN_TITLE when it's ready." <<< "$h")"
standin_stop
# The four entrypoints run under set -e: the stand-in's start, an answer and its stop must not end the start there.
out="$(set -e; standin_start setup; curl -s -o /dev/null -m 5 "$u/" || true; standin_stop; echo went-on)"
echo "errexit $? $(grep -cx went-on <<< "$out") $(_standin_listening "$P" && echo listening || echo free)"
out="$(STANDIN_PATHS='/a;b' standin_start setup)"; echo "bad-settings $? $(_standin_listening "$P" && echo listening || echo free) $(grep -c "aren't valid" <<< "$out")"
/clouve/standin/busybox nc -ll -p "$P" -e /bin/true & taken=$!
sleep 0.5
# standin_start waits at most 10 s for its port; 30 s leaves load its slack (D503-717)
s=$SECONDS; out="$(standin_start stopped)"; r=$?
echo "taken $r $(grep -c "didn't start" <<< "$out") $(( SECONDS - s <= 30 ))"
kill "$taken"
wait "$taken" 2> /dev/null
# A file the caller has open when it starts the stand-in (fd 7, on /etc/shadow, root's) reaches neither the listener nor
# an answer: neither holds a descriptor of it. (An answer's busybox sh holds answer.sh open, which it reads.)
others() { local f n=0; for f in "/proc/$1/fd/"*; do
  [ "$(readlink "$f")" = /etc/shadow ] && n=$((n + 1)); done; echo "$n"; }
exec 7< /etc/shadow
standin_start stopped
exec 3<> "/dev/tcp/127.0.0.1/$P"
sleep 1
a=""
for d in /proc/[0-9]*; do
  [ "$(cat "$d/comm" 2>/dev/null)" = busybox ] && grep -q answer.sh "$d/cmdline" 2>/dev/null &&
    [ "$(sed -n 's/^PPid:\t*//p' "$d/status")" = "$STANDIN_PID" ] && a="${d#/proc/}"
done
echo "open-files $(others "$STANDIN_PID") $( [ -n "$a" ] && others "$a" || echo none)"
exec 3>&- 7<&-
standin_stop
# A pid file that names a process other than the stand-in (left by an earlier run of the container, whose PIDs start
# again from 1): standin_stop, run by root, must leave that process alone and remove the file (D503-541). The process
# is this check's own sleep, ended here by its recorded PID.
sleep 300 & stranger=$!
STANDIN_PID=""
mkdir -p "$STANDIN_RUN" && echo "$stranger" > "$STANDIN_RUN/pid"
standin_stop
echo "pidfile-stranger $( [ -e "/proc/$stranger" ] && echo alive || echo gone) $( [ -e "$STANDIN_RUN/pid" ] && echo file || echo no-file)"
kill "$stranger" 2> /dev/null
wait "$stranger" 2> /dev/null
EOF

case_image() {
  local a="$1" img="${IMAGE[$1]}" out ep port asst paths p bnd
  echo "$a: the stand-in in $img"
  if ! docker image inspect "$img" > /dev/null 2>&1; then fail "$a: no image $img on this machine"; return; fi
  ep="$REPO/apps/$a/image/installer/entrypoint.sh"
  case "$a" in owncloud) ep_in=/clouve/app/installer/entrypoint.sh ;; *) ep_in="/clouve/$a/installer/entrypoint.sh" ;; esac
  out="$(docker run --rm --name "$PREFIX-$a" -u 0 --network none --cap-add SYS_PTRACE ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} \
    -v "$WORK/in-image.sh:/t/in-image.sh:ro" --entrypoint bash "$img" /t/in-image.sh "$ep_in" 2>&1)"
  # line KEY: the rest of the in-image check's first line that starts with KEY and a space (KEY can hold slashes).
  line() { awk -v k="$1 " 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' <<< "$out"; }
  port="$(sed -n 's/^STANDIN_PORT=//p' "$ep")"
  # nogroup's gid in this image, four times (setpriv --regid=nogroup)
  NOGROUP="$(docker run --rm --network none --entrypoint getent "$img" group nogroup 2>/dev/null | cut -d: -f3)"
  NOGROUP="$NOGROUP/$NOGROUP/$NOGROUP/$NOGROUP"
  paths="$(sed -n 's/^STANDIN_PATHS=//p' "$ep" | tr -d '"')"
  asst="$(sed -n 's/^STANDIN_ASSISTANT=//p' "$ep")"
  if [ -z "$(line start-status)" ]; then fail "$a: the check ran in the image"; sed 's/^/    | /' <<< "$out" | tail -n 15; return; fi
  assert_eq "$a: the stopped page starts" "0" "$(line start-status)"
  assert_eq "$a: GET / answers 200 with the stopped page, its header and no-store (WORDS 34)" \
    "200 $a no-store 1 $([ "$asst" = yes ] && echo 1 || echo 0)" "$(line root)"
  assert_eq "$a: the page names the AI Assistant with STANDIN_ASSISTANT=yes, and not with no (D503-1351)" "1 0" "$(line assistant)"
  for p in $paths; do assert_eq "$a: the health check's path $p answers 200 too" "$p 200 $a" "$(line "probe $p" | sed "s|^|$p |")"; done
  assert_eq "$a: another path answers 503 with Retry-After and the page's title as text" \
    "503 $a 30 $(sed -n 's/^STANDIN_TITLE=//p' "$ep") needs Clouve support" "$(line other)"
  assert_eq "$a: HEAD / answers 200 with the header and no body" "200 $a 0" "$(line head)"
  assert_eq "$a: a POST with a body gets its 503 (the body is read, so no reset)" "503 $a" "$(line post)"
  assert_eq "$a: ... five times over a raw socket, each with the whole 503 answer and no reset" "5" "$(line post-raw)"
  if [ "$(line ipv6)" = no-ipv6 ]; then echo "  (this container has no ::1, so IPv6 isn't checked)"; else
    assert_eq "$a: it answers on IPv6 too" "200" "$(line ipv6)"; fi
  assert_eq "$a: nothing from the request comes back" "0" "$(line reflect)"
  assert_eq "$a: the listener runs as nobody, with $([ "$port" -lt 1024 ] && echo 'only the capability to bind a low port' || echo 'no capability'), and no environment" \
    "65534/65534/65534/65534 $NOGROUP $([ "$port" -lt 1024 ] && echo 0000000000000400 || echo 0000000000000000) 0" "$(line listener)"
  assert_eq "$a: an answer runs as nobody, with no capability and no environment" \
    "65534/65534/65534/65534 $NOGROUP 0000000000000000 0" "$(line answer)"
  bnd="$([ "$port" -lt 1024 ] && echo 0000000000000400 || echo 0000000000000000)"
  assert_eq "$a: the listener has no_new_privs, and its bounding set holds $([ "$port" -lt 1024 ] && echo 'only the capability to bind a low port' || echo 'nothing') (no setuid program gives anything back)" \
    "1 $bnd" "$(line listener-priv)"
  assert_eq "$a: ... and so has an answer" "1 $bnd" "$(line answer-priv)"
  assert_eq "$a: a file the caller has open reaches neither the listener nor an answer" "0 0" "$(line open-files)"
  assert_eq "$a: a client that sends nothing: its answer ends by itself, after its read's 10 s (within 30 s)" "ended 1" "$(line slow-client)"
  assert_eq "$a: standin_stop frees the port" "free none" "$(line stop)"
  assert_eq "$a: the set-up page (WORDS 34)" "200 $a 1 1" "$(line setup)"
  assert_eq "$a: under set -e, as the entrypoints run, the stand-in's start, an answer and its stop don't end the start" \
    "0 1 free" "$(line errexit)"
  assert_eq "$a: settings that aren't valid: a warning, nothing listens, and the start goes on" "0 free 1" "$(line bad-settings)"
  assert_eq "$a: a port that something else holds: a warning after at most its 10 s wait (within 30 s), and the start goes on" "0 1 1" "$(line taken)"
  assert_eq "$a: a pid file naming another process (a sleep of the check's own): standin_stop leaves it running and \
removes the file (D503-541)" "alive no-file" "$(line pidfile-stranger)"
}

for c in "${CASES[@]}"; do
  case "$c" in
    static) case_static ;;
    *) case_image "$c" ;;
  esac
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
