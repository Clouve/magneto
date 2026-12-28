# shellcheck shell=bash
# ============================================================================
# Gibbon's side of the install gate (install-gate.sh): its own test, its database check and its redo
# ============================================================================
# Before 5.0.3 the entrypoint made clouve/installed/ before it ran install.sh, and installed whenever that folder was
# missing. A first start stopped while auto.php ran (restarted past the probe's budget, evicted, out of memory) left
# config.php, part of the tables and that folder, so every later start took the site for installed; it had no admin,
# and gibbon.php sends a site whose config.php is gone to installer/install.php, Gibbon's web installer, open to anyone
# (D503-218). And clouve/ sits in www-data's top folder, so code running as www-data could remove it and have the next
# start install again over the site with the owner's password. Now install-gate.sh decides, from root's record in
# /var/www/html/.clouve-state, with these functions:
#   gate_app_installed  a finished install: config.php is a regular file that isn't empty (Gibbon's own test,
#                       Core::isInstalled) and the database holds the people auto.php adds at its end (gibbonPerson
#                       has a row). A site cut before 5.0.3 has none.
#   gate_db_empty       no gibbon table in the database.
#   redo_cut_install    for S/installing without S/installed: what the cut install made goes (every gibbon table, and
#                       everything in /var/www/html but S and lost+found), once the killed install's statements have
#                       ended in the database. Also after an install from the ready-made database that failed in this
#                       start (ready-db.sh).
# Apache never serves installer/ (apache-no-web-installer.conf, which the entrypoint puts in place at every start).
# These functions need root-paths.sh's in_folder and the DB_* settings. None of them prints anything that was in a
# file or the database.
# ============================================================================

INSTALL_STATE_NAME=.clouve-state
# How long redo_cut_install waits for the cut-off install's last statements to end in the database, in seconds.
INSTALL_REDO_WAIT=180

# _gb_sql QUERY: one query on the site's database, rows tab-separated with no header. The password goes in the
# client's environment, never on its command line.
_gb_sql() {
  MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" -N -B "$DB_NAME" -e "$1"
}

# gibbon_storable_names: the names that a first install and gibbon_finish_cut_install write, as Gibbon's tables can hold
# them (storable-name.php says why; D506-26). A name with nothing left counts as none given, so it gets the default. In
# UTF-8 only a character above U+FFFF has a byte from F0 on, so a start without one in its names runs nothing here. If
# PHP fails, the name stays as it came.
gibbon_storable_names() {
  local n v LC_ALL=C
  for n in GIBBON_TITLE GIBBON_FIRSTNAME GIBBON_LASTNAME GIBBON_SYSTEM_NAME GIBBON_ORGANISATION_NAME \
    GIBBON_ORGANISATION_INITIALS; do
    [[ "${!n:-}" == *[$'\xf0'-$'\xff']* ]] || continue
    v="$(php -n "$GIBBON_PACKAGE_INSTALLER/storable-name.php" < <(printf '%s' "${!n}"))" || continue
    export "$n=$v"
  done
}

# gibbon_table_count: how many tables and views named gibbon... the database has; status 1 when it can't be read.
gibbon_table_count() {
  local n
  n="$(_gb_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'gibbon%'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

# gibbon_people: how many rows gibbonPerson has (0 when the table isn't there); status 1 when it can't be read.
gibbon_people() {
  local n
  n="$(_gb_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'gibbonPerson'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  [[ "$n" == 0 ]] && { echo 0; return 0; }
  n="$(_gb_sql "SELECT COUNT(*) FROM gibbonPerson" 2>/dev/null)" || return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

_config_here() { [[ -f config.php && ! -L config.php && -s config.php ]]; }

# gate_app_installed: install-gate.sh's test. Status 0 for a finished install, 1 for none, 2 when the database can't
# be read while config.php is there. For none it also says, for a stop's line, what is gone (GATE_GONE) and whether
# repair.sh can put it back with nothing lost (GATE_REPAIR, WORDS 25/26 d6): config.php alone (repair.sh writes it
# again from the deployment's settings). People gone from the database: only a restore has them.
# shellcheck disable=SC2034  # GATE_GONE and GATE_REPAIR are install-gate.sh's (gate_stop)
gate_app_installed() {
  local n conf=yes
  in_folder "$GIBBON_INSTALL_PATH" _config_here 2>/dev/null || conf=no
  if ! n="$(gibbon_people)"; then
    [[ "$conf" == yes ]] && return 2
    n=1 # config.php is gone, which is all the stop's line has to name; repair.sh reads the database itself
  fi
  [[ "$conf" == yes && "$n" != 0 ]] && return 0
  GATE_REPAIR=no
  if [[ "$conf" == no && "$n" != 0 ]]; then
    GATE_GONE="config.php is gone or empty"
    GATE_REPAIR=yes
  elif [[ "$conf" == no ]]; then
    GATE_GONE="config.php and the people in the site's database are gone"
  else
    GATE_GONE="the people in the site's database are gone"
  fi
  return 1
}

# --- a first install before 5.0.3 cut inside auto.php (D503-275) ---------------------------------------------------
# auto.php makes the admin (createUser, gibbonPerson 1), then makes them teaching staff (gibbonStaff), then writes the
# install's settings (InstallController::parsePostInstallSettings, one UPDATE each). Gibbon's own test passes once the
# admin is there, so a first install before 5.0.3 cut between those steps left a site that serves with the admin not
# staff and the settings as gibbon.sql ships them, and nothing said so; and install.sh's school-year.sh, which runs
# after auto.php, never ran, so the school years were gibbon.sql's (2025-2026 Current). gate_decide runs
# gibbon_finish_cut_install (GATE_BEFORE_RECORD) right before it records a site it didn't install, and records the site
# only when it returns 0 (D503-920). Its sign is below. It does what auto.php and school-year.sh didn't, through the
# mysql client, with nothing of the site's, in one transaction: the staff row; each setting that still holds
# gibbon.sql's value gets the value auto.php writes from this start's settings (with auto.php's defaults), and a setting
# the school has changed keeps its value; and the school years are set from today's date, as school-year.sh sets them,
# while they are still exactly gibbon.sql's and no student is enrolled (D503-921). Years the school has changed, or a
# school with students enrolled, keep theirs, and the start says so: Gibbon's year rollover moves a school on. The
# Moodle integration's views come later in the same start, from the entrypoint's block, which runs at every start
# while its marker is missing.

# _gb_sql_in: the SQL on stdin, on the site's database, rows tab-separated with no header; nothing on the command line
# but the connection.
_gb_sql_in() {
  MYSQL_PWD="$DB_PASSWORD" mysql --skip-ssl -h "$DB_HOST" -u "$DB_USER" -N -B "$DB_NAME"
}
# _gb_shipped_school_years: the school years the package's gibbon.sql ships, one per line in sequenceNumber order, tab
# separated as `mysql -N -B` prints gibbonSchoolYearID, name, status, sequenceNumber, firstDay and lastDay; status 1
# when gibbon.sql has none in the form it expects.
_gb_shipped_school_years() {
  local f="$GIBBON_PACKAGE_PATH/gibbon.sql" line rows="" at=no
  # shellcheck disable=SC2016  # the backticks are gibbon.sql's, read as they are
  local head='INSERT INTO `gibbonSchoolYear` (`gibbonSchoolYearID`, `name`, `status`, `sequenceNumber`, `firstDay`, `lastDay`) VALUES'
  local re="^\(([0-9]+), '([0-9]{4}-[0-9]{4})', '(Past|Current|Upcoming)', ([0-9]+), '([0-9]{4}-[0-9]{2}-[0-9]{2})', '([0-9]{4}-[0-9]{2}-[0-9]{2})'\)([,;])$"
  [[ -f "$f" && -r "$f" ]] || return 1
  while IFS= read -r line; do
    if [[ "$at" == no ]]; then
      [[ "$line" == "$head" ]] && at=yes
      continue
    fi
    [[ "$line" =~ $re ]] || return 1
    rows+="$((10#${BASH_REMATCH[1]}))"$'\t'"${BASH_REMATCH[2]}"$'\t'"${BASH_REMATCH[3]}"$'\t'"$((10#${BASH_REMATCH[4]}))"
    rows+=$'\t'"${BASH_REMATCH[5]}"$'\t'"${BASH_REMATCH[6]}"$'\n'
    if [[ "${BASH_REMATCH[7]}" == ';' ]]; then
      at=end
      break
    fi
  done < "$f"
  [[ "$at" == end ]] || return 1
  LC_ALL=C sort -t $'\t' -k4,4n <<< "${rows%$'\n'}"
}
# _gb_q TEXT: TEXT as a MySQL string literal.
_gb_q() {
  local t="${1//\\/\\\\}"
  printf "'%s'" "${t//\'/\'\'}"
}
# gibbon_finish_cut_install: status 0 when the site needs nothing or got it, 1 with one line when it can't tell or
# can't write: the start ends there, before the gate records the site, and the next start tries again.
# The one sign a cut leaves (D503-892): the admin is there and System's registerGibbonSupport still has gibbon.sql's
# empty value. auto.php writes Y or N there, as the last System setting, after the admin's staff row and the settings
# before it, and no page of Gibbon's changes it (only the installer names it; Gibbon 23 added it, and every Clouve site
# was installed on 30.0.01 or later). So a finished site never has it empty, whatever its school changed since (a staff
# row removed, a setting set back to gibbon.sql's value), and a cut anywhere from the admin to that setting has it
# empty. A cut between it and Finance's email, the one statement after it, isn't seen.
gibbon_finish_cut_install() {
  local signs sets="" person cut n i done=()
  # The settings auto.php writes after the admin, four fields each: scope, name, gibbon.sql's value, auto.php's value.
  local -a set=(
    System absolutePath '' /var/www/html
    System systemName Gibbon "${GIBBON_SYSTEM_NAME:-Gibbon}"
    System organisationName '' "${GIBBON_ORGANISATION_NAME:-Gibbon}"
    System organisationNameShort '' "${GIBBON_ORGANISATION_INITIALS:-Gibbon}"
    System organisationEmail '' "${GIBBON_EMAIL:-}"
    System organisationHR 0000000001 1
    System currency 'USD $' "${GIBBON_CURRENCY:-USD \$}"
    System country '' "${GIBBON_COUNTRY:-United States}"
    System timezone Asia/Hong_Kong "${GIBBON_TIMEZONE:-America/Los_Angeles}"
    System installType Production "${GIBBON_INSTALL_TYPE:-Production}"
    System statsCollection Y N
    System cuttingEdgeCode N ''
    System registerGibbonSupport '' N
    Finance email '' "${GIBBON_EMAIL:-}"
  )
  if ! signs="$(_gb_sql_in 2>/dev/null <<'SQL'
SELECT (SELECT COUNT(*) FROM gibbonPerson WHERE gibbonPersonID = 1),
  (SELECT COUNT(*) FROM gibbonSetting WHERE scope = 'System' AND name = 'registerGibbonSupport' AND value = '');
SQL
  )" || [[ ! "$signs" =~ ^[0-9]+$'\t'[0-9]+$ ]]; then
    echo "[clouve-start] ERROR: this start can't read whether Gibbon's first install finished, so it ends here. Nothing was changed, and the next start checks again." >&2
    return 1
  fi
  read -r person cut <<< "$signs"
  # No admin: the gate's own test decides. registerGibbonSupport written: a finished install.
  [[ "$person" == 0 || "$cut" == 0 ]] && return 0
  # The school years (D503-921), in the finish's transaction: as school-year.sh sets them from today's date, while they
  # are still exactly gibbon.sql's and no student is enrolled. gibbonSchoolYearID is ZEROFILL, so MySQL prints 025 for
  # 25: the IDs are compared as numbers, as gibbon.sql's are read.
  # "Left as they are" is an answer read from both sides, never what a failed tool leaves: a read, gibbon.sql's rows
  # or a command that fails ends the start, and every pipe runs with pipefail (D503-937).
  local years last enrolled shipped have today plan years_sql="" kept=no
  if ! years="$(_gb_sql_in 2>/dev/null <<'SQL'
SELECT gibbonSchoolYearID, name, status, sequenceNumber, firstDay, lastDay FROM gibbonSchoolYear ORDER BY sequenceNumber;
SELECT 'enrolled', COUNT(*) FROM gibbonStudentEnrolment;
SQL
  )"; then
    echo "[clouve-start] ERROR: this start can't read whether Gibbon's first install finished, so it ends here. Nothing was changed, and the next start checks again." >&2
    return 1
  fi
  last="${years##*$'\n'}"
  if [[ ! "$last" =~ ^enrolled$'\t'([0-9]+)$ ]]; then
    echo "[clouve-start] ERROR: this start can't read whether Gibbon's first install finished, so it ends here. Nothing was changed, and the next start checks again." >&2
    return 1
  fi
  enrolled="${BASH_REMATCH[1]}"
  if ! shipped="$(_gb_shipped_school_years)" || [[ -z "$shipped" ]] ||
    ! have="$(set -o pipefail; sed '$d' <<< "$years" | awk -F '\t' -v OFS='\t' '{ $1 += 0; print }' | LC_ALL=C sort -t $'\t' -k4,4n)"; then
    echo "[clouve-start] ERROR: Gibbon's first install, before 5.0.3, was cut before it finished, and this start couldn't finish it, so it ends here. Nothing was changed, and the next start tries again." >&2
    return 1
  fi
  if [[ "$enrolled" == 0 && "$have" == "$shipped" ]]; then
    today="$(TZ="${GIBBON_TIMEZONE:-America/Los_Angeles}" date +%F)"
    # shellcheck source=school-year.sh
    if ! years_sql="$(set -o pipefail; . "$GIBBON_PACKAGE_INSTALLER/school-year.sh" &&
      plan="$(school_year_plan "$today" <<< "$shipped")" && school_year_sql <<< "$plan" |
      grep -vxE 'START TRANSACTION;|COMMIT;')" || [[ -z "$years_sql" ]] || [[ ! "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      echo "[clouve-start] ERROR: Gibbon's first install, before 5.0.3, was cut before it finished, and this start couldn't finish it, so it ends here. Nothing was changed, and the next start tries again." >&2
      return 1
    fi
  else
    kept=yes
  fi
  for ((i = 0; i < ${#set[@]}; i += 4)); do
    [[ "${set[i + 2]}" == "${set[i + 3]}" ]] && continue
    sets+="UPDATE gibbonSetting SET value = $(_gb_q "${set[i + 3]}") WHERE scope = $(_gb_q "${set[i]}") AND \
name = $(_gb_q "${set[i + 1]}") AND value = $(_gb_q "${set[i + 2]}");
SELECT ROW_COUNT();
"
  done
  # Gibbon's own connection runs with sql_mode '' (src/Database/MySqlConnector.php), so its INSERT INTO gibbonStaff,
  # which names two columns, fills the table's other NOT NULL columns (jobTitle, biography and the rest) with empty
  # values. The same insert under MySQL's default strict mode fails, so this session takes Gibbon's mode too.
  if ! n="$(_gb_sql_in 2>/dev/null <<SQL
SET SESSION sql_mode = '';
START TRANSACTION;
INSERT INTO gibbonStaff (gibbonPersonID, type) SELECT 1, 'Teaching' FROM DUAL
  WHERE EXISTS (SELECT 1 FROM gibbonPerson WHERE gibbonPersonID = 1)
  AND NOT EXISTS (SELECT 1 FROM gibbonStaff WHERE gibbonPersonID = 1);
SELECT ROW_COUNT();
$sets
$years_sql
COMMIT;
SQL
  )"; then
    echo "[clouve-start] ERROR: Gibbon's first install, before 5.0.3, was cut before it finished, and this start couldn't finish it, so it ends here. Nothing was changed, and the next start tries again." >&2
    return 1
  fi
  [[ "$(head -n 1 <<< "$n")" == 1 ]] && done+=("the admin is a teaching staff member now")
  n="$(tail -n +2 <<< "$n" | awk '{ s += $1 } END { print s + 0 }')"
  [[ "$n" == 0 ]] || done+=("$n of the install's settings still had the values Gibbon ships with and now have the install's")
  [[ -z "$years_sql" ]] || done+=("the school years were set from today's date, as a first install sets them")
  if [[ ${#done[@]} -gt 0 ]]; then
    local IFS=';'
    echo "[clouve-start] Gibbon's first install, before 5.0.3, was cut before it finished, so this start finished it: ${done[*]}." | sed 's/;/; /g'
  fi
  if [[ "$kept" == yes ]]; then
    echo "[clouve-start] Gibbon's school years were left as they are: they aren't the ones Gibbon ships with, or students are enrolled already. The school moves to a new year with Gibbon's year rollover."
  fi
  return 0
}

# gate_db_empty: status 0 when the database has no gibbon table, 1 when it has one, 2 when it can't be read.
gate_db_empty() {
  local n
  n="$(gibbon_table_count)" || return 2
  [[ "$n" == 0 ]]
}

# _gb_busy_connections: how many other connections of the site's database user are running a statement. A statement
# goes on in MySQL after the client that sent it is killed. Without the PROCESS privilege the user sees only its own
# connections; one that waits for its next statement (Sleep) doesn't count.
_gb_busy_connections() {
  _gb_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
    AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')"
}

# _gb_wait_for_quiet_database: status 0 once no other connection of the site's database user runs a statement;
# status 1 when one still does after INSTALL_REDO_WAIT seconds, 2 when the count can't be read.
_gb_wait_for_quiet_database() {
  local end=$((SECONDS + INSTALL_REDO_WAIT)) n said=false
  while :; do
    n="$(_gb_busy_connections 2>/dev/null)" || return 2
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

# _gb_drop_tables: drops every table and view named gibbon... A name with anything but letters, digits and _ after
# gibbon stops it (status 3) before anything is dropped.
_gb_drop_tables() {
  local rows t kind tables="" views=""
  rows="$(_gb_sql "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'gibbon%'")" ||
    return 1
  while IFS=$'\t' read -r t kind; do
    [[ -n "$t" ]] || continue
    [[ "$t" =~ ^gibbon[A-Za-z0-9_]*$ ]] || return 3
    if [[ "$kind" == VIEW ]]; then views+="${views:+, }\`$t\`"; else tables+="${tables:+, }\`$t\`"; fi
  done <<< "$rows"
  if [[ -n "$views" ]]; then _gb_sql "DROP VIEW IF EXISTS $views" || return 1; fi
  if [[ -n "$tables" ]]; then _gb_sql "SET FOREIGN_KEY_CHECKS = 0; DROP TABLE IF EXISTS $tables" || return 1; fi
}

# _gb_empty_here: in the site's top folder, removes every entry but a lost+found folder of root's (not a link) and S.
# rm -rf never follows a link.
_gb_empty_here() {
  find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$INSTALL_STATE_NAME" \
    -exec rm -rf -- {} +
}

# redo_cut_install [after-ready]: for S/installing without S/installed. Logs its line (WORDS 36), waits until the
# cut-off install's statements have ended in the database, drops the gibbon tables and checks that none is left, then
# empties /var/www/html (S and lost+found stay), so that the start installs as on a new site. Status 1, after one line
# that says what is left (gate_redo_failed), when a step fails; S/installing stays until an install has finished, so
# the next start tries again. With after-ready it leaves its line out: the install that failed was this start's own,
# from the ready-made database, and the entrypoint has logged that (ready-db.sh).
redo_cut_install() {
  local n rc=0
  [[ "${1:-}" == after-ready ]] || gate_redo_line
  _gb_wait_for_quiet_database || rc=$?
  case "$rc" in
    0) ;;
    1) gate_redo_failed "the cut install's database statements still run after $INSTALL_REDO_WAIT s"; return 1 ;;
    *) gate_redo_failed "the site's database can't be read"; return 1 ;;
  esac
  _gb_drop_tables || rc=$?
  case "$rc" in
    0) ;;
    3) gate_redo_failed "a table in the site's database has a name the redo doesn't expect, so no table was removed"; return 1 ;;
    *) gate_redo_failed "the site's gibbon tables couldn't all be removed"; return 1 ;;
  esac
  n="$(gibbon_table_count)" || n=""
  if [[ "$n" != 0 ]]; then
    gate_redo_failed "${n:-some} of the site's gibbon tables are still there after they were removed"
    return 1
  fi
  in_folder "$GIBBON_INSTALL_PATH" _gb_empty_here || { gate_redo_failed "some files in $GIBBON_INSTALL_PATH couldn't be removed"; return 1; }
}

# no_web_installer: Apache never serves installer/: gibbon.php sends every page of a site without config.php to
# installer/install.php, Gibbon's web installer, which lets anyone choose the database and the admin. The image installs
# with auto.php from the command line, so nothing needs the web installer. Root's file, put in place at every start.
no_web_installer() {
  install -m 644 -o root -g root "$GIBBON_PACKAGE_INSTALLER/apache-no-web-installer.conf" \
    /etc/apache2/conf-enabled/clouve-no-web-installer.conf
}
