#!/bin/bash
# ============================================================================
# redo-first-install.sh: support's step for a Nextcloud whose first install was cut off before 5.0.3 (README.md,
# "A first install that was stopped part way"; design-kit 14.2, RD-KIT6 M2)
# ============================================================================
# Before 5.0.3 a first install cut off after the official entrypoint copied version.php left a site that every later
# start took for installed: it never became ready (status.php says not installed), or it served Nextcloud's web
# installer inside the namespace. This image stops on such a site (no record, and config.php without
# 'installed' => true), with a STOPPED line that names these steps. The install gate does the install again by itself
# only when its record says a first install began and didn't end (.clouve-state/installing without installed). This
# script lets support say so for such a site, and only after it has checked, with positive evidence, that nobody has
# used it: the redo removes every oc_ table and everything on the volume, every user's files included. A working
# Nextcloud whose config.php lost its installed line looks the same from outside (RD-KIT6 M2), and these checks refuse
# it.
# Support first takes a backup of the deployment from its Backups tab and keeps it until the redone site is checked.
# Then, as root in the Nextcloud container (kubectl exec or docker exec, where the deployment's settings are in the
# environment):
#     /clouve/nextcloud/installer/redo-first-install.sh            the checks only; nothing is changed
#     /clouve/nextcloud/installer/redo-first-install.sh --apply    the checks, then, when all pass, the record
# and then restarts the container. The checks, each one line, OK or REFUSED:
#   1. the database answers
#   2. oc_users has at most one row (the install's admin), when the table is there
#   3. oc_authtoken has no row: the install signs nobody in, and every sign-in, app password and client makes one
#   4. data/ holds no user's file but the copy of Nextcloud's own skeleton files that a new account gets, and no other
#      user folder
# With --apply and every check OK, it writes .clouve-state/installing (root's, through install-gate.sh's writer, which
# never follows a link) and removes .clouve-state/installed. The next start then logs the redo's line (WORDS 36),
# removes the cut install's tables and files, installs Nextcloud and serves it. A check that fails changes nothing, and
# the site needs the repair or the restore from a backup instead. Status 0 when every check passed (and, with --apply,
# the record was written), 1 otherwise. It runs no PHP of the site's, reads the site's files as www-data, and prints no
# value from the database. (tests/install-gate.test.sh, runbook)
set -u
I=/clouve/nextcloud/installer
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP=/var/www/html
GATE_TITLE=Nextcloud
GATE_APP=nextcloud

say() { echo "[clouve-redo] $*"; }
apply=no
case "${1:-}" in
  --apply) apply=yes ;;
  '') ;;
  *) say "Usage: $0 [--apply]"; exit 2 ;;
esac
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
ok=yes
check() { if [[ "$1" == OK ]]; then say "OK       $2"; else say "REFUSED  $2"; ok=no; fi; }

# rows TABLE: how many rows TABLE (with Nextcloud's prefix) has, "-" when there is no such table, nothing when the
# database can't be read.
rows() {
  local n
  n="$(nc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = '${NC_PREFIX}$1'" 2>/dev/null)" ||
    return 0
  [[ "$n" == 0 ]] && { echo -; return 0; }
  n="$(nc_sql "SELECT COUNT(*) FROM \`${NC_PREFIX}$1\`" 2>/dev/null)" || return 0
  [[ "$n" =~ ^[0-9]+$ ]] && echo "$n"
  return 0
}
if ! n="$(nc_table_count)"; then
  check REFUSED "1. the site's database answers"
  say "Nothing was changed."
  exit 1
fi
check OK "1. the site's database answers ($n $([ "$n" = 1 ] && echo "table starts" || echo "tables start") with ${NC_PREFIX})"
users="$(rows users)"
case "$users" in
  - | 0 | 1) check OK "2. ${NC_PREFIX}users has at most one row (${users/-/no users table})" ;;
  '') check REFUSED "2. ${NC_PREFIX}users can't be read" ;;
  *) check REFUSED "2. ${NC_PREFIX}users has $users rows, and a cut install has at most one" ;;
esac
tokens="$(rows authtoken)"
case "$tokens" in
  - | 0) check OK "3. ${NC_PREFIX}authtoken has no row: nobody has signed in" ;;
  '') check REFUSED "3. ${NC_PREFIX}authtoken can't be read" ;;
  *) check REFUSED "3. ${NC_PREFIX}authtoken has $tokens rows: someone has signed in" ;;
esac
admin=""
if [[ "$users" == 1 ]]; then
  admin="$(nc_sql "SELECT uid FROM \`${NC_PREFIX}users\` LIMIT 1" 2>/dev/null)" || admin=""
  [[ "$admin" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]] || admin="?"
fi
# data/ as www-data: every user folder other than the admin's, and every file of the admin's that isn't the skeleton's
# copy (same path under files/ as under core/skeleton/, same bytes), is something the cut install didn't make.
# shellcheck disable=SC2016  # the script is for the inner sh, run as www-data
extra="$(env -i PATH="$NC_PATH" HOME=/var/www setpriv --reuid=www-data --regid=www-data --init-groups -- sh -c '
  cd /var/www/html/data 2>/dev/null || exit 0
  for e in * .[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    case "$e" in
      .ocdata | .ncdata | .htaccess | index.html | nextcloud.log | audit.log | appdata_* | updater-* | files_external) continue ;;
      clouve-backups) continue ;;
    esac
    if [ -n "$1" ] && [ "$e" = "$1" ] && [ -d "$e" ] && [ ! -L "$e" ]; then
      find "$e" ! -type d -print | while IFS= read -r f; do
        case "$f" in
          "$1"/files/*) s="/usr/src/nextcloud/core/skeleton/${f#"$1"/files/}"
            if [ -L "$f" ] || [ ! -f "$s" ] || ! cmp -s -- "$f" "$s"; then echo "$f"; fi ;;
          "$1"/cache/* | "$1"/uploads/*) [ -L "$f" ] && echo "$f" ;;
          *) echo "$f" ;;
        esac
      done
    else
      echo "$e"
    fi
  done' _ "$admin" 2>/dev/null | head -n 5)"
if [[ -z "$extra" ]]; then
  check OK "4. data/ holds no user's file but Nextcloud's own skeleton"
else
  check REFUSED "4. data/ holds files of the site's users (first: $(head -n 1 <<< "$extra" | tr -cd '[:alnum:]/._-'))"
fi

if [[ "$ok" != yes ]]; then
  say "Some checks failed, so this site may have been used: nothing was changed. If the STOPPED line names the repair, run repair.sh; otherwise restore the deployment from a backup."
  exit 1
fi
if [[ "$apply" != yes ]]; then
  say "Every check passed. Take a backup of the deployment from its Backups tab first, then run this again with --apply and restart the container."
  exit 0
fi
gate_vet || { say "The record's folder couldn't be checked, so nothing was changed."; exit 1; }
if ! gate_set installing || ! _gate_in "$GATE_TOP/$GATE_STATE_NAME" rm -f -- installed; then
  say "The record couldn't be written. Nothing else was changed."
  exit 1
fi
say "Recorded a first install that didn't finish ($GATE_TOP/$GATE_STATE_NAME/installing). Restart the container: its start removes the cut install's tables and files and installs Nextcloud again."
