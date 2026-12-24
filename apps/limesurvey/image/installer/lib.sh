#!/bin/bash
# Shared shell functions of the LimeSurvey image: logging, the test-only pause, the database client, the versions of
# the code and of the database, running console.php, copying the package onto the volume, and the state folder.
#
# Source this file, don't run it. It only defines functions and variables and changes no shell option.
#
# Who runs what. entrypoint.sh, site.sh, install.sh and upgrade.sh run as root, because the image's state folder,
# /var/www/html/clouve, is root's with mode 700: PHP code, which runs as www-data, can neither read the upgrade's
# backup nor plant a file there. Everything that reads, writes or runs a file of the web root runs as www-data,
# through ls_www: the files there are www-data's, PHP among them, and root never runs them, never reads what they
# hold and never writes into a folder that www-data could have swapped for a link. Root only renames top-level
# entries between the web root and its own folder, and a rename follows no link. configure-suitecrm-plugin.sh and
# import-demo-data.sh run as www-data from start to end.
#
# No function prints a password or puts one on a command line. The database client gets the password in MYSQL_PWD, in
# that one command's environment, and PHP reads its values from the environment.

LS_ROOT=/var/www/html
LS_PACKAGE=/clouve/limesurvey/package
LS_INSTALLER=/clouve/limesurvey/installer
# The image's state files and the upgrade's backups: root's, mode 700 (ls_secure_clouve), and never served by Apache
# (apache-clouve.conf). Root's scripts work from inside it (ls_enter_clouve) and name its files by relative paths,
# so a folder that www-data put in its place while they run is never written to.
LS_CLOUVE="$LS_ROOT/clouve"
export LS_ROOT
# entrypoint.sh makes this file when the container is asked to stop, before it passes the request on.
LS_STOP_FLAG=/run/clouve-limesurvey-stop

# ls_www CMD...: CMD as www-data, started in the web root. Called by www-data itself, it just runs CMD. A subshell takes
# every exported variable but PATH, LANG, TZ and LS_WWW_NAMES out of CMD's environment, so no password reaches a
# www-data step through its environment, whoever runs the script, and no value goes on a command line, which every
# process can read (release 5.0.3, the design's section 1). A step that needs a password reads it on its stdin.
# MYSQL_PWD and MYSQL_TCP_PORT pass only when the caller sets them for the one call (ls_load_dump).
LS_WWW_NAMES=(LS_ROOT DB_TYPE DB_HOST DB_PORT DB_NAME DB_USERNAME DB_TABLE_PREFIX DB_MYSQL_ENGINE DB_CHARSET DB_SOCK
    BASE_URL PUBLIC_URL HOST_INFO URL_FORMAT SHOW_SCRIPT_NAME TABLE_SESSION DEBUG DEBUG_SQL ENCRYPT_KEYPAIR
    ENCRYPT_SECRET_BOX_KEY ADMIN_USER ADMIN_NAME ADMIN_EMAIL DEMO_DATA_SOURCE DEMO_DATA_LANG
    ENABLE_SUITECRM_INTEGRATION SUITECRM_URL CLV_LS_TEST_PAUSE MYSQL_PWD MYSQL_TCP_PORT)
ls_www() {
    if [ "$(id -u)" != 0 ]; then
        "$@"
        return
    fi
    (
        cd "$LS_ROOT" 2>/dev/null || cd / || exit 1
        _ls_keep=" PATH LANG TZ ${LS_WWW_NAMES[*]} "
        while IFS= read -r _ls_name; do
            case "$_ls_keep" in *" $_ls_name "*) ;; *) unset "$_ls_name" 2> /dev/null ;; esac
        done < <(compgen -e)
        export HOME=/var/www USER=www-data LOGNAME=www-data
        exec setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"
    )
}

# ls_read_db_password: when DB_PASSWORD isn't in this script's environment (a step the start ran: from release 5.0.3
# only tini holds it) and stdin is not a terminal, reads the database password from stdin's first line into LS_DB_PW,
# a shell variable that is never exported. A run by hand with docker exec has DB_PASSWORD and reads nothing.
ls_read_db_password() {
    if [ -z "${DB_PASSWORD+set}" ] && [ ! -t 0 ]; then
        IFS= read -r LS_DB_PW || :
    fi
}

# ls_www_fn FUNCTION ARGS...: a function of this file, as www-data.
ls_www_fn() {
    # shellcheck disable=SC2016  # the script is for the bash that ls_www starts
    ls_www bash -c '. "$0" || exit 1; "$@"' "$LS_INSTALLER/lib.sh" "$@"
}

# ls_secure_clouve: makes sure /var/www/html/clouve is a real folder of root's with mode 700. The web root is
# www-data's, so PHP code can move the folder aside and put one of its own in its place. A folder that is not
# root's, a link or a file is therefore never used and never read: it is moved aside (a rename, which follows no
# link) and a new folder is made. Status 1 when no safe folder can be had.
ls_secure_clouve() {
    local aside
    if [ -e "$LS_CLOUVE" ] || [ -L "$LS_CLOUVE" ]; then
        if [ -L "$LS_CLOUVE" ] || [ ! -d "$LS_CLOUVE" ] || [ "$(stat -c %u -- "$LS_CLOUVE" 2>/dev/null)" != 0 ]; then
            aside="$LS_CLOUVE.untrusted-$(date -u +%Y%m%dT%H%M%SZ)"
            if ! mv -T -- "$LS_CLOUVE" "$aside"; then
                ls_error "$LS_CLOUVE is not a folder of root's, and it could not be moved aside"
                return 1
            fi
            ls_warn "$LS_CLOUVE was not a folder of root's, so nothing in it was read or used. It is now $aside," \
                "and the image keeps its state in a new folder. If $aside holds an upgrade's backup, keep it: it may" \
                "be the way back to the old version. PHP code could have written all of it, so trust it only as far as" \
                "you trust the site (apps/limesurvey/README.md, \"The state folder\")."
        fi
    fi
    if [ ! -e "$LS_CLOUVE" ] && [ ! -L "$LS_CLOUVE" ]; then
        mkdir -m 700 -- "$LS_CLOUVE" || { ls_error "cannot make $LS_CLOUVE"; return 1; }
    fi
    ls_enter_clouve && chmod 700 . || { ls_error "$LS_CLOUVE can't be used as the image's state folder"; return 1; }
}

# ls_enter_clouve: makes the state folder the working directory, and checks that it is the real folder of root's.
# From then on a relative path names a file in that very folder, whatever www-data does to the name clouve.
ls_enter_clouve() {
    cd -P -- "$LS_CLOUVE" 2>/dev/null && [ "$(pwd -P)" = "$LS_CLOUVE" ] && [ "$(stat -c '%u:%F' . 2>/dev/null)" = "0:directory" ]
}

# ls_trusted PATH: whether PATH, given from inside the state folder, and every folder on the way to it are root's
# and no link. The image trusts a state file, a dump or the old code folder only then.
ls_trusted() {
    local part cur="" IFS=/
    for part in $1; do
        case "$part" in
            '' | .) continue ;;
            ..) return 1 ;;
        esac
        cur="${cur:+$cur/}$part"
        [ ! -L "$cur" ] && [ -e "$cur" ] && [ "$(stat -c %u -- "$cur" 2>/dev/null)" = 0 ] || return 1
    done
    [ -n "$cur" ]
}

# signal_line and signal_start come from installer/clouve-signal.sh, next to this file (D503-570). The entrypoint sources
# it first and starts the writer; a script that sources only this file gets signal_line here.
# shellcheck source=clouve-signal.sh
declare -F signal_line > /dev/null || . "${BASH_SOURCE[0]%/*}/clouve-signal.sh"
# The install gate (release 5.0.3), the file the other images share, byte for byte. "the install gate" below fits it to
# this image's state folder.
# shellcheck source=install-gate.sh
. "${BASH_SOURCE[0]%/*}/install-gate.sh"

# ls_log MSG...: "[limesurvey] MSG" on this shell's stdout, which is the container's stderr once signal_start has run.
ls_log() {
    local IFS=' '
    printf '[limesurvey] %s\n' "$*"
}

# ls_warn MSG...: "[limesurvey] WARNING: MSG" on stderr.
ls_warn() {
    local IFS=' '
    printf '[limesurvey] WARNING: %s\n' "$*" >&2
}

# ls_error MSG...: "[limesurvey] ERROR: MSG" on stderr.
ls_error() {
    local IFS=' '
    printf '[limesurvey] ERROR: %s\n' "$*" >&2
}

# ls_signal MSG...: "[limesurvey] MSG" as a signal line, on the container's stdout (signal_line): the wait line that
# Clouve's site-stopped alert counts.
ls_signal() {
    local IFS=' '
    signal_line "[limesurvey] $*"
}

# ls_up_log MSG...: one line of the upgrade's own log, "[clouve-upgrade] MSG", for staff and for alerts: a signal line,
# on the container's stdout (signal_line).
ls_up_log() {
    local IFS=' '
    signal_line "[clouve-upgrade] $*"
}

# ls_test_pause STEP [shielded]: for the tests only. When CLV_LS_TEST_PAUSE is "<STEP>:<seconds>", it says so and
# sleeps that long, so a test can kill the container at a known step or make an upgrade outlast the health check's
# patience. With "shielded" the sleep is out of reach of a stop request, like the step it stands in for. Nothing
# sets the variable in a deployment, and without it this does nothing. Its line is a signal line when root writes it;
# a step that runs as www-data (import-demo-data.sh) can't write one (signal_line: it would be LOST on stderr), so
# there the line goes to stderr as a plain line, which the tests read from the log and no alert counts.
ls_test_pause() {
    local want="${CLV_LS_TEST_PAUSE:-}"
    [ -n "$want" ] && [ "${want%%:*}" = "$1" ] || return 0
    case "${want#*:}" in
        '' | *[!0-9]*) return 0 ;;
    esac
    if [ "$EUID" -eq 0 ]; then
        ls_up_log "test pause at $1 for ${want#*:} s"
    else
        printf '[clouve-upgrade] test pause at %s for %s s\n' "$1" "${want#*:}" >&2
    fi
    if [ "${2:-}" = shielded ]; then
        setsid -w sleep "${want#*:}"
    else
        sleep "${want#*:}"
    fi
}

# ls_mysql ARGS...: the database client on the site's database, with the password in MYSQL_PWD. The port goes in
# MYSQL_TCP_PORT: given a --port option, this client stops checking the server's certificate and says so on every
# call.
ls_mysql() {
    MYSQL_PWD="${LS_DB_PW-${DB_PASSWORD:-}}" MYSQL_TCP_PORT="${DB_PORT:-3306}" mariadb -h "${DB_HOST:-}" -u "${DB_USERNAME:-}" "$@"
}

# ls_sql QUERY: rows of a query on the site's database, tab-separated, no header.
ls_sql() {
    ls_mysql "${DB_NAME:-}" -N -B -e "$1"
}

# ls_table NAME: NAME with the site's table prefix.
ls_table() {
    printf '%s%s' "${DB_TABLE_PREFIX:-lime_}" "$1"
}

# ls_db_tables: how many tables and views the site's database holds. Status 1 when the database can't be asked.
ls_db_tables() {
    ls_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()"
}

# ls_db_setting NAME: one row of LimeSurvey's global settings, or nothing when it has none or no such table.
ls_db_setting() {
    ls_sql "SELECT stg_value FROM \`$(ls_table settings_global)\` WHERE stg_name = '$1'" 2>/dev/null
}

# ls_db_version: DBVersion, the version of the database's layout. Nothing when LimeSurvey isn't installed there.
ls_db_version() {
    ls_db_setting DBVersion
}

# ls_drop_all_tables: drops every table and view of the site's database. A dump only drops the tables it holds, and
# a database update that failed leaves new ones behind, so a restore starts from an empty database.
ls_drop_all_tables() {
    local name kind sql="SET FOREIGN_KEY_CHECKS = 0;"
    while IFS=$'\t' read -r name kind; do
        [ -n "$name" ] || continue
        case "$name" in *'`'*) ls_error "the table name $name can't be quoted, so nothing is dropped"; return 1 ;; esac
        if [ "$kind" = VIEW ]; then sql="$sql DROP VIEW IF EXISTS \`$name\`;"; else sql="$sql DROP TABLE IF EXISTS \`$name\`;"; fi
    done < <(ls_sql "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE()") || return 1
    # On stdin: an install with thousands of response tables makes a statement list longer than one argument can be.
    # The client's sandbox is on here too: the list is SQL and nothing else.
    printf '%s\n' "$sql" | ls_mysql --sandbox "${DB_NAME:-}" || return 1
    [ "$(ls_db_tables)" = 0 ]
}

# ls_dump_whole FILE TABLES: whether the gzip'd dump FILE is a whole one from mariadb-dump, of TABLES tables: its
# first line turns the client's sandbox on, its last line is mariadb-dump's end line, and it makes one table per
# table. A restore checks this before it drops a table, so a dump that isn't one (a forged folder that a person put
# back, for one) never empties the database.
ls_dump_whole() {
    local first last creates
    first="$(gzip -dc -- "$1" 2>/dev/null | head -n 1)"
    last="$(gzip -dc -- "$1" 2>/dev/null | tail -n 1)"
    creates="$(gzip -dc -- "$1" 2>/dev/null | grep -c '^CREATE TABLE ')"
    case "$first" in '/*M!999999\- enable the sandbox mode */'*) ;; *) return 1 ;; esac
    case "$last" in '-- Dump completed'*) ;; *) return 1 ;; esac
    [ -n "${2:-}" ] && [ "$creates" = "$2" ]
}

# ls_load_dump FILE: loads the gzip'd dump FILE into the site's database. Root reads FILE, named from inside the
# state folder or in a folder of root's, and only its SQL reaches the client. A dump can hold client commands as
# well (system, source, tee), and the client would run them. So the client runs as www-data, which knows the
# database password anyway, and with --sandbox, which refuses those commands. A dump that someone else wrote can then
# do no more than www-data could. mariadb-dump's own dumps begin with the line that turns the sandbox on, and load as
# before. Status 1 when gzip or the client fails.
ls_load_dump() {
    local rc
    gzip -dc -- "$1" | MYSQL_PWD="${LS_DB_PW-${DB_PASSWORD:-}}" MYSQL_TCP_PORT="${DB_PORT:-3306}" \
        ls_www mariadb --sandbox -h "${DB_HOST:-}" -u "${DB_USERNAME:-}" "${DB_NAME:-}"
    rc=("${PIPESTATUS[@]}")
    [ "${rc[0]}" -eq 0 ] && [ "${rc[1]}" -eq 0 ]
}

# ls_version DIR: "<versionnumber> <dbversionnumber> <buildnumber>" of the LimeSurvey code in DIR, nothing when
# there is none. The volume's version file is PHP that www-data can change, so it is read as www-data.
ls_version() {
    ls_www php -d display_errors=0 "$LS_INSTALLER/tool.php" version "$1" 2>/dev/null
}

# ls_vercmp A B: -1, 0 or 1 as version A is older than, the same as or newer than version B.
ls_vercmp() {
    if [ "$1" = "$2" ]; then echo 0
    elif [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; then echo -1
    else echo 1
    fi
}

# ls_console ARGS...: LimeSurvey's console.php in the volume's code, as www-data, with its output passed through.
ls_console() {
    (cd "$LS_ROOT" && ls_www php application/commands/console.php "$@")
}

# ls_console_shielded ARGS...: the same in a session of its own, so a stop request that ends everything else of the
# start doesn't reach it. For the database update, which must not be cut off halfway when it can be helped.
ls_console_shielded() {
    (cd "$LS_ROOT" && ls_www setsid -w php application/commands/console.php "$@")
}

# ls_package_names: the top-level names of the package, one per line, without upload (a volume of its own).
ls_package_names() {
    (cd "$LS_PACKAGE" && find . -mindepth 1 -maxdepth 1 ! -name upload -printf '%f\n')
}

# ls_copy_package: copies the package onto the volume as www-data, one top-level entry at a time, so the volume's
# top folder keeps its owner and mode. upload/ is left out. Status 1 when a copy fails.
ls_copy_package() {
    local name
    while IFS= read -r name; do
        ls_www cp -aT -- "$LS_PACKAGE/$name" "$LS_ROOT/$name" || return 1
    done < <(ls_package_names)
}

# ls_remove_package_names [NAME...]: removes from the web root, as www-data, every top-level entry that has a name
# of the package's (upload/ is left out) or one of the NAMEs. Status 1 when one can't be removed.
ls_remove_package_names() {
    local name
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        ls_www rm -rf -- "${LS_ROOT:?}/$name" || return 1
    done < <({ ls_package_names; [ "$#" -eq 0 ] || printf '%s\n' "$@"; } | grep -vx -e upload -e clouve | sort -u)
}

# ls_upload_skeleton: adds what the package's upload/ folder has and the upload volume lacks: a new disk starts
# empty, and a newer LimeSurvey can bring new folders. Nothing that is there is changed, the top folder least of all.
ls_upload_skeleton() {
    local path
    # Without a volume of its own, upload/ is a plain folder of the code volume, and a new one doesn't have it yet.
    [ -d "$LS_ROOT/upload" ] || ls_www mkdir -- "$LS_ROOT/upload" || return 1
    while IFS= read -r -d '' path; do
        if [ -e "$LS_ROOT/upload/$path" ] || [ -L "$LS_ROOT/upload/$path" ]; then
            continue
        fi
        if [ -d "$LS_PACKAGE/upload/$path" ] && [ ! -L "$LS_PACKAGE/upload/$path" ]; then
            ls_www mkdir -- "$LS_ROOT/upload/$path" || return 1
        else
            ls_www cp -a -- "$LS_PACKAGE/upload/$path" "$LS_ROOT/upload/$path" || return 1
        fi
    done < <(cd "$LS_PACKAGE/upload" && find . -mindepth 1 -print0)
}

# ls_own_private FILE: makes FILE a file of the caller's with mode 600. Only www-data calls it (ls_www_fn). Installs
# made by the old image have config.php and security.php as root's, mode 644, in a folder that is www-data's. See
# README.md, "Who owns config.php and security.php". A file that is already the caller's only gets its mode. Status
# 1 when it can't.
ls_own_private() {
    local file="$1"
    [ -f "$file" ] && [ ! -L "$file" ] || return 0
    if [ -O "$file" ]; then
        [ "$(stat -c %a -- "$file")" = 600 ] || chmod 600 -- "$file"
        return
    fi
    rm -f -- "$file.clv-own"
    (umask 077 && cat -- "$file" > "$file.clv-own") && mv -f -- "$file.clv-own" "$file"
}

# ls_write_file FILE: writes stdin to FILE in one step (a reader never sees half of it), mode 600, and has it on
# the disk before it returns. Status 1 when any part fails, as on a full volume; FILE is then as it was.
ls_write_file() {
    if (umask 077 && cat > "$1.clv-tmp") && sync -- "$1.clv-tmp" && mv -f -- "$1.clv-tmp" "$1"; then
        sync -- "$(dirname -- "$1")" 2>/dev/null || :
        return 0
    fi
    rm -f -- "$1.clv-tmp"
    return 1
}

# ls_attention_note KIND FROM TO REASON...: the note clouve/needs-attention, which says why the container waits and
# starts no LimeSurvey, for the AI Assistant, which can't read the container's log. Root's, mode 600, with one
# key=value per line. The SuiteCRM image writes the same six keys to its tmp/clouve-backup/needs-attention:
#   reason  what was found, in the words of the [clouve-upgrade] FAILED line (kind repair) or of the log line about
#           the restore (kind restore). It never holds a password.
#   since   when the wait began, in UTC
#   from    the version on the volume, as the FAILED line names it
#   to      the package's version
#   kind    repair: a person has to repair the site. restore: the AI Assistant's restore is under way. password: the
#           deployment's settings have no owner's password (the install gate's note, which has the same keys).
#   last_good  the last start that found the site installed, in UTC, or nothing
# Call it from inside the state folder. Status 1 when the note could not be written, as on a full volume.
ls_attention_note() {
    local kind="$1" from="$2" to="$3" IFS=' '
    shift 3
    printf 'reason=%s\nsince=%s\nfrom=%s\nto=%s\nkind=%s\nlast_good=%s\n' "$*" "$(ls_now)" "$from" "$to" "$kind" "$(gate_time last-good)" |
        ls_write_file needs-attention 2>/dev/null
}

# ls_attention FROM TO MSG...: the start can't go on, and a person has to repair the site. It prints the line that
# staff and alerts look for and leaves the note clouve/needs-attention for the AI Assistant. The caller then ends
# with status 20, and entrypoint.sh keeps the container up, with the stand-in page and the sshd, instead of
# stopping it: a container that stops and starts in a loop leaves nobody a way in. Call it from inside the state
# folder.
ls_attention() {
    local from="$1" to="$2" aside="" dir note="" IFS=' '
    shift 2
    # Only folders of the shape ls_secure_clouve gives one (clouve.untrusted-<UTC time>), and quoted: www-data can
    # make a folder of any name in the web root.
    for dir in "$LS_ROOT"/clouve.untrusted-*; do
        [[ ${dir##*/} =~ ^clouve\.untrusted-[0-9]{8}T[0-9]{6}Z$ ]] || continue
        aside="$aside$(printf '%q' "$dir") "
    done
    if [ -n "$aside" ]; then
        note=" A state folder that was not root's was moved aside at a start (${aside% }). If it holds an upgrade's backup, keep it: it may be the way back. PHP code could have written all of it, so trust it only as far as you trust the site."
    fi
    ls_up_log "FAILED limesurvey $from -> $to: $*" \
        "LimeSurvey is not started, and the container stays up so that the site can be repaired: see \"When a start" \
        "waits for repair\" in apps/limesurvey/README.md.$note"
    ls_attention_note repair "$from" "$to" "$@" || :
}

# --- the install gate --------------------------------------------------------------------------------------------

# Whether a start may install, from what only root can write (design-kit 14.2). www-data owns everything this image used
# to decide from: the code, the database's tables (its login is in config.php) and the web root's top folder. So it could
# take a site's facts away, leave a config.php that LimeSurvey's installer loads, and have the next start run it with the
# owner's password. The record is in the state folder, under the names it has had since before 5.0.3:
#   version              an install or an upgrade finished here, or a start found the site installed. Never installed
#                        again: when the code or the tables are gone, the start stops
#   install-in-progress  a first install was cut off: done again from the start
#   neither              installs only on new volumes (gate_volumes_new) with an empty database; else stops
#   last-good            the last start that found the site installed (the UTC time)
# A stop logs one line, "[clouve-start] STOPPED limesurvey: <why>", on the container's stdout, leaves the note, and the
# start waits with the stand-in and the sshd up. install-gate.sh has the shared parts: that line and note, and the
# set-up's time limit. What differs here: the state folder and its two names are this image's own, and site.sh, a job of
# the entrypoint's, runs under the limit and ends with status LS_STOPPED, so the entrypoint, its stand-in and the sshd
# stay as they are.
# shellcheck disable=SC2034  # install-gate.sh reads them
{
    GATE_APP=limesurvey
    GATE_TITLE=LimeSurvey
    GATE_TOP=$LS_ROOT
    GATE_STATE_NAME=${LS_CLOUVE##*/}
    GATE_VOLUMES=("$LS_ROOT" "$LS_ROOT/upload")
    GATE_REPAIR=no
}
# The exit status of site.sh when the install gate stopped the start. The line and the note are written by then.
LS_STOPPED=21

# gate_has and gate_time with this image's names for installed and installing, whose files hold more than a time.
gate_has() {
    local name=$1
    case $name in installed) name=version ;; installing) name=install-in-progress ;; esac
    _gate_in "$LS_CLOUVE" _gate_file_here "$name" 2> /dev/null
}
gate_time() {
    local t
    case $1 in
        installed) t=$(_gate_in "$LS_CLOUVE" _ls_gate_read version 2> /dev/null | sed -n '1s/.* //p') ;;
        installing) t=$(_gate_in "$LS_CLOUVE" _ls_gate_read install-in-progress 2> /dev/null | sed -n 's/^started=//p' | head -n 1) ;;
        *) t=$(_gate_in "$LS_CLOUVE" _ls_gate_read "$1" 2> /dev/null) ;;
    esac
    ! _gate_is_time "$t" || printf '%s\n' "$t"
}
_ls_gate_read() { _gate_file_here "$1" && dd if="$1" iflag=nofollow,nonblock bs=4096 count=1 status=none; }

# LS_STOP_SINCE is when the stop that an earlier start began was first seen: the entrypoint reads it (ls_stop_since)
# before it clears that note, and hands it to site.sh. A restore's wait isn't a stop.
_gate_stop_since() {
    if _gate_is_time "${LS_STOP_SINCE:-}"; then printf '%s\n' "$LS_STOP_SINCE"; else _gate_now; fi
}
ls_stop_since() {
    local note
    note=$(_gate_in "$LS_CLOUVE" _ls_gate_read needs-attention 2> /dev/null) || return 0
    ! grep -qx 'kind=restore' <<< "$note" || return 0
    sed -n 's/^since=//p' <<< "$note" | head -n 1
}

# _gate_limit_over: the set-up ran past its limit (install-gate.sh's watchdog, in site.sh). Ends what site.sh started,
# logs the stop, leaves the note, and ends site.sh. The record keeps install-in-progress.
_gate_limit_over() {
    local pid
    trap '' USR1
    _gate_limit_unwatch "${GATE_LIMIT_PID:-}"
    for pid in $(_gate_below "$$"); do kill -KILL "$pid" 2> /dev/null; done
    printf '\n'
    _gate_limit_stop "${GATE_LIMIT:-0}"
    rm -f -- "$GATE_LIMIT_DIR/limit" "$GATE_LIMIT_MARK"
    trap - USR1 EXIT
    exit "$LS_STOPPED"
}

# gate_volumes_new: status 0 when both volumes are as a cluster's new disks, or as an earlier stop left them: nothing but
# a lost+found of root's, the upload volume's mount point in the web root, and a state folder that holds the note alone.
gate_volumes_new() {
    local dir out
    out=$(_gate_in "$LS_ROOT" find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name upload \
        ! -name "$GATE_STATE_NAME" -print -quit 2> /dev/null) && [ -z "$out" ] || return 1
    if [ -e "$LS_ROOT/upload" ] || [ -L "$LS_ROOT/upload" ]; then
        out=$(_gate_in "$LS_ROOT/upload" find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) \
            -print -quit 2> /dev/null) && [ -z "$out" ] || return 1
    fi
    dir=$LS_CLOUVE
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then return 0; fi
    out=$(_gate_in "$dir" find . -mindepth 1 -maxdepth 1 ! -name 'needs-attention*' -print -quit 2> /dev/null) && [ -z "$out" ]
}

# ls_record_installed VERSION: this start found the site installed: the version file, when it is missing, and last-good. A
# site from before that file gets its record here. Without a record the site is still never installed again, because its
# volume isn't new, so a record that can't be written (a full disk) is a warning and the site starts.
ls_record_installed() {
    local name
    if ! gate_has installed; then
        printf '%s recorded %s\n' "$1" "$(ls_now)" | ls_write_file version || return 1
        ls_gate_log "Recorded that LimeSurvey is installed on this volume ($LS_CLOUVE/version)"
        while IFS= read -r -d '' name; do
            name=$(printf '%q' "$name")
            ls_gate_log "$LS_ROOT/$name looks like LimeSurvey's state folder under another name. It isn't read; a new one was made at $LS_CLOUVE. Support can remove the old one."
        done < <(_gate_in "$GATE_TOP" _gate_renamed_here 2> /dev/null)
    fi
    gate_set last-good
}
ls_gate_log() { printf '[clouve-start] %s\n' "$*"; }

# ls_claim_volumes: /var/www/html and /var/www/html/upload become www-data's when they are folders of root's. On a new
# cluster disk the top folder is root's, mode 755, with lost+found in it, and www-data could make nothing there. Only the
# folder itself changes, never anything in it. It is a mount point, which nobody can swap for a link, and a link, a
# folder of anyone else's and anything that isn't a folder are left alone.
ls_claim_volumes() {
    local dir
    for dir in "$LS_ROOT" "$LS_ROOT/upload"; do
        if [ -L "$dir" ] || [ ! -d "$dir" ] || [ "$(stat -c %u -- "$dir" 2> /dev/null)" != 0 ]; then continue; fi
        if chown -h www-data:www-data -- "$dir"; then
            ls_log "$dir was root's, as on a new disk, so it is now www-data's"
        else
            ls_warn "could not give $dir to www-data"
        fi
    done
}

# ls_memory_limit_mb: the container's memory limit in MB, or nothing when it has none. cgroup v2 keeps it in
# memory.max ("max" means none), cgroup v1 in memory/memory.limit_in_bytes (2^60 or more means none).
# LS_CGROUP_ROOT is for tests. The same as the SuiteCRM image's sc_memory_limit_mb.
ls_memory_limit_mb() {
    local root=${LS_CGROUP_ROOT:-/sys/fs/cgroup} file value unlimited=1152921504606846976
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

# ls_apache_workers MEM_MB: Apache's MaxRequestWorkers for the memory limit. A worker's own memory, what it doesn't
# share with Apache's parent, was at most 10 MB after the admin's pages, a survey's response table and 50 submits
# (tests/limesurvey-workers.test.sh, measure), so 20 MB each leaves room for heavier pages; 200 MB stay for Apache's
# parent, sshd and an AI Assistant session that runs LimeSurvey's console (PHP's 128 MB limit). So it is
# (limit - 200) / 20, at least 4 and at most 150: 41 at the Customer Kit's 1 GB, 92 at 2 GB. No limit gives Apache's
# own default of 150.
ls_apache_workers() {
    local mem=${1-} workers
    case $mem in '' | *[!0-9]*) echo 150; return 0 ;; esac
    [ "${#mem}" -le 9 ] || { echo 150; return 0; }
    workers=$(((10#$mem - 200) / 20))
    if [ "$workers" -lt 4 ]; then workers=4; fi
    if [ "$workers" -gt 150 ]; then workers=150; fi
    echo "$workers"
}

# ls_now: the time in UTC, as 2026-11-12T20:41:07Z.
ls_now() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

# ls_image_build: this image's build: the LimeSurvey version and build number and a hash of the installer folder
# and the package.
ls_image_build() {
    head -n 1 /clouve/limesurvey/image-build 2>/dev/null
}

# ls_package_stat NAME: "entries" (how many files and folders the package has) or "kb" (its size), as the build
# wrote them to /clouve/limesurvey/package-stats. An image without that file measures the package.
ls_package_stat() {
    local value
    value="$(sed -n "s/^$1=\([0-9]\{1,\}\)\$/\1/p" /clouve/limesurvey/package-stats 2>/dev/null | head -n 1)"
    if [ -z "$value" ]; then
        case "$1" in
            entries) value="$(find "$LS_PACKAGE" 2>/dev/null | wc -l)" ;;
            kb) value="$(du -sk "$LS_PACKAGE" 2>/dev/null | cut -f1)" ;;
        esac
    fi
    printf '%s' "$value"
}
