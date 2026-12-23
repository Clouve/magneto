#!/bin/bash

# ============================================================================
# Compose Command Test Script
# ============================================================================
# Checks that start.sh, stop.sh, logs.sh, status.sh and test.sh run Docker
# Compose the way this machine has it: the plugin (`docker compose`) when
# Docker has it, else the standalone `docker-compose`, and that each stops
# with one plain message, running nothing, when the machine has neither.
# And the argument rule (D503-1301, D503-1306): -h or --help prints each
# script's help with status 0 (alone; test.sh's anywhere), and an argument
# a script doesn't take is refused with status 2; neither makes any call.
# lib/compose.sh makes that choice (as lib/new-disk-volumes.sh's nd_compose
# does); the scripts' hints name the command they ran.
#
# Runs copies of the scripts against a fake app in a temporary directory,
# with `docker`, `docker-compose`, `curl` and `sleep` stubbed on a PATH that
# holds nothing else from Docker. Every call is recorded; nothing starts, and
# no Docker daemon is needed.
#
# Usage: bash tests/compose-command.test.sh
# ============================================================================

# shellcheck disable=SC2016  # the single-quoted scripts are for the bash -c that runs them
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
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       wanted: %q\n' "$3"; printf '%s\n' "$2" | sed -n '1,15s/^/       | /p'; fi; }
assert_lacks() { if ! grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       did not want: %q\n' "$3"; grep -F -- "$3" <<< "$2" | sed -n '1,5s/^/       | /p'; fi; }

# ============================================================================
# Sandbox: copies of the scripts and lib/, one fake app, and the stubs
# (the app is named moodle and logs its line, since test.sh starts only an app
# whose URL-change line it knows)
# ============================================================================
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
M="$WORK/magneto"
mkdir -p "$M/apps/moodle" "$WORK/tools" "$WORK/docker" "$WORK/v1"
cp "$REPO/start.sh" "$REPO/stop.sh" "$REPO/logs.sh" "$REPO/status.sh" "$REPO/test.sh" "$M/"
cp -R "$REPO/lib" "$M/lib"
cat > "$M/apps/moodle/docker-compose.yml" <<'EOF'
services:
  app:
    image: cmd-test-image:latest
    container_name: moodle-web
    environment:
      - SITE_URL=http://${TEST_DOMAIN:-localhost}:${TEST_PORT:-8080}
    ports:
      - "${TEST_PORT:-8080}:80"
EOF

# The tools the scripts use, and nothing else, so a real docker-compose (or docker) on this machine can't answer.
for t in awk bash sh dirname basename cat cut grep sed sort head tail tr wc find chmod rm mkdir ls env python3 date mktemp; do
  p="$(command -v "$t" 2>/dev/null)" && ln -s "$p" "$WORK/tools/$t"
done
LOG="$WORK/calls.log"

# One body for both stubs: what Compose itself answers. $1 names the stub ("docker compose" or "docker-compose").
cat > "$WORK/compose-answers" <<'EOF'
who="$1"; shift
printf '%s %s\n' "$who" "$*" >> "$STUB_LOG"
case "$1" in
  version) echo "Docker Compose version v2.99.0-stub" ;;
  config) echo '{"name":"moodle","services":{"app":{"image":"cmd-test-image:latest"}}}' ;;
  ps)
    case " $* " in
      *" --services "*) [ -n "${STUB_RUNNING:-}" ] && echo app ;;
      *" -q "*) [ -n "${STUB_RUNNING:-}" ] && echo 0123456789ab ;;
      *" --format json "*) echo '{"Name":"moodle-web","Publishers":[{"PublishedPort":8080}],"PublishedPort":8080}' ;;
      *) echo "NAME  IMAGE  STATUS"; echo "moodle-web  cmd-test-image:latest  Up 1 second" ;;
    esac ;;
esac
exit 0
EOF
cat > "$WORK/docker/docker" <<EOF
#!/bin/bash
if [ "\${1:-}" = compose ]; then
  shift
  if [ -z "\${STUB_PLUGIN:-}" ]; then
    printf 'docker %s\n' "compose \$*" >> "\$STUB_LOG"
    echo "docker: unknown command: docker compose" >&2
    exit 1
  fi
  . "$WORK/compose-answers" "docker compose" "\$@"
fi
printf 'docker %s\n' "\$*" >> "\$STUB_LOG"
case "\${1:-}" in
  ps) case " \$* " in
        *" {{.Ports}} "*) echo "0.0.0.0:8080->80/tcp" ;;
        *) echo "0123456789ab   cmd-test-image:latest   Up   moodle-web" ;;
      esac ;;
  port) echo "80/tcp -> 0.0.0.0:8080" ;;
  logs) echo "  ✓ URL has changed!" ;;
esac
exit 0
EOF
cat > "$WORK/v1/docker-compose" <<EOF
#!/bin/bash
. "$WORK/compose-answers" "docker-compose" "\$@"
EOF
printf '#!/bin/sh\nprintf "HTTP/1.1 200 OK\\r\\n\\r\\n"\n' > "$WORK/tools/curl"
printf '#!/bin/sh\nexit 0\n' > "$WORK/tools/sleep"   # test.sh's own waits; the stubs answer at once
chmod +x "$WORK/docker/docker" "$WORK/v1/docker-compose" "$WORK/tools/curl" "$WORK/tools/sleep"

# run_in MACHINE SCRIPT ARGS...: one script in the sandbox, its output in $out, its status in $rc, and the calls it
# made in $calls. MACHINE: plugin (Docker with the plugin), v1 (docker-compose only), both, or neither.
run_in() {
  local machine="$1" path plugin=""
  shift
  case "$machine" in
    plugin)  path="$WORK/docker:$WORK/tools"; plugin=1 ;;
    v1)      path="$WORK/docker:$WORK/v1:$WORK/tools" ;;
    both)    path="$WORK/docker:$WORK/v1:$WORK/tools"; plugin=1 ;;
    neither) path="$WORK/docker:$WORK/tools" ;;
  esac
  : > "$LOG"
  out="$(cd "$M" && PATH="$path" STUB_LOG="$LOG" STUB_PLUGIN="$plugin" STUB_RUNNING="${RUNNING-1}" \
    "$@" < /dev/null 2>&1)"
  rc=$?
  # What Compose was asked to do, without the probes that pick it.
  calls="$(grep -E '^(docker compose|docker-compose) ' "$LOG" | grep -vE '^(docker compose|docker-compose) version' || true)"
}

# The sandbox has no docker-compose but the stub, or the checks below would prove nothing.
assert_eq "the sandbox's PATH has no other docker-compose" "" \
  "$(PATH="$WORK/docker:$WORK/tools" command -v docker-compose || true)"

# ============================================================================
# 1. Each script on each kind of machine
# ============================================================================
# check_script LABEL WANT... -- SCRIPT ARGS...: on plugin and both, each WANT runs as `docker compose WANT` and nothing
# runs as docker-compose; on v1, each runs as `docker-compose WANT` and nothing as `docker compose`.
check_script() {
  local label="$1" machine runner other want
  shift
  local wants=()
  while [ "$1" != "--" ]; do wants+=("$1"); shift; done
  shift
  for machine in plugin both v1; do
    if [ "$machine" = v1 ]; then runner="docker-compose"; other="docker compose"
    else runner="docker compose"; other="docker-compose"; fi
    run_in "$machine" "$@"
    assert_eq "$label on $machine: exit 0" 0 "$rc"
    for want in "${wants[@]}"; do
      assert_contains "... runs $runner $want" "$calls" "$runner $want"
    done
    assert_lacks "... and never $other" "$calls" "$other "
  done
}

echo "1. The scripts run the Compose this machine has"
check_script "start.sh moodle" "config --format json" "up -d" "ps" -- ./start.sh moodle
check_script "start.sh moodle --cleanup" "down -v" "up -d" -- ./start.sh moodle --cleanup
check_script "start.sh moodle --docker-volumes" "up -d" -- ./start.sh moodle --docker-volumes
check_script "stop.sh moodle" "down" -- ./stop.sh moodle
check_script "stop.sh moodle --cleanup" "down -v" -- ./stop.sh moodle --cleanup
check_script "logs.sh moodle" "logs --tail=100" -- ./logs.sh moodle
check_script "logs.sh moodle -f app" "logs -f app" -- ./logs.sh moodle -f app
check_script "status.sh moodle" "ps --services --filter status=running" "ps -q" -- ./status.sh moodle
check_script "test.sh apps/moodle" "up -d" "down" -- ./test.sh apps/moodle
run_in v1 ./test.sh apps/moodle
assert_eq "... test.sh starts and stops the app three times on v1" "3 4" \
  "$(grep -c '^docker-compose up -d' <<< "$calls") $(grep -c '^docker-compose down' <<< "$calls")"

# ============================================================================
# 2. The hints name the command that ran
# ============================================================================
echo
echo "2. The hints name the command that ran"
for machine in plugin v1; do
  if [ "$machine" = v1 ]; then runner="docker-compose"; else runner="docker compose"; fi
  run_in "$machine" ./start.sh moodle
  assert_contains "start.sh on $machine: the logs hint" "$out" "For logs: $runner logs -f"
  assert_contains "... the stop hint" "$out" "To stop: $runner down"
  assert_contains "... and the published port" "$out" "http://localhost:8080"
  RUNNING="" run_in "$machine" ./status.sh moodle
  assert_contains "status.sh on $machine, nothing running: the start hint" "$out" "To start: $runner up -d"
done

# ============================================================================
# 3. Neither: one message, nothing run
# ============================================================================
echo
echo "3. A machine with neither stops each script before it runs anything"
NOCOMPOSE="Docker Compose isn't installed: this machine has neither the docker compose plugin nor docker-compose"
for script in "./start.sh moodle" "./start.sh moodle --cleanup" "./stop.sh moodle" "./logs.sh moodle" \
  "./status.sh moodle" "./test.sh apps/moodle"; do
  # shellcheck disable=SC2086  # the script and its arguments, split on purpose
  run_in neither $script
  assert_eq "$script with neither: exit 1" 1 "$rc"
  assert_contains "... says why" "$out" "$NOCOMPOSE"
  assert_eq "... and runs no Compose command" "" "$calls"
  assert_eq "... and no other docker command" "" "$(grep -vE '^docker compose version' "$LOG" || true)"
done

# ============================================================================
# 4. lib/compose.sh on its own
# ============================================================================
echo
echo "4. lib/compose.sh"
for machine in plugin both v1 neither; do
  case "$machine" in
    v1) want="docker-compose|0" ;;
    neither) want="|1" ;;
    *) want="docker compose|0" ;;
  esac
  run_in "$machine" bash -c '. lib/compose.sh; c="$(clv_compose_command)"; printf "%s|%s" "$c" "$?"'
  assert_eq "clv_compose_command on $machine" "$want" "$out"
done
run_in plugin bash -c 'set -u; . lib/compose.sh; clv_compose ps --services --filter status=running; echo "rc $?"'
assert_eq "clv_compose passes its arguments and Compose's status through" "app|rc 0|docker compose ps --services --filter status=running" \
  "$(printf '%s' "$out" | tr '\n' '|')|$calls"
run_in v1 bash -c '. lib/compose.sh; set -o | grep -E "^(errexit|nounset|pipefail) " | tr -s " \t" " " | tr "\n" ";"'
assert_eq "sourcing it changes no shell option" "errexit off;nounset off;pipefail off;" "$out"

# ============================================================================
# 5. The argument rule: help (0) and refusals (2), with no call at all
# ============================================================================
echo
echo "5. -h or --help prints help (0); an argument a script doesn't take is refused (2); neither calls anything"
for script in start.sh stop.sh status.sh; do
  for h in --help -h; do
    run_in plugin "./$script" "$h"
    assert_eq "$script $h: exit 0, no call at all" "0|" "$rc|$(cat "$LOG")"
    assert_contains "... prints its usage" "$out" "Usage Modes:"
  done
  run_in plugin bash -c "cd apps/moodle && ../../$script --help"
  assert_eq "$script --help from the app's folder: exit 0, no call at all" "0|" "$rc|$(cat "$LOG")"
done
for args in "start.sh moodle x" "start.sh moodle moodle" "start.sh moodle --bogus" "start.sh --bogus" \
  "start.sh moodle --help" "stop.sh moodle x" "stop.sh moodle --help" "stop.sh --bogus" "status.sh moodle x" \
  "status.sh --bogus" "status.sh moodle --help" "test.sh apps/moodle --bogus" "test.sh apps/moodle -x" \
  "test.sh apps/moodle bad_host" "test.sh apps/moodle t1.example.com t2.example.com 80a" \
  "test.sh apps/moodle t1.example.com t2.example.com 70000" "test.sh apps/moodle t1.example.com t2.example.com 0" \
  "test.sh apps/moodle a.example b.example 8080 extra"; do
  # shellcheck disable=SC2086  # the script and its arguments, split on purpose
  run_in plugin ./$args
  assert_eq "$args: exit 2, no call at all" "2|" "$rc|$(cat "$LOG")"
  assert_contains "... and says nothing ran" "$out" "Nothing was"
done
for args in "--help" "-h" "apps/moodle --help" "apps/moodle t1.example.com t2.example.com 9090 -h"; do
  # shellcheck disable=SC2086  # the arguments, split on purpose
  run_in plugin ./test.sh $args
  assert_eq "test.sh $args: exit 0, no call at all" "0|" "$rc|$(cat "$LOG")"
  assert_contains "... prints its usage" "$out" "Usage: ./test.sh <app-path>"
done
run_in plugin ./test.sh apps/moodle t1.example.com t2.example.com 9090 --docker-volumes
assert_eq "test.sh with both domains, a port and --docker-volumes still runs: exit 0" 0 "$rc"
assert_contains "... and starts the app" "$calls" "up -d"

echo
if [ "$FAILED" -eq 0 ]; then
  echo "All compose-command checks passed"
  exit 0
fi
echo "Some compose-command checks FAILED"
exit 1
