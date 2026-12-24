#!/bin/bash
# ============================================================================
# redo-first-install.sh: support's step for a WordPress whose first install was cut off before 5.0.3 (README.md,
# "A first install that was stopped part way"; design-kit 14.2, RD-KIT6 M2)
# ============================================================================
# Before 5.0.3 nothing recorded a first install that was running, so one cut off part way left a site that a later
# start took for installed: it answers "Error establishing a database connection", or it serves but nobody signs in
# with the deployment's admin login and password. The install gate (install-gate.sh) does the install again by itself
# only when its record says a first install began and didn't end (.clouve-state/installing without installed). This
# script lets support say so for such a site, and only after it has checked, with positive evidence, that nobody has
# used the site: the redo removes every table with the site's prefix and everything on the volume.
# Support first takes a backup of the deployment from its Backups tab and keeps it until the redone site is checked.
# Then, as root in the WordPress container (kubectl exec or docker exec, where the deployment's settings are in the
# environment):
#     /clouve/wordpress/installer/redo-first-install.sh            the checks only; nothing is changed
#     /clouve/wordpress/installer/redo-first-install.sh --apply    the checks, then, when all pass, the record
# and then restarts the container. The checks, each one line, OK or REFUSED:
#   1. the database answers, and it holds no WordPress under a prefix other than WORDPRESS_TABLE_PREFIX: tables that
#      were given another prefix are a used site's (D503-1115)
#   2. no user but one (the install's admin). Refused too when wp-config.php's text names other tables for the users
#      (CUSTOM_USER_TABLE, CUSTOM_USER_META_TABLE), which checks 2 and 3 don't read, or can't be read, and when the site
#      has tables but no users table: WordPress makes that one first, so no cut leaves the others without it
#   3. nobody has signed in or asked for a password reset: no session_tokens for any user, no user meta that WordPress's
#      admin pages write at a first visit (dashboard_quick_press_last_post_id, user-settings; a sign-out removes
#      session_tokens but not these), and no user_activation_key
#   4. no post, page or comment but the ones WordPress's install makes (posts 1 to 3, comment 1)
#   5. wp-content/uploads holds no file
#   6. wp-content/plugins and wp-content/themes hold no file that the image's copy of WordPress doesn't have, the same
#      byte for byte (a cut copy may lack some), and wp-content holds nothing else but empty folders and index.php
# With --apply and every check OK, it writes .clouve-state/installing (root's, through install-gate.sh's writer, which
# never follows a link) and removes .clouve-state/installed. The next start then logs the redo's line (WORDS 36),
# removes the cut install's tables and files, installs WordPress and serves it, and the admin signs in with the
# deployment's password. A check that fails changes nothing, and the site needs the restore from a backup instead, or, when
# check 1 finds tables with another prefix that are the site's, that prefix in WORDPRESS_TABLE_PREFIX (D503-1166).
# Status 0 when every check passed (and, with --apply, the record was written), 1 otherwise. It runs no PHP and
# nothing of the site's, reads the site's files as www-data, and prints no value from the database.
# (tests/install-gate.test.sh, runbook)
set -u
I=/clouve/wordpress/installer
WP_DIR=/var/www/html
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP="$WP_DIR"
GATE_TITLE=WordPress
GATE_APP=wordpress

say() { echo "[clouve-redo] $*"; }
apply=no
case "${1:-}" in
  --apply) apply=yes ;;
  '') ;;
  *) say "Usage: $0 [--apply]"; exit 2 ;;
esac
if [[ "$(id -u)" != 0 ]]; then
  say "Run this as root in the WordPress container. Nothing was changed."
  exit 1
fi
for v in WORDPRESS_DB_HOST WORDPRESS_DB_USER WORDPRESS_DB_PASSWORD WORDPRESS_DB_NAME; do
  if [[ -z "${!v:-}" ]]; then
    say "$v isn't set, so this isn't the WordPress container's own environment: run it with kubectl exec or docker exec. Nothing was changed."
    exit 1
  fi
done
DB_HOST="${WORDPRESS_DB_HOST%%:*}"
DB_PORT="${WORDPRESS_DB_HOST##*:}"
[[ "$DB_PORT" != "$DB_HOST" ]] || DB_PORT=3306

ok=yes
check() { if [[ "$1" == OK ]]; then say "OK       $2"; else say "REFUSED  $2"; ok=no; fi; }
www() { env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"; }

# count QUERY: a whole number from the database, "-" when the table it reads isn't there (MySQL's error 1146), and
# nothing when the database can't be read.
count() {
  local out err rc=0
  out="$(_wp_sql "$1" 2>"$WORK/err")" || rc=$?
  err="$(< "$WORK/err")"
  if [[ "$rc" == 0 && "$out" =~ ^[0-9]+$ ]]; then echo "$out"; elif grep -qE '^ERROR 1146 ' <<< "$err"; then echo -; fi
}
WORK="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$WORK"' EXIT

if ! p="$(wp_prefix)"; then
  say "WORDPRESS_TABLE_PREFIX isn't a table prefix WordPress takes, so nothing was changed."
  exit 1
fi
n="$(wp_table_count)" || n=""
if [[ -z "$n" ]]; then
  check REFUSED "1. the site's database answers"
  say "Nothing was changed."
  exit 1
fi
if ! others="$(wp_other_prefixes)"; then
  others=""
  check REFUSED "1. the list of the database's tables can't be read"
elif [[ -n "$others" ]]; then
  others="$(head -n 5 <<< "$others" | paste -sd ' ' -)"
  check REFUSED "1. the database holds a WordPress with another table prefix (${others// /, }), which may be this site's. If it is, set WORDPRESS_TABLE_PREFIX to that prefix instead"
else
  check OK "1. the site's database answers ($n $([ "$n" = 1 ] && echo "table starts" || echo "tables start") with ${p}, and no other WordPress is in it)"
fi

users="$(count "SELECT COUNT(*) FROM \`${p}users\`")"
# 0: wp-config.php names other tables for the users, 1: it doesn't, or there is none, else it can't be read.
custom=0
# shellcheck disable=SC2016  # the script is for the inner sh, run as www-data
www sh -c 'f=/var/www/html/wp-config.php; [ -e "$f" ] || [ -L "$f" ] || exit 1; [ -f "$f" ] || exit 2
  grep -qE "CUSTOM_USER(_META)?_TABLE" "$f"' 2>/dev/null || custom=$?
case "$custom/$users" in
  0/*) check REFUSED "2. wp-config.php names other tables for the site's users (CUSTOM_USER_TABLE or CUSTOM_USER_META_TABLE), and these checks don't read those" ;;
  1/*) ;;
  *) check REFUSED "2. wp-config.php can't be read, so these checks can't tell which tables hold the site's users" ;;
esac
[[ "$users" != - || "$n" == 0 ]] || users=gone
[[ "$custom" == 1 ]] && case "$users" in
  gone) check REFUSED "2. the site has $n $([ "$n" = 1 ] && echo table || echo tables) but no users table, which WordPress makes first, so this isn't a cut install" ;;
  - | 0 | 1) check OK "2. no user but the install's admin (${users/-/no users table})" ;;
  '') check REFUSED "2. the users table can't be read" ;;
  *) check REFUSED "2. the site has $users users, and a cut install has one" ;;
esac

tokens="$(count "SELECT COUNT(*) FROM \`${p}usermeta\` WHERE meta_key IN ('session_tokens', '${p}dashboard_quick_press_last_post_id', '${p}user-settings')")"
keys="$(count "SELECT COUNT(*) FROM \`${p}users\` WHERE user_activation_key <> ''")"
if [[ "$tokens" =~ ^(-|0)$ && "$keys" =~ ^(-|0)$ ]]; then
  check OK "3. nobody has signed in or asked for a password reset"
else
  check REFUSED "3. someone has signed in or asked for a password reset (sign-in traces: ${tokens:-unreadable}, reset keys: ${keys:-unreadable})"
fi

posts="$(count "SELECT COUNT(*) FROM \`${p}posts\` WHERE ID > 3")"
comments="$(count "SELECT COUNT(*) FROM \`${p}comments\` WHERE comment_ID > 1")"
if [[ "$posts" =~ ^(-|0)$ && "$comments" =~ ^(-|0)$ ]]; then
  check OK "4. no post, page or comment but WordPress's own first ones"
else
  check REFUSED "4. the site has content of its own (posts and pages: ${posts:-unreadable}, comments: ${comments:-unreadable})"
fi

# The files, as www-data, from inside the docroot (no link followed: find -P).
# shellcheck disable=SC2016  # the script is for the inner sh, run as www-data
if www sh -c 'cd /var/www/html/wp-content/uploads 2>/dev/null || exit 0; [ -z "$(find . -mindepth 1 ! -type d -print -quit)" ]'; then
  check OK "5. wp-content/uploads holds no file"
else
  check REFUSED "5. wp-content/uploads holds files"
fi
# shellcheck disable=SC2016  # the script is for the inner sh, run as www-data
extra="$(www sh -c '
  cd /var/www/html 2>/dev/null || exit 0
  [ -d wp-content ] || exit 0
  find wp-content -mindepth 1 -maxdepth 1 ! -name plugins ! -name themes ! -name uploads ! -name index.php \
    \( ! -type d -o ! -empty \) -print
  for d in plugins themes; do
    [ -d "wp-content/$d" ] || continue
    find "wp-content/$d" ! -type d -print | while IFS= read -r f; do
      if [ -L "$f" ] || [ ! -f "/usr/src/wordpress/$f" ] || ! cmp -s -- "$f" "/usr/src/wordpress/$f"; then echo "$f"; fi
    done
  done' 2>/dev/null | head -n 5)"
if [[ -z "$extra" ]]; then
  check OK "6. wp-content holds nothing but the image's own plugins and themes"
else
  check REFUSED "6. wp-content holds files the image's WordPress doesn't, or changed ones (first: $(head -n 1 <<< "$extra" | tr -cd '[:alnum:]/._-'))"
fi

if [[ "$ok" != yes ]]; then
  if [[ -n "$others" ]]; then
    say "Some checks failed, so nothing was changed. If the tables check 1 names are this site's, set WORDPRESS_TABLE_PREFIX to their prefix and restart the container. If they aren't, restore the deployment from a backup instead."
    exit 1
  fi
  say "Some checks failed, so this site may have been used: nothing was changed. Restore the deployment from a backup instead."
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
say "Recorded a first install that didn't finish ($GATE_TOP/$GATE_STATE_NAME/installing). Restart the container: its start removes the cut install's tables and files and installs WordPress again."
