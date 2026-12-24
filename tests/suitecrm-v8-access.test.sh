#!/bin/bash

# ============================================================================
# SuiteCRM V8 API access test: row access in lists and counts, and the link's limits
# ============================================================================
# The image replaces two of SuiteCRM 8.10.2's own files with fixed copies
# (apps/suitecrm/image/installer/legacy-fixes, listed in its FIXES file).
# This test checks the copies, the build and the start that put them in place,
# and what the V8 API answers with them. Every password here is made up, and
# no check prints one.
#
# files   Each fixed copy in the checkout, with tests/lib/suitecrm-legacy-
#         fixes.diff reversed, is SuiteCRM's own file, by the SHA-256 in FIXES:
#         so the copies differ from SuiteCRM's by those lines and no other. The
#         image's package and its kept release zip hold the fixed copies, and
#         both copies name the same link user.
# access  A new site, with a user who isn't an admin and whose role gives Leads
#         view and list at Owner, a client_credentials client for that user and
#         one for the admin, and two leads with email addresses (one the user's,
#         one the admin's). Then the volume gets SuiteCRM's own two files back,
#         the way an earlier image left a site on 8.10.2, and RelationshipService
#         one changed line more. The next start puts the fixed ModuleService in
#         place and says so, and leaves the changed file as it is with a warning.
#         With the user's token: an email1-filtered list returns the user's lead
#         only, and its page count counts it alone; an OR filter that matches
#         the user's lead and the admin's counts one page, not two; employees
#         are still listed. The admin's token lists both leads and counts two
#         pages. With list at None, the plain list and the email1 list are both
#         refused (D503-167). The link's user (its fixed id, with no role, so
#         SuiteCRM's own rights would let it do anything) is refused a list, a
#         read by id and a create in every module /meta/modules lists, Users and
#         Employees too, but Leads' and Cases' creates; a change and a delete of
#         the lead it made; and all four relationship routes. Its field lists
#         and module list still answer (D503-6, RD-KIT6 m5). The user who isn't
#         an admin is refused business hours (AOBH_BusinessHours), which has no
#         ACL of its own (D503-223).
# link    The kit's link as SuiteCRM's start makes it (D503-150, design-kit
#         15.1 and section 4), on access's site after access's checks (so
#         naming link runs access too). With tokens of four clients planted
#         and hook entries of its own and another's in Leads' hook file, the
#         start with CLV_CRM_LINK_SECRET makes the link's user out of the one
#         access left (limesurvey-link: portal-only, no usable password), its
#         role and only role, its client (the secret's sha256), one entry of
#         each hook by the image's path (the access check's in the hook file
#         for every module, the other hook kept, the old entries gone), removes only
#         its own ended and expired tokens, and says so. With a token of the
#         link's client: every module refuses a list and a read by id, and
#         a create but Leads' and Cases'; a lead it makes has no assignee and
#         is created and changed by the link, now, whatever the request said;
#         it can't read or change that lead (with empty attributes or not),
#         nor once staff assign it to the link; a case it makes goes to the
#         user AOP's distribution names, and is closed to it the same way; a
#         lead the admin makes keeps the admin's assignee; the link's user is
#         in no Assigned to list. A sign-out removes the link's token row and
#         ends the token; another client's sign-out leaves its row. A start
#         whose hook file www-data can't read warns, turns the user off and
#         ends its tokens; the next good start turns the link on again. With
#         SuiteCRM's own two V8 files in place of the fixed copies (a site
#         whose copies were changed keeps them), the role's rights for Accounts
#         taken away and the link's user in a security group, the role and the
#         hooks alone still refuse the link a read, a change and a delete of a
#         lead it made and assigned to it, and everything in Accounts; the next
#         start gives the role its rights back and takes the user out of the
#         group.
#
# --image NAME=REF uses an image that is already built (suitecrm,
# suitecrm-mariadb); otherwise the test builds it and removes it at the end.
# Naming cases limits the run. Everything the test makes is named sc-t-<pid>-v8-*
# (SUITECRM_TEST_PREFIX changes the sc-t-<pid>- part), runs on a network with no way
# out and no published port, and is removed at the end unless --keep is given.
# Needs Docker and GNU patch. About 10 minutes.
#
# Usage: bash tests/suitecrm-v8-access.test.sh [--image NAME=REF]... [--keep] [CASE...]
#   CASE  files, access or link (default: all three)
# Exit status: 0 when every check passes, 1 when one fails, 2 without Docker.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/suitecrm-test-lib.sh
. "$SCRIPT_DIR/lib/suitecrm-test-lib.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
SC_PREFIX="${SC_PREFIX}v8-"
FIXDIR="$SC_REPO/apps/suitecrm/image/installer/legacy-fixes"
DIFF="$SCRIPT_DIR/lib/suitecrm-legacy-fixes.diff"
MS=public/legacy/Api/V8/Service/ModuleService.php
RS=public/legacy/Api/V8/Service/RelationshipService.php
LINK_USER=b4f0377e-0396-41c7-85ad-83a6a9ce37a8

usage() {
  sed -n 's/^# \{0,1\}//; /^Usage:/,/^Exit status/p' "${BASH_SOURCE[0]}" | sed '$d' >&2
  exit 2
}
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image) sc_parse_image_option "${2:-}" || usage; shift ;;
    --keep) SC_KEEP=true ;;
    files|access|link) CASES+=("$1") ;;
    *) usage ;;
  esac
  shift
done
[ "${#CASES[@]}" -gt 0 ] || CASES=(files access link)
wants() { local c; for c in "${CASES[@]}"; do [ "$c" = "$1" ] && return 0; done; return 1; }

sc_need_docker
command -v patch >/dev/null || { echo "The test needs GNU patch."; exit 2; }
trap sc_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
sc_remove_resources    # leftovers of a run that was killed

echo "SuiteCRM V8 API access"
if ! sc_image suitecrm || ! sc_image suitecrm-mariadb; then
  fail "the images build or are on this machine"
  exit 1
fi
# shellcheck disable=SC2153  # the lib fills SC_IMAGE
APP_IMAGE="${SC_IMAGE[suitecrm]}"
DB_IMAGE="${SC_IMAGE[suitecrm-mariadb]}"
sc_workdir

# upstream_of FILE OUT: SuiteCRM's own FILE, made from the checkout's fixed copy with the expected diff reversed.
upstream_of() {
  local d
  d="$(mktemp -d -p "$SC_WORK")"
  awk -v f="a/$1" '$1 == "---" { on = ($2 == f) } on' "$DIFF" > "$d/one.diff"
  cp "$FIXDIR/$1" "$d/file"
  patch -s -R -F0 --no-backup-if-mismatch "$d/file" "$d/one.diff" > /dev/null 2>&1 && cp "$d/file" "$2"
}
# fix_sha FILE: the SHA-256 that FIXES gives for FILE.
fix_sha() { awk -v f="$1" '$2 == f { print $1 }' "$FIXDIR/FIXES"; }
# image_file FILE: SHA-256 of the package's FILE and of the kept zip's entry FILE, on one line.
image_file() {
  # shellcheck disable=SC2016  # the script is for the sh inside the container
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -e "T_F=$1" --entrypoint sh "$APP_IMAGE" -c '
    a=$(sha256sum "/clouve/suitecrm/app/$T_F" | cut -d" " -f1)
    z=$(php -r "\$z = new ZipArchive(); \$z->open(\"/clouve/suitecrm/SuiteCRM-\" . trim(file_get_contents(\"/clouve/suitecrm/app/VERSION\")) . \".zip\"); echo hash(\"sha256\", (string) \$z->getFromName(getenv(\"T_F\")));")
    echo "$a $z"' 2>/dev/null
}

if wants files; then
  echo " The fixed copies"
  for f in "$MS" "$RS"; do
    want="$(fix_sha "$f")"
    if [ -n "$want" ] && upstream_of "$f" "$SC_WORK/up" && [ "$(sha256sum < "$SC_WORK/up" | cut -d' ' -f1)" = "$want" ]; then
      pass "$(basename "$f"): the fixed copy is SuiteCRM's file with the expected diff's lines and no other"
    else
      fail "$(basename "$f"): the fixed copy is SuiteCRM's file with the expected diff's lines and no other"
    fi
    fixed="$(sha256sum < "$FIXDIR/$f" | cut -d' ' -f1)"
    assert_eq "$(basename "$f"): the image's package and kept zip hold the fixed copy" "$fixed $fixed" "$(image_file "$f")"
  done
  assert_eq "both fixed copies name the link's user by the same id" "$LINK_USER $LINK_USER" \
    "$(sed -n "s/.*CLOUVE_LINK_USER_ID = '\([^']*\)'.*/\1/p" "$FIXDIR/$MS" "$FIXDIR/$RS" | paste -sd ' ' -)"
fi

if ! wants access && ! wants link; then
  [ "$FAILED" = 0 ] && echo "All checks passed." || echo "Some checks failed."
  exit "$FAILED"
fi

# --- access ---------------------------------------------------------------------------------------------------------
rand() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-pw-$(rand)"
ROOT_PW="root-pw-$(rand)"
OPS_PW="ops-pw-$(rand)"
ADMIN_PW="adm-pw-$(rand)"
ADMIN_USER="admin@example.test"
U_SECRET="u-secret-$(rand)"
A_SECRET="a-secret-$(rand)"
L_SECRET="l-secret-$(rand)"
NET="${SC_PREFIX}net"
DB="${SC_PREFIX}db"
APP="${SC_PREFIX}app"
VOL="${SC_PREFIX}html"
docker network create --internal "$NET" >/dev/null

start_app() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$APP" --network "$NET" --memory 1g -v "$VOL:/var/www/html" \
    -e "DATABASE_HOST=$DB" -e DATABASE_PORT=3306 -e DATABASE_NAME=suitecrm -e DATABASE_USER=suitecrm \
    -e "DATABASE_PASSWORD=$DB_PW" -e SUITECRM_URL=https://crm.example.test -e "SUITECRM_ADMIN_USER=$ADMIN_USER" \
    -e "SUITECRM_ADMIN_PASSWORD=$ADMIN_PW" -e SUITECRM_INSTALL_DEMO_DATA=no -e "CLOUVE_OPS_PASSWORD=$OPS_PW" \
    "$@" "$APP_IMAGE" >/dev/null
}
# serves SECONDS: 0 once Apache serves SuiteCRM's API (the token route answers, not the stand-in).
serves() {
  # shellcheck disable=SC2016
  sc_wait_for "$1" docker exec "$APP" sh -c '
    [ "$(cat /proc/1/comm)" != sh ] || exit 1
    c=$(curl -s -o /dev/null -w "%{http_code}" -D - -X POST http://127.0.0.1/Api/access_token | tr -d "\r")
    case "$c" in *X-Clouve-Standin*) exit 1 ;; esac
    case "$c" in *"HTTP/1.1 4"*) exit 0 ;; esac
    exit 1'
}
# www_php: runs the PHP on stdin's first part as www-data in SuiteCRM's tree; the JSON after a line "__JSON__" is its input.
www_php() {
  # The whole of stdin goes to a file first: a sed reading the pipe would take the JSON along, and php would get none.
  docker exec -i -u www-data -w /var/www/html/public/legacy "$APP" bash -c '
    s="$(mktemp)"; j="$(mktemp)"; trap "rm -f \"$s\" \"$j\"" EXIT
    cat > "$j"
    sed -n "1,/^__JSON__\$/p" "$j" | sed "\$d" > "$s"
    sed "1,/^__JSON__\$/d" "$j" | php "$s"' 2>/dev/null
}
# token CLIENT SECRET: an access token of the client_credentials grant.
token() {
  # shellcheck disable=SC2016
  docker exec -e "T_C=$1" -e "T_S=$2" "$APP" bash -c '
    curl -s -X POST http://127.0.0.1/Api/access_token --data-urlencode grant_type=client_credentials \
      --data-urlencode "client_id=$T_C" --data-urlencode "client_secret=$T_S" |
      php -r "echo json_decode(stream_get_contents(STDIN), true)[\"access_token\"] ?? \"\";"' 2>/dev/null
}
# call TOKEN METHOD PATH [JSON]: the status code on the first line, the body after it.
call() {
  # shellcheck disable=SC2016
  docker exec -e "T_T=$1" -e "T_M=$2" -e "T_P=$3" -e "T_B=${4:-}" "$APP" bash -c '
    f="$(mktemp)"; trap "rm -f \"$f\"" EXIT
    set -- -s -o "$f" -w "%{http_code}" -X "$T_M" "http://127.0.0.1$T_P" -H "Accept: application/vnd.api+json" \
      -H "Authorization: Bearer $T_T"
    if [ -n "$T_B" ]; then set -- "$@" -H "Content-Type: application/vnd.api+json" --data-binary "$T_B"; fi
    curl "$@"; echo; cat "$f"' 2>/dev/null
}
code_of() { head -n 1 <<< "$1"; }
# detail_of RESPONSE: the error's detail, cut to 300 characters.
detail_of() { tail -n +2 <<< "$1" | jq -r '(.errors | if type == "array" then .[0] else . end).detail // empty' 2>/dev/null | cut -c1-300; }
# refused LABEL RESPONSE: SuiteCRM's V8 controllers answer every exception with 400 (ModuleController's
# catch (\Exception)), upstream's own ACL refusals too, so a refusal is a 400 whose detail names
# AccessDeniedException (the services' ACL checks; lib/Exception/AccessDeniedException.php puts its name first) or
# [Not Allowed] (ModuleAccessChecker, a module the user has no access to). A 400 for a request the params check
# refused (a field the module doesn't have) is no refusal.
refused() {
  local d
  d="$(detail_of "$2")"
  if [ "$(code_of "$2")" = 400 ] && [[ "$d" == *"[AccessDeniedException]"* || "$d" == *"[Not Allowed]"* ]]; then
    pass "$1"
  else
    fail "$1"; printf '       status %s: %s\n' "$(code_of "$2")" "$d"; diag5xx "$(code_of "$2")"
  fi
}
# diag5xx STATUS: for a 5xx, SuiteCRM's last log lines and the container's last PHP lines (the test's values are made up).
diag5xx() {
  case "$1" in 5??) ;; *) return 0 ;; esac
  docker exec "$APP" sh -c 'tail -n 8 /var/www/html/public/legacy/suitecrm.log 2>/dev/null' 2>/dev/null | cut -c1-400 | sed 's/^/       log: /'
  docker logs --tail 40 "$APP" 2>&1 | grep -i 'php\|fatal\|error' | tail -n 6 | cut -c1-400 | sed 's/^/       container: /'
}
# answers LABEL CODE RESPONSE: the status is CODE; otherwise the status and the error's detail are shown.
answers() {
  if [ "$(code_of "$3")" = "$2" ]; then pass "$1"; else
    fail "$1"; printf '       status %s, not %s: %s\n' "$(code_of "$3")" "$2" "$(detail_of "$3")"; diag5xx "$(code_of "$3")"; fi
}
# ids_of RESPONSE: the ids in a list's data, sorted, on one line.
ids_of() { tail -n +2 <<< "$1" | jq -r '[.data[]?.id] | sort | join(" ")' 2>/dev/null; }
pages_of() { tail -n +2 <<< "$1" | jq -r '.meta["total-pages"] // "none"' 2>/dev/null; }
q() { jq -rn --arg v "$1" '$v | @uri'; }

# shellcheck disable=SC2016  # PHP, for the container's php
SETUP_PHP='<?php
if (PHP_SAPI !== "cli") { exit(1); }
define("sugarEntry", true);
ob_start();
require_once "include/entryPoint.php";
global $current_user, $db;
$current_user = BeanFactory::newBean("Users");
$current_user->getSystemUser();
$in = json_decode(stream_get_contents(STDIN), true);
function role_level(string $roleId, string $module, array $levels): void {
    global $db;
    $role = BeanFactory::getBean("ACLRoles", $roleId);
    $res = $db->query("SELECT id, name FROM acl_actions WHERE acltype = \"module\" AND deleted = 0 AND category = " . $db->quoted($module));
    while ($row = $db->fetchByAssoc($res)) {
        if (isset($levels[$row["name"]])) {
            $role->setAction($roleId, $row["id"], $levels[$row["name"]]);
        }
    }
}
$out = [];
if ($in["op"] === "setup") {
    $users = [];
    foreach (["u" => [$in["u_id"], "v8-owner-user"], "l" => [$in["l_id"], "v8-link-user"]] as $k => [$id, $name]) {
        $u = BeanFactory::newBean("Users");
        $u->id = $id; $u->new_with_id = true;
        $u->user_name = $name; $u->last_name = $name; $u->status = "Active"; $u->employee_status = "Active";
        $u->is_admin = 0; $u->show_on_employees = 1;
        $u->save();
        $users[$k] = $u->id;
    }
    $role = BeanFactory::newBean("ACLRoles");
    $role->name = "V8 owner test"; $role->description = "test";
    $role->save();
    role_level($role->id, "Leads", ["access" => 89, "view" => 75, "list" => 75, "edit" => 75, "delete" => 75]);
    $role->load_relationship("users");
    $role->users->add($users["u"]);
    foreach ([["u", $users["u"]], ["a", $current_user->id], ["l", $users["l"]]] as [$k, $uid]) {
        $c = BeanFactory::newBean("OAuth2Clients");
        $c->id = $in[$k . "_client"]; $c->new_with_id = true;
        $c->name = "v8 test " . $k; $c->allowed_grant_type = "client_credentials"; $c->is_confidential = 1;
        $c->secret = hash("sha256", $in[$k . "_secret"]);
        $c->assigned_user_id = $uid;
        $c->save();
    }
    foreach (["mine" => ["Smith-u", "u-lead@example.test", $users["u"]], "admins" => ["Smyth-a", "a-lead@example.test", $current_user->id]] as $k => [$last, $email, $uid]) {
        $l = BeanFactory::newBean("Leads");
        $l->last_name = $last; $l->email1 = $email; $l->assigned_user_id = $uid;
        $l->save();
        $out[$k] = $l->id;
    }
    $call = BeanFactory::newBean("Calls");
    $call->name = "v8 test call"; $call->assigned_user_id = $current_user->id; $call->date_start = "2030-01-01 10:00:00";
    $call->duration_hours = 0; $call->duration_minutes = 15;
    $call->save();
    $out["call"] = $call->id;
    $out["role"] = $role->id;
    $out["admin"] = $current_user->id;
} elseif ($in["op"] === "list-none") {
    role_level($in["role"], "Leads", ["list" => -99]);
    $out["done"] = true;
}
while (ob_get_level() > 0) { ob_end_clean(); }
echo json_encode($out), "\n";
'
id_new() { cat /proc/sys/kernel/random/uuid; }

echo " A new site, its users, clients and leads"
sc_new_disk "${SC_PREFIX}dbdata"
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$DB" --network "$NET" --memory 1g -v "${SC_PREFIX}dbdata:/var/lib/mysql" \
  -e MYSQL_DATABASE=suitecrm -e MYSQL_USER=suitecrm -e "MYSQL_PASSWORD=$DB_PW" -e "MYSQL_ROOT_PASSWORD=$ROOT_PW" \
  "$DB_IMAGE" >/dev/null
sc_wait_for 180 docker exec "$DB" healthcheck.sh --connect --innodb_initialized || fail "the database starts"
sc_new_disk "$VOL"
start_app
if serves 1200; then pass "SuiteCRM installs and serves its API"; else
  fail "SuiteCRM installs and serves its API"; docker logs --tail 30 "$APP" 2>&1 | sed 's/^/       | /'; exit 1; fi

U_ID="$(id_new)"; U_CLIENT="$(id_new)"; A_CLIENT="$(id_new)"; L_CLIENT="$(id_new)"
setup="$(printf '%s\n__JSON__\n%s\n' "$SETUP_PHP" "$(jq -cn --arg u "$U_ID" --arg l "$LINK_USER" --arg uc "$U_CLIENT" \
  --arg ac "$A_CLIENT" --arg lc "$L_CLIENT" --arg us "$U_SECRET" --arg as "$A_SECRET" --arg ls "$L_SECRET" \
  '{op: "setup", u_id: $u, l_id: $l, u_client: $uc, a_client: $ac, l_client: $lc, u_secret: $us, a_secret: $as, l_secret: $ls}')" |
  www_php)"
MINE="$(jq -r '.mine // empty' <<< "$setup" 2>/dev/null)"
ADMINS="$(jq -r '.admins // empty' <<< "$setup" 2>/dev/null)"
CALL="$(jq -r '.call // empty' <<< "$setup" 2>/dev/null)"
ROLE="$(jq -r '.role // empty' <<< "$setup" 2>/dev/null)"
ADMIN_ID="$(jq -r '.admin // empty' <<< "$setup" 2>/dev/null)"
if [ -n "$MINE" ] && [ -n "$ADMINS" ] && [ -n "$CALL" ] && [ -n "$ROLE" ]; then pass "the test's users, role, clients, leads and call are made"; else
  fail "the test's users, role, clients, leads and call are made"; sed -n '1,8s/^/       | /p' <<< "$setup"; exit 1; fi

echo " SuiteCRM's own files on the volume, as an earlier image left them"
docker stop -t 60 "$APP" >/dev/null; docker rm "$APP" >/dev/null
upstream_of "$MS" "$SC_WORK/ms" && upstream_of "$RS" "$SC_WORK/rs" && printf '\n// changed on this site\n' >> "$SC_WORK/rs"
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -v "$VOL:/v" -v "$SC_WORK:/w:ro" "$SC_SHAPER" \
  sh -c "cp /w/ms /v/$MS && cp /w/rs /v/$RS && chown 33:33 /v/$MS /v/$RS" >/dev/null
start_app
if serves 600; then pass "the site starts again"; else fail "the site starts again"; fi
whole_log "$APP"; log="$DOCKER_LOG"
assert_contains "the start puts the fixed ModuleService.php in place and says so" "$log" \
  "[suitecrm] $MS is now the image's fixed copy"
assert_eq "ModuleService.php on the volume is the fixed copy" "$(sha256sum < "$FIXDIR/$MS" | cut -d' ' -f1)" \
  "$(docker exec "$APP" sha256sum "/var/www/html/$MS" 2>/dev/null | cut -d' ' -f1)"
assert_contains "a changed RelationshipService.php is named in a warning" "$log" \
  "[suitecrm] WARNING: $RS is not SuiteCRM"
assert_eq "and left as it is" "$(sha256sum < "$SC_WORK/rs" | cut -d' ' -f1)" \
  "$(docker exec "$APP" sha256sum "/var/www/html/$RS" 2>/dev/null | cut -d' ' -f1)"
assert_eq "the fixed file is www-data's" "www-data" "$(docker exec "$APP" stat -c %U "/var/www/html/$MS" 2>/dev/null)"
# The rest of the case needs both fixed files.
docker exec "$APP" sh -c "cat /clouve/suitecrm/app/$RS > /var/www/html/$RS" 2>/dev/null

UT="$(token "$U_CLIENT" "$U_SECRET")"; AT="$(token "$A_CLIENT" "$A_SECRET")"; LT="$(token "$L_CLIENT" "$L_SECRET")"
if [ -n "$UT" ] && [ -n "$AT" ] && [ -n "$LT" ]; then pass "the three clients get tokens"; else fail "the three clients get tokens"; fi

echo " Row access in lists and counts (D503-167)"
EMAIL="filter%5Bemail1%5D%5Blike%5D=$(q '%@example.test')"
OR="filter%5Boperator%5D=or&filter%5Bid%5D%5Beq%5D=$MINE&filter%5Blast_name%5D%5Blike%5D=$(q 'Sm%')&page%5Bsize%5D=1"
r="$(call "$UT" GET "/Api/V8/module/Leads?$EMAIL")"
assert_eq "the user's email1 list returns the user's lead only" "200 $MINE" "$(code_of "$r") $(ids_of "$r")"
r="$(call "$UT" GET "/Api/V8/module/Leads?$EMAIL&page%5Bsize%5D=1")"
assert_eq "the user's email1 list counts one page" "1" "$(pages_of "$r")"
r="$(call "$UT" GET "/Api/V8/module/Leads?$OR")"
assert_eq "an OR filter that matches both leads counts one page for the user, and returns the user's lead" "1 $MINE" \
  "$(pages_of "$r") $(ids_of "$r")"
r="$(call "$UT" GET "/Api/V8/module/Leads")"
assert_eq "the user's plain list returns the user's lead only" "200 $MINE" "$(code_of "$r") $(ids_of "$r")"
r="$(call "$UT" GET "/Api/V8/module/Employees")"
answers "the user still lists employees" 200 "$r"
r="$(call "$AT" GET "/Api/V8/module/Leads?$EMAIL")"
assert_eq "the admin's email1 list returns both leads" "200 $(printf '%s\n' "$MINE" "$ADMINS" | sort | paste -sd ' ' -)" \
  "$(code_of "$r") $(ids_of "$r")"
r="$(call "$AT" GET "/Api/V8/module/Leads?$OR")"
assert_eq "the admin's OR filter counts two pages" "2" "$(pages_of "$r")"

echo " Business hours for a user who isn't an admin (D503-223)"
r="$(call "$UT" GET "/Api/V8/module/AOBH_BusinessHours")"
refused "the user's business hours list is refused" "$r"
r="$(call "$UT" POST "/Api/V8/module" '{"data":{"type":"AOBH_BusinessHours","attributes":{"name":"v8 test"}}}')"
refused "the user's business hours create is refused" "$r"

echo " The link's user (D503-6)"
r="$(call "$LT" GET "/Api/V8/meta/modules")"
answers "its module list answers" 200 "$r"
mapfile -t MODULES < <(tail -n +2 <<< "$r" | jq -r '.data.attributes | keys[]' 2>/dev/null)
MODULES+=(Users Employees)
if [ "${#MODULES[@]}" -gt 20 ]; then pass "the module list names ${#MODULES[@]} modules"; else fail "the module list names its modules"; fi
for f in Leads Cases; do
  r="$(call "$LT" GET "/Api/V8/meta/fields/$f")"
  answers "its $f field list answers" 200 "$r"
done
# sweep TOKEN ID: every module of MODULES, a list, a read of ID and a create, in one exec; one line per module:
# MODULE LIST READ CREATE, each the status, with d when the answer is a refusal (refused's two markers). The create
# names a field the module has (last_name for the modules of people, else name), so the params check passes it.
sweep() {
# shellcheck disable=SC2016
printf '%s\n' "${MODULES[@]}" | docker exec -i -e "T_T=$1" -e "T_ID=$2" "$APP" bash -c '
  f="$(mktemp)"; trap "rm -f \"$f\"" EXIT
  # den: "d" when the answer is a refusal, as SuiteCRM writes one, else nothing
  den() { grep -q -F -e "[AccessDeniedException]" -e "[Not Allowed]" "$f" && echo d; }
  while read -r m; do
    case "$m" in Leads|Contacts|Prospects|Users|Employees) a=last_name ;; *) a=name ;; esac
    l=$(curl -s -o "$f" -w "%{http_code}" "http://127.0.0.1/Api/V8/module/$m?page%5Bsize%5D=1" \
      -H "Accept: application/vnd.api+json" -H "Authorization: Bearer $T_T")$(den)
    g=$(curl -s -o "$f" -w "%{http_code}" "http://127.0.0.1/Api/V8/module/$m/$T_ID" \
      -H "Accept: application/vnd.api+json" -H "Authorization: Bearer $T_T")$(den)
    c=$(curl -s -o "$f" -w "%{http_code}" -X POST "http://127.0.0.1/Api/V8/module" \
      -H "Accept: application/vnd.api+json" -H "Content-Type: application/vnd.api+json" -H "Authorization: Bearer $T_T" \
      --data-binary "{\"data\":{\"type\":\"$m\",\"attributes\":{\"$a\":\"v8 link\"}}}")$(den)
    echo "$m $l $g $c"
  done' 2>/dev/null
}
# sweep_bad SWEEP: the modules whose list or read wasn't refused, or whose create wasn't refused (201 for Leads and
# Cases). A refusal is 400d (400, and the answer is a refusal).
sweep_bad() {
  awk '{ want_c = ($1 == "Leads" || $1 == "Cases") ? "201" : "400d"
         if ($2 != "400d" || $3 != "400d" || $4 != want_c) print $1 " list " $2 ", read " $3 ", create " $4 }' <<< "$1"
}
# Every module: a list, a read by id and a create. Leads and Cases may create.
bad="$(sweep_bad "$(sweep "$LT" "$ADMINS")")"
assert_eq "in every module (${#MODULES[@]}), a list and a read by id are refused, and a create but Leads' and Cases'" "" "$bad"
r="$(call "$LT" POST "/Api/V8/module" '{"data":{"type":"Leads","attributes":{"last_name":"v8 link-made"}}}')"
MADE="$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)"
answers "it creates a lead" 201 "$r"
r="$(call "$LT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"id\":\"$MADE\",\"attributes\":{\"last_name\":\"changed\"}}}")"
refused "it can't change the lead it made" "$r"
r="$(call "$LT" DELETE "/Api/V8/module/Leads/$MADE")"
refused "it can't delete the lead it made" "$r"
r="$(call "$LT" GET "/Api/V8/module/Leads/$ADMINS/relationships/calls")"
refused "it can't read a relationship" "$r"
r="$(call "$LT" POST "/Api/V8/module/Leads/$ADMINS/relationships" "{\"data\":{\"type\":\"Calls\",\"id\":\"$CALL\"}}")"
refused "it can't make a relationship" "$r"
r="$(call "$LT" POST "/Api/V8/module/Leads/$ADMINS/relationships/calls" "{\"data\":{\"type\":\"Calls\",\"id\":\"$CALL\"}}")"
refused "it can't make a relationship by its link" "$r"
# By its link: without one SuiteCRM takes the first of two Leads-Calls relationships, in the order of their random ids, and
# refuses lead_calls, whose link field a lead no longer has. That is SuiteCRM's own, on about half of all sites.
r="$(call "$AT" POST "/Api/V8/module/Leads/$ADMINS/relationships/calls" "{\"data\":{\"type\":\"Calls\",\"id\":\"$CALL\"}}")"
answers "(the admin makes one)" 201 "$r"
r="$(call "$LT" DELETE "/Api/V8/module/Leads/$ADMINS/relationships/calls/$CALL")"
refused "it can't remove a relationship" "$r"
r="$(call "$LT" GET "/Api/V8/module/Employees/$ADMIN_ID")"
refused "it can't read the admin as an employee" "$r"

echo " List access None"
printf '%s\n__JSON__\n%s\n' "$SETUP_PHP" "$(jq -cn --arg r "$ROLE" '{op: "list-none", role: $r}')" | www_php >/dev/null
r="$(call "$UT" GET "/Api/V8/module/Leads")"
refused "the user's plain list is refused" "$r"
r="$(call "$UT" GET "/Api/V8/module/Leads?$EMAIL")"
refused "the user's email1 list is refused" "$r"

# --- link -----------------------------------------------------------------------------------------------------------
if wants link; then
echo " The kit's link, as SuiteCRM's start sets it up (D503-150, design-kit 15.1 and section 4)"
LINK_CLIENT=789aa2c1-b3d0-4e01-8c99-ddac7afa01c9
LINK_ROLE=54c225cb-7805-44d7-80b5-11298327e9bf
HOOK_FILE=/clouve/suitecrm/installer/link-hooks/LinkRecordOwner.php
HOOK_LABEL='Clouve: the Customer Kit link'
K_SECRET="k-secret-$(rand)"
# dsql SQL: SuiteCRM's database, as the app's user.
dsql() { docker exec -e "MYSQL_PWD=$DB_PW" "$DB" mariadb -h 127.0.0.1 -u suitecrm suitecrm -N -B -e "$1" 2>/dev/null; }
# token_code CLIENT SECRET: the HTTP status of a client_credentials sign-in.
token_code() {
  # shellcheck disable=SC2016
  docker exec -e "T_C=$1" -e "T_S=$2" "$APP" bash -c '
    curl -s -o /dev/null -w "%{http_code}" -X POST http://127.0.0.1/Api/access_token --data-urlencode grant_type=client_credentials \
      --data-urlencode "client_id=$T_C" --data-urlencode "client_secret=$T_S"' 2>/dev/null
}
# link_tokens: how many token rows the link's client has.
link_tokens() { dsql "SELECT COUNT(*) FROM oauth2tokens WHERE client = '$LINK_CLIENT'"; }
# hooks_of MODULE: each entry of MODULE's hook file as "event|position|label|path|class|method", sorted.
hooks_of() {
  # shellcheck disable=SC2016
  printf '%s\n__JSON__\n%s\n' '<?php
define("sugarEntry", true); ob_start(); require_once "include/entryPoint.php"; require_once "include/utils/logic_utils.php";
$in = json_decode(stream_get_contents(STDIN), true); $h = get_hook_array($in["m"]); $out = [];
foreach (is_array($h) ? $h : [] as $e => $list) { foreach ($list as $x) { $out[] = $e . "|" . implode("|", $x); } }
sort($out); while (ob_get_level() > 0) { ob_end_clean(); } echo implode("\n", $out), "\n";' "$(jq -cn --arg m "$1" '{m: $m}')" | www_php
}
now_db() { dsql "SELECT UTC_TIMESTAMP()"; }
plant_token() {  # plant_token ID CLIENT DELETED EXPIRES-IN-SECONDS
  dsql "INSERT INTO oauth2tokens (id, date_entered, date_modified, deleted, token_is_revoked, token_type, access_token_expires,
    access_token, client, assigned_user_id) VALUES ('$1', UTC_TIMESTAMP(), UTC_TIMESTAMP(), $3, 0, 'Bearer',
    UTC_TIMESTAMP() + INTERVAL $4 SECOND, 'planted-$1', '$2', '$LINK_USER')" >/dev/null
}
T_ENDED="$(id_new)"; T_EXPIRED="$(id_new)"; T_LIVE="$(id_new)"; T_OTHER="$(id_new)"
plant_token "$T_ENDED" "$LINK_CLIENT" 1 3600
plant_token "$T_EXPIRED" "$LINK_CLIENT" 0 -3600
plant_token "$T_LIVE" "$LINK_CLIENT" 0 3600
plant_token "$T_OTHER" "$U_CLIENT" 1 -3600
# An entry with the link's label and an old path, as an earlier start could have left, and another hook of the site's.
# shellcheck disable=SC2016
printf '%s\n__JSON__\n{}\n' '<?php
define("sugarEntry", true); ob_start(); require_once "include/entryPoint.php"; require_once "include/utils/logic_utils.php";
file_put_contents("custom/clouve_test_hook.php", "<?php\nclass ClouveTestHook { public function run(\$b, \$e, \$a): void {} }\n");
check_logic_hook_file("Leads", "before_save", [1, "Clouve: the Customer Kit link", "/old/place/LinkRecordOwner.php", "ClouveLinkRecordOwner", "beforeSave"]);
check_logic_hook_file("Leads", "before_acl_check", [1, "Clouve: the Customer Kit link", "/old/place/LinkRecordOwner.php", "ClouveLinkRecordOwner", "beforeAclCheck"]);
check_logic_hook_file("Leads", "before_save", [2, "a hook of the site", "custom/clouve_test_hook.php", "ClouveTestHook", "run"]);
while (ob_get_level() > 0) { ob_end_clean(); } echo "planted\n";' | www_php >/dev/null
assert_eq "the test's hook of the site is PHP that loads" "ok" \
  "$(docker exec -u www-data "$APP" php -r 'require "/var/www/html/public/legacy/custom/clouve_test_hook.php"; echo class_exists("ClouveTestHook") ? "ok" : "no";' 2>&1)"
assert_eq "the test's tokens and hook entries are planted" "3 2" \
  "$(link_tokens) $(hooks_of Leads | grep -c -F '/old/place/LinkRecordOwner.php')"

# The site's own entries in the four hook files (SuiteCRM's install writes some: Elasticsearch's in the file for every
# module, Maps' and AOP's in Leads' and Cases'), before the start: the start keeps them as they are.
site_hooks() { grep -v -F "|$HOOK_LABEL|" <<< "$(hooks_of "$1")"; }
link_hooks() { grep -F "|$HOOK_LABEL|" <<< "$(hooks_of "$1")"; }
SITE_HOOKS_ALL="$(site_hooks '')"; SITE_HOOKS_LEADS="$(site_hooks Leads)"; SITE_HOOKS_CASES="$(site_hooks Cases)"
SITE_HOOKS_TOKENS="$(site_hooks OAuth2Tokens)"
docker stop -t 60 "$APP" >/dev/null; docker rm "$APP" >/dev/null
start_app -e "CLV_CRM_LINK_SECRET=$K_SECRET"
if serves 600; then pass "the site starts with the link's secret"; else fail "the site starts with the link's secret"; fi
docker_log_caught_up "$APP" "" 60 || fail "the start's log can be read to its end"
want_line="[suitecrm] the Customer Kit's link is set up: its own SuiteCRM user, role and OAuth2 client, and its hooks (2 ended tokens of its own removed)"
assert_contains "the start says the link is set up, and that it removed the link's two ended tokens" "$DOCKER_LOG" "$want_line"
[[ "$DOCKER_LOG" == *"$want_line"* ]] || grep -F "link" <<< "$DOCKER_LOG" | tail -n 4 | cut -c1-400 | sed 's/^/       the start said: /'
assert_eq "the link's user is limesurvey-link: active, not an admin, portal-only, off the employee list, with no usable password" \
  "limesurvey-link|LimeSurvey link|Active|Active|0|0|1|0|!" \
  "$(dsql "SELECT CONCAT_WS('|', user_name, last_name, status, employee_status, is_admin, is_group, portal_only, show_on_employees, user_hash) FROM users WHERE id = '$LINK_USER' AND deleted = 0")"
assert_eq "it has the link's role and no other" "$LINK_ROLE" \
  "$(dsql "SELECT GROUP_CONCAT(role_id) FROM acl_roles_users WHERE user_id = '$LINK_USER' AND deleted = 0")"
assert_eq "the role: Leads and Cases enabled, edit at Owner, every other right None" \
  "Cases access 89,Cases delete -99,Cases edit 75,Cases export -99,Cases import -99,Cases list -99,Cases massupdate -99,Cases view -99,Leads access 89,Leads delete -99,Leads edit 75,Leads export -99,Leads import -99,Leads list -99,Leads massupdate -99,Leads view -99" \
  "$(dsql "SELECT GROUP_CONCAT(CONCAT_WS(' ', a.category, a.name, ra.access_override) ORDER BY a.category, a.name) FROM acl_roles_actions ra JOIN acl_actions a ON a.id = ra.action_id AND a.deleted = 0 WHERE ra.role_id = '$LINK_ROLE' AND ra.deleted = 0 AND a.category IN ('Leads', 'Cases')")"
# A module's right the role doesn't set would be SuiteCRM's default, so a missing row counts as wrong.
assert_eq "and every other module disabled, with its other rights None (more than 100 rights checked)" "0 1" \
  "$(dsql "SELECT CONCAT_WS(' ', SUM(ra.id IS NULL OR IF(a.name = 'access', ra.access_override <> -98, ra.access_override <> -99)), COUNT(*) > 100) FROM acl_actions a LEFT JOIN acl_roles_actions ra ON ra.action_id = a.id AND ra.role_id = '$LINK_ROLE' AND ra.deleted = 0 WHERE a.deleted = 0 AND a.acltype = 'module' AND a.category NOT IN ('Leads', 'Cases')")"
assert_eq "the link's client: client_credentials, confidential, the link's user, the secret's sha256" \
  "LimeSurvey Integration (Clouve)|client_credentials|1|$LINK_USER|$(printf '%s' "$K_SECRET" | sha256sum | cut -d' ' -f1)" \
  "$(dsql "SELECT CONCAT_WS('|', name, allowed_grant_type, is_confidential, assigned_user_id, secret) FROM oauth2clients WHERE id = '$LINK_CLIENT' AND deleted = 0")"
assert_eq "the hook file for every module: the link's one entry, the access check's" \
  "before_acl_check|1|$HOOK_LABEL|$HOOK_FILE|ClouveLinkRecordOwner|beforeAclCheck" "$(link_hooks '')"
want_hooks="before_save|1|$HOOK_LABEL|$HOOK_FILE|ClouveLinkRecordOwner|beforeSave"
assert_eq "Leads' hook file: the link's one entry, the creator's, by the image's path (the old ones gone)" "$want_hooks" "$(link_hooks Leads)"
assert_eq "Cases' hook file: the link's one entry, the creator's" "$want_hooks" "$(link_hooks Cases)"
assert_eq "OAuth2Tokens' hook file: the link's one entry, the sign-out's" \
  "after_delete|1|$HOOK_LABEL|$HOOK_FILE|ClouveLinkRecordOwner|afterTokenDelete" "$(link_hooks OAuth2Tokens)"
bad=""
[ "$(site_hooks '')" = "$SITE_HOOKS_ALL" ] || bad="$bad every-module"
[ "$(site_hooks Leads)" = "$SITE_HOOKS_LEADS" ] || bad="$bad Leads"
[ "$(site_hooks Cases)" = "$SITE_HOOKS_CASES" ] || bad="$bad Cases"
[ "$(site_hooks OAuth2Tokens)" = "$SITE_HOOKS_TOKENS" ] || bad="$bad OAuth2Tokens"
assert_eq "the site's own entries in the four files are as they were (SuiteCRM's, and the test's hook of the site in Leads')" "" "$bad"
assert_eq "(the test's hook of the site was among them)" "1" \
  "$(grep -c -F "before_save|2|a hook of the site|custom/clouve_test_hook.php|ClouveTestHook|run" <<< "$SITE_HOOKS_LEADS")"
assert_eq "the hook file is root's, mode 644, in a folder of root's" "root 644 root 755" \
  "$(docker exec "$APP" stat -c '%U %a' "$HOOK_FILE" "${HOOK_FILE%/*}" 2>/dev/null | paste -sd ' ' -)"
assert_eq "the ended and the expired token of the link are gone, its live one and another client's ended one stay" "0 0 1 1" \
  "$(for t in "$T_ENDED" "$T_EXPIRED" "$T_LIVE" "$T_OTHER"; do dsql "SELECT COUNT(*) FROM oauth2tokens WHERE id = '$t'"; done | paste -sd ' ' -)"

answers "a wrong secret gets no token" 401 "$(token_code "$LINK_CLIENT" "$K_SECRET-x")"$'\n'
KT="$(token "$LINK_CLIENT" "$K_SECRET")"
if [ -n "$KT" ]; then pass "the link's client gets a token with the secret"; else fail "the link's client gets a token with the secret"; fi
r="$(call "$KT" GET "/Api/V8/meta/modules")"
answers "its module list answers" 200 "$r"
for f in Leads Cases; do answers "its $f field list answers" 200 "$(call "$KT" GET "/Api/V8/meta/fields/$f")"; done
assert_eq "in every module (${#MODULES[@]}, Users and Employees among them), a list and a read by id are refused, and a create but Leads' and Cases'" \
  "" "$(sweep_bad "$(sweep "$KT" "$ADMINS")")"

echo " What the link makes, and can't reach after (15.1)"
r="$(call "$KT" POST "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"attributes\":{\"last_name\":\"Linkmade-$K_SECRET\",\"created_by\":\"$ADMIN_ID\",\"modified_user_id\":\"$ADMIN_ID\",\"date_entered\":\"2001-02-03 04:05:06\"}}}")"
answers "it creates a lead that names the admin as its creator" 201 "$r"
LEAD="$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)"
assert_eq "the lead has no assignee, and the link's user created it and changed it last, now" "|$LINK_USER|$LINK_USER|1" \
  "$(dsql "SELECT CONCAT_WS('|', IFNULL(assigned_user_id, ''), created_by, modified_user_id, date_entered > UTC_TIMESTAMP() - INTERVAL 10 MINUTE) FROM leads WHERE id = '$LEAD'")"
refused "it can't read that lead" "$(call "$KT" GET "/Api/V8/module/Leads/$LEAD")"
r="$(call "$KT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"id\":\"$LEAD\",\"attributes\":{\"last_name\":\"Linkmade-$K_SECRET\"}}}")"
refused "a change that changes nothing (its own last name again) is refused" "$r"
assert_eq "and its answer holds no field of the lead" "0" "$(grep -c -F "Linkmade-" <<< "$r")"
refused "a change of its last name is refused" "$(call "$KT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"id\":\"$LEAD\",\"attributes\":{\"last_name\":\"changed\"}}}")"
assert_eq "and the lead is as it was" "Linkmade-$K_SECRET" "$(dsql "SELECT last_name FROM leads WHERE id = '$LEAD'")"
dsql "UPDATE leads SET assigned_user_id = '$LINK_USER' WHERE id = '$LEAD'" >/dev/null
refused "once staff assign the lead to the link, it still can't read it" "$(call "$KT" GET "/Api/V8/module/Leads/$LEAD")"
refused "or change it" "$(call "$KT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"id\":\"$LEAD\",\"attributes\":{\"last_name\":\"changed\"}}}")"
assert_eq "and the lead is as it was" "Linkmade-$K_SECRET" "$(dsql "SELECT last_name FROM leads WHERE id = '$LEAD'")"
# AOP's case distribution set to one named user (the owner test's user).
# shellcheck disable=SC2016
docker exec -u www-data -e "T_U=$U_ID" "$APP" sh -c 'f=/var/www/html/public/legacy/config_override.php
  [ -f "$f" ] || printf "<?php\n" > "$f"
  printf "\$sugar_config[\"aop\"][\"distribution_method\"] = \"singleUser\";\n\$sugar_config[\"aop\"][\"distribution_user_id\"] = \"%s\";\n" "$T_U" >> "$f"' 2>/dev/null
# opcache looks at a file's time at most every 2 s (revalidate_freq), and the request before this one read
# config_override.php, so the next request could still run the old copy.
sleep 3
r="$(call "$KT" POST "/Api/V8/module" "{\"data\":{\"type\":\"Cases\",\"attributes\":{\"name\":\"Linkcase-$K_SECRET\"}}}")"
answers "it creates a case" 201 "$r"
CASE="$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)"
assert_eq "the case goes to the user AOP's distribution names, and the link's user created it" "$U_ID|$LINK_USER|$LINK_USER" \
  "$(dsql "SELECT CONCAT_WS('|', IFNULL(assigned_user_id, ''), created_by, modified_user_id) FROM cases WHERE id = '$CASE'")"
refused "it can't read that case" "$(call "$KT" GET "/Api/V8/module/Cases/$CASE")"
r="$(call "$KT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Cases\",\"id\":\"$CASE\",\"attributes\":{\"name\":\"Linkcase-$K_SECRET\"}}}")"
refused "a change of the case that changes nothing (its own subject again) is refused" "$r"
assert_eq "and its answer holds no field of the case" "0" "$(grep -c -F "Linkcase-" <<< "$r")"
refused "a change of its subject is refused" "$(call "$KT" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Cases\",\"id\":\"$CASE\",\"attributes\":{\"name\":\"changed\"}}}")"
assert_eq "and the case is as it was" "Linkcase-$K_SECRET" "$(dsql "SELECT name FROM cases WHERE id = '$CASE'")"
r="$(call "$AT" POST "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"attributes\":{\"last_name\":\"Adminmade\",\"assigned_user_id\":\"$U_ID\"}}}")"
answers "the admin creates a lead for the owner test's user" 201 "$r"
assert_eq "it keeps the admin's assignee, and the admin created it" "$U_ID|$ADMIN_ID" \
  "$(dsql "SELECT CONCAT_WS('|', assigned_user_id, created_by) FROM leads WHERE id = '$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)'")"
# shellcheck disable=SC2016
users="$(printf '%s\n__JSON__\n{}\n' '<?php
define("sugarEntry", true); ob_start(); require_once "include/entryPoint.php";
$u = get_user_array(false); while (ob_get_level() > 0) { ob_end_clean(); } echo implode("\n", array_keys($u)), "\n";' | www_php)"
assert_eq "the link's user is in no Assigned to list, and the owner test's user is" "0 1" \
  "$(grep -c -x -F "$LINK_USER" <<< "$users") $(grep -c -x -F "$U_ID" <<< "$users")"

echo " Sign-outs (section 4)"
before="$(link_tokens)"
KT2="$(token "$LINK_CLIENT" "$K_SECRET")"
assert_eq "a sign-in adds one row of the link's" "$((before + 1))" "$(link_tokens)"
answers "its sign-out answers" 200 "$(call "$KT2" POST "/Api/V8/logout")"
assert_eq "and leaves the link's rows as they were before the sign-in" "$before" "$(link_tokens)"
r="$(call "$KT2" GET "/Api/V8/meta/modules")"
if [ "$(code_of "$r")" = 401 ]; then pass "the token that signed out is refused"; else
  fail "the token that signed out is refused (status $(code_of "$r"))"; fi
AT2="$(token "$A_CLIENT" "$A_SECRET")"
ended_a="$(dsql "SELECT COUNT(*) FROM oauth2tokens WHERE client = '$A_CLIENT' AND deleted = 1")"
answers "the admin's client signs out" 200 "$(call "$AT2" POST "/Api/V8/logout")"
assert_eq "and its row stays, marked ended, as SuiteCRM leaves it" "$((ended_a + 1))" \
  "$(dsql "SELECT COUNT(*) FROM oauth2tokens WHERE client = '$A_CLIENT' AND deleted = 1")"

echo " With SuiteCRM's own V8 services (a site whose copies were changed): the role and the hooks alone"
# The start puts the fixed copies only over SuiteCRM's own files, and leaves a changed one with a warning. With the
# fixed copies the link reaches no record but its creates, so the hooks are reached only without them. SuiteCRM's own
# two files here, for this part (opcache looks at a file again after 2 s).
upstream_of "$MS" "$SC_WORK/ms2" && upstream_of "$RS" "$SC_WORK/rs2"
for f in "$MS:ms2" "$RS:rs2"; do
  docker exec -i -u www-data -e "T_F=/var/www/html/${f%%:*}" "$APP" sh -c 'cat > "$T_F"' < "$SC_WORK/${f#*:}" 2>/dev/null
done
sleep 3
assert_eq "SuiteCRM's own ModuleService.php and RelationshipService.php are in place" \
  "$(sha256sum < "$SC_WORK/ms2" | cut -d' ' -f1) $(sha256sum < "$SC_WORK/rs2" | cut -d' ' -f1)" \
  "$(docker exec "$APP" sha256sum "/var/www/html/$MS" "/var/www/html/$RS" 2>/dev/null | cut -d' ' -f1 | paste -sd ' ' -)"
r="$(call "$AT" POST "/Api/V8/module" "{\"data\":{\"type\":\"Accounts\",\"attributes\":{\"name\":\"Acct-$K_SECRET\"}}}")"
answers "the admin creates an account" 201 "$r"
ACCT="$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)"
# Without the role's rows for Accounts, SuiteCRM's defaults apply to the link's user there (all allowed), as in a
# module installed after the start. And the link's user in a security group.
dsql "UPDATE acl_roles_actions ra JOIN acl_actions a ON a.id = ra.action_id SET ra.deleted = 1 WHERE ra.role_id = '$LINK_ROLE' AND a.category = 'Accounts'" >/dev/null
G_ID="$(id_new)"
dsql "INSERT INTO securitygroups (id, name, date_entered, date_modified, deleted) VALUES ('$G_ID', 'Linkgroup', UTC_TIMESTAMP(), UTC_TIMESTAMP(), 0)" >/dev/null
dsql "INSERT INTO securitygroups_users (id, date_modified, deleted, securitygroup_id, user_id) VALUES ('$(id_new)', UTC_TIMESTAMP(), 0, '$G_ID', '$LINK_USER')" >/dev/null
assert_eq "the role has no right for Accounts left, and the link's user is in a security group" "0 1" \
  "$(dsql "SELECT COUNT(*) FROM acl_roles_actions ra JOIN acl_actions a ON a.id = ra.action_id WHERE ra.role_id = '$LINK_ROLE' AND ra.deleted = 0 AND a.category = 'Accounts'") $(dsql "SELECT COUNT(*) FROM securitygroups_users WHERE user_id = '$LINK_USER' AND deleted = 0")"
KT4="$(token "$LINK_CLIENT" "$K_SECRET")"
r="$(call "$KT4" POST "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"attributes\":{\"last_name\":\"Hooksmade-$K_SECRET\"}}}")"
answers "the link still creates a lead" 201 "$r"
LEAD2="$(tail -n +2 <<< "$r" | jq -r '.data.id // empty' 2>/dev/null)"
refused "it can't read that lead" "$(call "$KT4" GET "/Api/V8/module/Leads/$LEAD2")"
dsql "UPDATE leads SET assigned_user_id = '$LINK_USER' WHERE id = '$LEAD2'" >/dev/null
refused "or change it once it is assigned to the link (the role's edit at Owner)" \
  "$(call "$KT4" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Leads\",\"id\":\"$LEAD2\",\"attributes\":{\"last_name\":\"changed\"}}}")"
refused "or delete it" "$(call "$KT4" DELETE "/Api/V8/module/Leads/$LEAD2")"
assert_eq "and the lead is as it was" "Hooksmade-$K_SECRET 0" "$(dsql "SELECT CONCAT_WS(' ', last_name, deleted) FROM leads WHERE id = '$LEAD2'")"
refused "it can't list accounts" "$(call "$KT4" GET "/Api/V8/module/Accounts")"
refused "or read the admin's account" "$(call "$KT4" GET "/Api/V8/module/Accounts/$ACCT")"
refused "or change it" "$(call "$KT4" PATCH "/Api/V8/module" "{\"data\":{\"type\":\"Accounts\",\"id\":\"$ACCT\",\"attributes\":{\"name\":\"changed\"}}}")"
refused "or delete it" "$(call "$KT4" DELETE "/Api/V8/module/Accounts/$ACCT")"
refused "or create an account" "$(call "$KT4" POST "/Api/V8/module" "{\"data\":{\"type\":\"Accounts\",\"attributes\":{\"name\":\"Linkacct-$K_SECRET\"}}}")"
assert_eq "and the account is as it was, with no other" "Acct-$K_SECRET 0 0" \
  "$(dsql "SELECT CONCAT_WS(' ', name, deleted) FROM accounts WHERE id = '$ACCT'") $(dsql "SELECT COUNT(*) FROM accounts WHERE name = 'Linkacct-$K_SECRET'")"
call "$KT4" POST "/Api/V8/logout" >/dev/null
# The fixed copies back.
for f in "$MS" "$RS"; do docker exec "$APP" sh -c "cat /clouve/suitecrm/app/$f > /var/www/html/$f" 2>/dev/null; done
sleep 3

echo " A start whose hook file www-data can't read"
n="$(docker_log_lines "$APP")"
docker exec "$APP" chmod 600 "$HOOK_FILE"
docker restart -t 60 "$APP" >/dev/null
if serves 600; then pass "the site still starts"; else fail "the site still starts"; fi
slice="$(docker_log_after "$APP" "$n")"
assert_contains "the start says why the link isn't set up, and that its user is off and its sign-ins ended" "$slice" \
  "[suitecrm] WARNING: the Customer Kit's link was not set up: www-data can't read the hook file $HOOK_FILE. Its SuiteCRM user is off, and its sign-ins ended, until a start sets the link up"
assert_contains "and what that means for LimeSurvey" "$slice" \
  "[suitecrm] WARNING: the Customer Kit's link is not set up, so LimeSurvey can't sign in to SuiteCRM until a start sets it up"
assert_eq "the link's user is off, and the link has no token left" "Inactive 0" \
  "$(dsql "SELECT status FROM users WHERE id = '$LINK_USER'") $(link_tokens)"
r="$(call "$KT" GET "/Api/V8/meta/modules")"
if [ "$(code_of "$r")" = 401 ]; then pass "the link's earlier token is refused"; else
  fail "the link's earlier token is refused (status $(code_of "$r"))"; fi
code="$(token_code "$LINK_CLIENT" "$K_SECRET")"
if [ "$code" != 200 ] && [ -z "$(token "$LINK_CLIENT" "$K_SECRET")" ]; then pass "a sign-in with the secret gets no token (HTTP $code)"; else
  fail "a sign-in with the secret gets no token (HTTP $code)"; fi
n="$(docker_log_lines "$APP")"
docker exec "$APP" chmod 644 "$HOOK_FILE"
docker restart -t 60 "$APP" >/dev/null
if serves 600; then pass "the site starts again"; else fail "the site starts again"; fi
slice="$(docker_log_after "$APP" "$n")"
assert_contains "with the file readable again, the next start sets the link up" "$slice" \
  "[suitecrm] the Customer Kit's link is set up: its own SuiteCRM user, role and OAuth2 client, and its hooks"
KT3="$(token "$LINK_CLIENT" "$K_SECRET")"
if [ -n "$KT3" ] && [ "$(dsql "SELECT status FROM users WHERE id = '$LINK_USER'")" = Active ]; then
  pass "the link's user is on, and the link signs in"; else fail "the link's user is on, and the link signs in"; fi
call "$KT3" POST "/Api/V8/logout" >/dev/null
assert_eq "that start gave the role its rights for Accounts back, and took the link's user out of the group" "0 1 0" \
  "$(dsql "SELECT CONCAT_WS(' ', SUM(ra.id IS NULL OR IF(a.name = 'access', ra.access_override <> -98, ra.access_override <> -99)), COUNT(*) > 3) FROM acl_actions a LEFT JOIN acl_roles_actions ra ON ra.action_id = a.id AND ra.role_id = '$LINK_ROLE' AND ra.deleted = 0 WHERE a.deleted = 0 AND a.acltype = 'module' AND a.category = 'Accounts'") $(dsql "SELECT COUNT(*) FROM securitygroups_users WHERE user_id = '$LINK_USER' AND deleted = 0")"
fi

whole_log "$APP"; log="$DOCKER_LOG"
leaked=0
for s in "$DB_PW" "$ROOT_PW" "$OPS_PW" "$ADMIN_PW" "$U_SECRET" "$A_SECRET" "$L_SECRET" ${K_SECRET:+"$K_SECRET"}; do
  [[ "$log" == *"$s"* ]] && leaked=1
done
assert_eq "no password or client secret is in the container's log" 0 "$leaked"

[ "$FAILED" = 0 ] && echo "All checks passed." || echo "Some checks failed."
exit "$FAILED"
