#!/bin/bash
# ============================================================================
# repair.sh: support puts back the piece whose loss stopped Nextcloud (design-kit d6 m4, WORDS 25)
# ============================================================================
# When the install gate's STOPPED line ends with "Clouve support puts the missing piece back from the image, which
# keeps everything on the site", support runs this as root in the waiting Nextcloud container (kubectl exec or docker
# exec, where the deployment's settings are in the environment), then restarts the container. It puts back what the
# line names, and only on a site that the gate recorded as installed (.clouve-state/installed: 5.0.3's install got to
# its end):
#   - version.php, copied from the image, when config.php's version is the image's (an older or newer version.php
#     would send the official entrypoint into an upgrade or a refusal; that site needs the restore from a backup);
#   - 'installed' => true in config.php, when the database still has Nextcloud's tables and at least one user: an
#     'installed' => false line becomes true, and with no installed line one goes in right after `$CONFIG = array (`.
# The rest of config.php stays as it is. config.php is www-data's code: it is read as text and written as www-data
# (a new file renamed over it), never included and never written by root. Anything else changes nothing and says why
# in one line: a config.php that is gone took the instance's secret and password salt with it and needs the restore
# from a backup, and a site whose first install was cut before 5.0.3 has its own steps in the README ("A first install
# that was stopped part way"). Status 0 when it put a piece back, 1 when not, 2 when it is
# given an argument other than -h or --help alone (nothing is done then; D503-1300). It prints nothing of config.php.
# (tests/install-gate.test.sh, finished)
set -u
# -h or --help, alone, prints the lines above. Any other argument is refused, with status 2, before anything is read
# or changed (D503-1300).
case "$#:${1:-}" in
  0:) ;;
  1:-h | 1:--help)
    awk 'NR > 1 && /^#/ { if ($0 !~ /^# =+$/) { sub(/^# ?/, ""); print }; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
    exit 0
    ;;
  *)
    echo "repair.sh takes no argument (only -h or --help, alone, which print what it does);" \
      "it was given: $*. Nothing was changed." >&2
    exit 2
    ;;
esac
I=/clouve/nextcloud/installer
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP=/var/www/html
CONFIG=/var/www/html/config/config.php

say() { echo "[clouve-repair] $*"; }
www() { env -i PATH="$NC_PATH" HOME=/var/www setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"; }
if [[ "$(id -u)" != 0 ]]; then
  say "Run this as root in the Nextcloud container. Nothing was changed."
  exit 1
fi
for v in NEXTCLOUD_DB_HOST NEXTCLOUD_DB_NAME NEXTCLOUD_DB_USER NEXTCLOUD_DB_PASSWORD; do
  if [[ -z "${!v:-}" ]]; then
    say "$v isn't set, so this isn't the Nextcloud container's own environment: run it with kubectl exec or docker exec. Nothing was changed."
    exit 1
  fi
done
db_password="$NEXTCLOUD_DB_PASSWORD"
unset NEXTCLOUD_DB_PASSWORD

if ! gate_has installed; then
  say "This site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README's steps for that (A first install that was stopped part way). Nothing was changed."
  exit 1
fi
if ! text="$(nc_www_read "$CONFIG")"; then
  say "config.php is gone (or isn't a regular file), and with it the instance's secret and password salt: there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
  exit 1
fi
need_version=no need_line=no
nc_has_version_php || need_version=yes
grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$text" || need_line=yes
if [[ "$need_version" == no && "$need_line" == no ]]; then
  say "version.php is there and config.php says 'installed' => true, so Nextcloud counts as installed and there is nothing to put back. Restart the container."
  exit 1
fi

if [[ "$need_version" == yes ]]; then
  # shellcheck disable=SC2016  # PHP code; the image's own file
  image="$(php -r 'require "/usr/src/nextcloud/version.php"; echo implode(".", $OC_Version);' 2>/dev/null)"
  site="$(sed -n "s/^[[:space:]]*'version'[[:space:]]*=>[[:space:]]*'\([0-9.]*\)',.*/\1/p" <<< "$text" | head -n 1)"
  if [[ -z "$image" || "$site" != "$image" ]]; then
    say "config.php says this site runs Nextcloud ${site:-of no version it names}, and the image has $image, so the image's version.php can't go back: the official entrypoint would take it for that version. Nothing was changed. The site needs the restore from a backup."
    exit 1
  fi
fi
if [[ "$need_line" == yes ]]; then
  if ! users="$(nc_sql "SELECT COUNT(*) FROM ${NC_PREFIX}users" 2>/dev/null)" || [[ ! "$users" =~ ^[0-9]+$ ]]; then
    say "The site's database can't be read, or has no ${NC_PREFIX}users table, so nothing was changed. If the database answers and the table is gone, the site needs the restore from a backup."
    exit 1
  fi
  if [[ "$users" == 0 ]]; then
    say "The site's database has no user, so Nextcloud's install didn't finish there and there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
    exit 1
  fi
  if grep -qE "^[[:space:]]*'installed'[[:space:]]*=>" <<< "$text"; then
    new="$(sed -E "s/^([[:space:]]*'installed'[[:space:]]*=>[[:space:]]*)[^,]*,/\1true,/" <<< "$text")"
  else
    new="$(sed -E "0,/^[[:space:]]*\\\$CONFIG[[:space:]]*=[[:space:]]*array[[:space:]]*\(/s//&\n  'installed' => true,/" <<< "$text")"
  fi
  if ! grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$new"; then
    say "config.php doesn't have the shape Nextcloud writes (no \$CONFIG = array ( line), so nothing was changed."
    exit 1
  fi
fi

# The writes, as www-data: config.php first (into a new file in its folder, renamed over it with its mode), then
# version.php from the image.
if [[ "$need_line" == yes ]]; then
  # shellcheck disable=SC2016  # the script is for the inner sh
  if ! printf '%s\n' "$new" | www sh -c 'set -e; cd /var/www/html/config; t=".config.php.clouve-repair.$$"
      cat > "$t"; chmod --reference=config.php "$t" 2>/dev/null || chmod 640 "$t"; mv -fT -- "$t" config.php'; then
    say "config.php couldn't be written, so the site is as it was. Nothing else was changed."
    exit 1
  fi
  say "config.php says 'installed' => true again; nothing else in it changed."
fi
if [[ "$need_version" == yes ]]; then
  if ! www cp -T --remove-destination -- /usr/src/nextcloud/version.php /var/www/html/version.php; then
    say "version.php couldn't be copied from the image. Nothing else was changed."
    exit 1
  fi
  say "version.php is back, copied from the image."
fi
say "Restart the container: its start finds Nextcloud installed and serves the site."
