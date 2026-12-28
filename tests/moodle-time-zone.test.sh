#!/bin/bash
# ============================================================================
# A new Moodle has the time zone typed at the launch, and no other start touches it (D504-55)
# ============================================================================
# Everyone whose profile has no zone of its own sees Moodle's server time zone. Left alone, a new site in this image has
# Europe/London: Moodle's setting starts with PHP's zone, and takes that one where PHP has UTC (its admin/classes/
# setting/setting/servertimezone.php). From release 5.0.4 both listings ask for it (MOODLE_TIMEZONE, "Moodle
# Timezone"), and the first install sets it with Moodle's own admin/cli/cfg.php (installer/install.sh, time-zone.php).
#
# Cases (default: all):
#   listing   without Docker: Moodle's listing and the Education Kit's have the field, right after the username, and
#             the form fills it with the browser's zone; the two docker-compose.yml files have UTC.
#   image     the image as it was built, before any case puts a file of this checkout in it: www-data can read the
#             three PHP files it runs, and clouve-ops the persona, whatever modes the build folder had (D504-88).
#   names     this checkout's time-zone.php in the image: every name on PHP's list, and every city alone, gives that
#             name; an old name gives today's, and it is on the list, for each one that a browser can send; letter case
#             and spaces don't matter; nothing typed gives UTC in silence; anything else gives UTC with one line on
#             stderr, whatever was typed.
#   step      this checkout's install.sh in the image, with stand-ins for Moodle's install.php and cfg.php: cfg.php runs
#             after install.php, as www-data, with none of the start's passwords; when it fails, the install goes on
#             and the log says so; when install.php fails, it doesn't run.
#   sites     five real sites, side by side: new ones with Asia/Calcutta and Europe/London, one with a name that isn't a
#             time zone, one without the variable, and a site that the older image installed. The first shows
#             Asia/Kolkata under Site administration, General, Location settings, and 5 PM there is 5 PM in India; the
#             second London, summer time included; the next two show UTC, and only the wrong name has a warning in the
#             log. The older site's admin chooses Asia/Riyadh; then the image under test starts on its volumes at
#             another address, as an Upgrade and a clone do, with Asia/Calcutta in the variable, and starts again, as a
#             resume does: Asia/Riyadh stays. So does Moodle's own Europe/London on a site whose admin never chose.
#
# Usage: bash tests/moodle-time-zone.test.sh [--image moodle=<ref>] [--image moodle-mysql=<ref>]
#        [--image moodle-old=<ref>] [listing|image|names|step|sites]...
# The images default to r0.clv.zone/e2eorg/moodle:latest and moodle-mysql:latest (./build.sh moodle first), and
# moodle-old, an image from before 5.0.4, to moodle:2026.12.09. Containers and volumes are named
# ${MOODLE_ZONE_TEST_PREFIX:-mtz}-<pid>-<site>. It makes no Docker network: each Moodle runs in its database's network,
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
    listing | image | names | step | sites) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^needs python3/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#CASES[@]} -gt 0 ] || CASES=(listing image names step sites)
wants() { [[ " ${CASES[*]} " == *" $1 "* ]]; }
IMAGES=()
if wants image || wants names || wants step || wants sites; then IMAGES+=("$APP_IMAGE"); fi
if wants sites; then IMAGES+=("$DB_IMAGE" "$OLD_IMAGE"); fi
for image in "${IMAGES[@]}"; do
  docker image inspect "$image" > /dev/null 2>&1 || { echo "No image $image on this machine, or no Docker." >&2; exit 2; }
done

PREFIX="${MOODLE_ZONE_TEST_PREFIX:-mtz}-$$"
WORK="$(mktemp -d)" || exit 2
SITES=(india london wrong none old)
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

# --- listing --------------------------------------------------------------------------------------------------------
listing() {
  python3 - "$REPO" <<'PY'
import sys, yaml
repo = sys.argv[1]
ok = lambda name, good, more="": print(f"  \033[3{'2mPASS' if good else '1mFAIL'}\033[0m {name}{'' if good else f': {more}'}")
for place in ("apps/moodle", "bundles/education-kit"):
    moodle = yaml.safe_load(open(f"{repo}/{place}/clv-docker-compose.yml"))["services"]["moodle"]
    env, types = moodle["environment"], moodle["x-clouve-environment-types"]
    names = list(env)
    ok(f"{place}: the launch form asks for Moodle's time zone", types.get("MOODLE_TIMEZONE") == "userConfigurable", types.get("MOODLE_TIMEZONE"))
    ok(f"{place}: meso fills it with the browser's zone", env.get("MOODLE_TIMEZONE") == "{browser.timeZone}", env.get("MOODLE_TIMEZONE"))
    after = lambda keys: "MOODLE_TIMEZONE" in keys and keys[keys.index("MOODLE_TIMEZONE") - 1]
    ok(f"{place}: it comes right after the username", after(names) == after(list(types)) == "MOODLE_USERNAME", (after(names), after(list(types))))
    local = yaml.safe_load(open(f"{repo}/{place}/docker-compose.yml"))["services"]["moodle"]["environment"]
    ok(f"{place}: docker-compose.yml has UTC", local.get("MOODLE_TIMEZONE") == "UTC", local.get("MOODLE_TIMEZONE"))
PY
}

# --- image ----------------------------------------------------------------------------------------------------------
image() {
  local file said
  # shellcheck disable=SC2016  # for the container's shell
  while IFS='|' read -r file said; do is "$file" yes "$said"; done < <(run --rm --network none --user 0 --entrypoint sh "$APP_IMAGE" -c '
    can() { setpriv --reuid "$1" --regid "$1" --clear-groups head -c 1 "$2" > /dev/null 2>&1 && said=yes || said="no: mode $(stat -c %a "$2" 2>&1)"; echo "$1 can read $2|$said"; }
    for f in added-plugins finish-install gibbon-integration-password; do can www-data "/clouve/moodle/installer/$f.php"; done
    can clouve-ops /clouve/context/moodle/CONTEXT.md.tpl' | tee "$WORK/image")
  is "all four were asked" 4 "$(grep -c "can read" "$WORK/image")"
}

# --- names ----------------------------------------------------------------------------------------------------------
names() {
  # shellcheck disable=SC2016  # PHP and sh for the container
  run --rm -i --network none -v "$INSTALLER:/i:ro" --entrypoint bash "$APP_IMAGE" -c '
    php -n -r '\''
      $of = function ($typed) { putenv("MOODLE_TIMEZONE=$typed"); ob_start(); include "/i/time-zone.php"; return ob_get_clean(); };
      $bad = [];
      foreach (DateTimeZone::listIdentifiers() as $zone) {
          $parts = explode("/", $zone);
          foreach ([$zone, strtoupper($zone), end($parts), str_replace("_", " ", strtolower(end($parts)))] as $typed) {
              if (@$of($typed) !== "$zone\n") { $bad[] = $typed; }
          }
      }
      echo "all|", count(DateTimeZone::listIdentifiers()) > 400 ? "" : "few names ", implode(" ", $bad), "\n";
      // Every old name: a name on the list with the same clock today and in half a year. Etc/GMT+5 and its like have
      // no place on the list. PHP itself reads CET, EET, MET and WET as a fixed offset: no clock to compare. EST and
      // MST are the clock of New York and Denver, not the fixed offset they name (below).
      $bad = []; $old = 0; $list = DateTimeZone::listIdentifiers();
      foreach (array_diff(DateTimeZone::listIdentifiers(DateTimeZone::ALL_WITH_BC), $list) as $zone) {
          if (preg_match("~^Etc/GMT[+-][1-9]|^Factory$|^[CEMW]ET$|^[EM]ST$~", $zone)) { continue; }
          $old++; $to = trim((string) @$of($zone));
          $clock = fn ($z, $at) => (new DateTimeZone($z))->getOffset(new DateTime($at));
          if (!in_array($to, $list, true) || $clock($to, "2027-01-01") !== $clock($zone, "2027-01-01") ||
              $clock($to, "2027-07-01") !== $clock($zone, "2027-07-01")) { $bad[] = "$zone>$to"; }
      }
      echo "old|", $old > 140 ? "" : "few names ", implode(" ", $bad), "\n";
    '\'' 2>&1
    one() { out="$(php -n /i/time-zone.php 2>/tmp/err < /dev/null)"; echo "$1|$?|$out|$(cat /tmp/err)"; }
    one unset
    while IFS= read -r typed; do MOODLE_TIMEZONE="$typed" one "$typed"; done
    MOODLE_TIMEZONE="$(printf "Lon\ndon \"x\" \377")" one lines
  ' > "$WORK/names" 2>&1 <<'TYPED'

   
  europe/LONDON  
New York
Asia/Calcutta
Europe/Kiev
America/Buenos_Aires
asia/saigon
Etc/UTC
GMT
EST
mst
EST5EDT
Londn
GMT+3
Etc/GMT+5
undefined
{browser.timeZone}
/
Europe/
TYPED
  local w
  warned() { printf '⚠ Warning: MOODLE_TIMEZONE %s isn'"'"'t a time zone that Moodle lists, so a new site gets UTC. An administrator changes it in Moodle, under Site administration, General, Location settings' "$1"; }
  is "every name on PHP's list, in any letter case, and every city alone gives that name" "all|" "$(grep '^all|' "$WORK/names")"
  is "every old name gives one on the list with the same clock" "old|" "$(grep '^old|' "$WORK/names")"
  for w in Asia/Calcutta=Asia/Kolkata Europe/Kiev=Europe/Kyiv America/Buenos_Aires=America/Argentina/Buenos_Aires \
    asia/saigon=Asia/Ho_Chi_Minh Etc/UTC=UTC GMT=UTC EST=America/New_York mst=America/Denver EST5EDT=America/New_York; do
    is "${w%=*} is ${w#*=}, with nothing in the log" "${w%=*}|0|${w#*=}|" "$(grep "^${w%=*}|" "$WORK/names")"
  done
  is "without the variable: UTC, and nothing in the log" "unset|0|UTC|" "$(grep '^unset|' "$WORK/names")"
  is "nothing typed, or only spaces: the same" "|0|UTC| |0|UTC|" "$(grep '^ *|' "$WORK/names" | tr -s ' ' | sed 's/^ //' | tr '\n' ' ' | sed 's/ $//')"
  is "letter case and spaces around it don't matter" "  europe/LONDON  |0|Europe/London|" "$(grep 'LONDON' "$WORK/names")"
  is "a city with a space" "New York|0|America/New_York|" "$(grep '^New York|' "$WORK/names")"
  for w in Londn GMT+3 Etc/GMT+5 undefined '{browser.timeZone}' / Europe/; do
    is "$w: UTC, with one line that says so" "$w|0|UTC|$(warned "\"$w\"")" "$(awk -F '|' -v w="$w" '$1 == w' "$WORK/names")"
  done
  is "a line break, quotes and a broken byte stay on that one line" "lines|0|UTC|$(warned '"Lon\ndon \"x\" \ufffd"')" "$(sed -n '/^lines|/,$p' "$WORK/names")"
}

# --- step -----------------------------------------------------------------------------------------------------------
# install_with NAME TYPED INSTALL_EXIT CFG_EXIT: install.sh in a container of its own (its reap ends every process of
# www-data's there); prints what the two stand-ins wrote, install.sh's status and its log.
install_with() {
  # shellcheck disable=SC2016  # for the container's shell
  printf '%s\n%s\n' Sample-Admin-1 Sample-Db-1 | run --rm -i --network none -v "$INSTALLER:/i:ro" --entrypoint bash \
    -e MOODLE_TIMEZONE="$2" -e CLOUVE_OPS_PASSWORD=Sample-Ops-1 -e DB_HOST=db -e DB_NAME=moodle -e DB_USER=moodle \
    -e MOODLE_INSTALL_PATH=/site -e MOODLEDATA_PATH=/data -e MOODLE_PACKAGE_INSTALLER=/pkg "$APP_IMAGE" -c '
      mkdir -p /pkg /site/admin/cli /data
      printf "#!/bin/sh\nexit 0\n" > /pkg/upgrade.sh; chmod 755 /pkg/upgrade.sh
      cp /i/time-zone.php /pkg/ 2> /dev/null
      for f in install:'"$3"' cfg:'"$4"'; do
        cat > "/site/admin/cli/${f%%:*}.php" <<PHP
<?php
\$secrets = preg_grep("/Sample-(Admin|Db|Ops)-1/", getenv());
\$options = "${f%%:*}" === "cfg" ? " " . implode(" ", array_slice(\$argv, 1)) : "";
file_put_contents("/tmp/ran", "${f%%:*} " . posix_getpwuid(posix_geteuid())["name"] . " " . count(\$secrets) . "\$options\n", FILE_APPEND);
exit(${f#*:});
PHP
      done
      bash /i/install.sh > /tmp/log 2>&1; echo "status $?"; cat /tmp/ran; sed "s/^/log: /" /tmp/log
    ' > "$WORK/step-$1" 2>&1
}
step() {
  install_with london " london " 0 0 &
  install_with wrong Londn 0 0 &
  install_with cfg-fails Europe/London 0 1 &
  install_with install-fails Europe/London 7 0 &
  wait
  is "cfg.php sets the zone after install.php, as www-data, with none of the start's passwords" \
    "status 0|install www-data 0|cfg www-data 0 --name=timezone --set=Europe/London|" "$(grep -v '^log: ' "$WORK/step-london" | tr '\n' '|')"
  is "the log has the site's time zone" 1 "$(grep -cxF "log: Moodle's time zone is Europe/London" "$WORK/step-london")"
  is "a wrong name: cfg.php sets UTC, with a warning, then the site's time zone, in the log" \
    "cfg www-data 0 --name=timezone --set=UTC|1|1" "$(grep '^cfg' "$WORK/step-wrong")|$(grep -cF 'log: ⚠ Warning: MOODLE_TIMEZONE "Londn" isn'"'"'t a time zone' "$WORK/step-wrong")|$(grep -cxF "log: Moodle's time zone is UTC" "$WORK/step-wrong")"
  is "cfg.php fails: the install goes on, and one line says the zone wasn't set and where to set it" "status 0|1|0" \
    "$(head -n 1 "$WORK/step-cfg-fails")|$(grep -cxF "log: ⚠ Warning: Moodle's time zone couldn't be set to Europe/London, so it is Moodle's own default. An administrator changes it in Moodle, under Site administration, General, Location settings" "$WORK/step-cfg-fails")|$(grep -c "time zone is" "$WORK/step-cfg-fails")"
  is "install.php fails: the install stops there, and cfg.php doesn't run" "status 7|install www-data 0|" \
    "$(grep -v '^log: ' "$WORK/step-install-fails" | tr '\n' '|')"
}

# --- sites ----------------------------------------------------------------------------------------------------------
# app SITE IMAGE URL [docker run option]...: the site's Moodle on its volumes, made again as a cluster does.
app() {
  local s="$PREFIX-$1" image="$2" url="$3"; shift 3
  docker rm -f "$s-app" > /dev/null 2>&1
  run -d --name "$s-app" --network "container:$s-db" -e DB_HOST=127.0.0.1 -e DB_NAME=moodle -e DB_USER=moodle \
    -e DB_PASSWORD=Sample-Db-1 -e MOODLE_URL="$url" -e MOODLE_SITE_NAME="Sample School" -e MOODLE_EMAIL=admin@example.invalid \
    -e MOODLE_USERNAME=admin -e MOODLE_PASSWORD=Sample-Admin-1 "$@" \
    -v "$s-html:/var/www/html" -v "$s-data:/var/moodledata" "$image" > /dev/null
}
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
# zone_page SITE URL: the zone that Location settings shows as chosen to the admin, signed in with the site's password.
zone_page() {
  # shellcheck disable=SC2016  # for the container's shell
  docker exec "$PREFIX-$1-app" bash -c '
    c=(curl -s -L --retry 30 --retry-connrefused --retry-delay 1 --max-redirs 5 -b /tmp/jar -c /tmp/jar)
    token="$("${c[@]}" "$1/login/index.php" | sed -nE "s/.*name=\"logintoken\" value=\"([^\"]+)\".*/\1/p" | head -n 1)"
    "${c[@]}" -o /dev/null --data-urlencode "logintoken=$token" -d username=admin -d password=Sample-Admin-1 "$1/login/index.php"
    "${c[@]}" "$1/admin/settings.php?section=locationsettings" | tr "\n" " " |
      sed -nE "s/.*<select[^>]*name=\"s__timezone\"(.*)/\1/p" | sed "s/<\/select>.*//" | grep -oE "<option value=\"[^\"]*\" selected" | cut -d\" -f2
    rm -f /tmp/jar' _ "$2" 2>&1
}
# five_pm SITE: the UTC hour of 5 PM on 1 July 2026 as somebody types it whose profile has no zone of its own.
five_pm() {
  docker exec -u www-data "$PREFIX-$1-app" php -r 'define("CLI_SCRIPT", true); require "/var/www/html/config.php";
    echo gmdate("H:i", make_timestamp(2026, 7, 1, 17, 0));' 2>&1
}
# in_log SITE OPTIONS TEXT: how many lines of SITE's log hold TEXT (grep OPTIONS), once the log is whole; "unread" when it
# can't be read whole, so that a line that is missing from it isn't taken for one that wasn't printed.
in_log() {
  docker_log_whole "$PREFIX-$1-app" || { echo unread; return; }
  grep "$2" -- "$3" <<< "$DOCKER_LOG" || :
}
# keep_log SITE: its log, for a look when a check failed.
keep_log() { docker_log_whole "$PREFIX-$1-app" || :; printf '%s\n' "$DOCKER_LOG" > "$WORK/log-$1"; }
zone_lines() { in_log "$1" -c 'time zone'; }
site() {
  local s="$PREFIX-$1" image="$APP_IMAGE" options=() url=http://localhost
  case "$1" in
    india) options=(-e MOODLE_TIMEZONE=Asia/Calcutta) ;;
    london) options=(-e MOODLE_TIMEZONE=Europe/London) ;;
    wrong) options=(-e MOODLE_TIMEZONE=Londn) ;;
    old) image="$OLD_IMAGE"; options=(-e MOODLE_TIMEZONE=Asia/Calcutta) ;;
  esac
  run -d --name "$s-db" --network none -e MYSQL_DATABASE=moodle -e MYSQL_USER=moodle -e MYSQL_PASSWORD=Sample-Db-1 \
    -e MYSQL_ROOT_PASSWORD=Sample-Root-1 -v "$s-sql:/var/lib/mysql" "$DB_IMAGE" > /dev/null
  app "$1" "$image" "$url" "${options[@]}"
  is "$1: installed" "done" "$(started "$1" 1)"
  case "$1" in
    india)
      is "$1: Location settings shows Asia/Kolkata" Asia/Kolkata "$(zone_page "$1" "$url")"
      is "$1: 5 PM is 5 PM in India (11:30 UTC)" 11:30 "$(five_pm "$1")"
      is "$1: the log names it, with no warning" "1 1" "$(in_log "$1" -cxF "Moodle's time zone is Asia/Kolkata") $(zone_lines "$1")" ;;
    london)
      is "$1: Location settings shows Europe/London" Europe/London "$(zone_page "$1" "$url")"
      is "$1: 5 PM in July is 5 PM in London (16:00 UTC)" 16:00 "$(five_pm "$1")"
      is "$1: the log names it, with no warning" "1 1" "$(in_log "$1" -cxF "Moodle's time zone is Europe/London") $(zone_lines "$1")" ;;
    wrong)
      is "$1: Location settings shows UTC" UTC "$(zone_page "$1" "$url")"
      is "$1: one line in the log says the name wasn't taken" 1 "$(in_log "$1" -cF 'MOODLE_TIMEZONE "Londn" isn'"'"'t a time zone that Moodle lists, so a new site gets UTC')" ;;
    none)
      is "$1: Location settings shows UTC" UTC "$(zone_page "$1" "$url")"
      is "$1: no warning in the log" 0 "$(in_log "$1" -c 'MOODLE_TIMEZONE')" ;;
    old)
      is "$1: the older image takes no notice of the variable, and Moodle's own is Europe/London" Europe/London "$(zone_page "$1" "$url")"
      docker exec -u www-data "$s-app" php /var/www/html/admin/cli/cfg.php --name=timezone --set=Asia/Riyadh
      url=http://127.0.0.1
      app "$1" "$APP_IMAGE" "$url" "${options[@]}"
      is "$1: starts on the image under test, at another address" "done" "$(started "$1" 1)"
      is "$1: the admin's Asia/Riyadh stays" "Asia/Riyadh 14:00" "$(zone_page "$1" "$url") $(five_pm "$1")"
      is "$1: the log says nothing of a time zone" 0 "$(zone_lines "$1")"
      docker exec -u www-data "$s-app" php /var/www/html/admin/cli/cfg.php --name=timezone --set=Europe/London
      docker restart -t 30 "$s-app" > /dev/null
      is "$1: starts again" "done" "$(started "$1" 2)"
      is "$1: Europe/London stays too, as on a site whose admin never chose" "Europe/London 0" "$(zone_page "$1" "$url") $(zone_lines "$1")" ;;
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
if [ "$FAILED" = 0 ]; then echo "Moodle time zone tests passed."; else echo "Moodle time zone tests FAILED."; fi
exit "$FAILED"
