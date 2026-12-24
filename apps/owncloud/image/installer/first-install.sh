#!/usr/bin/env bash
# ownCloud's first install, run by the wrapper (installer/entrypoint.sh) as a step of its own, in the foreground, only
# when the install gate lets this start install (a new volume, or the redo of a cut first install):
#
#     CLOUVE_FIRST_INSTALL=1 /usr/bin/entrypoint /clouve/app/installer/first-install.sh < <(printf '%s\n' "$password")
#
# Upstream's /usr/bin/entrypoint sources /etc/entrypoint.d (ownCloud's settings and their defaults; Clouve's 30-admin.sh
# has no password default) and execs this script, which sources the steps of ownCloud's own start that a first install
# needs: 10-folders, 15-database (the wait), Clouve's 20-config and 25-chown, then Clouve's copy of 30-install
# (installer/30-install.sh), which installs through occ-install.sh and runs the post-install hooks (Clouve's records the
# install). Nothing after that: no Apache and no cron start here, so no daemon outlives the step. The wrapper then runs
# ownCloud's whole start as every start does, and becomes Apache (release 5.0.3, D503-134 and D503-139, the design's
# section 1).
#
# The owner's password (OWNCLOUD_ADMIN_PASSWORD) comes on stdin, one line: no process of the start holds it in its
# environment, this one included, and none puts it on a command line. Exit status: not 0 when a step fails, and the
# wrapper's start ends there (the next start redoes the cut install).
set -eo pipefail

clouve_owner_password=""
IFS= read -r clouve_owner_password || :
exec < /dev/null
if [[ -z "$clouve_owner_password" ]]; then
  echo "[clouve-start] ERROR: OWNCLOUD_ADMIN_PASSWORD is not set, and the first install needs it" >&2
  exit 1
fi

for FILE in /etc/owncloud.d/10-folders.sh /etc/owncloud.d/15-database.sh /etc/owncloud.d/20-config.sh \
    /etc/owncloud.d/25-chown.sh /clouve/app/installer/30-install.sh; do
  # shellcheck disable=SC1090  # root's files in the image
  source "$FILE"
done
