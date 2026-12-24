#!/bin/bash
set -e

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

# Wait a bit for database to be fully ready
sleep 5

# Run Moodle CLI installation
echo "Executing Moodle CLI installer at $MOODLE_INSTALL_PATH/admin/cli/install.php ..."

# Set default values if not provided
MOODLE_SITE_NAME="${MOODLE_SITE_NAME:-Moodle Site}"
MOODLE_USERNAME="${MOODLE_USERNAME:-admin}"
MOODLE_EMAIL="${MOODLE_EMAIL:-admin@example.com}"
MOODLE_FULLNAME="${MOODLE_FULLNAME:-Administrator}"
MOODLE_SHORTNAME="${MOODLE_SHORTNAME:-Admin}"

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
# shellcheck disable=SC2016  # PHP code, for php
printf '%s\n%s\n' "$admin_password" "$db_password" | as_site_user php -r '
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
  --fullname="$MOODLE_SITE_NAME" \
  --shortname="$MOODLE_SITE_NAME" \
  --summary="Moodle Learning Management System" \
  --adminuser="$MOODLE_USERNAME" \
  --adminemail="$MOODLE_EMAIL" \
  --non-interactive \
  --agree-license
reap_www_data "install.php" || exit 1
unset admin_password db_password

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

# Note: SSL proxy configuration is now handled in entrypoint.sh on every startup
# This ensures the setting is applied even if installation times out

# Set proper permissions after installation
# The code tree goes to www-data in the entrypoint, after the install and at every start (site_tree_to_www_data in
# install-record.sh), which leaves the install record's folder root's.
chown -R www-data:www-data "$MOODLEDATA_PATH"
chmod -R 0777 "$MOODLEDATA_PATH"

