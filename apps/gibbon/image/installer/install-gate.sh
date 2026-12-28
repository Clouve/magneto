# shellcheck shell=bash
# ============================================================================
# install-gate.sh: whether a start installs the app, from a record only root can write (design-kit 14.2 and 15.5)
# ============================================================================
# The same file, byte for byte, in the Moodle, Gibbon, ownCloud, Odoo, WordPress, Nextcloud, SuiteCRM and LimeSurvey
# images (D503-210, D503-212, D503-213, D503-216 to D503-219, D503-1222; tests/install-gate-lib.test.sh compares the
# eight). SuiteCRM and LimeSurvey keep the record in the state folders they had before 5.0.3 and decide in their own
# entrypoint: they take the record's files, the stops and the set-up limit from here, and their lib.sh ("the install
# gate") sets GATE_TOP, GATE_STATE_NAME and the functions that differ. The other images' entrypoint, as root, sources it
# and sets:
#   GATE_APP      the app's name in the log's STOPPED line (moodle, gibbon, owncloud, odoo, wordpress,
#                 nextcloud, suitecrm, limesurvey)
#   GATE_TITLE    the app's name in sentences (Moodle, Gibbon, ownCloud, Odoo, WordPress, Nextcloud)
#   GATE_TOP      the main volume's top folder, where the record's folder S, .clouve-state, lives
#   GATE_VOLUMES  an array of every volume's top folder (GATE_TOP among them)
#   GATE_GONE     what is gone when the site isn't installed, with its verb ("config.php is gone")
#   GATE_REPAIR   yes when support can put what is gone back from the image (Moodle, Gibbon, ownCloud), no when only a
#                 backup has it (Odoo, whose fact is its database), first when the piece is one repair.sh puts back
#                 only on a site recorded as installed and this site has no record (its first install may have been
#                 cut off before 5.0.3, RV-MKT1 r8 m3): it chooses the stop's last sentence (WORDS 25, 26)
#   GATE_BEFORE_RECORD  empty, or the name of a function gate_decide runs on a site it is about to record as
#                 installed with no record of root's (a site installed before 5.0.3, or whose S was moved aside), after
#                 S's check and the image's own test, right before it writes S/installed (D503-920): Odoo's check of
#                 an admin whose password is still admin, Gibbon's finish of a first install cut inside auto.php. Its
#                 status: 0, the site is recorded; 3, it stopped the start as the gate's stops do (its STOPPED line
#                 and the note are written) and gate_decide returns 3, for the caller to wait (gate_wait); anything
#                 else, it couldn't tell or couldn't finish and logged one ERROR line, and gate_decide returns 1. Only
#                 status 0 writes the record, so a start that can't run the check never records the site, and the
#                 next start runs it again. The check fails closed in its own tools too: it returns 0 only on an
#                 answer it read, never on a status that a failed tool (an interpreter, a library, a file, a command
#                 that isn't there) can give as well (D503-937).
# and defines two functions that only read:
#   gate_app_installed  status 0 when the image's own test finds a finished install, 1 when it finds none, 2 when it
#                       can't tell (a database that can't be read)
#   gate_db_empty       status 0 when the app's database holds none of the site's tables, 1 when it does, 2 when it
#                       can't tell
# S is root's, mode 700, made with mkdir -m 700, and read and written only from inside after a check that the folder
# the subshell sits in is root's with mode 700. www-data (or odoo) owns the top folder, so it can rename S or put
# something of its own at S's name, but it can't write in root's folder. Anything at the name that isn't root's folder
# with mode 700 is moved aside (renamed, never followed) and never read; renamed, it counts as content (15.3).
# In S: `installing` (written just before a first install's first write), `installed` (written after its last write,
# before the site's code, Apache or cron runs), `last-good` (each start that finds the site installed) and
# `needs-attention` (the note of a start that stops). Each holds a UTC time, YYYY-MM-DDTHH:MM:SSZ, except the note.
# gate_decide sets GATE_DECISION, in this order (14.2):
#   1. S/installed is there: installed when the image's own test finds the site installed, stop when it doesn't.
#   2. S/installing is there, S/installed isn't: redo. A first install was cut off, and no site code has run since it
#      began, so the entrypoint removes what that install made and installs again.
#   3. Neither: installed (and S/installed is written, once GATE_BEFORE_RECORD's function, if any, returns 0) when the
#      image's own test finds a finished install, as on every site installed before 5.0.3; install when every volume
#      is new (nothing but a lost+found of root's, and S) and the database holds none of the site's tables; stop
#      otherwise.
# A first install then runs (15.5): the decision (it only reads), the password check (gate_password_check: with no
# password the start stops as below, and the note is its only write), S/installing (gate_set installing), and only then
# every write of the install path, the claim of a new disk's top folder included. A stop logs one line, leaves the note
# and waits (gate_stop or gate_password_check, then gate_wait) while the
# image's stand-in (/clouve/standin/standin.sh) serves its stopped page, so the container keeps running; every later
# start decides the same way and changes nothing on the site. A site that is still installed but whose S was renamed
# (www-data can rename it, 15.3) gets a new S, and the start logs one warning that names the renamed folder (WORDS 37).
# A first install or its redo has a time limit (D503-381; gate_limit_start, below): past it, the start stops the same
# way, with its own STOPPED line, instead of showing the set-up page for good.
# ============================================================================

GATE_STATE_NAME=.clouve-state
# Set by the entrypoint after it sources this file, never taken from the container's environment: gate_decide runs
# the function it names as root.
GATE_BEFORE_RECORD=
# This file's own path, for the set-up limit's wait (_gate_limit_over)
GATE_LIB="${BASH_SOURCE[0]}"
# The signal lines (D503-570): the two STOPPED lines go through signal_line, from installer/clouve-signal.sh next to
# this file, and the set-up limit's kill leaves its writer alone. Every other line goes where the caller's stdout goes,
# which is stderr in an entrypoint that ran signal_start. Nothing is started to read it: some starts read this file while
# their environment still holds the passwords (D506-126).
# shellcheck source=clouve-signal.sh
. "${GATE_LIB%/*}/clouve-signal.sh"

_gate_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
_gate_is_time() { [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; }

# _gate_in DIR CMD...: runs CMD in a subshell inside DIR, after cd -P and a /bin/pwd -P check that the folder reached
# is DIR itself (getcwd: bash's builtin pwd -P reads the path again). A link at DIR or on the way fails, status 125.
_gate_in() {
  local dir="$1"
  shift
  (
    cd -P -- "$dir" 2>/dev/null || exit 125
    [[ "$(/bin/pwd -P)" == "$dir" ]] || exit 125
    "$@"
  )
}

# _gate_dir_ok: in the folder _gate_in moved to, status 0 when it is root's with mode 700. stat reads the folder the
# subshell sits in, so a rename after the move can't change the answer.
_gate_dir_ok() { [[ "$(stat -c %u:%a . 2>/dev/null)" == 0:700 ]]; }

# gate_vet: status 0 when nothing is at S's name, or a folder of root's with mode 700. Anything else there is moved
# aside to .clouve-state.aside-<UTC time>-<pid>, with one warning; status 1 only when it can't be moved.
gate_vet() {
  local aside
  [[ -e "$GATE_TOP/$GATE_STATE_NAME" || -L "$GATE_TOP/$GATE_STATE_NAME" ]] || return 0
  _gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_dir_ok && return 0
  aside="$GATE_STATE_NAME.aside-$(date -u +%Y%m%dT%H%M%SZ)-$$"
  echo "[clouve-start] WARNING: $GATE_TOP/$GATE_STATE_NAME isn't a folder of root's with mode 700, so it is moved aside to $aside and never read"
  _gate_in "$GATE_TOP" mv -T -- "$GATE_STATE_NAME" "$aside" 2>/dev/null && return 0
  echo "[clouve-start] ERROR: can't move $GATE_TOP/$GATE_STATE_NAME aside, so the start stops here" >&2
  return 1
}

_gate_file_here() { _gate_dir_ok && [[ -f "$1" && ! -L "$1" ]]; }

# gate_has NAME: status 0 when S holds a regular file NAME.
gate_has() { _gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_file_here "$1" 2>/dev/null; }

_gate_read_here() { _gate_dir_ok && dd if="$1" iflag=nofollow,nonblock bs=64 count=1 status=none; }

# gate_time NAME: the UTC time S/NAME holds, when it is one (root wrote it); nothing otherwise.
gate_time() {
  local t
  t="$(_gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_read_here "$1" 2>/dev/null)" || return 0
  _gate_is_time "$t" && printf '%s\n' "$t"
  return 0
}

# _gate_write_here NAME: from inside S, standard input into a new file (O_EXCL, never through a link, root's, mode
# 600) renamed over NAME.
_gate_write_here() {
  local tmp=".$1.$$.$RANDOM$RANDOM"
  _gate_dir_ok || return 1
  if ! (umask 077 && dd of="$tmp" conv=excl oflag=nofollow status=none) || ! mv -fT -- "$tmp" "$1"; then
    rm -f -- "$tmp"
    return 1
  fi
  sync -- "$1" . 2>/dev/null || :
}

# _gate_make: makes S (root's, mode 700) when nothing is at its name; status 1 when it can't, or S isn't root's
# folder with mode 700.
_gate_make() {
  local s="$GATE_TOP/$GATE_STATE_NAME"
  if [[ ! -e "$s" && ! -L "$s" ]] && ! _gate_in "$GATE_TOP" mkdir -m 700 -- "$GATE_STATE_NAME" 2>/dev/null; then
    echo "[clouve-start] ERROR: can't make $s" >&2
    return 1
  fi
  if ! _gate_in "$s" _gate_dir_ok; then
    echo "[clouve-start] ERROR: $s isn't a folder of root's with mode 700" >&2
    return 1
  fi
}

# gate_set NAME: writes the time now into S/NAME (making S first). Writing installed also removes installing.
gate_set() {
  local s="$GATE_TOP/$GATE_STATE_NAME"
  _gate_make || return 1
  if ! _gate_now | _gate_in "$s" _gate_write_here "$1"; then
    echo "[clouve-start] ERROR: can't write $s/$1" >&2
    return 1
  fi
  if [[ "$1" == installed ]] && ! _gate_in "$s" rm -f -- installing; then
    echo "[clouve-start] ERROR: can't remove $s/installing" >&2
    return 1
  fi
}

# _gate_other_entry TOP: in a volume's top folder, the first entry that is neither a lost+found folder of root's (not
# a link) nor, in GATE_TOP, S itself.
_gate_other_entry() {
  if [[ "$1" == "$GATE_TOP" ]]; then
    find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$GATE_STATE_NAME" -print -quit
  else
    find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) -print -quit
  fi
}

# gate_volumes_new: status 0 when every volume in GATE_VOLUMES holds nothing but a lost+found of root's (and S). The
# images put nothing at these paths, so this holds on a cluster's new disks and on Docker's named volumes alike.
# Anything else, or a folder that can't be read, is not new.
gate_volumes_new() {
  local dir out
  for dir in "${GATE_VOLUMES[@]}"; do
    out="$(_gate_in "$dir" _gate_other_entry "$dir" 2>/dev/null)" || return 1
    [[ -z "$out" ]] || return 1
  done
}

# _gate_renamed_here: in GATE_TOP, the names of the folders of root's with mode 700 other than S and lost+found, each
# ended by a NUL (www-data chooses the name). www-data can't make such a folder: it is S under another name. Only their
# owner and mode are read.
_gate_renamed_here() {
  find . -mindepth 1 -maxdepth 1 -type d -user root -perm 0700 ! -name lost+found ! -name "$GATE_STATE_NAME" -printf '%f\0'
}

# gate_decide: sets GATE_DECISION to installed, redo, install or stop (the rule above). On installed it writes
# S/installed when it is missing (after GATE_BEFORE_RECORD's function returns 0) and S/last-good; nothing else here
# writes. Status 1, with one line, when the start can't decide (S can't be vetted, or the database can't be read) or
# GATE_BEFORE_RECORD's function fails; status 3 when that function stopped the start. The start stops there, with
# GATE_DECISION empty, and the next one decides again.
gate_decide() {
  local inst=0 db=0 r=0
  GATE_DECISION=
  gate_vet || return 1
  gate_app_installed || inst=$?
  if gate_has installed; then
    case "$inst" in
      0) GATE_DECISION=installed ;;
      1) GATE_DECISION=stop ;;
    esac
  elif gate_has installing; then
    GATE_DECISION=redo
  else
    case "$inst" in
      0) GATE_DECISION=installed ;;
      1)
        GATE_DECISION=stop
        if gate_volumes_new; then
          gate_db_empty || db=$?
          case "$db" in
            0) GATE_DECISION=install ;;
            1) ;;
            *) GATE_DECISION= ;;
          esac
        fi
        ;;
    esac
  fi
  if [[ -z "$GATE_DECISION" ]]; then
    echo "[clouve-start] ERROR: $GATE_TITLE's database can't be read, so this start can't tell whether $GATE_TITLE is installed. Nothing was changed, and the next start decides again." >&2
    return 1
  fi
  if [[ "$GATE_DECISION" == installed ]]; then
    if ! gate_has installed; then
      # A site with no record: the image's check runs here, after S's check and the test above, and nothing is
      # recorded unless it returns 0 (D503-920).
      if [[ -n "${GATE_BEFORE_RECORD:-}" ]]; then
        if ! declare -F -- "$GATE_BEFORE_RECORD" > /dev/null; then
          echo "[clouve-start] ERROR: the check that runs before $GATE_TITLE is recorded as installed ($GATE_BEFORE_RECORD) isn't in this image, so the start ends here. Nothing was changed." >&2
          GATE_DECISION=
          return 1
        fi
        "$GATE_BEFORE_RECORD" || r=$?
        if ((r != 0)); then
          GATE_DECISION=
          ((r == 3)) && return 3
          return 1
        fi
      fi
      gate_set installed || return 1
      echo "[clouve-start] Recorded that $GATE_TITLE is installed on this volume ($GATE_TOP/$GATE_STATE_NAME/installed)"
      _gate_in "$GATE_TOP" _gate_renamed_here 2>/dev/null | while IFS= read -r -d '' name; do
        printf -v name '%q' "$name"
        echo "[clouve-start] $GATE_TOP/$name looks like $GATE_TITLE's state folder under another name. It isn't read; a new one was made at $GATE_TOP/$GATE_STATE_NAME. Support can remove the old one."
      done
    elif gate_has installing; then
      # A start cut between gate_set installed's write and its removal of installing left both.
      _gate_in "$GATE_TOP/$GATE_STATE_NAME" rm -f -- installing || return 1
    fi
    gate_set last-good || return 1
  fi
}

# gate_password_check VARIABLE FROM TO: before a first install (install or redo), status 0 when VARIABLE holds the
# admin's password. Otherwise the start stops as the gate's other stops do (D503-665): one STOPPED line that names
# VARIABLE, the note S/needs-attention with that line's reason (FROM and TO as gate_stop takes them), and status 1: the
# caller then waits (gate_wait) with the stand-in's stopped page up, so on-call finds the stand-in's header and the
# note. The note's kind is password (D503-910): no repair or restore fixes this stop, the deployment's password does.
# Nothing on the site is written; the next start after the deployment's settings give a password installs, and
# removes the note (gate_clear_note).
gate_password_check() {
  [[ -n "${!1:-}" ]] && return 0
  _gate_stop_log "$1 is empty, so $GATE_TITLE isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed." \
    "$(_gate_stop_since)" "${2:-}" "${3:-}" "$(gate_time last-good)" password
  return 1
}

# gate_redo_line: the line a redo logs first (WORDS 36), with the time the cut install began.
gate_redo_line() {
  local since
  since="$(gate_time installing)"
  [[ -z "$since" ]] || since=" on ${since%%T*} ${since:11:5} UTC"
  echo "[clouve-start] $GATE_TITLE's first install on this volume was cut off$since, so it is done again from the start: the cut install's tables and files are removed first."
}

# gate_redo_waiting N SECONDS: the line a redo logs once when it waits, at most SECONDS, for N statements of the cut
# install (WORDS 36).
gate_redo_waiting() {
  echo "[clouve-start] waiting up to $2 s for the cut install's database statements to end ($1 still running)"
}

# gate_redo_failed WHAT: the line a redo logs when it can't go on (WORDS 36), with what is left; the caller then ends
# the start, and S/installing stays, so the next start runs the redo again.
gate_redo_failed() {
  echo "[clouve-start] $GATE_TITLE's first install can't be done again yet: $1. Nothing else was changed, and the next start tries again." >&2
}

_gate_note_since_here() {
  local note line
  _gate_dir_ok && [[ -f needs-attention && ! -L needs-attention ]] || return 0
  note="$(dd if=needs-attention iflag=nofollow,nonblock bs=4096 count=1 status=none)" || return 0
  line="$(grep -m1 '^since=' <<< "$note")" || return 0
  printf '%s\n' "${line#since=}"
}

# gate_stop FROM TO: the start stops. It logs WORDS 25's line, "[clouve-start] STOPPED <app>: ...", and leaves the
# note S/needs-attention for the AI Assistant (reason, since, from, to, kind=repair, last_good; root's, mode 600).
# since is when the first stop of this kind began (kept from the note), last_good the last start that found the site
# installed. The last sentence says what support does (design-kit 14.2, d6 m4): the repair first, which puts the
# missing piece back from the image and loses nothing (GATE_REPAIR=yes); where only a backup has it, the restore from
# the newest backup before since, or before last_good; on a site with no record whose piece repair.sh puts back only
# with one (GATE_REPAIR=first), the README's steps for a first install cut before 5.0.3, or the restore for a site that
# served. The caller then waits (gate_wait). Nothing else is changed.
gate_stop() {
  local since last reason
  since="$(_gate_stop_since)"
  last="$(gate_time last-good)"
  reason="$GATE_GONE, but this volume already holds a site, so it isn't installed again. An install would run the site's own files with the owner's password. Nothing was changed."
  if [[ "${GATE_REPAIR:-no}" == yes ]]; then
    reason+=" Clouve support puts the missing piece back from the image, which keeps everything on the site."
  elif [[ "${GATE_REPAIR:-no}" == first ]]; then
    reason+=" There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the site never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support restores it from a backup."
  elif [[ -n "$last" ]]; then
    reason+=" Clouve support restores the deployment from its newest backup from before ${since%%T*}, or, if the site stops the same way on that one, from before ${last%%T*}. What changed on the site after that backup is lost."
  else
    reason+=" Clouve support restores the deployment from its newest backup from before ${since%%T*}, or an older one if the site stops the same way on that one. What changed on the site after that backup is lost."
  fi
  _gate_stop_log "$reason" "$since" "$1" "$2" "$last"
}

# _gate_stop_since: the note's since when an earlier stop left one, else the time now.
_gate_stop_since() {
  local since
  since="$(_gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_note_since_here 2>/dev/null)" || since=""
  _gate_is_time "$since" || since="$(_gate_now)"
  printf '%s\n' "$since"
}

# _gate_stop_log REASON SINCE FROM TO LAST_GOOD [KIND]: a stop's one line, "[clouve-start] STOPPED <app>: REASON"
# (the form D503-361's alert matches, on the container's stdout through signal_line), and its note. KIND is the note's
# kind: repair, the default, or password for a stop that only the deployment's password ends (gate_password_check, and
# Odoo's admin whose password is still admin; D503-910).
_gate_stop_log() {
  signal_line "[clouve-start] STOPPED $GATE_APP: $1"
  _gate_make 2>/dev/null &&
    printf 'reason=%s\nsince=%s\nfrom=%s\nto=%s\nkind=%s\nlast_good=%s\n' "$1" "$2" "$3" "$4" "${6:-repair}" "$5" |
    _gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_write_here needs-attention ||
    echo "[clouve-start] WARNING: the note $GATE_TOP/$GATE_STATE_NAME/needs-attention couldn't be written"
}

# gate_clear_note: a start that goes on removes a note an earlier stop left.
gate_clear_note() {
  gate_has needs-attention || return 0
  _gate_in "$GATE_TOP/$GATE_STATE_NAME" rm -f -- needs-attention
}

# gate_wait [CMD...]: starts the stand-in's stopped page (standin_start, when the image sources standin.sh; WORDS 34),
# which answers the health check, then CMD detached (the clouve-ops sshd's start, where the image has one), then waits
# for the stop signal with no app running: the container keeps running for support and the AI Assistant, and stops at
# once when asked: on SIGTERM, SIGINT, or SIGWINCH, the stop signal of the Moodle and Gibbon images (php's Apache image
# sets STOPSIGNAL SIGWINCH, Apache's graceful stop; without it a stopped site's container waited out its whole grace
# period).
gate_wait() {
  if declare -F standin_start > /dev/null; then
    standin_start stopped
  fi
  if (($#)); then
    ("$@" &)
  fi
  trap 'exit 0' TERM INT WINCH
  while :; do
    sleep 3600 &
    wait $!
  done
}

# ============================================================================
# The set-up limit (D503-381)
# ============================================================================
# While a first install or its redo runs, the stand-in's set-up page answers the health check, so a set-up that hangs
# would keep the page up for good, with the pod ready and no alert. gate_limit_start, called right after the set-up
# page starts, gives the set-up a time limit; gate_limit_end, right before the stand-in stops and the app starts, ends
# it. Past the limit, a watchdog (a child of the entrypoint) sends the entrypoint SIGUSR1, then ends every other
# process below the entrypoint (all of them stopped first, then killed; again every 5 s): the hung step returns, and the
# entrypoint's trap stops the start as a gate stop does: one STOPPED line (_gate_limit_stop), the note, the stopped
# page and the wait (gate_wait). S/installing stays, so the next start redoes the install from the start. The limit is
# the entrypoint's default (above the slowest first install measured, the image's README says which), or
# CLOUVE_INSTALL_LIMIT_SECONDS when that is a whole number from 30 to 86400.
# The stop doesn't depend on that trap (D503-940): when the watchdog ends a step, bash can end the shell under set -e
# with the step's status and never run the trap. So the watchdog leaves a mark (GATE_LIMIT_MARK) before its first
# SIGUSR1, and an EXIT trap makes the same stop when the shell ends with the mark there. No entrypoint may set an EXIT
# trap of its own while the limit runs.
# Where the entrypoint execs into the app's own start before the set-up ends (ownCloud), the trap goes with the exec:
# gate_limit_start leaves the settings in GATE_LIMIT_DIR (root's, mode 700), and a hook that the app's own start sources
# calls gate_limit_arm, which sets the trap again in that shell. Between an exec and its hook no trap is set; the
# watchdog then keeps ending what runs below the entrypoint, which ends the start (as a failed install does), and the
# next start redoes the install.

GATE_LIMIT_DIR=/run/clouve-gate
GATE_LIMIT_MARK=""  # the mark's path while a limit runs and GATE_LIMIT_DIR is root's (gate_limit_start, gate_limit_arm)

# _gate_limit_seconds DEFAULT: CLOUVE_INSTALL_LIMIT_SECONDS when it is a whole number from 30 to 86400, else DEFAULT
# (with a warning when it is set to something else).
_gate_limit_seconds() {
  local v="${CLOUVE_INSTALL_LIMIT_SECONDS:-}"
  if [[ "$v" =~ ^[1-9][0-9]{1,4}$ ]] && ((v >= 30 && v <= 86400)); then
    echo "$v"
    return
  fi
  [[ -z "$v" ]] || echo "[clouve-start] WARNING: CLOUVE_INSTALL_LIMIT_SECONDS isn't a whole number of seconds from 30 to 86400, so the set-up's limit is $(_gate_duration "$1")" >&2
  echo "$1"
}

# _gate_duration SECONDS: "60 minutes", "1 minute" or "45 seconds".
_gate_duration() {
  if (($1 % 60)); then
    echo "$1 seconds"
  elif (($1 == 60)); then
    echo "1 minute"
  else
    echo "$(($1 / 60)) minutes"
  fi
}

# _gate_below PID [SKIP...]: every process below PID, one per line; each SKIP, the process that asks, the signal writer
# (signal_writer_pids: where the entrypoint is PID 1, the writer is below it too, and the STOPPED line after a kill
# goes through it) and what is below them are left out. From /proc: a process's parent is the field after its state,
# after the last ") " of its stat.
_gate_below() {
  local root="$1" f s pid ppid p c
  local -A kids=() skip=()
  shift
  skip[$BASHPID]=1
  for p in "$@" $(signal_writer_pids); do
    if [[ "$p" =~ ^[0-9]+$ ]]; then skip[$p]=1; fi
  done
  for f in /proc/[0-9]*/stat; do
    { read -r s < "$f"; } 2> /dev/null || continue
    pid="${f#/proc/}"
    pid="${pid%/stat}"
    s="${s##*) }"
    ppid="${s#* }"
    ppid="${ppid%% *}"
    kids[$ppid]+=" $pid"
  done
  local queue=("$root")
  while ((${#queue[@]})); do
    p="${queue[0]}"
    queue=("${queue[@]:1}")
    for c in ${kids[$p]:-}; do
      [[ -z "${skip[$c]:-}" ]] || continue
      echo "$c"
      queue+=("$c")
    done
  done
}

# _gate_limit_ours PID: PID is the watchdog of this process: a whole number, alive (not a zombie), and this process's
# child (the watchdog stays the entrypoint's child through every exec).
_gate_limit_ours() {
  local s
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  { read -r s < "/proc/$1/stat"; } 2> /dev/null || return 1
  s="${s##*) }"
  [[ "${s%% *}" != Z ]] || return 1
  s="${s#* }"
  [[ "${s%% *}" == "$$" ]]
}

# _gate_limit_marked: the limit passed (the watchdog's mark is there). Builtins only: while the watchdog may still end
# processes, a program started here could be one of them.
_gate_limit_marked() { [[ -n "$GATE_LIMIT_MARK" && -f "$GATE_LIMIT_MARK" ]]; }

# _gate_limit_pause SECONDS: the watchdog's sleep, which a request to end cuts short (its trap ends sp). A request that came
# before sp was set has ended nothing, so it is looked at once more.
_gate_limit_pause() {
  sleep "$1" &
  sp=$!
  [[ -z "$ended" ]] || kill "$sp" 2> /dev/null || true
  wait "$sp" || true
  sp=""
}

# _gate_limit_watch SECONDS MAIN: the watchdog. Sleeps SECONDS and leaves its mark. Then, while MAIN lives, a round every 5 s:
# SIGUSR1 to MAIN; SIGSTOP to every process below MAIN, parents before their children, until no new one shows; SIGKILL to
# them all. The set-up page and a sshd that the start had started go too: gate_wait starts both again.
# They are stopped first because the end of one wakes others: a step whose child has ended goes on to its next command, and
# the start, whose step has ended, ends this watchdog. SIGKILL and not SIGTERM, because a child can hold SIGTERM back. What a
# step would have removed at its end stays: the next start clears a cut install.
# SIGTERM (_gate_limit_unwatch) is a request to end: a sleep ends at once, but a round goes on to its end, so nothing is
# left stopped. A kill may find its process gone: none of them ends the watchdog under the entrypoint's set -e.
_gate_limit_watch() {
  local main="$2" me="$BASHPID" sp="" ended="" pid new
  local -A seen=()
  trap 'ended=1; [[ -z "$sp" ]] || kill "$sp" 2> /dev/null || true' TERM
  exec < /dev/null
  _gate_limit_pause "$1"
  [[ -z "$ended" ]] || exit 0
  [[ -z "$GATE_LIMIT_MARK" ]] || : > "$GATE_LIMIT_MARK" || true
  while [[ -z "$ended" ]] && kill -0 "$main" 2> /dev/null; do
    kill -USR1 "$main" 2> /dev/null || true
    seen=()
    new=1
    while [[ -n "$new" ]]; do
      new=""
      for pid in $(_gate_below "$main" "$me"); do
        [[ -z "${seen[$pid]:-}" ]] || continue
        seen[$pid]=1
        new=1
        kill -STOP "$pid" 2> /dev/null || true
      done
    done
    for pid in "${!seen[@]}"; do
      kill -KILL "$pid" 2> /dev/null || true
    done
    [[ -n "$ended" ]] || _gate_limit_pause 5
  done
}

# gate_limit_start DEFAULT TO [CMD...]: the set-up's limit starts (right after the set-up page). DEFAULT is the image's
# limit in seconds, TO the image's version for the note, CMD what gate_wait starts after a stop (the clouve-ops sshd's
# start, where the image has one). Sets the traps and starts the watchdog; leaves the settings in GATE_LIMIT_DIR for
# gate_limit_arm.
gate_limit_start() {
  GATE_LIMIT="$(_gate_limit_seconds "$1")"
  GATE_LIMIT_TO="$2"
  shift 2
  GATE_LIMIT_CMD=("$@")
  GATE_LIMIT_MARK=""
  # a container started again keeps its files: a mark of an earlier start isn't this one's
  if { { [[ -d "$GATE_LIMIT_DIR" ]] || mkdir -m 700 "$GATE_LIMIT_DIR"; } && [[ "$(stat -c %u:%a "$GATE_LIMIT_DIR")" == 0:700 ]] &&
    rm -f -- "$GATE_LIMIT_DIR/over"; } 2> /dev/null; then
    GATE_LIMIT_MARK="$GATE_LIMIT_DIR/over"
  fi
  trap _gate_limit_over USR1
  trap _gate_limit_exit EXIT
  _gate_limit_watch "$GATE_LIMIT" "$$" &
  GATE_LIMIT_PID=$!
  if [[ -n "$GATE_LIMIT_MARK" ]] && {
    { declare -p GATE_APP GATE_TITLE GATE_TOP GATE_LIMIT GATE_LIMIT_TO GATE_LIMIT_CMD GATE_LIMIT_PID
      declare -p STANDIN_APP STANDIN_TITLE STANDIN_PORT STANDIN_PATHS STANDIN_ASSISTANT 2> /dev/null || true; } |
      sed 's/^declare -/declare -g -/' > "$GATE_LIMIT_DIR/limit.new" &&
    mv -fT -- "$GATE_LIMIT_DIR/limit.new" "$GATE_LIMIT_DIR/limit"; } 2> /dev/null; then
    return 0
  fi
  rm -f -- "$GATE_LIMIT_DIR/limit" 2> /dev/null
  echo "[clouve-start] WARNING: the set-up's limit couldn't be written to $GATE_LIMIT_DIR, so it holds only until $GATE_TITLE's own start begins" >&2
}

# gate_limit_arm: in a shell the entrypoint exec'd into before the set-up ended (a hook the app's own start sources),
# reads the settings gate_limit_start left and sets the traps again. Does nothing when no limit runs for this process.
gate_limit_arm() {
  local f="$GATE_LIMIT_DIR/limit"
  [[ "$(stat -c %u:%a "$GATE_LIMIT_DIR" 2> /dev/null)" == 0:700 && -f "$f" && ! -L "$f" ]] || return 0
  # shellcheck disable=SC1090  # root's, in root's folder, written by gate_limit_start
  . "$f" || return 0
  _gate_limit_ours "${GATE_LIMIT_PID:-}" || return 0
  GATE_LIMIT_MARK="$GATE_LIMIT_DIR/over"
  trap _gate_limit_over USR1
  trap _gate_limit_exit EXIT
}

# _gate_limit_unwatch PID: ends the watchdog, when PID is this process's, and returns once it is gone, so after the
# round it may be in. Nothing it runs
# before then can be ended by the watchdog and end this shell under set -e (D503-940): builtins, but for the sleep
# where the watchdog is no job of this shell (after an exec), whose status isn't read.
_gate_limit_unwatch() {
  local i
  _gate_limit_ours "$1" || return 0
  kill "$1" 2> /dev/null || true
  wait "$1" 2> /dev/null || true
  for ((i = 0; i < 50; i++)); do
    _gate_limit_ours "$1" || return 0
    sleep 0.1 || true
  done
}

# gate_limit_end: the set-up ended in time (right before the stand-in stops and the app starts): the watchdog ends, the
# traps go, and the settings are removed. When the limit passed at that moment (the mark is there), the watchdog may
# have ended part of what the set-up started, so the start stops as past the limit. Does nothing when no limit runs.
# SIGUSR1 is ignored, not back to its default, until the watchdog is gone: the default would end this shell.
gate_limit_end() {
  local pid="${GATE_LIMIT_PID:-}" f="$GATE_LIMIT_DIR/limit"
  trap '' USR1
  if [[ -z "$pid" && "$(stat -c %u:%a "$GATE_LIMIT_DIR" 2> /dev/null)" == 0:700 && -f "$f" && ! -L "$f" ]]; then
    pid="$(sed -n 's/^declare -g -- GATE_LIMIT_PID="\([0-9]*\)"$/\1/p' "$f")"
  fi
  _gate_limit_unwatch "$pid"
  if _gate_limit_marked; then _gate_limit_over; fi
  rm -f -- "$f" 2> /dev/null || true
  GATE_LIMIT_PID=""
  GATE_LIMIT_MARK=""
  trap - USR1 EXIT
}

# _gate_limit_stop SECONDS: the line and note of a set-up that ran past its limit (WORDS 38).
_gate_limit_stop() {
  local d since last reason
  d="$(_gate_duration "$1")"
  since="$(_gate_stop_since)"
  last="$(gate_time last-good)"
  if gate_has installed; then
    reason="$GATE_TITLE's first install finished, but the start didn't reach $GATE_TITLE within $d, so it was stopped and nothing more was changed. Clouve support starts the container again, and the next start goes on with the installed site."
  else
    reason="$GATE_TITLE's first install didn't finish within $d, so it was stopped and nothing more was changed. The site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs $GATE_TITLE again from the start."
  fi
  _gate_stop_log "$reason" "$since" "" "${GATE_LIMIT_TO:-}" "$last"
}

# _gate_limit_exit: the EXIT trap. The shell ends with the watchdog's mark there: the stop (D503-940). With no mark the
# shell ends as it would have, with its own status.
_gate_limit_exit() {
  if _gate_limit_marked; then _gate_limit_over; fi
}

# _gate_limit_over: the trap (SIGUSR1 from the watchdog), and the EXIT trap's stop. The watchdog ends first, then
# whatever the set-up left running (the set-up page's stand-in too), and the start stops: its line and note, then the
# stopped page and the wait. bash runs no trap while one runs, so a wait in this one would never end on SIGTERM: this
# process execs a new shell for it, with this file, standin.sh and the stand-in's settings. Never returns.
_gate_limit_over() {
  local pid lib="" v settings=()
  trap '' USR1
  _gate_limit_unwatch "${GATE_LIMIT_PID:-}"
  rm -f -- "$GATE_LIMIT_DIR/limit" 2> /dev/null || true
  for pid in $(_gate_below "$$"); do
    kill -KILL "$pid" 2> /dev/null || true
  done
  # A step killed above may have written part of a line with no newline. Where no signal writer runs, the STOPPED line
  # goes to the same stream and must start a line of its own, or the alert, which matches it only there, misses the
  # stop (D503-573); with the writer this ends the part line on stderr. After a whole line this is an empty one.
  printf '\n'
  _gate_limit_stop "${GATE_LIMIT:-0}"
  if declare -F standin_stop > /dev/null; then
    standin_stop
    lib="${STANDIN_HOME:-}/standin.sh"
    [[ -f "$lib" ]] || lib=""
  fi
  for v in STANDIN_APP STANDIN_TITLE STANDIN_PORT STANDIN_PATHS STANDIN_ASSISTANT; do
    if [[ -v "$v" ]]; then settings+=("$v=${!v}"); fi
  done
  # The mark goes last: if anything above ends this shell, the EXIT trap makes the stop again
  if [[ -n "$GATE_LIMIT_MARK" ]]; then rm -f -- "$GATE_LIMIT_MARK" 2> /dev/null || true; fi
  trap - USR1
  # shellcheck disable=SC2016  # for the new shell
  exec env "${settings[@]}" bash -c 'set -e; . "$0"; if [[ -n "$1" ]]; then . "$1"; fi; shift; gate_wait "$@"' \
    "$GATE_LIB" "$lib" "${GATE_LIMIT_CMD[@]}"
}
