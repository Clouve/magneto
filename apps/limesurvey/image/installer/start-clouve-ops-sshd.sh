#!/bin/bash
# Starts the sshd for the clouve-ops operator account. The entrypoint runs it in the background, with the password
# on its stdin:
#
#     /clouve/limesurvey/installer/start-clouve-ops-sshd.sh < <(printf '%s\n' "$password") &
#
# At each container start it:
#   1. makes the SSH host keys when they are missing (the image ships none, so each container has its own);
#   2. gives the clouve-ops user the password in CLOUVE_OPS_PASSWORD, which comes on its stdin and goes to chpasswd's
#      (the platform sets the same value on this service, on limesurvey-mariadb and on the magneto-agent container;
#      from release 5.0.3 only tini, PID 1, holds it in its environment, so neither sshd nor a session has it);
#   3. becomes sshd -D -e, so sshd is the only process of this background tree, and it logs to the container's log.
# Without CLOUVE_OPS_PASSWORD it says so and exits: a deployment without the AI Assistant has no sshd.
# It never prints the password.

set -e

PREFIX="[clouve-ops-sshd]"

IFS= read -r ops_password || ops_password=''
if [ -z "$ops_password" ]; then
    echo "$PREFIX CLOUVE_OPS_PASSWORD is not set, so sshd is not started" >&2
    exit 1
fi

echo "$PREFIX Making the SSH host keys if they are missing"
ssh-keygen -A >/dev/null 2>&1

echo "$PREFIX Setting the clouve-ops password from CLOUVE_OPS_PASSWORD"
printf 'clouve-ops:%s\n' "$ops_password" | chpasswd
unset ops_password

mkdir -p /run/sshd
echo "$PREFIX Starting sshd"
# -e: sshd logs to stderr, which is the container's log, so sign-ins and failed ones show there.
exec /usr/sbin/sshd -D -e
