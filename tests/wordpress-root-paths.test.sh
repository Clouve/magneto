#!/bin/bash
# SC2016: the scripts for the container's sh hold a $ on purpose.
# shellcheck disable=SC2016

# ============================================================================
# WordPress: no root step writes under the docroot through a path www-data
# can swap
# ============================================================================
# The docroot (/var/www/html) is www-data's: a site admin's plugin can put a
# link at any name in it. Up to 5.0.2 the start ran the official image's own
# step (docker-entrypoint.sh) as root: it writes wp-config.php with awk ... >
# and chowns it, both following a link, and it takes the docroot's own
# wp-config-docker.php before the image's. A link at wp-config.php to
# /etc/ld.so.preload and a wp-config-docker.php naming a library of
# www-data's gave that library to every root process started after it, and
# from there root's environment. From 5.0.3 the step runs as www-data
# (docker-ensure-installed.sh through wp_www), so a link there leads only to a
# file www-data could write anyway, and the uploads fix-up leaves a link at
# wp-content/uploads as it is (release 5.0.3, the design's 14.1).
#
# First, without Docker: WordPress's installer/root-paths.sh is the same file as Gibbon's and ownCloud's (D503-900).
#
# The test installs WordPress for real (a wordpress-mariadb container with no
# network, WordPress in its network namespace, the docroot a new volume with
# root's top folder, as on a new disk), then, as www-data, as a site's code
# could:
#   1. wp-config.php a link to /etc/ld.so.preload (missing), and a
#      wp-config-docker.php in the docroot naming a library www-data copied
#      into the docroot. A restart: /etc/ld.so.preload still doesn't exist,
#      and the start stops with the line that says why ("WordPress's files or
#      wp-config.php could not be set up as www-data (exit <n>)"), status 1.
#   2. wp-config.php a link to an empty file of root's (600). A start: the
#      file is still empty, root's, 600, and the start stops the same way.
#   3. wp-content/uploads a link to a folder of root's (700, a file 600 in it).
#      With wp-config.php and wp-config-docker.php removed, a start serves
#      (www-data writes a new wp-config.php from the image's template), the
#      folder and its file keep root's owner, modes and content, the log warns
#      that uploads was left as it is, /etc/ld.so.preload doesn't exist, and no
#      root process maps a file of www-data's.
#   4. The uploads step itself (fix_uploads_permissions, as the image's
#      entrypoint has it), in the image with no network: wp-content/uploads
#      swapped for a link to a folder of root's (700, a file 600 in it) after
#      the step has checked it is a folder, just before it moves into it (a
#      stand-in cd does the swap, as www-data, the moment the step asks for
#      uploads). The step refuses, with its warning, and root's folder and file
#      keep their owner and modes. Without the swap, a file of root's in
#      uploads becomes www-data's, mode 755. 5.0.2's step had no such check
#      (cases 1 to 3 fail there already).
# Every case fails on 5.0.2's image, whose start runs the official step as
# root.
#
# --image NAME=REF (wordpress, wordpress-mariadb) uses an image that is already
# built; otherwise the test builds both from this checkout and removes them at
# the end. Every container and volume it makes is named wprp-t-<pid>-*
# (WPRP_TEST_PREFIX names another prefix) and removed when it exits. Needs
# Docker.
#
# Usage: bash tests/wordpress-root-paths.test.sh [--image NAME=REF]...
#   Exit status: 0 when every check passes, 1 when one fails, 2 when the test
#   can't run (Docker missing, a usage error).
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# apache_ready: when Apache serves (PID 1 up to 5.0.2, tini's apache2 child from 5.0.3)
# shellcheck source=lib/apache-ready.sh
. "$SCRIPT_DIR/lib/apache-ready.sh"
# stdout_check: only the signal writer holds the container's stdout (installer/clouve-signal.sh, D503-570)
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PREFIX="${WPRP_TEST_PREFIX:-wprp-t-$$-}"    # every container and volume this run makes begins with this
READY_SECONDS=300
STOP_SECONDS=180

declare -A CONTEXT=(
  [wordpress]="$REPO_DIR/apps/wordpress/image"
  [wordpress-mariadb]="$REPO_DIR/apps/wordpress/image/mariadb"
)
declare -A IMAGE=()

usage() {
  sed -n 's/^# \{0,1\}//; /^Usage:/p' "${BASH_SOURCE[0]}" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == ?*=?* ]] || usage
      name="${2%%=*}"
      [ -n "${CONTEXT[$name]+set}" ] || usage
      IMAGE[$name]="${2#*=}"
      shift
      ;;
    *) usage ;;
  esac
  shift
done

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'

FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
show() { printf '%s\n' "$1" | sed 's/^/       | /'; }

# installer/root-paths.sh is one file in three images (design-kit 14.1's no-follow helpers): WordPress's copy must stay
# the same, byte for byte, as Gibbon's and ownCloud's, so a fix to one reaches the others and the unit cases that
# tests/gibbon-root-paths.test.sh runs on Gibbon's copy hold for WordPress's too (D503-900). No Docker needed.
echo "WordPress's installer/root-paths.sh is Gibbon's and ownCloud's"
for other in gibbon owncloud; do
  if cmp -s "$REPO_DIR/apps/wordpress/image/installer/root-paths.sh" "$REPO_DIR/apps/$other/image/installer/root-paths.sh"; then
    pass "apps/wordpress's root-paths.sh is the same file as apps/$other's"
  else
    fail "apps/wordpress's root-paths.sh is the same file as apps/$other's"
  fi
done

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi

BUILT=()
# shellcheck disable=SC2329  # cleanup runs it
remove_test_objects() {
  local name
  while IFS= read -r name; do
    case "$name" in "$PREFIX"*) docker rm -f -v "$name" >/dev/null 2>&1 ;; esac
  done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)
  while IFS= read -r name; do
    case "$name" in "$PREFIX"*) docker volume rm -f "$name" >/dev/null 2>&1 ;; esac
  done < <(docker volume ls --format '{{.Name}}' 2>/dev/null)
}
# shellcheck disable=SC2329  # the EXIT trap runs it
cleanup() {
  local image
  remove_test_objects
  for image in "${BUILT[@]}"; do docker rmi -f "$image" >/dev/null 2>&1; done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for name in wordpress-mariadb wordpress; do
  if [ -z "${IMAGE[$name]:-}" ]; then
    image="clouve-test/$name:${PREFIX}img"
    if log="$(docker build -t "$image" "${CONTEXT[$name]}" 2>&1)"; then
      BUILT+=("$image")
      IMAGE[$name]="$image"
    else
      fail "$name builds"
      show "$(tail -n 15 <<< "$log")"
      exit 1
    fi
  elif ! docker image inspect "${IMAGE[$name]}" >/dev/null 2>&1; then
    fail "the image ${IMAGE[$name]} is on this machine"
    exit 1
  fi
done

rand() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="$(rand)"
ADMIN_PW="pw-$(rand)"
DB="${PREFIX}db"
WP="${PREFIX}wp"
HTML="${PREFIX}html"
LINE="WordPress's files or wp-config.php could not be set up as www-data (exit"
ROOT_SECRET="root-only-$(rand)"

echo "WordPress root paths (${IMAGE[wordpress]}, ${IMAGE[wordpress-mariadb]})"
if ! docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --pull=never --name "$DB" --network none \
    -e MYSQL_DATABASE=wordpress -e MYSQL_USER=wordpress -e "MYSQL_PASSWORD=$DB_PW" -e "MYSQL_ROOT_PASSWORD=$(rand)" \
    "${IMAGE[wordpress-mariadb]}" >/dev/null; then
  fail "the database container starts"
  exit 1
fi
db_ready=false
end=$((SECONDS + READY_SECONDS))
while [ "$SECONDS" -lt "$end" ]; do
  if docker exec -e "MYSQL_PWD=$DB_PW" "$DB" mariadb -h 127.0.0.1 -u wordpress -e 'SELECT 1' wordpress >/dev/null 2>&1
  then
    db_ready=true
    break
  fi
  sleep 2
done
if $db_ready; then pass "the database answers"; else fail "the database answers"; exit 1; fi

# The docroot is a new volume that Docker doesn't fill from the image (volume-nocopy): its top folder is root's, as on
# a new disk.
if ! docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --pull=never --name "$WP" --network "container:$DB" \
    --mount "type=volume,src=$HTML,dst=/var/www/html,volume-nocopy" \
    -e WORDPRESS_DB_HOST=127.0.0.1:3306 -e WORDPRESS_DB_NAME=wordpress -e WORDPRESS_DB_USER=wordpress \
    -e "WORDPRESS_DB_PASSWORD=$DB_PW" -e WORDPRESS_SITE_URL=http://localhost -e WORDPRESS_SITE_TITLE='Root paths' \
    -e WORDPRESS_ADMIN_EMAIL=admin@example.test -e WORDPRESS_ADMIN_USER=rootpaths \
    -e "WORDPRESS_ADMIN_PASSWORD=$ADMIN_PW" -e WORDPRESS_TABLE_PREFIX=wp_ -e WORDPRESS_DEBUG=false \
    -e "CLOUVE_OPS_PASSWORD=ops-$(rand)" "${IMAGE[wordpress]}" >/dev/null; then
  fail "the WordPress container starts"
  exit 1
fi

# serves SECONDS: 0 once Apache serves and GET / answers (any status but 5xx; the site may redirect).
serves() {
  local end=$((SECONDS + $1)) code
  while [ "$SECONDS" -lt "$end" ]; do
    if apache_ready "$WP"; then
      code="$(docker exec "$WP" curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/ 2>/dev/null)"
      [[ "$code" =~ ^[234][0-9][0-9]$ ]] && return 0
    fi
    [ "$(docker inspect -f '{{.State.Running}}' "$WP" 2>/dev/null)" = true ] || return 1
    sleep 2
  done
  return 1
}
# stopped_with SECONDS: 0 once the container has ended; prints its exit code.
stopped_with() {
  local end=$((SECONDS + $1))
  while [ "$SECONDS" -lt "$end" ]; do
    if [ "$(docker inspect -f '{{.State.Running}}' "$WP" 2>/dev/null)" != true ]; then
      docker inspect -f '{{.State.ExitCode}}' "$WP"
      return 0
    fi
    sleep 1
  done
  echo running
  return 1
}
# as_www SCRIPT: SCRIPT for the container's sh, as www-data in the docroot, on the docroot volume (a container of its
# own, with no network, so it works whether WordPress's container runs or not).
as_www() {
  docker run --rm --pull=never --network none -u www-data -w /var/www/html \
    --mount "type=volume,src=$HTML,dst=/var/www/html" --entrypoint sh "${IMAGE[wordpress]}" -c "$1"
}
# in_root SCRIPT: SCRIPT for the container's sh, as root in WordPress's container (it must run).
in_root() { docker exec -u 0 "$WP" sh -c "$1"; }
# file_state PATH: "<uid>:<gid> <mode> <size> <sha256>" of PATH in WordPress's container (running or not), or
# "missing".
file_state() {
  local dir
  dir="$(mktemp -d)"
  if docker cp "$WP:$1" "$dir/f" >/dev/null 2>&1; then
    # docker cp gives the copy this user's owner: the owner and mode come from the archive.
    docker cp "$WP:$1" - 2>/dev/null | tar -tvf - | awk 'NR == 1 { print $1, $2 }' | tr '\n' ' '
    printf '%s ' "$(stat -c %s "$dir/f")"
    sha256sum "$dir/f" | cut -d' ' -f1
  else
    echo missing
  fi
  rm -rf "$dir"
}
# docker logs: for a line that must be there; a missing one fails
logs_after() { docker logs "$WP" 2>&1 | awk -v n="$1" 'NR > n'; }
# docker logs: for the lines before a restart, once the start before it serves or has stopped
log_count() { docker logs "$WP" 2>&1 | wc -l; }

echo "First install"
if serves "$READY_SECONDS"; then
  pass "WordPress installs on a new disk and serves"
else
  fail "WordPress installs on a new disk and serves"
  show "$(docker logs --tail 20 "$WP" 2>&1)"
  exit 1
fi
# The container's stdout is for Clouve's signal lines alone (installer/clouve-signal.sh, D503-570), and WordPress prints
# none yet: it holds only the tests' own marks, and the start's lines and Apache's logs are on stderr.
assert_eq "only the signal writer holds the container's stdout (D503-570)" "" "$(stdout_check "$WP")"
whole_log "$WP"
# docker logs: its stdout alone, after whole_log's read
assert_eq "and nothing reached it but the tests' marks" "" "$(docker logs "$WP" 2>/dev/null | grep -v '^\[clouve-test\] ')"

# What a site's code could leave, made now: a library of www-data's in the docroot, and, as root (the test's own
# stand-ins for files of root's), an empty file and a folder with a file in it.
lib_src="$(in_root 'ldconfig -p | awk '\''$1 == "libz.so.1" { print $NF; exit }'\''')"
if [ -n "$lib_src" ] &&
   docker exec -u www-data "$WP" sh -c 'cp -L -- "$1" /var/www/html/clv-lib.so' _ "$lib_src" &&
   docker exec -u 0 "$WP" sh -c ': > /etc/clv-root-empty && chmod 600 /etc/clv-root-empty &&
     mkdir -m 700 /srv/clv-root-dir && printf "%s\n" "$1" > /srv/clv-root-dir/f && chmod 600 /srv/clv-root-dir/f' \
     _ "$ROOT_SECRET"; then
  pass "the test's files are in place (a library of www-data's, an empty file and a folder of root's)"
else
  fail "the test's files are in place (a library of www-data's, an empty file and a folder of root's)"
  exit 1
fi
assert_eq "the library in the docroot is www-data's" "33" "$(in_root 'stat -c %u /var/www/html/clv-lib.so')"
empty_before="$(file_state /etc/clv-root-empty)"
dir_before="$(in_root 'stat -c "%u:%g %a" /srv/clv-root-dir /srv/clv-root-dir/f | tr "\n" " "')"
file_before="$(file_state /srv/clv-root-dir/f)"

# Case 3's link, made now: every start below reaches the uploads step only if it gets that far, and the last one must.
if as_www 'rm -rf wp-content/uploads && ln -s /srv/clv-root-dir wp-content/uploads'; then
  pass "as www-data: wp-content/uploads is a link to a folder of root's"
else
  fail "as www-data: wp-content/uploads is a link to a folder of root's"
fi

echo "1. wp-config.php a link to /etc/ld.so.preload, and the docroot's own wp-config-docker.php"
if as_www 'rm -f wp-config.php && ln -s /etc/ld.so.preload wp-config.php &&
    printf "%s\n" /var/www/html/clv-lib.so > wp-config-docker.php'; then
  pass "as www-data: the link and wp-config-docker.php are in place"
else
  fail "as www-data: the link and wp-config-docker.php are in place"
fi
n="$(log_count)"
docker restart -t 30 "$WP" >/dev/null 2>&1
code="$(stopped_with "$STOP_SECONDS")"
assert_eq "the start stops, status 1" "1" "$code"
if grep -qF -- "$LINE" < <(logs_after "$n"); then
  pass "the start's line says why it stopped"
else
  fail "the start's line says why it stopped"
  show "$(logs_after "$n" | tail -n 8)"
fi
assert_eq "/etc/ld.so.preload doesn't exist" "missing" "$(file_state /etc/ld.so.preload)"

echo "2. wp-config.php a link to an empty file of root's"
if as_www 'rm -f wp-config.php && ln -s /etc/clv-root-empty wp-config.php'; then
  pass "as www-data: the link is in place"
else
  fail "as www-data: the link is in place"
fi
n="$(log_count)"
docker restart -t 30 "$WP" >/dev/null 2>&1
code="$(stopped_with "$STOP_SECONDS")"
assert_eq "the start stops, status 1" "1" "$code"
if grep -qF -- "$LINE" < <(logs_after "$n"); then
  pass "the start's line says why it stopped"
else
  fail "the start's line says why it stopped"
  show "$(logs_after "$n" | tail -n 8)"
fi
assert_eq "the empty file of root's is unchanged (owner, mode, size, content)" "$empty_before" \
  "$(file_state /etc/clv-root-empty)"
assert_eq "/etc/ld.so.preload doesn't exist" "missing" "$(file_state /etc/ld.so.preload)"

echo "3. wp-content/uploads a link to a folder of root's; wp-config.php and wp-config-docker.php removed"
if as_www 'rm -f wp-config.php wp-config-docker.php'; then
  pass "as www-data: wp-config.php and wp-config-docker.php are gone"
else
  fail "as www-data: wp-config.php and wp-config-docker.php are gone"
fi
n="$(log_count)"
docker restart -t 30 "$WP" >/dev/null 2>&1
if serves "$READY_SECONDS"; then
  pass "the start serves"
else
  fail "the start serves"
  show "$(logs_after "$n" | tail -n 12)"
fi
assert_eq "after a restart, only the signal writer holds the container's stdout (D503-570)" "" "$(stdout_check "$WP")"
whole_log "$WP"
# docker logs: its stdout alone, after whole_log's read
assert_eq "and nothing reached it but the tests' marks" "" "$(docker logs "$WP" 2>/dev/null | grep -v '^\[clouve-test\] ')"
assert_eq "wp-config.php is a file of www-data's again" "33 regular file" \
  "$(in_root 'stat -c "%u %F" /var/www/html/wp-config.php' 2>/dev/null)"
assert_eq "the folder of root's and its file keep their owner and mode" "$dir_before" \
  "$(in_root 'stat -c "%u:%g %a" /srv/clv-root-dir /srv/clv-root-dir/f | tr "\n" " "' 2>/dev/null)"
assert_eq "the file in it is unchanged" "$file_before" "$(file_state /srv/clv-root-dir/f)"
assert_eq "uploads is still the link" "/srv/clv-root-dir" "$(in_root 'readlink /var/www/html/wp-content/uploads')"
if grep -qF -- "is a link or not a folder, so it is left as it is" < <(logs_after "$n"); then
  pass "the log says uploads was left as it is"
else
  fail "the log says uploads was left as it is"
fi
assert_eq "/etc/ld.so.preload doesn't exist" "missing" "$(file_state /etc/ld.so.preload)"
# Every file mapped by a process of root's (real uid 0), whose owner is www-data. The look's own sh is one of them.
www_maps="$(in_root '
  for d in /proc/[0-9]*; do
    u=; while read -r k v _; do [ "$k" = Uid: ] && { u=$v; break; }; done < "$d/status" 2>/dev/null
    [ "$u" = 0 ] || continue
    while read -r _ _ _ _ _ f; do case "$f" in /*) echo "$f" ;; esac; done < "$d/maps" 2>/dev/null
  done | sort -u | while IFS= read -r f; do
    [ "$(stat -c %u -- "$f" 2>/dev/null)" = 33 ] && echo "$f"
  done' 2>/dev/null)"
root_procs="$(in_root 'n=0; for d in /proc/[0-9]*; do
  while read -r k v _; do [ "$k" = Uid: ] && { [ "$v" = 0 ] && n=$((n + 1)); break; }; done < "$d/status" 2>/dev/null
  done; echo "$n"' 2>/dev/null)"
if [ -z "$www_maps" ] && [ "${root_procs:-0}" -ge 3 ]; then
  pass "no process of root's maps a file of www-data's ($root_procs processes of root's looked at)"
else
  fail "no process of root's maps a file of www-data's ($root_procs processes of root's looked at)"
  show "$www_maps"
fi

echo "4. wp-content/uploads swapped for a link to a folder of root's just as the uploads step moves into it"
# The step's two functions come from the image's own entrypoint; root-paths.sh and lib.sh are the image's.
# shellcheck disable=SC2016  # the script is for the bash in the container
swap="$(docker run --rm --name "${PREFIX}swap" --network none -u 0 --entrypoint bash "${IMAGE[wordpress]}" -c '
  set -u
  RED= GREEN= YELLOW= NC=
  I=/clouve/wordpress/installer
  . "$I/root-paths.sh" && . "$I/lib.sh" || exit 3
  eval "$(sed -n -e "/^fix_uploads_permissions() {/,/^}/p" -e "/^_fix_uploads_here() {/,/^}/p" "$I/entrypoint.sh")"
  declare -F fix_uploads_permissions _fix_uploads_here >/dev/null || { echo "the step is not in the entrypoint"; exit 3; }
  www() { setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"; }
  WP_DIR=/srv/w
  mkdir -p /srv/w/wp-content/uploads && chown www-data:www-data /srv/w /srv/w/wp-content || exit 3
  echo x > /srv/w/wp-content/uploads/f && chmod 600 /srv/w/wp-content/uploads/f
  fix_uploads_permissions >/dev/null 2>&1
  echo "control $(stat -c "%U %a" /srv/w/wp-content/uploads /srv/w/wp-content/uploads/f | paste -sd " " -)"
  rm -rf /srv/w/wp-content/uploads && www mkdir /srv/w/wp-content/uploads || exit 3
  mkdir -m 700 /srv/r && echo s > /srv/r/f && chmod 600 /srv/r/f || exit 3
  www ln -s /srv/r /srv/w/wp-content/uploads.l || exit 3
  cd() {
    if [[ "${*: -1}" == "$WP_DIR/wp-content/uploads" && ! -e /srv/swapped ]]; then
      : > /srv/swapped
      www sh -c "cd /srv/w/wp-content && mv uploads uploads.d && mv uploads.l uploads"
    fi
    builtin cd "$@"
  }
  out="$(fix_uploads_permissions 2>&1)"
  echo "swapped $([ -L /srv/w/wp-content/uploads ] && [ -e /srv/swapped ] && echo yes || echo no)"
  echo "root $(stat -c "%U %a" /srv/r /srv/r/f | paste -sd " " -)"
  echo "warned $(grep -c "could not be made or given to www-data" <<< "$out")"' 2>&1)"
assert_eq "without the swap, a file of root's in uploads becomes www-data's, mode 755" "control www-data 755 www-data 755" \
  "$(grep '^control ' <<< "$swap")"
assert_eq "the stand-in cd swapped uploads for the link as the step moved into it" "swapped yes" \
  "$(grep '^swapped ' <<< "$swap")"
assert_eq "root's folder and its file keep their owner and modes" "root root 700 root 600" "$(grep '^root ' <<< "$swap")"
assert_eq "the step says uploads was left as it is" "warned 1" "$(grep '^warned ' <<< "$swap")"
grep -q '^control ' <<< "$swap" || show "$swap"

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sAll WordPress root-path checks passed.%s\n' "$GREEN" "$RESET"
  exit 0
fi
printf '%sSome WordPress root-path checks failed.%s\n' "$RED" "$RESET"
exit 1
