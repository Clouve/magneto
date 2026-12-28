# shellcheck shell=bash
# ============================================================================
# Moodle's ready-made database (release 5.0.6; tests/moodle-ready-db.test.sh)
# ============================================================================
# Moodle's installer makes 499 tables, one after the other, and writes some 12,000 rows one by one. On the listing's
# MySQL (0.5 CPU) that takes most of a first install. moodle-ready.sql.gz, beside this file, holds the same tables and
# rows as they are right after Moodle's own install.php, so they load in a fraction of the time. No value of a site's
# own is in it: a marker (READY_DB_MARK) or nothing stands in its place, and ready-site.php, run once after the load,
# has Moodle's own functions make it (the README, "The ready-made database").
# moodle-ready.json is its record: Moodle's release, the MySQL series and the collation it was made on, the versions
# hash of the code it was made from, how many tables and rows it has, and its SHA-256. apps/moodle/ready-db/make.sh
# writes both.
#
# entrypoint.sh and install.sh source this file. It only defines functions:
#   ready_db_usable  whether this start may install from the file. It only reads. A no is one line with the reason, and
#                    then Moodle's own installer makes the database, as before 5.0.6.
#   ready_db_load    loads the file and counts what is there.
#   ready_db_checked after ready-site.php: whether every site's own value was made.
# Only a site's first try at its install uses the file. An upgrade, a restore, a clone, a restart and an install that is
# done again after a cut one never do.
# They need the DB_* settings, with the password in DB_PASSWORD, a shell variable that isn't exported.
# ============================================================================

READY_DB_FILE="$(dirname -- "${BASH_SOURCE[0]}")/moodle-ready.sql.gz"
READY_DB_RECORD="$(dirname -- "${BASH_SOURCE[0]}")/moodle-ready.json"
# What stands in the file for a value of a site's own (make.sh writes it, ready-site.php replaces it).
READY_DB_MARK=CLOUVE-PER-SITE
# The most seconds that each step of an install from the file may take (config.php, the load, ready-site.php, the check
# after it). A step that hangs then ends in Moodle's own installer, well inside the set-up's limit.
READY_DB_STEP_LIMIT=300
# How many clients load it side by side: MySQL waits for the disk after each table.
READY_DB_CLIENTS=3

# _ready_db_field KEY: KEY's value in the record, which make.sh writes with one key on each line; nothing when it isn't
# there.
_ready_db_field() {
  sed -n 's/^  "'"$1"'": "\([^"\\]*\)",\{0,1\}$/\1/p' "$READY_DB_RECORD" 2> /dev/null
}

# _ready_db_sum FILE: FILE's SHA-256, or nothing.
_ready_db_sum() {
  local sum
  sum="$({ sha256sum < "$1"; } 2> /dev/null)" || return 0
  echo "${sum%% *}"
}

# _ready_db_source MOODLE: the versions hash of the Moodle code in that folder, by Moodle's own function: every
# component with its version. An installed site keeps it in mdl_config (allversionshash), and Moodle asks for an upgrade
# when the two differ. It loads only the image's own copy of Moodle, with no site, no config.php and no database.
_ready_db_source() {
  # shellcheck disable=SC2016  # PHP code
  php -r '
    foreach (["MOODLE_INTERNAL", "CLI_SCRIPT", "CACHE_DISABLE_ALL", "IGNORE_COMPONENT_CACHE"] as $name) { define($name, true); }
    define("PHPUNIT_TEST", false);
    $CFG = new stdClass();
    $CFG->root = $argv[1];
    $CFG->dirroot = "$CFG->root/public";
    $CFG->libdir = "$CFG->dirroot/lib";
    $CFG->admin = "admin";
    $CFG->debugdeveloper = false;
    require "$CFG->libdir/classes/component.php";
    \core\component::register_autoloader();
    require_once "$CFG->libdir/setuplib.php";
    require_once "$CFG->libdir/moodlelib.php";
    echo \core\component::get_all_versions_hash(), "\n";
  ' -- "$1" < /dev/null 2> /dev/null
}

# _ready_db_client PARENT [OPTIONS...]: turns the process that calls it into the mysql client on the site's database, so
# call it in one of its own, with & or in $( ). PARENT is the shell that started that process. The password is never on a
# command line, and only mysql has it in its environment: the last sh reads it from descriptor 3 just before it turns into
# mysql, so the timeout around it never holds it. It gets READY_DB_STEP_LIMIT seconds, and under ready_db_load what is
# left of the load's (load_end).
# No client outlives PARENT, whatever ends that: the set-up's limit ends install.sh first and may not reach the clients
# after it, and they would go on writing to a site whose start has stopped. So the kernel ends timeout with PARENT, and
# mysql with timeout (--pdeathsig, which a process keeps through exec and doesn't hand to its children). A parent that was
# gone before that was set sends no signal, so sh then checks that it is still there.
# The client doesn't connect again after a lost connection: it turns that off itself when its input isn't a terminal.
_ready_db_client() {
  # shellcheck disable=SC2016  # for sh
  local parent="$1" left="$READY_DB_STEP_LIMIT" tied=(setpriv --pdeathsig KILL sh -c '[ "$PPID" = "$0" ] || exit 1; exec "$@"')
  shift
  [[ -z "${load_end:-}" ]] || left=$((load_end - SECONDS))
  # timeout takes 0 for no limit.
  ((left > 0)) || left=1
  # shellcheck disable=SC2016  # for sh
  exec "${tied[@]}" "$parent" timeout -k 10 "$left" \
    "${tied[@]}" "$BASHPID" sh -c 'IFS= read -r MYSQL_PWD <&3 && export MYSQL_PWD && exec mysql "$@" 3<&-' mysql \
    --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$@" "$DB_NAME" 3< <(printf '%s\n' "$DB_PASSWORD")
}

# _ready_db_no REASON: the line of a start that doesn't use the file. Status 1.
_ready_db_no() {
  echo "[clouve-start] Moodle's ready-made database isn't used: $1. Moodle's own installer makes the database."
  return 1
}

# ready_db_usable: status 0 when this start may install from the file: the switch isn't off, the gate decided a first
# install and not a redo, the site's address starts with https://, the file is whole and was made from this image's
# Moodle, and the database is empty, of the series the file was made on and of its collation. A check that can't get
# its answer is a no. It needs GATE_DECISION and install-record.sh's gate_db_empty.
# CLOUVE_READY_DATABASE=off is the switch. false, no and 0 are off too: YAML can turn a bare off into false.
# https: Moodle turns its web services and mobile app on in a new site only when the address starts with https://, and
# the file was made at such an address. It asks for exactly these letters, so this does too.
ready_db_usable() {
  local me="$BASHPID" want got version collation empty=0
  case "${CLOUVE_READY_DATABASE:-}" in
    [Oo][Ff][Ff] | [Ff][Aa][Ll][Ss][Ee] | [Nn][Oo] | 0)
      _ready_db_no "CLOUVE_READY_DATABASE is $CLOUVE_READY_DATABASE"
      return
      ;;
  esac
  if [[ "${GATE_DECISION:-}" != install ]]; then
    _ready_db_no "an earlier try at this install was cut off"
    return
  fi
  if [[ "${MOODLE_URL:-}" != https://* ]]; then
    _ready_db_no "the site's address doesn't start with https://"
    return
  fi
  if [[ ! -s "$READY_DB_FILE" || ! -s "$READY_DB_RECORD" ]]; then
    _ready_db_no "this image has no such file, or no record of it"
    return
  fi
  want="$(_ready_db_field app) $(_ready_db_field version)"
  if [[ "$want" != "moodle $MOODLE_RELEASE" ]]; then
    _ready_db_no "it was made for ${want/#moodle /Moodle }, and this is Moodle $MOODLE_RELEASE"
    return
  fi
  want="$(_ready_db_field source)"
  if [[ -z "$want" || "$(_ready_db_source "$MOODLE_PACKAGE_PATH")" != "$want" ]]; then
    _ready_db_no "it wasn't made from this image's Moodle code"
    return
  fi
  want="$(_ready_db_field sha256)"
  if [[ -z "$want" || "$(_ready_db_sum "$READY_DB_FILE")" != "$want" ]]; then
    _ready_db_no "the file isn't the one its record names"
    return
  fi
  got="$(_ready_db_client "$me" -N -B -e 'SELECT VERSION(), @@collation_database' 2> /dev/null)" || got=""
  read -r version collation <<< "$got"
  if [[ ! "$version" =~ ^([0-9]+\.[0-9]+)\. ]]; then
    _ready_db_no "the database server's version can't be read"
    return
  fi
  want="$(_ready_db_field mysql)"
  if [[ "${BASH_REMATCH[1]}" != "$want" ]]; then
    _ready_db_no "it was made on MySQL $want, and the database server is $version"
    return
  fi
  want="$(_ready_db_field collation)"
  if [[ "$collation" != "$want" ]]; then
    _ready_db_no "its tables have the collation $want, and the database has $collation"
    return
  fi
  gate_db_empty || empty=$?
  case "$empty" in
    0) return 0 ;;
    1) _ready_db_no "the database has an mdl_ table already" ;;
    *) _ready_db_no "the database can't be read" ;;
  esac
}

# _ready_db_part K: what the K-th of the READY_DB_CLIENTS clients loads: the file's settings, and every table whose turn
# it is, with its rows. The file has one statement on each line but for the table definitions.
_ready_db_part() {
  gzip -dc -- "$READY_DB_FILE" | awk -v k="$1" -v n="$READY_DB_CLIENTS" '
    /^CREATE TABLE / { mine = (tables++ % n == k); part[$3] = mine }
    /^INSERT INTO / { mine = part[$3] }
    /^SET / { mine = 1 }
    mine'
}

# _ready_db_count: how many mdl_ tables the database has and how many rows they hold, with a tab between. When a client
# fails, its status: 124 or 137 when the load's time ended it.
_ready_db_count() {
  local me="$BASHPID" names t sql=""
  names="$(_ready_db_client "$me" -N -B -e "SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'mdl\\_%'")" ||
    return
  while IFS= read -r t; do
    [[ "$t" =~ ^mdl_[a-z0-9_]+$ ]] || return 1
    sql+="${sql:+ UNION ALL }SELECT COUNT(*) AS n FROM \`$t\`"
  done <<< "$names"
  names="$(_ready_db_client "$me" -N -B -e "SELECT COUNT(*), SUM(n) FROM ($sql) AS c")" || return
  echo "$names"
}

# ready_db_load: loads the file into the site's database. Several clients load it side by side, each its own tables:
# MySQL waits for the disk after each table, so that takes less than half the time on the listing's size. Every client is
# waited for, whatever the others did, so none still runs when this returns, and none outlives this shell
# (_ready_db_client).
# What unzips the file for a client ends with it. Status 0 only when all of it went in: every client ended well within its
# limit, and the database has as many tables and rows as the record says. That count also finds a file that was cut short.
# Each statement is its own transaction. So a client that vanishes with its node leaves no lock behind for the redo's DROP
# TABLE to wait on, and MySQL drops its connection after a minute (the file sets wait_timeout). A load that failed can
# leave some tables with their rows, some empty and some missing. The file drops nothing, so a table that is there already
# ends the load, and nothing is written over it.
ready_db_load() {
  local me="$BASHPID" load_end=$((SECONDS + READY_DB_STEP_LIMIT)) k rc=0 client_rc pids=() want got
  echo "Loading the ready-made database ..."
  for ((k = 0; k < READY_DB_CLIENTS; k++)); do
    _ready_db_client "$me" < <(_ready_db_part "$k") &
    pids+=("$!")
  done
  for k in "${pids[@]}"; do
    client_rc=0
    wait "$k" || client_rc=$?
    [[ "$rc" != 0 ]] || rc="$client_rc"
  done
  case "$rc" in
    0) ;;
    124 | 137) echo "✗ Error: the ready-made database didn't load within $READY_DB_STEP_LIMIT s" >&2 ;;
    *) echo "✗ Error: the ready-made database didn't load (status $rc)" >&2 ;;
  esac
  [[ "$rc" == 0 ]] || return "$rc"
  want="$(_ready_db_field tables) tables and $(_ready_db_field rows) rows"
  got="$(_ready_db_count)" || rc=$?
  case "$rc" in
    0) ;;
    124 | 137) echo "✗ Error: the ready-made database couldn't be counted in time: its load and the count have $READY_DB_STEP_LIMIT s together" >&2 ;;
    *) echo "✗ Error: the ready-made database couldn't be counted (status $rc)" >&2 ;;
  esac
  [[ "$rc" == 0 ]] || return 1
  got="${got%%$'\t'*} tables and ${got##*$'\t'} rows"
  if [[ "$got" != "$want" ]]; then
    echo "✗ Error: the ready-made database didn't load whole: it has $want, and $got are there" >&2
    return 1
  fi
  echo "Loaded the ready-made database: $got."
}

# _ready_db_marks: how many lines of a dump of the whole database hold the marker. Status 0 only when all of it was
# read: grep ends with 1 when it found nothing, and anything else is an error or a find.
_ready_db_marks() {
  local n rc
  n="$(MYSQL_PWD="$DB_PASSWORD" timeout -k 10 "$READY_DB_STEP_LIMIT" mysqldump --skip-ssl -h "$DB_HOST" -u "$DB_USER" \
    --no-tablespaces --single-transaction --no-create-info --default-character-set=utf8mb4 "$DB_NAME" 2> /dev/null |
    grep -acF -- "$READY_DB_MARK"; echo "${PIPESTATUS[*]}")"
  rc="${n##*$'\n'}" n="${n%$'\n'*}"
  [[ "$rc" == "0 0" || "$rc" == "0 1" ]] || return 1
  echo "$n"
}

# ready_db_checked MOODLEDATA: after ready-site.php, as root, which doesn't take that script's word for it: the marker is
# nowhere in the database or in a file of moodledata, the site has an identifier of its own, and Moodle counts as
# installed. Status 1, after one line that says which of them isn't so. It needs as_site_user (site-user.sh).
# The identifier has Moodle's 32 letters and digits first. The search in moodledata follows no link, reads no pipe and
# leaves out lost+found, which is the disk's own and which only root can read.
ready_db_checked() {
  local me="$BASHPID" n got rc=0
  n="$(_ready_db_marks)" || n=unreadable
  if [[ "$n" != 0 ]]; then
    echo "✗ Error: the new site's database couldn't be checked, or still has a value that isn't the site's own ($n)" >&2
    return 1
  fi
  got="$(_ready_db_client "$me" -N -B -e "SELECT CONCAT(
    (SELECT COUNT(*) FROM mdl_config WHERE name = 'rolesactive' AND value = '1'),
    (SELECT COUNT(*) FROM mdl_config WHERE name = 'siteidentifier' AND REGEXP_LIKE(value, '^[0-9A-Za-z]{32}')))" 2> /dev/null)" || got=""
  if [[ "$got" != 11 ]]; then
    echo "✗ Error: the new site has no identifier of its own, or Moodle doesn't count as installed (${got:-unreadable})" >&2
    return 1
  fi
  as_site_user timeout -k 10 "$READY_DB_STEP_LIMIT" grep -rqaF -D skip --exclude-dir=lost+found -- "$READY_DB_MARK" "$1" < /dev/null 2> /dev/null || rc=$?
  if [[ "$rc" != 1 ]]; then
    echo "✗ Error: the new site's files couldn't be checked, or one has a value that isn't the site's own ($rc)" >&2
    return 1
  fi
}
