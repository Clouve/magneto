#!/bin/bash
set -e

# The start's fixed paths. PID 1 has held them since Apache was PID 1 (up to 5.0.2), and the AI Assistant's fetch reads
# them there. TIMESTAMP comes from bash's own clock (printf), so nothing forks before signal_start below.
printf -v TIMESTAMP '%(%Y-%m-%d-%H-%M-%S)T' -1
export TIMESTAMP
export GIBBON_PACKAGE_PATH="/clouve/$GIBBON_PATH"
export GIBBON_INSTALL_PATH="/var/www/html"
export GIBBON_PACKAGE_INSTALLER="/clouve/gibbon/installer"
export INSTALLED_VERSIONS_PATH="/var/www/html/clouve/installed"

# tini becomes PID 1 and keeps this environment for the container's life, the passwords included: the AI Assistant reads
# it there (root only). It runs this script again as its child, passes the image's stop signal (SIGWINCH, Apache's
# graceful stop) on to it and then to Apache, and reaps what SSH sessions leave behind (release 5.0.3, D503-134, the
# design's section 1; tests/admin-password.test.sh).
if [ "$$" = 1 ]; then
  # Up to 5.0.2 Apache was PID 1, and its start-up (apache2-foreground) exported Apache's settings from envvars first,
  # so PID 1 held them, and LANG. The AI Assistant's fetch took them from there, so PID 1 gets them here.
  if [ -f "${APACHE_ENVVARS:-/etc/apache2/envvars}" ]; then
    # shellcheck source=/dev/null  # the base image's file
    . "${APACHE_ENVVARS:-/etc/apache2/envvars}"
  fi
  exec /usr/bin/tini -- "$0" "$@"
fi

# The container's signal lines (D503-570): signal_start comes first in tini's child, before anything that can fork.
# Only its writer then holds the container's stdout (tini, PID 1, keeps a copy and writes nothing), and this script and
# every process it starts write stderr; a signal line goes out with signal_line (installer/clouve-signal.sh).
# shellcheck source=clouve-signal.sh
. /clouve/gibbon/installer/clouve-signal.sh
signal_start

# A stop request. Bash runs a trap only between two commands, so every wait below is a command in the background and
# a `wait`, which a signal ends at once. A step in the foreground (the install, the upgrade, update-config.sh) runs to
# its end first. The start then ends with status 0, before Apache starts.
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

# The passwords. Each one this start needs is copied into a shell variable that is never exported, and then none is
# left in the environment: no process started from here on holds one. install.sh reads the admin's password and the
# database's on its stdin; the database password goes to the steps that need it for their call only (update-config.sh,
# and the Education Kit's views below); the clouve-ops sshd reads its password on stdin. Apache doesn't need the
# database password: config.php holds it (tests/admin-password.test.sh).
unset gibbon_password ops_password db_password
gibbon_password=${GIBBON_PASSWORD-}
ops_password=${CLOUVE_OPS_PASSWORD-}
db_password=${DB_PASSWORD-}
unset GIBBON_PASSWORD CLOUVE_OPS_PASSWORD DB_PASSWORD
# The time zone typed at the launch, as Gibbon writes it, for each step below that reads it (auto.php, school-year.sh,
# install-record.sh). Only a first install uses it, so a site that has its config.php gets no line about it: an
# Upgrade can bring the field with nothing filled in.
GIBBON_TIMEZONE="$([ ! -s "$GIBBON_INSTALL_PATH/config.php" ] || exec 2> /dev/null; php -n "$GIBBON_PACKAGE_INSTALLER/time-zone.php" < /dev/null)" || GIBBON_TIMEZONE=America/Los_Angeles
export GIBBON_TIMEZONE
# install-record.sh's queries (the install gate's test of the site's database, a redo's removal of the cut install's
# tables, the finish of a 5.0.2 install cut inside auto.php) and the Education Kit's views run `MYSQL_PWD="$DB_PASSWORD"
# mysql` in this shell: DB_PASSWORD is a shell variable from here on, never exported, so mysql alone gets the password,
# for its call.
declare +x DB_PASSWORD="$db_password"
# gibbon_sshd_start: the clouve-ops sshd's start with its password on stdin (for gate_wait's stops).
gibbon_sshd_start() {
  "$GIBBON_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh < <(printf '%s\n' "$ops_password")
}

# Root's reads and writes on the site's volume, which belongs to www-data: in_folder, plain_file, safe_write,
# remove_entry and make_folder never follow a link there (tests/gibbon-root-paths.test.sh).
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. "$GIBBON_PACKAGE_INSTALLER/root-paths.sh"
# reap_www_data: after each step that runs something as www-data, and before root touches files again, every process
# of www-data's still running is ended (installer/www-data.sh, the Moodle image's functions). Each call is a statement
# of its own, `reap_www_data STEP || exit 1`: a reap that can't make sure none is left stops the start.
# shellcheck source-path=SCRIPTDIR source=www-data.sh
. "$GIBBON_PACKAGE_INSTALLER/www-data.sh"
# as_site_user: runs a command as www-data with none of the start's passwords (site-user.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=site-user.sh
. "$GIBBON_PACKAGE_INSTALLER/site-user.sh"
# The install gate: whether this start installs Gibbon, from root's record in .clouve-state/ (installer/install-gate.sh,
# the same file as the Moodle, ownCloud and Odoo images'), and Gibbon's own test and redo (installer/install-record.sh;
# tests/gibbon-cut-install.test.sh).
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$GIBBON_PACKAGE_INSTALLER/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$GIBBON_PACKAGE_INSTALLER/install-record.sh"
# The names typed at the launch, for auto.php and for the finish of a cut install, before either can run.
gibbon_storable_names
# The ready-made database that a first install loads instead of running gibbon.sql (installer/ready-db.sh; release 5.0.6,
# tests/gibbon-ready-db.test.sh).
# shellcheck source-path=SCRIPTDIR source=ready-db.sh
. "$GIBBON_PACKAGE_INSTALLER/ready-db.sh"
# The stand-in (/clouve/standin/standin.sh, the same files in every image that has one; tests/standin.test.sh): a
# static page on port 80 while the site is stopped at the install gate (gate_wait starts it) or a first install or
# its redo runs. It stops before Apache takes the port.
# shellcheck source-path=SCRIPTDIR source=../standin/standin.sh
. /clouve/standin/standin.sh
STANDIN_APP=gibbon
STANDIN_TITLE=Gibbon
STANDIN_PORT=80
STANDIN_PATHS=/index.php
# The stopped page says to ask the AI Assistant only where there is one: the platform gives the container
# CLOUVE_OPS_PASSWORD only then, and the start keeps it in ops_password by now (D503-1351).
STANDIN_ASSISTANT=no
if [ -n "${ops_password:-}" ]; then STANDIN_ASSISTANT=yes; fi

# state_folders: clouve/ and clouve/installed/ hold the install markers and the PHP libraries' record, so they must be
# real folders, or the markers would be read and written wherever a link points. A link at either, or anything else
# that isn't a folder, is removed without being followed, with a warning that names it. A site that is installed (it
# has config.php) gets both folders back, empty: its start then copies this version's code again and records it, as
# after an upgrade, instead of installing Gibbon over the site. Whether a site installs is the gate's to decide.
state_folders() {
  local dir
  for dir in "$GIBBON_INSTALL_PATH/clouve" "$INSTALLED_VERSIONS_PATH"; do
    if [[ -L "$dir" || ( -e "$dir" && ! -d "$dir" ) ]]; then
      echo "⚠ Warning: $dir is a link or not a folder, so it is removed without being followed"
      if ! remove_entry "$dir"; then
        echo "✗ Error: can't remove $dir" >&2
        exit 1
      fi
      if [[ -e "$GIBBON_INSTALL_PATH/config.php" || -L "$GIBBON_INSTALL_PATH/config.php" ]] &&
          ! { make_folder "$GIBBON_INSTALL_PATH/clouve" && make_folder "$INSTALLED_VERSIONS_PATH"; }; then
        echo "✗ Error: can't make $INSTALLED_VERSIONS_PATH" >&2
        exit 1
      fi
    fi
  done
}

# clear_uploads_cache: empties uploads/cache (Twig's compiled templates) as rm -rf uploads/cache/* did, and gives it to
# www-data with mode 755, without following a link: uploads/ holds the school's files, so when it isn't a real folder
# the cache is left alone, with a warning; a link or a file at uploads/cache is removed, not followed, and the folder
# made again. The rest runs from inside the folder: rm on plain names, chown -hR, and chmod -R as www-data once
# everything there is www-data's, so a link swapped in can only lead chmod to www-data's own files. Root opens "."
# itself first, the folder it is in: www-data can't change a folder it can't enter from inside it, and the start ended.
clear_uploads_cache() {
  local uploads="$GIBBON_INSTALL_PATH/uploads" cache="$GIBBON_INSTALL_PATH/uploads/cache"
  if ! in_folder "$uploads" true; then
    echo "⚠ Warning: $uploads is a link or not a folder, so its cache was not cleared"
    return 0
  fi
  if [[ -L "$cache" || ( -e "$cache" && ! -d "$cache" ) ]]; then
    echo "⚠ Warning: $cache is a link or not a folder, so it is removed without being followed"
    if ! remove_entry "$cache"; then
      echo "✗ Error: can't remove $cache" >&2
      exit 1
    fi
  fi
  if ! { make_folder "$cache" && in_folder "$cache" _clear_uploads_cache_here; }; then
    echo "✗ Error: can't clear $cache" >&2
    exit 1
  fi
}
_clear_uploads_cache_here() {
  rm -rf -- ./* && chown -hR www-data:www-data . && chmod 755 . && as_site_user chmod -R 755 .
}

# marker_present FILE: FILE is a regular file and not a link. Something else there (a link, a folder) doesn't count,
# and a warning names it.
marker_present() {
  plain_file "$1" && return 0
  if [[ -e "$1" || -L "$1" ]]; then
    echo "⚠ Warning: $1 is a link or not a regular file, so it is ignored"
  fi
  return 1
}

echo "TIMESTAMP=$TIMESTAMP"
echo "GIBBON_VERSION=$GIBBON_VERSION"

# Apache never serves Gibbon's web installer (installer/install-record.sh, no_web_installer).
no_web_installer

if [[ $GIBBON_LOG_LEVEL ]]; then
  echo "Setting apache log level to [$GIBBON_LOG_LEVEL]"
  sed -i "s/LogLevel warn/LogLevel $GIBBON_LOG_LEVEL/g" /etc/apache2/apache2.conf
fi

# Each try is bounded (5 s to connect, 10 s in all), so a database that takes the connection and never answers can't
# hold the start, and a stop request ends the wait at once.
echo "Waiting for mysql server $DB_HOST ..."
until in_bg timeout 10 mysqladmin --connect-timeout=5 ping -h"$DB_HOST" --skip-ssl --silent; do
  stopped
  pause 1
  stopped
  echo "--> still waiting for mysql server $DB_HOST ..."
done
stopped
echo "Mysql server $DB_HOST DB is up!"

# Whether this start installs Gibbon (design-kit 14.2 and 15.5; D503-218). The decision only reads: on an installed site
# it writes S/installed when it is missing and S/last-good, and nothing else. For a first install the password check
# comes next, then S/installing, then every write of the install path. A first install that was cut off (S/installing
# without S/installed) runs again after what it made is removed; a site that holds something but isn't installed, or
# whose record says installed while Gibbon's own test finds no finished install, is never installed: the start stops
# and waits. Anything but a folder of root's with mode 700 at S's name is moved aside and never read.
GATE_APP=gibbon
GATE_TITLE=Gibbon
GATE_TOP="$GIBBON_INSTALL_PATH"
GATE_VOLUMES=("$GIBBON_INSTALL_PATH")
# What a stop names as gone, and whether support can put it back: install-record.sh's gate_app_installed sets both
# for every site it finds not installed, and repair.sh puts back what it calls repairable. These are only defaults, so
# the ending is the restore, the cautious one.
GATE_GONE="config.php or the finished install in the site's database is gone"
GATE_REPAIR=no
# A site the gate is about to record (no record says it installed it, or that it is installing) may come from a first
# install before 5.0.3 cut inside auto.php, after the admin and before the staff row and the settings (D503-275).
# gate_decide finishes it first: it runs gibbon_finish_cut_install (install-record.sh; GATE_BEFORE_RECORD) after its
# check of the record's folder and its own read of the database, right before it writes the record, and records the
# site only when that returns 0 (D503-920). A start that can't tell or can't finish it ends with one ERROR line and no
# record, and the next start tries again.
# Status 3 would be a check that stopped the start, which waits as at the gate's other stops; Gibbon's finish never
# stops today, and the case keeps the library's contract for a check that does (D503-939).
GATE_BEFORE_RECORD=gibbon_finish_cut_install
gate_status=0
gate_decide || gate_status=$?
case "$gate_status" in
  0) ;;
  3) gate_wait gibbon_sshd_start ;;
  *) exit 1 ;;
esac
case "$GATE_DECISION" in
  install | redo)
    # The first install sets the admin's password from GIBBON_PASSWORD, and there is no default: with none, the start
    # stops as below (D503-665), with its own STOPPED line and the note, and writes nothing on the site. The check
    # reads the variable by name, so it gets a copy that is never exported, for this call only.
    declare +x GIBBON_PASSWORD="$gibbon_password"
    if ! gate_password_check GIBBON_PASSWORD "" "$GIBBON_VERSION"; then
      unset GIBBON_PASSWORD
      gate_wait gibbon_sshd_start
    fi
    unset GIBBON_PASSWORD
    ;;
  stop)
    # Gibbon isn't installed again, and nothing on the site is changed. The stand-in's stopped page answers on port 80,
    # so the health check passes and the container keeps running; sshd starts, so support and the AI Assistant can
    # reach it, and the start waits with no Apache and no cron. A restart decides the same way.
    gate_stop "" "$GIBBON_VERSION"
    gate_wait gibbon_sshd_start
    ;;
esac
if [[ "$GATE_DECISION" == install || "$GATE_DECISION" == redo ]]; then
  standin_start setup
  # The set-up's limit (D503-381; install-gate.sh's gate_limit_start): past it the start stops with its own STOPPED line
  # and waits, instead of showing the set-up page for good. The limit, 30 minutes, is well above the slowest first
  # install measured (Moodle's README, "The set-up's limit", says which). The limit's stop runs in a new shell, which
  # has neither this start's copy of the clouve-ops password nor its stdin, so its sshd reads the password from PID 1's
  # environment (--from-pid1), where tini keeps it (root only).
  gate_limit_start 1800 "$GIBBON_VERSION" "$GIBBON_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh --from-pid1
fi
if [[ "$GATE_DECISION" == install ]]; then
  gate_set installing || exit 1
elif [[ "$GATE_DECISION" == redo ]]; then
  redo_cut_install || exit 1
fi
gate_clear_note || exit 1

state_folders
# What a start cut off between making a new file and renaming it left (safe_write's and update-config.sh's).
clear_temp_files "$INSTALLED_VERSIONS_PATH" "$GIBBON_VERSION" .moodle-integration-setup
clear_temp_files "$GIBBON_INSTALL_PATH" config.php

# An installed site whose clouve/installed/ is gone is never installed again: the folders are made again, empty, and
# the upgrade below copies this version's code and records it.
if [[ "$GATE_DECISION" == installed && ! -d "$INSTALLED_VERSIONS_PATH" ]]; then
  echo "⚠ Warning: $INSTALLED_VERSIONS_PATH is missing on an installed site, so the folder is made again and the site is not installed again"
  if ! { make_folder "$GIBBON_INSTALL_PATH/clouve" && make_folder "$INSTALLED_VERSIONS_PATH"; }; then
    echo "✗ Error: can't make $INSTALLED_VERSIONS_PATH" >&2
    exit 1
  fi
fi

if [[ "$GATE_DECISION" == install || "$GATE_DECISION" == redo ]]; then
  echo "##################################################################"
  echo "INITIALIZING Gibbon $GIBBON_VERSION"

  # The admin's password and the database's on install.sh's stdin, one line each. The installer runs the site's PHP as
  # www-data: nothing of it may still run while root goes on, so each run is followed by its reap, and a folder it may
  # have swapped for a link is put right again after.
  # A site's first try takes its database from the image's ready-made copy when that fits (ready_db_usable, which says
  # why when it doesn't). If that install fails, what it left goes as a cut install's does (redo_cut_install: the
  # tables, then the files), and Gibbon's own installer runs in this same start. When it can't all be removed, the
  # start ends as a redo's does, and nothing is installed over it. S/installing stays the whole time, so a start that
  # dies on the way is a redo at the next one, which never uses the copy.
  install_way=own
  if ready_db_usable; then
    install_way=ready
    "$GIBBON_PACKAGE_INSTALLER"/install.sh ready < <(printf '%s\n%s\n' "$gibbon_password" "$db_password") || install_way=failed
    reap_www_data "the installer" || exit 1
  fi
  if [[ "$install_way" == failed ]]; then
    stopped
    echo "[clouve-start] Gibbon couldn't be installed from the ready-made database, so what that left is removed and Gibbon's own installer runs."
    redo_cut_install after-ready || exit 1
    state_folders
  fi
  if [[ "$install_way" != ready ]]; then
    "$GIBBON_PACKAGE_INSTALLER"/install.sh < <(printf '%s\n%s\n' "$gibbon_password" "$db_password")
    reap_www_data "the installer" || exit 1
  fi
  state_folders

  # The version marker comes after the install, never before: it no longer decides anything, but a marker of an install
  # that never finished told every 5.0.2 start that the site was installed.
  echo "Creating $INSTALLED_VERSIONS_PATH directory ..."
  if ! { make_folder "$GIBBON_INSTALL_PATH/clouve" && make_folder "$INSTALLED_VERSIONS_PATH"; }; then
    echo "✗ Error: can't make $INSTALLED_VERSIONS_PATH" >&2
    exit 1
  fi
  echo "Marking installed version $GIBBON_VERSION ..."
  safe_write "$INSTALLED_VERSIONS_PATH/$GIBBON_VERSION" "$TIMESTAMP"
  # The install's last write: from here on no start installs this site again.
  gate_set installed || exit 1

  echo "##################################################################"
fi

# ============================================================================
# GIBBON INTEGRATION SQL FROM ENVIRONMENT VARIABLES
# ============================================================================
# Execute SQL from GIBBON_INTEGRATION_SQL_* environment variables
# This allows bundles to inject SQL without mounting scripts (marketplace compatible)
# Supports multi-part SQL via GIBBON_INTEGRATION_SQL_1, GIBBON_INTEGRATION_SQL_2, etc.
# Every start that gets here runs it while its marker is missing, as Moodle's half does (D503-921): a site recorded
# without the views (a first install cut before them, one before 5.0.3 cut inside or after auto.php) gets them, and SQL
# that fails is tried again at the next start. The SQL is CREATE OR REPLACE VIEW, so a second run is safe.

# Check if any integration SQL parts are defined
if [[ -n "$GIBBON_INTEGRATION_SQL_1" ]]; then
  echo "##################################################################"
  echo "GIBBON INTEGRATION SQL FROM ENVIRONMENT VARIABLES"
  echo "##################################################################"

  # Check if integration is enabled
  if [[ "$ENABLE_MOODLE_INTEGRATION" != "true" ]]; then
    echo "ℹ ENABLE_MOODLE_INTEGRATION is not set to 'true', skipping integration setup"
  else
    # Check if integration was already completed
    if marker_present "$INSTALLED_VERSIONS_PATH/.moodle-integration-setup"; then
      echo "ℹ Moodle integration already configured (marker file exists), skipping"
    else
      echo "Creating Moodle integration views..."

      # Concatenate all SQL parts in order, in a new file of root's that only root can read, with a name no one
      # can know before.
      echo "Collecting SQL parts..."
      integration_sql="$(mktemp)"

      part_num=1
      while true; do
        var_name="GIBBON_INTEGRATION_SQL_${part_num}"
        var_value="${!var_name}"

        if [[ -z "$var_value" ]]; then
          break
        fi

        echo "  Found part $part_num"
        echo "$var_value" >> "$integration_sql"
        echo "" >> "$integration_sql"  # Add newline between parts
        part_num=$((part_num + 1))
      done

      echo "✓ Collected $((part_num - 1)) SQL part(s)"

      # Execute SQL to create views
      echo "Executing SQL to create integration views..."
      if MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" < "$integration_sql" 2>&1; then
        echo "✓ Integration views created successfully"

        # Verify views were created
        echo "Verifying integration views..."

        if MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" -e "SELECT COUNT(*) as user_count FROM moodleUser;" 2>/dev/null; then
          echo "✓ moodleUser view is accessible"
        else
          echo "⚠ Warning: moodleUser view verification failed"
        fi

        if MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" -e "SELECT COUNT(*) as course_count FROM moodleCourse;" 2>/dev/null; then
          echo "✓ moodleCourse view is accessible"
        else
          echo "⚠ Warning: moodleCourse view verification failed"
        fi

        if MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" -e "SELECT COUNT(*) as enrollment_count FROM moodleEnrolment;" 2>/dev/null; then
          echo "✓ moodleEnrolment view is accessible"
        else
          echo "⚠ Warning: moodleEnrolment view verification failed"
        fi

        # Mark integration as completed
        safe_write "$INSTALLED_VERSIONS_PATH/.moodle-integration-setup" "$TIMESTAMP"

        echo "✓ Gibbon-to-Moodle integration setup completed successfully!"
      else
        echo "✗ Error: Failed to create integration views"
        rm -f "$integration_sql"
        echo "  Continuing with startup. The next start tries again."
      fi

      # Cleanup
      rm -f "$integration_sql"
    fi
  fi

  echo "##################################################################"
fi

if ! marker_present "$INSTALLED_VERSIONS_PATH/$GIBBON_VERSION" && [[ -d "$GIBBON_PACKAGE_PATH" ]]; then
  echo "##################################################################"
  echo "UPGRADING Gibbon to $GIBBON_VERSION"

  "$GIBBON_PACKAGE_INSTALLER"/upgrade.sh
  reap_www_data "the upgrade's copy" || exit 1
  state_folders

  echo "Marking installed version $GIBBON_VERSION ..."
  safe_write "$INSTALLED_VERSIONS_PATH/$GIBBON_VERSION" "$TIMESTAMP"

  echo "##################################################################"
fi

# The image's PHP libraries reach a site already on this Gibbon version (tests/vendor-refresh.test.sh).
"$GIBBON_PACKAGE_INSTALLER"/refresh-vendor.sh gibbon "$GIBBON_PACKAGE_PATH" "$GIBBON_INSTALL_PATH" "$INSTALLED_VERSIONS_PATH"

# Some lines of Gibbon's own that its scheduled tasks need, where the site's file is still Gibbon's
# (tests/gibbon-tasks.test.sh).
"$GIBBON_PACKAGE_INSTALLER"/gibbon-repairs.sh "$GIBBON_PACKAGE_PATH" "$GIBBON_INSTALL_PATH" /clouve/gibbon/repairs.sums

echo "Clearing uploads cache ..."
clear_uploads_cache
reap_www_data "the cache cleanup" || exit 1

# ============================================================================
# UPDATE CONFIGURATION ON EVERY STARTUP
# ============================================================================
# This ensures config.php and database settings stay synchronized with
# environment variables even if they change after initial installation.
# This runs on every container startup, after installation/upgrade.

echo ""
echo "##################################################################"
echo "UPDATING CONFIGURATION FROM ENVIRONMENT VARIABLES"
echo "##################################################################"

# update-config.sh gets the database password for its call (config.php holds it; the steps it runs as config.php's
# owner get none), and no other password. It can run chmod as config.php's owner (www-data), so what that left is
# ended too.
DB_PASSWORD="$db_password" "$GIBBON_PACKAGE_INSTALLER"/update-config.sh
reap_www_data "update-config.sh" || exit 1

echo "##################################################################"
echo ""

echo "DONE!"

# ============================================================================
# CLOUVE-OPS SSHD: shell channel for the Magneto Agent container's Claude Code agent
# ============================================================================
# Backgrounded, with the per-pod password (CLOUVE_OPS_PASSWORD, the same value on all three services) on its stdin: it
# applies it to the clouve-ops user through chpasswd's stdin, then execs sshd -D inside its own background tree, with
# no password in its environment. It ends with the container, when Apache (tini's child) ends.
"$GIBBON_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh < <(printf '%s\n' "$ops_password") &

# Nothing after this needs a password. Apache, which this script becomes, never had one in its environment: mod_php's
# getenv() reads Apache's environment, so any PHP code could read it, and CLOUVE_OPS_PASSWORD signs in as clouve-ops,
# who has passwordless sudo. tini keeps them for the AI Assistant (tests/app-ops-password.test.sh,
# tests/admin-password.test.sh).
unset ops_password gibbon_password db_password DB_PASSWORD

# ============================================================================
# CONFIGURE AND START CRON DAEMON FOR SCHEDULED TASKS
# ============================================================================
# Cron starts the runner every minute, and gibbon-cron.sh has each task's hour. Until 5.0.4 GIBBON_CRON_INTERVAL set this
# line. A site can still have one in its settings, and 5.0.3's listings of the way back carry a date that never comes, so
# it isn't used: with it, no task might ever start (D504-74, tests/gibbon-tasks.test.sh).
# Logs are written to /var/log/gibbon-cron.log.

echo "Configuring Gibbon cron job..."

if [ "${GIBBON_CRON_INTERVAL:-* * * * *}" != "* * * * *" ]; then
  echo "  This site's settings have GIBBON_CRON_INTERVAL. It no longer does anything: each scheduled task has its own hour, in the time zone set in Gibbon."
fi

cat > /etc/cron.d/gibbon-cron << 'EOF'
# Gibbon's scheduled tasks: gibbon-cron.sh starts what is due
* * * * * root /clouve/gibbon/installer/gibbon-cron.sh

# Empty line required at end of crontab file
EOF

chmod 0644 /etc/cron.d/gibbon-cron

# The runner's notes of the last start: with them gone, its first tick knows that the container has just started, and
# writes to nobody whose hour has passed.
rm -f /run/gibbon-cron.*

touch /var/log/gibbon-cron.log
chown www-data:www-data /var/log/gibbon-cron.log

echo "✓ Crontab file generated successfully"

echo "Starting cron daemon for Gibbon scheduled tasks..."
service cron start

if service cron status > /dev/null 2>&1; then
  echo "✓ Cron daemon started successfully"
  echo "  Check logs at: /var/log/gibbon-cron.log"
else
  echo "⚠ Warning: Cron daemon may not have started properly"
fi

gate_limit_end
standin_stop
# The last look for a stop request, after everything that can take a while. From here on the server takes its own signals.
stopped
exec "$@"
