# shellcheck shell=bash
# ============================================================================
# Nextcloud's side of the install gate (install-gate.sh): its own test, its database check and its redo
# ============================================================================
# Up to 5.0.2 a start installed Nextcloud whenever the volume had no version.php. A first start cut off after the
# official entrypoint copied version.php (the pod restarted past the probe's budget, evicted or out of memory) left a
# site that never became ready, and every later start took it for installed; one cut before the install's own first
# step served Nextcloud's web installer inside the namespace (D503-217, RD-KIT6 m1). Now install-gate.sh decides, from
# root's record in /var/www/html/_oc_upgrade, with these functions:
#   gate_app_installed  Nextcloud's own test: version.php is a regular file on the volume, and config.php says
#                       'installed' => true. config.php is www-data's code, so it is read as text, as www-data, never
#                       through a link, and never included by root.
#   gate_db_empty       no table with Nextcloud's prefix (oc_) in the database.
#   nc_redo_cut_install for S/installing without S/installed: what the cut install made goes (the oc_ tables once the
#                       killed install's statements have ended, then everything on the volume but S and lost+found,
#                       removed as www-data), and the start installs as on a new volume. Valkey holds nothing of it
#                       (memory only, save "").
#   nc_long_start       whether the set-up page goes up right away, before the database answers and the gate decides
#                       (D506-12).
#   nc_move_old_record  whether the record is still where images before 5.0.6 kept it, in .clouve-state: then it moves to
#                       _oc_upgrade, before anything reads it (D506-120).
# The start's root passes leave S alone: nc_claim_new_volume changes the top folder alone, and the official
# entrypoint's copy (rsync --delete as root) skips it through /upgrade.exclude, which the image's build extends.
# The database calls run a fixed PHP program as root, with the password on its stdin ($db_password, the entrypoint's
# copy; NEXTCLOUD_DB_PASSWORD is out of the environment by then). None of these functions prints anything that was in
# a file or the database.
# ============================================================================

# The record's folder S. The other images call it .clouve-state, and up to 5.0.5 this one did too. But Nextcloud's own check
# of its files (occ integrity:check-core, the admin's overview, a daily job) reads every folder in /var/www/html as
# www-data and ends with an exception at one that it can't open, so it never named a changed file (D506-120). It leaves
# out a few top folders by name (lib/private/IntegrityCheck/Iterator/ExcludeFoldersByPathFilterIterator.php), and of
# those, _oc_upgrade is the one that nothing in Nextcloud writes, reads or removes: it was the old ownCloud updater's.
# tests/nextcloud-record.test.sh runs the check in the image.
# shellcheck disable=SC2034  # install-gate.sh's, which is sourced before this file
GATE_STATE_NAME=_oc_upgrade
NC_OLD_STATE_NAME=.clouve-state
# How long the redo waits for the cut-off install's last statements to end in the database, in seconds.
INSTALL_REDO_WAIT=180
NC_PREFIX=oc_
NC_ROOT=/var/www/html
NC_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# The PHP program of nc_sql: the password on stdin, each argument one statement in one connection, the last
# statement's rows tab-separated on stdout, PDO's message (never its trace) on stderr.
IFS= read -r -d '' NC_SQL_PHP <<'PHP' || :
$password = (string) stream_get_contents(STDIN);
if (substr($password, -1) === "\n") {
    $password = substr($password, 0, -1);
}
try {
    $db = new PDO("mysql:host=" . getenv('NEXTCLOUD_DB_HOST') . ";dbname=" . getenv('NEXTCLOUD_DB_NAME'),
        getenv('NEXTCLOUD_DB_USER'), $password, [PDO::ATTR_TIMEOUT => 5, PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
    $st = null;
    foreach (array_slice($argv, 1) as $sql) {
        $st = $db->query($sql);
    }
    if ($st !== null && $st->columnCount() > 0) {
        foreach ($st->fetchAll(PDO::FETCH_NUM) as $row) {
            echo implode("\t", $row), "\n";
        }
    }
} catch (Throwable $e) {
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(1);
}
PHP

# nc_sql STATEMENT...: the statements on the site's database, in one connection, bounded to 30 s. No variable whose
# name holds PASSWORD, SECRET or TOKEN reaches php.
nc_sql() {
  timeout 30 env -u NEXTCLOUD_DB_PASSWORD -u NEXTCLOUD_ADMIN_PASSWORD -u MYSQL_PASSWORD -u CLOUVE_OPS_PASSWORD \
    php -d display_errors=stderr -r "$NC_SQL_PHP" -- "$@" < <(printf '%s\n' "${db_password:-}")
}

# _nc_like: Nextcloud's prefix as a LIKE pattern for every table that starts with it (_ escaped).
_nc_like() { printf '%s\n' "${NC_PREFIX//_/\\\\_}%"; }

# nc_table_count: how many oc_ tables the database has; status 1 when it can't be read.
nc_table_count() {
  local n
  n="$(nc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_nc_like)'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

# nc_www_read FILE: FILE's first MiB, read as www-data with no environment, never through a link and never waiting on
# a pipe; status 1 when it can't be read (gone, a link, not a regular file).
nc_www_read() {
  # shellcheck disable=SC2016  # $1 is for the inner sh
  env -i PATH="$NC_PATH" HOME=/var/www setpriv --reuid=www-data --regid=www-data --init-groups -- \
    sh -c '[ -f "$1" ] && [ ! -L "$1" ] && exec dd if="$1" iflag=nofollow,nonblock bs=1048576 count=1 status=none' _ "$1" 2>/dev/null
}

# nc_has_version_php: status 0 when the volume's version.php is a regular file (not a link).
nc_has_version_php() {
  env -i PATH="$NC_PATH" setpriv --reuid=www-data --regid=www-data --init-groups -- \
    test -f "$NC_ROOT/version.php" -a ! -L "$NC_ROOT/version.php" 2>/dev/null
}

# nc_config_state: "installed" when config.php says 'installed' => true, "uninstalled" when config.php is there and
# doesn't, "gone" when there is no config.php (or it is a link, or not a regular file).
nc_config_state() {
  local text
  if ! text="$(nc_www_read "$NC_ROOT/config/config.php")"; then
    echo gone
  elif grep -qE "^[[:space:]]*'installed'[[:space:]]*=>[[:space:]]*true[[:space:]]*," <<< "$text"; then
    echo installed
  else
    echo uninstalled
  fi
}

# nc_version_of FILE: the version string a version.php names ($OC_VersionString), read as text as www-data; nothing
# when it names none.
nc_version_of() {
  local v
  v="$(nc_www_read "$1" | sed -n "s/^\$OC_VersionString = '\([0-9A-Za-z. -]*\)';.*/\1/p")"
  [[ "$v" =~ ^[0-9]+(\.[0-9]+){1,3}([\ .-][A-Za-z0-9]+)?$ ]] && printf '%s\n' "$v"
  return 0
}

# gate_app_installed: install-gate.sh's test. Status 0 for a finished install (version.php, and config.php's
# 'installed' => true), 1 for none. It needs no database, so it never answers 2. For none it also says, for a stop's
# line, what is gone (WORDS 25: version.php; the installed setting in config.php, ownCloud's words, RD-KIT6 m1) and
# whether support's repair.sh can put it back with nothing lost (GATE_REPAIR): first on a site with no record (its
# first install may have been cut before 5.0.3, before or after config.php was written: the README's steps); yes on a
# site the gate recorded as installed whose config.php is there (repair.sh puts version.php back from the image when
# config.php names the image's version, and the installed line); no when config.php is gone from a recorded site,
# which took the instance's secret and password salt with it.
# shellcheck disable=SC2034  # GATE_GONE and GATE_REPAIR are install-gate.sh's (gate_stop)
gate_app_installed() {
  local version=yes config
  nc_has_version_php || version=no
  config="$(nc_config_state)"
  [[ "$version" == yes && "$config" == installed ]] && return 0
  case "$version:$config" in
    no:installed) GATE_GONE="version.php is gone" ;;
    yes:uninstalled) GATE_GONE="the installed setting in config.php is gone" ;;
    no:uninstalled) GATE_GONE="version.php and the installed setting in config.php are gone" ;;
    yes:gone) GATE_GONE="config.php is gone" ;;
    *) GATE_GONE="version.php and config.php are gone" ;;
  esac
  if ! gate_has installed; then
    GATE_REPAIR=first
  elif [[ "$config" == gone ]]; then
    GATE_REPAIR=no
  else
    GATE_REPAIR=yes
  fi
  return 1
}

# gate_db_empty: status 0 when the database has no oc_ table, 1 when it has one, 2 when it can't be read.
gate_db_empty() {
  local n
  n="$(nc_table_count)" || return 2
  [[ "$n" == 0 ]]
}

# _nc_busy_connections: how many other connections of the site's database user are running a statement (MySQL goes
# on running a killed client's statement; without the PROCESS privilege the user sees only its own connections).
_nc_busy_connections() {
  nc_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
    AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')"
}

# _nc_wait_for_quiet_database: status 0 once no other connection of the user runs a statement; 1 when one still does
# after INSTALL_REDO_WAIT seconds, 2 when the count can't be read. Logs one line when it has to wait.
_nc_wait_for_quiet_database() {
  local end=$((SECONDS + INSTALL_REDO_WAIT)) n said=false
  while :; do
    n="$(_nc_busy_connections 2>/dev/null)" || return 2
    [[ "$n" =~ ^[0-9]+$ ]] || return 2
    [[ "$n" == 0 ]] && return 0
    if [[ "$said" == false ]]; then
      gate_redo_waiting "$n" "$INSTALL_REDO_WAIT"
      said=true
    fi
    ((SECONDS < end)) || return 1
    sleep 2
  done
}

# _nc_drop_tables: drops every table (and view) with Nextcloud's prefix. A name with anything but letters, digits and
# _ stops it (status 3) before anything is dropped.
_nc_drop_tables() {
  local rows t kind tables="" views=""
  rows="$(nc_sql "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_nc_like)'")" ||
    return 1
  while IFS=$'\t' read -r t kind; do
    [[ -n "$t" ]] || continue
    [[ "$t" == "$NC_PREFIX"* && "$t" =~ ^[A-Za-z0-9_]+$ ]] || return 3
    if [[ "$kind" == VIEW ]]; then views+="${views:+, }\`$t\`"; else tables+="${tables:+, }\`$t\`"; fi
  done <<< "$rows"
  if [[ -n "$views" ]]; then nc_sql "DROP VIEW IF EXISTS $views" > /dev/null || return 1; fi
  if [[ -n "$tables" ]]; then nc_sql "SET FOREIGN_KEY_CHECKS = 0" "DROP TABLE IF EXISTS $tables" > /dev/null || return 1; fi
}

# _nc_empty_as_www_data: from inside /var/www/html, removes every entry but a lost+found folder of root's and S, as
# www-data with an empty environment (design-kit 14.2's redo step 3): www-data owns all that the cut install made (the
# official entrypoint's copy gives every file to www-data), and root follows no link. Then, as root, status 0 only when
# nothing else is left.
_nc_empty_as_www_data() {
  env -i PATH="$NC_PATH" HOME=/var/www setpriv --reuid=www-data --regid=www-data --init-groups -- \
    find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$GATE_STATE_NAME" \
    -exec rm -rf -- {} + 2>/dev/null
  [[ -z "$(_gate_other_entry "$GATE_TOP")" ]]
}

# nc_redo_cut_install: for S/installing without S/installed. Logs its line (WORDS 36), waits until the cut install's
# statements have ended in the database, drops the oc_ tables and checks that none is left, then empties the volume (S
# and lost+found stay), so that the start installs as on a new site. Status 1, after one line that says what is left
# (gate_redo_failed), when a step fails; S/installing stays until an install has finished, so the next start tries
# again.
nc_redo_cut_install() {
  local n rc=0
  gate_redo_line
  _nc_wait_for_quiet_database || rc=$?
  case "$rc" in
    0) ;;
    1) gate_redo_failed "the cut install's database statements still run after $INSTALL_REDO_WAIT s"; return 1 ;;
    *) gate_redo_failed "the site's database can't be read"; return 1 ;;
  esac
  _nc_drop_tables || rc=$?
  case "$rc" in
    0) ;;
    3) gate_redo_failed "a table in the site's database has a name the redo doesn't expect, so no table was removed"; return 1 ;;
    *) gate_redo_failed "the site's oc_ tables couldn't all be removed"; return 1 ;;
  esac
  n="$(nc_table_count)" || n=""
  if [[ "$n" != 0 ]]; then
    gate_redo_failed "${n:-some} of the site's oc_ tables are still there after they were removed"
    return 1
  fi
  if ! _gate_in "$NC_ROOT" _nc_empty_as_www_data; then
    gate_redo_failed "some files in $NC_ROOT couldn't be removed"
    return 1
  fi
}

# nc_long_start: status 0 when the set-up page has to be on port 80 from the start's first moment. Two reasons:
#   - healthcheck.sh passes already, from what an earlier start or the AI Assistant left: a stop's note, a first install
#     that was cut off, a restore that was cut off;
#   - this start installs Nextcloud (no version.php on the volume) or upgrades it (another version.php than the
#     image's), and the check passes while it does.
# It reads files only, so it needs no database. What only occ can tell, steps that an earlier start left undone on this
# image's version, the before-starting hook finds, and asks for the page then (nc_ask_for_page in lib.sh). A plain
# restart of an installed site is none of these, and shows no page.
nc_long_start() {
  if gate_has needs-attention; then return 0; fi
  if gate_has installing && ! gate_has installed; then return 0; fi
  if nc_marker_trusted "$(nc_marker_path restore)"; then return 0; fi
  nc_has_version_php || return 0
  ! cmp -s -- "$NC_ROOT/version.php" /usr/src/nextcloud/version.php
}

# _nc_record_has FOLDER NAME: gate_has for the record in FOLDER, one of the two names.
_nc_record_has() { GATE_STATE_NAME="$1" gate_has "$2"; }

# _nc_record_copy FROM TO NAME: NAME of the record in FROM, written into the one in TO as the gate writes (a new file
# renamed over it, each side from inside its checked folder).
_nc_record_copy() {
  _gate_in "$GATE_TOP/$1" _gate_read_here "$3" | _gate_in "$GATE_TOP/$2" _gate_write_here "$3"
}

# _nc_record_take_in NAME: from inside one record, the other one, NAME beside it, goes into it as .older, with one rename.
_nc_record_take_in() { _gate_dir_ok && rm -rf -- .older && mv -T -- "../$1" .older; }

_nc_record_drop_older() { _gate_dir_ok && rm -rf -- .older; }

# _nc_record_join: both folders are there, so an image from before 5.0.6 ran after one from 5.0.6 on and began a record of
# its own. Sets NC_RECORD_LAST to the one that was written last, which counts (with the same time on both it is
# .clouve-state, which only such an older image writes); the other one goes into it. That start saw no record, so what
# it wrote may be less than the other one says: a stop leaves its note and nothing else. So where the last one says
# neither installed nor installing, it takes that from the other first, with the time in it (installed alone when both
# are there, as gate_decide reads them), and last-good when it has none. A note counts only in the last one.
_nc_record_join() {
  local other="$NC_OLD_STATE_NAME" name=""
  NC_RECORD_LAST="$GATE_STATE_NAME"
  if [[ ! "$GATE_TOP/$GATE_STATE_NAME" -nt "$GATE_TOP/$NC_OLD_STATE_NAME" ]]; then
    NC_RECORD_LAST="$NC_OLD_STATE_NAME"
    other="$GATE_STATE_NAME"
  fi
  if ! _nc_record_has "$NC_RECORD_LAST" last-good && _nc_record_has "$other" last-good; then
    _nc_record_copy "$other" "$NC_RECORD_LAST" last-good || return 1
  fi
  if ! _nc_record_has "$NC_RECORD_LAST" installed && ! _nc_record_has "$NC_RECORD_LAST" installing; then
    if _nc_record_has "$other" installed; then name=installed
    elif _nc_record_has "$other" installing; then name=installing; fi
    [[ -z "$name" ]] || _nc_record_copy "$other" "$NC_RECORD_LAST" "$name" || return 1
  fi
  _gate_in "$GATE_TOP/$NC_RECORD_LAST" _nc_record_take_in "$other"
}

# nc_move_old_record: the record of an image from before 5.0.6 moves from .clouve-state to _oc_upgrade, before anything
# reads it. Only a folder of root's with mode 700 moves, with one rename in /var/www/html; anything else at either name is
# moved aside, unread, as at every start (gate_vet). Every step is one rename, and the folder that a step takes away is
# whole in the other one by then, so a start that is cut off at any moment loses nothing: the next one goes on from what
# it finds, and removes what a cut one left inside. Status 1, with one line, when a step fails: the start has to end there,
# since the gate would find no record. On a volume with no .clouve-state it moves nothing.
nc_move_old_record() {
  local from="$GATE_TOP/$NC_OLD_STATE_NAME" to="$GATE_TOP/$GATE_STATE_NAME"
  if [[ ! -e "$from" && ! -L "$from" ]]; then
    _gate_in "$to" _nc_record_drop_older 2>/dev/null || :
    return 0
  fi
  GATE_STATE_NAME="$NC_OLD_STATE_NAME" gate_vet || return 1
  [[ -e "$from" ]] || return 0
  gate_vet || return 1
  NC_RECORD_LAST="$NC_OLD_STATE_NAME"
  if { [[ ! -e "$to" ]] || _nc_record_join; } &&
    { [[ "$NC_RECORD_LAST" == "$GATE_STATE_NAME" ]] ||
      _gate_in "$GATE_TOP" mv -T -- "$NC_OLD_STATE_NAME" "$GATE_STATE_NAME"; } &&
    _gate_in "$to" _nc_record_drop_older; then
    echo "[clouve-start] Moved the record of Nextcloud's install from $from to $to, which" \
      "Nextcloud's own integrity check leaves out"
    return 0
  fi
  echo "[clouve-start] ERROR: can't move the record of Nextcloud's install from $from to $to, so the start ends" \
    "here. Nothing on the site was changed, and the next start tries again." >&2
  return 1
}
