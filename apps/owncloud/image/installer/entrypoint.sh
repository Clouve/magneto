#!/bin/bash

# ownCloud Docker Entrypoint Wrapper Script
# This script wraps the official ownCloud start with Clouve-specific initialization:
# 1. Makes tini PID 1, and takes the owner's password out of the environment of everything it starts
# 2. Waits for the database to be ready
# 3. Decides whether this start installs ownCloud (the install gate), before anything is written to the volume
# 4. Detects and handles URL changes for existing installations
# 5. Runs ownCloud's own start steps (the first install's, then every start's) and becomes Apache
#
# Note: We don't modify the official image's entrypoint - it remains at its original location.

# tini becomes PID 1 and keeps this environment for the container's life, the owner's password included (root only).
# It runs this script again as its child, passes the stop signal (SIGTERM) on to it and then to Apache, and reaps what
# the start leaves behind (release 5.0.3, D503-134, the design's section 1; tests/admin-password.test.sh).
if [ "$$" = 1 ]; then
    exec /usr/bin/tini -- "$0" "$@"
fi

# The container's signal lines (D503-570): signal_start comes first in tini's child, before anything that can fork.
# Only its writer then holds the container's stdout (tini, PID 1, keeps a copy and writes nothing), and this script and
# every process it starts write stderr; a signal line goes out with signal_line (installer/clouve-signal.sh).
# shellcheck source=clouve-signal.sh
. /clouve/app/installer/clouve-signal.sh
signal_start

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Path to the original ownCloud entrypoint (from the official image)
ORIGINAL_ENTRYPOINT="/usr/bin/entrypoint"

# ownCloud data directory
OWNCLOUD_DATA_DIR="/mnt/data"

# Marker file to track the last known domain
DOMAIN_MARKER="$OWNCLOUD_DATA_DIR/.owncloud_domain"

# Set error handling
set -e

# A stop request. Bash runs a trap only between two commands, so every wait below is a command in the background and
# a `wait`, which a signal ends at once. A step in the foreground (ownCloud's own start steps, the install among them)
# runs to its end first. The start then ends with status 0, before Apache starts.
stop_asked=0
trap 'stop_asked=1' TERM INT WINCH
# pause SECONDS: sleeps, unless a stop request comes first.
pause() {
    sleep "$1" &
    wait "$!" || :
}
# stopped: ends the start cleanly when a stop was asked for.
stopped() {
    [ "$stop_asked" = 1 ] || return 0
    echo "The container was asked to stop before Apache was started; stopping."
    exit 0
}
# in_bg COMMAND...: COMMAND in the background, waited for; a stop request ends the wait at once (status above 128).
in_bg() {
    "$@" &
    wait "$!"
}

# The owner's password (OWNCLOUD_ADMIN_PASSWORD) is copied into a shell variable that is never exported, and then it
# is out of the environment: no process started from here on holds it. Only the first install needs it, on its stdin
# (installer/first-install.sh). CLOUVE_OPS_PASSWORD goes too (ownCloud has no clouve-ops sshd). The database password
# stays: ownCloud's config template reads OWNCLOUD_DB_PASSWORD with getenv() at every request (the design's section 1,
# ownCloud's row: Kept).
unset owner_password
owner_password=${OWNCLOUD_ADMIN_PASSWORD-}
unset OWNCLOUD_ADMIN_PASSWORD CLOUVE_OPS_PASSWORD

# Root's reads and writes on the data volume, which belongs to www-data: safe_read and safe_write never follow a link
# there, and never wait on a pipe (tests/owncloud-domain-marker.test.sh).
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. /clouve/app/installer/root-paths.sh
# The install gate: whether this start lets ownCloud's own start install, from root's record in /mnt/data/.clouve-state
# (installer/install-gate.sh, the same file as the Moodle, Gibbon and Odoo images'), and ownCloud's own test and redo
# (installer/install-record.sh; tests/owncloud-cut-install.test.sh).
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. /clouve/app/installer/install-gate.sh
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. /clouve/app/installer/install-record.sh
# The stand-in (/clouve/standin/standin.sh, the same files in every image that has one; tests/standin.test.sh): a
# static page on port 8080 while the site is stopped at the install gate (gate_wait starts it) or a first install or
# its redo runs. It stops before ownCloud's own start, which installs and then starts Apache on the port: the health
# check's command asks /status.php. ownCloud has no AI Assistant, so the stopped page doesn't name one.
# shellcheck source-path=SCRIPTDIR source=../standin/standin.sh
. /clouve/standin/standin.sh
STANDIN_APP=owncloud
STANDIN_TITLE=ownCloud
STANDIN_PORT=8080
STANDIN_PATHS=/status.php
STANDIN_ASSISTANT=no

# looks_like_host TEXT: TEXT is a host name, with a port or without (letters, digits, dots and hyphens, then :port).
# The marker's old domain goes to the log only then: the volume is www-data's, so the marker may hold anything.
looks_like_host() {
    [[ ${#1} -le 259 && "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?(:[0-9]{1,5})?$ ]]
}

echo -e "${YELLOW}[INFO]${NC} Starting ownCloud initialization..."

# ============================================================================
# STEP 1: Wait for database to be ready
# ============================================================================

echo -e "${YELLOW}[INFO]${NC} Waiting for database to be ready..."
max_attempts=60
attempt=0

# Extract database host from OWNCLOUD_DB_HOST
DB_HOST="${OWNCLOUD_DB_HOST:-owncloud-mariadb}"

# Wait for database to be accessible. Each try is bounded (5 s to connect, 10 s in all), so a database that takes the
# connection and never answers can't hold the start, and a stop request ends the wait at once.
while [ $attempt -lt $max_attempts ]; do
    if in_bg timeout 10 mysqladmin --connect-timeout=5 ping -h "$DB_HOST" --silent 2>/dev/null; then
        echo -e "${GREEN}[SUCCESS]${NC} Database is ready!"
        break
    fi
    stopped
    attempt=$((attempt + 1))
    echo -e "${YELLOW}[WAIT]${NC} Database not ready yet... (attempt $attempt/$max_attempts)"
    pause 2
    stopped
done
stopped

if [ $attempt -eq $max_attempts ]; then
    echo -e "${RED}[ERROR]${NC} Database failed to become ready after $max_attempts attempts"
    exit 1
fi

# Wait a bit more to ensure database is fully initialized
pause 3
stopped

# ============================================================================
# STEP 2: Decide whether this start installs ownCloud (design-kit 14.2 and 15.5; D503-219)
# ============================================================================
# The decision only reads: on an installed site it writes S/installed when it is missing and S/last-good, and nothing
# else. For a first install the password check comes next, then S/installing, then every write of the install path,
# the domain marker below included. A first install that was cut off (S/installing without S/installed) runs again
# after what it made is removed; a volume that holds something but no installed ownCloud, or whose record says
# installed while config.php doesn't, is never installed: the start stops and waits.
GATE_APP=owncloud
GATE_TITLE=ownCloud
GATE_TOP="$OWNCLOUD_DATA_DIR"
GATE_VOLUMES=("$OWNCLOUD_DATA_DIR")
# What a stop names as gone, and whether support can put it back: install-record.sh's gate_app_installed sets both
# for every site it finds not installed, and repair.sh puts back what it calls repairable. These are only defaults, so
# the ending is the restore, the cautious one.
GATE_GONE="config.php or the installed setting in it is gone"
GATE_REPAIR=no
# ownCloud names no check to run before the record (GATE_BEFORE_RECORD), so status 3 doesn't come today; the case
# keeps the library's contract, as Odoo's and Gibbon's do (D503-939).
gate_status=0
gate_decide || gate_status=$?
case "$gate_status" in
    0) ;;
    3) gate_wait ;;  # no command: ownCloud has no AI Assistant and no clouve-ops sshd (ASK-29)
    *) exit 1 ;;
esac
case "$GATE_DECISION" in
    install | redo)
        # The first install sets the admin's password from OWNCLOUD_ADMIN_PASSWORD, and there is no default: with
        # none, the start stops as below (D503-665), with its own STOPPED line and the note, and writes nothing on the
        # site. The check reads the variable by name, so it gets a copy that is never exported, for this call only.
        declare +x OWNCLOUD_ADMIN_PASSWORD="$owner_password"
        if ! gate_password_check OWNCLOUD_ADMIN_PASSWORD "" "${OWNCLOUD_VERSION:-}"; then
            unset OWNCLOUD_ADMIN_PASSWORD
            gate_wait  # no command: ownCloud has no AI Assistant and no clouve-ops sshd (ASK-29)
        fi
        unset OWNCLOUD_ADMIN_PASSWORD
        ;;
    stop)
        # ownCloud isn't installed again, and nothing on the site is changed: the start waits with no Apache. The
        # stand-in's stopped page answers on port 8080, so the health check passes and the container keeps running;
        # staff read the note with kubectl exec. A restart decides the same way.
        gate_stop "" "${OWNCLOUD_VERSION:-}"
        gate_wait  # no command: ownCloud has no AI Assistant and no clouve-ops sshd (ASK-29)
        ;;
esac
if [ "$GATE_DECISION" = install ] || [ "$GATE_DECISION" = redo ]; then
    standin_start setup
    # The set-up's limit (D503-381; install-gate.sh's gate_limit_start): past it the start stops with its own STOPPED
    # line and waits, instead of showing the set-up page for good. The limit, 30 minutes, is well above the slowest
    # first install measured (Moodle's README, "The set-up's limit", says which). ownCloud's own start steps, the
    # install among them, run below as this script's children, so the limit's kill reaches them, and the limit ends
    # right before Apache.
    gate_limit_start 1800 "${OWNCLOUD_VERSION:-}"  # no command: no clouve-ops sshd (ASK-29)
fi
if [ "$GATE_DECISION" = install ]; then
    gate_set installing || exit 1
elif [ "$GATE_DECISION" = redo ]; then
    redo_cut_install || exit 1
fi
gate_clear_note || exit 1

if [ "$GATE_DECISION" = installed ]; then
    echo -e "${GREEN}[INFO]${NC} ownCloud appears to be already installed."
    OWNCLOUD_INSTALLED=true
else
    echo -e "${YELLOW}[INFO]${NC} ownCloud not yet installed. The first install runs before ownCloud's own start."
    OWNCLOUD_INSTALLED=false
fi

# ============================================================================
# STEP 3: Check and update domain if changed (for existing installations)
# ============================================================================

if [ "$OWNCLOUD_INSTALLED" = true ] && [ -n "$OWNCLOUD_DOMAIN" ]; then
    echo -e "${YELLOW}[INFO]${NC} Checking if OWNCLOUD_DOMAIN has changed..."

    # Read the previously stored domain from the marker file: only a regular file, never through a link, at most 300
    # bytes, and only a host name counts. Anything else there is named in the log, and its contents never are.
    PREVIOUS_DOMAIN=""
    if [ -e "$DOMAIN_MARKER" ] || [ -L "$DOMAIN_MARKER" ]; then
        if MARKER_TEXT="$(safe_read "$DOMAIN_MARKER" 300)"; then
            if [ "$MARKER_TEXT" = "$OWNCLOUD_DOMAIN" ] || looks_like_host "$MARKER_TEXT"; then
                PREVIOUS_DOMAIN="$MARKER_TEXT"
                echo -e "${YELLOW}[INFO]${NC} Previous domain from marker: $PREVIOUS_DOMAIN"
            else
                echo -e "${YELLOW}[WARNING]${NC} $DOMAIN_MARKER doesn't hold a host name, so it is ignored"
            fi
        else
            echo -e "${YELLOW}[WARNING]${NC} $DOMAIN_MARKER is a link or not a regular file, so it is ignored"
        fi
    else
        echo -e "${YELLOW}[INFO]${NC} No domain marker file found (first run after initialization)"
    fi

    echo -e "${YELLOW}[INFO]${NC} Current OWNCLOUD_DOMAIN: $OWNCLOUD_DOMAIN"

    # Check if domain has changed
    if [ -n "$PREVIOUS_DOMAIN" ] && [ "$PREVIOUS_DOMAIN" != "$OWNCLOUD_DOMAIN" ]; then
        echo -e "${YELLOW}[INFO]${NC} URL has changed!"
        echo -e "${YELLOW}[INFO]${NC}   Old domain: $PREVIOUS_DOMAIN"
        echo -e "${YELLOW}[INFO]${NC}   New domain: $OWNCLOUD_DOMAIN"
        # The wrapper changes no setting for it. It runs before ownCloud's own start links /var/www/owncloud/config to
        # the volume's config folder (installer/20-config.sh), so occ here finds no installed ownCloud: until 5.0.3 the
        # wrapper ran three occ calls that failed that way, then logged a success (D503-200). ownCloud's own start
        # writes overwrite.config.php from OWNCLOUD_DOMAIN and OWNCLOUD_TRUSTED_DOMAINS at every start, and its
        # overwrite.cli.url and trusted_domains override config.php's.
        echo -e "${YELLOW}[INFO]${NC} ownCloud's own start puts the new domain in overwrite.config.php"
    else
        echo -e "${GREEN}[INFO]${NC} OWNCLOUD_DOMAIN unchanged: $OWNCLOUD_DOMAIN"
    fi

    # Always update the domain marker file with the current domain: into a new file that replaces whatever is there,
    # a link included, without following it (safe_write). First, what a start cut off before the rename left.
    clear_temp_files "$OWNCLOUD_DATA_DIR" .owncloud_domain
    safe_write "$DOMAIN_MARKER" "$OWNCLOUD_DOMAIN"
    echo -e "${YELLOW}[INFO]${NC} Updated domain marker file"
elif [ -n "$OWNCLOUD_DOMAIN" ]; then
    # Not installed yet: ownCloud installs under this domain once this script hands over (STEP 5), so the marker gets it
    # now. Without it, the first start after the install found no marker and took the first address change for the
    # first run (tests/owncloud-domain-marker.test.sh). A start whose install fails writes it again next time.
    echo -e "${YELLOW}[INFO]${NC} First-time installation: recording the domain ownCloud installs under ($OWNCLOUD_DOMAIN)"
    clear_temp_files "$OWNCLOUD_DATA_DIR" .owncloud_domain
    safe_write "$DOMAIN_MARKER" "$OWNCLOUD_DOMAIN"
else
    echo -e "${YELLOW}[INFO]${NC} Skipping domain update check (OWNCLOUD_DOMAIN not set)"
fi

# ============================================================================
# STEP 4: Display configuration information
# ============================================================================

echo -e "${GREEN}[INFO]${NC} ownCloud Configuration:"
echo -e "${GREEN}[INFO]${NC}   Domain: ${OWNCLOUD_DOMAIN:-localhost:8080}"
echo -e "${GREEN}[INFO]${NC}   Admin User: ${OWNCLOUD_ADMIN_USERNAME:-admin}"
echo -e "${GREEN}[INFO]${NC}   Database Host: ${OWNCLOUD_DB_HOST:-owncloud-mariadb}"
echo -e "${GREEN}[INFO]${NC}   Database Name: ${OWNCLOUD_DB_NAME:-owncloud}"

# ============================================================================
# STEP 5: ownCloud's own start, then Apache
# ============================================================================
# For a first install or its redo the stand-in's set-up page stays on port 8080 through the install, and ends right
# before Apache. No other start has one running.
if [ "$GATE_DECISION" != install ] && [ "$GATE_DECISION" != redo ]; then
    standin_stop
fi

# Another command than the image's (`owncloud server`) goes to upstream's entrypoint, as before, without the owner's
# password. The set-up's limit and the set-up page are the image's own start's, so both end here: the exec replaces this
# shell and its traps, and the limit would end the command at 30 minutes with no STOPPED line (D503-1104).
if [ "$*" != "owncloud server" ]; then
    unset owner_password
    if [ -f "$ORIGINAL_ENTRYPOINT" ]; then
        gate_limit_end
        standin_stop
        stopped
        exec "$ORIGINAL_ENTRYPOINT" "$@"
    fi
    echo -e "${RED}[ERROR]${NC} Original ownCloud entrypoint not found at $ORIGINAL_ENTRYPOINT"
    exit 1
fi

# The first install (D503-134, D503-139): upstream's entrypoint with its settings, then Clouve's first-install.sh, which
# sources the steps of ownCloud's own start that a first install needs and installs through occ-install.sh, with the
# owner's password on its stdin (no process holds it in its environment, none puts it on a command line). Its
# post-install hook writes S/installed once ownCloud reports itself installed (installer/post-install.sh). It runs in
# the foreground: a stop request waits for it, and the start ends after it.
if [ "$GATE_DECISION" = install ] || [ "$GATE_DECISION" = redo ]; then
    echo -e "${YELLOW}[INFO]${NC} Installing ownCloud..."
    CLOUVE_FIRST_INSTALL=1 "$ORIGINAL_ENTRYPOINT" /clouve/app/installer/first-install.sh < <(printf '%s\n' "$owner_password")
    stopped
fi
unset owner_password

# Every start: all of ownCloud's own start steps (/etc/owncloud.d), as upstream's /usr/bin/owncloud sources them, in the
# foreground, so a stop request waits for them: 30-install finds the site installed and runs ownCloud's migrate (a no-op
# after a first install), and 55-cron starts the cron daemon, which outlives the step with no owner's password. Run as
# an exec instead, that chain would be tini's child with no trap, and a SIGTERM would cut a migrate at once.
echo -e "${YELLOW}[INFO]${NC} Starting ownCloud server..."
"$ORIGINAL_ENTRYPOINT" /usr/bin/owncloud true < /dev/null
stopped

# Apache's pid file ($APACHE_RUN_DIR/apache2.pid, set in /etc/entrypoint.d/99-apache.sh) is in the container's own
# files, so a restart finds the last run's. When the PID in it is alive in this start, apache2 takes it for a running
# server, says "already running" and exits, and the container stops (D503-154). Nothing has started Apache here yet.
# Clouve's server.sh, a copy of upstream's /usr/bin/server, sources ownCloud's settings and the pre-server hooks and
# execs apache2, so Apache is tini's child (installer/server.sh). The set-up's limit and the set-up page end first.
gate_limit_end
standin_stop
pgrep -x apache2 > /dev/null || rm -f -- "${APACHE_PID_FILE:-${APACHE_RUN_DIR:-/var/run/apache2}/apache2.pid}"
# The last look for a stop request, after everything that can take a while. From here on the server takes its own signals.
stopped
exec /clouve/app/installer/server.sh
