#!/bin/bash
set -e

# The container's signal lines (D503-570): signal_start comes first, before anything that can fork. Only its writer
# then holds the container's stdout, and this script and every process it starts write stderr; a signal line goes out
# with signal_line (installer/clouve-signal.sh).
# shellcheck source=clouve-signal.sh
. /clouve/moodle/installer/clouve-signal.sh
signal_start

# From bash's own clock: date would be started with the passwords, which the environment still holds here (D506-125).
printf -v TIMESTAMP '%(%Y-%m-%d-%H-%M-%S)T' -1
export TIMESTAMP
export MOODLE_PACKAGE_PATH="/clouve/$MOODLE_PATH"
export MOODLE_INSTALL_PATH="/var/www/html"
export MOODLE_PACKAGE_INSTALLER="/clouve/moodle/installer"
export INSTALLED_VERSIONS_PATH="/var/www/html/clouve/installed"
export MOODLEDATA_PATH="/var/moodledata"
export INSTALLED_VERSION_STAMP="$INSTALLED_VERSIONS_PATH/version"

# tini becomes PID 1 and keeps this environment for the container's life (the paths above with it, as Apache held them
# up to 5.0.2): the AI Assistant reads it there. It runs this script again as its child, passes the image's stop signal
# (SIGWINCH, Apache's graceful stop) on to it and then to Apache, and reaps what SSH sessions leave behind (release
# 5.0.3, the design's section 1).
if [ "$$" = 1 ]; then
  # Up to 5.0.2 Apache was PID 1, and its start-up (apache2-foreground) exported Apache's settings from envvars first,
  # so PID 1 held them, and LANG. The AI Assistant's fetch took them from there, so PID 1 gets them here.
  if [ -f "${APACHE_ENVVARS:-/etc/apache2/envvars}" ]; then
    # shellcheck source=/dev/null  # the base image's file
    . "${APACHE_ENVVARS:-/etc/apache2/envvars}"
  fi
  exec /usr/bin/tini -- "$0" "$@"
fi

# A stop request. Bash runs a trap only between two commands, so every wait below is a command in the background and
# a `wait`, which a signal ends at once. A step in the foreground (the install, the upgrade, a CLI run) runs to its end
# first. The start then ends with status 0, before Apache starts.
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
# left in the environment: no process started from here on holds one. A step that needs the admin's password reads it
# on its stdin (install.sh); the database passwords go to the steps that need them, for their call only (the database
# step of update-config.sh, upgrade.sh and the Education Kit's). Apache doesn't need the database password: config.php
# holds it (tests/admin-password.test.sh).
unset moodle_password ops_password db_password gibbon_db_password
moodle_password=${MOODLE_PASSWORD-}
ops_password=${CLOUVE_OPS_PASSWORD-}
db_password=${DB_PASSWORD-}
gibbon_db_password=${GIBBON_DB_PASSWORD-}
unset MOODLE_PASSWORD CLOUVE_OPS_PASSWORD DB_PASSWORD GIBBON_DB_PASSWORD

# install-record.sh's queries (the install gate's test of the site's database, and a redo's removal of the cut
# install's tables) run `MYSQL_PWD="$DB_PASSWORD" mysql` in this shell: DB_PASSWORD is a shell variable from here on,
# never exported, so mysql alone gets the password, for its call. A first start without the admin's password stops at
# the install gate (gate_password_check below), before anything is written.
declare +x DB_PASSWORD="$db_password"
# moodle_sshd_start: the clouve-ops sshd's start with the password on its stdin (for gate_wait's stop case).
moodle_sshd_start() {
  "$MOODLE_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh < <(printf '%s\n' "$ops_password")
}

# stamp_folders, stamp_read and safe_write: clouve/installed/ is on the volume, which www-data can change, and this
# script runs as root (tests/moodle-version-stamp.test.sh).
. "$MOODLE_PACKAGE_INSTALLER/stamp.sh"
# The install gate: whether this start installs Moodle, from root's record in .clouve-state/ (installer/install-gate.sh,
# the same file as the Gibbon, ownCloud and Odoo images'), and Moodle's own test and redo (installer/install-record.sh;
# tests/moodle-cut-install.test.sh).
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$MOODLE_PACKAGE_INSTALLER/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$MOODLE_PACKAGE_INSTALLER/install-record.sh"
# The ready-made database that a first install loads instead of having Moodle's installer make it (installer/ready-db.sh;
# release 5.0.6, tests/moodle-ready-db.test.sh).
# shellcheck source-path=SCRIPTDIR source=ready-db.sh
. "$MOODLE_PACKAGE_INSTALLER/ready-db.sh"
# reap_www_data: after each step that runs the site's PHP as www-data, and before root touches files again, every
# process that PHP left running is ended; when it can't make sure, the start stops there (`|| exit 1`;
# installer/www-data.sh, tests/moodle-root-paths.test.sh).
. "$MOODLE_PACKAGE_INSTALLER/www-data.sh"
# The stand-in (/clouve/standin/standin.sh, the same files in every image that has one; tests/standin.test.sh): a
# static page on port 80 while the site is stopped at the install gate (gate_wait starts it) or a first install or
# its redo runs. It stops before Apache takes the port.
# shellcheck source-path=SCRIPTDIR source=../standin/standin.sh
. /clouve/standin/standin.sh
STANDIN_APP=moodle
STANDIN_TITLE=Moodle
STANDIN_PORT=80
STANDIN_PATHS=""
# The stopped page says to ask the AI Assistant only where there is one: the platform gives the container
# CLOUVE_OPS_PASSWORD only then, and the start keeps it in ops_password by now (D503-1351).
STANDIN_ASSISTANT=no
if [ -n "${ops_password:-}" ]; then STANDIN_ASSISTANT=yes; fi

# Read the integer Moodle code version ($version in version.php) from a code tree.
# Moodle 5.1+ may nest the codebase under public/, so check there first.
# The site's copy is www-data's: dd reads at most 1 MiB, doesn't follow a link at version.php (nofollow; a link there
# gives nothing) and doesn't wait on a pipe (nonblock, and -f skips one), and only the digits of $version come out.
moodle_code_version() {
  local root="$1" vf
  for vf in "$root/public/version.php" "$root/version.php"; do
    if [[ -f "$vf" ]]; then
      dd if="$vf" iflag=nofollow,nonblock bs=1M count=1 status=none 2>/dev/null |
        sed -nE 's/^[[:space:]]*\$version[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p' | head -1
      return 0
    fi
  done
}

# Exact Moodle version baked into THIS image — the authoritative upgrade trigger.
IMAGE_VERSION="$(moodle_code_version "$MOODLE_PACKAGE_PATH")"

echo "TIMESTAMP=$TIMESTAMP"
echo "MOODLE_VERSION=$MOODLE_RELEASE (build $IMAGE_VERSION)"

# Set Apache log level if specified
if [[ $MOODLE_LOG_LEVEL ]]; then
  echo "Setting apache log level to [$MOODLE_LOG_LEVEL]"
  sed -i "s/LogLevel warn/LogLevel $MOODLE_LOG_LEVEL/g" /etc/apache2/apache2.conf
fi

# Wait for database to be ready. Each try is bounded (5 s to connect, 10 s in all), so a database that takes the
# connection and never answers can't hold the start, and a stop request ends the wait at once.
echo "Waiting for mysql server $DB_HOST ..."
until in_bg timeout 10 mysqladmin --connect-timeout=5 ping -h"$DB_HOST" --skip-ssl --silent; do
  stopped
  pause 1
  stopped
  echo "--> still waiting for mysql server $DB_HOST ..."
done
stopped
echo "MySQL server $DB_HOST is up!"

# Whether this start installs Moodle (design-kit 14.2 and 15.5; D503-212). The decision only reads: on an installed
# site it writes S/installed when it is missing and S/last-good, and nothing else. For a first install the password
# check comes next, then S/installing, then every write of the install path. A first install that was cut off
# (S/installing without S/installed) runs again after what it made is removed; a site that holds something but isn't
# installed, or whose record says installed while Moodle's own test finds no finished install, is never installed: the
# start stops and waits. Anything but a folder of root's with mode 700 at S's name is moved aside and never read.
GATE_APP=moodle
GATE_TITLE=Moodle
GATE_TOP="$MOODLE_INSTALL_PATH"
GATE_VOLUMES=("$MOODLE_INSTALL_PATH" "$MOODLEDATA_PATH")
# What a stop names as gone, and whether support can put it back: install-record.sh's gate_app_installed sets both
# for every site it finds not installed, and repair.sh puts back what it calls repairable. These are only defaults, so
# the ending is the restore, the cautious one.
GATE_GONE="config.php or the finished install in the site's database is gone"
GATE_REPAIR=no
# Moodle names no check to run before the record (GATE_BEFORE_RECORD), so status 3 doesn't come today; the case keeps
# the library's contract, as Odoo's and Gibbon's do (D503-939).
gate_status=0
gate_decide || gate_status=$?
case "$gate_status" in
  0) ;;
  3) gate_wait moodle_sshd_start ;;
  *) exit 1 ;;
esac
case "$GATE_DECISION" in
  install | redo)
    # The first install sets the admin's password from MOODLE_PASSWORD, and there is no default: with none, the start
    # stops as below (D503-665), with its own STOPPED line and the note, and writes nothing on the site. The check reads
    # a copy of the value this script holds (the variable itself is unset above): a shell variable, never exported, and
    # a check that passes runs no other program. The copy goes right after the check, before anything else runs.
    declare +x MOODLE_PASSWORD="$moodle_password"
    if ! gate_password_check MOODLE_PASSWORD "" "$IMAGE_VERSION"; then
      unset MOODLE_PASSWORD
      gate_wait moodle_sshd_start
    fi
    unset MOODLE_PASSWORD
    ;;
  stop)
    # Moodle isn't installed again, and nothing on the site is changed. The stand-in's stopped page answers on port 80,
    # so the health check passes and the container keeps running; sshd starts, so support and the AI Assistant can
    # reach it, and the start waits with no Apache and no cron. A restart decides the same way.
    gate_stop "$(stamp_read "$INSTALLED_VERSION_STAMP")" "$IMAGE_VERSION"
    gate_wait moodle_sshd_start
    ;;
esac
if [[ "$GATE_DECISION" == install || "$GATE_DECISION" == redo ]]; then
  standin_start setup
  # The set-up's limit (D503-381; install-gate.sh's gate_limit_start): past it the start stops with its own STOPPED line
  # and waits, instead of showing the set-up page for good. The limit, 45 minutes, is well above the slowest first
  # install measured (Moodle's README, "The set-up's limit", says which).
  # Its stop runs in a new shell without this script's copy of the clouve-ops password, so the sshd starter reads
  # it from PID 1 (tini) there.
  gate_limit_start 2700 "$IMAGE_VERSION" "$MOODLE_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh --from-pid1
fi
if [[ "$GATE_DECISION" == install ]]; then
  gate_set installing || exit 1
elif [[ "$GATE_DECISION" == redo ]]; then
  redo_cut_install || exit 1
fi
gate_clear_note || exit 1

# A link at clouve/ or clouve/installed/ would send every read and write below wherever it points. It is removed
# without being followed; an installed site gets both folders back, empty, and its stamp from its code. It comes after
# the decision, which writes nothing on the site but its record.
stamp_folders "$MOODLE_INSTALL_PATH"

# An installed site whose clouve/installed/ is gone is never installed again: the folder is made again, empty, and the
# stamp is recorded from the site's code below, as for a linked folder (tests/moodle-root-paths.test.sh).
if [[ "$GATE_DECISION" == installed && ! -d "$INSTALLED_VERSIONS_PATH" ]]; then
  echo "⚠ Warning: $INSTALLED_VERSIONS_PATH is missing but the site has a config.php, so the folder is made again and the site is not installed again"
  if ! { in_folder "$MOODLE_INSTALL_PATH" mkdir -p -- clouve &&
      in_folder "$MOODLE_INSTALL_PATH/clouve" mkdir -p -- installed; } 2>/dev/null; then
    echo "✗ Error: can't make $INSTALLED_VERSIONS_PATH" >&2
    exit 1
  fi
fi

if [[ "$GATE_DECISION" == install || "$GATE_DECISION" == redo ]]; then
  echo "##################################################################"
  echo "INITIALIZING Moodle $MOODLE_RELEASE"

  echo "Creating $INSTALLED_VERSIONS_PATH directory ..."
  mkdir -p "$INSTALLED_VERSIONS_PATH"

  # The admin's password and the database's on install.sh's stdin, one line each. The installer runs the site's PHP as
  # www-data, so each run is followed by its reap.
  # A site's first try takes its database from the image's ready-made copy when that fits (ready_db_usable, which says
  # why when it doesn't). If that install fails, what it left goes as a cut install's does (redo_cut_install: the
  # tables, then the files), and Moodle's own installer runs in this same start. When it can't all be removed, the
  # start ends as a redo's does, and nothing is installed over it. S/installing stays the whole time, so a start that
  # dies on the way is a redo at the next one, which never uses the copy.
  install_way=own
  if ready_db_usable; then
    install_way=ready
    "$MOODLE_PACKAGE_INSTALLER"/install.sh ready < <(printf '%s\n%s\n' "$moodle_password" "$db_password") || install_way=failed
    reap_www_data "the install" || exit 1
  fi
  if [[ "$install_way" == failed ]]; then
    stopped
    echo "[clouve-start] Moodle couldn't be installed from the ready-made database, so what that left is removed and Moodle's own installer runs."
    redo_cut_install after-ready || exit 1
    # The redo empties the site's folder: clouve/installed/ is made again, as above.
    stamp_folders "$MOODLE_INSTALL_PATH"
    mkdir -p "$INSTALLED_VERSIONS_PATH"
  fi
  if [[ "$install_way" != ready ]]; then
    "$MOODLE_PACKAGE_INSTALLER"/install.sh < <(printf '%s\n%s\n' "$moodle_password" "$db_password")
    reap_www_data "the install" || exit 1
  fi
  # install.php ran as www-data: a link it left at clouve/ or clouve/installed/ is removed, as above, before the stamp
  # is written there.
  stamp_folders "$MOODLE_INSTALL_PATH"

  echo "Marking installed version $MOODLE_RELEASE ($IMAGE_VERSION) ..."
  safe_write "$INSTALLED_VERSION_STAMP" "$IMAGE_VERSION"
  safe_write "$INSTALLED_VERSIONS_PATH/$MOODLE_RELEASE" "$TIMESTAMP"
  # The install's last write: from here on no start installs this site again.
  gate_set installed || exit 1

  echo "##################################################################"
fi

# ============================================================================
# MOODLE INTEGRATION SQL FROM ENVIRONMENT VARIABLES
# ============================================================================
# Execute SQL from MOODLE_INTEGRATION_SQL_* environment variables
# This allows bundles to inject SQL without mounting scripts (marketplace compatible)
# Supports multi-part SQL via MOODLE_INTEGRATION_SQL_1, MOODLE_INTEGRATION_SQL_2, etc.
#
# Runs on every startup until it has succeeded once (marker-gated below) — not
# only on fresh install — so a seed that missed its window (e.g. Gibbon still
# installing when this pod first booted) retries on the next restart instead of
# being lost forever.

# MySQL string-literal escaping for values substituted into the integration SQL.
sql_escape() {
  local v="$1" bs="\\" q="'"
  v="${v//"$bs"/"$bs$bs"}"
  v="${v//"$q"/"$bs$q"}"
  printf '%s' "$v"
}

# Check if any integration SQL parts are defined
if [[ -n "$MOODLE_INTEGRATION_SQL_1" ]]; then
  echo "##################################################################"
  echo "MOODLE INTEGRATION SQL FROM ENVIRONMENT VARIABLES"
  echo "##################################################################"

  # Check if integration is enabled
  if [[ "$ENABLE_GIBBON_INTEGRATION" != "true" ]]; then
    echo "ℹ ENABLE_GIBBON_INTEGRATION is not set to 'true', skipping integration setup"
  else
    # Check if integration was already completed
    if [[ -f "$INSTALLED_VERSIONS_PATH/.gibbon-integration-setup" ]]; then
      echo "ℹ Gibbon integration already configured (marker file exists), skipping"
    else
      # Verify required environment variables
      if [[ -z "$GIBBON_DB_HOST" ]] || [[ -z "$GIBBON_DB_NAME" ]] || [[ -z "$GIBBON_DB_USER" ]] || [[ -z "$gibbon_db_password" ]]; then
        echo "✗ Error: Missing required Gibbon database environment variables"
        echo "  Required: GIBBON_DB_HOST, GIBBON_DB_NAME, GIBBON_DB_USER, GIBBON_DB_PASSWORD"
        echo "  Continuing with startup..."
      else
        # How many minutes the two waits below have together. A start that installed Moodle gives them 10, behind the
        # set-up page: as long as a launch waits, so a Gibbon that never comes fails the launch instead of leaving a kit
        # without its link. A start of an installed site gives them 2, so Moodle doesn't stay down because Gibbon is.
        # They go by the clock, because a try can take its 10 seconds: when Gibbon's name is gone, 60 tries took longer
        # than the 10 minutes after which Kubernetes starts a container that doesn't answer again, so Moodle never came
        # up (tests/moodle-gibbon-wait.test.sh).
        gibbon_wait_minutes=2
        if [[ "$GATE_DECISION" == install || "$GATE_DECISION" == redo ]]; then
          gibbon_wait_minutes=10
        fi
        gibbon_wait_until=$((SECONDS + gibbon_wait_minutes * 60))
        # gibbon_try_again TRIES: whether one more try may start after TRIES of them. The first always may.
        gibbon_try_again() { [ "$1" -eq 0 ] || [ "$SECONDS" -lt "$gibbon_wait_until" ]; }
        # gibbon_tried TRIES: the end of a wait's log line.
        gibbon_tried() { echo "(attempt $1, up to $gibbon_wait_minutes minutes in all)"; }

        echo "Waiting for Gibbon database to be ready..."

        # Wait for Gibbon database to be accessible
        attempt=0
        gibbon_db_ready=false
        while gibbon_try_again "$attempt"; do
          # KILL: mysqladmin takes no notice of TERM while it tries.
          if in_bg timeout -s KILL 10 mysqladmin --connect-timeout=5 ping -h"$GIBBON_DB_HOST" --skip-ssl --silent 2>/dev/null; then
            echo "✓ Gibbon database is ready"
            gibbon_db_ready=true
            break
          fi
          stopped
          attempt=$((attempt + 1))
          echo "  Waiting for Gibbon database... $(gibbon_tried "$attempt")"
          pause 2
          stopped
        done
        stopped

        if [[ "$gibbon_db_ready" != "true" ]]; then
          echo "✗ Error: Gibbon database did not become ready in time"
          gibbon_late=true
          echo "  Continuing with startup..."
        else
          # Wait for Gibbon integration views to be created
          echo "Waiting for Gibbon integration views to be created..."
          view_attempt=0
          views_ready=false

          while gibbon_try_again "$view_attempt"; do
            if MYSQL_PWD="$gibbon_db_password" in_bg timeout 10 mysql --connect-timeout=5 --skip-ssl -h "$GIBBON_DB_HOST" \
               -u "$GIBBON_DB_USER" "$GIBBON_DB_NAME" -e "SELECT 1 FROM moodleUser LIMIT 1;" 2>/dev/null >/dev/null; then
              echo "✓ Gibbon integration views are ready"
              views_ready=true
              break
            fi
            stopped
            view_attempt=$((view_attempt + 1))
            echo "  Waiting for Gibbon integration views... $(gibbon_tried "$view_attempt")"
            pause 2
            stopped
          done

          if [[ "$views_ready" != "true" ]]; then
            echo "✗ Error: Gibbon integration views not found"
            gibbon_late=true
            echo "  Make sure the Gibbon container has ENABLE_MOODLE_INTEGRATION=true"
            echo "  Continuing with startup..."
          else
            echo "Configuring Moodle External Database plugins..."

            # Concatenate all SQL parts in order, in a variable that isn't exported and never in a file: it holds
            # Gibbon's database password, and a start that the set-up's limit or a stop cuts off would leave a file
            # behind (D506-50).
            echo "Collecting SQL parts..."
            integration_sql=""

            part_num=1
            while true; do
              var_name="MOODLE_INTEGRATION_SQL_${part_num}"
              var_value="${!var_name}"

              if [[ -z "$var_value" ]]; then
                break
              fi

              echo "  Found part $part_num"

              # The bundle manifest ships ${GIBBON_DB_*} placeholders in the
              # SQL so the connection settings resolve per deployment (on
              # Kubernetes the host is ticket-prefixed and the password is a
              # generated secret). Expand exactly these variables — no other
              # $ in the SQL is touched.
              # Gibbon's database password is no longer in the environment: its copy is.
              for gibbon_var in GIBBON_DB_HOST GIBBON_DB_NAME GIBBON_DB_USER GIBBON_DB_PASSWORD; do
                placeholder='${'"$gibbon_var"'}'
                if [[ "$gibbon_var" == GIBBON_DB_PASSWORD ]]; then gibbon_value=$gibbon_db_password; else gibbon_value=${!gibbon_var}; fi
                replacement="$(sql_escape "$gibbon_value")"
                var_value="${var_value//"$placeholder"/"$replacement"}"
              done

              integration_sql+="$var_value"$'\n\n'
              part_num=$((part_num + 1))
            done

            echo "✓ Collected $((part_num - 1)) SQL part(s)"

            # Execute SQL to configure Moodle
            echo "Executing SQL to configure Moodle plugins..."
            if MYSQL_PWD="$db_password" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$DB_NAME" < <(printf '%s' "$integration_sql") 2>&1; then
              echo "✓ Moodle integration configured successfully"

              # Test connection to Gibbon database
              echo "Testing connection to Gibbon database..."
              if MYSQL_PWD="$gibbon_db_password" in_bg timeout 10 mysql --connect-timeout=5 --skip-ssl -h "$GIBBON_DB_HOST" -u "$GIBBON_DB_USER" "$GIBBON_DB_NAME" \
                 -e "SELECT COUNT(*) as user_count FROM moodleUser;" 2>/dev/null; then
                echo "✓ Moodle can successfully connect to Gibbon database"
              else
                echo "⚠ Warning: Connection test to Gibbon database failed"
              fi

              # Mark integration as completed
              safe_write "$INSTALLED_VERSIONS_PATH/.gibbon-integration-setup" "$TIMESTAMP"

              # When the seed ran on a restart (not a fresh install), Moodle's
              # MUC cache may still hold the pre-integration config — purge so
              # the new plugin config takes effect immediately. File ownership
              # is normalized by the moodledata chown further down.
              # purge_caches.php loads config.php and the plugins' code, which
              # www-data can change, so it runs as www-data, as all of the
              # site's PHP does, and without CLOUVE_OPS_PASSWORD, which goes
              # before runuser (tests/moodle-root-paths.test.sh).
              for purge_cli in "$MOODLE_INSTALL_PATH/public/admin/cli/purge_caches.php" "$MOODLE_INSTALL_PATH/admin/cli/purge_caches.php"; do
                if [[ -f "$purge_cli" ]]; then
                  env -u CLOUVE_OPS_PASSWORD runuser -u www-data -- php "$purge_cli" || echo "⚠ Warning: cache purge failed (continuing)"
                  reap_www_data "purge_caches.php" || exit 1
                  # The purge ran the site's code: a link it left at clouve/ or clouve/installed/ is removed, as
                  # above, before root reads or writes there again.
                  stamp_folders "$MOODLE_INSTALL_PATH"
                  break
                fi
              done

              echo "✓ Moodle-to-Gibbon integration setup completed successfully!"
            else
              echo "✗ Error: Failed to configure Moodle integration"
              echo "  Continuing with startup..."
            fi
            unset integration_sql var_value replacement gibbon_value
          fi
        fi
      fi
    fi
  fi

  echo "##################################################################"
fi

# Check if an upgrade is needed by comparing the exact Moodle $version baked into
# this image against the version recorded on the data volume. Keying on the exact
# build (e.g. 2026100500) — not the coarse "5.3" release — means point-build bumps
# are detected, and a pod restart can never silently run newer code than the DB.
# www-data can write the stamp, and -gt below evaluates both sides as arithmetic, where a value such as a[$(cmd)] runs
# cmd. stamp_read takes the stamp only from a regular file of digits; anything else there is ignored, and the log
# names the file but never shows what is in it.
INSTALLED_VERSION="$(stamp_read "$INSTALLED_VERSION_STAMP")"
if [[ -z "$INSTALLED_VERSION" ]] && [[ -e "$INSTALLED_VERSION_STAMP" || -L "$INSTALLED_VERSION_STAMP" ]]; then
  echo "⚠ Warning: $INSTALLED_VERSION_STAMP is not a plain version number, so it is ignored"
fi

# Back-compat: installs created before the version stamp existed are seeded from
# the code currently on the volume so we don't trigger a spurious upgrade.
if [[ -z "$INSTALLED_VERSION" && -f "$MOODLE_INSTALL_PATH/config.php" ]]; then
  INSTALLED_VERSION="$(moodle_code_version "$MOODLE_INSTALL_PATH")"
  [[ -n "$INSTALLED_VERSION" ]] && safe_write "$INSTALLED_VERSION_STAMP" "$INSTALLED_VERSION"
fi
INSTALLED_VERSION="${INSTALLED_VERSION:-0}"

# Both sides must be plain digits before -gt sees them, at most 18 so that its 64-bit arithmetic can't wrap (the
# reseed above reads the volume's version.php); 10# reads them as decimal.
if [[ -d "$MOODLE_PACKAGE_PATH" && "$IMAGE_VERSION" =~ ^[0-9]{1,18}$ && "$INSTALLED_VERSION" =~ ^[0-9]{1,18}$ ]] \
    && [[ "10#$IMAGE_VERSION" -gt "10#$INSTALLED_VERSION" ]]; then
  echo "##################################################################"
  echo "UPGRADING Moodle $INSTALLED_VERSION -> $IMAGE_VERSION ($MOODLE_RELEASE)"

  # Status 3: upgrade.sh changed nothing, because the site can't move to this Moodle as it is (it said why). The site
  # keeps running the code on its volume, no new version is recorded, and the next start checks again.
  upgrade_status=0
  # upgrade.sh reads the database password for its own queries (site_sql); the admin's it never needs.
  DB_PASSWORD="$db_password" "$MOODLE_PACKAGE_INSTALLER"/upgrade.sh || upgrade_status=$?
  reap_www_data "the upgrade" || exit 1
  # The upgrade ran the site's code: a link it left at clouve/ or clouve/installed/ is removed, as above, before the
  # stamp is written there.
  stamp_folders "$MOODLE_INSTALL_PATH"
  if (( upgrade_status == 3 )); then
    echo "NOT UPGRADED: Moodle stays at $INSTALLED_VERSION, on the code already on the volume (see above)."
  elif (( upgrade_status != 0 )); then
    exit "$upgrade_status"
  else
    echo "Marking installed version $MOODLE_RELEASE ($IMAGE_VERSION) ..."
    safe_write "$INSTALLED_VERSION_STAMP" "$IMAGE_VERSION"
    safe_write "$INSTALLED_VERSIONS_PATH/$MOODLE_RELEASE" "$TIMESTAMP"
  fi

  echo "##################################################################"
fi

# The image's PHP libraries reach a site already on this Moodle version (tests/vendor-refresh.test.sh).
"$MOODLE_PACKAGE_INSTALLER"/refresh-vendor.sh moodle "$MOODLE_PACKAGE_PATH" "$MOODLE_INSTALL_PATH" "$INSTALLED_VERSIONS_PATH"

# Ensure proper permissions
echo "Setting permissions for Moodle files ..."
# chown -R www-data and chmod -R 755, except the install record's folder, which stays root's.
site_tree_to_www_data

echo "Setting permissions for moodledata ..."
chown -R www-data:www-data "$MOODLEDATA_PATH"
chmod -R 0777 "$MOODLEDATA_PATH"

# ============================================================================
# UPDATE MOODLE CONFIGURATION ON EVERY STARTUP
# ============================================================================
# This updates config.php with current environment variable values for:
# - Database credentials (DB_HOST, DB_NAME, DB_USER, DB_PASSWORD)
# - Moodle URL (MOODLE_URL -> $CFG->wwwroot)
# - SSL proxy configuration (based on MOODLE_URL protocol)
# This runs on every container startup, after installation/upgrade.

# Run the update-config.sh script to update database credentials and wwwroot. It writes the database password into
# config.php, so a rotated one reaches the site, and checks it with mysql (MYSQL_PWD).
DB_PASSWORD="$db_password" "$MOODLE_PACKAGE_INSTALLER"/update-config.sh

# A first install cut before 5.0.3 after it set rolesactive and before its default settings is found installed by the
# gate: those settings are applied now (install-record.sh's finish_install_settings, D503-277).
if [[ "$GATE_DECISION" == installed ]]; then
  finish_install_settings || exit 1
fi

# The Education Kit: Moodle's own copy of Gibbon's database password (the sign-in through Gibbon and the enrolment
# sync) follows the deployment's, so a rotated password reaches it here too (release 4.5.6). It does nothing outside
# the kit. The password goes there on stdin: in the script's environment, every program it starts would get it
# (D506-127).
"$MOODLE_PACKAGE_INSTALLER"/gibbon-integration-password.sh < <(printf '%s\n' "$gibbon_db_password")
reap_www_data "gibbon-integration-password.php" || exit 1

# ============================================================================
# CONFIGURE SSL PROXY ON EVERY STARTUP
# ============================================================================
# This ensures $CFG->sslproxy = true; is always present in config.php
# even if the initial installation timed out before this setting was added.
# config.php is read and changed through update-config.sh, which never follows a link there and changes it by renaming
# a new file over it: a link or anything but a regular file there is left as it is, with a warning, and the start goes
# on (tests/moodle-root-paths.test.sh).

echo "Checking SSL proxy configuration..."

# Check if config.php exists (meaning Moodle has been installed)
if [ -e "$MOODLE_INSTALL_PATH/config.php" ] || [ -L "$MOODLE_INSTALL_PATH/config.php" ]; then
  # Automatically detect if SSL proxy mode should be enabled based on MOODLE_URL protocol
  # If MOODLE_URL starts with https://, enable SSL proxy mode
  if [[ "${MOODLE_URL:-http://localhost}" =~ ^https:// ]]; then
    echo "SSL proxy mode should be ENABLED (detected HTTPS in MOODLE_URL: ${MOODLE_URL})"

    # Check if $CFG->sslproxy is already present in config.php
    sslproxy_rc=0
    config_text="$("$MOODLE_PACKAGE_INSTALLER"/update-config.sh --read "$MOODLE_INSTALL_PATH/config.php")" || sslproxy_rc=$?
    if (( sslproxy_rc == 2 )); then
      echo "  No SSL proxy configuration was added."
    elif (( sslproxy_rc != 0 )); then
      exit "$sslproxy_rc"
    elif grep -q "^\$CFG->sslproxy" <<< "$config_text"; then
      echo "✓ SSL proxy configuration already present in config.php"
    else
      echo "Adding SSL proxy configuration to config.php..."
      # Add $CFG->sslproxy = true; before the require_once line
      "$MOODLE_PACKAGE_INSTALLER"/update-config.sh --edit "$MOODLE_INSTALL_PATH/config.php" \
        sed "/require_once.*lib\/setup.php/i \$CFG->sslproxy = true;\n" || sslproxy_rc=$?
      if (( sslproxy_rc == 0 )); then
        echo "✓ SSL proxy configuration added to config.php"
      elif (( sslproxy_rc == 2 )); then
        echo "  No SSL proxy configuration was added."
      else
        exit "$sslproxy_rc"
      fi
    fi
  else
    echo "SSL proxy mode DISABLED (detected HTTP in MOODLE_URL: ${MOODLE_URL:-http://localhost})"
    echo "Running in direct HTTP mode (suitable for local development)"
  fi
else
  echo "ℹ config.php not found - Moodle not yet installed, skipping SSL proxy configuration"
fi

echo "DONE!"

# ============================================================================
# CLOUVE-OPS SSHD: shell channel for the magneto-agent container's Claude Code agent
# ============================================================================
# In the background, with CLOUVE_OPS_PASSWORD (the same value on all three services) on its stdin: it applies the
# password to the clouve-ops user with chpasswd, then becomes sshd -D. It ends with the container. Apache, which this
# script becomes, never holds the password: mod_php's getenv() reads Apache's environment, so any PHP code could read
# it, and it signs in as clouve-ops, who has passwordless sudo. The AI Assistant reads it from PID 1, tini
# (tests/app-ops-password.test.sh).
"$MOODLE_PACKAGE_INSTALLER"/start-clouve-ops-sshd.sh < <(printf '%s\n' "$ops_password") &

# ============================================================================
# A MOODLE THAT GAVE UP ON GIBBON
# ============================================================================
# It serves without its link, and gibbon-late.sh restarts it once when Gibbon answers. In a subshell that ends at once, so
# tini becomes its parent and not Apache, which this script becomes.
if [[ "${gibbon_late:-}" == true ]]; then
  ("$MOODLE_PACKAGE_INSTALLER"/gibbon-late.sh < <(printf '%s\n' "$gibbon_db_password") &)
fi
unset ops_password moodle_password db_password gibbon_db_password

# ============================================================================
# CONFIGURE AND START CRON DAEMON FOR SCHEDULED TASKS
# ============================================================================
# Generate crontab dynamically based on MOODLE_CRON_INTERVAL environment variable
# Default: */5 * * * * (every 5 minutes)
# The cron job will be configured in /etc/cron.d/moodle-cron
# Logs are written to /var/log/moodle-cron.log

echo "Configuring Moodle cron job..."

# Set default cron interval if not provided
MOODLE_CRON_INTERVAL="${MOODLE_CRON_INTERVAL:-*/5 * * * *}"

echo "  Cron schedule: $MOODLE_CRON_INTERVAL"

# Validate cron interval format (basic validation)
# A valid cron expression should have 5 fields (minute hour day month weekday)
FIELD_COUNT=$(echo "$MOODLE_CRON_INTERVAL" | awk '{print NF}')
if [ "$FIELD_COUNT" -ne 5 ]; then
  echo "⚠ Warning: MOODLE_CRON_INTERVAL appears to have invalid format (expected 5 fields, got $FIELD_COUNT)"
  echo "  Using default: */5 * * * *"
  MOODLE_CRON_INTERVAL="*/5 * * * *"
fi

# Generate crontab file dynamically
cat > /etc/cron.d/moodle-cron << EOF
# Moodle Cron Job Configuration
# Runs Moodle's scheduled tasks based on MOODLE_CRON_INTERVAL
# Schedule: $MOODLE_CRON_INTERVAL

$MOODLE_CRON_INTERVAL root /clouve/moodle/installer/moodle-cron.sh

# Empty line required at end of crontab file
EOF

# Set proper permissions for crontab file
chmod 0644 /etc/cron.d/moodle-cron

# Create log file if it doesn't exist
touch /var/log/moodle-cron.log
chown www-data:www-data /var/log/moodle-cron.log

echo "✓ Crontab file generated successfully"

# Start cron daemon
echo "Starting cron daemon for Moodle scheduled tasks..."
service cron start

if service cron status > /dev/null 2>&1; then
  echo "✓ Cron daemon started successfully"
  echo "  Moodle cron schedule: $MOODLE_CRON_INTERVAL"
  echo "  Check logs at: /var/log/moodle-cron.log"
else
  echo "⚠ Warning: Cron daemon may not have started properly"
fi

gate_limit_end
standin_stop
# The last look for a stop request, after everything that can take a while. From here on the server takes its own signals.
stopped
exec "$@"

