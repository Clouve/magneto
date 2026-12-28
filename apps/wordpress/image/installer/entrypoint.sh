#!/bin/bash

# WordPress Docker Entrypoint Wrapper Script
# This script wraps the official WordPress image with Clouve-specific initialization. It runs as root:
#  0. It cleans WORDPRESS_DEBUG, and as the container's first process it starts tini (PID 1), which runs this script
#     again as its child and keeps the container's environment for the AI Assistant.
#  1. It keeps the owner's password and CLOUVE_OPS_PASSWORD in variables of its own and takes them out of its
#     environment, so nothing it starts holds them.
#  2. It starts the clouve-ops sshd, with the password on its stdin.
#  3. It waits for the database, each try bounded.
#  4. The install gate (design-kit 14.2, D503-216; installer/install-gate.sh and install-record.sh) decides from root's
#     record in /var/www/html/.clouve-state and WordPress's own test whether this start installs WordPress, redoes a
#     first install that was cut off, starts the installed site, or stops: a site that isn't installed on a volume that
#     holds one gets the STOPPED line, the note and the stand-in's stopped page, and no Apache. A first install needs
#     the owner's password, and runs under the set-up's limit with the stand-in's set-up page on port 80.
#  5. On a new disk it gives the volume's top folder to www-data, and as www-data the official image's own step copies
#     WordPress's files in and writes wp-config.php (docker-ensure-installed.sh).
#  6. An installed site: its address is brought up to date, through wp-cli as www-data (wp_www).
#  7. A first install: wp core install and the admin's password (on wp-cli's stdin); a failure ends the start.
#  8. The first install's settings, and then the record that WordPress is installed.
#  9. It gives the uploads folder to www-data, and becomes Apache, tini's child.
# A stop request (the image's SIGWINCH, passed on by tini) ends a wait at once, and any other step when it ends, with
# status 0 (release 5.0.3, the design's section 1).
#
# Note: We don't modify the official image's entrypoint - it remains at its original location.

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# WordPress installation directory
WP_DIR="/var/www/html"
INSTALLER=/clouve/wordpress/installer
# The signal writer comes first, before anything that can fork (D503-570, installer/clouve-signal.sh): from here on
# this shell's stdout, and that of everything it starts, is the container's stderr, and only signal_line reaches the
# container's stdout. The run again under tini below finds the writer alive and only moves stdout.
# shellcheck source=/dev/null
. "$INSTALLER/clouve-signal.sh" || { printf '[wordpress] ERROR: cannot read %s\n' "$INSTALLER/clouve-signal.sh" >&2; exit 1; }
signal_start

# Set error handling - don't exit on error, just log it
set +e

# WORDPRESS_DEBUG='false' would turn WP_DEBUG on: the official wp-config.php reads it at every request as
# !!getenv_docker('WORDPRESS_DEBUG', ''), so any value that isn't empty means on. Unset it when it says off (false, off
# or no, in any case). Apache, which this script becomes, and the AI Assistant's wp.sh, which reads PID 1's environment,
# then see WP_DEBUG off. Any other value, such as 1, keeps it on. tests/wordpress-debug.test.sh checks. It runs before
# tini starts, so PID 1 holds the cleaned value, and again in tini's child, so a container started with Docker's own
# --init gets it too.
case "${WORDPRESS_DEBUG:-}" in
    [Ff][Aa][Ll][Ss][Ee] | [Oo][Ff][Ff] | [Nn][Oo]) unset WORDPRESS_DEBUG ;;
esac

# ============================================================================
# STEP 0: tini
# ============================================================================
# tini becomes PID 1 and keeps this environment for the container's life: the AI Assistant reads it there. It runs
# this script again as its child, passes the image's stop signal on to it (and then to Apache), and reaps what SSH
# sessions leave behind.
if [ "$$" = 1 ]; then
    # Up to 5.0.2 Apache was PID 1, and its start-up (apache2-foreground) exported Apache's settings from envvars
    # first, so PID 1 held them, and LANG. The AI Assistant's fetch took them from there, so PID 1 gets them here.
    if [ -f "${APACHE_ENVVARS:-/etc/apache2/envvars}" ]; then
        # shellcheck source=/dev/null  # the base image's file
        . "${APACHE_ENVVARS:-/etc/apache2/envvars}"
    fi
    exec /usr/bin/tini -- "$0" "$@"
fi

# A stop request. Bash runs a trap only between two commands, so every wait below is a command in the background and
# a `wait`, which a signal ends at once. A step in the foreground (the copy of WordPress's files, an install, a wp-cli
# call) runs to its end first.
stop_asked=0
trap 'stop_asked=1' TERM INT WINCH

# pause SECONDS: sleeps, unless a stop request comes first.
pause() {
    sleep "$1" &
    wait "$!" 2> /dev/null
}

# stopped: ends the start cleanly when a stop was asked for.
stopped() {
    [ "$stop_asked" = 1 ] || return 0
    echo -e "${YELLOW}[INFO]${NC} The container was asked to stop before Apache was started; stopping."
    exit 0
}

# shellcheck source=root-paths.sh
. "$INSTALLER/root-paths.sh"
# shellcheck source=lib.sh
. "$INSTALLER/lib.sh"
# The install gate (design-kit 14.2; D503-216): whether this start installs WordPress, from root's record in
# /var/www/html/.clouve-state (installer/install-gate.sh, the same file as the Moodle, Gibbon, ownCloud, Odoo and
# Nextcloud images'), and WordPress's own test and redo (installer/install-record.sh).
# shellcheck source=install-gate.sh
. "$INSTALLER/install-gate.sh"
# shellcheck source=install-record.sh
. "$INSTALLER/install-record.sh"
# The stand-in (/clouve/standin/standin.sh, the same files in every image that has one): a static page on port 80 while
# the site is stopped at the install gate (gate_wait starts it) or a first install or its redo runs. It stops before
# Apache takes the port.
# shellcheck source=../standin/standin.sh
. /clouve/standin/standin.sh
STANDIN_APP=wordpress
STANDIN_TITLE=WordPress
STANDIN_PORT=80
STANDIN_PATHS=""
# The stopped page says to ask the AI Assistant only where there is one: the platform gives the container
# CLOUVE_OPS_PASSWORD only then (read before step 1 takes it out of the environment).
STANDIN_ASSISTANT=no
if [ -n "${CLOUVE_OPS_PASSWORD:-}" ]; then STANDIN_ASSISTANT=yes; fi

# ============================================================================
# STEP 1: the passwords
# ============================================================================
# Each password this start needs, in a shell variable that is never exported, and then none left in the environment:
# no process started from here on holds one (tests/admin-password.test.sh). sshd's start gets CLOUVE_OPS_PASSWORD on
# its stdin, and the install's wp eval the owner's. WORDPRESS_DB_PASSWORD stays: wp-config.php reads it from Apache's
# environment at every request. Whether a missing owner's password matters is the install gate's call (step 5): only a
# first install needs it.
unset wp_admin_password wp_ops_password
wp_admin_password=${WORDPRESS_ADMIN_PASSWORD-}
wp_ops_password=${CLOUVE_OPS_PASSWORD-}
unset WORDPRESS_ADMIN_PASSWORD CLOUVE_OPS_PASSWORD

# ============================================================================
# STEP 2: CLOUVE-OPS SSHD: shell channel for the magneto-agent container's Claude Code
# ============================================================================
# In the background, with CLOUVE_OPS_PASSWORD (the same value on all three services) on its stdin: it applies the
# password to the clouve-ops user with chpasswd, then becomes sshd -D. It ends with the container. It exits harmlessly
# (logged) when CLOUVE_OPS_PASSWORD is unset, i.e. on agent-less deployments. It starts first, so the magneto-agent's
# sidecar-fetcher can pull the persona while the start waits for the database or installs WordPress, and support can
# reach a start that stops at the install gate.
"$INSTALLER/start-clouve-ops-sshd.sh" < <(printf '%s\n' "$wp_ops_password") &
unset wp_ops_password

# ============================================================================
# STEP 3: Wait for database to be ready
# ============================================================================

echo -e "${YELLOW}[INFO]${NC} Waiting for database to be ready..."
max_attempts=60

# Extract host and port from WORDPRESS_DB_HOST
DB_HOST="${WORDPRESS_DB_HOST%%:*}"
DB_PORT="${WORDPRESS_DB_HOST##*:}"
if [ "$DB_PORT" = "$DB_HOST" ]; then
    DB_PORT="3306"
fi

# db_query SQL [DATABASE]: runs SQL as WordPress's database user, from root, with the password in MYSQL_PWD, in this
# one command's environment (a command line can be read by every process in the container). Each call is bounded: 5 s
# to connect, 10 s in all, so a database that takes the connection and never answers can't hold the start.
db_query() {
    MYSQL_PWD="${WORDPRESS_DB_PASSWORD}" timeout 10 mysql --connect-timeout=5 -h "$DB_HOST" -P "$DB_PORT" \
        -u "${WORDPRESS_DB_USER}" ${2:+"$2"} -e "$1" > /dev/null 2>&1
}

attempt=0
while [ $attempt -lt $max_attempts ]; do
    db_query "SELECT 1" &
    wait "$!"
    rc=$?
    stopped
    if [ "$rc" -eq 0 ]; then
        echo -e "${GREEN}[SUCCESS]${NC} Database is ready!"
        break
    fi
    attempt=$((attempt + 1))
    echo -e "${YELLOW}[WAIT]${NC} Database not ready yet... (attempt $attempt/$max_attempts)"
    pause 5
    stopped
done

if [ $attempt -eq $max_attempts ]; then
    echo -e "${RED}[ERROR]${NC} Database failed to become ready after $max_attempts attempts"
    exit 1
fi

# ============================================================================
# STEP 4: the install gate
# ============================================================================
# WordPress's own test (install-record.sh's wp_options_test) asks the database, a few times when it must, whether the
# options table is there. When the answer stays unknown, the start ends here with one line (WORDS 35) and changes
# nothing; the next one asks again.
wp_options_test
if [ "$?" -eq 2 ]; then
    wp_test_unknown_line
    exit 1
fi
stopped
# What a stop names as the versions: the WordPress the volume holds, and the image's.
WP_IMAGE_VERSION="$(wp_version_of /usr/src/wordpress/wp-includes/version.php)"
GATE_APP=wordpress
GATE_TITLE=WordPress
GATE_TOP="$WP_DIR"
GATE_VOLUMES=("$WP_DIR")
# install-record.sh's gate_app_installed sets both for a site that isn't installed.
GATE_GONE="WordPress's options table is gone"
GATE_REPAIR=no

# wp_set_admin_password: sets the admin's password to the deployment's, as www-data, from the docroot. wp eval reads the
# admin's login and the password on its stdin, one line each (never on a command line or in an environment), and sets
# the password trimmed at both ends, as wp_install would store it (WordPress's sign-in trims what's typed too). The
# login is looked up as wp_install stored it (sanitize_user, strict). Status 0 when it was set.
wp_set_admin_password() {
    # shellcheck disable=SC2016  # PHP code, for wp eval
    printf '%s\n%s\n' "${WORDPRESS_ADMIN_USER}" "$wp_admin_password" | (cd "$WP_DIR" && wp_www wp eval '
        $in = explode("\n", (string) stream_get_contents(STDIN), 2);
        $password = trim($in[1] ?? "");
        $user = get_user_by("login", sanitize_user($in[0], true));
        if (!$user || $password === "") {
            exit(1);
        }
        wp_set_password($password, $user->ID);
        echo "Admin account: WordPress user " . $user->ID . "\n";' 2>&1)
}

# wp_first_install_settings: the first install's own settings (step 8), as www-data from the docroot. Only a first
# install applies them, and a site whose first install 5.0.2 cut before them (below). Each is applied only while it still
# has the value WordPress's install gives it (D503-1117): no timezone and no offset, and permalinks that are off or one of
# the two forms wp_install_maybe_enable_pretty_permalinks tries. A value that can't be read is left alone.
wp_first_install_settings() {
    local zone offset links
    echo -e "${YELLOW}[INFO]${NC} Configuring WordPress options..."
    if zone="$(wp_www wp option get timezone_string 2>/dev/null)" && offset="$(wp_www wp option get gmt_offset 2>/dev/null)" &&
        [[ -z "$zone" && "$offset" =~ ^0?$ ]]; then
        wp_www wp option update timezone_string "UTC" 2>/dev/null || true
    fi
    if links="$(wp_www wp option get permalink_structure 2>/dev/null)"; then
        case "$links" in
            '' | '/%year%/%monthnum%/%day%/%postname%/' | '/index.php/%year%/%monthnum%/%day%/%postname%/')
                wp_www wp rewrite structure '/%postname%/' --hard 2>/dev/null || true
                ;;
        esac
    fi
    wp_www wp rewrite flush --hard 2>/dev/null || true

    # Ensure debug output is never displayed on the frontend
    wp_www wp config set WP_DEBUG_DISPLAY false --raw 2>/dev/null || true
    echo -e "${GREEN}[INFO]${NC} WP_DEBUG_DISPLAY set to false."
}

# A site with no record whose options table is there may be one that 5.0.2's start cut between wp core install and
# its password step, with an admin nobody can sign in as (D503-895; install-record.sh's wp_admin_check). The
# gate runs this function right before it records such a site as installed (GATE_BEFORE_RECORD, D503-920). When
# nobody has used the admin pages and the admin's password isn't the deployment's, it becomes the deployment's, without
# any code of the site (wp_admin_set_password), and the site gets the first install's settings that 5.0.2 applied after
# the password. When the database's answers leave it open, the start stops, and support decides. When there was no answer
# (a read that failed five times), the start ends, and the next one asks again (D503-1116).
# Status 0: the gate records the site; 1: the start ends, and the next one tries again; 3: the start stopped.
wp_before_record() {
    local rc=0
    wp_admin_check || rc=$?
    case "$rc" in
        0) ;;
        1)
            if ! wp_admin_set_password; then
                echo -e "${RED}[ERROR]${NC} WordPress's admin has a random password that nobody was given, and it couldn't be changed to the deployment's. WordPress wasn't started; the next start tries again." >&2
                return 1
            fi
            echo "[clouve-start] A first install cut off before 5.0.3 left WordPress's admin with a random password, and the admin had never signed in. The admin's password is now the deployment's (WORDPRESS_ADMIN_PASSWORD)."
            if [ -f "$WP_DIR/wp-load.php" ]; then
                (cd "$WP_DIR" && wp_first_install_settings)
            fi
            ;;
        2)
            _gate_stop_log "$(wp_admin_unproven_reason)" "$(_gate_stop_since)" \
                "$(wp_version_of "$WP_DIR/wp-includes/version.php")" "$WP_IMAGE_VERSION" ""
            return 3
            ;;
        3)
            echo "[clouve-start] This start couldn't check whether WordPress's first install was cut off before 5.0.3: $WP_ADMIN_WHY. So it ends here, and the next one asks again. Nothing was changed." >&2
            return 1
            ;;
        *)
            echo "[clouve-start] ERROR: the check of WordPress's admin password ended with status $rc, so the start ends here and the next one runs it again. Nothing was changed." >&2
            return 1
            ;;
    esac
    return 0
}
GATE_BEFORE_RECORD=wp_before_record
gate_status=0
gate_decide || gate_status=$?
stopped
case "$gate_status" in
    0) ;;
    # shellcheck disable=SC2119  # no command to start: sshd is up already
    3) gate_wait ;;
    *) exit 1 ;;
esac
case "$GATE_DECISION" in
    install | redo)
        # The first install sets the admin's password from WORDPRESS_ADMIN_PASSWORD, and there is no default: with
        # none, the start stops as below (D503-665), and its note is all it writes. The check reads an unexported copy.
        declare +x WORDPRESS_ADMIN_PASSWORD="$wp_admin_password"
        if ! gate_password_check WORDPRESS_ADMIN_PASSWORD "" "$WP_IMAGE_VERSION"; then
            unset WORDPRESS_ADMIN_PASSWORD
            # shellcheck disable=SC2119  # no command to start: sshd is up already
            gate_wait
        fi
        unset WORDPRESS_ADMIN_PASSWORD
        # And a login WordPress can store (D503-1119): with none, wp core install says it worked and makes no user, and
        # every start after it would do the install again.
        wp_stored_login > /dev/null
        rc=$?
        if [ "$rc" -eq 1 ]; then
            _gate_stop_log "WordPress can't make a login of WORDPRESS_ADMIN_USER, so WordPress isn't installed. A login has 1 to 60 characters: letters without accents, digits, spaces and _ . @ -. Nothing was changed. Clouve support sets another admin login in the deployment's settings and starts the container again." \
                "$(_gate_stop_since)" "" "$WP_IMAGE_VERSION" "$(gate_time last-good)"
            # shellcheck disable=SC2119  # no command to start: sshd is up already
            gate_wait
        elif [ "$rc" -ne 0 ]; then
            echo "[clouve-start] ERROR: PHP couldn't check the admin's login, so the start ends here and the next one tries again. Nothing was changed." >&2
            exit 1
        fi
        ;;
    stop)
        # The site isn't installed, but the volume holds one: no install. The STOPPED line, the note, the stand-in's
        # stopped page and the wait; sshd is up already (step 2), and Apache never starts.
        if [ -n "${WP_OTHER_PREFIXES:-}" ]; then
            _gate_stop_log "$(wp_other_prefix_reason)" "$(_gate_stop_since)" \
                "$(wp_version_of "$WP_DIR/wp-includes/version.php")" "$WP_IMAGE_VERSION" "$(gate_time last-good)"
        else
            gate_stop "$(wp_version_of "$WP_DIR/wp-includes/version.php")" "$WP_IMAGE_VERSION"
        fi
        # shellcheck disable=SC2119  # no command to start: sshd is up already
        gate_wait
        ;;
esac
if [ "$GATE_DECISION" = install ] || [ "$GATE_DECISION" = redo ]; then
    standin_start setup
    # The set-up's limit (D503-381; install-gate.sh's gate_limit_start): past it the start stops with its own STOPPED
    # line, the note and the stopped page, instead of showing the set-up page for good. 1800 s is above the slowest first
    # install measured (the image's README), and CLOUVE_INSTALL_LIMIT_SECONDS can set another. The stop starts sshd again
    # from PID 1's copy of the password (its first start is killed with the rest of the set-up).
    gate_limit_start 1800 "$WP_IMAGE_VERSION" "$INSTALLER/start-clouve-ops-sshd.sh" --from-pid1
fi
if [ "$GATE_DECISION" = install ]; then
    gate_set installing || exit 1
elif [ "$GATE_DECISION" = redo ]; then
    wp_redo_cut_install || exit 1
fi
gate_clear_note || exit 1
stopped

# ============================================================================
# STEP 5: WordPress's files, as www-data
# ============================================================================
# A new disk's top folder is root's: root gives it to www-data with the official image's owner and mode (www-data,
# 1777) and touches nothing in it (Nextcloud's nc_claim_new_volume does the same): the record's folder stays root's.
# The folder is the volume's mount point, which www-data can't swap for a link. Everything else under the docroot is
# www-data's to make: the official image's own step (docker-ensure-installed.sh, docker-entrypoint.sh's first part)
# copies WordPress's files in when they are missing and writes wp-config.php when it is missing, as www-data, so a link
# that a site's code put there leads only to a file www-data could write anyway (release 5.0.3, the design's 14.1). It
# writes no setting's value into wp-config.php, which reads them from the environment at every request, and it needs no
# password: the only setting it gets is WORDPRESS_DB_HOST, which tells it to write wp-config.php. It comes after the
# install gate, so a start that stops there writes nothing.
if [ ! -L "$WP_DIR" ] && [ -d "$WP_DIR" ] && [ "$(stat -c %u -- "$WP_DIR" 2> /dev/null)" = 0 ]; then
    if ! chown -h www-data:www-data -- "$WP_DIR" || ! chmod 1777 -- "$WP_DIR"; then
        echo -e "${RED}[ERROR]${NC} $WP_DIR is root's, as on a new disk, and could not be given to www-data" >&2
        exit 1
    fi
    echo -e "${GREEN}[INFO]${NC} $WP_DIR was root's, as on a new disk, so it is now www-data's (1777, as in the image)"
fi
echo -e "${YELLOW}[INFO]${NC} Setting up WordPress's files and wp-config.php as www-data..."
(
    for _wp_name in "${WP_WWW_NAMES[@]}"; do
        [ "$_wp_name" = WORDPRESS_DB_HOST ] || unset "$_wp_name"
    done
    cd "$WP_DIR" && wp_www /usr/local/bin/docker-ensure-installed.sh true
)
rc=$?
if [ "$rc" -ne 0 ]; then
    echo -e "${RED}[ERROR]${NC} WordPress's files or wp-config.php could not be set up as www-data (exit $rc)" >&2
    exit 1
fi
echo -e "${GREEN}[SUCCESS]${NC} WordPress's files are in place"
stopped

if [ ! -f "$WP_DIR/wp-load.php" ]; then
    echo -e "${RED}[ERROR]${NC} WordPress files not found in $WP_DIR"
    exit 1
fi

# fix_uploads_permissions: right before Apache starts, gives wp-content/uploads and everything in it to www-data, with
# mode 755. When uploads is a link or not a folder, it is left as it is, with a warning. www-data makes it when it is
# missing; then, from inside it, root runs chown -hR and www-data chmod -R, so a link swapped in can lead chmod only to
# www-data's own files. Root opens "." itself first, the folder it is in: www-data can't change a folder it can't enter
# (600 or 000) from inside it, and 5.0.2, which did all this as root, put such a folder right. It is Gibbon's
# clear_uploads_cache pattern, with root-paths.sh's in_folder.
fix_uploads_permissions() {
    local content="$WP_DIR/wp-content" uploads="$WP_DIR/wp-content/uploads"
    echo -e "${YELLOW}[INFO]${NC} Setting up uploads directory permissions..."
    if [[ -L "$uploads" || ( -e "$uploads" && ! -d "$uploads" ) ]]; then
        echo -e "${RED}[WARNING]${NC} $uploads is a link or not a folder, so it is left as it is"
        return 0
    fi
    if ! in_folder "$content" wp_www mkdir -p uploads || ! in_folder "$uploads" _fix_uploads_here; then
        echo -e "${RED}[WARNING]${NC} $uploads could not be made or given to www-data, so it is left as it is"
        return 0
    fi
    echo -e "${GREEN}[SUCCESS]${NC} Uploads directory is ready."
}
_fix_uploads_here() {
    chown -hR www-data:www-data . && chmod 755 . && wp_www chmod -R 755 .
}

# start_apache: the set-up's limit ends, the stand-in lets go of port 80, and the start becomes Apache, tini's child.
start_apache() {
    fix_uploads_permissions
    stopped
    echo -e "${GREEN}[SUCCESS]${NC} WordPress is ready to use!"
    echo -e "${GREEN}[INFO]${NC} Access WordPress at: ${WORDPRESS_SITE_URL}"
    echo -e "${GREEN}[INFO]${NC} Starting Apache..."
    gate_limit_end
    standin_stop
    # The last look for a stop request, after everything that can take a while. From here on the server takes its own signals.
    stopped
    exec apache2-foreground
}

# Every wp-cli call below runs as www-data (wp_www), from the docroot.
cd "$WP_DIR" || exit 1

# ============================================================================
# STEP 6: an installed site: its address, if it has changed
# ============================================================================
# The install gate found WordPress installed: no start installs it again, whatever happens below.
if [ "$GATE_DECISION" = installed ]; then
    unset wp_admin_password
    if [ -n "$WORDPRESS_SITE_URL" ]; then
        echo -e "${YELLOW}[INFO]${NC} Checking if WordPress site URL needs to be updated..."

        # Get current siteurl from database
        CURRENT_SITEURL=$(wp_www wp option get siteurl 2>/dev/null || echo "")
        CURRENT_HOME=$(wp_www wp option get home 2>/dev/null || echo "")

        # Check if URL has changed
        if [ "$CURRENT_SITEURL" != "$WORDPRESS_SITE_URL" ] || [ "$CURRENT_HOME" != "$WORDPRESS_SITE_URL" ]; then
            echo -e "${YELLOW}[INFO]${NC} WordPress URL has changed:"
            echo -e "${YELLOW}[INFO]${NC}   Current siteurl: $CURRENT_SITEURL"
            echo -e "${YELLOW}[INFO]${NC}   Current home: $CURRENT_HOME"
            echo -e "${YELLOW}[INFO]${NC}   New URL: $WORDPRESS_SITE_URL"
            echo -e "${YELLOW}[INFO]${NC} Updating WordPress URLs in database..."

            # Update siteurl and home options
            if wp_www wp option update siteurl "$WORDPRESS_SITE_URL" 2>&1; then
                echo -e "${GREEN}[SUCCESS]${NC} Updated 'siteurl' to $WORDPRESS_SITE_URL"
            else
                echo -e "${RED}[WARNING]${NC} Failed to update 'siteurl'"
            fi

            if wp_www wp option update home "$WORDPRESS_SITE_URL" 2>&1; then
                echo -e "${GREEN}[SUCCESS]${NC} Updated 'home' to $WORDPRESS_SITE_URL"
            else
                echo -e "${RED}[WARNING]${NC} Failed to update 'home'"
            fi

            # Flush rewrite rules to ensure permalinks work with new URL
            wp_www wp rewrite flush --hard 2>/dev/null || true

            echo -e "${GREEN}[SUCCESS]${NC} WordPress URL update completed!"
        else
            echo -e "${GREEN}[INFO]${NC} WordPress URL is already up to date: $WORDPRESS_SITE_URL"
        fi
    fi

    # Ensure debug output is never displayed on the frontend
    wp_www wp config set WP_DEBUG_DISPLAY false --raw 2>/dev/null || true
    echo -e "${GREEN}[INFO]${NC} WP_DEBUG_DISPLAY set to false."

    start_apache
fi

# ============================================================================
# STEP 7: Install WordPress
# ============================================================================
# Only a first install (install) or its redo reaches this step. A failure ends the start with one line: no
# S/installed, no Apache, and the next start does the install again from the start (the redo).

echo -e "${YELLOW}[INFO]${NC} Starting WordPress automatic installation..."

# wp-cli should already be installed in the Dockerfile
if ! command -v wp &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} wp-cli is not available"
    exit 1
fi

# Run wp-cli core install as www-data.
# The admin's password never goes on a command line, where every process in the container can read it, or into a
# process's environment. The install runs without one, so wp-cli makes a random one, and --quiet keeps wp-cli from
# printing it to the log. Then wp_set_admin_password sets the real one. Apache hasn't started yet, so no one can sign in
# with the random one in between.
echo -e "${YELLOW}[INFO]${NC} Running wp core install..."
wp_www wp core install \
    --url="${WORDPRESS_SITE_URL}" \
    --title="${WORDPRESS_SITE_TITLE}" \
    --admin_user="${WORDPRESS_ADMIN_USER}" \
    --admin_email="${WORDPRESS_ADMIN_EMAIL}" \
    --skip-email \
    --quiet 2>&1
rc=$?
if [ "$rc" -ne 0 ]; then
    echo -e "${RED}[ERROR]${NC} wp core install failed with exit code $rc, so WordPress isn't started; the next start installs it again from the start" >&2
    exit 1
fi
wp_set_admin_password
rc=$?
unset wp_admin_password
if [ "$rc" -ne 0 ]; then
    echo -e "${RED}[ERROR]${NC} the admin's password couldn't be set (wp eval exit code $rc), so WordPress isn't started; the next start installs it again from the start" >&2
    exit 1
fi
echo -e "${GREEN}[SUCCESS]${NC} WordPress installation completed successfully!"
stopped

# ============================================================================
# STEP 8: Configure WordPress options
# ============================================================================

wp_first_install_settings

# The first install's last write is done (RD-KIT6 n1: after these settings, which only a first install applies), and
# no code of the site has run as root or been served yet: from here on the install gate counts WordPress as installed.
gate_set installed || exit 1

# ============================================================================
# STEP 9: Start Apache
# ============================================================================
# The admin is named in the log by WordPress user id only (printed at the install above): their login is made of their
# name, and a log line about a person never holds their name or email address.
start_apache
