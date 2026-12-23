#!/bin/bash

# ============================================================================
# start.sh's address list and test.sh's container lookup
# ============================================================================
# start.sh prints an address for each port the app publishes. Compose lists a
# port the app exposes but doesn't publish with "PublishedPort":0, and that is
# no address: start.sh leaves it out instead of printing http://localhost:0.
#
# test.sh finds the app's container by the host port Docker publishes it on.
# A compose file may publish on 127.0.0.1 only (LimeSurvey's, SuiteCRM's and
# the Customer Kit's do: their local passwords are known ones), on every
# interface (0.0.0.0, or :: on IPv6) or both. test.sh reads all three. When
# one container is published on the test's own port (TEST_PORT, the URL the
# test changes), that is the app; else the one on the lowest port is.
#
# Last, the three compose files publish on 127.0.0.1 only, and the Customer
# Kit's LimeSurvey takes test.sh's port. Its address stays on localhost:
# test.sh changes no bundle's URL (takes_test_domain).
#
# Runs copies of start.sh, test.sh and lib/ against fake apps in a temporary
# directory (the fake one is named moodle, since test.sh starts only an app
# whose URL-change line it knows), with docker, curl and sleep stubbed on a PATH that holds nothing
# else from Docker. Nothing starts, and no Docker daemon is needed.
#
# Usage: bash tests/start-test-ports.test.sh
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else
  fail "$1"; printf '       wanted: %q\n' "$3"; printf '%s\n' "$2" | sed -n '1,15s/^/       | /p'; fi; }
assert_lacks() { if [[ "$2" != *"$3"* ]]; then pass "$1"; else
  fail "$1"; printf '       did not want: %q\n' "$3"; fi; }

# The check for pipes into a grep that stops early (tests/lib/early-grep.sh says why).
# shellcheck source=lib/early-grep.sh
. "$SCRIPT_DIR/lib/early-grep.sh"
early_grep_check pass fail "$SCRIPT_DIR/start-test-ports.test.sh" || fail "tests/lib/early-grep.sh is there and runs"

# ============================================================================
# The sandbox: copies of the scripts and lib/, one fake app, and the stubs
# ============================================================================
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
M="$WORK/magneto"
mkdir -p "$M/apps/moodle" "$WORK/tools" "$WORK/docker"
cp "$REPO/start.sh" "$REPO/test.sh" "$M/"
cp -R "$REPO/lib" "$M/lib"
# Two containers that publish a port, and a database that doesn't. The first container_name isn't the app's.
cat > "$M/apps/moodle/docker-compose.yml" <<'EOF'
services:
  api:
    image: port-test-image:latest
    container_name: moodle-api
    ports:
      - "127.0.0.1:8081:80"
  web:
    image: port-test-image:latest
    container_name: moodle-web
    environment:
      - SITE_URL=http://${TEST_DOMAIN:-localhost}:${TEST_PORT:-8080}
    ports:
      - "127.0.0.1:${TEST_PORT:-8080}:80"
  db:
    image: port-test-db:latest
    container_name: moodle-db
EOF

for t in bash sh dirname basename cat cut grep sed sort head tail tr wc find chmod rm mkdir ls env python3 date mktemp uniq; do
  p="$(command -v "$t" 2>/dev/null)" && ln -s "$p" "$WORK/tools/$t"
done
LOG="$WORK/calls.log"
# STUB_PORTS: one "<container> <docker ps Ports column>" per line. STUB_JSON: what `docker compose ps --format json`
# prints.
cat > "$WORK/docker/docker" <<'EOF'
#!/bin/bash
printf 'docker %s\n' "$*" >> "$STUB_LOG"
if [ "${1:-}" = compose ]; then
  shift
  case "$1" in
    version) echo "Docker Compose version v2.99.0-stub" ;;
    config) echo '{"name":"moodle","services":{}}' ;;
    ps)
      case " $* " in
        *" --format json "*) printf '%s\n' "$STUB_JSON" ;;
        *) echo "NAME  IMAGE  STATUS" ;;
      esac ;;
  esac
  exit 0
fi
case "${1:-}" in
  ps)
    name=""
    for a in "$@"; do case "$a" in name=*) name="${a#name=^}"; name="${name%\$}" ;; esac; done
    if [ -n "$name" ]; then
      while read -r c ports; do [ "$c" = "$name" ] && printf '%s\n' "$ports"; done <<< "$STUB_PORTS"
    fi ;;
  logs) echo "SITE_URL has changed to http://t2.test.clv:9090 from http://t1.test.clv:9090" ;;
esac
exit 0
EOF
printf '#!/bin/sh\nprintf "HTTP/1.1 200 OK\\r\\n\\r\\n"\n' > "$WORK/tools/curl"
printf '#!/bin/sh\nexit 0\n' > "$WORK/tools/sleep"   # test.sh's own waits; the stubs answer at once
chmod +x "$WORK/docker/docker" "$WORK/tools/curl" "$WORK/tools/sleep"

# run SCRIPT ARGS...: one script in the sandbox; its output in $out, its status in $rc, the Docker calls in $calls.
run() {
  : > "$LOG"
  out="$(cd "$M" && PATH="$WORK/docker:$WORK/tools" STUB_LOG="$LOG" "$@" < /dev/null 2>&1)"
  rc=$?
  calls="$(cat "$LOG")"
}

# ============================================================================
# 1. start.sh lists the published ports only
# ============================================================================
echo "1. start.sh lists the addresses of published ports, and no port 0"
STUB_PORTS=""
# What Compose v2 prints: one object per container. The database exposes 3306 and publishes nothing.
STUB_JSON='{"Name":"moodle-db","Publishers":[{"URL":"","TargetPort":3306,"PublishedPort":0,"Protocol":"tcp"}]}
{"Name":"moodle-web","Publishers":[{"URL":"127.0.0.1","TargetPort":80,"PublishedPort":8080,"Protocol":"tcp"}]}'
export STUB_PORTS STUB_JSON
run ./start.sh moodle --docker-volumes
assert_eq "start.sh moodle: exit 0" 0 "$rc"
assert_contains "it prints the published port's address" "$out" "http://localhost:8080"
assert_lacks "and no address for a port that is not published" "$out" "http://localhost:0"
STUB_JSON='{"Name":"moodle-db","Publishers":[{"URL":"","TargetPort":3306,"PublishedPort":0,"Protocol":"tcp"}]}'
run ./start.sh moodle --docker-volumes
assert_lacks "with no port published, no address at all" "$out" "http://localhost:"
assert_contains "and it says where to look instead" "$out" "Check docker-compose.yml for port mappings"

# ============================================================================
# 2. test.sh finds the app's container on 127.0.0.1, 0.0.0.0 and ::
# ============================================================================
echo
echo "2. test.sh finds the app's container by its published port"
# lookup PORTS...: test.sh apps/moodle on port 9090, with each container published as given ("<name> <Ports>"
# lines). Prints which container test.sh names as the main one, and whether it fell back to guessing by name.
lookup() {
  STUB_PORTS="$(printf '%s\n' "$@")"
  export STUB_PORTS
  run ./test.sh apps/moodle t1.test.clv t2.test.clv 9090 --docker-volumes
  printf '%s %s' "$(sed -n 's/^.*Main container: \([a-z-]*\).*$/\1/p' <<< "$out")" \
    "$(if [[ "$out" == *"falling back to exclusion-based detection"* ]]; then echo guessed; else echo found; fi)"
}
assert_eq "published on 127.0.0.1 only, the container on the test's port is the app" "moodle-web found" \
  "$(lookup "moodle-api 127.0.0.1:8081->80/tcp" "moodle-web 127.0.0.1:9090->80/tcp" "moodle-db 3306/tcp")"
assert_eq "on 0.0.0.0 and ::, as other apps publish, the same" "moodle-web found" \
  "$(lookup "moodle-api 0.0.0.0:8081->80/tcp, :::8081->80/tcp" "moodle-web 0.0.0.0:9090->80/tcp, :::9090->80/tcp" "moodle-db 3306/tcp")"
assert_eq "with no container on the test's port, the one on the lowest port" "moodle-api found" \
  "$(lookup "moodle-api 127.0.0.1:8081->80/tcp" "moodle-web 127.0.0.1:9091->80/tcp" "moodle-db 3306/tcp")"
assert_eq "with nothing published, test.sh guesses by name, as before" "moodle-api guessed" \
  "$(lookup "moodle-api 80/tcp" "moodle-web 80/tcp" "moodle-db 3306/tcp")"

# ============================================================================
# 3. The Customer Kit's compose files
# ============================================================================
echo
echo "3. LimeSurvey's, SuiteCRM's and the Customer Kit's compose files publish on 127.0.0.1"
bad=""
for f in apps/limesurvey/docker-compose.yml apps/suitecrm/docker-compose.yml bundles/crm-kit/docker-compose.yml; do
  while IFS= read -r line; do
    [[ "$line" =~ ^\"127\.0\.0\.1: ]] || bad="$bad $f:$line"
  done < <(sed -n '/^[[:space:]]*ports:/,/^[[:space:]]*[a-z_]*:/{s/^[[:space:]]*-[[:space:]]*//p}' "$REPO/$f")
done
assert_eq "every published port is on 127.0.0.1" "" "$bad"
assert_contains "the kit's LimeSurvey is published on test.sh's port" "$(cat "$REPO/bundles/crm-kit/docker-compose.yml")" \
  '"127.0.0.1:${TEST_PORT:-8080}:8080"'
assert_contains "and its address follows test.sh's port" "$(cat "$REPO/bundles/crm-kit/docker-compose.yml")" \
  'PUBLIC_URL: http://localhost:${TEST_PORT:-8080}'

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}start.sh's and test.sh's port checks passed.${NC}\n"
  exit 0
fi
printf "${RED}start.sh's and test.sh's port checks failed.${NC}\n"
exit 1
