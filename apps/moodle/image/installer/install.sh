#!/bin/bash
# install.sh [ready]: installs Moodle on a new site (entrypoint.sh runs it, once the install gate has decided a first
# install or its redo). Without an argument Moodle's own installer, install.php, does all of it. With ready, install.php
# writes config.php, the database comes from the image's ready-made copy (ready-db.sh), and ready-site.php makes what is
# the site's own in it. The admin's password and the database's come on stdin. Status 0 only when the install finished.
# A failed one leaves what it made: the entrypoint, or the next start, removes that before it installs again.
set -e

way=""
case "$#:${1:-}" in
  0:) ;;
  1:ready) way=ready ;;
  *)
    echo "install.sh takes nothing or ready; it was given: $*. Nothing was done." >&2
    exit 2
    ;;
esac

# reap_www_data: ends every process that the site's PHP left running (www-data.sh, beside this script).
. "$(dirname -- "${BASH_SOURCE[0]}")/www-data.sh"
# as_site_user: runs a command as www-data with none of the start's passwords (site-user.sh, beside this script).
. "$(dirname -- "${BASH_SOURCE[0]}")/site-user.sh"

# The admin's password (MOODLE_PASSWORD) and the database's come on stdin, one line each: entrypoint.sh writes them
# with printf, and no process but tini, PID 1, holds them in its environment (release 5.0.3, the design's section 1).
# There is no default: the install stops when the admin's is empty.
admin_password="" db_password=""
IFS= read -r admin_password || :
IFS= read -r db_password || :
if [ -z "$admin_password" ]; then
  echo "✗ Error: MOODLE_PASSWORD is not set, and the install needs it" >&2
  exit 1
fi

# Run upgrade script to copy files
"$MOODLE_PACKAGE_INSTALLER"/upgrade.sh < /dev/null

# Run Moodle CLI installation. The database step is timed from this line to the last one of the install, whichever way
# makes the tables, so that the time means the same both ways.
database_step=$SECONDS
echo "Executing Moodle CLI installer at $MOODLE_INSTALL_PATH/admin/cli/install.php ..."

# Set default values if not provided
MOODLE_SITE_NAME="${MOODLE_SITE_NAME:-Moodle Site}"
MOODLE_USERNAME="${MOODLE_USERNAME:-admin}"
MOODLE_EMAIL="${MOODLE_EMAIL:-admin@example.com}"
# The short name typed at the launch, or the site's name where none was (site-names.php).
short_name="$(MOODLE_SITE_NAME="$MOODLE_SITE_NAME" php -n "$MOODLE_PACKAGE_INSTALLER/site-names.php" short < /dev/null)" ||
  short_name="$MOODLE_SITE_NAME"

# install.php runs as www-data, as Apache and cron run Moodle's PHP, through as_site_user (site-user.sh): with none of
# the start's passwords in its environment, CLOUVE_OPS_PASSWORD among them. It loads files that www-data can change:
# config.php when one is there, the plugins' install code, and language files in moodledata; as root it would run
# whatever was put there with root's rights. moodledata's top folder is made www-data's first (a new disk's is root's),
# and upgrade.sh has already given it the code tree. Without root (the tests) it runs as the current user. Afterwards
# every process it left running is ended (tests/moodle-root-paths.test.sh).
if [ "$(id -u)" = 0 ]; then
  chown www-data:www-data "$MOODLEDATA_PATH"
fi

# Run the installation. install.php reads its options from $_SERVER['argv']. The two passwords never go on a command
# line, where every process in the container can read them, or into its environment: this short PHP program reads them
# on its stdin (the admin's line, then the database's), adds --adminpass and --dbpass to that list and then runs
# install.php, its path the first argument, in the same process. The other options go as before.
# run_install_php PASSWORD OPTION...: install.php with the admin's PASSWORD and those options besides the site's own.
# limit goes before php: what may not go on for ever, in the ready way.
limit=()
run_install_php() {
  # shellcheck disable=SC2016  # PHP code, for php
  printf '%s\n%s\n' "$1" "$db_password" | as_site_user ${limit[@]+"${limit[@]}"} php -r '
    $in = explode("\n", (string) stream_get_contents(STDIN));
    $script = $argv[1];
    $argv = array_merge([$script], array_slice($argv, 2), [
        "--dbpass=" . ($in[1] ?? ""),
        "--adminpass=" . ($in[0] ?? ""),
    ]);
    $argc = count($argv);
    $_SERVER["argv"] = $argv;
    $_SERVER["argc"] = $argc;
    require $script;
' -- "$MOODLE_INSTALL_PATH/admin/cli/install.php" \
    --lang=en \
    --wwwroot="${MOODLE_URL:-http://localhost}" \
    --dataroot="$MOODLEDATA_PATH" \
    --dbtype=mysqli \
    --dbhost="$DB_HOST" \
    --dbname="$DB_NAME" \
    --dbuser="$DB_USER" \
    --dbport=3306 \
    --prefix=mdl_ \
    --non-interactive \
    --agree-license \
    "${@:2}"
}

if [ "$way" = ready ]; then
  # Each step has its time (READY_DB_STEP_LIMIT) and ends the install when it fails; the entrypoint then removes what is
  # there and runs this script again without ready.
  # ready_failed STATUS STEP: a line for the step that failed, and the end.
  ready_failed() {
    case "$1" in
      124 | 137) echo "✗ Error: $2 didn't finish within $READY_DB_STEP_LIMIT s" >&2 ;;
      *) echo "✗ Error: $2 ended with status $1" >&2 ;;
    esac
    exit 1
  }
  # shellcheck source-path=SCRIPTDIR source=ready-db.sh
  . "$(dirname -- "${BASH_SOURCE[0]}")/ready-db.sh"
  limit=(timeout -k 10 "$READY_DB_STEP_LIMIT")
  # config.php, by Moodle's own installer, which checks the server and the database's settings as well. It has no use
  # for the admin's password here, so it doesn't get it.
  run_install_php "" --skip-database || ready_failed "$?" "install.php --skip-database"
  reap_www_data "install.php" || exit 1
  # The load, as root, with the database's password in a variable that isn't exported.
  # shellcheck disable=SC2034  # ready-db.sh reads it
  declare +x DB_PASSWORD="$db_password"
  ready_db_load < /dev/null || exit 1
  # The site's own values. The names go as install.php gets them below, defaults and all.
  printf '%s\n' "$admin_password" |
    MOODLE_SITE_NAME="$MOODLE_SITE_NAME" MOODLE_SHORTNAME="$short_name" MOODLE_USERNAME="$MOODLE_USERNAME" MOODLE_EMAIL="$MOODLE_EMAIL" \
      as_site_user "${limit[@]}" php "$MOODLE_PACKAGE_INSTALLER/ready-site.php" "$MOODLE_INSTALL_PATH" "$READY_DB_MARK" ||
    ready_failed "$?" ready-site.php
  reap_www_data "ready-site.php" || exit 1
  ready_db_checked "$MOODLEDATA_PATH" || exit 1
  unset DB_PASSWORD
else
  run_install_php "$admin_password" \
    --fullname="$MOODLE_SITE_NAME" \
    --shortname="$short_name" \
    --summary="Moodle Learning Management System" \
    --adminuser="$MOODLE_USERNAME" \
    --adminemail="$MOODLE_EMAIL"
  reap_www_data "install.php" || exit 1
fi
unset admin_password db_password

# The admin's name typed at the launch (MOODLE_FULLNAME; site-names.php), which install.php has no option for. Only
# here, as the time zone below: no later start changes a name. A name that couldn't be set stops nothing.
if ! as_site_user php "$MOODLE_PACKAGE_INSTALLER/site-names.php" admin "$MOODLE_INSTALL_PATH" < /dev/null; then
  echo "⚠ Warning: the admin's name from the launch form couldn't be set, so it is Moodle's own, Admin User. The admin can change it in Moodle, in their profile"
fi
reap_www_data "site-names.php" || exit 1

# The site's time zone, from the launch form (MOODLE_TIMEZONE; time-zone.php, D504-55), set with Moodle's own cfg.php as
# www-data. Only here: this script runs for a site's first install, so an Upgrade, a restore, a clone or a resume never
# changes the zone that an administrator chose. A zone that couldn't be set stops nothing: the site keeps the one that
# install.php gave it, Moodle's own default (Europe/London, which Moodle takes where PHP has UTC).
zone="$(php -n "$MOODLE_PACKAGE_INSTALLER/time-zone.php" < /dev/null)" || zone=UTC
if as_site_user php "$MOODLE_INSTALL_PATH/admin/cli/cfg.php" --name=timezone --set="$zone" < /dev/null; then
  echo "Moodle's time zone is $zone"
else
  echo "⚠ Warning: Moodle's time zone couldn't be set to $zone, so it is Moodle's own default. An administrator changes it in Moodle, under Site administration, General, Location settings"
fi
reap_www_data "cfg.php" || exit 1

echo "Moodle installation completed successfully!"
database_step=$((SECONDS - database_step))

# Note: SSL proxy configuration is now handled in entrypoint.sh on every startup
# This ensures the setting is applied even if installation times out

# Set proper permissions after installation
# The code tree goes to www-data in the entrypoint, after the install and at every start (site_tree_to_www_data in
# install-record.sh), which leaves the install record's folder root's.
chown -R www-data:www-data "$MOODLEDATA_PATH"
chmod -R 0777 "$MOODLEDATA_PATH"

if [ "$way" = ready ]; then
  echo "[clouve-start] Moodle was installed from the ready-made database. The database step took $database_step s."
else
  echo "[clouve-start] Moodle was installed by its own installer. The database step took $database_step s."
fi
