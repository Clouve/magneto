#!/bin/bash
# Shared shell functions of the SuiteCRM image: logging, versions, the memory limit and Apache's worker limit,
# the new-disk claim, the database (an options file, never a command line), the state folder and the upgrade's
# state file, the install stamp, the stand-in for the health check, and the test-only pause.
#
# Source this file, don't run it. It defines functions and variables and changes no shell option. entrypoint.sh,
# install.sh, upgrade.sh, loops.sh and release-scheduler.sh source it.
#
# Three rules run through all of it:
#   - SuiteCRM's whole tree is www-data's, tmp/ included. Whatever writes there, or runs SuiteCRM's PHP or a
#     file www-data can write, runs as www-data (sc_as_www). Root reads text only. Root itself changes the tree
#     in two places, both in upgrade.sh: it renames the customer's upload folders out of SuiteCRM's reach and
#     back, and a way back removes the upgraded code as root, so that a file of root's can't stop it.
#   - Root's own files are the state folder (tmp/clouve-backup), the install stamp and /run/clouve. www-data
#     owns tmp/, so it can rename the state folder and put another in its place at any moment, also between a
#     check of root's and the use that relies on it. Root therefore reads and writes the state folder's files
#     only from inside the folder, once it checked that this is the real folder of root's that nobody else can
#     write in (sc_in_state), and only by relative names. It deletes and changes owners in the install the same
#     way, from inside the folder it checked (sc_in_dir). Anything else at the state folder's name is moved
#     aside by the entrypoint, never adopted and never removed (sc_state_dir_vet).
#   - No password is on a command line, in the log or in a file others can read. The database clients get an
#     options file of mode 600 in /run/clouve, and PHP reads the environment. The one client that runs as
#     www-data, the way back's, gets a copy that www-data may read (sc_db_cnf_www): www-data knows the password
#     already.

SC_ROOT=/var/www/html
SC_PACKAGE=/clouve/suitecrm/app
SC_INSTALLER=/clouve/suitecrm/installer
SC_RUN=/run/clouve
SC_DB_CNF=$SC_RUN/db.cnf
# The database password alone, beside SC_DB_CNF and removed with it (root's, mode 600): sc_db_password's last source.
SC_DB_PW_FILE=$SC_RUN/db-password
SC_STATE_DIR=$SC_ROOT/tmp/clouve-backup
SC_STATE=$SC_STATE_DIR/state
# What else the state folder holds, each a plain file of root's unless it says otherwise:
#   aside/               a folder: the customer's upload folders while SuiteCRM's first upgrade command runs
#   upgrade-failed       why the upgrade failed twice (with phase=failed in the state file)
#   upgrade-skipped      why the last start did not try an upgrade
#   scheduler-held       while it exists the scheduler runs no job (the AI Assistant's restore writes it)
#   restore-in-progress  the AI Assistant's restore is under way: a start waits and neither loop runs
#   loops-paused         staff's own pause for both loops
#   installing           a first install began and hasn't finished (the UTC time)
#   installed            a first install finished here, or a start found the site installed (the UTC time)
#   last-good            the last start that found the site installed (the UTC time)
#   needs-attention      why the container waits and starts no SuiteCRM, for the AI Assistant, which can't read
#                        the container's log (sc_attention_write). It is there only while the entrypoint waits.
SC_ASIDE=$SC_STATE_DIR/aside
SC_ATTENTION=$SC_STATE_DIR/needs-attention
SC_SKIPPED=$SC_STATE_DIR/upgrade-skipped
SC_SCHEDULER_HELD=$SC_STATE_DIR/scheduler-held
SC_RESTORE_MARKER=$SC_STATE_DIR/restore-in-progress
SC_LOOPS_PAUSED=$SC_STATE_DIR/loops-paused
SC_INSTALL_STAMP=$SC_ROOT/.clouve-install-in-progress
# Which page the stand-in shows (standin-router.php reads these two).
SC_STANDIN_RESTORING=/run/clouve-suitecrm-restoring
SC_STANDIN_ATTENTION=/run/clouve-suitecrm-attention
SC_STANDIN_ASSISTANT=/run/clouve-suitecrm-assistant

# signal_line and signal_start come from installer/clouve-signal.sh, next to this file (D503-570). The entrypoint sources
# it first and starts the writer; a script that sources only this file gets signal_line here.
# shellcheck source=clouve-signal.sh
declare -F signal_line > /dev/null || . "${BASH_SOURCE[0]%/*}/clouve-signal.sh"
# The install gate (release 5.0.3), the file the other images share, byte for byte. "the install gate" below fits it to
# this image's state folder.
# shellcheck source=install-gate.sh
. "${BASH_SOURCE[0]%/*}/install-gate.sh"

# sc_log MSG...: "[suitecrm] MSG" on this shell's stdout, which is the container's stderr once signal_start has run.
# sc_warn and sc_err write to stderr. sc_signal MSG...: "[suitecrm] MSG" as a signal line, on the container's stdout
# (signal_line): the wait line that Clouve's site-stopped alert counts.
sc_log() { local IFS=' '; printf '[suitecrm] %s\n' "$*"; }
sc_signal() { local IFS=' '; signal_line "[suitecrm] $*"; }
sc_warn() { local IFS=' '; printf '[suitecrm] WARNING: %s\n' "$*" >&2; }
sc_err() { local IFS=' '; printf '[suitecrm] ERROR: %s\n' "$*" >&2; }

# sc_as_www COMMAND...: runs a command as www-data, the owner of the install tree. A subshell takes every exported
# variable but PATH, HOME, LANG and SC_WWW_NAMES out of its environment and execs setpriv, which becomes the command
# itself, so there is no process in between: the exit status and any signal are the command's own. No password
# reaches a www-data step through its environment, whoever runs the script, and no value goes on a command line,
# which every process can read (release 5.0.3, the design's section 1). A step that needs a password gets it on its
# stdin.
SC_WWW_NAMES=(DATABASE_HOST DATABASE_PORT DATABASE_NAME DATABASE_USER SUITECRM_URL SUITECRM_ADMIN_USER CLV_SC_DEMO_DATA)
sc_as_www() (
    _sc_keep=" PATH HOME LANG ${SC_WWW_NAMES[*]} "
    while IFS= read -r _sc_name; do
        case "$_sc_keep" in *" $_sc_name "*) ;; *) unset "$_sc_name" 2> /dev/null ;; esac
    done < <(compgen -e)
    exec setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"
)

# sc_db_password: prints the database password, with no newline: the entrypoint's own copy (SC_DB_PW, a shell
# variable it never exports), else DATABASE_PASSWORD (a script run by hand with docker exec has it), else
# SC_DB_PW_FILE (a job the entrypoint started). Status 1 when none has it.
sc_db_password() {
    if [ -n "${SC_DB_PW+set}" ]; then
        printf '%s' "$SC_DB_PW"
    elif [ -n "${DATABASE_PASSWORD+set}" ]; then
        printf '%s' "$DATABASE_PASSWORD"
    elif [ -f "$SC_DB_PW_FILE" ] && [ ! -L "$SC_DB_PW_FILE" ]; then
        cat -- "$SC_DB_PW_FILE"
    else
        return 1
    fi
}

# sc_sleep SECONDS: sleeps as a background command and waits for it, so that a signal the script has a trap for
# ends the wait at once. Bash runs a trap only between two commands.
sc_sleep() {
    sleep "$1" &
    wait "$!" 2>/dev/null
}

# sc_pause STEP: test-only. CLOUVE_TEST_PAUSE holds "step:seconds" pairs, separated by commas, and the script
# sleeps that long when it reaches a named step. The tests use it to kill the container at a known point and to
# make an upgrade outlast the health check's deadline. Nothing sets it in a deployment, and unset it does
# nothing.
sc_pause() {
    local step=$1 item seconds
    [ -n "${CLOUVE_TEST_PAUSE:-}" ] || return 0
    local IFS=,
    for item in $CLOUVE_TEST_PAUSE; do
        [ "${item%%:*}" = "$step" ] || continue
        seconds=${item#*:}
        case $seconds in '' | *[!0-9]*) continue ;; esac
        sc_log "test pause at $step for $seconds s"
        sc_sleep "$seconds"
    done
}

# --- versions ---------------------------------------------------------------------------------------------------

# sc_is_version TEXT: succeeds for a plain version such as 8.10.2.
sc_is_version() { [[ "$1" =~ ^[0-9]{1,5}(\.[0-9]{1,5}){1,3}$ ]]; }

# sc_read_version FILE: the version in FILE (its first line, blanks removed), or nothing when FILE is not a plain
# file or holds something else.
sc_read_version() {
    local file=$1 line=''
    [ -f "$file" ] && [ ! -L "$file" ] || return 0
    IFS= read -r -n 40 line < "$file" 2>/dev/null || :
    line=${line//[[:space:]]/}
    if sc_is_version "$line"; then printf '%s\n' "$line"; fi
}

# sc_version_cmp A B: prints lt, eq or gt.
sc_version_cmp() {
    if [ "$1" = "$2" ]; then
        echo eq
    elif [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; then
        echo lt
    else
        echo gt
    fi
}

# sc_image_version: SuiteCRM's version in this image. sc_image_build: this image's build id.
sc_image_version() { sc_read_version "$SC_PACKAGE/VERSION"; }
sc_image_build() {
    local build=''
    IFS= read -r -n 64 build < /clouve/suitecrm/BUILD 2>/dev/null || :
    printf '%s\n' "${build:-unknown}"
}

# sc_code_present: succeeds when the volume holds SuiteCRM's code, or part of it.
sc_code_present() {
    [ -e "$SC_ROOT/VERSION" ] || [ -e "$SC_ROOT/bin/console" ] || [ -e "$SC_ROOT/public/index.php" ] ||
        [ -e "$SC_ROOT/vendor" ] || [ -e "$SC_ROOT/public/legacy" ]
}

# sc_symfony_cache_drop: removes SuiteCRM's compiled cache (cache/prod and what else is in cache/), as www-data.
# The next console command or request compiles it again from the files on the volume. This is used instead of
# bin/console cache:clear wherever the cache has to be rebuilt for certain: cache:clear rebuilds nothing when
# the compiled container's file was written in the same second the command started (it takes the cache for one
# it has just built), so a change to a settings file made a moment earlier would not be compiled in. A cache
# that is a link becomes a real folder: find would not look behind the link, and the cache it points at would
# stay. Status 1 when something is left in cache/, with the first path that is left on standard output.
sc_symfony_cache_drop() {
    # shellcheck disable=SC2016  # $1 is for the inner bash
    sc_as_www bash -c '
        cd "$1" || exit 1
        if [ -L cache ] || { [ -e cache ] && [ ! -d cache ]; }; then rm -f -- cache || { echo cache; exit 1; }; fi
        mkdir -p cache || { echo cache; exit 1; }
        find cache -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2> /dev/null
        left=$(find cache -mindepth 1 -print -quit 2> /dev/null)
        if [ -n "$left" ]; then printf "%s\n" "$left"; exit 1; fi' _ "$SC_ROOT"
}

# --- memory and Apache's worker limit ------------------------------------------------------------------------------

# sc_memory_limit_mb: the container's memory limit in MB, or nothing when it has none. cgroup v2 keeps it in
# memory.max ("max" means none), cgroup v1 in memory/memory.limit_in_bytes (2^60 or more means none).
# SC_CGROUP_ROOT is for tests.
sc_memory_limit_mb() {
    local root=${SC_CGROUP_ROOT:-/sys/fs/cgroup} file value unlimited=1152921504606846976
    if [ -r "$root/memory.max" ]; then
        file=$root/memory.max
    elif [ -r "$root/memory/memory.limit_in_bytes" ]; then
        file=$root/memory/memory.limit_in_bytes
    else
        return 0
    fi
    value=$(cat "$file" 2>/dev/null) || return 0
    case $value in '' | *[!0-9]*) return 0 ;; esac
    if ! [ "$value" -lt "$unlimited" ] 2>/dev/null; then return 0; fi
    printf '%s\n' "$((10#$value / 1048576))"
}

# sc_apache_workers MEM_MB: Apache's MaxRequestWorkers for the memory limit. One worker holds 75 to 90 MB, and
# 450 MB stay free for the scheduler, the Messenger worker (256 MB at most), Apache's parent and sshd. So it is
# (limit - 450) / 90, at least 4 and at most 150: 6 at the Customer Kit's 1 GB, 17 at 2 GB. No limit gives
# Apache's own default of 150.
sc_apache_workers() {
    local mem=${1-} workers
    case $mem in '' | *[!0-9]*) echo 150; return 0 ;; esac
    [ "${#mem}" -le 9 ] || { echo 150; return 0; }
    workers=$(((10#$mem - 450) / 90))
    if [ "$workers" -lt 4 ]; then workers=4; fi
    if [ "$workers" -gt 150 ]; then workers=150; fi
    echo "$workers"
}

# --- the volume ---------------------------------------------------------------------------------------------------

# sc_claim_new_volume [DIR]: a new cluster disk's top folder is root's, mode 755, with lost+found in it, and
# www-data could make nothing there. When DIR (default the install root) is a folder of root's, it becomes
# www-data's. Only the folder itself changes, never anything in it, and a folder that already belongs to someone
# else is left as it is, so a working install is never touched. Status 1 when it could not be changed.
sc_claim_new_volume() {
    local dir=${1:-$SC_ROOT}
    if [ -L "$dir" ] || [ ! -d "$dir" ] || [ "$(stat -c %u -- "$dir" 2>/dev/null)" != 0 ]; then
        return 0
    fi
    if chown -h www-data:www-data -- "$dir"; then
        sc_log "$dir was root's, as on a new disk, so it is now www-data's"
        return 0
    fi
    sc_err "could not give $dir to www-data"
    return 1
}

# --- the database -------------------------------------------------------------------------------------------------

# sc_db_cnf: writes the options file the database clients read (host, port, user, password), mode 600, in
# /run/clouve, which only root can enter. The password is quoted the way an options file wants it.
sc_db_cnf() {
    local value password
    install -d -m 700 "$SC_RUN" || return 1
    password=$(sc_db_password) || return 1
    (
        umask 077
        value=${password//\\/\\\\}
        value=${value//\"/\\\"}
        printf '[client]\nhost=%s\nport=%s\nuser=%s\npassword="%s"\n' \
            "$DATABASE_HOST" "${DATABASE_PORT:-3306}" "$DATABASE_USER" "$value" > "$SC_DB_CNF"
        printf '%s' "$password" > "$SC_DB_PW_FILE.new" && mv -f -- "$SC_DB_PW_FILE.new" "$SC_DB_PW_FILE"
    ) || return 1
    chmod 600 "$SC_DB_CNF" "$SC_DB_PW_FILE"
}

# sc_db_cnf_www: the options file for a database client that runs as www-data: SC_WWW_CNF, a copy of SC_DB_CNF
# that www-data may read (root's, group www-data, mode 640), in a folder root makes under /run (mode 750). The way
# back loads a dump with it, so that the client has no more power than SuiteCRM's own code: a client runs the
# client commands it finds in its input (system, for one) as its own user. sc_db_cnf_www_drop removes it.
SC_RUN_WWW=/run/clouve-www
SC_WWW_CNF=$SC_RUN_WWW/db.cnf
sc_db_cnf_www() {
    install -d -m 750 -o root -g www-data "$SC_RUN_WWW" || return 1
    ( umask 027; cat -- "$SC_DB_CNF" > "$SC_WWW_CNF.new" ) && chgrp www-data "$SC_WWW_CNF.new" &&
        chmod 640 "$SC_WWW_CNF.new" && mv -f -- "$SC_WWW_CNF.new" "$SC_WWW_CNF"
}
sc_db_cnf_www_drop() { rm -rf -- "$SC_RUN_WWW"; }

# What holds the owner's and the database's password in clear text while SuiteCRM's installer runs: the settings file it
# writes and reads, public/legacy/config_si.php, and PHP's session. Both are in SC_RUN_INSTALL, a folder of www-data's (mode
# 700) that goes with the container, so neither is ever on the volume, whatever cuts the install off (release 5.0.6, D506-47).
# The installer writes config_si.php through the link that sc_install_secrets_ready leaves in its place: Symfony's dumpFile
# follows one, its temporary file included. But SuiteCRM gives dumpFile the name alone, and for a link it wants a whole path
# (it fails with 'The base path "." is not an absolute path'). So while the installer runs, SuiteCRM's file that writes it
# names the whole path. The image's build checks that the line is there to change (Dockerfile). sc_install_secrets_drop
# removes the folder and the link, and puts the package's own file back.
# sc_install_secrets_sweep is for a start: an image from before 5.0.6 leaves the file on the volume when its install is cut
# off. It goes wherever one is left. A link of that name goes too and is never followed, and a container that is started
# again still has its /run.
SC_RUN_INSTALL=/run/clouve-install
SC_INSTALL_HANDLER=core/backend/Install/LegacyHandler/InstallHandler.php
sc_install_secrets_ready() {
    sc_install_secrets_drop
    install -d -m 700 -o www-data -g www-data "$SC_RUN_INSTALL" &&
        sc_as_www ln -sT -- "$SC_RUN_INSTALL/config_si.php" "$SC_ROOT/public/legacy/config_si.php" &&
        sc_as_www sed -i "s|dumpFile('config_si\.php',|dumpFile(\$this->legacyDir . '/config_si.php',|" "$SC_ROOT/$SC_INSTALL_HANDLER" &&
        sc_as_www grep -qF "dumpFile(\$this->legacyDir . '/config_si.php'," "$SC_ROOT/$SC_INSTALL_HANDLER"
}
sc_install_secrets_drop() {
    rm -rf -- "$SC_RUN_INSTALL"
    sc_as_www rm -f -- "$SC_ROOT/public/legacy/config_si.php"
    [ ! -f "$SC_ROOT/$SC_INSTALL_HANDLER" ] ||
        sc_as_www cp -a --no-preserve=ownership -- "$SC_PACKAGE/$SC_INSTALL_HANDLER" "$SC_ROOT/$SC_INSTALL_HANDLER"
}
sc_install_secrets_sweep() {
    rm -rf -- "$SC_RUN_INSTALL"
    sc_as_www find "$SC_ROOT" -maxdepth 3 \( -path "$SC_ROOT/vendor" -o -path "$SC_ROOT/tmp" -o -path "$SC_ROOT/cache" \
        -o -path "$SC_ROOT/lost+found" \) -prune -o -name config_si.php ! -type d -exec rm -f -- {} + 2> /dev/null
}

# sc_sql QUERY: runs a query as the app's database user, with no database selected, and prints the rows
# tab-separated without a header.
sc_sql() { mysql --defaults-extra-file="$SC_DB_CNF" --connect-timeout=10 -N -B -e "$1"; }

# sc_db_name_ok: the database name is used in SQL text, so it has to be a plain one.
sc_db_name_ok() { [[ "${DATABASE_NAME:-}" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; }

# sc_table_count: how many tables and views the app's database holds. Status 1 when the database didn't answer.
sc_table_count() {
    sc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DATABASE_NAME'"
}

# sc_base_table_count: the tables alone, which is what a dump writes CREATE TABLE for.
sc_base_table_count() {
    sc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DATABASE_NAME' AND table_type = 'BASE TABLE'"
}

# sc_has_config_table: status 0 when the app's database has SuiteCRM's config table, 1 when it has none, 2 when
# the database didn't answer. Every SuiteCRM database has that table.
sc_has_config_table() {
    local has
    has=$(sc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DATABASE_NAME' AND table_name = 'config'") || return 2
    [ "$has" = 1 ]
}

# sc_db_version: SuiteCRM's version as the database records it (config row info / suitecrm_version), or nothing.
# 8.10 writes the row as the last step of an install and of an upgrade; 8.9 has no such row. Status 1 when the
# database didn't answer.
sc_db_version() {
    local has value
    has=$(sc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DATABASE_NAME' AND table_name = 'config'") || return 1
    [ "$has" = 1 ] || return 0
    value=$(sc_sql "SELECT value FROM \`$DATABASE_NAME\`.config WHERE category = 'info' AND name = 'suitecrm_version' LIMIT 1") || return 1
    value=${value//[[:space:]]/}
    if sc_is_version "$value"; then printf '%s\n' "$value"; fi
}

# --- the state folder and the upgrade's state file ------------------------------------------------------------------

# sc_state_dir_status: prints what is at tmp/clouve-backup:
#   absent     nothing
#   trusted    a real folder of root's that neither its group nor others can write in, in a real tmp/
#   untrusted  anything else: a link, a file, a folder of someone else's or one that others can write in, or
#              a tmp/ that is itself a link or a file
# Only root can make a folder of root's, and nobody else can put a file into one that only root can write in.
# The mode's other bits don't matter for that: a folder made inside tmp/, which has the set-group-ID bit on a
# volume this image installed, gets that bit too. This looks at the folder by its name, which is enough to decide
# what to do. Reading or writing what is in it goes through sc_in_state.
sc_state_dir_status() {
    local tmp=$SC_ROOT/tmp
    if [ -L "$tmp" ] || { [ -e "$tmp" ] && [ ! -d "$tmp" ]; }; then echo untrusted; return 0; fi
    if [ ! -e "$SC_STATE_DIR" ] && [ ! -L "$SC_STATE_DIR" ]; then echo absent; return 0; fi
    if [ -L "$SC_STATE_DIR" ] || [ ! -d "$SC_STATE_DIR" ] || [ "$(stat -c %u -- "$SC_STATE_DIR" 2> /dev/null)" != 0 ] ||
        [ -n "$(find "$SC_STATE_DIR" -maxdepth 0 -perm /g=w,o=w 2> /dev/null)" ]; then
        echo untrusted
        return 0
    fi
    echo trusted
}
sc_state_dir_trusted() { [ "$(sc_state_dir_status)" = trusted ]; }

# The status of sc_in_state and sc_in_dir when the folder is not the one they were asked for.
SC_NOT_PINNED=97

# sc_in_state COMMAND [ARG...]: runs COMMAND, a function of these scripts or a program, in a subshell whose
# working directory is the state folder. It first checks that this is the real tmp/clouve-backup, reached through
# no link, a folder of root's that neither its group nor others can write in. A relative name in COMMAND then
# reaches that folder and no other: www-data can rename the folder and put one of its own in its place, but it
# can't change which folder the subshell is in, and it can't put anything into a folder that only root can write
# in. So root reads and writes the state folder's files only this way, with relative names. A check and the use
# that relies on it run in the same call. Status 97, with COMMAND not run, when the folder is not that one;
# COMMAND's own status otherwise.
sc_in_state() {
    (
        cd -P -- "$SC_STATE_DIR" 2> /dev/null && [ "$(pwd -P)" = "$SC_STATE_DIR" ] &&
            [ "$(stat -c %u .)" = 0 ] && [ -z "$(find . -maxdepth 0 -perm /g=w,o=w)" ] || exit "$SC_NOT_PINNED"
        "$@"
    )
}

# sc_in_dir DIR COMMAND [ARG...]: the same for a folder of the install, DIR relative to SC_ROOT ("" for the top
# folder). COMMAND runs with DIR as its working directory, once it is checked that DIR is that very folder,
# reached through no link. Root deletes and changes owners in www-data's folders only this way, with relative
# names: a folder that www-data swaps for a link meanwhile can't send it anywhere else. Status 97 when DIR is
# not that folder.
sc_in_dir() {
    local want=$SC_ROOT${1:+/$1}
    shift
    (
        cd -P -- "$want" 2> /dev/null && [ "$(pwd -P)" = "$want" ] || exit "$SC_NOT_PINNED"
        "$@"
    )
}

# sc_state_ino: the state folder's inode, read from inside it. sc_state_inos: that and the inode of the folder it
# is in, tmp/, on one line. Status 1 when the state folder is not at its place. A folder of root's can leave tmp/
# only with tmp/ (moving a folder to another parent needs the right to write in it), so these two inodes find root's
# state folder, and tmp/ with root's other folders in it (the suitecrm skill's backups), wherever www-data moved
# them.
sc_state_ino() { sc_in_state stat -c %i .; }
sc_state_inos() { sc_in_state sh -c 'echo $(stat -c %i . ..)'; }

# sc_clear DIR [FIND TEST...]: empties the install folder DIR (relative to SC_ROOT, "" for the top folder) of the
# entries that the find tests select, at depth 1. The state folder sits in tmp/, which is www-data's, so www-data
# can move tmp/, with the state folder and root's other folders in it, into the very folder that is being emptied.
# So root removes nothing here. It gives the folder itself to www-data and opens it to its owner, from inside it,
# so that a folder of root's, or one that www-data closed, can be emptied. www-data removes what it can, and it
# can't remove a folder of root's, which it can't look into. What is left belongs to someone else, after a command
# that ran as root: root gives it to www-data (sc_hand_over), never tmp/ or what of root's is in it, and www-data
# removes it. Status 1, with root's folders untouched, when the state folder or tmp/ is not at its place before or
# after, or when something is left. A folder of root's with mode 700 in the volume's top folder is root's own, as the
# state folder is: on a cluster disk lost+found is one, and www-data can rename it into the place of a folder this
# empties. It can't move it anywhere else (moving a folder to another parent needs the right to write in it), so only
# the top folder's own entries can be one. When DIR is one of those and such a folder, nothing is touched and the
# status is 1; when DIR is the top folder, such an entry is never handed over (sc_hand_over), so it is left and the
# status is 1 too. Deeper down, a folder of root's with mode 700 is what a command run as root left, and it goes.
sc_clear() {
    local dir=$1 inos
    shift
    inos=$(sc_state_inos) || return 1
    sc_in_dir "$dir" sc_clear_here "$inos" "$dir" "$@" && [ "$(sc_state_inos)" = "$inos" ]
}

# sc_clear_here "STATE TMP" DIR [FIND TEST...]: sc_clear's work on DIR, run inside it by one sc_in_dir. In one shell
# "." is one folder for every step, so www-data renaming folders meanwhile can't make the check, the hand-over and the
# removals act on two different folders (D503-602). Status 1 when DIR is a folder of root's with mode 700 in the top
# folder, or when something is left.
sc_clear_here() {
    local inos=$1 dir=$2
    shift 2
    if [ -n "$dir" ] && [ "${dir%%/*}" = "$dir" ] && [ "$(stat -c %u:%a .)" = 0:700 ]; then
        return 1
    fi
    sc_pause "clear-checked-${dir:-top}"
    { [ "$(stat -c %U .)" = www-data ] || chown -h www-data:www-data .; chmod u+rwx .; } || return 1
    sc_as_www find . -mindepth 1 -maxdepth 1 "$@" -exec rm -rf -- {} + 2> /dev/null
    if [ -n "$(find . -mindepth 1 -maxdepth 1 "$@" -print -quit 2> /dev/null)" ]; then
        sc_pause clear-handover
        sc_hand_over "$inos ${dir:-top}" "$@"
        sc_as_www find . -mindepth 1 -maxdepth 1 "$@" -exec rm -rf -- {} + 2> /dev/null
    fi
    [ -z "$(find . -mindepth 1 -maxdepth 1 "$@" -print -quit 2> /dev/null)" ]
}

# sc_hand_over "STATE TMP [WHERE]" [FIND TEST...]: inside an install folder (sc_in_dir). Gives the entries that the
# tests select, and everything in them, to www-data, and opens their folders to their owner. It leaves alone the
# state folder (inode STATE), tmp/ (inode TMP) and everything in them, wherever www-data has moved them, and any other
# folder of root's named clouve-*. When WHERE is "top" (the volume's top folder), it also leaves alone an entry that is
# a folder of root's with mode 700: lost+found, under whatever name www-data gave it (sc_clear). -xdev keeps the walk
# on the volume, where the inodes are those folders'. find follows no link.
sc_hand_over() {
    local state tmp where entry
    read -r state tmp where <<< "$1"
    tmp=${tmp:-$state}
    shift
    find . -mindepth 1 -maxdepth 1 "$@" -print0 | while IFS= read -r -d '' entry; do
        if [ "$where" = top ] && [ -n "$(find "$entry" -maxdepth 0 -type d -user root -perm 700 -print)" ]; then
            continue
        fi
        find "$entry" -xdev \( -inum "$state" -o -inum "$tmp" -o \( -type d -name 'clouve-*' -user root \) \) -prune -o \
            \( ! -user www-data -exec chown -h www-data:www-data -- {} + \)
        find "$entry" -xdev \( -inum "$state" -o -inum "$tmp" -o \( -type d -name 'clouve-*' -user root \) \) -prune -o \
            \( -type d ! -perm -u=rwx -exec chmod u+rwx -- {} + \)
    done
}

# sc_moved_state_note: when no state folder is at tmp/clouve-backup but a folder of root's of that name is elsewhere
# on the volume (code that runs as www-data can move tmp/ with it inside), a sentence for a log line that names
# where, quoted, and says what staff do. Nothing otherwise.
sc_moved_state_note() {
    local found='' path
    [ "$(sc_state_dir_status)" = absent ] || return 0
    while IFS= read -r -d '' path; do
        found="$found $(printf '%q' "$path")"
    done < <(find "$SC_ROOT" -xdev -mindepth 2 -maxdepth 6 -type d -name clouve-backup -user root -printf '%P\0' 2> /dev/null |
        head -z -n 3)
    [ -n "$found" ] || return 0
    printf ' No state folder is at tmp/clouve-backup, and one of root'"'"'s is at%s: code that runs as www-data moved tmp/ with it inside. As www-data, rename the tmp/ that is there now, move the tmp/ that holds the state folder back to %s/tmp, and restart (README.md, "Staff runbook").' \
        "$found" "$SC_ROOT"
}

# sc_present NAME: something is at NAME, a link included. sc_root_file NAME: NAME is a plain file of root's.
sc_present() { [ -e "$1" ] || [ -L "$1" ]; }
sc_root_file() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c %u -- "$1" 2> /dev/null)" = 0 ]; }

# The names sc_state_dir_vet gives a folder that it moves aside: clouve-backup.untrusted-<UTC time>[-<n>].
SC_UNTRUSTED_NAME='^clouve-backup\.untrusted-[0-9]{8}T[0-9]{6}Z(-[0-9]{1,4})?$'

# sc_untrusted_dirs: the folders an earlier sc_state_dir_vet moved aside, one per line. Only names of the shape it
# gives count: www-data can make a folder of any name in tmp/, and a name goes into a command for staff to run.
# sc_odd_dirs: the other folders in tmp/ whose names start the same way. They are www-data's own, and nothing
# tells staff how to put one back.
sc_untrusted_dirs() {
    local dir
    for dir in "$SC_STATE_DIR".untrusted-*; do
        if { [ -e "$dir" ] || [ -L "$dir" ]; } && [[ ${dir##*/} =~ $SC_UNTRUSTED_NAME ]]; then printf '%s\n' "$dir"; fi
    done
}
sc_odd_dirs() {
    local dir
    for dir in "$SC_STATE_DIR".untrusted-*; do
        if { [ -e "$dir" ] || [ -L "$dir" ]; } && ! [[ ${dir##*/} =~ $SC_UNTRUSTED_NAME ]]; then printf '%s\n' "$dir"; fi
    done
}

# sc_put_back_command NAME: the staff step that puts a folder that was moved aside back, for log lines. It works
# from inside the folder it checked: chown and chmod never follow a link that is put in the folder's place
# meanwhile. The name is quoted for the shell. README.md, "Staff runbook", says what to look at first, and when
# not to put it back at all.
sc_put_back_command() {
    local name
    name=$(printf '%q' "$1")
    printf 'in %s/tmp, run: cd -P -- %s && [ "$(pwd -P)" = %s/tmp/%s ] && chown -hR root:root . && chmod -R go= . && cd .. && mv -T -- %s clouve-backup' \
        "$SC_ROOT" "$name" "$SC_ROOT" "$name" "$name"
}

# sc_state_dir_vet: for the entrypoint, before anything reads the state. A trusted folder is closed to everyone
# but root (mode 700). An untrusted one is never read and never adopted: it is renamed to
# tmp/clouve-backup.untrusted-<UTC time>, and the log says how staff put it back after a look. It may hold the
# only backup of a site that an upgrade left half-way, and the customer's upload folders. Status 0 when the
# folder is absent or trusted, 1 when it was moved aside or could not be.
sc_state_dir_vet() {
    local aside n=0 owner
    case $(sc_state_dir_status) in
        absent) return 0 ;;
        trusted)
            [ "$(stat -c %a -- "$SC_STATE_DIR" 2> /dev/null)" = 700 ] || sc_in_state chmod 00700 .
            return 0
            ;;
    esac
    if [ ! -d "$SC_ROOT/tmp" ] || [ -L "$SC_ROOT/tmp" ]; then
        sc_err "$SC_ROOT/tmp is not a folder, so the state folder in it can't be read or kept. Make it a folder of www-data's again."
        return 1
    fi
    owner=$(stat -c %U -- "$SC_STATE_DIR" 2> /dev/null)
    aside=$SC_STATE_DIR.untrusted-$(date -u +%Y%m%dT%H%M%SZ)
    while [ -e "$aside" ] || [ -L "$aside" ]; do
        n=$((n + 1))
        aside=$SC_STATE_DIR.untrusted-$(date -u +%Y%m%dT%H%M%SZ)-$n
    done
    if ! mv -T -- "$SC_STATE_DIR" "$aside"; then
        sc_err "$SC_STATE_DIR is not a folder that only root can change, and it could not be moved aside"
        return 1
    fi
    sc_warn "$SC_STATE_DIR is not a folder that only root can change (it is ${owner:-someone else}'s), so nothing in it was read. It was moved to ${aside#"$SC_ROOT"/} and nothing in it was changed. It may hold the backup of an upgrade and the customer's upload folders, so don't remove it. It came from a place www-data could write, so its backup is only as good as the site: look at what is in it first (README.md, \"Staff runbook\"). To put it back, $(sc_put_back_command "${aside##*/}")."
    return 1
}

# sc_state_dir_make: makes tmp/ (www-data's) and the state folder (root's, mode 700, without the set-group-ID
# bit that tmp/ hands down). On a new disk the top folder is still root's, so root makes tmp/ there and gives it away:
# nobody else can put anything into that folder. Status 1 when something untrusted is in the way.
sc_state_dir_make() {
    case $(sc_state_dir_status) in
        trusted) return 0 ;;
        untrusted) return 1 ;;
    esac
    if [ ! -d "$SC_ROOT/tmp" ]; then
        if [ "$(stat -c %u -- "$SC_ROOT" 2> /dev/null)" = 0 ]; then
            mkdir -- "$SC_ROOT/tmp" && chown -h www-data:www-data -- "$SC_ROOT/tmp" || return 1
        else
            sc_as_www mkdir "$SC_ROOT/tmp" || return 1
        fi
    fi
    mkdir -- "$SC_STATE_DIR" && sc_in_state chmod 00700 . && sc_state_dir_trusted
}

# sc_state_has NAME: succeeds when the trusted state folder holds NAME as a plain file of root's.
sc_state_has() { sc_in_state sc_root_file "$1"; }

# sc_state_get KEY: the value of KEY in the state file, or nothing.
sc_state_get() { sc_in_state sc_state_get_here "$1"; }
sc_state_get_here() {
    local line
    sc_root_file state || return 0
    while IFS= read -r line; do
        if [ "${line%%=*}" = "$1" ]; then printf '%s\n' "${line#*=}"; return 0; fi
    done < state
}

# sc_state_write NAME: writes standard input to the file NAME in the state folder, mode 600. It goes to NAME.new
# first and is renamed over NAME, so a reader finds the old file or the new one. Status 1 when any of it fails.
sc_state_write() { sc_in_state sc_state_write_here "$1"; }
sc_state_write_here() {
    rm -f -- "$1.new" || return 1
    if ( umask 077; cat > "$1.new" ) && mv -f -- "$1.new" "$1"; then return 0; fi
    rm -f -- "$1.new"
    return 1
}

# sc_state_rm NAME...: removes these files from the state folder. sc_state_rm_partials: the backups that were cut
# off before they were complete.
sc_state_rm() { sc_in_state rm -f -- "$@"; }
sc_state_rm_partials() { sc_in_state sh -c 'rm -rf -- ./*.partial'; }

# sc_state_set KEY=VALUE...: writes the pairs into the state file, keeping the others. The new file is written
# next to the old one, checked (every pair is in it, and the phase is not lost), synced and renamed over it, and
# the folder is synced, so a start finds the old file or the new one, never half of one. Status 1, with the
# old file in place, when any of that fails: a full disk must not cost the phase.
sc_state_set() {
    sc_state_dir_make || return 1
    sc_in_state sc_state_set_here "$@"
}
sc_state_set_here() {
    local pair line keys tmp=state.new status had_phase=no
    if sc_present state; then
        sc_root_file state || return 1
        if grep -q '^phase=' state; then had_phase=yes; fi
    fi
    rm -f -- "$tmp"
    # Every write is checked by hand: set -e does nothing in a function that is called before || or in an if.
    (
        umask 077
        keys=' '
        {
            for pair in "$@"; do
                printf '%s\n' "${pair//$'\n'/ }" || exit 1
                keys="$keys${pair%%=*} "
            done
            if [ -f state ]; then
                while IFS= read -r line; do
                    case $keys in *" ${line%%=*} "*) ;; *) printf '%s\n' "$line" || exit 1 ;; esac
                done < state
            fi
        } > "$tmp"
    )
    status=$?
    if [ "$status" -eq 0 ] && [ "$had_phase" = yes ] && ! grep -q '^phase=' "$tmp"; then status=1; fi
    if [ "$status" -eq 0 ]; then
        for pair in "$@"; do
            grep -qxF -- "${pair//$'\n'/ }" "$tmp" || status=1
        done
    fi
    if [ "$status" -ne 0 ]; then
        rm -f -- "$tmp"
        return 1
    fi
    sync "$tmp" 2> /dev/null || :
    mv -f -- "$tmp" state || return 1
    sync . 2> /dev/null || :
}

# sc_state_clear: no upgrade is under way any more.
sc_state_clear() { sc_in_state sh -c 'rm -f -- state state.new; sync . 2> /dev/null || :'; }

# sc_attention_write KIND FROM TO REASON...: the note that says why the container waits and starts no SuiteCRM:
# tmp/clouve-backup/needs-attention, root's, mode 600, with one key=value per line. The LimeSurvey image writes
# the same six keys to its clouve/needs-attention:
#   reason  what was found, in the words of the [clouve-upgrade] FAILED line (kind repair) or of the log line
#           about the restore (kind restore). It never holds a password.
#   since   when the wait began, in UTC
#   from    the version on the volume, as the FAILED line names it
#   to      this image's version
#   kind    repair: a person has to repair the site. restore: the AI Assistant's restore is under way. password: the
#           deployment's settings have no owner's password (the install gate's note, which has the same keys).
#   last_good  the last start that found the site installed, in UTC, or nothing
# The file is written next to the old one and renamed over it, so a reader never sees half of it. While a state
# folder that was moved aside is on the volume and no state folder is there, none is made for the note, and the
# note is left out: staff put that folder back with mv, and a new folder of its name would turn that step into a
# move into it. The folder's own name then says why the container waits. Status 1 when no note was written.
sc_attention_write() {
    local kind=$1 from=$2 to=$3 IFS=' '
    shift 3
    if ! sc_state_dir_trusted; then
        [ -z "$(sc_untrusted_dirs)" ] || return 1
        sc_state_dir_make || return 1
    fi
    printf 'reason=%s\nsince=%s\nfrom=%s\nto=%s\nkind=%s\nlast_good=%s\n' "${*//$'\n'/ }" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${from//$'\n'/ }" "${to//$'\n'/ }" "$kind" "$(gate_time last-good)" |
        sc_state_write needs-attention
}

# sc_attention_clear: the wait is over, or a new start looks at the site anew. The note goes. A state folder that
# held nothing but the note goes with it, because a site that never upgraded has no state folder. rmdir removes
# only an empty folder, and never what a link points at.
sc_attention_clear() {
    sc_state_dir_trusted || return 0
    # shellcheck disable=SC2016  # the script is for the sh that sc_in_state runs
    if sc_in_state sh -c 'rm -f -- needs-attention.new; [ -e needs-attention ] || [ -L needs-attention ] || exit 1; rm -f -- needs-attention'; then
        rmdir -- "$SC_STATE_DIR" 2> /dev/null || :
    fi
}

# sc_backup_from_for TO: the version a complete backup in the state folder was made of, when the folder holds
# exactly one backup <version>-to-<TO> with a stamp, both root's. It prints nothing otherwise. upgrade.sh checks
# the backup's checksums before it uses it.
sc_backup_from_for() {
    sc_state_dir_trusted || return 0
    sc_in_state sc_backup_from_for_here "$1"
}
sc_backup_from_for_here() {
    local to=$1 dir from found='' n=0
    for dir in ./*-to-"$to"; do
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c %u -- "$dir" 2> /dev/null)" = 0 ] || continue
        sc_root_file "$dir/complete" || continue
        from=${dir##*/}
        from=${from%-to-"$to"}
        sc_is_version "$from" && [ "$(sc_version_cmp "$from" "$to")" = lt ] || continue
        found=$from
        n=$((n + 1))
    done
    if [ "$n" = 1 ]; then printf '%s\n' "$found"; fi
}

# --- the install stamp ------------------------------------------------------------------------------------------

# The stamp is there from the moment an install starts until it has finished. It names the database the install
# writes to. It is root's: www-data can't make one, so a file that is not root's is never taken for it.
# sc_install_stamp_write / sc_install_stamp_database (prints "host/name", or nothing without a stamp of root's).
# The stamp sits in www-data's top folder. So whatever has that name goes first, and the write then fails on
# anything that exists (set -C), a link included: root never writes through a link put there in between.
sc_install_stamp_write() {
    rm -f -- "$SC_INSTALL_STAMP" || return 1
    ( umask 077; set -C; printf 'database=%s/%s\nstarted=%s\n' "$DATABASE_HOST" "$DATABASE_NAME" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$SC_INSTALL_STAMP" )
}
sc_install_stamp_database() {
    local line
    [ -f "$SC_INSTALL_STAMP" ] && [ ! -L "$SC_INSTALL_STAMP" ] && [ "$(stat -c %u -- "$SC_INSTALL_STAMP")" = 0 ] || return 0
    while IFS= read -r line; do
        if [ "${line%%=*}" = database ]; then printf '%s\n' "${line#*=}"; return 0; fi
    done < "$SC_INSTALL_STAMP"
}

# --- the install gate --------------------------------------------------------------------------------------------

# Whether a start may install, from what only root can write (design-kit 14.2). www-data owns everything this image
# used to decide from: the code, the database's tables (its login is in .env.local) and the top folder. So it could
# take a site's facts away, leave a file that SuiteCRM's installer loads (.env.local.php) and have the next start run it
# with the owner's password. The record is in the state folder: installing, installed and last-good (above).
#   installed                        never installed again. Code and tables gone: the start stops
#   installing, or 5.0.2's stamp     a first install was cut off: done again from the start
#   neither                          installs only on a new volume (sc_volume_new) with an empty database; else stops
# A stop logs one line, "[clouve-start] STOPPED suitecrm: <why>", on the container's stdout, leaves the note, and the
# start waits with the stand-in and the sshd up. install-gate.sh has the shared parts: the record's files, that line and
# note, and the set-up's time limit. What differs here: the state folder is this image's own, and install.sh, a job of
# the entrypoint's, runs under the limit and ends with status SC_STOPPED, so the entrypoint, its stand-in and the sshd
# stay as they are.
# shellcheck disable=SC2034  # install-gate.sh reads them
{
    GATE_APP=suitecrm
    GATE_TITLE=SuiteCRM
    GATE_TOP=$SC_ROOT/tmp
    GATE_STATE_NAME=${SC_STATE_DIR##*/}
    GATE_REPAIR=no
}
# The exit status of install.sh and upgrade.sh when SuiteCRM must not start and the entrypoint waits. The line and the
# note are written by then.
SC_STOPPED=3
# When the stop that an earlier start began was first seen: the entrypoint reads it before it clears that note.
SC_STOP_SINCE=''

# _gate_make: install-gate.sh's calls it before it writes in the state folder. None is made while one that was moved
# aside waits for staff to put it back (sc_attention_write says why).
_gate_make() {
    if sc_state_dir_trusted; then return 0; fi
    [ -z "$(sc_untrusted_dirs)" ] && sc_state_dir_make
}

_gate_stop_since() {
    if _gate_is_time "$SC_STOP_SINCE"; then printf '%s\n' "$SC_STOP_SINCE"; else _gate_now; fi
}

# sc_stop_since: the time in the note that a stopped start left, or nothing. A restore's wait isn't a stop.
sc_stop_since() { sc_in_state sc_stop_since_here 2> /dev/null; }
sc_stop_since_here() {
    sc_root_file needs-attention && ! grep -qx 'kind=restore' needs-attention && sed -n 's/^since=//p' needs-attention | head -n 1
}

# _gate_limit_over: the set-up ran past its limit (install-gate.sh's watchdog, in install.sh). Ends what install.sh
# started, removes what held the passwords, which install.sh no longer gets to, logs the stop, leaves the note, and ends
# install.sh. The record keeps installing.
_gate_limit_over() {
    local pid
    trap '' USR1
    _gate_limit_unwatch "${GATE_LIMIT_PID:-}"
    for pid in $(_gate_below "$$"); do kill -KILL "$pid" 2> /dev/null; done
    sc_install_secrets_drop
    printf '\n'
    _gate_limit_stop "${GATE_LIMIT:-0}"
    rm -f -- "$GATE_LIMIT_DIR/limit" "$GATE_LIMIT_MARK"
    trap - USR1 EXIT
    exit "$SC_STOPPED"
}

# sc_volume_new: status 0 when the volume is as a cluster's new disk, or as an earlier stop left it: at the top nothing
# but root's lost+found and tmp/, in tmp/ nothing but the state folder, and in that nothing but the note.
sc_volume_new() {
    local out
    out=$(sc_in_dir '' find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name tmp -print -quit) || return 1
    [ -z "$out" ] || return 1
    if [ ! -e "$SC_ROOT/tmp" ] && [ ! -L "$SC_ROOT/tmp" ]; then return 0; fi
    out=$(sc_in_dir tmp find . -mindepth 1 -maxdepth 1 ! -name "$GATE_STATE_NAME" -print -quit) || return 1
    [ -z "$out" ] || return 1
    case $(sc_state_dir_status) in
        absent) return 0 ;;
        untrusted) return 1 ;;
    esac
    out=$(sc_in_state find . -mindepth 1 -maxdepth 1 ! -name 'needs-attention*' -print -quit) && [ -z "$out" ]
}

# sc_record_installed: this start found the site installed: installed, when it is missing, and last-good. A site from
# before 5.0.3 gets its record here. Without a record the site is still never installed again, because its volume isn't
# new, so a record that can't be written (a full disk) is a warning and the site starts.
sc_record_installed() {
    local name
    if ! sc_state_dir_trusted && [ -n "$(sc_untrusted_dirs)" ]; then return 0; fi
    if ! gate_has installed; then
        gate_set installed || return 1
        sc_gate_log "Recorded that SuiteCRM is installed on this volume ($SC_STATE_DIR/installed)"
        # A folder of root's with mode 700 in tmp/ is the state folder under another name (15.3), or the suitecrm
        # skill's (clouve-*).
        while IFS= read -r -d '' name; do
            case $name in clouve-*) continue ;; esac
            name=$(printf '%q' "$name")
            sc_gate_log "$SC_ROOT/tmp/$name looks like SuiteCRM's state folder under another name. It isn't read; a new one was made at $SC_STATE_DIR. Support can remove the old one."
        done < <(_gate_in "$GATE_TOP" _gate_renamed_here 2> /dev/null)
    elif gate_has installing; then
        sc_state_rm installing
    fi
    gate_set last-good
}
sc_gate_log() { printf '[clouve-start] %s\n' "$*"; }

# sc_people_count: how many users the app's database holds that an install didn't make: SuiteCRM's demo users have ids
# that start with seed_. A cut-off install has one at most, the admin. Status 1 when the database didn't answer.
sc_people_count() {
    local has
    has=$(sc_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$DATABASE_NAME' AND table_name = 'users'") || return 1
    if [ "$has" != 1 ]; then echo 0; return 0; fi
    sc_sql "SELECT COUNT(*) FROM \`$DATABASE_NAME\`.users WHERE id NOT LIKE 'seed\\_%'"
}

# --- the stand-in for the health check ----------------------------------------------------------------------------

# The platform's probe asks GET / on port 80 and restarts a container that doesn't answer within about 5
# minutes of its start (105 seconds in a version published before 5.0.6). A database that starts slowly, an
# install or an upgrade on a network disk can take longer. From before the wait for the database until Apache
# starts, PHP's built-in server answers on port 80 with one router file from the image (standin-router.php):
# 200 for GET / and HEAD /, 503 for everything else, each with the header X-Clouve-Standin: suitecrm. It is
# not Apache, because stopping a temporary Apache signals every process in the container, sshd included. It
# runs as nobody, with only the right to bind a low port, and with an empty environment: it answers the
# network and needs none of the passwords. Where the container can't grant the right, it runs as nobody
# without it, which works where unprivileged ports start at or below 80 (Docker's default). Where neither
# works, there is no stand-in, and the log says so. It never runs as root.
#
# sc_standin_start: starts it unless it runs already. sc_standin_stop: stops it by PID and waits until port 80
# is free, so that Apache can bind it. Both are called by entrypoint.sh, which is the stand-in's parent.
# sc_standin_page starting|restoring|attention: which page GET / shows. The page names the AI Assistant only when
# the entrypoint set sc_has_assistant=yes: the platform gave the start CLOUVE_OPS_PASSWORD (D503-1351, D503-1360).
SC_STANDIN_PID=''

sc_standin_page() {
    rm -f -- "$SC_STANDIN_RESTORING" "$SC_STANDIN_ATTENTION" "$SC_STANDIN_ASSISTANT"
    if [ "${sc_has_assistant:-no}" = yes ]; then : > "$SC_STANDIN_ASSISTANT"; fi
    case ${1:-} in
        restoring) : > "$SC_STANDIN_RESTORING" ;;
        attention) : > "$SC_STANDIN_ATTENTION" ;;
    esac
}

sc_port_open() { (exec 3<>/dev/tcp/127.0.0.1/80) 2>/dev/null; }

sc_standin_answers() {
    local i
    for ((i = 0; i < 50; i++)); do
        kill -0 "$SC_STANDIN_PID" 2>/dev/null || return 1
        if sc_port_open; then return 0; fi
        sleep 0.1
    done
    return 1
}

sc_standin_start() {
    local as php
    [ -z "$SC_STANDIN_PID" ] || return 0
    php=$(command -v php) || return 1
    sc_standin_page starting
    if sc_port_open; then
        sc_warn "port 80 is taken already, so no stand-in was started"
        return 1
    fi
    for as in "nobody" "nobody without the right to bind a low port"; do
        if [ "$as" = nobody ]; then
            setpriv --reuid=nobody --regid=nogroup --clear-groups --inh-caps=+net_bind_service \
                --ambient-caps=+net_bind_service -- \
                env -i "$php" -n -d display_errors=0 -d log_errors=0 -t /clouve/suitecrm/standin -S 0.0.0.0:80 \
                "$SC_INSTALLER/standin-router.php" > /dev/null 2>&1 &
        else
            setpriv --reuid=nobody --regid=nogroup --clear-groups -- \
                env -i "$php" -n -d display_errors=0 -d log_errors=0 -t /clouve/suitecrm/standin -S 0.0.0.0:80 \
                "$SC_INSTALLER/standin-router.php" > /dev/null 2>&1 &
        fi
        SC_STANDIN_PID=$!
        if sc_standin_answers; then
            sc_log "the stand-in answers the health check on port 80 until Apache starts (pid $SC_STANDIN_PID, as $as)"
            return 0
        fi
        kill "$SC_STANDIN_PID" 2>/dev/null
        wait "$SC_STANDIN_PID" 2>/dev/null
        SC_STANDIN_PID=''
    done
    sc_warn "the stand-in could not start: this container gives nobody neither the right to bind port 80 nor an open low port, and it never runs as root. The health check gets no answer until Apache starts"
    return 1
}

sc_standin_stop() {
    local i
    [ -n "$SC_STANDIN_PID" ] || return 0
    kill "$SC_STANDIN_PID" 2>/dev/null
    for ((i = 0; i < 100; i++)); do
        kill -0 "$SC_STANDIN_PID" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$SC_STANDIN_PID" 2>/dev/null; then
        kill -KILL "$SC_STANDIN_PID" 2>/dev/null
    fi
    wait "$SC_STANDIN_PID" 2>/dev/null
    SC_STANDIN_PID=''
    for ((i = 0; i < 100; i++)); do
        if ! sc_port_open; then
            sc_log "the stand-in has stopped and port 80 is free"
            return 0
        fi
        sleep 0.1
    done
    sc_err "port 80 is still taken after the stand-in stopped"
    return 1
}
