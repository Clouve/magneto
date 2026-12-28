# shellcheck shell=bash
# ============================================================================
# Moodle's side of the install gate (install-gate.sh): its own test, its database check and its redo
# ============================================================================
# The entrypoint used to make clouve/installed/ before it ran install.sh, and installed only when that folder was
# missing. A first start stopped while install.php ran (restarted past the probe's budget, evicted, out of memory) left
# config.php, part of the tables and that folder, so every later start took the site for installed, and it never
# served Moodle (D503-212). Now install-gate.sh decides, from root's record in /var/www/html/.clouve-state, with
# these functions:
#   gate_app_installed  a finished install: config.php is there and the site's database says install.php got to its
#                       end (mdl_config's rolesactive is 1). A site cut before 5.0.3 isn't one.
#   gate_db_empty       no mdl_ table in the database.
#   redo_cut_install    for S/installing without S/installed: what the cut install made goes (everything in
#                       /var/www/html but S and lost+found, everything in moodledata but lost+found, the site's mdl_
#                       tables), once the killed install's statements have ended in the database. Also after an install
#                       from the ready-made database that failed in this start (ready-db.sh).
#   finish_install_settings  on an installed site, what install.php does after rolesactive (its default settings,
#                       registerauth, the site's names), when an install cut before 5.0.3 stopped in between (D503-277).
# The start's ownership passes leave S out (site_tree_chown, site_tree_to_www_data), and upgrade.sh's code_entries
# leaves it in place (upgrade.sh sources this file for INSTALL_STATE_NAME).
# These functions need stamp.sh's in_folder, and MOODLE_INSTALL_PATH, MOODLEDATA_PATH and the DB_* settings. None of
# them prints anything that was in a file or the database.
# ============================================================================

INSTALL_STATE_NAME=.clouve-state
# How long redo_cut_install waits for the cut-off install's last statements to end in the database, in seconds.
INSTALL_REDO_WAIT=180

# _mdl_sql QUERY: one query on the site's database, rows tab-separated with no header. The password goes in the
# client's environment, never on its command line.
_mdl_sql() {
  MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" -N -B "$DB_NAME" -e "$1"
}

# mdl_table_count: how many tables with the site's prefix (mdl_, install.sh's --prefix) the database has; status 1
# when it can't be read.
mdl_table_count() {
  local n
  n="$(_mdl_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'mdl\\_%'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

# mdl_rolesactive: the value of mdl_config's rolesactive (install.php sets it to 1 at its end), nothing when the row
# isn't there, and - when the table isn't; status 1 when the database can't be read.
mdl_rolesactive() {
  local n
  n="$(_mdl_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'mdl_config'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  if [[ "$n" == 0 ]]; then
    echo -
    return 0
  fi
  _mdl_sql "SELECT value FROM mdl_config WHERE name = 'rolesactive'" 2>/dev/null
}

# gate_app_installed: install-gate.sh's test. Status 0 for a finished install (anything at config.php, and rolesactive
# 1), 1 for none, 2 when the database can't be read while config.php is there. For none it also says, for a stop's
# line, what is gone (GATE_GONE) and whether repair.sh can put it back with nothing lost (GATE_REPAIR, WORDS 25/26 d6):
# config.php alone (repair.sh writes it again from the deployment's settings), or the mark that install.php got to its
# end, rolesactive (repair.sh sets it again on a site the gate recorded as installed; with no record the stop and
# repair.sh name the README's steps for a first install cut before 5.0.3, GATE_REPAIR=first). Both gone, or Moodle's
# settings table gone: only a restore has the site.
# shellcheck disable=SC2034  # GATE_GONE and GATE_REPAIR are install-gate.sh's (gate_stop)
gate_app_installed() {
  local v conf=yes
  [[ -e "$MOODLE_INSTALL_PATH/config.php" || -L "$MOODLE_INSTALL_PATH/config.php" ]] || conf=no
  if ! v="$(mdl_rolesactive)"; then
    [[ "$conf" == yes ]] && return 2
    v=1 # config.php is gone, which is all the stop's line has to name; repair.sh reads the database itself
  fi
  [[ "$conf" == yes && "$v" == 1 ]] && return 0
  GATE_REPAIR=no
  if [[ "$conf" == no && "$v" == 1 ]]; then
    GATE_GONE="config.php is gone"
    GATE_REPAIR=yes
  elif [[ "$conf" == no ]]; then
    GATE_GONE="config.php and the finished install in the site's database are gone"
  elif [[ "$v" == - ]]; then
    GATE_GONE="Moodle's settings table in the site's database is gone"
  else
    GATE_GONE="the mark in the site's database that Moodle's install finished is gone"
    # repair.sh sets the mark again only on a site the gate recorded as installed (RV-MKT1 r8 m3)
    if gate_has installed; then GATE_REPAIR=yes; else GATE_REPAIR=first; fi
  fi
  return 1
}

# gate_db_empty: status 0 when the database has no mdl_ table, 1 when it has one, 2 when it can't be read.
gate_db_empty() {
  local n
  n="$(mdl_table_count)" || return 2
  [[ "$n" == 0 ]]
}

# _busy_connections: how many other connections of the site's database user are running a statement. Moodle's mysqli
# driver sends a whole install.xml as one multi-statement query, and MySQL goes on running it after the client is gone:
# a first start killed while install.xml loads leaves the server making the rest of its tables (about 20 s on a busy
# machine). Without the PROCESS privilege the user sees only its own connections; one that waits for its next
# statement (Sleep) doesn't count.
_busy_connections() {
  _mdl_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
    AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')"
}

# _wait_for_quiet_database: status 0 once no other connection of the site's database user runs a statement; status 1
# when one still does after INSTALL_REDO_WAIT seconds, 2 when the count can't be read. Logs one line when it has to wait.
_wait_for_quiet_database() {
  local end=$((SECONDS + INSTALL_REDO_WAIT)) n said=false
  while :; do
    n="$(_busy_connections 2>/dev/null)" || return 2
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

# _drop_mdl_tables: drops every table with the site's prefix. A name with anything but lower-case letters, digits and
# _ after mdl_ stops it (status 3) before anything is dropped.
_drop_mdl_tables() {
  local tables t list=""
  tables="$(_mdl_sql "SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'mdl\\_%'")" ||
    return 1
  while IFS= read -r t; do
    [[ -n "$t" ]] || continue
    [[ "$t" =~ ^mdl_[a-z0-9_]+$ ]] || return 3
    list+="${list:+, }\`$t\`"
  done <<< "$tables"
  [[ -z "$list" ]] || _mdl_sql "SET FOREIGN_KEY_CHECKS = 0; DROP TABLE IF EXISTS $list"
}

# _empty_here [KEEP]: in a volume's top folder, removes every entry but a lost+found folder of root's (not a link) and
# KEEP. rm -rf never follows a link.
_empty_here() {
  find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "${1:-lost+found}" \
    -exec rm -rf -- {} +
}

# redo_cut_install [after-ready]: for S/installing without S/installed. Logs its line (WORDS 36), waits until the
# cut-off install's statements have ended in the database, drops the site's mdl_ tables and checks that none is left,
# then empties /var/www/html (S and lost+found stay) and moodledata (lost+found stays), so that the start installs as on
# a new site. Status 1, after one line that says what is left (gate_redo_failed), when a step fails; S/installing stays
# until an install has finished, so the next start tries again. With after-ready it leaves its line out: the install
# that failed was this start's own, from the ready-made database, and the entrypoint has logged that (ready-db.sh).
redo_cut_install() {
  local n rc=0
  [[ "${1:-}" == after-ready ]] || gate_redo_line
  _wait_for_quiet_database || rc=$?
  case "$rc" in
    0) ;;
    1) gate_redo_failed "the cut install's database statements still run after $INSTALL_REDO_WAIT s"; return 1 ;;
    *) gate_redo_failed "the site's database can't be read"; return 1 ;;
  esac
  _drop_mdl_tables || rc=$?
  case "$rc" in
    0) ;;
    3) gate_redo_failed "a table in the site's database has a name the redo doesn't expect, so no table was removed"; return 1 ;;
    *) gate_redo_failed "the site's mdl_ tables couldn't all be removed"; return 1 ;;
  esac
  n="$(mdl_table_count)" || n=""
  if [[ "$n" != 0 ]]; then
    gate_redo_failed "${n:-some} of the site's mdl_ tables are still there after they were removed"
    return 1
  fi
  in_folder "$MOODLE_INSTALL_PATH" _empty_here "$INSTALL_STATE_NAME" || { gate_redo_failed "some files in $MOODLE_INSTALL_PATH couldn't be removed"; return 1; }
  in_folder "$MOODLEDATA_PATH" _empty_here || { gate_redo_failed "some files in $MOODLEDATA_PATH couldn't be removed"; return 1; }
}

# site_tree_chown: what chown -R www-data:www-data on /var/www/html did, except that the record's folder and
# everything in it stay root's. find follows no link, and chown -h changes a link itself, never what it points to, as
# chown -R did. -execdir runs chown from inside each file's own folder and hands it the bare name, as chown -R works
# from each folder it opened: with -exec, chown got paths like ./lib/a.php, and a folder on that path that www-data
# swapped for a link between find's read and chown's call sent root's chown wherever the link pointed (RV-APPS1's B1;
# tests/moodle-root-paths.test.sh's race case). -execdir starts one chown for each folder, and Moodle 5.3 has about
# 13,000, so only what isn't www-data's already is given to chown: on a site in place that is nothing. Without that
# test each start spent about 23 CPU seconds here and in the chmod below, before Apache served (D503-1350).
site_tree_chown() {
  in_folder "$MOODLE_INSTALL_PATH" find . -path "./$INSTALL_STATE_NAME" -prune -o \
    \( ! -user www-data -o ! -group www-data \) -execdir chown -h www-data:www-data -- {} +
}

# site_tree_to_www_data: site_tree_chown, then what chmod -R 755 on /var/www/html did, with the same exception. chmod
# runs as www-data once everything else is www-data's, so a link that www-data swaps in meanwhile can only lead chmod
# to www-data's own files, and without CLOUVE_OPS_PASSWORD; it runs from inside each folder too, and is given no link
# (one named on chmod's command line is followed, and chmod -R never followed one), and nothing whose mode is 755
# already (D503-1350, as above). A folder that its owner can't enter (644, 600 or 000, as a chmod -R 644 by mistake
# leaves) gets its chmod at once (\;), before find goes in: with + alone find meets it still closed, fails, and the
# start ended, where chmod -R as root had repaired it (FR5's M3). The site's own folder in such a mode is root's to
# open first, by the name ".", the folder in_folder is in. A reap follows, as after every
# step that runs as www-data.
site_tree_to_www_data() {
  local rc=0
  site_tree_chown || return 1
  in_folder "$MOODLE_INSTALL_PATH" find . -maxdepth 0 ! -perm -500 -execdir chmod 755 . \; || rc=1
  in_folder "$MOODLE_INSTALL_PATH" env -u CLOUVE_OPS_PASSWORD runuser -u www-data -- \
    find . -path "./$INSTALL_STATE_NAME" -prune -o -type d ! -perm -500 -execdir chmod 755 -- {} \; \
    -o ! -type l ! -perm 755 -execdir chmod 755 -- {} + || rc=1
  reap_www_data "chmod 755" || return 1
  return "$rc"
}

# finish_install_settings: install.php sets rolesactive to 1 and only then applies every admin setting's default, sets
# registerauth and the site's names (lib/installlib.php:484-506 in Moodle 5.3). A first install cut in between, before
# 5.0.3 (which records a running install, so a cut there is done again), is a site that Moodle and gate_app_installed
# take for installed, with none of those settings: Moodle sends its admin to a form with every setting, and code that
# reads them gets nothing. registerauth is in mdl_config on every finished install, so when it is missing
# finish-install.php does those steps again as www-data, keeping every setting that has a value, and a reap follows.
# A database that can't be read, or a script that fails, logs a warning and the start goes on: the site starts as
# before, and the next start tries again. Status 1 only when the reap fails.
finish_install_settings() {
  local n out as_www=()
  n="$(_mdl_sql "SELECT COUNT(*) FROM mdl_config WHERE name = 'registerauth'" 2>/dev/null)" || n=x
  [[ "$n" == 0 ]] && echo "[clouve-start] Moodle's first install on this volume stopped before it applied its default settings, so they are applied now; settings that have a value keep it"
  if [[ ! "$n" =~ ^[0-9]+$ ]]; then
    echo "[clouve-start] WARNING: Moodle's default settings couldn't be checked; the site starts as it is, and the next start checks again"
    return 0
  fi
  [[ "$n" == 0 ]] || return 0
  [[ "$(id -u)" != 0 ]] || as_www=(/usr/sbin/runuser -u www-data --)
  out="$(env -i PATH=/usr/local/bin:/usr/bin:/bin HOME=/var/www CLV_SITE_NAME="${MOODLE_SITE_NAME:-}" "${as_www[@]}" \
    php "${MOODLE_PACKAGE_INSTALLER:-/clouve/moodle/installer}/finish-install.php" "$MOODLE_INSTALL_PATH" 2>/dev/null)"
  reap_www_data "finish-install.php" || return 1
  if [[ "$out" == finished ]]; then
    echo "[clouve-start] Moodle's default settings are applied"
  else
    echo "[clouve-start] WARNING: Moodle's default settings couldn't be applied; the site starts without them, and the next start tries again"
  fi
}
