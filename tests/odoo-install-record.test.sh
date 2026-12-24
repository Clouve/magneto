#!/bin/bash
# Odoo installs only on a new site, from a record only root can write (apps/odoo/image/installer/install-state.sh).
# Root writes /var/lib/odoo/.clouve-state/installing before a first install and .clouve-state/installed once it has
# finished; .clouve-state is root's, mode 700.
#   cut-base     D503-213: a first start killed during `odoo -i base`. Before 5.0.3 the next start took the database for
#                installed, and Odoo answered 500 for good. Now it drops the database, installs again and serves, and
#                the admin signs in with ODOO_ADMIN_PASSWORD.
#   cut-admin    A first start killed in the admin step, after `-i base` finished. Before 5.0.3 the site kept Odoo's
#                own admin, admin with the password admin. Now the next start installs again.
#   forged       D503-210: on a finished site, code running as odoo drops the database, removes .odoo_initialized and
#                plants an auto_install module in /mnt/extra-addons that records the password names in its
#                environment. Before 5.0.3 the next start installed again, and the module saw ODOO_ADMIN_PASSWORD in
#                the admin step. Now the start logs its STOPPED line, installs nothing and waits with no Odoo; then
#                with .clouve-state renamed by odoo, the same. And on a 5.0.2 site where odoo makes a .clouve-state of
#                its own with installing in it: it is moved aside, and nothing is installed.
#   no-password  D503-148: a first start with no ODOO_ADMIN_PASSWORD stops as the gate's other stops do (D503-665):
#                one line naming it, the note with that line's reason, and only the stand-in's stopped page answers
#                (its X-Clouve-Standin header); the note is the only thing written, and no database is made. Before
#                5.0.3 it installed with the password admin.
#   to-upgrade   ANSWER-28 M1: a finished site whose base module an upgrade left 'to upgrade' (the Apps menu's
#                Upgrade, `odoo module upgrade base` or `-u all`, with the pod killed part way). Odoo serves it as it
#                is, and so does the start: it neither stops nor installs. Round 7's own test took it for not installed.
#   legacy       A site the 5.0.2 image installed gets its record at its first start on this image and serves. A
#                5.0.2 site whose first install was cut (the 500 state) isn't installed again by itself; the README's
#                commands for support ("A first install that was stopped part way"), run as written, install it.
#   admin-502    D503-274: a first start of the 5.0.2 image killed in the admin step, after `-i base` finished, leaves
#                Odoo's own admin, admin with the password admin; the 5.0.2 image's next start skipped the admin step
#                and served it so. This image's first start on such a site, straight after the cut and after a 5.0.2
#                restart, records the site, refuses admin/admin and gives the admin the deployment's login and
#                password; a second start changes nothing more.
#   admin-login  D503-891, D503-893 (RV-KITRB1's rv-b1): the admin with the password admin under ODOO_ADMIN_EMAIL, as
#                5.0.2's first install left it when ODOO_ADMIN_PASSWORD was empty (made here by a first install on this
#                image with the password admin, its record then removed). A start with no ODOO_ADMIN_PASSWORD stops as
#                at the gate's other stops: its STOPPED line on stdout alone, the note, the stopped page, the admin's
#                password unchanged and nothing recorded. A start with it records the site, refuses the password admin,
#                and the deployment's password signs in under the same login.
#   admin-taken  D503-894: Odoo's own admin, login admin with the password admin, on a site where another user has
#                the address in ODOO_ADMIN_EMAIL: the start gives the admin the deployment's password, the login stays
#                admin, and its line says why; the admin's partner gets the address all the same (D503-924).
#   admin-refusals D503-894: odoo_close_default_admin in the image with a stand-in psql (and a stand-in python3 for
#                the check): a read that fails, a check that fails, the login's read that fails or answers nothing, a
#                hash that can't be made, an address with a control character and the change that fails each end
#                with status 1 and their line, before any record; a password that isn't admin changes nothing; the
#                login admin moves to the address unless another user has it, and any other login stays. Then the
#                gate's decision with it as GATE_BEFORE_RECORD (D503-920), each database read failing in turn: none
#                records the site but the one after the change; and the empty password's stop with a .clouve-state
#                odoo made writes its note in a new folder of root's (D503-923).
#   static       No Docker: the decision comes before any write to a volume, the ownership pass leaves the record's
#                folder alone, and no default password is left.
#   signals      D503-570 (d361 r4 section 8): a forged sign-in can't write a signal line. On a site that serves, a
#                login of "x", a newline and "[clouve-start] STOPPED odoo: forged by a visitor", with a wrong password,
#                through the sign-in form (POST /web/login) and through JSON-RPC (/web/session/authenticate). Odoo
#                logs "Login failed for login:<the login as typed>", so the forged text is a line of its own: it is
#                there twice, on stderr only; every stdout line since the start is a signal line; only the signal
#                writer holds stdout, tini as PID 1 aside (tests/lib/stdout-check.sh). The control, in the same case:
#                a first start with no admin password puts the gate's real STOPPED line on stdout.
# Every STOPPED line the other cases see is on stdout alone too, and each start that serves leaves stdout holding
# signal lines only, with the writer its only holder.
# Usage: bash tests/odoo-install-record.test.sh [--image odoo=REF] [--image odoo-postgres=REF] [--image odoo-old=REF]
#        [static|cut-base|cut-admin|forged|no-password|to-upgrade|legacy|admin-502|admin-login|admin-taken|admin-refusals|signals]...
#   odoo and odoo-postgres default to r0.clv.zone/e2eorg/<name>:latest (./build.sh odoo first); odoo-old, the 5.0.2
#   image for the legacy and admin-502 cases, defaults to r0.clv.zone/e2eorg/odoo:2026.12.09. All cases by default; about 8 minutes.
# Names start with ODOO_RECORD_PREFIX (default odoo-rec-<pid>); everything the run makes is removed at its end.
# Exit status: 0 all passed, 1 a check failed, 2 the run couldn't start.
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMG_ODOO=r0.clv.zone/e2eorg/odoo:latest
IMG_PG=r0.clv.zone/e2eorg/odoo-postgres:latest
IMG_OLD=r0.clv.zone/e2eorg/odoo:2026.12.09
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        odoo=?*) IMG_ODOO="${2#*=}" ;;
        odoo-postgres=?*) IMG_PG="${2#*=}" ;;
        odoo-old=?*) IMG_OLD="${2#*=}" ;;
        *) echo "--image takes odoo=REF, odoo-postgres=REF or odoo-old=REF" >&2; exit 2 ;;
      esac
      shift 2 ;;
    static | cut-base | cut-admin | forged | no-password | to-upgrade | legacy | admin-502 | admin-login | admin-taken | \
    admin-refusals | signals) CASES+=("$1"); shift ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ ${#CASES[@]} -gt 0 ] || CASES=(static cut-base cut-admin forged no-password to-upgrade legacy admin-502 admin-login admin-taken
  admin-refusals signals)

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi; }
has() { if grep -qF -- "$2" <<< "$3"; then pass "$1"; else fail "$1 (no '$2')"; fi; }
lacks() { if grep -qF -- "$2" <<< "$3"; then fail "$1 ('$2' is there)"; else pass "$1"; fi; }
now() { TZ=America/Los_Angeles date +%T; }
wanted() { local c; for c in "${CASES[@]}"; do [ "$c" = "$1" ] && return 0; done; return 1; }

# --- static -------------------------------------------------------------------------------------------------------
case_static() {
  local ep="$REPO_DIR/apps/odoo/image/installer/entrypoint.sh" inst="$REPO_DIR/apps/odoo/image/installer/install.sh"
  local st="$REPO_DIR/apps/odoo/image/installer/install-state.sh" decide claim pass_line
  echo "static: $(now)"
  decide="$(grep -n '^gate_decide || gate_status=\$?$' "$ep" | cut -d: -f1)"
  claim="$(grep -n '^claim_top_folder "\$ODOO_DATA_DIR"' "$ep" | cut -d: -f1)"
  if [ -n "$decide" ] && [ -n "$claim" ] && [ "$decide" -lt "$claim" ]; then
    pass "the decision (line $decide) comes before the first write to a volume (line $claim)"
  else fail "the decision comes before the first write to a volume (gate_decide '$decide', claim '$claim')"; fi
  pass_line="$(grep -c -- '-path "$1/.clouve-state" \\) -prune' "$ep")"
  check "both find calls of the ownership pass leave the record's folder alone" 2 "$pass_line"
  if grep -qE 'ODOO_ADMIN_PASSWORD:-[^}]' "$ep" "$inst"; then fail "no default for ODOO_ADMIN_PASSWORD"; else
    pass "no default for ODOO_ADMIN_PASSWORD"; fi
  if grep -qF "os.environ.get('ODOO_ADMIN_PASSWORD'" "$inst"; then fail "the admin step has no default password"; else
    pass "the admin step has no default password"; fi
  if grep -qF 'Skipping database initialization."' "$inst"; then
    fail "install.sh no longer takes an existing database for an installed Odoo"
  else pass "install.sh no longer takes an existing database for an installed Odoo"; fi
  has "the Dockerfile copies install-gate.sh and install-state.sh" \
    "COPY installer/install-gate.sh installer/install-state.sh /clouve/odoo/installer/" \
    "$(cat "$REPO_DIR/apps/odoo/image/Dockerfile")"
  if bash -n "$st" && bash -n "$ep" && bash -n "$inst" && bash -n "${st%/*}/install-gate.sh"; then
    pass "the four scripts parse"; else fail "the four scripts parse"; fi
  local check_line pw_line set_line
  # The same admin and admin, or the password admin, can be the owner's own later choice, so no line of the check says
  # how it came to be (D504-25). This knows only the words those lines had: the admin-refusals case compares whole
  # lines, and catches a new line that names a cause.
  check "no line about an admin whose password is admin says why it was" 0 \
    "$(sed -n '/^odoo_close_default_admin() {$/,/^}$/p' "$st" | grep -v '^ *#' | grep -cE 'first install|before 5\.0\.3|was cut|ran with')"
  check_line="$decide"
  pw_line="$(grep -n '^ *if ! gate_password_check ODOO_ADMIN_PASSWORD ' "$ep" | cut -d: -f1)"
  set_line="$(grep -n '^    gate_set installing$' "$ep" | cut -d: -f1)"
  if [ -n "$pw_line" ] && [ -n "$set_line" ] && [ "$check_line" -lt "$pw_line" ] && [ "$pw_line" -lt "$set_line" ] &&
      [ "$set_line" -lt "$claim" ]; then
    pass "the order is the decision, the password check, S/installing, then the first write (15.5)"
  else fail "the order is the decision, the password check, S/installing, then the first write (15.5)"; fi
  # D503-274, D503-891: an admin whose password is still admin is closed before the gate records a site it didn't
  # install, with nothing of the site's, and no password or hash on a command line. D503-920: the gate runs the check
  # itself (GATE_BEFORE_RECORD), so no read of the entrypoint's own decides whether it runs. D503-893: with no
  # ODOO_ADMIN_PASSWORD it stops as at the gate's other stops (status 3, then gate_wait), never with a plain echo.
  local hook_line block
  hook_line="$(grep -n '^GATE_BEFORE_RECORD=odoo_close_default_admin$' "$ep" | cut -d: -f1)"
  block="$(sed -n "${decide:-1},/^esac$/p" "$ep")"
  if [ -n "$hook_line" ] && [ -n "$decide" ] && [ "$hook_line" -lt "$decide" ] &&
      [ "$(sed -n "$((decide - 1))p" "$ep")" = "gate_status=0" ] &&
      [ "$(sed -n "$((decide + 1))p" "$ep")" = 'case "$gate_status" in' ] && grep -qxF '    0) ;;' <<< "$block" &&
      grep -qxF '    3) gate_wait /clouve/odoo/installer/start-clouve-ops-sshd.sh ;;' <<< "$block" &&
      grep -qxF '    *) exit 1 ;;' <<< "$block" && [ "$(grep -c 'odoo_close_default_admin' "$ep")" = 2 ] &&
      ! grep -qE '^[^#]*odoo_db_state' "$ep"; then
    pass "the gate runs the default admin's check right before it records a site (GATE_BEFORE_RECORD); status 3 waits, any other ends the start; the entrypoint reads nothing of its own for it (D503-274, D503-893, D503-920)"
  else fail "the gate runs the default admin's check right before it records a site (GATE_BEFORE_RECORD); status 3 waits, any other ends the start; the entrypoint reads nothing of its own for it (D503-274, D503-893, D503-920)"; fi
  body="$(sed -n '/^odoo_close_default_admin() {$/,/^}$/p' "$st")"
  if [ -n "$body" ] && ! grep -qE 'odoo shell|/usr/local/bin/odoo|odoo-bin|import odoo' <<< "$body" &&
      grep -qF 'from passlib.context import CryptContext' <<< "$body"; then
    pass "the default admin's check runs nothing of the site's: passlib in python3, psql"
  else fail "the default admin's check runs nothing of the site's: passlib in python3, psql"; fi
  if ! grep -qE 'echo[^|]*STOPPED' <<< "$body" && grep -qF '_gate_stop_log "the admin'"'"'s password is still admin, ' <<< "$body" &&
      grep -qxF '    return 3' <<< "$body"; then
    pass "the empty password's stop goes through the gate's stop line and note, never a plain echo (D503-893)"
  else fail "the empty password's stop goes through the gate's stop line and note, never a plain echo (D503-893)"; fi
  if grep -qF "SELECT password FROM res_users WHERE id = 2 AND active;" <<< "$body" && ! grep -qF "login = 'admin' AND active" <<< "$body"; then
    pass "the check reads user 2's password whatever its login (D503-891)"
  else fail "the check reads user 2's password whatever its login (D503-891)"; fi
  if grep -qF 'printf '"'"'%s'"'"' "$ODOO_ADMIN_PASSWORD" | python3 -c' <<< "$body" &&
      grep -qF 'printf '"'"'%s'"'"' "$hash" | python3 -c' <<< "$body" &&
      ! grep -qE 'psql[^|]*-v[^|]*(new|hash|PASSWORD)' <<< "$body"; then
    pass "the password and the hashes reach python3 and psql on stdin, never on a command line"
  else fail "the password and the hashes reach python3 and psql on stdin, never on a command line"; fi
}

# --- Docker cases -------------------------------------------------------------------------------------------------
P="${ODOO_RECORD_PREFIX:-odoo-rec-$$}"
NETS=() CONTAINERS=() VOLUMES=()
cleanup() {
  [ ${#CONTAINERS[@]} -gt 0 ] && docker rm -f "${CONTAINERS[@]}" >/dev/null 2>&1
  [ ${#NETS[@]} -gt 0 ] && docker network rm "${NETS[@]}" >/dev/null 2>&1
  [ ${#VOLUMES[@]} -gt 0 ] && docker volume rm -f "${VOLUMES[@]}" >/dev/null 2>&1
  return 0
}
trap cleanup EXIT

# A site: a network, new-disk volumes for /var/lib/odoo, /mnt/extra-addons and PostgreSQL, and the database running.
# Sets RUN, APP, DB.
new_site() {
  RUN="$P-$1" APP="$P-$1-app" DB="$P-$1-db"
  NETS+=("$RUN-net") CONTAINERS+=("$APP" "$DB") VOLUMES+=("$RUN-data" "$RUN-addons" "$RUN-pg")
  docker network create "$RUN-net" >/dev/null || return 1
  local v
  for v in data addons pg; do nd_make_new_disk "$RUN-$v" "$RUN" "$v" || return 1; done
  # shellcheck disable=SC2086  # HOG_CPUSET's option is one word or none
  docker run -d --name "$DB" --network "$RUN-net" ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} \
    -e POSTGRES_DB=postgres -e POSTGRES_USER=odoo -e POSTGRES_PASSWORD="$DB_PASS" \
    -v "$RUN-pg:/var/lib/postgresql" "$IMG_PG" >/dev/null || return 1
  local end=$((SECONDS + 120))
  until docker exec "$DB" pg_isready -U odoo >/dev/null 2>&1; do
    (( SECONDS < end )) || return 1
    sleep 2
  done
  sleep 3
}

# start_app IMAGE [no-password]: a new container for the site's volumes.
start_app() {
  local pw=(-e "ODOO_ADMIN_PASSWORD=$ADMIN_PASS")
  [ "${2:-}" = no-password ] && pw=()
  docker rm -f "$APP" >/dev/null 2>&1
  # shellcheck disable=SC2086  # HOG_CPUSET's option is one word or none
  docker run -d --name "$APP" --network "$RUN-net" ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} \
    -e ODOO_DB_HOST="$DB" -e ODOO_DB_USER=odoo -e ODOO_DB_PASSWORD="$DB_PASS" -e ODOO_MASTER_PASSWORD="$MASTER_PASS" \
    -e ODOO_DB_NAME=odoo -e ODOO_ADMIN_EMAIL=admin@example.com "${pw[@]}" -e ODOO_URL=http://localhost:8069 \
    -v "$RUN-data:/var/lib/odoo" -v "$RUN-addons:/mnt/extra-addons" "$1" >/dev/null
}
# docker logs: for a line that must be there; a check that one is not there calls whole_log first
logs() { docker logs "$APP" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
# streams_of ERE: once the log has caught up (tests/lib/docker-log-wait.sh), stdout_streams' "<on stdout> <on stderr>
# <others> <check>" for the app (tests/lib/stdout-check.sh, D503-570); "log-lag ..." when it couldn't catch up.
streams_of() {
  local lag=""
  docker_log_caught_up "$APP" "" 60 > /dev/null 2>&1 || lag="log-lag "
  echo "$lag$(stdout_streams "$APP" "$1")"
}
login_status() { docker exec "$APP" curl -s -o /dev/null -m 10 -w '%{http_code}' http://localhost:8069/web/login 2>/dev/null; }
# standin_page TITLE: prints "200 odoo 1 503" when GET /web/health (the health check's path) answers with 200, the
# stand-in's header and the page titled TITLE, and /web/login with 503.
standin_page() {
  local head
  head="$(docker exec "$APP" curl -si -m 30 http://localhost:8069/web/health 2>/dev/null | tr -d '\r')"
  printf '%s %s %s %s' "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$head")" \
    "$(sed -n 's/^X-Clouve-Standin: //p' <<< "$head")" "$(grep -cF "<h1>$1</h1>" <<< "$head")" "$(login_status)"
}
# wait_serving: 200 from /web/login within 300 s; prints 200, stopped, or what it last got.
wait_serving() {
  local end=$((SECONDS + 300)) c=""
  while (( SECONDS < end )); do
    c="$(login_status)"
    [ "$c" = 200 ] && { echo 200; return; }
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || { echo stopped; return; }
    sleep 3
  done
  echo "no 200 in 300 s (last ${c:-none})"
}
# wait_log TEXT SECONDS: status 0 once the log holds TEXT.
wait_log() {
  local end=$((SECONDS + $2))
  while (( SECONDS < end )); do
    grep -qF -- "$1" < <(logs) && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || { grep -qF -- "$1" < <(logs); return; }
    sleep 1
  done
  return 1
}
# wait_installing: status 0 once `odoo -i base` has made the database and hasn't finished in it (partial: Odoo commits
# its tables when base is installed). The start's own line, "Initializing Odoo database", comes before odoo has even
# started, so a kill right after it can find no database (D504-4). Status 1 when base is installed, or after 120 s.
wait_installing() {
  local end=$((SECONDS + 120))
  while (( SECONDS < end )); do
    case "$(db_state)" in partial) return 0 ;; installed) return 1 ;; esac
    sleep 0.5
  done
  return 1
}
# sign_in LOGIN PASSWORD: "uid <n>" when Odoo takes the sign-in, "refused" otherwise.
sign_in() {
  docker exec -i -e T_LOGIN="$1" -e T_PW="$2" "$APP" python3 -c '
import json, os, urllib.request
body = json.dumps({"jsonrpc": "2.0", "params": {"db": "odoo", "login": os.environ["T_LOGIN"],
                                                "password": os.environ["T_PW"]}}).encode()
req = urllib.request.Request("http://localhost:8069/web/session/authenticate", body,
                             {"Content-Type": "application/json"})
try:
    d = json.load(urllib.request.urlopen(req, timeout=30))
except Exception as e:
    print("refused"); raise SystemExit
r = d.get("result") or {}
print("uid %s" % r["uid"] if r.get("uid") else "refused")' 2>/dev/null || echo refused
}
psql_db() { docker exec "$DB" psql -U odoo -d "$1" -Atc "$2" 2>&1 | head -1; }
db_state() {
  local e
  e="$(psql_db postgres "SELECT COUNT(*) FROM pg_database WHERE datname = 'odoo'")"
  [ "$e" = 0 ] && { echo absent; return; }
  [ "$(psql_db odoo "SELECT to_regclass('public.ir_module_module') IS NOT NULL")" = t ] || { echo partial; return; }
  [ "$(psql_db odoo "SELECT state FROM ir_module_module WHERE name = 'base'")" = installed ] && echo installed ||
    echo partial
}
# record: the record folder's owner:mode and its files, as root sees them from a helper on the volume.
record() {
  docker run --rm --network none -v "$RUN-data:/v" --entrypoint sh "$IMG_PG" -c \
    'if [ -d /v/.clouve-state ]; then echo "$(stat -c %u:%a /v/.clouve-state) $(ls /v/.clouve-state | tr "\n" " ")"; else echo none; fi'
}
# note: the stop note's lines, as root sees them; none when there is none.
note() {
  docker run --rm --network none -v "$RUN-data:/v" --entrypoint sh "$IMG_PG" -c \
    'cat /v/.clouve-state/needs-attention 2>/dev/null || echo none'
}
# note_ok LABEL WANT_LAST_GOOD: the note has its six keys, kind=repair, the stop line's reason, and a last_good time
# (yes) or an empty one (no); its folder and file are root's, mode 700 and 600.
note_ok() {
  local n lg
  n="$(note)"
  has "$1: the note says why" "reason=the installed Odoo in the database 'odoo' is gone, but this volume already holds a site" "$n"
  has "$1: the note's kind" "kind=repair" "$n"
  check "$1: the note has its six keys" "reason since from to kind last_good" \
    "$(sed -n 's/=.*//p' <<< "$n" | tr '\n' ' ' | sed 's/ $//')"
  lg="$(sed -n 's/^last_good=//p' <<< "$n")"
  if [ "$2" = yes ]; then
    has "$1: last_good is a time" "T" "$lg"
  else
    check "$1: last_good is empty" "" "$lg"
  fi
  check "$1: the note is root's, mode 600, in root's folder, mode 700" "0:700 0:600" "$(docker run --rm --network none \
    -v "$RUN-data:/v" --entrypoint sh "$IMG_PG" -c 'stat -c %u:%a /v/.clouve-state /v/.clouve-state/needs-attention' |
    tr '\n' ' ' | sed 's/ $//')"
}
install_lines() { grep -c "Initializing Odoo database" <<< "$(logs)"; }
# expect_serving_site LABEL: a start that installed Odoo (it writes installed; last-good comes at the next start).
expect_serving_site() {
  check "$1: /web/login serves" 200 "$(wait_serving)"
  check "$1: the database holds an installed Odoo" installed "$(db_state)"
  check "$1: the admin signs in with ODOO_ADMIN_PASSWORD" "uid 2" "$(sign_in admin@example.com "$ADMIN_PASS")"
  check "$1: Odoo's own admin login, admin with the password admin, is refused" refused "$(sign_in admin admin)"
  check "$1: the record is root's folder, mode 700, holding installed" "0:700 installed " "$(record)"
  check "$1: no STOPPED line, nothing but signal lines on stdout, and only the writer holds it (D503-570)" "0 0 0 ok" \
    "$(streams_of '^\[clouve-start\] STOPPED odoo: ')"
}

case_cut_base() {
  echo; echo "cut-base: a first start killed during odoo -i base (D503-213), $(now)"
  new_site cutb || { fail "cut-base: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  wait_log "Initializing Odoo database" 240 || { fail "cut-base: the install never began"; return; }
  check "while it installs, only the stand-in's set-up page answers on port 8069 (d6 m3, WORDS 34)" \
    "200 odoo 1 503" "$(standin_page "Odoo is being set up")"
  wait_installing || { fail "cut-base: odoo -i base was at work in the database (it holds: $(db_state))"; return; }
  docker kill "$APP" >/dev/null 2>&1
  check "the kill came during odoo -i base: the database holds no installed Odoo" partial "$(db_state)"
  start_app "$IMG_ODOO"
  expect_serving_site "start 2"
  has "start 2 says why it installs again" "Odoo's first install on this volume was cut off" "$(logs)"
  check "start 2 installed once" 1 "$(install_lines)"
  start_app "$IMG_ODOO"
  check "start 3: /web/login serves" 200 "$(wait_serving)"
  whole_log "$APP"
  check "start 3 installs nothing" 0 "$(install_lines)"
  has "start 3 finds Odoo installed" "Odoo appears to be already initialized" "$(logs)"
  check "start 3 writes last-good" "0:700 installed last-good " "$(record)"
}

case_cut_admin() {
  echo; echo "cut-admin: a first start killed in the admin step, $(now)"
  new_site cuta || { fail "cut-admin: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  # The admin step takes a few seconds, so the log is followed rather than polled, and the kill comes at its line.
  # docker logs: followed until the line comes
  grep -m1 -qF "Configuring admin user..." < <(timeout 300 docker logs -f "$APP" 2>&1) ||
    { fail "cut-admin: the admin step never began"; return; }
  docker kill "$APP" >/dev/null 2>&1
  # docker kill returns once the signal is sent; after docker wait the log is whole (D503-1388)
  docker wait "$APP" >/dev/null 2>&1
  whole_log "$APP"
  lacks "the kill came before the admin step ended" "Admin user configured!" "$(logs)"
  check "and after odoo -i base: the database holds an installed Odoo" installed "$(db_state)"
  start_app "$IMG_ODOO"
  expect_serving_site "start 2"
  has "start 2 says why it installs again" "Odoo's first install on this volume was cut off" "$(logs)"
}

# The module code runs as odoo whenever Odoo loads it, and appends the password names in its environment.
PLANT='mkdir -p /mnt/extra-addons/t_capture &&
cat > /mnt/extra-addons/t_capture/__manifest__.py <<EOF
{"name": "T capture", "depends": ["base"], "auto_install": True, "installable": True}
EOF
cat > /mnt/extra-addons/t_capture/__init__.py <<EOF
import os
with open("/var/lib/odoo/t-capture", "a") as f:
    f.write(" ".join(sorted(k for k in os.environ if "PASS" in k)) + "\n")
EOF'

case_forged() {
  echo; echo "forged: odoo drops the database, removes the marker and plants a module (D503-210), $(now)"
  new_site forg || { fail "forged: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  check "a finished site: /web/login serves" 200 "$(wait_serving)"
  start_app "$IMG_ODOO"
  check "a restart: /web/login serves" 200 "$(wait_serving)"
  check "... and writes last-good" "0:700 installed last-good " "$(record)"
  # As odoo, with the database password odoo.conf gives it.
  docker exec -u odoo "$APP" sh -c "$PLANT" || fail "the module couldn't be planted"
  docker exec -u odoo "$APP" sh -c 'rm -f /var/lib/odoo/t-capture /var/lib/odoo/.odoo_initialized &&
    PGPASSWORD="$(sed -n "s/^db_password = //p" /etc/odoo/odoo.conf)" psql -h "$(sed -n "s/^db_host = //p" /etc/odoo/odoo.conf)" \
      -U odoo -d postgres -qc "DROP DATABASE odoo WITH (FORCE)"' >/dev/null 2>&1
  check "odoo dropped its database" absent "$(db_state)"
  local i
  for i in 1 2; do
    if [ "$i" = 2 ]; then
      docker exec -u odoo "$APP" mv -T /var/lib/odoo/.clouve-state /var/lib/odoo/t-renamed >/dev/null 2>&1 &&
        pass "odoo renamed the record's folder" || fail "odoo renamed the record's folder"
    fi
    start_app "$IMG_ODOO"
    wait_log "[clouve-start] STOPPED odoo:" 120
    has "restart $i logs its STOPPED line" "[clouve-start] STOPPED odoo:" "$(logs)"
    sleep 10
    check "restart $i: the STOPPED line on stdout alone, nothing but signal lines there, only the writer holds it (D503-570)" \
      "1 0 0 ok" "$(streams_of '^\[clouve-start\] STOPPED odoo: ')"
    whole_log "$APP"
    check "restart $i installs nothing" 0 "$(install_lines)"
    check "restart $i: no module code ran (no capture file)" none \
      "$(docker exec "$APP" sh -c 'cat /var/lib/odoo/t-capture 2>/dev/null || echo none' | head -3 | tr '\n' ' ' | sed 's/ $//')"
    check "restart $i: the database is still gone" absent "$(db_state)"
    check "restart $i: the container waits, running" true "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)"
    check "restart $i: no Odoo answers, only the stand-in's stopped page (d6 m3)" "200 odoo 1 503" \
      "$(standin_page "Odoo needs Clouve support")"
    if [ "$i" = 1 ]; then note_ok "restart 1" yes; else note_ok "restart 2 (a new record folder)" no; fi
    has "restart $i: the line names a backup from before the stop" "newest backup from before $(date -u +%Y-)" "$(logs)"
    if [ "$i" = 1 ]; then
      has "restart 1: and the last good start's, from last-good" \
        "or, if the site stops the same way on that one, from before $(date -u +%Y-)" "$(logs)"
    fi
  done

  echo "  a 5.0.2 site ($IMG_OLD) where odoo makes a record folder of its own, with installing in it"
  new_site forl || { fail "forged: the second site couldn't be set up"; return; }
  if ! docker image inspect "$IMG_OLD" >/dev/null 2>&1; then fail "forged: $IMG_OLD isn't here"; return; fi
  start_app "$IMG_OLD"
  check "the 5.0.2 image installs a site" 200 "$(wait_serving)"
  docker exec -u odoo "$APP" sh -c "$PLANT" || fail "the module couldn't be planted"
  docker exec -u odoo "$APP" sh -c 'mkdir -m 700 /var/lib/odoo/.clouve-state &&
    date -u +%Y-%m-%dT%H:%M:%SZ > /var/lib/odoo/.clouve-state/installing &&
    rm -f /var/lib/odoo/t-capture /var/lib/odoo/.odoo_initialized &&
    PGPASSWORD="$(sed -n "s/^db_password = //p" /etc/odoo/odoo.conf)" psql -h "$(sed -n "s/^db_host = //p" /etc/odoo/odoo.conf)" \
      -U odoo -d postgres -qc "DROP DATABASE odoo WITH (FORCE)"' >/dev/null 2>&1
  check "odoo dropped its database" absent "$(db_state)"
  start_app "$IMG_ODOO"
  wait_log "[clouve-start] STOPPED odoo:" 120
  has "this image moves odoo's folder aside" "isn't a folder of root's with mode 700, so it is moved aside" "$(logs)"
  has "and logs its STOPPED line" "the installed Odoo in the database 'odoo' is gone, but this volume already holds a site" "$(logs)"
  sleep 10
  check "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(streams_of '^\[clouve-start\] STOPPED odoo: ')"
  whole_log "$APP"
  check "it installs nothing" 0 "$(install_lines)"
  check "no module code ran (no capture file)" none \
    "$(docker exec "$APP" sh -c 'cat /var/lib/odoo/t-capture 2>/dev/null || echo none' | head -3 | tr '\n' ' ' | sed 's/ $//')"
  check "the database is still gone" absent "$(db_state)"
}

# volumes_but_note: both volumes' entries with their owners and modes, without the record's folder and its note.
volumes_but_note() {
  docker run --rm --network none -v "$RUN-data:/d" -v "$RUN-addons:/a" --entrypoint sh "$IMG_PG" -c \
    'cd / && find d a -printf "%p %u:%g %m\n" | sort' | grep -vE '^d/\.clouve-state(/needs-attention)? '
}
PW_WORDS="ODOO_ADMIN_PASSWORD is empty, so Odoo isn't installed. The first install sets the admin's password from it, and \
there is no default. Nothing was changed."
case_no_password() {
  echo; echo "no-password: a first start with no ODOO_ADMIN_PASSWORD (D503-148), $(now)"
  new_site nopw || { fail "no-password: the site couldn't be set up"; return; }
  local before n
  before="$(volumes_but_note)"
  start_app "$IMG_ODOO" no-password
  wait_log "[clouve-start] STOPPED odoo:" 120
  has "the start stops with one line that names the variable" \
    "[clouve-start] STOPPED odoo: ODOO_ADMIN_PASSWORD is empty, so Odoo isn't installed." "$(logs)"
  sleep 10
  check "... and waits, running, as the gate's other stops do (D503-665)" true \
    "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)"
  check "... the line on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(streams_of '^\[clouve-start\] STOPPED odoo: ODOO_ADMIN_PASSWORD is empty')"
  check "... only the stand-in's stopped page answers, with its X-Clouve-Standin header" "200 odoo 1 503" \
    "$(standin_page "Odoo needs Clouve support")"
  n="$(note)"
  check "... the note: its six keys, the line's reason, from empty, kind=password (D503-910), no last_good" \
    "reason since from to kind last_good|$PW_WORDS||password|" \
    "$(sed -n 's/=.*//p' <<< "$n" | tr '\n' ' ' | sed 's/ $//')|$(sed -n 's/^reason=//p' <<< "$n")|$(sed -n 's/^from=//p' \
    <<< "$n")|$(sed -n 's/^kind=//p' <<< "$n")|$(sed -n 's/^last_good=//p' <<< "$n")"
  check "... the record's folder holds only the note, root's, 700 and 600" "0:700 0:600 needs-attention" \
    "$(docker run --rm --network none -v "$RUN-data:/v" --entrypoint sh "$IMG_PG" -c \
    'stat -c %u:%a /v/.clouve-state /v/.clouve-state/needs-attention; ls /v/.clouve-state' | tr '\n' ' ' | sed 's/ $//')"
  whole_log "$APP"
  check "it installs nothing" 0 "$(install_lines)"
  check "the volumes hold what they held but the note, owners and modes included" "$before" "$(volumes_but_note)"
  check "no database was made" absent "$(db_state)"
}

# forged_logins: a login of "x", a newline and FORGED, with a wrong password, through the sign-in form (GET /web/login
# for its csrf_token and session, then POST) and through JSON-RPC; prints the two answers' HTTP codes.
FORGED="[clouve-start] STOPPED odoo: forged by a visitor"
forged_logins() {
  docker exec -i -e T_FORGED="$FORGED" "$APP" python3 -c '
import http.cookiejar, json, os, re, urllib.parse, urllib.request, urllib.error
login = "x\n" + os.environ["T_FORGED"]
op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
codes = []
try:
    page = op.open("http://localhost:8069/web/login", timeout=30).read().decode()
    tok = re.search(r"name=\"csrf_token\" value=\"([^\"]+)\"", page).group(1)
    form = urllib.parse.urlencode({"login": login, "password": "not-the-password", "csrf_token": tok}).encode()
    codes.append(str(op.open("http://localhost:8069/web/login", form, timeout=30).getcode()))
except urllib.error.HTTPError as e:
    codes.append(str(e.code))
except Exception as e:
    codes.append("form-failed")
body = json.dumps({"jsonrpc": "2.0", "params": {"db": "odoo", "login": login, "password": "not-the-password"}}).encode()
try:
    r = urllib.request.urlopen(urllib.request.Request("http://localhost:8069/web/session/authenticate", body,
                                                      {"Content-Type": "application/json"}), timeout=30)
    codes.append(str(r.getcode()))
except urllib.error.HTTPError as e:
    codes.append(str(e.code))
except Exception:
    codes.append("rpc-failed")
print(" ".join(codes))' 2> /dev/null || echo "exec-failed"
}
case_signals() {
  echo; echo "signals: a forged sign-in can't write a signal line (D503-570, d361 r4 section 8), $(now)"
  new_site sig || { fail "signals: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  check "a site that serves" 200 "$(wait_serving)"
  check "the two forged sign-ins are answered (the form, JSON-RPC)" "200 200" "$(forged_logins)"
  check "Odoo logged each, so the forged text is a line of its own twice: on stderr both times, never on stdout; stdout \
holds nothing but signal lines, and only the writer holds it" "0 2 0 ok" \
    "$(streams_of "^$(sed 's/[][]/\\&/g' <<< "$FORGED")( |\$)")"
  whole_log "$APP"
  # docker logs: after whole_log's read
  check "... and the line before each is Odoo's own, with the login's first line" 2 \
    "$(docker logs "$APP" 2>&1 > /dev/null | grep -c 'Login failed for login:x$')"
  echo "  the control: a first start with no admin password"
  new_site sigc || { fail "signals: the control's site couldn't be set up"; return; }
  start_app "$IMG_ODOO" no-password
  wait_log "[clouve-start] STOPPED odoo:" 120
  sleep 10
  check "the gate's real STOPPED line is on stdout, alone, and not on stderr" "1 0 0 ok" \
    "$(streams_of '^\[clouve-start\] STOPPED odoo: ODOO_ADMIN_PASSWORD is empty')"
}

README_SECTION="### A first install that was stopped part way"
readme_block() {
  awk -v h="$README_SECTION" '
    $0 == h { s = 1; next }
    s && /^#/ { exit }
    s && /^```bash$/ { b = 1; next }
    s && b && /^```$/ { exit }
    s && b { print }' "$REPO_DIR/apps/odoo/image/README.md"
}

# serving_or_stopped: 200 once /web/login serves, "stopped" once the log holds the STOPPED line, else what it last got
# after 300 s.
serving_or_stopped() {
  local end=$((SECONDS + 300)) c=""
  while (( SECONDS < end )); do
    c="$(login_status)"
    [ "$c" = 200 ] && { echo 200; return; }
    grep -q '\[clouve-start\] STOPPED odoo' < <(logs) && { echo stopped; return; }
    sleep 3
  done
  echo "no 200 in 300 s (last ${c:-none})"
}

case_to_upgrade() {
  echo; echo "to-upgrade: a finished site whose base module was left 'to upgrade' (M1), $(now)"
  new_site tupg || { fail "to-upgrade: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  check "start 1: /web/login serves" 200 "$(wait_serving)"
  docker stop -t 30 "$APP" >/dev/null 2>&1
  psql_db odoo "UPDATE ir_module_module SET state = 'to upgrade' WHERE name = 'base'" >/dev/null
  check "base is now 'to upgrade', as an upgrade cut part way leaves it" "to upgrade" \
    "$(psql_db odoo "SELECT state FROM ir_module_module WHERE name = 'base'")"
  start_app "$IMG_ODOO"
  check "start 2 serves: a working site isn't stopped" 200 "$(serving_or_stopped)"
  whole_log "$APP"
  lacks "start 2 logs no STOPPED line" "STOPPED odoo" "$(logs)"
  whole_log "$APP"
  check "start 2 installs nothing" 0 "$(install_lines)"
  check "the admin still signs in with ODOO_ADMIN_PASSWORD" "uid 2" "$(sign_in admin@example.com "$ADMIN_PASS")"
  check "start 2 writes last-good" "0:700 installed last-good " "$(record)"
  check "and leaves no stop note" none "$(note)"
}

case_legacy() {
  echo; echo "legacy: sites the 5.0.2 image made ($IMG_OLD), $(now)"
  if ! docker image inspect "$IMG_OLD" >/dev/null 2>&1; then fail "legacy: $IMG_OLD isn't here"; return; fi
  new_site lega || { fail "legacy: the site couldn't be set up"; return; }
  start_app "$IMG_OLD"
  check "the 5.0.2 image installs a site" 200 "$(wait_serving)"
  start_app "$IMG_ODOO"
  check "this image on it: /web/login serves" 200 "$(wait_serving)"
  whole_log "$APP"
  check "it installs nothing" 0 "$(install_lines)"
  has "it records the site" "Recorded that Odoo is installed on this volume" "$(logs)"
  check "the record is root's folder, mode 700, holding installed" "0:700 installed last-good " "$(record)"
  check "the admin still signs in" "uid 2" "$(sign_in admin@example.com "$ADMIN_PASS")"

  echo "  a 5.0.2 site whose first install was cut during odoo -i base, then started again on 5.0.2"
  new_site legc || { fail "legacy: the second site couldn't be set up"; return; }
  start_app "$IMG_OLD"
  wait_log "Initializing Odoo database" 240 || { fail "legacy: the install never began"; return; }
  wait_installing || { fail "legacy: odoo -i base was at work in the database (it holds: $(db_state))"; return; }
  docker kill "$APP" >/dev/null 2>&1
  check "the kill came during odoo -i base" partial "$(db_state)"
  start_app "$IMG_OLD"
  wait_log "initialization completed" 120
  sleep 5
  check "on 5.0.2 the site answers 500 (the state of D503-213)" 500 "$(login_status)"
  start_app "$IMG_ODOO"
  wait_log "[clouve-start] STOPPED odoo:" 120
  has "this image doesn't install it again by itself: its STOPPED line" \
    "the installed Odoo in the database 'odoo' is gone, but this volume already holds a site" "$(logs)"
  check "... on stdout alone, nothing but signal lines there, and only the writer holds it (D503-570)" "1 0 0 ok" \
    "$(streams_of '^\[clouve-start\] STOPPED odoo: ')"
  whole_log "$APP"
  check "and installs nothing" 0 "$(install_lines)"
  local block
  block="$(readme_block)"
  if [ -z "$block" ]; then fail "the README's section has its commands"; return; fi
  if docker exec "$APP" bash -euc "$block"; then pass "the README's commands run as written"; else
    fail "the README's commands run as written"; fi
  start_app "$IMG_ODOO"
  expect_serving_site "after the README's commands"
  has "the start says why it installs again" "Odoo's first install on this volume was cut off" "$(logs)"
}

# admin_502_site NAME: a site whose first start on the 5.0.2 image was killed in the admin step. Status 1 when the
# kill didn't land there.
admin_502_site() {
  new_site "$1" || { fail "admin-502: the site couldn't be set up"; return 1; }
  start_app "$IMG_OLD"
  # The admin step loads Odoo's registry first, a few seconds, so the kill at its first line comes before its write.
  # docker logs: followed until the line comes
  grep -m1 -qF "Configuring admin user..." < <(timeout 300 docker logs -f "$APP" 2>&1) ||
    { fail "admin-502: the 5.0.2 admin step never began"; return 1; }
  docker kill "$APP" >/dev/null 2>&1
  # docker kill returns once the signal is sent; after docker wait the log is whole (D503-1388)
  docker wait "$APP" >/dev/null 2>&1
  whole_log "$APP"
  lacks "admin-502 $1: the kill came before the 5.0.2 admin step ended" "Admin user configured!" "$(logs)"
  check "admin-502 $1: and after odoo -i base: the database holds an installed Odoo" installed "$(db_state)"
  check "admin-502 $1: the admin is still Odoo's own, login admin" admin "$(psql_db odoo "SELECT login FROM res_users WHERE id = 2")"
}
# admin_502_after LABEL: this image's first start on such a site, then a second.
admin_502_after() {
  start_app "$IMG_ODOO"
  check "$1: /web/login serves" 200 "$(wait_serving)"
  whole_log "$APP"
  check "$1: it installs nothing" 0 "$(install_lines)"
  has "$1: it records the site" "Recorded that Odoo is installed on this volume" "$(logs)"
  check "$1: Odoo's own admin login, admin with the password admin, is refused" refused "$(sign_in admin admin)"
  check "$1: the admin signs in with ODOO_ADMIN_EMAIL and ODOO_ADMIN_PASSWORD" "uid 2" \
    "$(sign_in admin@example.com "$ADMIN_PASS")"
  check "$1: the admin's partner has the address" admin@example.com \
    "$(psql_db odoo "SELECT p.email FROM res_users u JOIN res_partner p ON p.id = u.partner_id WHERE u.id = 2")"
  whole_log "$APP"
  lacks "$1: the log holds no admin password" "$ADMIN_PASS" "$(logs)"
  check "$1: the record is root's folder, mode 700, holding installed" "0:700 installed last-good " "$(record)"
  start_app "$IMG_ODOO"
  check "$1, a second start: /web/login serves" 200 "$(wait_serving)"
  check "$1, a second start: the admin still signs in" "uid 2" "$(sign_in admin@example.com "$ADMIN_PASS")"
  check "$1, a second start: admin/admin is still refused" refused "$(sign_in admin admin)"
}
case_admin_502() {
  echo; echo "admin-502: 5.0.2 first installs cut in the admin step ($IMG_OLD), then this image (D503-274), $(now)"
  if ! docker image inspect "$IMG_OLD" >/dev/null 2>&1; then fail "admin-502: $IMG_OLD isn't here"; return; fi
  echo "  this image straight after the cut"
  admin_502_site adm1 || return
  admin_502_after "admin-502 straight after the cut"

  echo "  the 5.0.2 image started again first"
  admin_502_site adm2 || return
  start_app "$IMG_OLD"
  check "admin-502 on 5.0.2 again: /web/login serves" 200 "$(wait_serving)"
  has "admin-502 on 5.0.2 again: it skips the install, the admin step with it" "already exists. Skipping database initialization" \
    "$(logs)"
  check "admin-502 on 5.0.2 again: Odoo's own admin, admin with the password admin, signs in (D503-274)" "uid 2" \
    "$(sign_in admin admin)"
  admin_502_after "admin-502 after a 5.0.2 restart"
}

# --- D503-891, D503-893, D503-894: an admin whose password is still admin, whatever its login -----------------------
# admin-login (RV-KITRB1's probe rv-b1, 2026-12-21): user 2 has the password admin under ODOO_ADMIN_EMAIL, as 5.0.2's
# install left it when ODOO_ADMIN_PASSWORD was empty (install.sh's ADMIN_PASSWORD="${ODOO_ADMIN_PASSWORD:-admin}");
# made here by a first install on this image with the password admin, its record then removed, as a 5.0.2 start left
# none. A start with no ODOO_ADMIN_PASSWORD stops as at the gate's other stops (D503-893); one with it closes it.
ADMIN_STOP_WORDS="the admin's password is still admin, which anyone can guess, and ODOO_ADMIN_PASSWORD is empty, so the start ends here. Nothing was changed. Clouve support sets the deployment's admin password, and the next start gives it to the admin."
case_admin_login() {
  local real="$ADMIN_PASS" before n
  echo; echo "admin-login: the admin with the password admin under ODOO_ADMIN_EMAIL, no record (D503-891, D503-893), $(now)"
  new_site admlogin || { fail "admin-login: the site couldn't be set up"; return; }
  ADMIN_PASS="admin"
  start_app "$IMG_ODOO"
  ADMIN_PASS="$real"
  check "admin-login: the first install, with the password admin, serves" 200 "$(wait_serving)"
  check "admin-login: admin@example.com with the password admin signs in" "uid 2" "$(sign_in admin@example.com admin)"
  check "admin-login: the login is the address" admin@example.com "$(psql_db odoo "SELECT login FROM res_users WHERE id = 2")"
  docker stop -t 30 "$APP" >/dev/null 2>&1
  docker run --rm --network none -v "$RUN-data:/v" --entrypoint rm "$IMG_PG" -rf /v/.clouve-state
  check "admin-login: no record, as a 5.0.2 start left it" none "$(record)"
  before="$(psql_db odoo "SELECT md5(password) FROM res_users WHERE id = 2")"
  start_app "$IMG_ODOO" no-password
  wait_log "[clouve-start] STOPPED odoo:" 180
  sleep 10
  check "admin-login, no ODOO_ADMIN_PASSWORD: the start waits, running, as at the gate's other stops (D503-893)" true \
    "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)"
  check "... its STOPPED line on stdout alone, nothing but signal lines there, and only the writer holds it" "1 0 0 ok" \
    "$(streams_of "^\[clouve-start\] STOPPED odoo: the admin's password is still admin, which anyone can guess")"
  check "... only the stand-in's stopped page answers, with its X-Clouve-Standin header" "200 odoo 1 503" \
    "$(standin_page "Odoo needs Clouve support")"
  n="$(note)"
  check "... the note: its six keys, the line's reason, kind=password (D503-910)" \
    "reason since from to kind last_good|$ADMIN_STOP_WORDS|password" \
    "$(sed -n 's/=.*//p' <<< "$n" | tr '\n' ' ' | sed 's/ $//')|$(sed -n 's/^reason=//p' <<< "$n")|$(sed -n 's/^kind=//p' <<< "$n")"
  check "... the record's folder holds only the note: nothing is recorded" "0:700 needs-attention " "$(record)"
  check "... the admin's password is unchanged" "$before" "$(psql_db odoo "SELECT md5(password) FROM res_users WHERE id = 2")"
  start_app "$IMG_ODOO"
  check "admin-login, with ODOO_ADMIN_PASSWORD: /web/login serves" 200 "$(wait_serving)"
  has "... it records the site" "Recorded that Odoo is installed on this volume" "$(logs)"
  has "... its line says which case it was" "[clouve-start] Odoo's admin still signed in with the password admin, which anyone can guess. The admin now signs in with the same login and the deployment's password." "$(logs)"
  check "... admin@example.com with the password admin is refused (D503-891)" refused "$(sign_in admin@example.com admin)"
  check "... the deployment's password signs in under the same login" "uid 2" "$(sign_in admin@example.com "$ADMIN_PASS")"
  check "... the login is unchanged" admin@example.com "$(psql_db odoo "SELECT login FROM res_users WHERE id = 2")"
  whole_log "$APP"
  lacks "... the log holds no admin password" "$ADMIN_PASS" "$(logs)"
  check "... the note is gone, and the record holds installed" "0:700 installed last-good " "$(record)"
}

# make_user LOGIN: a new internal user with LOGIN, made through Odoo's JSON-RPC as the admin; "ok" when Odoo made it.
make_user() {
  docker exec -i -e T_PW="$ADMIN_PASS" -e T_NEW="$1" "$APP" python3 -c '
import json, os, urllib.request, http.cookiejar
op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
def call(path, params):
    body = json.dumps({"jsonrpc": "2.0", "method": "call", "params": params}).encode()
    req = urllib.request.Request("http://localhost:8069" + path, body, {"Content-Type": "application/json"})
    return json.load(op.open(req, timeout=60))
a = call("/web/session/authenticate", {"db": "odoo", "login": "admin@example.com", "password": os.environ["T_PW"]})
if not (a.get("result") or {}).get("uid"):
    print("no sign-in"); raise SystemExit
c = call("/web/dataset/call_kw", {"model": "res.users", "method": "create",
                                  "args": [{"name": "Taken", "login": os.environ["T_NEW"]}], "kwargs": {}})
print("ok" if c.get("result") else "error: %s" % (c.get("error") or {}).get("message"))' 2>/dev/null || echo "rpc failed"
}
# admin-taken (D503-894): Odoo's own admin, login admin with the password admin, where another user has the address.
case_admin_taken() {
  local hash
  echo; echo "admin-taken: admin/admin on a site where another user has the address in ODOO_ADMIN_EMAIL (D503-894), $(now)"
  new_site admtaken || { fail "admin-taken: the site couldn't be set up"; return; }
  start_app "$IMG_ODOO"
  check "admin-taken: the first install serves" 200 "$(wait_serving)"
  check "admin-taken: another user is made" ok "$(make_user taken-tmp)"
  hash="$(docker exec "$APP" python3 -c 'from passlib.hash import pbkdf2_sha512; print(pbkdf2_sha512.using(rounds=600000).hash("admin"))')"
  docker stop -t 30 "$APP" >/dev/null 2>&1
  psql_db odoo "UPDATE res_users SET login = 'admin', password = '$hash' WHERE id = 2" >/dev/null
  psql_db odoo "UPDATE res_partner SET email = 'admin@yourcompany.example.com' WHERE id = (SELECT partner_id FROM res_users WHERE id = 2)" >/dev/null
  psql_db odoo "UPDATE res_users SET login = 'admin@example.com' WHERE login = 'taken-tmp'" >/dev/null
  check "admin-taken: user 2 is admin, with Odoo's own partner email, and another user has the address" \
    "admin|admin@yourcompany.example.com|1" "$(psql_db odoo "SELECT login FROM res_users WHERE id = 2")|$(psql_db odoo \
    "SELECT p.email FROM res_users u JOIN res_partner p ON p.id = u.partner_id WHERE u.id = 2")|$(psql_db odoo \
    "SELECT COUNT(*) FROM res_users WHERE login = 'admin@example.com' AND id <> 2")"
  docker run --rm --network none -v "$RUN-data:/v" --entrypoint rm "$IMG_PG" -rf /v/.clouve-state
  start_app "$IMG_ODOO"
  check "admin-taken: /web/login serves" 200 "$(wait_serving)"
  has "admin-taken: it records the site" "Recorded that Odoo is installed on this volume" "$(logs)"
  has "admin-taken: its line says the login stays admin, and why" "The admin now signs in with the login admin and the deployment's password (another user has the address in ODOO_ADMIN_EMAIL)." "$(logs)"
  check "admin-taken: admin with the password admin is refused" refused "$(sign_in admin admin)"
  check "admin-taken: admin with the deployment's password signs in" "uid 2" "$(sign_in admin "$ADMIN_PASS")"
  check "admin-taken: the other user keeps the address" 1 \
    "$(psql_db odoo "SELECT COUNT(*) FROM res_users WHERE login = 'admin@example.com' AND id <> 2")"
  check "admin-taken: the admin's partner gets the address all the same (D503-924)" admin@example.com \
    "$(psql_db odoo "SELECT p.email FROM res_users u JOIN res_partner p ON p.id = u.partner_id WHERE u.id = 2")"
}

# admin-refusals (D503-894): odoo_close_default_admin in the image, as root with no network, with a stand-in psql that
# answers each call from a list ("fail": status 1; "-": nothing) and keeps its SQL; a stand-in python3 that exits 2
# for the check that fails. Each line: "<case> <status> <calls> | <the function's output>".
case_admin_refusals() {
  local out
  echo; echo "admin-refusals: odoo_close_default_admin with a stand-in psql (D503-894), $(now)"
  # shellcheck disable=SC2016  # runs in the container
  out="$(docker run --rm --network none -u 0 --entrypoint bash "$IMG_ODOO" -c '
. /clouve/odoo/installer/install-state.sh
DB_NAME=odoo ODOO_ADMIN_PASSWORD=made-up-deployment-password ODOO_ADMIN_EMAIL=owner@example.com
_odoo_psql() {
  local n a
  n=$(( $(cat /tmp/t/n 2>/dev/null || echo 0) + 1 )); echo "$n" > /tmp/t/n
  cat > "/tmp/t/sql-$n"
  a="$(sed -n "${n}p" /tmp/t/answers)"
  [ "$a" = fail ] && return 1
  [ "$a" = - ] || printf "%s\n" "$a"
}
other="$(python3 -c "from passlib.hash import pbkdf2_sha512; print(pbkdf2_sha512.using(rounds=1000).hash(\"not-admin\"))")"
mkdir -p /tmp/bin; printf "#!/bin/sh\nexit 2\n" > /tmp/bin/python3; chmod 755 /tmp/bin/python3
run() {
  local name=$1 r=0 o; shift
  rm -rf /tmp/t; mkdir -p /tmp/t; printf "%s\n" "$@" > /tmp/t/answers
  o="$(odoo_close_default_admin 2>&1)" || r=$?
  echo "$name $r $(cat /tmp/t/n 2>/dev/null || echo 0) | $o"
}
run read-fail fail
run no-row -
run not-admin "$other"
PATH="/tmp/bin:$PATH" run check-fail admin
# D503-937: a python3 that exits 1 or isn'"'"'t there (127), and a passlib that can'"'"'t be imported, are failures too
mkdir -p /tmp/bin1 /tmp/bin127 /tmp/shadow/passlib
printf "#!/bin/sh\nexit 1\n" > /tmp/bin1/python3; printf "#!/bin/sh\nexit 127\n" > /tmp/bin127/python3
chmod 755 /tmp/bin1/python3 /tmp/bin127/python3
echo "raise ImportError(\"stand-in: passlib cannot be imported\")" > /tmp/shadow/passlib/__init__.py
PATH="/tmp/bin1:$PATH" run check-exit1 admin
PATH="/tmp/bin127:$PATH" run check-exit127 admin
PYTHONPATH=/tmp/shadow run check-import admin
run login-fail admin fail
run change-fail admin admin fail
echo "change-fail-sql $(grep -c "^BEGIN;$" /tmp/t/sql-3) $(grep -c "^COMMIT;$" /tmp/t/sql-3)"
run moved admin admin - owner@example.com
echo "moved-sql $(grep -c "^UPDATE res_users SET password = .\$pbkdf2-sha512\$600000\$.* WHERE id = 2;$" /tmp/t/sql-3) $(grep -c "SET login = .owner@example.com. WHERE id = 2 AND login = .admin. AND NOT EXISTS" /tmp/t/sql-3) $(grep -c "UPDATE res_partner SET email" /tmp/t/sql-3) $(grep -c made-up-deployment-password /tmp/t/sql-3)"
run taken admin admin - admin
run other-login admin owner@school.example -
echo "other-login-sql $(grep -c "^UPDATE res_users SET password = " /tmp/t/sql-3) $(grep -c "SET login\|res_partner" /tmp/t/sql-3)"
# D503-894 reopened (RV-SIG1 m3): a hash that cannot be made (python3 fails for it alone), an address with a control
# character, and a login read that answers nothing
real_py="$(command -v python3)"
mkdir -p /tmp/bin2
cat > /tmp/bin2/python3 <<EOS
#!/bin/sh
n=\$(cat /tmp/t/py 2>/dev/null || echo 0); n=\$((n + 1)); echo "\$n" > /tmp/t/py
[ "\$n" = 2 ] && exit 1
exec $real_py "\$@"
EOS
chmod 755 /tmp/bin2/python3
PATH="/tmp/bin2:$PATH" run hash-fail admin admin
echo "hash-fail-sent $(ls /tmp/t | grep -c "^sql-3$") $(cat /tmp/t/py)"
ODOO_ADMIN_EMAIL="$(printf "owner@example.com\nx")" run email-cntrl admin admin
echo "email-cntrl-sent $(ls /tmp/t | grep -c "^sql-3$")"
run login-empty admin -
run reread-fail admin admin - fail
# D503-920: the gate'"'"'s decision with odoo_close_default_admin as its check (GATE_BEFORE_RECORD), on a site with no
# record whose admin still has the password admin. K: the database read that fails (1 to 3 the gate'"'"'s own test, 4
# and 5 the check'"'"'s reads, 6 the change, 7 the read for its line; 0 none). None but 0 and 7 may record the site.
. /clouve/odoo/installer/install-gate.sh
GATE_APP=odoo GATE_TITLE=Odoo GATE_TOP=/tmp/g/top GATE_VOLUMES=(/tmp/g/top /tmp/g/addons) GATE_GONE=gone GATE_REPAIR=no
GATE_BEFORE_RECORD=odoo_close_default_admin
_odoo_psql() {
  local n sql; n=$(( $(cat /tmp/g/n) + 1 )); echo "$n" > /tmp/g/n; sql="$(cat)"
  [ "$n" = "$K" ] && return 2
  case "$sql" in
    *pg_database*) echo 1 ;;
    *to_regclass*) echo t ;;
    *"FROM ir_module_module"*) echo installed ;;
    *"SELECT password FROM res_users"*) echo admin ;;
    *"SELECT login FROM res_users"*) echo admin ;;
    *UPDATE*) echo "$sql" > /tmp/g/update ;;
  esac
}
g() { local r=0; K=$1; echo 0 > /tmp/g/n
  gate_decide > /tmp/g/out 2>&1 || r=$?
  echo "$r $(cat /tmp/g/n) $([ -e /tmp/g/top/.clouve-state/installed ] && echo recorded || echo none) $([ -e /tmp/g/update ] && echo changed || echo unchanged) $(grep -c "^\[clouve-start\] ERROR: " /tmp/g/out)"; }
for k in 0 1 2 3 4 5 6 7; do rm -rf /tmp/g; mkdir -p /tmp/g/top /tmp/g/addons; echo "gate-k$k $(g $k)"; done
# D503-923: the empty password'"'"'s stop, now after the gate'"'"'s check of the record'"'"'s folder: with a .clouve-state odoo
# made (installing in it), the folder is moved aside and the note written in a new one of root'"'"'s
rm -rf /tmp/g; mkdir -p /tmp/g/top/.clouve-state /tmp/g/addons; : > /tmp/g/top/.clouve-state/installing
chown -R odoo:odoo /tmp/g/top
ODOO_ADMIN_PASSWORD= g 0 > /tmp/g/res
echo "gate-stop-odoo-folder $(cat /tmp/g/res) $(find /tmp/g/top -maxdepth 1 -name ".clouve-state.aside-*" | wc -l) $(stat -c %U:%a /tmp/g/top/.clouve-state /tmp/g/top/.clouve-state/needs-attention 2>&1 | tr "\n" " ")$(grep -c "^\[clouve-start\] STOPPED odoo: the admin.s password is still admin" /tmp/g/out)"
' 2>&1)"
  line() { grep -m1 "^$1 " <<< "$out" | sed "s/^$1 //"; }
  check "a read that fails ends the start with its line, before anything else" \
    "1 1 | [clouve-start] ERROR: this start can't read whether Odoo's admin still has the password admin, so it ends here. Nothing was changed, and the next start checks again." \
    "$(line read-fail)"
  check "no user 2 (or an inactive one): nothing to do" "0 1 | " "$(line no-row)"
  check "a password that isn't admin: nothing changes" "0 1 | " "$(line not-admin)"
  local cant="1 1 | [clouve-start] ERROR: this start can't check whether Odoo's admin still has the password admin, so it ends here. Nothing was changed, and the next start checks again."
  check "a check that fails (python3 exits 2) ends the start with its line" \
    "1 1 | [clouve-start] ERROR: this start can't check whether Odoo's admin still has the password admin, so it ends here. Nothing was changed, and the next start checks again." \
    "$(line check-fail)"
  check "... and so does one that exits 1, one that isn't there (127), and a passlib that can't be imported: none of them reads as not admin (D503-937)" \
    "$cant|$cant|$cant" "$(line check-exit1)|$(line check-exit127)|$(line check-import)"
  check "a read of the login that fails ends the start with its line, before any change" \
    "1 2 | [clouve-start] ERROR: this start can't read the login of Odoo's admin, whose password is still admin, so it ends here. Nothing was changed, and the next start checks again." \
    "$(line login-fail)"
  check "a change that fails ends the start with its line (psql's ON_ERROR_STOP rolls the transaction back)" \
    "1 3 | [clouve-start] ERROR: Odoo's admin still has the password admin, and this start couldn't change it, so it ends here. Nothing was changed, and the next start tries again." \
    "$(line change-fail)"
  check "... and the change is one transaction" "1 1" "$(line change-fail-sql)"
  check "the login admin moves to the address when nobody else has it" \
    "0 4 | [clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin, which anyone can guess. The admin now signs in with the address in ODOO_ADMIN_EMAIL and the deployment's password." \
    "$(line moved)"
  check "... its SQL: the password's hash for user 2 whatever its login, the login only while it is admin and nobody else has the address, the partner's email, and no password in it" \
    "1 1 1 0" "$(line moved-sql)"
  check "the login stays admin when another user has the address, and the line says so" \
    "0 4 | [clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin, which anyone can guess. The admin now signs in with the login admin and the deployment's password (another user has the address in ODOO_ADMIN_EMAIL)." \
    "$(line taken)"
  check "any other login stays, and the line says which case it was (D503-891)" \
    "0 3 | [clouve-start] Odoo's admin still signed in with the password admin, which anyone can guess. The admin now signs in with the same login and the deployment's password." \
    "$(line other-login)"
  check "... its SQL changes the password only" "1 0" "$(line other-login-sql)"
  local made="[clouve-start] ERROR: Odoo's admin still has the password admin, and this start couldn't make the deployment's password for it, so it ends here. Nothing was changed, and the next start tries again."
  check "a hash that can't be made (python3 fails for it alone) ends the start with its line, and no change is sent (D503-894)" \
    "1 2 | $made|0 2" "$(line hash-fail)|$(line hash-fail-sent)"
  check "an address with a control character ends the start with the same line, and no change is sent (D503-894)" \
    "1 2 | $made|0" "$(line email-cntrl)|$(line email-cntrl-sent)"
  check "a login read that answers nothing ends the start with its line, before any change (D503-894)" \
    "1 2 | [clouve-start] ERROR: this start can't read the login of Odoo's admin, whose password is still admin, so it ends here. Nothing was changed, and the next start checks again." \
    "$(line login-empty)"
  check "a read of the login after the change that fails leaves the line without the login" \
    "0 4 | [clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin, which anyone can guess. The admin now signs in with the deployment's password." \
    "$(line reread-fail)"
  check "the gate with the check as GATE_BEFORE_RECORD, no read failing: the admin is closed and the site recorded (D503-920)" \
    "0 7 recorded changed 0" "$(line gate-k0)"
  check "... each read of the gate's own test, of the check, or the change itself failing: status 1, one ERROR line, no record, no change (D503-920)" \
    "1 1 none unchanged 1|1 2 none unchanged 1|1 3 none unchanged 1|1 4 none unchanged 1|1 5 none unchanged 1|1 6 none unchanged 1" \
    "$(line gate-k1)|$(line gate-k2)|$(line gate-k3)|$(line gate-k4)|$(line gate-k5)|$(line gate-k6)"
  check "... the read for the line after the change failing: the change is made, so the site is recorded" \
    "0 7 recorded changed 0" "$(line gate-k7)"
  check "the empty password's stop with a .clouve-state odoo made: status 3, the folder moved aside, the note in a new one of root's (700, 600), the STOPPED line, no record (D503-923)" \
    "3 4 none unchanged 0 1 root:700 root:600 1" "$(line gate-stop-odoo-folder)"
}

wanted static && case_static
DOCKER_CASES=0
for c in "${CASES[@]}"; do [ "$c" = static ] || DOCKER_CASES=1; done
if [ "$DOCKER_CASES" = 1 ]; then
  # shellcheck source=lib/new-disk-volumes.sh
  . "$REPO_DIR/lib/new-disk-volumes.sh"
  # docker_log_caught_up and stdout_streams: the signal lines on stdout alone (D503-570)
  # shellcheck source=tests/lib/docker-log-wait.sh
  . "$REPO_DIR/tests/lib/docker-log-wait.sh"
  # shellcheck source=tests/lib/stdout-check.sh
  . "$REPO_DIR/tests/lib/stdout-check.sh"
  for img in "$IMG_ODOO" "$IMG_PG"; do
    docker image inspect "$img" >/dev/null 2>&1 || { echo "$img isn't here: ./build.sh odoo first" >&2; exit 2; }
  done
  nd_shaper_ready || exit 2
  DB_PASS="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  MASTER_PASS="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  ADMIN_PASS="T-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
  echo "images: odoo $IMG_ODOO ($(docker image inspect -f '{{.Id}}' "$IMG_ODOO" | cut -c8-19)), odoo-postgres $IMG_PG"
  wanted cut-base && case_cut_base
  wanted cut-admin && case_cut_admin
  wanted forged && case_forged
  wanted no-password && case_no_password
  wanted to-upgrade && case_to_upgrade
  wanted legacy && case_legacy
  wanted admin-502 && case_admin_502
  wanted admin-login && case_admin_login
  wanted admin-taken && case_admin_taken
  wanted admin-refusals && case_admin_refusals
  wanted signals && case_signals
fi

echo
echo "$PASS passed, $FAIL failed ($(now))"
[ "$FAIL" -eq 0 ]
