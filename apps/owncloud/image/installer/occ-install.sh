#!/usr/bin/env bash
# Installs ownCloud in place of upstream's `/usr/bin/owncloud install`, which ran `occ maintenance:install` with the
# admin's and the database's passwords on its command line, which every process in the container can read (D503-139).
# installer/30-install.sh runs it as root inside the first-install step (installer/first-install.sh).
#
# The owner's password comes on stdin, one line. occ-install.php runs as www-data with it on its stdin and none of the
# start's other secrets in its environment (oc_www), builds maintenance:install's arguments inside PHP and runs
# ownCloud's console in the same process. The database password stays in its environment: ownCloud's config template
# reads OWNCLOUD_DB_PASSWORD with getenv() at every request, Apache's included (the design's section 1, ownCloud's row:
# Kept). Exit status: occ's, or 1 when the password is missing.

# oc_www COMMAND...: COMMAND as www-data, as Apache and cron run ownCloud's PHP, in the caller's folder, with a keep-list
# environment, as the other images' www-data helpers (the design's section 1, step 3): a subshell unsets every
# exported name but PATH, LANG, HOME and ownCloud's own settings (OWNCLOUD_*: its config template reads them with
# getenv() at every request, Apache's included, OWNCLOUD_DB_PASSWORD among them), and the owner's password
# (OWNCLOUD_ADMIN_PASSWORD) goes too. It then execs setpriv, which becomes COMMAND. No value goes on a command line.
# tests/admin-password.test.sh sources this file with CLOUVE_OCC_INSTALL_LIB=1, which defines the function and does
# nothing else.
oc_www() (
  while IFS= read -r _oc_name; do
    case "$_oc_name" in
      PATH | LANG | HOME) ;;
      OWNCLOUD_ADMIN_PASSWORD) unset "$_oc_name" 2> /dev/null ;;
      OWNCLOUD_*) ;;
      *) unset "$_oc_name" 2> /dev/null ;;
    esac
  done < <(compgen -e)
  exec setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"
)
[[ "${CLOUVE_OCC_INSTALL_LIB:-}" != 1 ]] || return 0 2> /dev/null || exit 0
set -eo pipefail

owner_password=""
IFS= read -r owner_password || :
if [[ -z "$owner_password" ]]; then
  echo "[clouve-start] ERROR: OWNCLOUD_ADMIN_PASSWORD is not set, and the first install needs it" >&2
  exit 1
fi
cd /var/www/owncloud
printf '%s\n' "$owner_password" | oc_www php /clouve/app/installer/occ-install.php
