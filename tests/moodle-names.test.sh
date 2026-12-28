#!/bin/bash
# ============================================================================
# A new Moodle has the short name and the admin's name typed at the launch, and no other start touches them
# ============================================================================
# The launch form asks for a short name (MOODLE_SHORTNAME) and the admin's full name (MOODLE_FULLNAME). Up to release
# 5.0.5 the install ignored both: the short name was the site's name, and every admin was called "Admin User". From
# 5.0.6 the first install sets them (installer/install.sh, site-names.php). The short name goes through Moodle's own
# install.php; it has no option for the admin's name, so that is set right after it.
#
# Cases (default: all):
#   listing   without Docker: Moodle's listing and the Education Kit's fill the short name with the organization's name
#             and the full name with the customer's, and the two docker-compose.yml files name an admin in two words.
#   names     this checkout's site-names.php in the image: the short name, and how the full name is split, for
#             everything that can be typed.
#   step      this checkout's install.sh in the image, with stand-ins for Moodle's install.php, its cfg.php and its
#             config.php: install.php gets the short name; the admin's name is set after it, as www-data, with none of
#             the start's passwords and with the name on no command line; when that fails, the install goes on and the
#             log says so; when install.php fails, it doesn't run.
#   sites     real sites, side by side: one with names of three words, quotes, an emoji and Arabic; one whose names are
#             longer than Moodle's columns; one with nothing typed; and a site that the older image installed. The
#             admin's profile page and the site have the names. The first starts again with other names in its settings,
#             as a resume and a clone do, and the older one on the image under test, as an Upgrade does: both keep theirs.
#
# Usage: bash tests/moodle-names.test.sh [--image moodle=<ref>] [--image moodle-mysql=<ref>]
#        [--image moodle-old=<ref>] [listing|names|step|sites]...
# The images default to r0.clv.zone/e2eorg/moodle:latest and moodle-mysql:latest (./build.sh moodle first), and
# moodle-old, an image from before 5.0.6, to moodle:2026.12.09. Containers and volumes are named
# ${MOODLE_NAMES_TEST_PREFIX:-mna}-<pid>-<site>. It makes no Docker network: each Moodle runs in its database's network,
# which has no way out. Every docker run takes HOG_CPUSET's cores when it is set. Needs Docker, but for listing, which
# needs python3 with PyYAML. About 5 minutes on a quiet machine.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALLER="$REPO/apps/moodle/image/installer"
# docker_log_caught_up: a log read once Docker has copied everything the container printed so far (D503-146)
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"

APP_IMAGE=r0.clv.zone/e2eorg/moodle:latest
DB_IMAGE=r0.clv.zone/e2eorg/moodle-mysql:latest
OLD_IMAGE=r0.clv.zone/e2eorg/moodle:2026.12.09
CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      case "${2:-}" in
        moodle=?*) APP_IMAGE="${2#moodle=}" ;;
        moodle-mysql=?*) DB_IMAGE="${2#moodle-mysql=}" ;;
        moodle-old=?*) OLD_IMAGE="${2#moodle-old=}" ;;
        *) echo "--image takes moodle=<ref>, moodle-mysql=<ref> or moodle-old=<ref>" >&2; exit 2 ;;
      esac
      shift ;;
    listing | names | step | sites) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^needs python3/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(listing names step sites)
wants() { [[ " ${CASES[*]} " == *" $1 "* ]]; }
IMAGES=()
if wants names || wants step || wants sites; then IMAGES+=("$APP_IMAGE"); fi
if wants sites; then IMAGES+=("$DB_IMAGE" "$OLD_IMAGE"); fi
for image in "${IMAGES[@]}"; do
  docker image inspect "$image" > /dev/null 2>&1 || { echo "No image $image on this machine, or no Docker." >&2; exit 2; }
done

PREFIX="${MOODLE_NAMES_TEST_PREFIX:-mna}-$$"
WORK="$(mktemp -d)" || exit 2
SITES=(typed long none old)
cleanup() {
  local site
  for site in "${SITES[@]}"; do
    docker rm -f "$PREFIX-$site-app" "$PREFIX-$site-db"
    docker volume rm -f "$PREFIX-$site-html" "$PREFIX-$site-data" "$PREFIX-$site-sql"
  done > /dev/null 2>&1
  rm -rf -- "$WORK"
}
trap cleanup EXIT
# Each case prints to its own file, side by side with the others; the files are shown in order at the end.
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
is() { if [[ "$3" == "$2" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
run() { docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} "$@"; }
times() { local out=""; for ((i = 0; i < $2; i++)); do out+="$1"; done; printf '%s' "$out"; }

# --- listing --------------------------------------------------------------------------------------------------------
listing() {
  python3 - "$REPO" <<'PY'
import sys, yaml
repo = sys.argv[1]
ok = lambda name, good, more="": print(f"  \033[3{'2mPASS' if good else '1mFAIL'}\033[0m {name}{'' if good else f': {more}'}")
for place in ("apps/moodle", "bundles/education-kit"):
    env = yaml.safe_load(open(f"{repo}/{place}/clv-docker-compose.yml"))["services"]["moodle"]["environment"]
    ok(f"{place}: the short name starts as the organization's name", env.get("MOODLE_SHORTNAME") == "{org.name}", env.get("MOODLE_SHORTNAME"))
    ok(f"{place}: the full name starts as the customer's", env.get("MOODLE_FULLNAME") == "{user.firstName} {user.lastName}", env.get("MOODLE_FULLNAME"))
    local = yaml.safe_load(open(f"{repo}/{place}/docker-compose.yml"))["services"]["moodle"]["environment"]
    ok(f"{place}: docker-compose.yml's admin has a first and a last name", len(local.get("MOODLE_FULLNAME", "").split()) == 2, local.get("MOODLE_FULLNAME"))
    ok(f"{place}: docker-compose.yml's short name isn't the admin's", local.get("MOODLE_SHORTNAME") not in ("Admin", None), local.get("MOODLE_SHORTNAME"))
PY
}

# --- names ----------------------------------------------------------------------------------------------------------
names() {
  # shellcheck disable=SC2016  # PHP for the container
  run --rm -i --network none -v "$INSTALLER:/i:ro" --entrypoint php "$APP_IMAGE" -n -r '
    require "/i/site-names.php";
    $long = str_repeat("é", 300);
    foreach ([["Acme", "The Acme School"], ["", "The Acme School"], ["  \t", "The Acme School"], ["0", "The Acme School"],
              ["  Acme   Ltd ", "S"], ["Acme\nLtd", "S"], ["O\x27Brien \"&\" \\ $5 100% 🎓", "S"], [$long, "S"], ["", $long],
              [str_repeat("a", 254) . " b", "S"], ["\xff\xfe", "S"], ["", "  Two  Words "], [" ", "  "],
              ["<b>Acme</b> & Co", "S"], ["<b> </b>", "The <i>Acme</i> School"], ["", "<b></b>"], ["", str_repeat("<b></b>", 40)]] as [$short, $site]) {
        echo "short|", strtr($short, "\n\t", "~^"), "|", $got = moodle_short_name($short, $site), "|", mb_strlen($got), "\n";
    }
    foreach (["Ada Lovelace", "Ada King Lovelace", "Ada", "", " \t\n", "  Ada   King \n Lovelace  ", "Ada\u{a0}Lovelace", "عائشة بنت أحمد",
              "O\x27Brien D\x27Arcy", "A\\B \$C", "李小龍", str_repeat("é", 120) . " " . str_repeat("ø", 130), str_repeat("a", 99) . " b c",
              "Ada \xff"] as $typed) {
        echo "full|", strtr($typed, "\n\t", "~^"), "|", implode("|", $got = moodle_admin_names($typed)), "|", implode(",", array_keys($got)), "|", implode(",", array_map("mb_strlen", $got)), "\n";
    }
  ' > "$WORK/names" 2>&1
  short() { is "the short name: $1" "short|$2" "$(grep -aF "short|${2%%|*}|" "$WORK/names" | grep -axF "short|$2" || sed -n "$3p" "$WORK/names")"; }
  full() { is "the admin's name: $1" "full|$2" "$(sed -n "$((17 + $3))p" "$WORK/names")"; }
  short "what was typed" "Acme|Acme|4" 1
  short "the site's name when nothing was typed" "|The Acme School|15" 2
  short "the site's name when only spaces were" "  ^|The Acme School|15" 3
  short "the site's name for 0, which install.php takes for nothing" "0|The Acme School|15" 4
  short "without the spaces around it, and one between words" "  Acme   Ltd |Acme Ltd|8" 5
  short "a line break is a space" "Acme~Ltd|Acme Ltd|8" 6
  short "quotes, a backslash, a dollar, a percent sign and an emoji stay" "O'Brien \"&\" \\ \$5 100% 🎓|O'Brien \"&\" \\ \$5 100% 🎓|23" 7
  short "at most Moodle's 255 characters" "$(times é 300)|$(times é 255)|255" 8
  short "at most 255 of the site's name" "|$(times é 255)|255" 9
  short "no space at the end where it is cut" "$(times a 254) b|$(times a 254)|254" 10
  is "the short name: broken bytes give no error and no empty name" "2 characters" "$(sed -n 11p "$WORK/names" | awk -F '|' '{print $4 " characters"}')"
  short "the site's name is tidied too" "|Two Words|9" 12
  short "a site's name of spaces alone goes to install.php as it is, as before" " |  |2" 13
  short "without tags, which Moodle's own form refuses" "<b>Acme</b> & Co|Acme & Co|9" 14
  short "the site's name, without its tags, when only tags were typed" "<b> </b>|The Acme School|15" 15
  short "a site's name of tags alone goes to install.php as it is, as before" "|<b></b>|7" 16
  short "... but for what is longer than Moodle's 255 characters" "|$(times '<b></b>' 36)<b>|255" 17
  full "two words" "Ada Lovelace|Ada|Lovelace|firstname,lastname|3,8" 1
  full "three words: the last is the last name" "Ada King Lovelace|Ada King|Lovelace|firstname,lastname|8,8" 2
  full "one word is the first name, and the last stays Moodle's" "Ada|Ada|firstname|3" 3
  full "nothing typed: both stay Moodle's" "|||" 4
  full "only spaces: the same" " ^~|||" 5
  full "spaces and line breaks around and between" "  Ada   King ~ Lovelace  |Ada King|Lovelace|firstname,lastname|8,8" 6
  full "a space that doesn't break" "Ada"$'\u00a0'"Lovelace|Ada|Lovelace|firstname,lastname|3,8" 7
  full "Arabic" "عائشة بنت أحمد|عائشة بنت|أحمد|firstname,lastname|9,4" 8
  full "apostrophes" "O'Brien D'Arcy|O'Brien|D'Arcy|firstname,lastname|7,6" 9
  full "a backslash and a dollar" "A\\B \$C|A\\B|\$C|firstname,lastname|3,2" 10
  full "a name with no space at all" "李小龍|李小龍|firstname|3" 11
  full "each at most Moodle's 100 characters" "$(times é 120) $(times ø 130)|$(times é 100)|$(times ø 100)|firstname,lastname|100,100" 12
  full "no space at the end where it is cut" "$(times a 99) b c|$(times a 99)|c|firstname,lastname|99,1" 13
  is "the admin's name: broken bytes give no error" "Ada 2 names" "$(sed -n 31p "$WORK/names" | awk -F '|' '{print $3 " " split($5, k, ",") " names"}')"
  is "PHP said nothing" 31 "$(wc -l < "$WORK/names")"
}

# --- step -----------------------------------------------------------------------------------------------------------
# install_with NAME SHORT FULL INSTALL_EXIT DATABASE: install.sh in a container of its own (its reap ends every process
# of www-data's there); prints what the stand-ins wrote, install.sh's status and its log. DATABASE is ok or fails.
install_with() {
  # shellcheck disable=SC2016  # for the container's shell
  printf '%s\n%s\n' Sample-Admin-1 Sample-Db-1 | run --rm -i --network none -v "$INSTALLER:/i:ro" --entrypoint bash \
    -e MOODLE_SHORTNAME="$2" -e MOODLE_FULLNAME="$3" -e MOODLE_SITE_NAME="The Acme School" -e CLOUVE_OPS_PASSWORD=Sample-Ops-1 \
    -e DB_HOST=db -e DB_NAME=moodle -e DB_USER=moodle -e MOODLE_INSTALL_PATH=/site -e MOODLEDATA_PATH=/data \
    -e MOODLE_PACKAGE_INSTALLER=/pkg "$APP_IMAGE" -c '
      mkdir -p /pkg /site/admin/cli /data
      printf "#!/bin/sh\nexit 0\n" > /pkg/upgrade.sh; chmod 755 /pkg/upgrade.sh
      cp /i/time-zone.php /i/site-names.php /pkg/ 2> /dev/null
      cat > /site/seen.php <<\PHP
<?php
// seen WHAT: a line of who runs, with how many of the passwords, and how many command lines here hold the admin'\''s last
// name (written in two parts, since this text is on one itself).
function seen($what) {
    $held = 0;
    foreach (glob("/proc/[0-9]*/cmdline") as $f) { $held += substr_count((string) @file_get_contents($f), "Love" . "lace"); }
    $secrets = count(preg_grep("/Sample-(Admin|Db|Ops)-1/", getenv()));
    file_put_contents("/tmp/ran", "$what " . posix_getpwuid(posix_geteuid())["name"] . " $secrets $held\n", FILE_APPEND);
}
PHP
      cat > /site/admin/cli/install.php <<\PHP
<?php
require "/site/seen.php";
seen("install " . implode("", preg_grep("/^--shortname/", $argv)));
exit((int) file_get_contents("/site/install-exit"));
PHP
      printf "%s" "<?php require \"/site/seen.php\"; seen(\"cfg\");" > /site/admin/cli/cfg.php
      cat > /site/config.php <<\PHP
<?php
require "/site/seen.php";
define("MOODLE_INTERNAL", true); define("PARAM_NOTAGS", "notags");
if (!defined("CLI_SCRIPT")) { seen("config without CLI_SCRIPT"); }
function clean_param($value, $type) { return $type === PARAM_NOTAGS ? strip_tags($value) : $value; }
function get_admin() { return (object) ["id" => "2"]; }
$DB = new class {
    function update_record($table, $row) {
        if (trim(file_get_contents("/site/database")) !== "ok") { throw new Exception("Error writing to database: Ada Love" . "lace"); }
        seen("update $table " . json_encode($row));
    }
};
PHP
      printf "%s" "'"$4"'" > /site/install-exit; printf "%s" "'"$5"'" > /site/database
      bash /i/install.sh > /tmp/log 2>&1; echo "status $?"; cat /tmp/ran; sed "s/^/log: /" /tmp/log
    ' > "$WORK/step-$1" 2>&1
}
step() {
  local warning="log: ⚠ Warning: the admin's name from the launch form couldn't be set, so it is Moodle's own, Admin User. The admin can change it in Moodle, in their profile"
  install_with typed "  Acme " "Ada King Lovelace" 0 ok &
  install_with one "" Ada 0 ok &
  install_with none "" "  " 0 ok &
  install_with tags Acme "<b>Ada</b> Lovelace<br>" 0 ok &
  install_with only-tags Acme "<br>" 0 ok &
  install_with db-fails Acme "Ada Lovelace" 0 fails &
  install_with install-fails Acme "Ada Lovelace" 7 ok &
  wait
  ran() { grep -v '^log: ' "$WORK/step-$1" | tr '\n' '#'; }
  is "install.php gets the short name; then the admin's name is set, as www-data, with none of the start's passwords and the name on no command line" \
    'status 0#install --shortname=Acme www-data 0 0#update user {"id":"2","firstname":"Ada King","lastname":"Lovelace"} www-data 0 0#cfg www-data 0 0#' "$(ran typed)"
  is "no short name: the site's name; one word: the first name alone" \
    'status 0#install --shortname=The Acme School www-data 0 0#update user {"id":"2","firstname":"Ada"} www-data 0 0#cfg www-data 0 0#' "$(ran one)"
  is "no name: nothing is set" 'status 0#install --shortname=The Acme School www-data 0 0#cfg www-data 0 0#' "$(ran none)"
  is "tags are taken out, as Moodle's profile form does" \
    'status 0#install --shortname=Acme www-data 0 0#update user {"id":"2","firstname":"Ada","lastname":"Lovelace"} www-data 0 0#cfg www-data 0 0#' "$(ran tags)"
  is "a name of tags alone: nothing is set" 'status 0#install --shortname=Acme www-data 0 0#cfg www-data 0 0#' "$(ran only-tags)"
  is "nothing in the log when it worked, or when there was no name" 0 "$(cat "$WORK"/step-{typed,one,none,tags,only-tags} | grep -c "admin's name")"
  is "it fails: the install goes on, and one line says so and where to change it" "status 0|1|1" \
    "$(head -n 1 "$WORK/step-db-fails")|$(grep -cxF "$warning" "$WORK/step-db-fails")|$(grep -c '^cfg ' "$WORK/step-db-fails")"
  is "that line, and the log, don't hold the name" 0 "$(grep '^log: ' "$WORK/step-db-fails" | grep -c Lovelace)"
  is "install.php fails: the install stops there, and no name is set" "status 7#install --shortname=Acme www-data 0 0#" "$(ran install-fails)"
}

# --- sites ----------------------------------------------------------------------------------------------------------
# app SITE IMAGE URL SHORT FULL: the site's Moodle on its volumes, made again as a cluster does.
app() {
  local s="$PREFIX-$1"
  docker rm -f "$s-app" > /dev/null 2>&1
  run -d --name "$s-app" --network "container:$s-db" -e DB_HOST=127.0.0.1 -e DB_NAME=moodle -e DB_USER=moodle \
    -e DB_PASSWORD=Sample-Db-1 -e MOODLE_URL="$3" -e MOODLE_SITE_NAME="Sample School" -e MOODLE_EMAIL=admin@example.invalid \
    -e MOODLE_USERNAME=admin -e MOODLE_PASSWORD=Sample-Admin-1 -e MOODLE_SHORTNAME="$4" -e MOODLE_FULLNAME="$5" \
    -v "$s-html:/var/www/html" -v "$s-data:/var/moodledata" "$2" > /dev/null
}
# keep_log SITE: its log, for a look when a check failed.
keep_log() { docker_log_whole "$PREFIX-$1-app" || :; printf '%s\n' "$DOCKER_LOG" > "$WORK/log-$1"; }
# started SITE STARTS: waits for the end of the container's start number STARTS (its DONE! line); prints done, or how
# it ended.
started() {
  local end=$((SECONDS + 900)) s="$PREFIX-$1-app"
  while (( SECONDS < end )); do
    # docker logs: read again until the line is there
    [ "$(docker logs "$s" 2>&1 | grep -cxF 'DONE!')" -ge "$2" ] && { docker_log_caught_up "$s" "" 60 > /dev/null 2>&1; echo "done"; return; }
    [ "$(docker inspect -f '{{.State.Running}}' "$s" 2> /dev/null)" = true ] || { echo "ended"; return; }
    sleep 2
  done
  echo timeout
}
# stored SITE: the site's full and short name, then the admin's first and last, from the database.
stored() {
  docker exec -e MYSQL_PWD=Sample-Db-1 "$PREFIX-$1-db" mysql -h127.0.0.1 -umoodle --default-character-set=utf8mb4 -NBr moodle -e "
    SELECT CONCAT_WS('|', c.fullname, c.shortname, u.firstname, u.lastname) FROM mdl_course c, mdl_user u WHERE c.format = 'site' AND u.username = 'admin'" 2>&1
}
# profile SITE URL: the name on the admin's own profile page, signed in with the site's password.
profile() {
  # shellcheck disable=SC2016  # for the container's shell
  docker exec "$PREFIX-$1-app" bash -c '
    c=(curl -s -L --retry 30 --retry-connrefused --retry-delay 1 --max-redirs 5 -b /tmp/jar -c /tmp/jar)
    token="$("${c[@]}" "$1/login/index.php" | sed -nE "s/.*name=\"logintoken\" value=\"([^\"]+)\".*/\1/p" | head -n 1)"
    "${c[@]}" -o /dev/null --data-urlencode "logintoken=$token" -d username=admin -d password=Sample-Admin-1 "$1/login/index.php"
    "${c[@]}" "$1/user/profile.php" | tr "\n" " " | grep -oE "<h1[^>]*>[^<]*</h1>" | head -n 1 | sed -E "s/<[^>]*>//g"
    rm -f /tmp/jar' _ "$2" 2>&1 | python3 -c 'import html, sys; print(html.unescape(sys.stdin.read()).strip())'
}
site() {
  local s="$PREFIX-$1" image="$APP_IMAGE" url=http://localhost short="" full="" want
  case "$1" in
    typed) short="Acme \"&\" Co's 🎓"; full="عائشة \$HOME O'Brien" ;;
    long) short="$(times é 300)"; full="$(times é 120) $(times ø 130)" ;;
    old) image="$OLD_IMAGE"; short=Acme; full="Ada Lovelace" ;;
  esac
  run -d --name "$s-db" --network none -e MYSQL_DATABASE=moodle -e MYSQL_USER=moodle -e MYSQL_PASSWORD=Sample-Db-1 \
    -e MYSQL_ROOT_PASSWORD=Sample-Root-1 -v "$s-sql:/var/lib/mysql" "$DB_IMAGE" > /dev/null
  app "$1" "$image" "$url" "$short" "$full"
  is "$1: installed" "done" "$(started "$1" 1)"
  case "$1" in
    typed)
      want="Sample School|$short|عائشة \$HOME|O'Brien"
      is "$1: the site and its admin have the names typed at the launch" "$want" "$(stored "$1")"
      is "$1: so does the admin's profile page" "$full" "$(profile "$1" "$url")"
      app "$1" "$APP_IMAGE" http://127.0.0.1 "Other" "Somebody Else"
      is "$1: starts again with other names in its settings, at another address" "done" "$(started "$1" 1)"
      is "$1: every name stays" "$want" "$(stored "$1")" ;;
    long)
      is "$1: the install goes on, with as much of each as Moodle holds" "Sample School|$(times é 255)|$(times é 100)|$(times ø 100)" "$(stored "$1")" ;;
    none)
      is "$1: the site's name for a short name, and Moodle's own name for the admin" "Sample School|Sample School|Admin|User" "$(stored "$1")" ;;
    old)
      want="Sample School|Sample School|Admin|User"
      is "$1: the older image takes no notice of either" "$want" "$(stored "$1")"
      app "$1" "$APP_IMAGE" "$url" "$short" "$full"
      is "$1: starts on the image under test" "done" "$(started "$1" 1)"
      is "$1: every name stays" "$want" "$(stored "$1")" ;;
  esac
  keep_log "$1"
}

# run_case NAME COMMAND...: a case, and its last line, which only a case that got to its end has.
run_case() { local case_began=$SECONDS; "${@:2}"; echo "  ($1 took $((SECONDS - case_began)) s)"; }
for c in "${CASES[@]}"; do
  if [ "$c" = sites ]; then for s in "${SITES[@]}"; do run_case "sites-$s" site "$s" > "$WORK/out-sites-$s" 2>&1 & done
  else run_case "$c" "$c" > "$WORK/out-$c" 2>&1 & fi
done
wait
FAILED=0
for f in "$WORK"/out-*; do
  # A case that dies (an unset variable) says no FAIL, and the checks it didn't get to are missing.
  tail -n 1 "$f" | grep -qF "  (${f##*/out-} took " || echo "  FAIL ${f##*/out-} died before its end" >> "$f"
  echo "${f##*/out-}"; cat "$f"
  if grep -q 'FAIL' "$f" || ! grep -q 'PASS' "$f"; then
    FAILED=1
    [ ! -f "$WORK/log-${f##*-}" ] || { echo "  the last lines of its log:"; tail -n 15 "$WORK/log-${f##*-}" | sed 's/^/    /'; }
  fi
done
if [ "$FAILED" = 0 ]; then echo "Moodle name tests passed."; else echo "Moodle name tests FAILED."; fi
exit "$FAILED"
