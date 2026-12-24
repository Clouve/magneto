#!/usr/bin/env bash
# Clouve's copy of ownCloud's /etc/entrypoint.d/30-admin.sh (owncloud/server:10.16.6), which every step of ownCloud's
# own start sources as root. Upstream's filled in the password admin when OWNCLOUD_ADMIN_PASSWORD was empty, and
# exported it to every process of the start, Apache and cron included. This copy keeps the login's default and has no
# password default (release 5.0.3, D503-134, the design's section 1, step 5): the start reads the owner's password from
# tini's environment and gives the first install alone a copy, on its stdin (installer/first-install.sh), and a first
# start without one stops at the install gate. The Dockerfile's checksum stops the build when a new base image changes
# upstream's script; upstream's stays at /clouve/app/upstream/30-admin.sh, never run.

declare -x OWNCLOUD_ADMIN_USERNAME
[[ -z "${OWNCLOUD_ADMIN_USERNAME}" ]] && OWNCLOUD_ADMIN_USERNAME="admin"

true
