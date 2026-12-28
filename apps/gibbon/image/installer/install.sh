#!/bin/bash
# install.sh [ready]: installs Gibbon on a new site (entrypoint.sh runs it, once the install gate has decided a first
# install or its redo). With ready, the database comes from the image's ready-made copy (ready-db.sh) and auto.php
# makes only what is the site's own. Without it, Gibbon's own installer makes the database from gibbon.sql. The admin's
# password and the database's come on stdin. Status 0 only when the install finished. A failed one leaves what it made:
# the entrypoint, or the next start, removes that before it installs again.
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

# The database step: from here until auto.php has ended, whichever way makes the tables, so that the last line's time
# means the same both ways.
database_step=$SECONDS
limit=()
if [ "$way" = ready ]; then
  # ready_db_load, as root, with the database's password in a variable that isn't exported (ready-db.sh).
  # shellcheck source-path=SCRIPTDIR source=ready-db.sh
  . "$(dirname -- "${BASH_SOURCE[0]}")/ready-db.sh"
  declare +x DB_PASSWORD="$db_password"
  ready_db_load < /dev/null || exit 1
  # The steps after the load have a time limit too: one that hangs goes to Gibbon's own installer, not to the set-up's
  # limit, which stops the start for a person.
  limit=(timeout -k 10 "$READY_DB_STEP_LIMIT")
fi

echo "Executing auto.php installer at $GIBBON_INSTALL_PATH/installer/auto.php ..."
# As www-data, as Apache and cron run Gibbon's PHP, through as_site_user (site-user.sh): with none of the start's
# passwords in its environment. auto.php reads the database's and the admin's on its stdin. It loads the site's own
# files, config.php among them, and a site installed again (its clouve/installed/ removed) still has the tenant's.
# Run as root, a line of PHP that www-data put in config.php would run as root.
# CLOUVE_READY_DATABASE_LOADED tells auto.php that the tables are there. It is set here both ways, so the container's
# environment can't say it.
(
  cd "$GIBBON_INSTALL_PATH/installer" || exit
  export CLOUVE_READY_DATABASE_LOADED="${way:+yes}"
  as_site_user "${limit[@]}" php auto.php < <(printf '%s\n%s\n' "$db_password" "$admin_password")
)
reap_www_data "auto.php" || exit 1
echo "Executed auto.php Successfully!"
database_step=$((SECONDS - database_step))

# gibbon.sql ships the school years with the statuses they had at release. Set them from the install date (see
# school-year.sh). If that fails, the install ends here, before the record, and the next start installs again
# (D503-938): a site recorded with gibbon.sql's years would keep them, since nothing sets them later.
echo "Setting the school year from the install date ..."
# school-year.sh's mysql calls need the database password: it gets it for its call (MYSQL_PWD inside).
if ! DB_PASSWORD="$db_password" "${limit[@]}" "$GIBBON_PACKAGE_INSTALLER"/school-year.sh < /dev/null; then
  # After a load of the ready-made database the start goes on with Gibbon's own installer, and says so itself.
  next=" The next start installs again."
  [ -z "$way" ] || next=""
  echo "✗ Error: could not set the school years from the install date, so the install ends here.$next" >&2
  exit 1
fi

if [ "$way" = ready ]; then
  echo "[clouve-start] Gibbon was installed from the ready-made database. The database step took $database_step s."
else
  echo "[clouve-start] Gibbon was installed by its own installer. The database step took $database_step s."
fi
