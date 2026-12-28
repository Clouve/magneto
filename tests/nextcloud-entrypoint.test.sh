#!/bin/bash

# ============================================================================
# Nextcloud entrypoint test
# ============================================================================
# apps/nextcloud/image/installer/entrypoint.sh runs as root. From release
# 5.0.3 it execs tini first, and tini runs it again as its child, which hands
# over to the official entrypoint. Its first steps run before the database
# answers, and nothing else tests them where they run: in the built image,
# under tini. This test starts that image with no network and a database host
# that can't resolve, so the entrypoint waits for the database (step 6) and
# stays there, and checks what it did up to that point:
#   - step 0: PID 1 is tini, and /proc/1/environ, which the AI Assistant
#     reads, holds the cleaned admin login (Jose_Garcia for José_García) and
#     the decoded email (o'brien@... for o&apos;brien@...), once each, and the
#     passwords. Before the first install (no version.php on the volume) it
#     also holds MYSQL_HOST, MYSQL_DATABASE, MYSQL_USER and MYSQL_PASSWORD,
#     copied from NEXTCLOUD_DB_*, as 5.0.2's PID 1 did. The login is logged
#     once, and no marker variable is left (5.0.2 had one);
#   - step 1: what the entrypoint starts gets none of the passwords
#     (NEXTCLOUD_ADMIN_PASSWORD, NEXTCLOUD_DB_PASSWORD, MYSQL_PASSWORD,
#     CLOUVE_OPS_PASSWORD) and no MYSQL_*, on a first start or a later one.
#     On a later start (version.php there) NEXTCLOUD_ADMIN_PASSWORD isn't
#     needed;
#   - step 1 again: a first start without NEXTCLOUD_ADMIN_PASSWORD exits 1 and
#     says why, without printing any value, and leaves the volume empty. A
#     version.php left there would make every later start skip the install;
#   - step 1, the volume's top folder: on a new Kubernetes disk it is root's,
#     mode 755, with lost+found in it (the other cases start on a Docker
#     volume, which Docker fills from the image, so their folder is
#     www-data's). It becomes www-data's, 1777, as in the image, what is in it
#     stays as it was, it is logged once, and www-data can then make the init
#     lock there, which failed on UAT on 2026-10-26. A folder of www-data's
#     with mode 755, as an older image's first install left one, stays as it
#     is;
#   - step 4: a restore marker in data/clouve-backups, a folder only root can
#     enter, gets a warning and a note in /run/clouve that www-data, which
#     runs the hooks, can see. Once the marker is gone, the next start removes
#     the note, which a docker restart would otherwise keep;
#   - steps 4 and 5: no password in Valkey's environment. www-data
#     (valkey-server's user) can read /proc/<pid>/environ of valkey-server,
#     but Valkey writes its process title over that memory as it starts, so
#     the test also reads the environment Valkey is started with, that of
#     start-valkey.sh and runuser, as root. Of root's processes, /proc shows
#     one only for tini and the entrypoint (and its own subshells, which share
#     the environment it started with), so nothing it starts has one. sshd
#     gets CLOUVE_OPS_PASSWORD on its kit's stdin. clouve-ops still logs in
#     over SSH with the password, and a wrong one is refused;
#   - 14.1 n1, the official entrypoint's upgrade copy: root's rsync, with the
#     options the image's /entrypoint.sh gives it, into a tree of www-data's
#     while a www-data loop swaps a destination folder for a link to a
#     root-only folder (RD-KIT5's race, two runs of six copies), writes and
#     removes nothing through the link. A base image with an rsync, or
#     options, that follow such a link fails it. And a link that www-data left
#     standing where the image has a folder is replaced by a real folder with
#     the image's file in it, the root-only folder unchanged: rsync's -K
#     (--keep-dirlinks) would keep the link and treat it as the folder.
# No check prints a password: the test compares them inside its own shell.
#
# The image is r0.clv.zone/e2eorg/nextcloud, which ./build.sh nextcloud builds
# (--image nextcloud=<ref> or NC_TEST_IMAGE names another). The test first checks that the image's
# installer folder, hooks and persona match this checkout, and stops if they
# don't, so it never passes against an old build. Nothing here needs the
# network. Every container and volume it makes is named nc-tf-ep-<the run's
# PID>-* (NC_EP_TEST_PREFIX names another prefix), and it removes those when it
# exits and nothing else, so two runs at once don't touch each other's (D503-149).
#
# Usage: bash tests/nextcloud-entrypoint.test.sh [--image nextcloud=<ref>]
# Exit status: 0 when every check passes, 1 when one fails, 2 without Docker
# or without the image.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# stdout_check: only the signal writer holds the container's stdout (installer/clouve-signal.sh, D503-570)
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
IMAGE_DIR="$REPO_DIR/apps/nextcloud/image"
IMAGE="${NC_TEST_IMAGE:-r0.clv.zone/e2eorg/nextcloud:latest}"
while [ $# -gt 0 ]; do
  case "$1 ${2:-}" in
    "--image nextcloud="?*) IMAGE="${2#*=}"; shift 2 ;;
    *) echo "usage: bash tests/nextcloud-entrypoint.test.sh [--image nextcloud=<ref>]" >&2; exit 2 ;;
  esac
done
PREFIX="${NC_EP_TEST_PREFIX:-nc-tf-ep-$$-}"    # every container and volume this run makes begins with this
WAIT_SECONDS=90

# Made-up secrets for the containers. The test fails if any of them shows in what a container prints.
DB_PW="db-pw-3f9a1c0e"
ADMIN_PW="admin-pw-7d2e4b19"
OPS_PW="ops-pw-c81f5a62"
# A name that never resolves. With --network none no name does, and .invalid is reserved for that.
DB_HOST="nc-tf-ep-db.invalid"

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'

FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=1; }
# assert_eq <label> <expected> <actual>
assert_eq() {
  if [[ "$3" == "$2" ]]; then
    pass "$1"
  else
    fail "$1"
    printf '       expected: %q\n       actual:   %q\n' "$2" "$3"
  fi
}
# assert_contains <label> <text> <needle>
assert_contains() {
  if [[ "$2" == *"$3"* ]]; then
    pass "$1"
  else
    fail "$1"
    printf '       wanted: %q\n' "$3"
  fi
}
# assert_lacks <label> <text> <needle>: prints only the label when it fails, since the needle can be a secret.
assert_lacks() {
  if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1"; fi
}

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "This test needs the image $IMAGE. Build it with ./build.sh nextcloud (or name another with NC_TEST_IMAGE)." >&2
  exit 2
fi

# Removes this run's containers and volumes (named $PREFIX*), and nothing else.
remove_test_resources() {
  local name
  while IFS= read -r name; do
    case "$name" in
      "$PREFIX"*) docker rm -f -v "$name" >/dev/null 2>&1 ;;
    esac
  done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)
  while IFS= read -r name; do
    case "$name" in
      "$PREFIX"*) docker volume rm -f "$name" >/dev/null 2>&1 ;;
    esac
  done < <(docker volume ls -q 2>/dev/null)
}
trap remove_test_resources EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
remove_test_resources    # leftovers of a run that was killed

# --- the image matches this checkout -------------------------------------------
echo "Nextcloud entrypoint ($IMAGE)"
# shellcheck disable=SC2016  # the script is for the sh inside the container
# Both sides sort in the C locale: the host's locale and the image's would order some names differently.
in_image="$(docker run --rm --name "${PREFIX}sums" --network none --entrypoint sh "$IMAGE" -c '
  cd /clouve/nextcloud/installer && find . -type f | LC_ALL=C sort | xargs sha256sum
  cd /docker-entrypoint-hooks.d && find . -name 10-clouve.sh | LC_ALL=C sort | xargs sha256sum
  cd /clouve/context && find . -type f | LC_ALL=C sort | xargs sha256sum' 2>&1)"
in_tree="$( (cd "$IMAGE_DIR/installer" && find . -type f | LC_ALL=C sort | xargs sha256sum
             cd "$IMAGE_DIR/installer/hooks" && find . -name 10-clouve.sh | LC_ALL=C sort | xargs sha256sum
             cd "$IMAGE_DIR/context" && find . -type f | LC_ALL=C sort | xargs sha256sum) 2>&1)"
if [[ -n "$in_tree" && "$in_image" == "$in_tree" ]]; then
  pass "the image's installer, hooks and persona are this checkout's"
else
  fail "the image's installer, hooks and persona are this checkout's: rebuild it with ./build.sh nextcloud"
  diff <(printf '%s\n' "$in_tree") <(printf '%s\n' "$in_image") | sed 's/^/       /' | head -n 20
  echo
  printf '%sNextcloud entrypoint checks failed.%s\n' "$RED" "$RESET"
  exit 1
fi
# The official entrypoint opens its init lock as root. With `9>` a symlink that www-data put there would make root create
# or truncate any file, so the build changes it to `9<`, a read-only open.
# shellcheck disable=SC2016  # the script is for the sh inside the container
lock_opens="$(docker run --rm --name "${PREFIX}lockopen" --network none --entrypoint sh "$IMAGE" -c '
  grep -c ") 9< /var/www/html/nextcloud-init-sync.lock\$" /entrypoint.sh
  grep -c "9> */var/www/html/nextcloud-init-sync.lock" /entrypoint.sh' 2>&1)"
if [[ "$lock_opens" == $'1\n0' ]]; then
  pass "the official entrypoint opens its init lock read-only (9<), and nowhere with 9>"
else
  fail "the official entrypoint should open its init lock read-only (9<) once and never with 9> (got: $(tr '\n' ' ' <<<"$lock_opens"))"
fi
# It also reads the volume's version.php, PHP that www-data can change. The build makes it run that file as www-data,
# through upstream's own run_as, as it runs occ (installer/patch-official-entrypoint.sh).
# shellcheck disable=SC2016  # the script is for the sh inside the container
version_reads="$(docker run --rm --name "${PREFIX}verread" --network none --entrypoint sh "$IMAGE" -c '
  grep -cF "installed_version=\"\$(run_as '"'"'php -d display_errors=stderr -r " /entrypoint.sh
  grep -cF "installed_version=\"\$(php -r " /entrypoint.sh' 2>&1)"
if [[ "$version_reads" == $'1\n0' ]]; then
  pass "the official entrypoint reads the volume's version.php as www-data (run_as), never as root"
else
  fail "the official entrypoint should read version.php through run_as once and never as root (got: $(tr '\n' ' ' <<<"$version_reads"))"
fi

# --- helpers --------------------------------------------------------------------
# start_nc <name> <admin user> [docker run options...]: starts $PREFIX<name> on the volume $PREFIX<name>, with the
# database settings, the admin's email and the clouve-ops password. The options add the rest (NEXTCLOUD_ADMIN_PASSWORD).
start_nc() {
  local name="$1" admin="$2"
  shift 2
  docker run -d --name "$PREFIX$name" --network none -v "$PREFIX$name:/var/www/html" \
    -e "NEXTCLOUD_DB_HOST=$DB_HOST" -e NEXTCLOUD_DB_NAME=nextcloud -e NEXTCLOUD_DB_USER=nextcloud \
    -e "NEXTCLOUD_DB_PASSWORD=$DB_PW" -e NEXTCLOUD_URL=http://localhost:8080 \
    -e "NEXTCLOUD_ADMIN_USER=$admin" -e 'NEXTCLOUD_ADMIN_EMAIL=o&apos;brien@example.com' \
    -e "CLOUVE_OPS_PASSWORD=$OPS_PW" "$@" "$IMAGE" >/dev/null
}

# wait_for_db_wait <name> [<count>]: 0 once the entrypoint has logged <count> times (1 when not given) that it waits for
# the database, 2 when the container stopped first, 1 after WAIT_SECONDS. A container that Docker restarted keeps the
# log of its earlier start, so the second start's wait is the second line.
wait_for_db_wait() {
  local c="$PREFIX$1" want="${2:-1}" i
  for ((i = 0; i < WAIT_SECONDS; i++)); do
    # docker logs: read again until the line is there
    if [[ "$(docker logs "$c" 2>&1 | grep -cF "waiting for the database at $DB_HOST")" -ge "$want" ]]; then
      return 0
    fi
    if [[ "$(docker inspect --format '{{.State.Running}}' "$c" 2>/dev/null)" != "true" ]]; then
      return 2
    fi
    sleep 1
  done
  return 1
}

# parked <name> [<count>]: waits for the database wait (the <count>th, as wait_for_db_wait) and records whether it came,
# then checks the container's stdout.
parked() {
  local rc
  wait_for_db_wait "$1" "${2:-1}"
  rc=$?
  case "$rc" in
    0) pass "$1: the entrypoint got as far as its wait for the database, and waits there" ;;
    2) fail "$1: the container stopped before the wait for the database" ;;
    *) fail "$1: no wait for the database within $WAIT_SECONDS s" ;;
  esac
  if [[ "$rc" -ne 0 ]]; then
    docker logs --tail 15 "$PREFIX$1" 2>&1 | sed 's/^/       /'
    return 1
  fi
  # The container's stdout is for Clouve's signal lines alone (installer/clouve-signal.sh, D503-570), and Nextcloud
  # prints none yet: it holds only the tests' own marks, and the start's lines and Apache's logs are on stderr.
  assert_eq "$1: only the signal writer holds the container's stdout (D503-570)" "" "$(stdout_check "$PREFIX$1")"
  whole_log "$PREFIX$1"
  # docker logs: its stdout alone, after whole_log's read
  assert_eq "$1: and nothing reached it but the tests' marks" "" "$(docker logs "$PREFIX$1" 2>/dev/null | grep -v '^\[clouve-test\] ')"
}

# pid1_env <name>: the environment PID 1 was started with, one VAR=value per line. It holds the test's made-up
# secrets, so it is only ever compared, never printed.
pid1_env() { docker exec "$PREFIX$1" sh -c 'tr "\0" "\n" < /proc/1/environ' 2>/dev/null; }

# child_env <name>: the environment of what the entrypoint (tini's child) starts while it waits for the database: its
# `sleep 5` between two tries. That process starts after every step before the wait, so it has what the official
# entrypoint would get.
# shellcheck disable=SC2016  # the script is for the sh inside the container
child_env() {
  docker exec "$PREFIX$1" sh -c '
    for try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      for p in /proc/[0-9]*; do
        [ "$(cat "$p/comm" 2>/dev/null)" = sleep ] || continue
        pp="$(sed -n "s/^PPid:[[:space:]]*//p" "$p/status" 2>/dev/null)"
        [ -n "$pp" ] && [ "$(sed -n "s/^PPid:[[:space:]]*//p" "/proc/$pp/status" 2>/dev/null)" = 1 ] || continue
        tr "\0" "\n" < "$p/environ" 2>/dev/null && exit 0
      done
      sleep 0.3
    done
    exit 1' 2>/dev/null
}

# value_of <env text> <NAME>: the value of NAME in VAR=value lines (the first one), or nothing.
value_of() { sed -n "s/^$2=//p" <<<"$1" | head -n 1; }

# count_of <env text> <NAME>: how many lines set NAME.
count_of() { grep -c "^$2=" <<<"$1"; }

# valkey_environ <name>: valkey-server's /proc/<pid>/environ read as www-data, its user: "bytes=N" (how much it could
# read), then the names of the variables in it, one per line. Valkey writes its process title over that memory as it
# starts, so the names are gone. proc_env reads the environment it was started with.
# shellcheck disable=SC2016  # the script is for the sh inside the container
valkey_environ() {
  docker exec -u www-data "$PREFIX$1" sh -c '
    for p in /proc/[0-9]*; do
      if [ "$(cat "$p/comm" 2>/dev/null)" = valkey-server ]; then
        echo "bytes=$(wc -c < "$p/environ")"
        tr "\0" "\n" < "$p/environ" | grep "=" | cut -d= -f1
        exit 0
      fi
    done
    echo "no valkey-server"' 2>&1
}

# proc_env <name> <comm>: the environment of the first process with this command name, read as root (so only root's
# processes), one VAR=value per line. Compared, never printed.
# shellcheck disable=SC2016  # the script is for the sh inside the container
proc_env() {
  docker exec -e "NC_TEST_COMM=$2" "$PREFIX$1" sh -c '
    for p in /proc/[0-9]*; do
      if [ "$(cat "$p/comm" 2>/dev/null)" = "$NC_TEST_COMM" ]; then tr "\0" "\n" < "$p/environ"; exit 0; fi
    done
    exit 1' 2>/dev/null
}

# expect_valkey_env <name> <MYSQL_* wanted, yes or no>: what www-data can read of valkey-server's environment, and the
# environment of the two root processes that start it (start-valkey.sh, then runuser), which is the one Valkey got.
expect_valkey_env() {
  local out bytes envs envr want
  out="$(valkey_environ "$1")"
  bytes="$(sed -n 's/^bytes=//p' <<<"$out")"
  if [[ "$bytes" =~ ^[0-9]+$ && "$bytes" -gt 0 ]]; then
    pass "$1: www-data can read valkey-server's /proc/<pid>/environ ($bytes bytes)"
  else
    fail "$1: www-data can read valkey-server's /proc/<pid>/environ"
    printf '       got: %q\n' "$out"
  fi
  if grep -qx CLOUVE_OPS_PASSWORD <<<"$out"; then
    fail "$1: and it holds no CLOUVE_OPS_PASSWORD"
  else
    pass "$1: and it holds no CLOUVE_OPS_PASSWORD"
  fi
  envs="$(proc_env "$1" start-valkey.sh)"
  envr="$(proc_env "$1" runuser)"
  assert_eq "$1: start-valkey.sh and runuser, which start valkey-server, have NEXTCLOUD_DB_NAME (the read worked)" \
    "nextcloud nextcloud" "$(value_of "$envs" NEXTCLOUD_DB_NAME) $(value_of "$envr" NEXTCLOUD_DB_NAME)"
  local var
  for var in CLOUVE_OPS_PASSWORD NEXTCLOUD_ADMIN_PASSWORD NEXTCLOUD_DB_PASSWORD MYSQL_PASSWORD; do
    assert_eq "$1: but not $var, so Valkey was started without it" "0 0" \
      "$(count_of "$envs" "$var") $(count_of "$envr" "$var")"
  done
  if [[ "$2" == yes ]]; then want="1 1"; else want="0 0"; fi
  assert_eq "$1: MYSQL_HOST in their environment: $2" "$want" "$(count_of "$envs" MYSQL_HOST) $(count_of "$envr" MYSQL_HOST)"
}

# holders_of <name> <VAR>: which running processes have VAR in their environment, one per line and each once: "1" for
# PID 1 (tini), the entrypoint and its own subshells (a fork shares the environment the entrypoint started with,
# whatever it has unset since; their command name is entrypoint.sh), and the command name for any other. --privileged:
# without CAP_SYS_PTRACE root reads the environment of root's processes only. A process that lives (it has memory) and
# still can't be read is "unread:<command name>" (D506-124). Processes started by docker exec get the container's
# configured environment, which has VAR, so the ones this check starts (marked with NC_TEST_VAR) are left out.
# shellcheck disable=SC2016  # the script is for the sh inside the container
holders_of() {
  docker exec --privileged -e "NC_TEST_VAR=$2" "$PREFIX$1" sh -c '
    for p in /proc/[0-9]*; do
      env="$(tr "\0" "\n" < "$p/environ" 2>/dev/null)" || env="$(tr "\0" "\n" < "$p/environ" 2>/dev/null)" || {
        if grep -q "^VmSize:" "$p/status" 2>/dev/null; then echo "unread:$(cat "$p/comm" 2>/dev/null)"; fi
        continue
      }
      case "$env" in *NC_TEST_VAR=*) continue ;; esac
      if printf "%s\n" "$env" | grep -q "^$NC_TEST_VAR="; then
        comm="$(cat "$p/comm" 2>/dev/null)"
        if [ "${p#/proc/}" = 1 ] || [ "$comm" = entrypoint.sh ]; then echo 1; else echo "$comm"; fi
      fi
    done | sort -u' 2>/dev/null
}

# expect_holders <name> <VAR> <expected>: holders_of gives the expected list. A process that lives for a moment (an SSH
# session ending, the sshd kit's ssh-keygen) can be caught in it, so it asks up to 10 times, a second apart. sshd itself
# never shows up: like valkey-server, it writes its process title over the memory /proc/<pid>/environ reads.
expect_holders() {
  local got i
  for ((i = 0; i < 10; i++)); do
    got="$(holders_of "$1" "$2")"
    if [[ "$got" == "$3" ]]; then break; fi
    sleep 1
  done
  assert_eq "$1: only tini and the entrypoint (the environment each started with) show $2" "$3" "$got"
}

# expect_sshd <name>: sshd listens on port 22 (it makes its host keys first, which takes a moment).
expect_sshd() {
  local i
  for ((i = 0; i < 30; i++)); do
    if docker exec "$PREFIX$1" bash -c '</dev/tcp/127.0.0.1/22' >/dev/null 2>&1; then
      pass "$1: sshd listens on port 22"
      return 0
    fi
    sleep 1
  done
  fail "$1: sshd listens on port 22"
}

# ssh_as_clouve_ops <name> <password> <command>: runs the command as clouve-ops over SSH to 127.0.0.1 inside
# $PREFIX<name> and prints what it prints, or nothing when the login fails. The image has ssh but not sshpass, so an
# askpass script hands ssh the password, which it reads from its environment.
ssh_as_clouve_ops() {
  # shellcheck disable=SC2016  # the script is for the bash inside the container
  docker exec -e "NC_TEST_PW=$2" "$PREFIX$1" bash -c '
    d="$(mktemp -d)" || exit 1
    cat > "$d/askpass" <<"EOF"
#!/bin/sh
printf "%s\n" "$NC_TEST_PW"
EOF
    chmod 700 "$d/askpass"
    SSH_ASKPASS="$d/askpass" SSH_ASKPASS_REQUIRE=force timeout 20 ssh \
      -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
      -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 clouve-ops@127.0.0.1 "$1" </dev/null 2>/dev/null
    rc=$?
    rm -rf "$d"
    exit "$rc"' _ "$3"
}

# note_exists <name>: yes or no, whether the root entrypoint's restore note, /run/clouve/restore-cut-off, is there.
note_exists() {
  docker exec "$PREFIX$1" sh -c 'if [ -e /run/clouve/restore-cut-off ]; then echo yes; else echo no; fi' 2>&1
}

# no_secret_in_logs <name>: none of the made-up secrets is in what the container printed.
no_secret_in_logs() {
  local logs
  whole_log "$PREFIX$1"
  logs="$DOCKER_LOG"
  assert_lacks "$1: the log holds no database password" "$logs" "$DB_PW"
  assert_lacks "$1: the log holds no admin password" "$logs" "$ADMIN_PW"
  assert_lacks "$1: the log holds no clouve-ops password" "$logs" "$OPS_PW"
}

# --- 1. the first start: an empty volume -----------------------------------------
echo
echo "The first start (empty volume, raw admin name José_García)"
start_nc first 'José_García' -e "NEXTCLOUD_ADMIN_PASSWORD=$ADMIN_PW" || fail "first: the container starts"
if parked first; then
  env1="$(pid1_env first)"
  assert_eq "first: /proc/1/environ has the cleaned admin login" "Jose_Garcia" "$(value_of "$env1" NEXTCLOUD_ADMIN_USER)"
  assert_eq "first: /proc/1/environ has the decoded admin email" "o'brien@example.com" "$(value_of "$env1" NEXTCLOUD_ADMIN_EMAIL)"
  assert_eq "first: /proc/1/environ sets each of the two once" "1 1" \
    "$(count_of "$env1" NEXTCLOUD_ADMIN_USER) $(count_of "$env1" NEXTCLOUD_ADMIN_EMAIL)"
  assert_eq "first: PID 1 is tini, which runs the entrypoint with its argument" \
    "/usr/bin/tini -- /clouve/nextcloud/installer/entrypoint.sh apache2-foreground" \
    "$(docker exec "${PREFIX}first" sh -c 'tr "\0" " " < /proc/1/cmdline' 2>/dev/null | sed 's/ $//')"
  whole_log "${PREFIX}first"
  assert_eq "first: the cleaned login is logged once" "1" \
    "$(grep -cxF '[nextcloud] admin login: Jose_Garcia' <<< "$DOCKER_LOG")"
  assert_eq "first: /proc/1/environ has MYSQL_HOST, MYSQL_DATABASE and MYSQL_USER from NEXTCLOUD_DB_*, as 5.0.2's did" \
    "$DB_HOST nextcloud nextcloud" \
    "$(value_of "$env1" MYSQL_HOST) $(value_of "$env1" MYSQL_DATABASE) $(value_of "$env1" MYSQL_USER)"
  if [[ "$(value_of "$env1" MYSQL_PASSWORD) $(value_of "$env1" NEXTCLOUD_ADMIN_PASSWORD)" == "$DB_PW $ADMIN_PW" ]]; then
    same=yes; else same=no; fi
  assert_eq "first: and MYSQL_PASSWORD (NEXTCLOUD_DB_PASSWORD) and the admin password, for the AI Assistant" yes "$same"
  assert_eq "first: and no marker variable" "0" "$(count_of "$env1" CLV_NC_ENTRYPOINT_REEXEC)"

  envc="$(child_env first)"
  if [[ -n "$envc" ]]; then
    pass "first: the environment of what PID 1 starts in the wait can be read (its sleep)"
  else
    fail "first: the environment of what PID 1 starts in the wait can be read (its sleep)"
  fi
  assert_eq "first: what the entrypoint starts gets no MYSQL_* (the first-install step gets them for its call)" "0 0 0 0" \
    "$(count_of "$envc" MYSQL_HOST) $(count_of "$envc" MYSQL_DATABASE) $(count_of "$envc" MYSQL_USER) $(count_of "$envc" MYSQL_PASSWORD)"
  assert_eq "first: and none of the passwords" "0 0 0" "$(count_of "$envc" NEXTCLOUD_ADMIN_PASSWORD) \
$(count_of "$envc" NEXTCLOUD_DB_PASSWORD) $(count_of "$envc" CLOUVE_OPS_PASSWORD)"
  assert_eq "first: but the cleaned login and NEXTCLOUD_DB_NAME" "Jose_Garcia nextcloud" \
    "$(value_of "$envc" NEXTCLOUD_ADMIN_USER) $(value_of "$envc" NEXTCLOUD_DB_NAME)"
  assert_eq "first: and no marker variable" "0" "$(count_of "$envc" CLV_NC_ENTRYPOINT_REEXEC)"

  expect_valkey_env first no
  expect_sshd first
  assert_eq "first: clouve-ops logs in over SSH with the password" clouve-ops "$(ssh_as_clouve_ops first "$OPS_PW" 'id -un')"
  assert_eq "first: a wrong password is refused" '' "$(ssh_as_clouve_ops first "not-$OPS_PW" 'id -un')"
  expect_holders first CLOUVE_OPS_PASSWORD 1
  expect_holders first NEXTCLOUD_ADMIN_PASSWORD 1
  expect_holders first NEXTCLOUD_DB_PASSWORD 1
  no_secret_in_logs first
fi

# --- 2. a later start: version.php is on the volume ---------------------------------
echo
echo "A later start (version.php on the volume, no NEXTCLOUD_ADMIN_PASSWORD, raw admin name Anne_O&apos;Brien)"
if docker run --rm --name "${PREFIX}seed" --network none -v "${PREFIX}later:/var/www/html" --entrypoint cp "$IMAGE" \
     /usr/src/nextcloud/version.php /var/www/html/version.php >/dev/null 2>&1; then
  pass "later: the volume holds version.php"
else
  fail "later: the volume holds version.php"
fi
start_nc later 'Anne_O&apos;Brien' || fail "later: the container starts"
if parked later; then
  env1="$(pid1_env later)"
  assert_eq "later: /proc/1/environ has the cleaned admin login" "Anne_O'Brien" "$(value_of "$env1" NEXTCLOUD_ADMIN_USER)"
  whole_log "${PREFIX}later"
  assert_lacks "later: no complaint about the missing admin password" "$DOCKER_LOG" "NEXTCLOUD_ADMIN_PASSWORD is not set"
  envc="$(child_env later)"
  if [[ -n "$envc" ]]; then
    pass "later: the environment of what PID 1 starts in the wait can be read (its sleep)"
  else
    fail "later: the environment of what PID 1 starts in the wait can be read (its sleep)"
  fi
  assert_eq "later: what the entrypoint starts gets no MYSQL_* copies" "0 0 0 0" \
    "$(count_of "$envc" MYSQL_HOST) $(count_of "$envc" MYSQL_DATABASE) $(count_of "$envc" MYSQL_USER) $(count_of "$envc" MYSQL_PASSWORD)"
  assert_eq "later: but it has NEXTCLOUD_DB_NAME" "nextcloud" "$(value_of "$envc" NEXTCLOUD_DB_NAME)"
  assert_eq "later: and none of the passwords" "0 0" \
    "$(count_of "$envc" NEXTCLOUD_DB_PASSWORD) $(count_of "$envc" CLOUVE_OPS_PASSWORD)"
  assert_eq "later: /proc/1/environ has no MYSQL_* copies, as 5.0.2's had none on a later start" "0 0" \
    "$(count_of "$env1" MYSQL_HOST) $(count_of "$env1" MYSQL_PASSWORD)"
  expect_valkey_env later no
  assert_eq "later: no restore marker, so no restore note in /run/clouve" no "$(note_exists later)"
  no_secret_in_logs later
fi

# --- 3. a later start after a restore that was cut off ------------------------------------
# The AI Assistant's restore.sh keeps RESTORE-IN-PROGRESS in data/clouve-backups, a folder only root can enter, while it
# works. The hooks run as www-data, so step 4 notes the marker in /run/clouve, where they can see it.
echo
echo "A later start after a restore that was cut off (its marker in a root-only data/clouve-backups)"
# shellcheck disable=SC2016  # the script is for the sh inside the container
if docker run --rm --name "${PREFIX}seed-restore" --network none -v "${PREFIX}restore:/var/www/html" --entrypoint sh "$IMAGE" -c '
     cp /usr/src/nextcloud/version.php /var/www/html/version.php &&
     install -d -o www-data -g www-data /var/www/html/data &&
     install -d -o root -g root -m 700 /var/www/html/data/clouve-backups &&
     printf "20261024-101500\n" > /var/www/html/data/clouve-backups/RESTORE-IN-PROGRESS &&
     chmod 600 /var/www/html/data/clouve-backups/RESTORE-IN-PROGRESS' >/dev/null 2>&1; then
  pass "restore: the volume holds version.php and a restore marker in a folder that only root can enter"
else
  fail "restore: the volume holds version.php and a restore marker in a folder that only root can enter"
fi
start_nc restore 'admin' || fail "restore: the container starts"
if parked restore; then
  whole_log "${PREFIX}restore"
  assert_contains "restore: the log says that a restore was cut off" "$DOCKER_LOG" \
    "[nextcloud] WARNING: A restore was cut off: /var/www/html/data/clouve-backups/RESTORE-IN-PROGRESS is there."
  assert_eq "restore: www-data, which runs the hooks, can't see the marker itself" no \
    "$(docker exec -u www-data "${PREFIX}restore" sh -c 'if [ -e /var/www/html/data/clouve-backups/RESTORE-IN-PROGRESS ]; then echo yes; else echo no; fi' 2>&1)"
  assert_eq "restore: so root wrote the note, root's and readable by all" "root:root 644" \
    "$(docker exec "${PREFIX}restore" stat -c '%U:%G %a' /run/clouve/restore-cut-off 2>&1)"
  assert_eq "restore: and www-data sees through it that a restore was cut off (nc_restore_cut_off, as the hooks ask)" yes \
    "$(docker exec -u www-data "${PREFIX}restore" bash -c '. /clouve/nextcloud/installer/lib.sh && if nc_restore_cut_off; then echo yes; else echo no; fi' 2>&1)"
  # The restore is finished or undone, and the container restarts. Docker keeps /run across a restart, so the note from
  # the start before is still there until step 4 removes it.
  docker exec "${PREFIX}restore" rm -f /var/www/html/data/clouve-backups/RESTORE-IN-PROGRESS
  docker restart -t 1 "${PREFIX}restore" >/dev/null 2>&1 || fail "restore: docker restart"
  if parked restore 2; then
    assert_eq "restore: after the marker is gone and Docker restarts the container, the old note is gone too" no "$(note_exists restore)"
    assert_eq "restore: and www-data sees no restore" no \
      "$(docker exec -u www-data "${PREFIX}restore" bash -c '. /clouve/nextcloud/installer/lib.sh && if nc_restore_cut_off; then echo yes; else echo no; fi' 2>&1)"
  fi
  no_secret_in_logs restore
fi

# --- 4. a first start without the admin password -------------------------------------
# The install gate checks the password after the database answers (D503-665: tests/install-gate.test.sh's no-password
# case has the stop itself). Until then the start waits as any other does, and writes nothing on the volume.
echo
echo "A first start without NEXTCLOUD_ADMIN_PASSWORD (empty volume)"
start_nc nopw 'José_García' || fail "nopw: the container starts"
if parked nopw; then
  assert_eq "nopw: while it waits, the volume is still empty, with no version.php" "" \
    "$(docker exec "${PREFIX}nopw" ls -A /var/www/html 2>&1)"
  no_secret_in_logs nopw
fi

# --- 5. a first start on a new Kubernetes disk ------------------------------------------
# A new disk (on GKE, a persistent disk's empty ext4) has a top folder of root's, mode 755, with lost+found in it, and
# www-data can make nothing there. The volume is made at /v, a path the image doesn't have, so Docker copies nothing
# into it, and lost+found then keeps Docker from copying the image's /var/www/html into it at the start.
echo
echo "A first start on a new Kubernetes disk (top folder root:root 755, with lost+found)"
if docker run --rm --name "${PREFIX}seed-disk" --network none -v "${PREFIX}disk:/v" --entrypoint sh "$IMAGE" -c '
     chown root:root /v && chmod 755 /v && mkdir -m 700 /v/lost+found' >/dev/null 2>&1; then
  pass "disk: the volume's top folder is root's, mode 755, with lost+found in it"
else
  fail "disk: the volume's top folder is root's, mode 755, with lost+found in it"
fi
assert_eq "disk: sanity check: mounted at /var/www/html it is still root's, 755" "root:root 755" \
  "$(docker run --rm --name "${PREFIX}seed-disk-stat" --network none -v "${PREFIX}disk:/var/www/html" --entrypoint stat \
     "$IMAGE" -c '%U:%G %a' /var/www/html 2>&1)"
start_nc disk admin -e "NEXTCLOUD_ADMIN_PASSWORD=$ADMIN_PW" || fail "disk: the container starts"
if parked disk; then
  # The claim comes after the install gate, so after the wait: the check runs it here, as the start does.
  assert_eq "disk: until the gate has decided, the top folder stays as it is" "root:root 755" \
    "$(docker exec "${PREFIX}disk" stat -c '%U:%G %a' /var/www/html 2>&1)"
  disk_claim="$(docker exec "${PREFIX}disk" bash -c '. /clouve/nextcloud/installer/lib.sh && nc_claim_new_volume /var/www/html' 2>&1)"
  assert_eq "disk: the top folder is now www-data's, 1777, as in the image" "www-data:root 1777" \
    "$(docker exec "${PREFIX}disk" stat -c '%U:%G %a' /var/www/html 2>&1)"
  assert_eq "disk: what is in it stays as it was" "root:root 700" \
    "$(docker exec "${PREFIX}disk" stat -c '%U:%G %a' /var/www/html/lost+found 2>&1)"
  assert_eq "disk: one line says so" 1 "$(grep -cxF \
    "[nextcloud] /var/www/html was root's, as on a new disk, so it is now www-data's (1777, as in the image)" <<< "$disk_claim")"
  # Step 8 comes after the wait, so the check runs it here, as step 8 does: nc_make_init_lock as root, which makes the
  # file as www-data. On UAT on 2026-10-26 it could not, and the official entrypoint's read-only open stopped the start.
  assert_eq "disk: www-data can now make the init lock there (step 8)" "www-data regular empty file" \
    "$(docker exec "${PREFIX}disk" bash -c '. /clouve/nextcloud/installer/lib.sh && nc_make_init_lock &&
       stat -c "%U %F" /var/www/html/nextcloud-init-sync.lock' 2>&1)"
  no_secret_in_logs disk
fi

# --- 6. a later start on a folder of www-data's, mode 755 ------------------------------------
# The first install of an older image on a new disk left its folder www-data's with mode 755: the official entrypoint's
# copy gave the folder to www-data and kept its mode. Step 1 leaves such a folder as it is.
echo
echo "A later start on a folder of www-data's, mode 755 (version.php there)"
if docker run --rm --name "${PREFIX}seed-own" --network none -v "${PREFIX}own:/v" --entrypoint sh "$IMAGE" -c '
     cp /usr/src/nextcloud/version.php /v/version.php && chown www-data:www-data /v && chmod 755 /v' >/dev/null 2>&1; then
  pass "own: the volume's folder is www-data's, mode 755, and holds version.php"
else
  fail "own: the volume's folder is www-data's, mode 755, and holds version.php"
fi
start_nc own admin || fail "own: the container starts"
if parked own; then
  assert_eq "own: the folder is left as it is" "www-data:www-data 755" \
    "$(docker exec "${PREFIX}own" stat -c '%U:%G %a' /var/www/html 2>&1)"
  whole_log "${PREFIX}own"
  assert_lacks "own: and nothing about it is logged" "$DOCKER_LOG" "was root's"
fi

# --- 7. the official entrypoint's upgrade copy (14.1 n1) ---------------------------------------
# On a version upgrade the official entrypoint runs rsync as root into /var/www/html, a tree of www-data's, and www-data
# can bring an upgrade about by editing version.php. RD-KIT5's race: root rsyncs a tree of 3000 files into www-data's
# tree, with the options the image's /entrypoint.sh gives rsync, six times, while a www-data loop swaps a destination
# folder for a link to a root-only folder every 20 ms. Two runs. Nothing may be written into or removed from the
# root-only folder through the link.
echo
echo "The official entrypoint's upgrade copy against a www-data loop that swaps a folder for a link (two runs)"
for run in 1 2; do
  # shellcheck disable=SC2016  # the script is for the bash inside the container
  race="$(docker run --rm --name "${PREFIX}rsync-$run" --network none -u 0 --entrypoint bash "$IMAGE" -c '
    set -u
    opts="$(sed -n "s/^ *rsync_options=\"\(-[^\"]*\)\"$/\1/p" /entrypoint.sh | head -n 1)"
    [ -n "$opts" ] || { echo "no rsync options in /entrypoint.sh"; exit 1; }
    user=www-data group=www-data
    eval "opts=\"$opts\""
    rm -rf /src /dst /rootonly; mkdir -p /src/a/d /dst/a /rootonly
    for i in $(seq 1 3000); do echo "x$i" > /src/a/d/f$i.sh; done
    echo keep > /rootonly/victim.conf; chmod 700 /rootonly
    chown -R www-data:www-data /dst; chmod 1777 /dst
    su -s /bin/sh www-data -c "mkdir -p /dst/a/d; end=\$(( \$(date +%s) + 20 )); while [ \$(date +%s) -lt \$end ]; do mv -T /dst/a/d /dst/a/d.real 2>/dev/null; ln -sfn /rootonly /dst/a/d 2>/dev/null; sleep 0.02; rm -f /dst/a/d 2>/dev/null; mv -T /dst/a/d.real /dst/a/d 2>/dev/null || mkdir -p /dst/a/d; done" &
    sw=$!
    until [ -e /dst/a/d ] || [ -L /dst/a/d ]; do sleep 0.05; done
    # shellcheck disable=SC2086  # the options are words, as upstream gives them
    for n in 1 2 3 4 5 6; do rsync $opts --delete /src/ /dst/ >/dev/null 2>&1; done
    wait "$sw"
    echo "entries=$(ls -A /rootonly | wc -l) victim=$(cat /rootonly/victim.conf 2>/dev/null) owner=$(stat -c %U:%a /rootonly)"' 2>&1)"
  assert_eq "rsync run $run: the root-only folder holds only its own file, unchanged" \
    "entries=1 victim=keep owner=root:700" "$race"
done
# A link that www-data left at a folder's place before the copy: upstream's options replace it with a real folder and
# copy into that. -K would keep the link and treat it as the folder (this rsync then refuses the writes through it, so
# the copy stays incomplete; an rsync without that refusal would write into the root-only folder).
# shellcheck disable=SC2016  # the script is for the bash inside the container
standing="$(docker run --rm --name "${PREFIX}rsync-standing" --network none -u 0 --entrypoint bash "$IMAGE" -c '
  set -u
  opts="$(sed -n "s/^ *rsync_options=\"\(-[^\"]*\)\"$/\1/p" /entrypoint.sh | head -n 1)"
  [ -n "$opts" ] || { echo "no rsync options in /entrypoint.sh"; exit 1; }
  user=www-data group=www-data
  eval "opts=\"$opts\""
  rm -rf /src /dst /rootonly; mkdir -p /src/a/d /dst/a /rootonly
  echo new > /src/a/d/f.sh; echo keep > /rootonly/victim.conf; chmod 700 /rootonly
  chown -R www-data:www-data /dst
  su -s /bin/sh www-data -c "ln -s /rootonly /dst/a/d"
  # shellcheck disable=SC2086  # the options are words, as upstream gives them
  rsync $opts --delete /src/ /dst/ >/dev/null 2>&1
  echo "rootonly=$(ls -A /rootonly | xargs) d=$(stat -c %F /dst/a/d) f=$(cat /dst/a/d/f.sh 2>/dev/null)"' 2>&1)"
assert_eq "a link standing at a folder's place before the copy is replaced by a folder with the image's file, and the root-only folder is unchanged" \
  "rootonly=victim.conf d=directory f=new" "$standing"

echo
if [[ "$FAILED" -eq 0 ]]; then
  printf '%sAll Nextcloud entrypoint checks passed.%s\n' "$GREEN" "$RESET"
else
  printf '%sNextcloud entrypoint checks failed.%s\n' "$RED" "$RESET"
  exit 1
fi
