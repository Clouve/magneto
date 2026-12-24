#!/bin/bash
# Starts cron for Nextcloud. The root entrypoint runs it in the background, with SIGHUP ignored, at every start:
#
#     ( trap '' HUP; exec /clouve/nextcloud/installer/start-cron.sh ) &
#
# It waits until config.php says Nextcloud is installed and the volume's version.php is the image's, then becomes
# BusyBox crond, which runs the image's root-owned crontab for www-data (*/5 * * * * php -f /var/www/html/cron.php).
# On a start that upgrades, config.php already says installed while the official entrypoint is still copying the new
# code over the old, and cron.php must not run on that mix. version.php is the last file the copy writes. From then on
# cron.php itself skips until occ upgrade is done.
#
# It is a program of its own, not a subshell of the entrypoint, so its environment (and crond's, and the jobs') is the
# entrypoint's after it took the passwords out: /proc/PID/environ shows what a program was started with.

until grep -q "'installed' => true" /var/www/html/config/config.php 2>/dev/null &&
    cmp -s /var/www/html/version.php /usr/src/nextcloud/version.php; do
    sleep 10
done
# crond logs to stderr: the container's stdout carries only Clouve's signal lines (installer/clouve-signal.sh).
exec busybox crond -f -L /dev/stderr
