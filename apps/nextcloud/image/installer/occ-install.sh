#!/bin/bash
# Installs Nextcloud in place of the official entrypoint's install line. The build puts it there
# (patch-official-entrypoint.sh, the third edit): upstream ran `occ maintenance:install` with the admin's and the
# database's passwords on its command line, which every process in the container can read (D503-139).
#
# It runs as root, inside the root entrypoint's first-install step, which holds NEXTCLOUD_ADMIN_PASSWORD and
# MYSQL_PASSWORD in its environment. It writes both to the stdin of occ-install.php, run as www-data through nc_www
# (no password in its environment, none on a command line), which builds occ's arguments inside PHP and runs occ's
# console in the same process. The host, database, user and admin login come from NEXTCLOUD_DB_HOST, NEXTCLOUD_DB_NAME,
# NEXTCLOUD_DB_USER and NEXTCLOUD_ADMIN_USER, the values the root entrypoint gave upstream as MYSQL_*.
#
# Exit status: occ's, or 1 when a password is missing or lib.sh can't be read. The official entrypoint tries again
# after 10 s when it is not 0, up to 10 times.

set -u
installer=/clouve/nextcloud/installer
# shellcheck source=/dev/null
. "$installer/lib.sh" || { printf '[nextcloud] ERROR: cannot read %s\n' "$installer/lib.sh" >&2; exit 1; }

if [ -z "${NEXTCLOUD_ADMIN_PASSWORD-}" ] || [ -z "${MYSQL_PASSWORD-}" ]; then
    printf '[nextcloud] ERROR: the install needs NEXTCLOUD_ADMIN_PASSWORD and the database password, and one is missing\n' >&2
    exit 1
fi
cd /var/www/html || exit 1
printf '%s\n%s\n' "$NEXTCLOUD_ADMIN_PASSWORD" "$MYSQL_PASSWORD" | nc_www php -d display_errors=stderr "$installer/occ-install.php"
