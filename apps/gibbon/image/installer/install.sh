#!/bin/bash
set -e

# reap_www_data: ends every process that auto.php left running (www-data.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=www-data.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/www-data.sh"
# as_site_user: runs a command as www-data with none of the start's passwords (site-user.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=site-user.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/site-user.sh"

# The admin's password (GIBBON_PASSWORD) and the database's come on stdin, one line each: entrypoint.sh writes them
# with printf, and no process but tini, PID 1, holds them in its environment (release 5.0.3, D503-134, the design's
# section 1). There is no default: the install stops when the admin's is empty (the entrypoint's gate stops first).
admin_password="" db_password=""
IFS= read -r admin_password || :
IFS= read -r db_password || :
if [ -z "$admin_password" ]; then
  echo "✗ Error: GIBBON_PASSWORD is not set, and the install needs it" >&2
  exit 1
fi

"$GIBBON_PACKAGE_INSTALLER"/upgrade.sh < /dev/null

echo "Executing auto.php installer at $GIBBON_INSTALL_PATH/installer/auto.php ..."
# As www-data, as Apache and cron run Gibbon's PHP, through as_site_user (site-user.sh): with none of the start's
# passwords in its environment. auto.php reads the database's and the admin's on its stdin. It loads the site's own
# files, config.php among them, and a site installed again (its clouve/installed/ removed) still has the tenant's.
# Run as root, a line of PHP that www-data put in config.php would run as root.
(
  cd "$GIBBON_INSTALL_PATH/installer" || exit
  as_site_user php auto.php < <(printf '%s\n%s\n' "$db_password" "$admin_password")
)
reap_www_data "auto.php" || exit 1
echo "Executed auto.php Successfully!"

# gibbon.sql ships the school years with the statuses they had at release. Set them from the install date (see
# school-year.sh). If that fails, the install ends here, before the record, and the next start installs again
# (D503-938): a site recorded with gibbon.sql's years would keep them, since nothing sets them later.
echo "Setting the school year from the install date ..."
# school-year.sh's mysql calls need the database password: it gets it for its call (MYSQL_PWD inside).
if ! DB_PASSWORD="$db_password" "$GIBBON_PACKAGE_INSTALLER"/school-year.sh < /dev/null; then
  echo "✗ Error: could not set the school years from the install date, so the install ends here. The next start installs again." >&2
  exit 1
fi