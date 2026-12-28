# shellcheck shell=bash
# ============================================================================
# Gibbon's ready-made database (release 5.0.6; tests/gibbon-ready-db.test.sh)
# ============================================================================
# Gibbon's installer makes its database from gibbon.sql: 208 tables, then 414 ALTER TABLE statements that rebuild them.
# On the listing's MySQL (0.5 CPU) that takes most of a first install. gibbon-ready.sql.gz, beside this file, holds the
# same tables and rows with those changes already in the table definitions. Making the database this way, auto.php
# included, takes about a tenth of the time.
# gibbon.sql is the same for every site, and so is this file: nothing in it is a site's own (the README, "The ready-made
# database"). auto.php makes everything that is.
# gibbon-ready.json is its record: the Gibbon version, the MySQL series it was made on, the SHA-256 of the gibbon.sql it
# was made from, the SHA-256 of the file, and how many tables and rows it has. apps/gibbon/ready-db/make.sh writes both.
#
# entrypoint.sh and install.sh source this file. It only defines functions:
#   ready_db_usable  whether this start may install from the file. It only reads. A no is one line with the reason, and
#                    then Gibbon's own installer makes the database, as before 5.0.6.
#   ready_db_load    loads the file.
# Only a site's first try at its install uses the file. An upgrade, a restore, a clone, a restart and an install that is
# done again after a cut one never do.
# ============================================================================

READY_DB_FILE="$(dirname -- "${BASH_SOURCE[0]}")/gibbon-ready.sql.gz"
READY_DB_RECORD="$(dirname -- "${BASH_SOURCE[0]}")/gibbon-ready.json"
# The most seconds that each step of an install from the file may take: the load with its count, auto.php, the school
# years. A step that hangs then ends in Gibbon's own installer, well inside the set-up's limit.
READY_DB_STEP_LIMIT=300
# How many clients load it side by side. Three took 7 to 9 s where one took 16 to 19, at the listing's limits.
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

# _ready_db_no REASON: the line of a start that doesn't use the file. Status 1.
_ready_db_no() {
  echo "[clouve-start] Gibbon's ready-made database isn't used: $1. Gibbon's own installer makes the database."
  return 1
}

# ready_db_usable: status 0 when this start may install from the file: the switch isn't off, the gate decided a first
# install and not a redo, no demo data is asked for, the file is whole and was made for this image's Gibbon from this
# image's gibbon.sql, and the database is empty and of the series the file was made on. A check that can't get its
# answer is a no. It needs GATE_DECISION and install-record.sh's _gb_sql and gate_db_empty.
# CLOUVE_READY_DATABASE=off is the switch. false, no and 0 are off too: YAML can turn a bare off into false.
ready_db_usable() {
  local want got empty=0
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
  if [[ "${DEMO_DATA:-}" == Y ]]; then
    _ready_db_no "DEMO_DATA is Y"
    return
  fi
  if [[ ! -s "$READY_DB_FILE" || ! -s "$READY_DB_RECORD" ]]; then
    _ready_db_no "this image has no such file, or no record of it"
    return
  fi
  want="$(_ready_db_field app) $(_ready_db_field version)"
  if [[ "$want" != "gibbon $GIBBON_VERSION" ]]; then
    _ready_db_no "it was made for ${want/#gibbon /Gibbon }, and this is Gibbon $GIBBON_VERSION"
    return
  fi
  want="$(_ready_db_field source)"
  if [[ -z "$want" || "$(_ready_db_sum "$GIBBON_PACKAGE_PATH/gibbon.sql")" != "$want" ]]; then
    _ready_db_no "it wasn't made from this image's gibbon.sql"
    return
  fi
  want="$(_ready_db_field sha256)"
  if [[ -z "$want" || "$(_ready_db_sum "$READY_DB_FILE")" != "$want" ]]; then
    _ready_db_no "the file isn't the one its record names"
    return
  fi
  if ! got="$(_gb_sql "SELECT VERSION()" 2> /dev/null)" || [[ ! "$got" =~ ^([0-9]+\.[0-9]+)\. ]]; then
    _ready_db_no "the database server's version can't be read"
    return
  fi
  want="$(_ready_db_field mysql)"
  if [[ "${BASH_REMATCH[1]}" != "$want" ]]; then
    _ready_db_no "it was made on MySQL $want, and the database server is $got"
    return
  fi
  gate_db_empty || empty=$?
  case "$empty" in
    0) return 0 ;;
    1) _ready_db_no "the database has a gibbon table already" ;;
    *) _ready_db_no "the database can't be read" ;;
  esac
}

# _ready_db_client PARENT [OPTIONS...]: turns the process that calls it into the mysql client on the site's database, so
# call it in one of its own, with & or in $( ). PARENT is the shell that started that process. It connects as _gb_sql
# does: the password in its environment, never on its command line. What starts it (timeout, setpriv, sh) lives as long
# or shows for a moment, so it gets no password: the last sh reads it from file descriptor 3, for mysql alone.
# It gets what is left of the load's time (load_end, ready_db_load's).
# No client outlives PARENT, whatever ends that: the set-up's limit ends install.sh first and may not reach the clients
# after it, and they would go on writing to a site whose start has stopped. So the kernel ends timeout with PARENT, and
# mysql with timeout (--pdeathsig, which a process keeps through exec and doesn't hand to its children). A parent that was
# gone before that was set sends no signal, so sh then checks that it is still there.
# When MySQL goes away under it, the client ends with an error: it never connects again while it reads from a pipe or
# runs one statement.
_ready_db_client() {
  # shellcheck disable=SC2016  # for sh
  local parent="$1" left=$((load_end - SECONDS)) tied=(setpriv --pdeathsig KILL sh -c '[ "$PPID" = "$0" ] || exit 1; exec "$@"')
  shift
  # timeout takes 0 for no limit.
  ((left > 0)) || left=1
  # shellcheck disable=SC2016  # for sh
  exec "${tied[@]}" "$parent" timeout -k 10 "$left" \
    "${tied[@]}" "$BASHPID" sh -c 'IFS= read -r MYSQL_PWD <&3 && export MYSQL_PWD && exec mysql "$@" 3<&-' mysql \
    --skip-ssl -h "$DB_HOST" -u "$DB_USER" "$@" "$DB_NAME" 3< <(printf '%s\n' "$DB_PASSWORD")
}

# _ready_db_part K: what the K-th of the READY_DB_CLIENTS clients loads: the file's settings, and every table whose turn
# it is, with its rows. The file has one statement on each line but for the table definitions.
_ready_db_part() {
  gzip -dc -- "$READY_DB_FILE" | awk -v k="$1" -v n="$READY_DB_CLIENTS" '
    /^SET / { mine = 1 }
    /^CREATE TABLE / { mine = (tables++ % n == k); part[$3] = mine }
    /^INSERT INTO / { mine = part[$3] }
    mine'
}

# _ready_db_count: how many gibbon tables the database has and how many rows they hold, with a tab between. When a client
# fails, its status: 124 or 137 when the load's time ended it.
_ready_db_count() {
  local me="$BASHPID" names t sql=""
  names="$(_ready_db_client "$me" -N -B -e "SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE 'gibbon%'")" ||
    return
  while IFS= read -r t; do
    [[ "$t" =~ ^gibbon[A-Za-z0-9_]*$ ]] || return 1
    sql+="${sql:+ UNION ALL }SELECT COUNT(*) AS n FROM \`$t\`"
  done <<< "$names"
  names="$(_ready_db_client "$me" -N -B -e "SELECT COUNT(*), SUM(n) FROM ($sql) AS c")" || return
  echo "$names"
}

# ready_db_load: loads the file into the site's database. Several clients load it side by side, each its own tables:
# MySQL waits for the disk after each table, so that takes half the time on the listing's size. Every client is waited
# for, whatever the others did, so none still runs when this returns, and none outlives this shell (_ready_db_client).
# What unzips the file for a client ends with it. Status 0 only when all of it went in: every client ended well within its
# limit, and the database has as many tables and rows as the record says. That count also finds a file that was cut short.
# The clients and the count share one limit, READY_DB_STEP_LIMIT seconds from the start of the load.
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
