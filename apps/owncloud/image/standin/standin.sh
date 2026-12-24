# shellcheck shell=bash
# ============================================================================
# The stand-in: a static page on the app's port while the app isn't serving (design-kit 14.2, d6 m3)
# ============================================================================
# One file set, the same in every image that has it (tests/standin.test.sh compares the copies): this file, answer.sh
# and page.html.tpl in the image's standin/ folder, which the Dockerfile copies to /clouve/standin with a static
# busybox (/clouve/standin/busybox). The entrypoint sources this file, sets STANDIN_APP, STANDIN_TITLE, STANDIN_PORT,
# STANDIN_PATHS and STANDIN_ASSISTANT, and calls standin_start while the site is stopped at the install gate (kind
# stopped) or while a first install or its redo runs (kind setup), and standin_stop before the app takes the port.
#
# What it answers (WORDS 34): GET or HEAD of / and of the health check's paths (STANDIN_PATHS) get 200 and the page;
# everything else gets 503 with Retry-After: 30 and the page's title as text. Every answer has the header
# X-Clouve-Standin: <app>, by which the platform's checks, the skills and ./test.sh tell it from the app, and
# Cache-Control: no-store. Nothing in an answer comes from the request or from a volume, and it runs no PHP.
#
# busybox httpd, as AI Studio's page uses, can't add a header to a file it serves or answer 503 for a path it doesn't
# have, so busybox nc listens instead (-ll: one answer.sh per connection). It runs as nobody with an empty environment
# (no CLOUVE_OPS_PASSWORD, no database password), through setpriv, which keeps only the capability to bind a port below
# 1024 when STANDIN_PORT is one, and answer.sh runs with no capability at all. setpriv also sets no_new_privs and empties
# the bounding set (but that capability), so no setuid program in the image (sudo, su, exim4) gives the listener or an
# answer anything back, and neither inherits a file the caller has open (RV-MKT1 r8 m2). The pages are made here, as
# root, in /run/clouve-standin, which only root can write, with the listener's PID in its pid file.
#   STANDIN_APP        the header's value and the folder's tag: lower-case letters, digits and hyphens (moodle)
#   STANDIN_TITLE      the app's name in the page (Moodle): letters, digits and spaces
#   STANDIN_PORT       the app's port (80)
#   STANDIN_PATHS      the health check's paths that answer 200 besides /, space-separated (/index.php), or empty
#   STANDIN_ASSISTANT  yes when the deployment has the AI Assistant (the stopped page says to ask it), else no
# standin_start and standin_stop never end the start: a stand-in that can't start logs one warning, and the start goes
# on as it would without one.

STANDIN_HOME=/clouve/standin
STANDIN_RUN=/run/clouve-standin
STANDIN_PID=""

# _standin_listening PORT: status 0 while something listens on PORT in this container.
_standin_listening() {
  local hex
  hex="$(printf '%04X' "$1")"
  grep -qE "^ *[0-9]+: [0-9A-F]+:$hex [0-9A-F]+:[0-9A-F]+ 0A " /proc/net/tcp /proc/net/tcp6 2> /dev/null
}

# _standin_write NAME TEXT: one file of the stand-in's folder, root's, mode 644, and NAME.len with its length in bytes.
_standin_write() {
  printf '%s' "$2" > "$STANDIN_RUN/$1" && chmod 644 "$STANDIN_RUN/$1" &&
    wc -c < "$STANDIN_RUN/$1" | tr -d ' \n' > "$STANDIN_RUN/$1.len" && chmod 644 "$STANDIN_RUN/$1.len"
}

# _standin_pages KIND: the stand-in's folder for KIND (stopped or setup), made again from page.html.tpl.
_standin_pages() {
  local title text refresh page path
  case "$1" in
    stopped)
      title="$STANDIN_TITLE needs Clouve support"
      text="This site is stopped while Clouve support takes a look. Nothing on it has been removed. If you run this site, contact Clouve support"
      if [[ "${STANDIN_ASSISTANT:-no}" == yes ]]; then text+=", or ask the AI Assistant why it stopped."; else text+="."; fi
      refresh=60
      ;;
    setup)
      title="$STANDIN_TITLE is being set up"
      text="This takes a few minutes. The page will show $STANDIN_TITLE when it's ready."
      refresh=30
      ;;
    *) return 1 ;;
  esac
  page="$(< "$STANDIN_HOME/page.html.tpl")" || return 1
  page="${page//@KIND@/$1}"
  page="${page//@REFRESH@/$refresh}"
  page="${page//@TITLE@/$title}"
  page="${page//@TEXT@/$text}"
  rm -rf -- "$STANDIN_RUN" && mkdir -m 755 -- "$STANDIN_RUN" || return 1
  _standin_write page.html "$page"$'\n' && _standin_write busy.txt "$title"$'\n' || return 1
  printf '%s\n' "$STANDIN_APP" > "$STANDIN_RUN/app" || return 1
  {
    echo /
    for path in $STANDIN_PATHS; do echo "$path"; done
  } > "$STANDIN_RUN/paths" || return 1
  chmod 644 "$STANDIN_RUN/app" "$STANDIN_RUN/paths"
}

# standin_start KIND: serves KIND's page on STANDIN_PORT until standin_stop (or the container's end). A stand-in that
# is already running is stopped first.
standin_start() {
  local caps=() bnd end
  standin_stop
  if [[ ! "${STANDIN_APP:-}" =~ ^[a-z0-9-]+$ || ! "${STANDIN_TITLE:-}" =~ ^[A-Za-z0-9\ ]+$ ||
    ! "${STANDIN_PORT:-}" =~ ^[0-9]{1,5}$ || ! "${STANDIN_PATHS:-}" =~ ^[A-Za-z0-9/._\ -]*$ ]]; then
    echo "[clouve-start] WARNING: the stand-in's settings aren't valid, so nothing answers on the app's port until it starts"
    return 0
  fi
  if ! (shopt -u patsub_replacement 2> /dev/null; _standin_pages "$1"); then
    echo "[clouve-start] WARNING: the stand-in's page couldn't be made, so nothing answers on port $STANDIN_PORT until $STANDIN_TITLE starts"
    return 0
  fi
  # A port that something else holds already would pass the listening check below with no stand-in, so it is refused.
  if _standin_listening "$STANDIN_PORT"; then
    echo "[clouve-start] WARNING: the stand-in didn't start: something else already listens on port $STANDIN_PORT"
    return 0
  fi
  bnd=-all
  if ((STANDIN_PORT < 1024)); then
    # shellcheck disable=SC2054  # setpriv's capability lists, one argument each
    caps=(--inh-caps=-all,+net_bind_service --ambient-caps=-all,+net_bind_service)
    bnd=-all,+net_bind_service
  fi
  # A subshell that closes every file above 2 the caller has open, then becomes the listener. no_new_privs and the
  # bounding set are set by this setpriv, as root, and carry down to every answer: an answer's own setpriv runs as
  # nobody, which can't take a capability out of the bounding set.
  (
    for fd in /proc/self/fd/*; do
      fd="${fd##*/}"
      [[ "$fd" =~ ^[0-9]+$ ]] && ((fd > 2)) && eval "exec $fd>&-"
    done
    exec env -i /usr/bin/setpriv --reuid=nobody --regid=nogroup --clear-groups --no-new-privs --bounding-set="$bnd" \
      "${caps[@]}" "$STANDIN_HOME/busybox" nc -ll -p "$STANDIN_PORT" \
      -e /usr/bin/setpriv --inh-caps=-all --ambient-caps=-all \
      "$STANDIN_HOME/busybox" sh "$STANDIN_HOME/answer.sh" "$STANDIN_HOME/busybox" "$STANDIN_RUN"
  ) < /dev/null > /dev/null 2>&1 &
  STANDIN_PID=$!
  printf '%s\n' "$STANDIN_PID" > "$STANDIN_RUN/pid" 2> /dev/null || true
  end=$((SECONDS + 10))
  until _standin_listening "$STANDIN_PORT"; do
    if ! kill -0 "$STANDIN_PID" 2> /dev/null || ((SECONDS >= end)); then
      standin_stop
      echo "[clouve-start] WARNING: the stand-in didn't start, so nothing answers on port $STANDIN_PORT until $STANDIN_TITLE starts"
      return 0
    fi
    sleep 0.2
  done
}

# standin_stop: ends the stand-in and waits (at most 10 s) until its port is free, so the app can take it. An answer
# still being sent finishes on its own: it doesn't hold the port. The entrypoints run under set -e, and wait gives the
# listener's status (143 after the TERM), so neither kill nor wait may end the start: both are || true.
# A stand-in that an earlier program of this process started (ownCloud's wrapper, before its exec into upstream's
# start: /etc/pre_server.d/10-clouve-standin-stop.sh) is found by the pid file, and ended only while that PID still
# runs busybox nc on STANDIN_PORT. It isn't this shell's child, so the port is all there is to wait for.
standin_stop() {
  local end pid="$STANDIN_PID" cmd=""
  if [[ -z "$pid" ]]; then
    pid="$(cat "$STANDIN_RUN/pid" 2> /dev/null)" || pid=""
    [[ "$pid" =~ ^[0-9]+$ ]] && cmd="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2> /dev/null)" || cmd=""
    [[ "$cmd" == "$STANDIN_HOME/busybox nc -ll -p $STANDIN_PORT "* ]] || pid=""
  fi
  rm -f -- "$STANDIN_RUN/pid"
  [[ -n "$pid" ]] || return 0
  kill "$pid" 2> /dev/null || true
  if [[ -n "$STANDIN_PID" ]]; then wait "$STANDIN_PID" 2> /dev/null || true; fi
  STANDIN_PID=""
  end=$((SECONDS + 10))
  while _standin_listening "$STANDIN_PORT" && ((SECONDS < end)); do sleep 0.2; done
  return 0
}
