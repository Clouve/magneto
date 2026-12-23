# shellcheck shell=bash
# ============================================================================
# ownCloud's side of the install gate (install-gate.sh): its own test, its database check and its redo
# ============================================================================
# ownCloud's own start (upstream's 30-install.sh) installs whenever config.php doesn't say `'installed' => true`. A
# first start stopped while `occ maintenance:install` ran (restarted past the probe's budget, evicted, out of memory)
# left part of the tables and a config.php without that setting, and a later start ran the install again over them.
# ownCloud makes its 22 core tables in order, and only when oc_users, the 11th, isn't there yet (lib/private/Setup/
# MySQL.php). Cut before oc_users, every later start failed on a table that was already there; cut after the admin
# was made, on "The username is already being used": the site never worked (D503-219). Cut between the two, the next
# start skipped the tables and finished the install, likely with some missing. Now install-gate.sh decides first,
# from root's record in /mnt/data/.clouve-state, with these functions:
#   gate_app_installed  config.php (/mnt/data/config/config.php, read only as a regular file) says 'installed' => true,
#                       upstream's own test, and the database has every core table, the 22 of the image's
#                       db_structure.xml with the site's prefix (D503-276: a site cut after oc_users, then finished by a
#                       start before 5.0.3, says installed without some of them).
#   gate_db_empty       no table with the site's prefix (OWNCLOUD_DB_PREFIX, oc_ by default) in the database.
#   redo_cut_install    for S/installing without S/installed: what the cut install made goes (the site's tables, and
#                       everything in /mnt/data but S and lost+found), once the killed install's statements have ended
#                       in the database.
# The install itself runs in the first install's step (installer/first-install.sh), so S/installed is written by
# installer/post-install.sh, which that step sources right after its install (/etc/post_install.d).
# These functions need root-paths.sh's in_folder and safe_read, and the OWNCLOUD_DB_* settings. None of them prints
# anything that was in a file or the database.
# ============================================================================

INSTALL_STATE_NAME=.clouve-state
# How long redo_cut_install waits for the cut-off install's last statements to end in the database, in seconds.
INSTALL_REDO_WAIT=180

# oc_prefix: the site's table prefix, when it is one ownCloud would take (letters, digits and _); status 1 otherwise.
oc_prefix() {
  local p="${OWNCLOUD_DB_PREFIX:-oc_}"
  [[ "$p" =~ ^[A-Za-z0-9_]{1,32}$ ]] || return 1
  printf '%s\n' "$p"
}

# _oc_sql QUERY: one query on the site's database, rows tab-separated with no header. The password goes in the
# client's environment, never on its command line. OWNCLOUD_DB_HOST may name a port (host:port).
_oc_sql() {
  local host="${OWNCLOUD_DB_HOST:-owncloud-mariadb}" port=3306
  if [[ "$host" == *:* ]]; then
    port="${host##*:}"
    host="${host%:*}"
  fi
  MYSQL_PWD="${OWNCLOUD_DB_PASSWORD:-}" mysql -h "$host" -P "$port" -u "${OWNCLOUD_DB_USERNAME:-}" -N -B \
    "${OWNCLOUD_DB_NAME:-owncloud}" -e "$1"
}

# Where the image's ownCloud lists its core tables: MySQL.php makes all of them, or none when <prefix>users is there.
OWNCLOUD_DB_STRUCTURE="${OWNCLOUD_DB_STRUCTURE:-/var/www/owncloud/db_structure.xml}"

# oc_core_missing: the core tables the database lacks, with the site's prefix, space-separated (nothing when it has
# them all); status 1 when the list or the database can't be read.
oc_core_missing() {
  local p have t out=() core
  p="$(oc_prefix)" || return 1
  core="$(grep -oE '<name>\*dbprefix\*[a-z_]+</name>' "$OWNCLOUD_DB_STRUCTURE" 2>/dev/null |
    sed -E 's/^<name>\*dbprefix\*//; s/<\/name>$//')" || return 1
  [[ -n "$core" ]] || return 1
  have="$(_oc_sql "SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_like "$p")'" 2>/dev/null)" ||
    return 1
  have=" $(tr '\n' ' ' <<< "$have")"
  for t in $core; do [[ "$have" == *" $p$t "* ]] || out+=("$p$t"); done
  [[ ${#out[@]} -eq 0 ]] || echo "${out[*]}"
}

# The core tables repair.sh may make (D503-276): a first install cut once <prefix>users was there made a 5.0.2 start
# finish the install without db_structure.xml's tables, and ownCloud's migrations made all but these four, so such a
# site served without them and they never held anything. core-tables.sql has them as a first install on this image
# makes them (two migrations widen columns after the XML, so db_structure.xml alone would be wrong).
OWNCLOUD_CORE_TABLES_SQL="${OWNCLOUD_CORE_TABLES_SQL:-/clouve/app/installer/core-tables.sql}"

# oc_repair_tables: the tables core-tables.sql makes, without the prefix, one a line; status 1 when it can't be read.
oc_repair_tables() {
  local out
  out="$(sed -nE 's/^CREATE TABLE `\*dbprefix\*([a-z_]+)` \($/\1/p' "$OWNCLOUD_CORE_TABLES_SQL" 2>/dev/null)" || return 1
  [[ -n "$out" ]] || return 1
  printf '%s\n' "$out"
}

# oc_repairable MISSING: status 0 when every table in MISSING (oc_core_missing's list, with the site's prefix) is one
# core-tables.sql makes, 1 when not.
oc_repairable() {
  local p t known
  p="$(oc_prefix)" || return 1
  known=" $(oc_repair_tables | tr '\n' ' ')" || return 1
  [[ "$known" != " " ]] || return 1
  for t in $1; do [[ "$known" == *" ${t#"$p"} "* && "$t" == "$p"* ]] || return 1; done
}

# oc_make_tables MISSING: makes each table in MISSING from core-tables.sql, the site's prefix put in for *dbprefix*, one
# CREATE TABLE at a time with the mysql client (no PHP). Status 1 at the first that fails, with OC_MAKE_ERROR naming it
# and the client's first error line; those made before it stay (empty). Prints nothing.
# shellcheck disable=SC2034  # OC_MAKE_ERROR is repair.sh's
oc_make_tables() {
  local p t ddl err
  OC_MAKE_ERROR=""
  p="$(oc_prefix)" || { OC_MAKE_ERROR="the site's prefix (OWNCLOUD_DB_PREFIX isn't a plain name)"; return 1; }
  for t in $1; do
    ddl="$(awk -v name="CREATE TABLE \`*dbprefix*${t#"$p"}\` (" '$0 == name { s = 1 } s { print } s && /^;$/ { exit }' \
      "$OWNCLOUD_CORE_TABLES_SQL" 2>/dev/null)" || return 1
    [[ "$ddl" == "CREATE TABLE "*";" ]] || { OC_MAKE_ERROR="$t (core-tables.sql doesn't have it)"; return 1; }
    if ! err="$(_oc_sql "${ddl//\*dbprefix\*/$p}" 2>&1 > /dev/null)"; then
      OC_MAKE_ERROR="$t (${err%%$'\n'*})"
      return 1
    fi
  done
}

# _like PREFIX: the prefix as a LIKE pattern, its _ taken literally.
_like() { printf '%s\n' "${1//_/\\\\_}%"; }

# oc_table_count: how many tables and views with the site's prefix the database has; status 1 when it can't be read.
oc_table_count() {
  local p n
  p="$(oc_prefix)" || return 1
  n="$(_oc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_like "$p")'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

# gate_app_installed: install-gate.sh's test. Status 0 when config.php says 'installed' => true and the database has
# every core table, 1 when one of them isn't so, 2 when config.php says installed and the tables can't be read. For 1
# it also says, for a stop's line, what is gone (GATE_GONE) and whether repair.sh can put it back with nothing lost
# (GATE_REPAIR, WORDS 25/26 d6): the installed setting alone (repair.sh writes it back into config.php on a site the
# gate recorded as installed). config.php itself gone takes the instance's secret and password salt with it, which
# only a restore has, and core tables gone from a site the gate recorded take the site's data with them. With no
# record, the stop names the README's steps for a first install cut before 5.0.3 (GATE_REPAIR=first).
# shellcheck disable=SC2034  # GATE_GONE and GATE_REPAIR are install-gate.sh's (gate_stop)
gate_app_installed() {
  local text missing n
  if ! text="$(safe_read "$OWNCLOUD_DATA_DIR/config/config.php" 1048576 2>/dev/null)"; then
    GATE_GONE="config.php is gone"
    GATE_REPAIR=no
    return 1
  fi
  if ! grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$text"; then
    GATE_GONE="the installed setting in config.php is gone"
    # repair.sh writes it back only on a site the gate recorded as installed (RV-MKT1 r8 m3)
    if gate_has installed; then GATE_REPAIR=yes; else GATE_REPAIR=first; fi
    return 1
  fi
  missing="$(oc_core_missing)" || return 2
  [[ -z "$missing" ]] && return 0
  n="$(wc -w <<< "$missing")"
  GATE_GONE="$n of ownCloud's core tables aren't in the site's database ($(sed 's/ /, /g' <<< "$missing"))"
  # A site the gate recorded had them all, so their data went with them: the restore. On a site with no record whose
  # missing tables are all among core-tables.sql's four, a first install cut before 5.0.3 left them out and they never
  # held anything (D503-276): repair.sh makes them from the image and nothing is lost. Any other site with no record
  # may be a first install cut before 5.0.3, so the line names the README's steps for one (RV-MKT1 r8 m3).
  if gate_has installed; then GATE_REPAIR=no
  elif oc_repairable "$missing"; then GATE_REPAIR=yes
  else GATE_REPAIR=first; fi
  return 1
}

# gate_db_empty: status 0 when the database has no table with the site's prefix, 1 when it has one, 2 when it can't
# be read.
gate_db_empty() {
  local n
  n="$(oc_table_count)" || return 2
  [[ "$n" == 0 ]]
}

# _oc_busy_connections: how many other connections of the site's database user are running a statement. A statement
# goes on in MariaDB after the client that sent it is killed. Without the PROCESS privilege the user sees only its own
# connections; one that waits for its next statement (Sleep) doesn't count.
_oc_busy_connections() {
  _oc_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
    AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')"
}

# _oc_wait_for_quiet_database: status 0 once no other connection of the site's database user runs a statement;
# status 1 when one still does after INSTALL_REDO_WAIT seconds, 2 when the count can't be read.
_oc_wait_for_quiet_database() {
  local end=$((SECONDS + INSTALL_REDO_WAIT)) n said=false
  while :; do
    n="$(_oc_busy_connections 2>/dev/null)" || return 2
    [[ "$n" =~ ^[0-9]+$ ]] || return 2
    [[ "$n" == 0 ]] && return 0
    if [[ "$said" == false ]]; then
      gate_redo_waiting "$n" "$INSTALL_REDO_WAIT"
      said=true
    fi
    (( SECONDS < end )) || return 1
    sleep 2
  done
}

# _oc_drop_tables: drops every table and view with the site's prefix. A name with anything but letters, digits and _
# stops it (status 3) before anything is dropped.
_oc_drop_tables() {
  local p rows t kind tables="" views=""
  p="$(oc_prefix)" || return 1
  rows="$(_oc_sql "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_like "$p")'")" ||
    return 1
  while IFS=$'\t' read -r t kind; do
    [[ -n "$t" ]] || continue
    [[ "$t" == "$p"* && "$t" =~ ^[A-Za-z0-9_]+$ ]] ||
      return 3
    if [[ "$kind" == VIEW ]]; then views+="${views:+, }\`$t\`"; else tables+="${tables:+, }\`$t\`"; fi
  done <<< "$rows"
  if [[ -n "$views" ]]; then _oc_sql "DROP VIEW IF EXISTS $views" || return 1; fi
  if [[ -n "$tables" ]]; then _oc_sql "SET FOREIGN_KEY_CHECKS = 0; DROP TABLE IF EXISTS $tables" || return 1; fi
}

# _oc_empty_here: in the data volume's top folder, removes every entry but a lost+found folder of root's (not a link)
# and S. rm -rf never follows a link.
_oc_empty_here() {
  find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$INSTALL_STATE_NAME" \
    -exec rm -rf -- {} +
}

# redo_cut_install: for S/installing without S/installed. Logs its line (WORDS 36), waits until the cut-off install's
# statements have ended in the database, drops the site's tables and checks that none is left, then empties /mnt/data
# (S and lost+found stay), so that ownCloud's own start installs as on a new site. Status 1, after one line that says
# what is left (gate_redo_failed), when a step fails; S/installing stays until an install has finished, so the next
# start tries again.
redo_cut_install() {
  local n rc=0
  gate_redo_line
  _oc_wait_for_quiet_database || rc=$?
  case "$rc" in
    0) ;;
    1) gate_redo_failed "the cut install's database statements still run after $INSTALL_REDO_WAIT s"; return 1 ;;
    *) gate_redo_failed "the site's database can't be read"; return 1 ;;
  esac
  _oc_drop_tables || rc=$?
  case "$rc" in
    0) ;;
    3) gate_redo_failed "a table in the site's database has a name the redo doesn't expect, so no table was removed"; return 1 ;;
    *) gate_redo_failed "the site's tables couldn't all be removed"; return 1 ;;
  esac
  n="$(oc_table_count)" || n=""
  if [[ "$n" != 0 ]]; then
    gate_redo_failed "${n:-some} of the site's tables are still there after they were removed"
    return 1
  fi
  in_folder "$OWNCLOUD_DATA_DIR" _oc_empty_here || { gate_redo_failed "some files in $OWNCLOUD_DATA_DIR couldn't be removed"; return 1; }
}
