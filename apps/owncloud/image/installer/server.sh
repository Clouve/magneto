#!/usr/bin/env bash
# Clouve's copy of ownCloud's /usr/bin/server (owncloud/server:10.16.6), which the wrapper (installer/entrypoint.sh)
# execs at the end of every start, so Apache becomes tini's child and gets the stop signal from it (release 5.0.3,
# D503-134, the design's section 1, step 4). Upstream's ran `exec apachectl -f /etc/apache2/apache2.conf -DFOREGROUND`,
# and apachectl is a shell that runs apache2 as its child without exec, so a signal to apachectl never reached Apache.
# This copy sources /etc/entrypoint.d and the pre-server hooks as upstream's does, then does what apachectl does before
# it runs apache2 with these arguments (/usr/sbin/apache2ctl :46-102 and :147-148; the design's 14.6 m1): Apache's
# settings from /etc/apache2/envvars when the file is there (this base has none: /etc/entrypoint.d/99-apache.sh sets
# them), the open-file limit, and the run and lock folders, and execs apache2. The Dockerfile's checksums stop the build
# when a new base image changes /usr/bin/server or apache2ctl, so this copy is compared with them again. Upstream's
# post-server hooks never ran (they came after its exec), and don't here.
set -eo pipefail
[[ "${DEBUG}" == "true" ]] && set -x

if [[ -z "${OWNCLOUD_ENTRYPOINT_INITIALIZED}" ]]; then
  for FILE in $(find /etc/entrypoint.d -iname "*.sh" | sort); do
    # shellcheck disable=SC1090,SC2086
    source ${FILE}
  done
fi

if [[ -d "${OWNCLOUD_PRE_SERVER_PATH}" ]]; then
  for FILE in $(find "${OWNCLOUD_PRE_SERVER_PATH}" -iname "*.sh" | sort); do
    # shellcheck disable=SC1090,SC2086
    source ${FILE}
  done
fi

# apachectl's own steps for these arguments
APACHE_CONFDIR="${APACHE_CONFDIR:-/etc/apache2}"
APACHE_ENVVARS="${APACHE_ENVVARS:-$APACHE_CONFDIR/envvars}"
if test -f "$APACHE_ENVVARS"; then
  # shellcheck disable=SC1090  # the base image's file, when it has one
  . "$APACHE_ENVVARS"
fi
APACHE_ARGUMENTS=()
if test "$APACHE_CONFDIR" != /etc/apache2; then
  APACHE_ARGUMENTS=(-d "$APACHE_CONFDIR")
fi
ULIMIT_MAX_FILES="${APACHE_ULIMIT_MAX_FILES:-ulimit -n 8192}"
if [[ -n "$ULIMIT_MAX_FILES" && "$(id -u)" -eq 0 ]]; then
  if ! $ULIMIT_MAX_FILES; then
    echo "Setting ulimit failed. See README.Debian for more information." >&2
  fi
fi
[[ -d "${APACHE_RUN_DIR:-/var/run/apache2}" ]] || mkdir -p "${APACHE_RUN_DIR:-/var/run/apache2}"
if [[ ! -d "${APACHE_LOCK_DIR:-/var/lock/apache2}" ]]; then
  lock_tmp="$(mktemp -d "${APACHE_LOCK_DIR:-/var/lock/apache2}.XXXXXXXXXX")"
  chmod 755 "$lock_tmp"
  chown "${APACHE_RUN_USER:-www-data}" "$lock_tmp"
  mv -T "$lock_tmp" "${APACHE_LOCK_DIR:-/var/lock/apache2}" 2> /dev/null || rmdir "$lock_tmp"
fi

echo "Starting apache daemon..."
exec "${APACHE_HTTPD:-/usr/sbin/apache2}" "${APACHE_ARGUMENTS[@]}" -f /etc/apache2/apache2.conf -DFOREGROUND
