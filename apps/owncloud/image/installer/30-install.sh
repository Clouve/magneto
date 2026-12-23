#!/usr/bin/env bash
# Clouve's copy of ownCloud's /etc/owncloud.d/30-install.sh (owncloud/server:10.16.6) for a first install, which
# installer/first-install.sh sources as root. Upstream's ran `/usr/bin/owncloud install`, which puts the admin's and the
# database's passwords on occ's command line, where every process in the container can read them (D503-139). This one
# runs installer/occ-install.sh, which gives occ the owner's password on stdin and builds its arguments inside PHP.
# Upstream's file stays at /etc/owncloud.d/30-install.sh for every start, where it finds the site installed and runs
# ownCloud's migrate; the Dockerfile's checksum stops the build when a new base image changes it, so that this copy is
# compared with it again. The pre- and post-install hooks run as upstream's run them: Clouve's post-install hook
# (installer/post-install.sh) records the finished install.

if [[ -d "${OWNCLOUD_PRE_INSTALL_PATH}" ]]; then
  for FILE in $(find "${OWNCLOUD_PRE_INSTALL_PATH}" -iname "*.sh" | sort); do
    # shellcheck disable=SC1090,SC2086
    source ${FILE}
  done
fi

echo "Installing server database..."
# clouve_owner_password: first-install.sh's, which sources this file
# shellcheck disable=SC2154
printf '%s\n' "$clouve_owner_password" | /clouve/app/installer/occ-install.sh
unset clouve_owner_password

if [[ -d "${OWNCLOUD_POST_INSTALL_PATH}" ]]; then
  for FILE in $(find "${OWNCLOUD_POST_INSTALL_PATH}" -iname "*.sh" | sort); do
    # shellcheck disable=SC1090,SC2086
    source ${FILE}
  done
fi

true
