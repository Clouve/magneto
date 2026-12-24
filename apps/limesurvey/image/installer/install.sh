#!/bin/bash
# A new LimeSurvey site. site.sh sources this file and calls its functions as root, from inside the state folder.
# What touches the web root or runs PHP runs as www-data (ls_www).
#
# An install keeps a stamp, clouve/install-in-progress, from before its first change until after its last check. A start
# that finds the stamp clears what the install had made and installs again (lib.sh, "the install gate"). The stamp holds a
# random token, and the same token goes into a small table in the database: tables are dropped only when the database holds
# that token, so a database that some other install filled is never emptied. The stamp also says mode=full: the code and
# the database. Up to 5.0.2 an install could also fill an empty database under code that was there (mode=database). That
# code is the site's own, which www-data can change, so an install never runs under it now.
#
# The install has a time limit (D503-381): 30 minutes, or CLOUVE_INSTALL_LIMIT_SECONDS. README.md, "How a start decides",
# has the times measured. Past it, what is running is ended and the start stops with its STOPPED line.

# How long a redo waits for the cut install's statements, which the database runs to their end (seconds)
LS_REDO_WAIT=180

# ls_install_stamp: writes the stamp, over a cut install's when there is one, and marks the database with its token.
# Status 1 when either fails.
ls_install_stamp() {
    local token
    token="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    if ! printf 'token=%s\nmode=full\nstarted=%s\nversion=%s\n' "$token" "$(ls_now)" "$pkg_ver" |
        ls_write_file install-in-progress; then
        ls_error "cannot write $LS_CLOUVE/install-in-progress"
        return 1
    fi
    if ! ls_sql "CREATE TABLE clouve_install_in_progress (token CHAR(32) NOT NULL PRIMARY KEY) ENGINE=InnoDB;
        INSERT INTO clouve_install_in_progress (token) VALUES ('$token')"; then
        ls_error "cannot mark the database $DB_NAME as being installed"
        return 1
    fi
}

# ls_install_done: the version file, which is the record that the install finished, then the install stamp goes, then the
# marker table. If the start is killed in between, the version file counts and site.sh removes the rest at the next start.
# Status 1 when the record can't be written.
ls_install_done() {
    if ! printf '%s+%s installed %s\n' "$pkg_ver" "$pkg_build" "$(ls_now)" | ls_write_file version; then
        ls_error "cannot write $LS_CLOUVE/version"
        return 1
    fi
    rm -f -- install-in-progress
    ls_sql "DROP TABLE IF EXISTS clouve_install_in_progress" || :
    ls_log "the install is done"
}

# ls_install: a new site on volumes and a database that hold nothing. The stamp comes before every other write, the claim
# of a new disk's top folder included. Status 1 when it fails.
ls_install() {
    read -r pkg_ver pkg_db pkg_build <<< "$(ls_version "$LS_PACKAGE")"
    ls_install_stamp || return 1
    ls_claim_volumes
    ls_log "new install: copying LimeSurvey $pkg_ver (build $pkg_build) onto the volume"
    if ! ls_copy_package; then
        ls_error "the copy of LimeSurvey onto the volume failed"
        return 1
    fi
    ls_upload_skeleton || { ls_error "the upload volume could not be given the package's skeleton"; return 1; }
    ls_install_database || return 1
    ls_test_pause install-done
    ls_install_done
}

# ls_install_database: writes config.php when it is missing and runs LimeSurvey's own console installer, which
# makes the tables and the admin account. The admin's password reaches it in-process (console-install.php, on its
# stdin), never on a command line or in an environment, and the database password reaches tool.php on its stdin. Status 1 when the installer fails or the database isn't at the package's version afterwards.
ls_install_database() {
    local out rc=0 db_ver
    if ! printf '%s' "$LS_DB_PW" | ls_www php -d display_errors=0 "$LS_INSTALLER/tool.php" write-config; then
        ls_error "config.php could not be written"
        return 1
    fi
    ls_log "installing LimeSurvey's tables and the admin account"
    # shellcheck disable=SC2154  # site.sh, which sources this file, sets ls_admin_pw
    out="$(printf '%s\n' "$ls_admin_pw" | ls_www php "$LS_INSTALLER/console-install.php" 2>&1)" || rc=$?
    db_ver="$(ls_db_version)"
    if [ "$rc" -ne 0 ] || [ "$db_ver" != "$pkg_db" ]; then
        # The installer's output can quote its arguments, so only its first line is logged, without quoted text.
        ls_error "LimeSurvey's installer failed (status $rc, database version '${db_ver:-none}'):" \
            "$(printf '%s' "$out" | head -n 1 | cut -c1-200 | sed "s/'[^']*'/'...'/g")"
        return 1
    fi
    ls_log "LimeSurvey $pkg_ver is installed (database version $db_ver)"
}

# ls_redo_tables: how many tables the database holds beside the marker table. Status 1 when it can't be read.
ls_redo_tables() {
    ls_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name <> 'clouve_install_in_progress'"
}

# ls_redo_quiet: waits, at most LS_REDO_WAIT seconds, until no other connection of the database's user runs a statement:
# the database runs a killed client's statement to its end, and a table it makes after the drop would stay. Status 1, with
# the line that says so, when one still runs then or the list can't be read.
ls_redo_quiet() {
    local end=$((SECONDS + LS_REDO_WAIT)) n said=0
    while :; do
        n=$(ls_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
            AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')" 2> /dev/null) || n=''
        case $n in
            0) return 0 ;;
            '' | *[!0-9]*) gate_redo_failed "the database's running statements can't be read"; return 1 ;;
        esac
        if [ "$said" = 0 ]; then gate_redo_waiting "$n" "$LS_REDO_WAIT"; said=1; fi
        if [ "$SECONDS" -ge "$end" ]; then
            gate_redo_failed "$n of the cut install's database statements still run after $LS_REDO_WAIT s"
            return 1
        fi
        sleep 2
    done
}

# ls_redo_foreign: status 0 when the database holds tables that aren't the cut install's: it doesn't hold the stamp's
# token. redo_tables is then their number. Status 2 when the database can't be read.
ls_redo_foreign() {
    local token db_token
    redo_tables=$(ls_redo_tables) || return 2
    [ "$redo_tables" != 0 ] || return 1
    token=$(sed -n 's/^token=\([0-9a-f]\{32\}\)$/\1/p' install-in-progress | head -n 1)
    db_token=$(ls_sql "SELECT token FROM clouve_install_in_progress" 2> /dev/null | head -n 1)
    [ -z "$token" ] || [ "$db_token" != "$token" ]
}

# ls_redo_install: a start found clouve/install-in-progress, and site.sh has seen that the database's tables are that
# install's. It clears what the install had made (its tables and the code it copied) and installs again. The old stamp
# stays until the new one replaces it. Status 1 when the clearing or the new install fails.
ls_redo_install() {
    gate_redo_line
    ls_redo_quiet || return 1
    ls_drop_all_tables || { gate_redo_failed "its tables could not be dropped"; return 1; }
    # The code the cut-off install copied, and every other name at the top: 5.0.2 began an install on a volume that held
    # other files too, and the installer runs there with the owner's password. Apache never started on it. upload/ stays (a
    # volume of its own, which may hold the customer's files), and so do clouve/ and a new disk's lost+found.
    ls_www find "$LS_ROOT" -mindepth 1 -maxdepth 1 ! -name upload ! -name clouve ! -name lost+found -exec rm -rf -- {} + || { gate_redo_failed "its code could not be removed from $LS_ROOT"; return 1; }
    ls_install
}
