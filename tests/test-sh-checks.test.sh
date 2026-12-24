#!/bin/bash
# SC2016: patterns and compose lines here hold a $ on purpose.
# shellcheck disable=SC2016

# ============================================================================
# ./test.sh's own checks, on canned input (D503-207, D503-208)
# ============================================================================
# ./test.sh starts an app at one URL, then at another, and looks in the app's
# log for the line its image prints when it finds a new URL. Until D503-207 it
# took any line holding "URL has changed". Moodle, Gibbon and Odoo print
# "Checking if MOODLE_URL has changed..." (GIBBON_URL, ODOO_URL) at every
# start, before they compare anything, so for them the check passed whether a
# change was found or not. Now each app has its own line, matched whole with
# the colours taken out (url_change_line), and another app's line doesn't
# count. The readiness wait polled the first port `docker port` lists, which
# for AI Studio is SSH (2222). Now it polls the port 80/tcp is published on,
# else the one the compose file publishes on the test's own port, $TEST_PORT
# (http_port_of; D503-208). An app whose docker-compose.yml takes no
# ${TEST_DOMAIN} has no URL to change, and test.sh tests only its start
# (takes_test_domain). When Compose can't start or stop the app, test.sh says
# so and stops there. It used to print "Application started", wait 90 seconds
# and blame the app (D504-81).
#
# Cases: url_change_line on canned `docker logs` output (a start that found a
# change, one that didn't, the line every start prints, another app's line, a
# line holding the words inside a longer one, colours), through
# check_logs_for_url_change; every app in apps/ and bundles/ that takes
# ${TEST_DOMAIN} has a line; http_port_of on canned `docker port` output (AI
# Studio's as it was at 9:40 AM on 2026-12-19, Odoo's 8069, a 127.0.0.1
# publish, IPv6 lines, a container with no web port, none at all);
# takes_test_domain on canned compose files; run_url_update_test's steps with
# stand-ins for compose, the waits and the log check (the first start waits as
# long as the longest start a manifest allows, and the test stops when that
# start never answers, so no install is stopped for a URL change; an app with
# no URL gets one start; a start or a stop that Compose can't make ends the
# test); docker_compose_up, docker_compose_down and cleanup with a Compose that
# fails. The functions come from test.sh itself (its main
# never runs), with a stand-in docker command. No Docker; python3 with PyYAML
# for the manifests' longest start.
#
# Usage: bash tests/test-sh-checks.test.sh
#   Exit status: 0 when every check passes, 1 when one fails.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
TEST_SH="$REPO/test.sh"

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'
FAILED=0
PASSES=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; PASSES=$((PASSES + 1)); }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/test-sh-checks.XXXXXX")" || exit 1
trap 'rm -rf -- "$WORK"' EXIT

# test.sh's functions, without its main: every top-level definition, from its name line to its closing brace, and
# its settings (DEFAULT_*, FIRST_START_WAIT). The colours they print with are left empty.
awk '/^(DEFAULT_[A-Z0-9_]+|FIRST_START_WAIT)=/ { print; next }
  /^[a-z_]+\(\) \{$/ { p = 1 } p { print } p && /^\}$/ { p = 0 }' "$TEST_SH" > "$WORK/functions.sh"
RED_SAVED="$RED" GREEN_SAVED="$GREEN"
# shellcheck disable=SC2034  # test.sh's print functions read them
RED='' GREEN='' YELLOW='' BLUE='' CYAN='' NC=''
# shellcheck source=/dev/null
. "$WORK/functions.sh"
RED="$RED_SAVED" GREEN="$GREEN_SAVED"

# The stand-in docker command: `docker logs ...` prints CANNED_LOG, `docker port ...` CANNED_PORT.
CANNED_LOG=""
CANNED_PORT=""
docker() {
  case "$1" in
    logs) printf '%s\n' "$CANNED_LOG" ;;
    port) [ -z "$CANNED_PORT" ] || printf '%s\n' "$CANNED_PORT" ;;
    *) echo "the stand-in docker has no '$1'" >&2; return 1 ;;
  esac
}

U1=http://t1.test.clv:8080
U2=http://t2.test.clv:8080
ESC=$'\033'
# detects APP LOG: check_logs_for_url_change on LOG with APP's line; prints "found" or "not found".
detects() {
  local line
  line="$(url_change_line "$1")" || line=""
  CANNED_LOG="$2"
  if check_logs_for_url_change app "$U1" "$U2" "$line" > /dev/null 2>&1; then echo found; else echo "not found"; fi
}

echo "url_change_line, through check_logs_for_url_change (canned docker logs)"
# Moodle's second start in logs/r7-test-moodle.log (release-503 index, 9:31 AM): no change found, yet test.sh passed.
MOODLE_NONE="Updating database credentials in config.php...
Checking if MOODLE_URL has changed...
  ℹ No previous URL found in database (first run after installation)
Updating wwwroot in config.php...
Updating wwwroot in database (mdl_config table)..."
assert_eq "moodle: a start that found no previous URL isn't a change" "not found" "$(detects moodle "$MOODLE_NONE")"
assert_eq "moodle: nor is \"Checking if MOODLE_URL has changed...\" alone" "not found" \
  "$(detects moodle "Checking if MOODLE_URL has changed...")"
assert_eq "moodle: nor an unchanged URL" "not found" \
  "$(detects moodle "Checking if MOODLE_URL has changed...
  Previous URL from database: $U2
  Current MOODLE_URL: $U2
  ℹ URL unchanged: $U2")"
assert_eq "moodle: \"✓ URL has changed!\" is" "found" \
  "$(detects moodle "Checking if MOODLE_URL has changed...
  Previous URL from database: $U1
  Current MOODLE_URL: $U2
  ✓ URL has changed!
    Old URL: $U1
    New URL: $U2")"
assert_eq "moodle: the words inside a longer line aren't" "not found" \
  "$(detects moodle "Checking if URL has changed!...")"
for app in gibbon odoo; do
  upper="$(tr '[:lower:]' '[:upper:]' <<< "$app")"
  assert_eq "$app: \"Checking if ${upper}_URL has changed...\" and \"URL has not changed\" aren't a change" "not found" \
    "$(detects "$app" "Checking if ${upper}_URL has changed...
  Previous URL from database: $U2
  Current ${upper}_URL: $U2
  URL has not changed (both are: $U2)")"
  assert_eq "$app: \"Could not retrieve previous URL\" isn't either" "not found" \
    "$(detects "$app" "Checking if ${upper}_URL has changed...
  Could not retrieve previous URL from database (first run or query failed)")"
  assert_eq "$app: \"✓ URL has changed!\" is" "found" \
    "$(detects "$app" "Checking if ${upper}_URL has changed...
  ✓ URL has changed!")"
done
assert_eq "owncloud: its coloured \"[INFO] URL has changed!\" is a change" "found" \
  "$(detects owncloud "${ESC}[1;33m[INFO]${ESC}[0m Checking if OWNCLOUD_DOMAIN has changed...
${ESC}[1;33m[INFO]${ESC}[0m Previous domain from marker: t1.test.clv:8080
${ESC}[1;33m[INFO]${ESC}[0m URL has changed!")"
assert_eq "owncloud: \"OWNCLOUD_DOMAIN unchanged\" isn't" "not found" \
  "$(detects owncloud "${ESC}[1;33m[INFO]${ESC}[0m Checking if OWNCLOUD_DOMAIN has changed...
${ESC}[1;33m[INFO]${ESC}[0m No domain marker file found (first run after initialization)
${ESC}[0;32m[INFO]${ESC}[0m OWNCLOUD_DOMAIN unchanged: t2.test.clv:8080")"
assert_eq "wordpress: \"[INFO] WordPress URL has changed:\" is" "found" \
  "$(detects wordpress "${ESC}[1;33m[INFO]${ESC}[0m WordPress URL has changed:
${ESC}[1;33m[INFO]${ESC}[0m   New URL: $U2")"
assert_eq "wordpress: Moodle's line isn't WordPress's" "not found" "$(detects wordpress "  ✓ URL has changed!")"
assert_eq "nextcloud: \"[nextcloud] Nextcloud URL has changed: old -> new\" is" "found" \
  "$(detects nextcloud "[nextcloud] Nextcloud URL has changed: $U1 -> $U2")"
assert_eq "nextcloud: ownCloud's line isn't Nextcloud's" "not found" "$(detects nextcloud "[INFO] URL has changed!")"
assert_eq "limesurvey: \"[limesurvey] PUBLIC_URL has changed\" is" "found" \
  "$(detects limesurvey "[limesurvey] config.php now follows the environment: publicurl
[limesurvey] PUBLIC_URL has changed
[limesurvey]   old URL: $U1")"
assert_eq "limesurvey: \"config.php now follows the environment\" alone isn't" "not found" \
  "$(detects limesurvey "[limesurvey] config.php now follows the environment: database")"
assert_eq "suitecrm: \"[suitecrm] the site address in SuiteCRM's settings is now ...\" is" "found" \
  "$(detects suitecrm "[suitecrm] the site address in SuiteCRM's settings is now $U2")"
assert_eq "suitecrm: Moodle's line isn't SuiteCRM's" "not found" "$(detects suitecrm "  ✓ URL has changed!")"
assert_eq "an app test.sh has no line for: none, status 1" "|1" \
  "$(out="$(url_change_line no-such-app)"; echo "$out|$?")"

echo " every app that takes \${TEST_DOMAIN} has its line, and the others take none"
missing=""
takers=""
for compose in "$REPO"/apps/*/docker-compose.yml "$REPO"/bundles/*/docker-compose.yml; do
  dir="$(dirname "$compose")"
  if takes_test_domain "$dir"; then
    takers="$takers ${dir##*/}"
    url_change_line "${dir##*/}" > /dev/null || missing="$missing ${dir##*/}"
  fi
done
assert_eq "every app whose docker-compose.yml takes \${TEST_DOMAIN} has a line in url_change_line" "" "$missing"
assert_eq "and some do (the search found the compose files)" "yes" "$([ -n "$takers" ] && echo yes || echo no)"
for app in ai-studio education-kit; do
  dir="$REPO/apps/$app"; [ -d "$dir" ] || dir="$REPO/bundles/$app"
  assert_eq "$app takes no \${TEST_DOMAIN}: no URL to change" "no" \
    "$(takes_test_domain "$dir" && echo yes || echo no)"
done

echo "takes_test_domain (canned compose files)"
mkdir -p "$WORK/c/uses" "$WORK/c/comment" "$WORK/c/none"
printf 'services:\n  app:\n    environment:\n      MOODLE_URL: http://${TEST_DOMAIN:-t1.test.clv}:${TEST_PORT:-8080}\n' \
  > "$WORK/c/uses/docker-compose.yml"
printf 'services:\n  app:\n    # MOODLE_URL could be http://${TEST_DOMAIN}\n    environment:\n      X: "1"\n' \
  > "$WORK/c/comment/docker-compose.yml"
printf 'services:\n  app:\n    ports:\n      - "${TEST_PORT:-8080}:80"\n' > "$WORK/c/none/docker-compose.yml"
assert_eq "a compose file that uses \${TEST_DOMAIN}: yes" "yes" "$(takes_test_domain "$WORK/c/uses" && echo yes || echo no)"
assert_eq "one that names it only in a comment: no" "no" "$(takes_test_domain "$WORK/c/comment" && echo yes || echo no)"
assert_eq "one that takes only \${TEST_PORT}: no" "no" "$(takes_test_domain "$WORK/c/none" && echo yes || echo no)"

echo "http_port_of (canned docker port output)"
# port_of TEST_PORT OUTPUT: what http_port_of prints for OUTPUT, and its status.
port_of() { local out rc; out="$(TEST_PORT="$1" http_port_of <<< "$2")"; rc=$?; echo "$out|$rc"; }
AI_STUDIO_PORTS="22/tcp -> 0.0.0.0:2222
22/tcp -> [::]:2222
80/tcp -> 0.0.0.0:8090
80/tcp -> [::]:8090
4000/tcp -> 0.0.0.0:4000
4000/tcp -> [::]:4000
5173/tcp -> 0.0.0.0:5173
5173/tcp -> [::]:5173
8081/tcp -> 0.0.0.0:8082
8081/tcp -> [::]:8082"
assert_eq "AI Studio: 80/tcp's port (8090), not SSH's 2222, which docker port lists first" "8090|0" \
  "$(port_of 8080 "$AI_STUDIO_PORTS")"
assert_eq "Odoo: 8069/tcp, published on the test's port" "8080|0" \
  "$(port_of 8080 "8069/tcp -> 0.0.0.0:8080
8069/tcp -> [::]:8080")"
assert_eq "a publish on 127.0.0.1 only" "8080|0" "$(port_of 8080 "8080/tcp -> 127.0.0.1:8080")"
assert_eq "IPv6 only" "8080|0" "$(port_of 8080 "80/tcp -> [::]:8080")"
assert_eq "Moodle: 80/tcp" "8080|0" "$(port_of 8080 "80/tcp -> 0.0.0.0:8080
80/tcp -> [::]:8080")"
assert_eq "80/tcp on another port than the test's" "9090|0" "$(port_of 8080 "80/tcp -> 0.0.0.0:9090")"
assert_eq "80/tcp comes before the test's port" "8090|0" "$(port_of 2222 "$AI_STUDIO_PORTS")"
assert_eq "a container with only SSH published: no port, status 1" "|1" "$(port_of 8080 "22/tcp -> 0.0.0.0:2222")"
assert_eq "nothing published: no port, status 1" "|1" "$(port_of 8080 "")"
assert_eq "a UDP 80 isn't a web port" "|1" "$(port_of 8080 "80/udp -> 0.0.0.0:9999")"

echo "docker_compose_up, docker_compose_down and cleanup when Compose fails"
COMPOSE="stand-in"
# shellcheck disable=SC2034  # docker_compose_up reads it
DOCKER_VOLUMES=true
COMPOSE_RC=0
clv_compose() { echo "compose $*"; [ "$COMPOSE_RC" = 0 ] || echo "compose's own message" >&2; return "$COMPOSE_RC"; }
# called FUNCTION ARGS...: its status, and whether its output has each phrase below; as test.sh calls it, where
# errexit is off (run_url_update_test runs in an if).
called() {
  local out rc=0 said=""
  out="$("$@" 2>&1)" || rc=$?
  case "$out" in *"Application started"*) said="$said started" ;; esac
  case "$out" in *"Application stopped"*) said="$said stopped" ;; esac
  case "$out" in *"Cleanup complete"*) said="$said cleaned" ;; esac
  case "$out" in *"Docker Compose couldn't"*) said="$said couldn't" ;; esac
  case "$out" in *"compose's own message"*) said="$said message" ;; esac
  echo "$rc$said"
}
assert_eq "a start that works" "0 started" "$(COMPOSE_RC=0; called docker_compose_up "$WORK" t1.test.clv 8080)"
assert_eq "a start that fails: status 1, Compose's message, no \"started\"" "1 couldn't message" \
  "$(COMPOSE_RC=18; called docker_compose_up "$WORK" t1.test.clv 8080)"
assert_eq "a stop that works" "0 stopped" "$(COMPOSE_RC=0; called docker_compose_down "$WORK")"
assert_eq "a stop that fails: status 1, Compose's message, no \"stopped\"" "1 couldn't message" \
  "$(COMPOSE_RC=18; called docker_compose_down "$WORK")"
assert_eq "a cleanup that works" "0 cleaned" "$(COMPOSE_RC=0; called cleanup "$WORK")"
assert_eq "a cleanup that can't stop the app says so" "0 couldn't message" "$(COMPOSE_RC=18; called cleanup "$WORK")"
assert_eq "each goes back to the folder it was called from" "$PWD $PWD $PWD" \
  "$(COMPOSE_RC=18; docker_compose_up "$WORK" t1.test.clv 8080 > /dev/null 2>&1; a="$PWD"
     docker_compose_down "$WORK" > /dev/null 2>&1; b="$PWD"; cleanup "$WORK" > /dev/null 2>&1; echo "$a $b $PWD")"

echo "run_url_update_test's steps (stand-ins for compose, the waits and the log check)"
# The first start installs the app. Stopped part way, Moodle's next start has no URL to compare (its database has
# none yet: "No previous URL found in database"), and test.sh took that for the app's fault. So the first start gets
# the longest start any manifest allows, and the test stops when it isn't ready.
CALLS=""
READY_FIRST=0
validate_app_directory() { :; }
get_main_container_name() { echo app; }
# FAILS: the start or stop that Compose can't make, by its place among the starts and stops ("3" is the second start).
FAILS=0
nth() { [ "$(tr ' ' '\n' <<< "$CALLS" | grep -cE '^(up:|down)')" != "$FAILS" ]; }
docker_compose_up() { CALLS="${CALLS}up:$2 "; nth; }
docker_compose_down() { CALLS="${CALLS}down "; nth; }
cleanup() { CALLS="${CALLS}cleanup "; }
wait_for_container_ready() { return 0; }
wait_for_app_ready() {
  CALLS="${CALLS}wait:$2 "
  case "$CALLS" in *up:*up:*) return 0 ;; *) return "$READY_FIRST" ;; esac
}
check_logs_for_url_change() { CALLS="${CALLS}check:${4:+line} "; return 0; }
# shellcheck disable=SC2034  # run_url_update_test reads them
TEST_DOMAIN_1=t1.test.clv TEST_DOMAIN_2=t2.test.clv TEST_PORT=8080
mkdir -p "$WORK/apps/moodle" "$WORK/apps/no-url"
cp "$WORK/c/uses/docker-compose.yml" "$WORK/apps/moodle/docker-compose.yml"
cp "$WORK/c/none/docker-compose.yml" "$WORK/apps/no-url/docker-compose.yml"
# steps APP_DIR: run_url_update_test with the stand-ins; prints its status and the steps it took.
steps() { CALLS=""; run_url_update_test "$1" > /dev/null 2>&1; echo "$? $CALLS"; }
first_wait="$(CALLS=""; run_url_update_test "$WORK/apps/moodle" > /dev/null 2>&1; w="${CALLS#*wait:}"; echo "${w%% *}")"
budget="$(python3 - "$REPO" 2>/dev/null <<'PYEOF'
import glob, sys, yaml
top = 0
for f in glob.glob(sys.argv[1] + "/apps/*/clv-docker-compose.yml") + glob.glob(sys.argv[1] + "/bundles/*/clv-docker-compose.yml"):
    for svc in (yaml.safe_load(open(f)).get("services") or {}).values():
        hc = svc.get("x-clouve-healthcheck") or {}
        if hc.get("enabled"):
            top = max(top, int(hc.get("initialDelay", 0)) + int(hc.get("failureThreshold", 3)) * int(hc.get("interval", 10)))
print(top)
PYEOF
)"
if [ -z "$budget" ] || [ "$budget" = 0 ]; then
  fail "the first start's wait covers every manifest's start (not checked: python3 with PyYAML reads the manifests)"
elif [[ "$first_wait" =~ ^[0-9]+$ ]] && [ "$first_wait" -ge "$budget" ]; then
  pass "the first start's wait ($first_wait s) covers every manifest's start (the longest, $budget s)"
else
  fail "the first start's wait covers every manifest's start"; printf '       wait: %q, longest start: %q\n' "$first_wait" "$budget"
fi
assert_eq "an app with a URL: three starts, each change checked with the app's line" \
  "0 up:t1.test.clv wait:$first_wait down up:t2.test.clv wait:180 check:line down up:t1.test.clv wait:180 check:line down cleanup " \
  "$(READY_FIRST=0 steps "$WORK/apps/moodle")"
assert_eq "a first start that never answers: the test fails there, and no install is stopped for a URL change" \
  "1 up:t1.test.clv wait:$first_wait down cleanup " "$(READY_FIRST=1 steps "$WORK/apps/moodle")"
assert_eq "an app with no URL: one start, no URL steps, passed when it answers" \
  "0 up:t1.test.clv wait:$first_wait down cleanup " "$(READY_FIRST=0 steps "$WORK/apps/no-url")"
assert_eq "... and failed when it doesn't" "1 up:t1.test.clv wait:$first_wait down cleanup " \
  "$(READY_FIRST=1 steps "$WORK/apps/no-url")"
# Compose fails at one of the five starts and stops that others follow: nothing is waited for or started after it.
UP1="up:t1.test.clv " W1="wait:$first_wait " UP2="up:t2.test.clv " CHECK="wait:180 check:line "
assert_eq "Compose can't make the first start: the test fails there" "1 ${UP1}cleanup " "$(FAILS=1 steps "$WORK/apps/moodle")"
assert_eq "... nor stop it: nothing is started over it" "1 $UP1${W1}down cleanup " "$(FAILS=2 steps "$WORK/apps/moodle")"
assert_eq "... nor make the second start" "1 $UP1${W1}down ${UP2}cleanup " "$(FAILS=3 steps "$WORK/apps/moodle")"
assert_eq "... nor stop that one" "1 $UP1${W1}down $UP2${CHECK}down cleanup " "$(FAILS=4 steps "$WORK/apps/moodle")"
assert_eq "... nor make the third start" "1 $UP1${W1}down $UP2${CHECK}down ${UP1}cleanup " "$(FAILS=5 steps "$WORK/apps/moodle")"
assert_eq "an app with no URL: the same at its one start" "1 ${UP1}cleanup " "$(FAILS=1 steps "$WORK/apps/no-url")"
assert_eq "the summary names Compose, not the app" "1" \
  "$(FAILS=1; CALLS=""; run_url_update_test "$WORK/apps/moodle" 2>&1 | grep -c "TEST FAILED: Docker Compose couldn't start")"
mkdir -p "$WORK/apps/no-line-app"
cp "$WORK/c/uses/docker-compose.yml" "$WORK/apps/no-line-app/docker-compose.yml"
assert_eq "an app with a URL but no line in url_change_line: fails before it starts anything" "1 " \
  "$(steps "$WORK/apps/no-line-app")"

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sAll %d checks passed.%s\n' "$GREEN" "$PASSES" "$RESET"
  exit 0
fi
printf '%s%d of %d checks failed.%s\n' "$RED" "$FAILED" "$((PASSES + FAILED))" "$RESET"
exit 1
