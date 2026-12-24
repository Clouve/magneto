#!/bin/bash
# ============================================================================
# repair.sh: support puts back the piece whose loss stopped ownCloud (design-kit d6 m4, WORDS 25/26; D503-276)
# ============================================================================
# When the install gate's STOPPED line ends with "Clouve support puts the missing piece back from the image, which
# keeps everything on the site", support runs this as root in the waiting ownCloud container (kubectl exec or docker
# exec, where the deployment's settings are in the environment), then restarts the container. It puts back the one
# piece the line names, 'installed' => true in /mnt/data/config/config.php, and only on a site that the gate recorded
# as installed (.clouve-state/installed, so 5.0.3's install got to its end) and whose database still says ownCloud's
# install ran (core's installedat in the site's appconfig table, which the install sets after it makes the admin). An
# 'installed' => false line becomes true; with no installed line, one goes in right after `$CONFIG = array (`. The
# rest of config.php stays as it is, its owner, group and mode included (root-paths.sh's safe_read and safe_put, which
# never follow a link and replace the file by a rename).
# The other piece (D503-276): on a site with no record whose config.php says installed, the core tables that are
# missing when all of them are among installer/core-tables.sql's four. A first install cut once oc_users was there,
# then finished by a start before 5.0.3, left them out, and they never held anything, so it makes them, empty, as a
# first install on this image does (the mysql client; the next start records the site).
# Anything else changes nothing and says why in one line: a config.php that is gone took the instance's secret and
# password salt with it, and core tables gone from a site the gate recorded took the site's data: both need the restore
# from a backup. Any other site whose first install was cut before 5.0.3 has its own steps in the README ("A first
# install that was stopped part way"). Status 0 when it put the piece back, 1 when not, 2 when it is
# given an argument other than -h or --help alone (nothing is done then; D503-1300). It runs no PHP and nothing of
# the site's, and prints nothing of config.php.
# (tests/owncloud-cut-install.test.sh, finished)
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
OWNCLOUD_DATA_DIR=/mnt/data
I=/clouve/app/installer
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. "$I/root-paths.sh"
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP="$OWNCLOUD_DATA_DIR"
CONFIG="$OWNCLOUD_DATA_DIR/config/config.php"

say() { echo "[clouve-repair] $*"; }
if [[ "$(id -u)" != 0 ]]; then
  say "Run this as root in the ownCloud container. Nothing was changed."
  exit 1
fi
for v in OWNCLOUD_DB_USERNAME OWNCLOUD_DB_PASSWORD; do
  if [[ -z "${!v:-}" ]]; then
    say "$v isn't set, so this isn't the ownCloud container's own environment: run it with kubectl exec or docker exec. Nothing was changed."
    exit 1
  fi
done
if ! text="$(safe_read "$CONFIG" 1048576 2>/dev/null)"; then
  say "config.php is gone (or isn't a regular file), and with it the instance's secret and password salt: there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
  exit 1
fi
if grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$text"; then
  # The other half of the own test: ownCloud's core tables (D503-276). It makes only core-tables.sql's four, and only
  # on a site with no record.
  if ! missing="$(oc_core_missing)"; then
    say "config.php says 'installed' => true, and the site's database can't be read to check ownCloud's core tables, so nothing was changed."
  elif [[ -z "$missing" ]]; then
    say "config.php says 'installed' => true and the database has ownCloud's core tables, so ownCloud counts as installed and there is nothing to put back. Restart the container."
  elif ! gate_has installed && oc_repairable "$missing"; then
    # D503-276: a first install cut before 5.0.3 that a later start finished without these tables; they never held
    # anything, so making them empty, as a first install on this image does, loses nothing.
    if ! oc_make_tables "$missing"; then
      say "config.php says 'installed' => true, but ownCloud's core tables $missing aren't in the site's database, and making them failed at ${OC_MAKE_ERROR}. Any made before it are there, empty, and nothing else was changed. Run repair.sh again once the database's error is fixed."
      exit 1
    fi
    left="$(oc_core_missing)" || left="the database can't be read"
    if [[ -n "$left" ]]; then
      say "Made ownCloud's core tables $missing, but the check after it doesn't find them all ($left). Nothing else was changed. Run repair.sh again."
      exit 1
    fi
    say "Made ownCloud's core tables $missing, empty, as a first install on this image makes them. A first install cut off before 5.0.3 left them out, and they never held anything, so nothing was lost. Restart the container: its start records the site as installed."
    exit 0
  elif ! gate_has installed; then
    say "config.php says 'installed' => true, but ownCloud's core tables $missing aren't in the site's database, and this site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README's steps for that (A first install that was stopped part way). Nothing was changed."
  else
    say "config.php says 'installed' => true, but ownCloud's core tables $missing are gone from the site's database, with the site's data in them: there is nothing to put back from the image. Nothing was changed. The site needs the restore from a backup."
  fi
  exit 1
fi
if ! gate_has installed; then
  say "This site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README's steps for that (A first install that was stopped part way). Nothing was changed."
  exit 1
fi
if ! p="$(oc_prefix)"; then
  say "OWNCLOUD_DB_PREFIX isn't a table prefix ownCloud would take, so nothing was changed."
  exit 1
fi
if ! n="$(_oc_sql "SELECT COUNT(*) FROM ${p}appconfig WHERE appid = 'core' AND configkey = 'installedat'" 2>/dev/null)" ||
  [[ ! "$n" =~ ^[0-9]+$ ]]; then
  say "The site's database can't be read, or has no ${p}appconfig table, so nothing was changed. If the database answers and the table is gone, the site needs the restore from a backup."
  exit 1
fi
if [[ "$n" == 0 ]]; then
  say "The site's database doesn't say that ownCloud's install ran (no installedat), so there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
  exit 1
fi

# The new text: an installed line that says false becomes true; with none, one goes in after the array's first line.
if grep -qE "^[[:space:]]*'installed'[[:space:]]*=>" <<< "$text"; then
  new="$(sed -E "s/^([[:space:]]*'installed'[[:space:]]*=>[[:space:]]*)[^,]*,/\1true,/" <<< "$text")"
else
  new="$(sed -E "0,/^[[:space:]]*\\\$CONFIG[[:space:]]*=[[:space:]]*array[[:space:]]*\(/s//&\n  'installed' => true,/" <<< "$text")"
fi
if ! grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$new"; then
  say "config.php doesn't have the shape ownCloud writes (no \$CONFIG = array ( line), so nothing was changed."
  exit 1
fi
if ! printf '%s\n' "$new" | safe_put "$CONFIG"; then
  say "config.php couldn't be written, so the site is as it was. Nothing else was changed."
  exit 1
fi
say "config.php says 'installed' => true again; nothing else in it changed. Restart the container: its start finds ownCloud installed and serves the site."
