# shellcheck shell=bash
# ============================================================================
# clouve-signal.sh: the container's signal lines (D503-570)
# ============================================================================
# Clouve's alerts count lines of a Clouve app container's stdout (strato's site-stopped and upgrade-gave-up policies).
# So only Clouve's own signal lines may reach that stream: never the app's output, and never a visitor's text that the
# app logs. This file keeps it so for every process the start runs, not only for those a check finds alive:
#   signal_start, the entrypoint's first command, starts the writer: one process of root's, in a session of its own,
#   whose stdout is the container's stdout, whose stdin is the FIFO /run/clouve-signal/lines (a folder of root's with
#   mode 700, the FIFO mode 600), which has no other open file, and whose environment is empty (it lives as long as
#   the container and needs none of the start's passwords). Then the entrypoint's shell moves its own stdout
#   to stderr (exec 1>&2) and keeps no copy. Nothing forks before signal_start, and after it no process but the writer
#   holds a way to stdout; a process that isn't root can't open the FIFO, nor the writer's /proc/<pid>/fd/1.
#   signal_line TEXT writes one signal line, the only way one is written. The writer copies a line to stdout only when
#   it starts with a lower-case tag in brackets and a space ("[clouve-start] ", "[limesurvey] ", "[suitecrm] ") and
#   drops any other with a note on stderr.
# The start runs these functions before it unsets the container's passwords, so every program they start (dd, rm,
# mkdir, mkfifo, setsid, env, find, sleep, timeout, id) gets PATH alone as its environment (_signal_bare, D503-771):
# none of them holds a password for the moment it runs. Bash's exec -c starts each with an empty environment, so an
# entry whose name isn't a shell name (X-PASSWORD, which bash keeps, passes on and can't unset) goes too (D503-887).
# The same file, byte for byte, in all eight images (apps/odoo's is the master; tests/install-gate-lib.test.sh checks
# the copies), next to the entrypoint. tests/clouve-signal.test.sh tests it; tests/lib/stdout-check.sh checks a
# running container. Needs bash, GNU dd (oflag=nonblock), timeout, setsid, env, mkfifo and find, which
# all eight have.

SIGNAL_DIR=/run/clouve-signal
SIGNAL_FIFO=/run/clouve-signal/lines

# The writer's program (bash -c). Its stdin is the FIFO opened for reading and writing, so it never reads an end of
# file. A write to stdout that fails loses that line only (SIGPIPE ignored).
# shellcheck disable=SC2016  # the writer's own variables
_SIGNAL_WRITER='trap "" PIPE HUP
export LC_ALL=C
re="^\\[[a-z][a-z-]*\\] "
while IFS= read -r l; do
  if [[ "$l" =~ $re ]]; then
    printf "%s\n" "$l"
  else
    printf "[clouve-signal] a line with no tag was dropped: %s\n" "${l:0:200}" >&2
  fi
done'

# _signal_alive: status 0 when the FIFO has a reader, the writer. A write-open that doesn't wait fails at once (ENXIO)
# when nobody reads it: after a docker restart, which keeps /run/clouve-signal but none of the container's processes,
# or after the writer ended. A pid file would be stale then, and a PID can be reused, so the FIFO itself is asked.
_signal_alive() {
  [[ -p "$SIGNAL_FIFO" ]] &&
    _signal_bare dd of="$SIGNAL_FIFO" oflag=nonblock conv=notrunc,nocreat count=0 status=none < /dev/null 2> /dev/null
}

# _signal_bare PROGRAM ARGS...: runs PROGRAM with PATH as its whole environment (D503-771). A subshell execs env with
# exec -c, which gives env an empty environment, and env starts PROGRAM with PATH alone, so no process ever holds a
# password the start still has: a plain env -i would (env itself would start with the whole environment), and so
# would a value given on a command line. An unset of each exported name would miss an entry whose name isn't a shell
# name (D503-887). The writer's start, a background job, writes the same step out itself, since a background call of
# this function would leave a shell waiting for the writer.
_signal_bare() {
  (exec -c env PATH="$PATH" "$@")
}

# signal_start: the entrypoint's first command, as root, before anything that can fork. Starts the writer unless one is
# alive (the LimeSurvey, SuiteCRM and Nextcloud entrypoints run again through an exec, and their second call keeps the
# one writer), then moves this shell's stdout to stderr, and returns once the writer has the FIFO as its stdin (within
# 2 s), so signal_writer_pids finds it from then on. When the writer can't start, one line on stderr says why, and
# this shell keeps its stdout: signal lines then reach it as they did before the writer (signal_line), and so can any
# other output, until a start that can start it.
signal_start() {
  local fd c why=""
  if _signal_alive; then
    exec 1>&2
    return 0
  fi
  [[ "$EUID" == 0 ]] || why="it runs as $(_signal_bare id -un 2> /dev/null || echo "uid $EUID"), not root"
  for c in setsid env dd timeout mkfifo find; do
    [[ -n "$why" ]] || command -v "$c" > /dev/null || why="this image has no $c"
  done
  if [[ -z "$why" ]]; then
    if _signal_bare rm -rf -- "$SIGNAL_DIR" && _signal_bare mkdir -m 700 -- "$SIGNAL_DIR" &&
      _signal_bare mkfifo -m 600 -- "$SIGNAL_FIFO" && exec {fd}<> "$SIGNAL_FIFO"; then
      # The writer gets the FIFO as its stdin and inherits stdout and stderr; this shell's copy of the FIFO closes
      # after the fork, so the FIFO is never without a reader in between. The outer subshell ends at once: the writer
      # is nobody's job, so no wait in the entrypoint waits for it. The inner one is _signal_bare's step, so that env,
      # setsid and the second env start with PATH alone, the writer with nothing, and the writer's own process is the
      # job's.
      ( (
        exec -c env PATH="$PATH" setsid env -i bash -c "$_SIGNAL_WRITER" clouve-signal-writer <&"$fd" {fd}<&-
      ) & )
      exec {fd}<&-
      exec 1>&2
      # The wait forks (find, sleep), so it comes after stdout moved.
      for c in {1..100}; do
        [[ -z "$(signal_writer_pids)" ]] || break
        _signal_bare sleep 0.02
      done
      return 0
    fi
    why="$SIGNAL_FIFO couldn't be made"
    _signal_bare rm -rf -- "$SIGNAL_DIR" 2> /dev/null
  fi
  echo "[clouve-signal] ERROR: the signal writer didn't start ($why), so this container's stdout stays open to every process, and Clouve's alerts can't trust it" >&2
  return 0
}

# signal_line TEXT...: writes one signal line. Control characters, newlines included, are removed, so a reason that
# quotes an app's text can't add a line, and the line is cut to 1000 bytes, under PIPE_BUF (4096), so that two
# writers' lines never interleave. dd opens the FIFO without waiting and writes the line in one write, inside timeout:
# with no reader the open fails at once, and a full FIFO fails the write instead of blocking, so a dead writer never
# holds the start up. Then one line on stderr, "[clouve-signal] LOST <line>", and status 0: the start goes on, and its
# note and stand-in still say what happened. Once the line is in the FIFO, signal_line waits (up to 2 s) until the
# writer has read it and written what it makes of it, by the writer's byte counts in /proc/<pid>/io: a start that
# ends right after a signal line (its PID 1 exits, and every process in the container with it) would otherwise take
# the line along, unread (6 of 20 such starts lost it). With other signal lines written at the same time the counts
# can pass on theirs first. Only where no writer was ever started (no /run/clouve-signal: an entrypoint before the
# writer, or signal_start's ERROR above, which removes the folder) does the line go to this process's stdout, as
# before. Anyone can see whether the folder is there; a process that isn't root can't reach the FIFO in it, so its line
# is LOST too, never quietly on its stdout, which is stderr after signal_start (D503-673). Always status 0.
signal_line() {
  local LC_ALL=C line="$*" w r0 w0 note want re='^\[[a-z][a-z-]*\] '
  line="${line//[$'\001'-$'\037'$'\177']/}"
  line="${line:0:1000}"
  if [[ ! -e "$SIGNAL_DIR" && ! -L "$SIGNAL_DIR" ]]; then
    printf '%s\n' "$line"
    return 0
  fi
  w="$(signal_writer_pids)"
  w="${w%%$'\n'*}"
  if [[ -n "$w" ]] && _signal_io "$w"; then
    r0="$_SIGNAL_RCHAR" w0="$_SIGNAL_WCHAR"
  else
    w=""
  fi
  if ! printf '%s\n' "$line" | _signal_bare timeout 2 dd of="$SIGNAL_FIFO" bs=4096 iflag=fullblock oflag=nonblock \
    conv=notrunc,nocreat status=none 2> /dev/null; then
    printf '[clouve-signal] LOST %s\n' "$line" >&2
    return 0
  fi
  [[ -n "$w" ]] || return 0
  if [[ "$line" =~ $re ]]; then
    want=$((${#line} + 1))
  else
    note="[clouve-signal] a line with no tag was dropped: ${line:0:200}"
    want=$((${#note} + 1))
  fi
  for _ in {1..100}; do
    _signal_io "$w" || break
    ((_SIGNAL_RCHAR < r0 + ${#line} + 1 || _SIGNAL_WCHAR < w0 + want)) || break
    _signal_bare sleep 0.02
  done
  return 0
}

# _signal_io PID: sets _SIGNAL_RCHAR and _SIGNAL_WCHAR to the bytes the process has read and written (/proc/PID/io,
# which root can read for root's processes); status 1 when they can't be read.
_signal_io() {
  local k v
  _SIGNAL_RCHAR="" _SIGNAL_WCHAR=""
  {
    while read -r k v; do
      case "$k" in
        rchar:) _SIGNAL_RCHAR="$v" ;;
        wchar:) _SIGNAL_WCHAR="$v" ;;
      esac
    done < "/proc/$1/io"
  } 2> /dev/null
  [[ "$_SIGNAL_RCHAR" =~ ^[0-9]+$ && "$_SIGNAL_WCHAR" =~ ^[0-9]+$ ]]
}

# signal_writer_pids: the PIDs of the processes whose stdin is the FIFO (the writer), one per line. Needs root. The
# set-up limit's kill (install-gate.sh's _gate_below) leaves them out, since the STOPPED line it writes after the kill
# goes through the writer.
signal_writer_pids() {
  local p
  while IFS= read -r p; do
    p="${p#/proc/}"
    echo "${p%%/*}"
  done < <(
    exec -c env PATH="$PATH" find /proc/[0-9]*/fd/0 -maxdepth 0 -lname "$SIGNAL_FIFO" 2> /dev/null
  )
}
