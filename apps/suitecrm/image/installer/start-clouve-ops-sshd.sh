#!/bin/bash
# Brings up sshd for the clouve-ops operator account. This image's entrypoint
# runs it in the background, with the operator password on its stdin:
#
#     /clouve/suitecrm/installer/start-clouve-ops-sshd.sh < <(printf '%s\n' "$password") &
#
# At each container start it:
#   1. Makes the sshd host keys when they are missing (ssh-keygen -A). The
#      image ships none, so every container has its own.
#   2. Reads the per-pod operator password (CLOUVE_OPS_PASSWORD, which from
#      5.0.3 only tini, PID 1, holds in its environment) from its stdin and
#      applies it to the clouve-ops user with chpasswd, on chpasswd's stdin, so
#      sshd and every session start with no copy of it. This service, suitecrm-mariadb and
#      the magneto-agent container get the same value: a fixed one in the
#      local compose file, one the platform makes on Clouve.
#   3. Becomes `sshd -D -e`, so sshd is the only process in this background
#      tree, and its log lines, sign-ins among them, go to the container's
#      log. It ends with the container, when Apache exits.
#
# Running it again at a restart does the same again. It keeps no state other
# than /etc/ssh/ssh_host_*_key.

set -e

PREFIX="[clouve-ops-sshd]"

IFS= read -r ops_password || ops_password=''
if [ -z "$ops_password" ]; then
    echo "$PREFIX CLOUVE_OPS_PASSWORD is not set, so sshd is not started" >&2
    exit 1
fi

echo "$PREFIX Generating sshd host keys if missing..."
ssh-keygen -A >/dev/null 2>&1

echo "$PREFIX Applying clouve-ops password from CLOUVE_OPS_PASSWORD"
printf 'clouve-ops:%s\n' "$ops_password" | chpasswd
unset ops_password

mkdir -p /run/sshd
echo "$PREFIX Starting sshd (foreground in background tree)"
exec /usr/sbin/sshd -D -e
