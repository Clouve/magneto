#!/bin/bash
# Entrypoint of the Nextcloud image. It runs as root, gets the container ready and then hands over to the official
# image's /entrypoint.sh, which starts Apache (running our hooks in /docker-entrypoint-hooks.d/). In order:
#
#   0. tini becomes PID 1 (release 5.0.3), with the cleaned admin login in NEXTCLOUD_ADMIN_USER and the decoded admin
#      email in NEXTCLOUD_ADMIN_EMAIL. The AI Assistant reads this container's environment from /proc/1/environ as soon
#      as sshd answers (step 5), and /proc/1/environ shows the environment PID 1 was started with, so the values it
#      must see go in first: the login and email, the database settings as MYSQL_* before the first install, the
#      preview concurrency and Apache's envvars, as 5.0.2's PID 1 (Apache) had them. tini keeps that environment, the
#      passwords included, for the container's life, runs this script again as its child, passes the stop signal
#      (SIGWINCH) on to it and reaps what SSH sessions leave behind.
#   1. As tini's child, it traps the stop signal, copies the passwords into shell variables and takes every one out of
#      its environment, so nothing it starts later has one: not Valkey, sshd, cron, the hooks or Apache. A step that
#      needs one gets it on its stdin. In a start that takes long (a first install or its redo, an upgrade, a start after
#      a stop or with a cut-off restore: nc_long_start) the stand-in's set-up page goes up on port 80 here, before the
#      database answers, and stays until Apache takes the port (D506-12). Before that, the install gate's record moves
#      from .clouve-state, where images before 5.0.6 kept it, to _oc_upgrade (nc_move_old_record, D506-120).
#   2. PHP's limits go into conf.d/zz-clouve.ini as plain values. The official nextcloud.ini reads them from the
#      environment, and occ run through sudo has none, so it would run at 128 MB with a warning on stdout.
#   3. Apache's worker count and the preview concurrency follow the container's memory limit (the sizing is in lib.sh).
#   4. Valkey, the in-container cache, has to answer before the official entrypoint starts: once the cache settings
#      are in config.php, occ fails without it. /run/clouve/tmp is the private folder for files that carry a secret.
#      When a restore was cut off, a note in /run/clouve says so, for the hooks, which can't see the restore marker.
#   5. The clouve-ops sshd for the AI Assistant. Its script reads CLOUVE_OPS_PASSWORD on its stdin, and starts sshd
#      only when there is one.
#   6. It waits up to 5 minutes for the database, then exits 1, so that nothing after it runs occ against a database
#      that is not up yet. Then the install gate (design-kit 14.2 and 14.3, D503-217; installer/install-gate.sh and
#      install-record.sh) decides from root's record in /var/www/html/_oc_upgrade and Nextcloud's own test (version.php
#      and config.php's 'installed' => true) whether this start installs Nextcloud, redoes a first install that was cut
#      off, starts the installed site, or stops: a site that isn't installed on a volume that holds one gets the STOPPED
#      line, the note and the stand-in's stopped page, and no Apache, cron or install, so no start ever serves
#      Nextcloud's web installer. A first install needs NEXTCLOUD_ADMIN_PASSWORD (checked before anything is written),
#      and runs under the set-up's limit. Only then, at every start that goes on, the volume's top folder becomes
#      www-data's when it is root's, as on a new Kubernetes disk
#      (nc_claim_new_volume), so that www-data can make the init lock in step 8; and when config.php exists, config.php's
#      database settings are made to match NEXTCLOUD_DB_* (nc_repair_db_config as www-data, the password on its stdin).
#      A cloned deployment's config.php still names the database it was copied from, and the official entrypoint's own
#      occ upgrade and the hooks' occ would fail on it.
#   7. A backup that the old container cut off: it turns maintenance mode off and removes the backup's marker.
#   8. The init lock file belongs to www-data, so that the hooks (run as www-data) can lock it too. www-data makes it
#      (nc_make_init_lock): root never creates anything at that path, it only opens it read-only.
#   9. Cron starts once config.php says Nextcloud is installed and the volume's version.php is the image's.
#  10. A first install (or its redo) only: a child step, `NEXTCLOUD_UPDATE=1 /entrypoint.sh true`, copies the code onto
#      the volume and installs Nextcloud. The build replaced the official entrypoint's install line with Clouve's
#      occ-install.sh, which gives the passwords to occ on its stdin, never on a command line. This step is upstream's
#      code, whose helpers keep their environment (su -p), so it gets the admin and database passwords in its
#      environment, and it runs only on an empty volume and ends before Apache starts (the design's one exception). The
#      hooks skip their work in it (CLV_NC_FIRST_INSTALL_STEP); the next step runs them. A failure ends the start with
#      one line, and no Apache. When it ends, the install gate records that Nextcloud is installed (14.3), and the
#      set-up's limit ends.
#  11. The official entrypoint again, as a child (start_nextcloud): it upgrades a site with older code, installs and
#      upgrades nothing on a site of its version, and runs the before-starting hook (the settings, and the first-install
#      steps while they aren't done). A hook that has long work to finish asks for the set-up page first, when it isn't
#      up. Then the stand-in lets go of port 80, and this script becomes Apache, tini's child. While a restore is cut
#      off and the code on the volume is not this image's, it starts Apache on the volume's code instead (nc_hold_upgrade_for_restore), so no upgrade runs on a half-restored database and the
#      AI Assistant can still reach Nextcloud to finish or undo the restore. The build changed three lines of the
#      official entrypoint (patch-official-entrypoint.sh): it opens the init lock read-only, it runs the volume's
#      version.php as www-data, and it installs through occ-install.sh.
#      When it fails because occ can't load an app that the database says is on, this start stops as in step 6
#      (stop_at_broken_app). After any other failure it ends with that status, and the container restarts.
#
# This script never logs or echoes a password and never puts one on a command line. Its first command starts the
# signal writer (installer/clouve-signal.sh): everything it and the programs it starts print goes to the container's
# stderr, Apache's logs and crond's included, and the container's stdout carries only the lines Clouve's alerts count.

set -eu

installer=/clouve/nextcloud/installer
# The signal writer comes first, before anything that can fork (D503-570, installer/clouve-signal.sh): from here on
# this shell's stdout, and that of everything it starts, is the container's stderr, and only signal_line reaches the
# container's stdout. The run again under tini below finds the writer alive and only moves stdout.
# shellcheck source=/dev/null
. "$installer/clouve-signal.sh" || { printf '[nextcloud] ERROR: cannot read %s\n' "$installer/clouve-signal.sh" >&2; exit 1; }
signal_start
# shellcheck source=/dev/null
. "$installer/lib.sh" || { printf '[nextcloud] ERROR: cannot read %s\n' "$installer/lib.sh" >&2; exit 1; }
# The install gate (design-kit 14.2; D503-217): installer/install-gate.sh, the same file as the Moodle, Gibbon,
# ownCloud, Odoo and WordPress images', and Nextcloud's own test and redo (installer/install-record.sh).
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$installer/install-gate.sh" || { printf '[nextcloud] ERROR: cannot read %s\n' "$installer/install-gate.sh" >&2; exit 1; }
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$installer/install-record.sh" || { printf '[nextcloud] ERROR: cannot read %s\n' "$installer/install-record.sh" >&2; exit 1; }
# The stand-in (/clouve/standin/standin.sh, the same files in every image that has one): a static page on port 80 for
# visitors while the site is stopped at the install gate (gate_wait starts it) or a first install or its redo runs. The
# platform's probe is healthcheck.sh, which passes on purpose in every state that nothing may cut short, so whenever it can
# pass before Apache has the port, the page is up (D506-12): from the end of step 1 in a start that takes long
# (nc_long_start in install-record.sh), and from the hook's request in one whose hook finishes what an earlier start left
# undone (step 11). It stops right before Apache takes the port. In a start without the page, the note plain-start
# (nc_note_plain_start in lib.sh) keeps the probe from passing on the official entrypoint's short hold of the init lock.
# shellcheck source=../standin/standin.sh
. /clouve/standin/standin.sh
STANDIN_APP=nextcloud
STANDIN_TITLE=Nextcloud
STANDIN_PORT=80
STANDIN_PATHS=/status.php
# The stopped page says to ask the AI Assistant only where there is one: the platform gives the container
# CLOUVE_OPS_PASSWORD only then (read before step 1 takes it out of the environment).
STANDIN_ASSISTANT=no
if [ -n "${CLOUVE_OPS_PASSWORD:-}" ]; then STANDIN_ASSISTANT=yes; fi

# page_up: whether the stand-in runs.
page_up() {
    [ -n "$STANDIN_PID" ] && kill -0 "$STANDIN_PID" 2>/dev/null
}
# setup_page: the stand-in's set-up page, unless it is up already: starting it again would close the port for a moment.
# With the page up, this is no plain start any more, so the note goes, and only then.
setup_page() {
    if ! page_up; then
        standin_start setup
    fi
    nc_note_plain_start off
}

# --- 0. tini, and what PID 1's environment holds ---------------------------------------------------------------------

# pid1_environment: the values PID 1 holds for the AI Assistant, the same in tini and in its child (a container started
# with Docker's --init gets them too): the cleaned login and email; before the first install, the database settings as
# the official entrypoint reads them (MYSQL_*), as 5.0.2 gave them; and the preview concurrency, which step 3 sizes.
pid1_environment() {
    local mem preview_new preview_all
    NEXTCLOUD_ADMIN_USER=$(nc_clean_admin_user "${NEXTCLOUD_ADMIN_USER:-admin}")
    NEXTCLOUD_ADMIN_EMAIL=$(nc_decode_entities "${NEXTCLOUD_ADMIN_EMAIL:-}")
    export NEXTCLOUD_ADMIN_USER NEXTCLOUD_ADMIN_EMAIL
    if [ ! -f /var/www/html/version.php ]; then
        export MYSQL_HOST=${NEXTCLOUD_DB_HOST-} MYSQL_DATABASE=${NEXTCLOUD_DB_NAME-} MYSQL_USER=${NEXTCLOUD_DB_USER-} \
            MYSQL_PASSWORD=${NEXTCLOUD_DB_PASSWORD-}
    fi
    mem=$(nc_memory_limit_mb)
    read -r preview_new preview_all <<<"$(nc_preview_concurrency "$mem")"
    export CLV_PREVIEW_CONCURRENCY_NEW=$preview_new CLV_PREVIEW_CONCURRENCY_ALL=$preview_all
}
pid1_environment

if [ "$$" = 1 ]; then
    # Apache's own settings, as apache2-foreground reads them: 5.0.2's PID 1 was Apache, started with them.
    : "${APACHE_CONFDIR:=/etc/apache2}"
    : "${APACHE_ENVVARS:=$APACHE_CONFDIR/envvars}"
    if [ -f "$APACHE_ENVVARS" ]; then
        # shellcheck source=/dev/null
        . "$APACHE_ENVVARS"
    fi
    exec /usr/bin/tini -- "$0" "$@"
fi

# --- 1. the stop signal, the passwords and the volume ----------------------------------------------------------------

# The image's stop signal is SIGWINCH (Apache's graceful stop), and tini passes it, and SIGTERM, on to this script.
# The trap only records it: a wait (pause) ends at once, stopped then ends the start with status 0, and a foreground
# step (an occ call, the first install) runs to its end first, or the platform's grace ends it.
stop_asked=0
trap 'stop_asked=1' TERM INT WINCH
pause() {
    sleep "$1" &
    wait "$!" || :
}
stopped() {
    if [ "$stop_asked" = 1 ]; then
        nc_log 'a stop was asked for, so the start ends here'
        exit 0
    fi
}

nc_log "admin login: $NEXTCLOUD_ADMIN_USER"

admin_password=${NEXTCLOUD_ADMIN_PASSWORD-}
db_password=${NEXTCLOUD_DB_PASSWORD-}
ops_password=${CLOUVE_OPS_PASSWORD-}
unset NEXTCLOUD_ADMIN_PASSWORD NEXTCLOUD_DB_PASSWORD MYSQL_PASSWORD CLOUVE_OPS_PASSWORD MYSQL_HOST MYSQL_DATABASE \
    MYSQL_USER

for var in NEXTCLOUD_DB_HOST NEXTCLOUD_DB_NAME NEXTCLOUD_DB_USER; do
    if [ -z "${!var-}" ]; then
        printf '[nextcloud] ERROR: %s is not set, so Nextcloud cannot reach its database\n' "$var" >&2
        exit 1
    fi
done
if [ -z "$db_password" ]; then
    printf '[nextcloud] ERROR: %s is not set, so Nextcloud cannot reach its database\n' NEXTCLOUD_DB_PASSWORD >&2
    exit 1
fi

# Whether the owner's password matters is the install gate's call (step 6): only a first install needs it.

# The install gate's settings (step 6). GATE_TOP comes this early for nc_long_start, which reads the record.
GATE_APP=nextcloud
GATE_TITLE=Nextcloud
GATE_TOP=/var/www/html
GATE_VOLUMES=(/var/www/html)
# First of all the record goes where this image keeps it: everything below reads it there.
nc_move_old_record || exit 1
if nc_long_start; then
    setup_page
else
    nc_note_plain_start on
fi

# --- 2. PHP's limits -------------------------------------------------------------------------------------------------

php_ini=/usr/local/etc/php/conf.d/zz-clouve.ini
if ! printf '; Written by %s at every start.\nmemory_limit=%s\nupload_max_filesize=%s\npost_max_size=%s\napc.shm_size=64M\n' \
        "$installer/entrypoint.sh" "${PHP_MEMORY_LIMIT:-512M}" "${PHP_UPLOAD_LIMIT:-512M}" "${PHP_UPLOAD_LIMIT:-512M}" \
        >"$php_ini"; then
    nc_warn "could not write $php_ini, so occ run through sudo gets PHP's default limits"
fi

# --- 3. Apache workers and previews ----------------------------------------------------------------------------------

mem=$(nc_memory_limit_mb)
workers=$(nc_apache_workers "$mem")
preview_new=$CLV_PREVIEW_CONCURRENCY_NEW preview_all=$CLV_PREVIEW_CONCURRENCY_ALL

mpm_conf=/etc/apache2/conf-enabled/zz-clouve-mpm.conf
if ! printf '# Written by %s at every start, from the memory limit.\n<IfModule mpm_prefork_module>\n\tServerLimit %s\n\tMaxRequestWorkers %s\n</IfModule>\n' \
        "$installer/entrypoint.sh" "$workers" "$workers" >"$mpm_conf"; then
    nc_warn "could not write $mpm_conf, so Apache keeps its default of 150 workers"
fi
if [ -n "$mem" ]; then limit="memory limit $mem MB"; else limit="no memory limit"; fi
nc_log "$limit: Apache MaxRequestWorkers $workers, preview_concurrency_new $preview_new," \
    "preview_concurrency_all $preview_all"

# --- 4. the private folder, the restore note and Valkey ---------------------------------------------------------------

if ! install -d -o www-data -g www-data -m 700 /run/clouve/tmp; then
    printf '[nextcloud] ERROR: cannot make /run/clouve/tmp\n' >&2
    exit 1
fi

# The AI Assistant's restore.sh keeps a marker in data/clouve-backups while it works, and the hooks must then leave
# maintenance mode and any upgrade alone. The skill keeps that folder root's alone, so www-data, which runs the hooks,
# can't see the marker. Root writes a note in /run/clouve that the hooks read, or removes an old one
# (nc_note_restore_marker and nc_restore_cut_off in lib.sh).
nc_note_restore_marker

# Valkey's restart loop and cron (step 9) ignore SIGHUP: an ungraceful Apache restart's SIGHUP (apache2ctl restart)
# reaches its process group, and they would end for good. valkey-server ignores SIGHUP itself, and sshd reloads on
# it. An ignored signal stays ignored across exec. Each starts as a program of its own (exec), so its environment is
# the one this script has now, with no password in it (a forked shell that execs nothing would show the environment
# this script was started with).
valkey_sock=/run/clouve/valkey/valkey.sock
(
    trap '' HUP
    exec "$installer/start-valkey.sh"
) &
deadline=$((SECONDS + 30))
until [ "$(timeout 3 valkey-cli -s "$valkey_sock" ping 2>/dev/null)" = PONG ]; do
    stopped
    if [ "$SECONDS" -ge "$deadline" ]; then
        printf '[nextcloud] ERROR: Valkey did not answer PING on %s within 30 s\n' "$valkey_sock" >&2
        exit 1
    fi
    pause 1
done
nc_log "Valkey answers on $valkey_sock"

# --- 5. the clouve-ops sshd ------------------------------------------------------------------------------------------

# The password goes on its stdin, and it gives it to chpasswd the same way. sshd itself gets none.
"$installer/start-clouve-ops-sshd.sh" < <(printf '%s\n' "$ops_password") &
unset ops_password

# --- 6. the database -------------------------------------------------------------------------------------------------

# One try: a plain PDO connection with the host, database and user from the environment and the password from stdin. It
# prints only the error message, never the stack trace, whose arguments would include the password.
# PDO::ATTR_TIMEOUT bounds only the TCP connect: the server's greeting is read under mysqlnd.net_read_timeout (86400 s
# in this image), so a server that accepts and never greets would hold a try past the deadline. timeout 10 bounds the
# whole try. It runs in the background and this script waits for it, so a stop request ends the wait at once.
IFS= read -r -d '' db_check <<'PHP' || :
$password = (string) stream_get_contents(STDIN);
if (substr($password, -1) === "\n") {
    $password = substr($password, 0, -1);
}
try {
    new PDO("mysql:host=" . getenv('NEXTCLOUD_DB_HOST') . ";dbname=" . getenv('NEXTCLOUD_DB_NAME'),
        getenv('NEXTCLOUD_DB_USER'), $password, [PDO::ATTR_TIMEOUT => 5]);
} catch (Throwable $e) {
    echo $e->getMessage(), "\n";
    exit(1);
}
PHP

db_wait=300
nc_log "waiting for the database at $NEXTCLOUD_DB_HOST (at most $db_wait s)"
deadline=$((SECONDS + db_wait))
next_log=$SECONDS
db_out=$(mktemp)
trap 'rm -f -- "$db_out"' EXIT
while :; do
    rc=0
    timeout 10 php -d display_errors=stderr -r "$db_check" < <(printf '%s\n' "$db_password") >"$db_out" 2>&1 &
    wait "$!" || rc=$?
    stopped
    reason=$(cat -- "$db_out")
    if [ "$rc" -eq 0 ]; then
        break
    fi
    if [ "$rc" -eq 124 ]; then
        reason='no answer within 10 s'
    elif [ -z "$reason" ]; then
        reason="php exited with status $rc and printed nothing"
    else
        reason=$(nc_first_lines "$reason")
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
        printf '[nextcloud] ERROR: the database at %s did not answer within %s s, so Nextcloud is not started: %s\n' \
            "$NEXTCLOUD_DB_HOST" "$db_wait" "$reason" >&2
        exit 1
    fi
    # One line every 30 s is enough to see what is wrong.
    if [ "$SECONDS" -ge "$next_log" ]; then
        nc_log "the database does not answer yet: $reason"
        next_log=$((SECONDS + 30))
    fi
    pause 5
    stopped
done
rm -f -- "$db_out"
trap - EXIT
nc_log "the database answers"

# The install gate: it only reads (version.php, config.php as www-data, the database) and decides; on installed it
# also writes the record's installed (when missing) and last-good (15.4).
image_version=$(nc_version_of /usr/src/nextcloud/version.php)
# install-record.sh's gate_app_installed sets both for a site that isn't installed.
GATE_GONE="version.php is gone"
GATE_REPAIR=no
# Nextcloud names no check to run before the record (GATE_BEFORE_RECORD), so status 3 doesn't come today; the case keeps
# the library's contract, as Odoo's and Gibbon's do (D503-939).
gate_status=0
gate_decide || gate_status=$?
case $gate_status in
    0) ;;
    # shellcheck disable=SC2119  # no command to start: sshd is up already
    3) gate_wait ;;
    *) exit 1 ;;
esac
case $GATE_DECISION in
    install | redo)
        # The first install sets the admin's password from NEXTCLOUD_ADMIN_PASSWORD, and there is no default: with
        # none, the start stops as below (D503-665), and its note is all it writes. The check reads an unexported copy.
        declare +x NEXTCLOUD_ADMIN_PASSWORD="$admin_password"
        if ! gate_password_check NEXTCLOUD_ADMIN_PASSWORD "" "$image_version"; then
            unset NEXTCLOUD_ADMIN_PASSWORD
            # shellcheck disable=SC2119  # no command to start: sshd is up already
            gate_wait
        fi
        unset NEXTCLOUD_ADMIN_PASSWORD
        setup_page
        # The set-up's limit (D503-381; install-gate.sh's gate_limit_start): past it the start stops with its own
        # STOPPED line, the note and the stopped page, instead of showing the set-up page for good. 2400 s is above
        # the slowest first install measured (the image's README), and CLOUVE_INSTALL_LIMIT_SECONDS can set another.
        # The stop starts sshd again from PID 1's copy of the password (its first start is killed with the rest).
        gate_limit_start 2400 "$image_version" "$installer/start-clouve-ops-sshd.sh" --from-pid1
        if [ "$GATE_DECISION" = install ]; then
            gate_set installing || exit 1
        else
            nc_redo_cut_install || exit 1
        fi
        ;;
    stop)
        # The site isn't installed, but the volume holds one: no install, no cron and no Apache. The STOPPED line, the
        # note, the stand-in's stopped page and the wait; sshd is up already (step 5).
        nc_note_plain_start off
        gate_stop "$(nc_version_of /var/www/html/version.php)" "$image_version"
        # shellcheck disable=SC2119  # no command to start: sshd is up already
        gate_wait
        ;;
esac
# The time of an earlier stop, for a start that stops again in step 11.
stop_since=$(_gate_stop_since)
gate_clear_note || exit 1
stopped

# The volume's top folder. On a new Kubernetes disk it is root's, mode 755, and www-data could make nothing in it: not
# the init lock of step 8, and the official entrypoint's read-only open of the lock would then stop every start. Docker
# fills a new volume from the image, where the folder is www-data's and 1777, so there it is already as it should be.
# The install gate comes first, so a start that stops there leaves the volume as it was; the record's folder in it
# stays root's.
nc_claim_new_volume /var/www/html || :

# The repair runs as www-data, which owns config.php: PHP includes config.php to read it, and config.php is code that
# www-data can change, so root must not run it. It needs no database, and reads the password on its stdin. Its status
# is 0 when it changed config.php (it logs that), 1 when there was nothing to change and 2 when it could not (it
# warns). None of them stops the start. It runs at every start, before the official entrypoint and the hooks, which
# get no database password and need none: a clone's config.php names the right database before any occ call.
if [ -f /var/www/html/config/config.php ]; then
    rc=0
    # shellcheck disable=SC2016  # $1 is for the inner bash, which gets the path of lib.sh as its first argument.
    printf '%s\n' "$db_password" | nc_www bash -c '. "$1" && nc_repair_db_config' _ "$installer/lib.sh" || rc=$?
    case $rc in
        0 | 1 | 2) ;;
        *) nc_warn "the check of the database settings in config.php failed (exit status $rc)" ;;
    esac
fi

# --- 7. a backup that the old container cut off ----------------------------------------------------------------------

# The AI Assistant's backup.sh keeps a marker in data/clouve-backups, and holds a flock on it, while it holds maintenance
# mode on. A marker that nobody holds a lock on now means that the backup died with the old container, and maintenance
# mode stayed on. A locked one belongs to a backup the assistant started in this container (its sshd is up already), and
# is left alone. It is cleared here, by root: the hooks run as www-data, which can neither see nor remove a file in that
# folder, and the official entrypoint's own occ upgrade, which comes next, would keep a maintenance mode it finds on. occ
# runs as www-data, which owns config.php, and needs the database, so this comes after the wait (nc_clear_cut_off_backup
# in lib.sh).
if [ -f /var/www/html/config/config.php ]; then
    OCC='nc_www php /var/www/html/occ' nc_clear_cut_off_backup
fi

# --- 8. the init lock ------------------------------------------------------------------------------------------------

# The official entrypoint opens this file as root, read-only, and the before-starting hook locks it as www-data. The
# folder is www-data's (on a new disk, step 1 makes it so), so www-data makes the file a plain file of its own
# (nc_make_init_lock in lib.sh), and root never creates anything here. A failure is a warning: a missing file then stops
# the official entrypoint at its open, and anything else left here opens, but the probe never counts the lock as held.
nc_make_init_lock /var/www/html/nextcloud-init-sync.lock || :

# --- 9. cron ---------------------------------------------------------------------------------------------------------

# BusyBox crond runs the image's root-owned crontab for www-data (*/5 * * * * php -f /var/www/html/cron.php), and its
# jobs inherit this environment. SIGHUP: see step 4. start-cron.sh waits until config.php says Nextcloud is installed
# and the volume's version.php is the image's, then becomes crond.
(
    trap '' HUP
    exec "$installer/start-cron.sh"
) &
cron_pid=$!

# --- 10. the first install -------------------------------------------------------------------------------------------

if [ "$GATE_DECISION" != installed ]; then
    nc_log 'a new volume: the official entrypoint copies the code and installs Nextcloud'
    rc=0
    CLV_NC_FIRST_INSTALL_STEP=1 NEXTCLOUD_UPDATE=1 NEXTCLOUD_ADMIN_PASSWORD="$admin_password" \
        MYSQL_HOST="$NEXTCLOUD_DB_HOST" MYSQL_DATABASE="$NEXTCLOUD_DB_NAME" MYSQL_USER="$NEXTCLOUD_DB_USER" \
        MYSQL_PASSWORD="$db_password" /entrypoint.sh true || rc=$?
    stopped
    if [ "$rc" -ne 0 ]; then
        printf '[nextcloud] ERROR: the first install stopped with exit status %s, so Nextcloud is not started; the next start installs it again from the start\n' "$rc" >&2
        exit 1
    fi
    # The install's last write is done (the hooks' work follows in step 11 and runs again while it isn't finished), and
    # no code of the site has been served yet: from here on the install gate counts Nextcloud as installed (14.3).
    gate_set installed || exit 1
fi
unset admin_password

# --- 11. the official entrypoint -------------------------------------------------------------------------------------

# While a restore is cut off, an upgrade to this image waits. The official entrypoint would copy the new code over the
# old and run occ upgrade on a half-restored database, and a failure there would stop the container at every start.
# Apache starts on the code that is on the volume instead, and the start after the restore upgrades as usual. Cron waits
# meanwhile (step 9 needs the image's version.php).
if nc_hold_upgrade_for_restore; then
    nc_warn "A restore was cut off ($(nc_marker_path restore) is there), and the code on the volume is not this image's, so the upgrade waits until the AI Assistant finishes or undoes the restore. Apache starts on the code that is there, without the official entrypoint."
    nc_note_plain_start off
    gate_limit_end
    standin_stop
    stopped
    exec "$@"
fi
# The set-up's limit ends here, before the hooks, whose app downloads have limits of their own.
gate_limit_end

# start_nextcloud: the official entrypoint's own work: an upgrade when the volume has older code, then the before-starting
# hook. It runs as a child, so that this script, which is root's and has the stand-in, keeps the page up until that work
# has ended, and starts it when the hook asks (nc_ask_for_page in lib.sh; CLV_NC_PAGE=ask says that somebody listens). Its
# command is `apache2 -v`, which prints Apache's version and ends: the official entrypoint does its work only for a
# command named apache. A stop request lets the work end and then ends the start. The status is the official entrypoint's.
start_nextcloud() {
    local rc=0 pid nap wanted answer ask=ask
    wanted=$(nc_marker_path page-wanted)
    answer=$(nc_marker_path page-answer)
    rm -rf -- "$wanted" "$answer" "$(nc_marker_path broken-app)" || :
    if page_up; then ask=''; fi
    CLV_NC_PAGE=$ask /entrypoint.sh apache2 -v &
    pid=$!
    while [ -n "$ask" ] && kill -0 "$pid" 2>/dev/null; do
        if [ -e "$wanted" ]; then
            setup_page
            : >"$answer" || :
            ask=''
        else
            sleep 0.2 &
            nap=$!
            wait -n "$pid" "$nap" || :
        fi
    done
    # a signal ends a wait early (the status is above 128 then too), so wait until the child is gone
    while kill -0 "$pid" 2>/dev/null; do
        wait "$pid" || :
    done
    wait "$pid" || rc=$?
    return "$rc"
}

# stop_at_broken_app: for a start whose official entrypoint failed. When the hook left the id of an app that occ can't load
# (nc_app_in_error in lib.sh) and the database says that this app is on, every start would end the same way, seconds
# after it began, and take SSH with it. (occ loads no app that is off, so one that is off is not the cause, even when
# the error names a class of it that another app asked for.) So this start stops as at the install gate: the STOPPED
# line, the note (kind=app), the stopped page and the wait, with sshd up and no cron. It changes nothing on the site: the
# AI Assistant or support repairs the app or moves its folder away and ends the wait (the README, "An app that keeps
# Nextcloud from starting"), and the next start checks again. In every other case it returns, and the start ends as
# before. www-data wrote the id, so root checks it again.
stop_at_broken_app() {
    local app on
    app=$(nc_www_read "$(nc_marker_path broken-app)") || return 0
    nc_is_app_id "$app" || return 0
    on=$(nc_sql "SELECT configvalue FROM ${NC_PREFIX}appconfig WHERE appid = '$app' AND configkey = 'enabled'" 2>/dev/null) || return 0
    [ -n "$on" ] && [ "$on" != no ] || return 0
    stopped
    kill "$cron_pid" 2>/dev/null || :
    nc_note_plain_start off
    _gate_stop_log "the app $app keeps Nextcloud from starting: some of its files are missing, or PHP can't run them. Nothing was changed. The AI Assistant or Clouve support can move the app's folder out of the way and start the container again. Nextcloud then runs without $app, and the app's data stays." \
        "$stop_since" "$(nc_version_of /var/www/html/version.php)" "$image_version" "" app
    # shellcheck disable=SC2119  # no command to start: sshd is up already
    gate_wait
}

case ${1-} in
    apache*)
        rc=0
        start_nextcloud || rc=$?
        stopped
        if [ "$rc" -ne 0 ]; then
            stop_at_broken_app
            exit "$rc"
        fi
        # The stand-in lets go of port 80 (nothing to do when it didn't run), and this script becomes Apache. A stop that
        # came meanwhile still ends the start here.
        nc_note_plain_start off
        standin_stop
        stopped
        exec "$@"
        ;;
esac
# Another command than the image's: the official entrypoint runs it, and does nothing else.
nc_note_plain_start off
standin_stop
stopped
exec /entrypoint.sh "$@"
