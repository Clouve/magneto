#!/bin/bash
# ============================================================================
# late-stop.test.sh: a stop request that comes in the last steps of a start ends the start (release 5.0.6, D506-36)
# ============================================================================
# An entrypoint notes a stop request (stop_asked) and looks at the note after its waits. Up to 5.0.5 nothing looked again
# before the server started, so a request that came during the install or while the stand-in's page shut down was
# forgotten, and Kubernetes killed the container 30 s later.
#
# Each app's own last lines run here, from the shutdown of the stand-in's page to the exec, with stand-ins for what they
# call. Once with no stop: the server starts. Then with a stop request while the page shuts down, once as SIGTERM and once
# as SIGWINCH, the php images' stop signal: the start says so and ends with status 0, and no server starts. The trap that
# notes the request is the app's own line too, so an app that no longer listens for one of the two fails here. Gibbon's
# and Moodle's whole starts, in a container, are the case stop-late of tests/gibbon-ready-db.test.sh and of
# tests/moodle-ready-db.test.sh.
#
# Odoo and AI Studio aren't here, because they note no stop. Odoo's start sets no trap and runs under tini, so a SIGTERM
# ends it at once. AI Studio's start is PID 1 until supervisord takes over, which takes a second or two after the first
# start.
#
# Usage: bash tests/late-stop.test.sh
# No Docker. A few seconds.
# ============================================================================

set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf -- "$WORK"' EXIT
FAILED=0
assert_eq() {
  if [[ "$3" == "$2" ]]; then printf '  \033[0;32mPASS\033[0m %s\n' "$1"; return; fi
  printf '  \033[0;31mFAIL\033[0m %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"
  FAILED=1
}

# What the last lines call. The page's shutdown is where the stop comes; it ends as it does in the image, a moment later.
mkdir "$WORK/bin"
printf '#!/bin/sh\necho "SERVER $*"\n' > "$WORK/bin/server"
chmod 755 "$WORK/bin/server"
cp "$WORK/bin/server" "$WORK/bin/apache2-foreground"
printf '#!/bin/sh\n' > "$WORK/bin/loops.sh"
chmod 755 "$WORK/bin/loops.sh"
cat > "$WORK/stubs.sh" <<'STUBS'
set -eu
cd "$WORK"
page_ends() { [ -z "$STOP" ] || kill -"$STOP" "$BASHPID"; sleep 0.1; }
standin_stop() { page_ends; }
sc_standin_stop() { page_ends; }
stop_standin() { page_ends; }
gate_limit_end() { :; }
pgrep() { return 1; }
nc_hold_upgrade_for_restore() { [ -n "${HOLD:-}" ]; }
nc_marker_path() { echo "$WORK/marker"; }
nc_note_plain_start() { :; }
page_up() { return 1; }
nc_log() { echo "$*"; }
nc_warn() { :; }
sc_log() { echo "$*"; }
sc_db_cnf_www_drop() { :; }
sc_as_www() { echo on; }
sc_version_cmp() { echo gt; }
sc_attention_clear() { :; }
ls_log() { echo "$*"; }
fix_uploads_permissions() { :; }
job_pid='' site_pid='' standin_pid='' SC_STANDIN_PID='' gate_stopped='' installed_version=8.10.0 installer="$WORK/bin" LS_ROOT=/ listen_port=80
RED='' GREEN='' YELLOW='' NC='' WORDPRESS_SITE_URL=x SUITECRM_URL=x SC_DB_CNF="$WORK/x1" SC_DB_PW_FILE="$WORK/x2"
APACHE_PID_FILE="$WORK/x3" ORIGINAL_ENTRYPOINT="$WORK/bin/server"
STUBS

# tail_of APP FROM [AFTER]: a script of APP's own lines from the one that matches FROM (a sed range), its stopped function first
tail_of() {
  local entry="$REPO/apps/$1/image/installer/entrypoint.sh"
  cat "$WORK/stubs.sh"
  # the app's own note of a stop request, so a signal it doesn't listen for fails here
  sed -n "/^stop_asked=0$/p;/^trap 'stop_asked=1'/p" "$entry"
  sed -n '/^stopped() {$/,/^}$/p' "$entry"
  sed -n "$2p" "$entry" | sed -e "s#exec /entrypoint\.sh#exec $WORK/bin/server#" -e "s#/entrypoint\.sh apache2 -v#true#" -e "s#exec /clouve/app/installer/server\.sh#exec $WORK/bin/server#"
  echo "${3:-}"
}
# run_tail APP STOP [ARGUMENT...]: how the script $WORK/APP.sh ends: its status, whether the server started, and whether it says a stop came
run_tail() {
  local app="$1" out rc stop="$2"
  shift 2
  out="$(export STOP="$stop" WORK PATH="$WORK/bin:$PATH"; bash "$WORK/$app.sh" "$@" 2>&1)"
  rc=$?
  echo "$rc, $(grep -q '^SERVER' <<< "$out" && echo server || echo no server), $(grep -qiE 'asked (to stop|for)' <<< "$out" && echo stop || echo no stop)"
}
# check WHAT APP FROM [AFTER [ARGUMENT...]]
check() {
  local what="$1" app="$2" from="$3" after="${4:-}"
  shift "$(($# < 4 ? 3 : 4))"
  [ "$#" -gt 0 ] || set -- server
  tail_of "$app" "$from" "$after" > "$WORK/$app.sh"
  assert_eq "$what: no stop: the server starts" "0, server, no stop" "$(run_tail "$app" '' "$@")"
  assert_eq "$what: a stop while the page shuts down: the start says so and ends, and no server starts" "0, no server, stop" "$(run_tail "$app" TERM "$@")"
  assert_eq "$what: ... and with SIGWINCH, the php images' own stop signal" "0, no server, stop" "$(run_tail "$app" WINCH "$@")"
}

check "Gibbon" gibbon '/^gate_limit_end$/,$'
check "Moodle" moodle '/^gate_limit_end$/,$'
check "WordPress" wordpress '/^start_apache() {$/,/^}$/' start_apache
check "ownCloud" owncloud '/^gate_limit_end$/,$'
check "ownCloud, another command" owncloud '/^if \[ "\$\*" != "owncloud server" \]; then$/,/^fi$/'
check "Nextcloud" nextcloud '/^if nc_hold_upgrade_for_restore; then$/,$' '' apache2-foreground
check "Nextcloud, another command" nextcloud '/^if nc_hold_upgrade_for_restore; then$/,$'
export HOLD=yes
check "Nextcloud, with a restore that was cut off" nextcloud '/^if nc_hold_upgrade_for_restore; then$/,$'
unset HOLD
check "SuiteCRM" suitecrm '/^sc_standin_stop || exit 1$/,$'
check "LimeSurvey" limesurvey '/^stop_standin$/,$'

assert_eq "Odoo's start still sets no trap for a stop, and tini is its PID 1" '0 ENTRYPOINT ["/usr/bin/tini", "--", "/clouve/odoo/installer/entrypoint.sh"]' \
  "$(grep -cE '^[^#]*trap .*(TERM|INT|WINCH)' "$REPO/apps/odoo/image/installer/entrypoint.sh") $(grep '^ENTRYPOINT' "$REPO/apps/odoo/image/Dockerfile")"

echo
if [ "$FAILED" = 0 ]; then echo "The late stop's checks passed."; else echo "The late stop's checks FAILED."; fi
exit "$FAILED"
