#!/bin/bash

# ============================================================================
# The clouve-ops SSH sign-in of the database images
# ============================================================================
# The AI Assistant reads a database container's settings over SSH as clouve-ops
# and works in it the same way. On both rigs the MySQL images of Moodle and
# Gibbon refused the right password (D504-7), so the assistant also waited out
# its whole budget there (D504-2). Why:
#   - PAM checks the password with a helper, unix_chkpwd, which reads
#     /etc/shadow. In Oracle Linux that file has mode 000, so even root reads it
#     only with a capability: CAP_DAC_READ_SEARCH, or CAP_DAC_OVERRIDE. A
#     container has only the second one by default.
#   - An Ubuntu host has an AppArmor profile for unix_chkpwd that attaches by
#     path, in a container too when the container runs unconfined, as kind's pods
#     do. The profile allows the first capability and denies the second.
# In Debian and Ubuntu images a mode bit lets the helper read the file, so it
# needs no capability. start-clouve-ops-sshd.sh in the MySQL images now makes the
# file 0400: root's alone to read, with no capability.
#
# For each image the test starts a container unconfined, with no network and a
# made-up CLOUVE_OPS_PASSWORD, waits for sshd, and checks that:
#   1. root reads /etc/shadow with neither capability, as the helper has to on
#      such a host (this check fails without the fix on any host);
#   2. only root, and Debian's group shadow, can read or write the file: the
#      user the database runs as can't;
#   3. clouve-ops signs in with the password, and the AI Assistant's two remote
#      commands give what they should: 99 for no /clouve/context, and the
#      environment of PID 1;
#   4. nobody else gets in: not root, nor another user, with the same password,
#      nor clouve-ops with a wrong or an empty one;
#   5. sshd's settings for all that are the same in every image;
#   6. the file keeps its mode when it's written again (a new user, a changed
#      user, a new password), and after a restart, and clouve-ops still signs in.
# Then the same sign-in in a container under Docker's default AppArmor profile,
# which is where a cluster's own profile leaves the helper too.
#
# --image NAME=REF uses an image that is already built instead of building it
# (it stays in place). Naming images limits the run to them; the SSH client runs
# in odoo-postgres's image, so that one is always needed. A new database image
# with the clouve-ops sshd goes into ALL and CONTEXT below.
#
# Needs Docker. Every container the test starts is named db-ssh-t-<pid>-*. The
# containers, their volumes and the images the test built are removed when it
# exits.
#
# Usage: bash tests/db-image-ssh-sign-in.test.sh [--image NAME=REF]... [NAME...]
#   NAME  gibbon-mysql, moodle-mysql, wordpress-mariadb, nextcloud-mariadb,
#         limesurvey-mariadb, suitecrm-mariadb or odoo-postgres (default: all)
# ============================================================================

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="db-ssh-t-$$-"    # every container this test starts begins with this
READY_SECONDS=120
CLIENT=odoo-postgres     # the MySQL images have no ssh client

ALL=(gibbon-mysql moodle-mysql wordpress-mariadb nextcloud-mariadb limesurvey-mariadb suitecrm-mariadb odoo-postgres)
declare -A CONTEXT=(
  [gibbon-mysql]="$REPO_DIR/apps/gibbon/image/mysql"
  [moodle-mysql]="$REPO_DIR/apps/moodle/image/mysql"
  [wordpress-mariadb]="$REPO_DIR/apps/wordpress/image/mariadb"
  [nextcloud-mariadb]="$REPO_DIR/apps/nextcloud/image/mariadb"
  [limesurvey-mariadb]="$REPO_DIR/apps/limesurvey/image/mariadb"
  [suitecrm-mariadb]="$REPO_DIR/apps/suitecrm/image/mariadb"
  [odoo-postgres]="$REPO_DIR/apps/odoo/image/postgres"
)
declare -A IMAGE=()

usage() {
  sed -n 's/^# \{0,1\}//; /^Usage:/,/(default: all)/p' "${BASH_SOURCE[0]}" >&2
  exit 2
}
SELECTED=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == ?*=?* ]] || usage
      name="${2%%=*}"
      [ -n "${CONTEXT[$name]+set}" ] || usage
      IMAGE[$name]="${2#*=}"
      shift ;;
    *)
      [ -n "${CONTEXT[$1]+set}" ] || usage
      SELECTED+=("$1") ;;
  esac
  shift
done
[ "${#SELECTED[@]}" -gt 0 ] || SELECTED=("${ALL[@]}")

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'
FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=1; }
assert_eq() { # label actual expected
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       got:  %q\n       want: %q\n' "$2" "$3"; fi
}

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi

BUILT=()
# Removes the containers named db-ssh-t-<pid>-* (and their volumes), nothing else.
# shellcheck disable=SC2329  # cleanup runs it
remove_test_containers() {
  local name
  while IFS= read -r name; do
    case "$name" in
      "$PREFIX"*) docker rm -f -v "$name" >/dev/null 2>&1 ;;
    esac
  done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)
}
# shellcheck disable=SC2329  # the EXIT trap runs it
cleanup() {
  local image
  remove_test_containers
  for image in "${BUILT[@]}"; do docker rmi -f "$image" >/dev/null 2>&1; done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# image_for <name>: IMAGE[name] is an image on this machine, built here unless --image gave one. Runs in this shell
# (never in $(...)), so that BUILT keeps what it built.
image_for() {
  local name="$1" image="${IMAGE[$1]:-}" log
  if [ -n "$image" ]; then
    docker image inspect "$image" >/dev/null 2>&1 && return 0
    echo "       No image $image on this machine."
    return 1
  fi
  image="clouve-test/$name:ssh-sign-in-test-$$"
  if log="$(docker build -t "$image" "${CONTEXT[$name]}" 2>&1)"; then
    BUILT+=("$image")
    IMAGE[$name]="$image"
    return 0
  fi
  printf '%s\n' "$log" | tail -n 15 | sed 's/^/       /'
  return 1
}

# start <container> <name> [docker option...]: the image with its own entrypoint, no network, and the settings its
# database needs for a first start.
start() {
  local c="$1" name="$2" db_pw settings
  shift 2
  db_pw="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  case "$name" in
    odoo-postgres) settings=(-e POSTGRES_USER=odoo -e "POSTGRES_PASSWORD=$db_pw") ;;
    *-mariadb) settings=(-e "MARIADB_ROOT_PASSWORD=$db_pw") ;;
    *) settings=(-e "MYSQL_ROOT_PASSWORD=$db_pw") ;;
  esac
  docker run -d --pull=never ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --name "$c" --network none "$@" -e "CLOUVE_OPS_PASSWORD=$OPS_PW" \
    "${settings[@]}" "${IMAGE[$name]}" >/dev/null || return 1
  sshd_up "$c"
}
sshd_up() { # container: sshd listens within READY_SECONDS
  local end=$((SECONDS + READY_SECONDS))
  until docker exec "$1" bash -c '</dev/tcp/127.0.0.1/22' >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 0.5
  done
}

# sign_in <container> <user> <password> <command>: one SSH session from a client container in the same network
# namespace, with that password. Prints the command's output, then "status <n>" (255: ssh never got in).
sign_in() {
  # shellcheck disable=SC2016  # the script is for the bash inside the client container
  T_PW="$3" docker run --rm --pull=never ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --name "${PREFIX}client" --network "container:$1" -e T_PW --entrypoint bash \
    "${IMAGE[$CLIENT]}" -c '
    printf "#!/bin/sh\nprintf \"%%s\\\\n\" \"\$T_PW\"\n" > /tmp/askpass && chmod 700 /tmp/askpass
    SSH_ASKPASS=/tmp/askpass SSH_ASKPASS_REQUIRE=force timeout 30 ssh -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o NumberOfPasswordPrompts=1 \
      "$1@127.0.0.1" "$2" </dev/null 2>/dev/null
    echo "status $?"' _ "$2" "$4"
}

shadow_mode() { docker exec "$1" stat -c '%a %U:%G' /etc/shadow; }

# The two commands the AI Assistant's fetchers run (magneto-agent, image/installer/chat/marketplace/sidecar-fetcher.sh
# and sidecar-env-fetcher.sh). The second one's output is counted here, never shown.
CONTEXT_CMD='[ -d /clouve/context ] || exit 99; cd /clouve/context && tar c .'
# shellcheck disable=SC2016  # the database container's shell expands it
ENV_CMD='sudo -nu "$(stat -c %U /proc/1)" cat /proc/1/environ | tr "\0" "\n" | grep -c "^CLOUVE_OPS_PASSWORD="'
SETTINGS='^(usepam|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitemptypasswords|allowusers) '
WANT_SETTINGS='allowusers clouve-ops
kbdinteractiveauthentication no
passwordauthentication yes
permitemptypasswords no
permitrootlogin no
pubkeyauthentication no
usepam yes'

echo "The clouve-ops SSH sign-in of the database images"
if ! image_for "$CLIENT"; then
  fail "the SSH client image ($CLIENT) builds"
  exit 1
fi
for name in "${SELECTED[@]}"; do
  echo
  echo "$name"
  if ! image_for "$name"; then fail "the image builds or is on this machine"; continue; fi
  OPS_PW="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  c="$PREFIX$name"
  if ! start "$c" "$name" --security-opt apparmor=unconfined; then
    fail "sshd listens within $READY_SECONDS s"
    docker logs --tail 15 "$c" 2>&1 | sed 's/^/       | /'
    continue
  fi

  if docker exec "$c" setpriv --bounding-set=-dac_override,-dac_read_search --inh-caps=-dac_override,-dac_read_search \
      cat /etc/shadow >/dev/null 2>&1; then
    pass "root reads /etc/shadow without a capability"
  else fail "root reads /etc/shadow without a capability"; fi
  shadow="$(shadow_mode "$c")"
  case "$shadow" in
    "400 root:root" | "640 root:shadow") pass "/etc/shadow is root's, and nobody else's but Debian's group shadow ($shadow)" ;;
    *) fail "/etc/shadow is root's, and nobody else's but Debian's group shadow ($shadow)" ;;
  esac
  user=mysql; [ "$name" = odoo-postgres ] && user=postgres
  assert_eq "the database's own user, $user, can't read it" \
    "$(docker exec -u "$user" "$c" sh -c 'id -un; cat /etc/shadow >/dev/null 2>&1 && echo reads it')" "$user"

  assert_eq "clouve-ops signs in, unconfined as in kind" "$(sign_in "$c" clouve-ops "$OPS_PW" 'id -un')" $'clouve-ops\nstatus 0'
  assert_eq "the AI Assistant hears at once that there is no persona here" \
    "$(sign_in "$c" clouve-ops "$OPS_PW" "$CONTEXT_CMD")" "status 99"
  assert_eq "the AI Assistant reads PID 1's settings" "$(sign_in "$c" clouve-ops "$OPS_PW" "$ENV_CMD")" $'1\nstatus 0'

  # shellcheck disable=SC2016  # the script is for the sh inside the container
  if ! docker exec -e "T_PW=$OPS_PW" "$c" sh -c \
      'useradd -m other && usermod -c changed other && printf "root:%s\nother:%s\n" "$T_PW" "$T_PW" | chpasswd' >/dev/null 2>&1; then
    fail "root and another user get the same password"
  fi
  assert_eq "a new user, a changed one and new passwords leave the file's mode as it was" "$(shadow_mode "$c")" "$shadow"
  assert_eq "root doesn't get in with the same password" "$(sign_in "$c" root "$OPS_PW" 'id -un')" "status 255"
  assert_eq "another user doesn't either" "$(sign_in "$c" other "$OPS_PW" 'id -un')" "status 255"
  assert_eq "a wrong password is refused" "$(sign_in "$c" clouve-ops "not-$OPS_PW" 'id -un')" "status 255"
  assert_eq "an empty one too" "$(sign_in "$c" clouve-ops "" 'id -un')" "status 255"
  assert_eq "sshd's settings are every image's" \
    "$(docker exec "$c" /usr/sbin/sshd -T 2>/dev/null | grep -E "$SETTINGS" | LC_ALL=C sort)" "$WANT_SETTINGS"
  docker restart -t 30 "$c" >/dev/null 2>&1
  if sshd_up "$c"; then
    assert_eq "after a restart the file's mode is the same" "$(shadow_mode "$c")" "$shadow"
    assert_eq "and clouve-ops signs in" "$(sign_in "$c" clouve-ops "$OPS_PW" 'id -un')" $'clouve-ops\nstatus 0'
  else fail "sshd listens within $READY_SECONDS s after a restart"; fi
  docker rm -f -v "$c" >/dev/null 2>&1

  if start "$c" "$name"; then
    assert_eq "clouve-ops signs in under Docker's default profile" \
      "$(sign_in "$c" clouve-ops "$OPS_PW" 'id -un')" $'clouve-ops\nstatus 0'
  else fail "sshd listens within $READY_SECONDS s under Docker's default profile"; fi
  docker rm -f -v "$c" >/dev/null 2>&1
done

echo
if [ "$FAILED" -eq 0 ]; then echo "${GREEN}All checks passed.${RESET}"; else echo "${RED}Some checks failed.${RESET}"; fi
exit "$FAILED"
