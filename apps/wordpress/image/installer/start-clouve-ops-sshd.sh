#!/bin/bash
# Brings up sshd for the clouve-ops operator account. This image's entrypoint
# runs it in the background, with the operator password on its stdin:
#
#     /clouve/wordpress/installer/start-clouve-ops-sshd.sh < <(printf '%s\n' "$password") &
#
# With --from-pid1 it reads the password from PID 1's environment instead, where tini keeps it for the AI
# Assistant (root only). The set-up's limit (D503-381) starts it that way: its stop runs in a new shell that has
# neither the start's copy of the password nor its stdin.
#
# At each container start it:
#   1. Makes the sshd host keys when they are missing (ssh-keygen -A). The
#      image ships none, so every container has its own.
#   2. Reads the per-pod operator password (CLOUVE_OPS_PASSWORD, which from
#      5.0.3 only tini, PID 1, holds in its environment) from its stdin and
#      applies it to the clouve-ops user with chpasswd, on chpasswd's stdin, so
#      sshd and every session start with no copy of it. This service, wordpress-mariadb and
#      the magneto-agent container get the same value: a fixed one in the
#      local compose file, one the platform makes on Clouve.
#   3. Becomes `sshd -D`, so sshd is the only process in this background
#      tree. It ends with the container.
#
# Running it again at a restart does the same again. It keeps no state other
# than /etc/ssh/ssh_host_*_key.

set -e

PREFIX="[clouve-ops-sshd]"

ops_password=''
if [ "${1:-}" = --from-pid1 ]; then
    { while IFS= read -r -d '' kv; do
        case "$kv" in CLOUVE_OPS_PASSWORD=*) ops_password=${kv#CLOUVE_OPS_PASSWORD=} ;; esac
    done < /proc/1/environ; } 2> /dev/null || :
    unset kv
else
    IFS= read -r ops_password || ops_password=''
fi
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
exec /usr/sbin/sshd -D
