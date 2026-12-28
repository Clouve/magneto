#!/bin/bash
# ============================================================================
# Gibbon's scheduled tasks: when they start, once, and which wait (release 5.0.4, D504-33, D504-45, D504-47)
# ============================================================================
# Twelve of Gibbon's fifteen tasks never ran: they look for Gibbon in the folder they are started from, and the runner
# started them from another and recorded each failure as a run. The parents' summaries went out at the hour at which the
# container had first started, and again after every new container. A copy of a site wrote to the same people.
#
# runner  gibbon-cron.sh (this checkout's) in the image, as root with no network, with a stand-in for gibbon-tasks.php
#         that gives the time and the counts, and stand-in tasks that find Gibbon by getcwd(), as Gibbon's do. Each
#         rule at the head of gibbon-cron.sh, on a new site, an existing one, a restored one and a copy.
# site    a real Gibbon and its database, installed by the image on a network with no way out, its mail kept in files:
#         every task on the list completes and none fails; then a small school with old records: what "waiting" says is
#         what the task then does, the letters' starting line writes to nobody, and the repairs of Gibbon's own
#         files (gibbon-repairs.sh) reach a site's volume only over Gibbon's own files. Its settings still have a
#         GIBBON_CRON_INTERVAL that never comes, and real cron starts the runner all the same (D504-74).
#
# Usage: bash tests/gibbon-tasks.test.sh [--image gibbon=REF] [--image gibbon-mysql=REF] [runner|site]...
#   Exit: 0 all passed, 1 a check failed, 2 it can't run. Containers and volumes are gibbon-tasks-<pid>-*.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# docker_log_whole: a log read once Docker has copied everything the container printed so far
# shellcheck source=lib/docker-log-wait.sh
. "$REPO/tests/lib/docker-log-wait.sh"
INST="$REPO/apps/gibbon/image/installer"
APP_IMAGE=r0.clv.zone/e2eorg/gibbon:latest DB_IMAGE=r0.clv.zone/e2eorg/gibbon-mysql:latest PARTS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image) case "${2:-}" in gibbon=?*) APP_IMAGE="${2#*=}" ;; gibbon-mysql=?*) DB_IMAGE="${2#*=}" ;; *) echo "bad --image" >&2; exit 2 ;; esac; shift 2 ;;
    runner | site) PARTS+=("$1"); shift ;;
    *) sed -n '/^# Usage:/,/^#   Exit/s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
done
[ ${#PARTS[@]} -gt 0 ] || PARTS=(runner site)
for i in "$APP_IMAGE" "$DB_IMAGE"; do docker image inspect "$i" > /dev/null 2>&1 || { echo "$i isn't on this machine (./build.sh gibbon, or --image)" >&2; exit 2; }; done
P="${GIBBON_TASKS_TEST_PREFIX:-gibbon-tasks}-$$" FAILED=0 TMP="$(mktemp -d)" || exit 2
cleanup() { docker rm -f "$P"-run{0,1,2} "$P-app" "$P-db" > /dev/null 2>&1; docker volume rm -f "$P-html" "$P-data" > /dev/null 2>&1; docker network rm "$P-net" > /dev/null 2>&1; rm -rf -- "$TMP"; }
trap cleanup EXIT
wanted() { local w; for w in "${PARTS[@]}"; do [ "$w" = "$1" ] && return 0; done; return 1; }
cpus() { [ -z "${HOG_CPUSET:-}" ] || printf -- '--cpuset-cpus=%s' "$HOG_CPUSET"; }

if wanted runner; then
  # shellcheck disable=SC2046  # one option or none
  for n in 0 1 2; do docker run -d --name "$P-run$n" $(cpus) --network none --pull=never --entrypoint sleep --tmpfs /var/www/html:size=8m,mode=755 -v "$INST:/new:ro" "$APP_IMAGE" 3600 > /dev/null || exit 2; done
  cat > "$TMP/runner.sh" <<'IN'
set -u
bad=0 seen=0
# section NAME: true in one of the three containers, so that the sections run side by side.
section() { seen=$((seen + 1)); [ $((seen % 3)) -eq "$THIRD" ] && echo "$1"; }
ok() { printf '  PASS %s\n' "$1"; }
no() { bad=1; printf '  FAIL %s\n' "$1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) no "$1" "...$2..." "$3" ;; esac; }
C=/clouve/gibbon/installer S=/var/www/html/.clouve-state L=/var/log/gibbon-cron.log cron=/clouve/gibbon/installer/gibbon-cron.sh
# What people other than root read, as the image has it: its modes mustn't come from the folder it was built in (release
# 5.0.4: one built under a strict umask ran no task at all). First, because the lines after this put files in its place.
if [ "$THIRD" = 0 ]; then
  echo "The image's own files"
  reads() { setpriv --reuid "$1" --regid "$1" --clear-groups head -c 1 "$2" > /dev/null 2>&1 && echo "$1 reads it" || echo "$1 can't: mode $(stat -c %a "$2" 2>&1)"; }
  is "gibbon-tasks.php: the site's user can read it" "www-data reads it" "$(reads www-data "$C/gibbon-tasks.php")"
  is "the AI Assistant's text on Gibbon: clouve-ops can read it" "clouve-ops reads it" "$(reads clouve-ops /clouve/context/gibbon/CONTEXT.md.tpl)"
fi
cp /new/*.sh /new/time-zone.php "$C/"; chmod 755 "$C"/*.sh; rm -f "$C/gibbon-tasks.php"
all="userAdmin_statusCheckAndFix userAdmin_removeStaleNotifications behaviour_lettersNegative behaviour_lettersPositive library_overdueNotification finance_studentPettyCashNotification finance_staffPettyCashNotification staff_FirstAidExpiryNotification attendance_dailyIncompleteEmail attendance_dailyIncompleteEmail_byClass behaviour_dailySummaryEmail schoolAdmin_parentDailyEmailSummary schoolAdmin_tutorDailyEmailSummary attendance_weeklySummaryEmail schoolAdmin_parentWeeklyEmailSummary"
# The stand-in for gibbon-tasks.php: the clock and the counts are files; with /t/down it is Gibbon with no database.
cat > "$C/gibbon-tasks.php" <<'PHP'
<?php
if (file_exists('/t/down')) { echo '<!DOCTYPE html><html></html>'; exit(0); }
require getcwd().'/../gibbon.php';
$a = array_slice($argv, 1);
function of($f, $else) { return is_file("/t/$f") ? trim(file_get_contents("/t/$f")) : $else; }
if ($a[0] == 'clock') { echo "a warning\nanswer ".of('clock', '').' '.of('last', '5').' '.of('off', '2').' '.of('zone', 'Europe/London')."\n"; exit; }
if ($a[0] == 'switched-off') { if (!file_exists('/t/no-switches')) echo 'answer '.of('switched', 'none')."\n"; exit; }
if ($a[0] == 'mail') { echo 'answer '.of('mail', 'off')."\n"; exit; }
if ($a[0] == 'count') { $f = "/t/count-$a[1]"; if (is_file($f)) echo 'answer '.trim(file_get_contents($f))."\n"; exit; }
if ($a[0] == 'starting-line') { file_put_contents('/t/ran', "line:$a[1]:$a[2]\n", FILE_APPEND); if (!file_exists('/t/no-line')) echo "answer kept\n"; exit; }
PHP
mkdir -p /t /var/www/html/cli; chmod 777 /t; echo '<?php' > /var/www/html/gibbon.php; echo '<?php // installed' > /var/www/html/config.php
for t in $all system_backgroundProcessor; do cat > "/var/www/html/cli/$t.php" <<'PHP'
<?php
require getcwd().'/../gibbon.php';
$t = basename(__FILE__, '.php');
file_put_contents('/t/ran', "$t\n", FILE_APPEND);
file_put_contents('/t/env', get_current_user().' '.posix_getpwuid(posix_geteuid())['name'].' '.(getenv('CLOUVE_OPS_PASSWORD') ?: 'none')."\n");
if (is_file("/t/until-$t")) rename("/t/until-$t", '/t/clock');
for ($i = 0; $i < 600 && file_exists("/t/hold-$t"); ++$i) usleep(100000);
if (file_exists("/t/page-$t")) { echo '<!DOCTYPE html><html></html>'; exit(0); }
if (file_exists("/t/fail-$t")) { echo 'no end of line'; exit(3); }
echo "Sent 1 notifications\n";
PHP
done
chown -R www-data:www-data /var/www/html
short() { sed 's/userAdmin_//; s/behaviour_//; s/finance_//; s/schoolAdmin_//; s/attendance_//; s/Notification$//; s/EmailSummary$//; s/Email$//'; }
site() { rm -rf "$S" /t/* /run/gibbon-cron.* "${L:?}" /var/log/gibbon-cron.state; mkdir -m 700 "$S"; dns .; }   # a site as the install gate leaves it
dns() { printf 'search %s\nnameserver 10.96.0.10\noptions ndots:5\n' "$1" > /etc/resolv.conf; }
start() { rm -f /run/gibbon-cron.*; }                       # what a container's start does before cron
tick() { echo "$1" > /t/clock; rm -f /t/ran; CLOUVE_OPS_PASSWORD=ops-pw bash "$cron" > /t/out 2>&1; ran="$(short 2> /dev/null < <(cat /t/ran 2> /dev/null) | paste -sd' ')"; }
to() { local h; for h in 01 07 10 16; do [[ ! "$h:00" < "$2" ]] || tick "$1 $h:00"; done; tick "$1 $2"; }   # the day's hours before it, then the tick itself
yes_to() { local t; for t in "$@"; do cmd "2026-12-22 12:00" on "$t"; done; }   # the school's yes, the day before
upkeep="userAdmin_statusCheckAndFix userAdmin_removeStaleNotifications"
cmd() { echo "$1" > /t/clock; shift; out="$(bash "$cron" "$@" 2>&1)"; rc=$?; }
logged() { grep -cF -- "$1" "$L"; }
wed=2026-12-23 thu=2026-12-24 fri=2026-12-25 mon=2026-12-28

if section "A new site"; then
site; tick "$wed 09:00"
is "its first tick runs nothing" "" "$ran"
tick "$wed 16:00"; is "nobody is written to on its first day" "" "$ran"
tick "$thu 06:59"; is "nothing runs before 7 AM: nothing deletes or changes accounts without a yes" "" "$ran"
tick "$thu 07:00"; is "7 AM: the letters, each after its starting line for that day, and first aid; the three with no switch wait" "line:Negative:$thu lettersNegative line:Positive:$thu lettersPositive staff_FirstAidExpiry" "$ran"
is "... from Gibbon's cli folder, as www-data, with no password" "www-data none" "$(cut -d' ' -f2- /t/env)"
is "... logged as completed, none as failed" "3 0" "$(logged 'Gibbon Cron Completed: ') $(logged Failed)"
tick "$thu 07:01"; is "the next tick runs nothing" "" "$ran"
tick "$thu 10:00"; is "10 AM: missing attendance" "dailyIncomplete dailyIncompleteEmail_byClass" "$ran"
tick "$thu 16:00"; is "4 PM: the summaries of the day; the tutors' waits" "dailySummary parentDaily" "$ran"
to $fri 16:00; is "Friday, 4 PM: its first week counts as run" "dailySummary parentDaily" "$ran"
to 2027-01-01 16:00; is "the Friday after: the weekly ones too" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
to 2027-01-02 16:00; is "Saturday: no weekly one again" "dailySummary parentDaily" "$ran"
is "the old record in the container isn't used" no "$([ -e /var/log/gibbon-cron.state ] && echo yes || echo no)"
site; yes_to $upkeep; tick "$wed 00:59"; is "with a yes, upkeep doesn't run before 1 AM" "" "$ran"
tick "$wed 01:00"; is "... and runs at 1 AM" "statusCheckAndFix removeStaleNotifications" "$ran"
fi

if section "The last school day of the week"; then
site; echo 4 > /t/last; tick "$wed 09:00"; to $thu 16:00; to 2026-12-31 16:00; is "a week that ends on Thursday: the weekly ones on Thursday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
echo 5 > /t/last; to 2027-01-01 16:00; is "moved to Friday the day after: no second weekly mail in that week" "dailySummary parentDaily" "$ran"
to 2027-01-08 16:00; is "... and the next one is on Friday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
echo 4 > /t/last; to 2027-01-14 16:00; is "moved back to Thursday: on Thursday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
# At a weekend the week that counts is the one that has just ended.
for d in 2026-12-26 2026-12-27; do site; tick "$d 12:00"; to 2026-12-31 16:00; to 2027-01-01 16:00; is "the first tick on $(date -d $d +%A): the weekly ones go that Friday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"; done
site; tick "$wed 12:00"; to $fri 16:00; is "... on a school day: this week counts as run" "dailySummary parentDaily" "$ran"
site; echo 4 > /t/last; tick "2026-12-25 12:00"; to 2026-12-31 16:00; is "a week that ends on Thursday, first tick on Friday: the next Thursday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
site; echo 6 > /t/last; echo 1 > /t/off; tick "2026-12-27 12:00"; to 2027-01-02 16:00; is "one day off a week, first tick on it: the next Saturday" "dailySummary parentDaily weeklySummary parentWeekly" "$ran"
site; echo 0 > /t/off; tick "2026-12-26 12:00"; to 2027-01-01 16:00; is "no day off: Saturday is in the week of the next Friday" "dailySummary parentDaily" "$ran"
site; tick "$wed 09:00"; cmd "2026-12-26 12:00" on schoolAdmin_parentWeeklyEmailSummary; cmd "2026-12-26 12:00" off schoolAdmin_parentWeeklyEmailSummary; cmd "2026-12-26 12:00" on schoolAdmin_parentWeeklyEmailSummary
is "turned on at a weekend: the answer has the first day" "schoolAdmin_parentWeeklyEmailSummary is on. It runs on Fridays at 4 PM in Europe/London, where it is 12:00 now, from 2027-01-01" "$out"
cmd "$wed 12:00" off schoolAdmin_parentWeeklyEmailSummary; cmd "$wed 12:00" on schoolAdmin_parentWeeklyEmailSummary; has "... on a school day too" "from 2027-01-01" "$out"
site; echo 4 > /t/last
cmd "2027-01-15 09:00" status; has "status names the day" "schoolAdmin_parentWeeklyEmailSummary     Thursday at 4 PM" "$out"
fi

if section "Never twice"; then
site; yes_to $upkeep; tick "$wed 09:00"; tick "$thu 16:00"; start; tick "$thu 16:05"
is "a new container on the same day writes to nobody again" "" "$ran"
start; tick "$fri 15:00"; is "a container that starts before the hour" "statusCheckAndFix removeStaleNotifications" "$ran"
tick "$fri 16:00"; is "... leaves the hour as it is" "dailySummary parentDaily" "$ran"
start; tick "2026-12-26 17:00"; is "one that starts after the hour writes to nobody that day, and upkeep catches up" "statusCheckAndFix removeStaleNotifications" "$ran"
is "... and one line of the log says so" 1 "$(logged "Gibbon Cron Skipped: the container started after the hour of these tasks, so they count as run and nobody gets a second mail: behaviour_lettersNegative, behaviour_lettersPositive, staff_FirstAidExpiryNotification, attendance_dailyIncompleteEmail, attendance_dailyIncompleteEmail_byClass, behaviour_dailySummaryEmail, schoolAdmin_parentDailyEmailSummary")"
tick "2026-12-26 17:01"; is "... once" 1 "$(grep "Skipped: .*parentDaily" "$L" | grep -c 'started after')"
site; yes_to $upkeep; tick "$wed 09:00"; tick "$thu 16:00"; cp -a "$S" /t/backup; tick "$mon 16:00"; tick "2027-01-01 16:00"; rm -rf "$S"; cp -a /t/backup "$S"; start; tick "2027-01-01 17:00"
is "a restore in the evening of a day whose mails have gone: nobody is written to" "statusCheckAndFix removeStaleNotifications" "$ran"
to 2027-01-02 16:00; is "... and the next day goes on" "dailySummary parentDaily" "$ran"
rm -rf "$S"; mkdir -m 700 "$S"; tick "2027-01-03 16:30"; is "records that are gone: nobody is written to, and what waits waits again" "" "$ran"
# A volume with no room when a container starts (a restore onto a full one): that first tick isn't over until the passed
# tasks are recorded.
site; tick "$wed 09:00"; cp -a "$S" /t/backup; to $thu 16:00; is "the mails of the day go" "dailySummary parentDaily" "$ran"
rm -rf "$S"; cp -a /t/backup "$S"; start; head -c 100M /dev/zero > /var/www/html/fill 2> /dev/null
tick "$thu 17:00"; tick "$thu 17:01"; is "with no room for a record nothing starts, and one line says so" " 1" "$ran $(logged "No task starts yet: the records on the site's volume can't be written. It may be full")"
rm /var/www/html/fill; tick "$thu 17:20"; is "... and with room again nobody gets the day's mail twice" "" "$ran"
to $fri 16:00; is "... and the next day goes on" "dailySummary parentDaily" "$ran"
site; yes_to $upkeep; tick "$wed 09:00"; tick "$thu 20:00"; is "from 8 PM on nobody is written to" "statusCheckAndFix removeStaleNotifications" "$ran"
tick "$fri 19:59"; has "until then a task that waited for others still goes" "parentDaily" "$ran"
site; tick "$wed 09:00"; to $thu 16:00; tick "2026-12-25 07:00"; tick "2026-12-25 10:00"; echo "2026-12-25 20:01" > /t/until-behaviour_dailySummaryEmail; tick "2026-12-25 16:00"
is "a task that takes until 8 PM: the next one doesn't start then" "dailySummary" "$ran"
fi

if section "A clock that was wrong"; then
site; yes_to $upkeep; tick "$wed 09:00"; tick "2027-12-24 16:00"; tick "$thu 07:00"; is "records from a year ahead: nobody is written to that day" "" "$ran"
is "... and each counts as today" "$thu counted $thu counted" "$(cat "$S/task-schoolAdmin_parentDailyEmailSummary" "$S/task-userAdmin_statusCheckAndFix" | paste -sd' ')"
to $fri 16:00; is "... so the next day goes on" "dailySummary parentDaily" "$ran"
tick "2026-12-26 16:00"; tick "$fri 23:00"; tick "2026-12-26 07:00"; tick "2026-12-26 16:00"; is "a record of tomorrow (a move of the time zone to the west) stays, so there is no second mail" "" "$ran"
fi

if section "One at a time"; then
site; tick "$wed 09:00"; : > /t/hold-schoolAdmin_parentDailyEmailSummary; echo "$thu 16:00" > /t/clock; rm -f /t/ran; bash "$cron" & first=$!
for ((i = 0; i < 100; i++)); do grep -qs parentDaily /t/ran && break; sleep 0.1; done
bash "$cron"; is "a tick while a task still runs starts nothing" 1 "$(grep -c parentDaily /t/ran)"
is "... whose record is written before it starts" "$thu started" "$(cat "$S/task-schoolAdmin_parentDailyEmailSummary")"
kill -9 "$first"; pkill -9 -u www-data php; wait "$first" 2> /dev/null; rm /t/hold-*; tick "$thu 16:02"
is "... and a runner that was killed in it doesn't write again" "" "$ran"
fi

if section "A task that fails"; then
site; yes_to $upkeep; tick "$wed 09:00"; : > /t/fail-userAdmin_removeStaleNotifications; tick "$thu 01:00"; tick "$thu 01:59"; is "a task of upkeep isn't tried again within the hour" "" "$ran"
tick "$thu 02:00"; is "... it is after 1 hour" "removeStaleNotifications" "$ran"
tick "$thu 07:59"; is "... then not before 6 more" "" "$(grep -o removeStale <<< "$ran")"; tick "$thu 08:00"; is "... it is after 6" "removeStaleNotifications" "$ran"
tick "$thu 23:59"; is "... then not that day" "" "$(grep -o removeStale <<< "$ran")"; rm /t/fail-*; tick "$fri 01:00"; is "... it is the next day" "statusCheckAndFix removeStaleNotifications" "$ran"
is "the log has each failure with its exit and when it is tried again" "1 1 1" "$(logged "Failed: userAdmin_removeStaleNotifications (exit 3). It is tried again at 02:00 in the site's time zone") $(logged "(exit 3). It is tried again at 08:00") $(logged "(exit 3). It is tried again tomorrow")"
: > /t/fail-schoolAdmin_parentDailyEmailSummary; tick "$fri 16:00"; rm /t/fail-*; tick "$fri 18:00"; is "a task that writes to people isn't tried again that day" "" "$ran"
is "... and isn't logged as completed" "1 0" "$(logged 'Failed: schoolAdmin_parentDailyEmailSummary (exit 3). It writes to people') $(logged 'Completed: schoolAdmin_parentDaily')"
: > /t/page-schoolAdmin_parentDailyEmailSummary; tick "2026-12-26 16:00"; is "an error page with exit 0 is a failure too" 1 "$(logged "Failed: schoolAdmin_parentDailyEmailSummary (exit 0, but it printed Gibbon's error page)")"
rm /t/page-*; : > /t/down; tick "2026-12-27 16:00"; tick "2026-12-27 16:01"; is "with no database nothing starts, and one line says so" " 1" "$ran $(logged "No task starts: Gibbon doesn't give the time")"
rm /t/down; tick "2026-12-27 16:02"; has "... and it goes on when the database is back" parentDaily "$ran"
: > /t/no-line; to $mon 07:00; is "with no starting line, no letters" "line:Negative:$mon line:Positive:$mon staff_FirstAidExpiry" "$(sed 's/.*Notifications //' <<< "$ran")"; rm /t/no-line
fi

if section "The tasks that wait"; then
site; echo "9 2 53 4 0 0 12" > /t/count-userAdmin_statusCheckAndFix; echo "391 380" > /t/count-userAdmin_removeStaleNotifications; echo "30 45" > /t/count-library_overdueNotification; echo "24 25" > /t/count-finance_studentPettyCashNotification; echo "5" > /t/count-finance_staffPettyCashNotification; echo "20" > /t/count-schoolAdmin_tutorDailyEmailSummary
tick "$wed 09:00"; to $thu 16:00; is "none of the six runs by itself" "" "$(cat /t/ran | grep -E "status|Stale|library|Petty|tutor")"
change="it would set 9 students, 2 staff and 53 parents to Left, so they can't sign in: their end date has passed, or the parent has no active child. It would set 4 people to Full, because their start date has come"
cmd "$wed 09:05" waiting; is "waiting names the six, with today's numbers, the zone and whether mail leaves the site" "0
The site's time zone is Europe/London, where it is 09:05 now
The site has no mail server of its own, so people see what these tasks write only in Gibbon. That changes on the day the school sets one
userAdmin_statusCheckAndFix, daily at 1 AM: $change. Until it runs, 12 people whose end date has passed can still sign in
userAdmin_removeStaleNotifications, daily at 1 AM: it would delete 391 notices older than 3 months for good, 380 of them unread
library_overdueNotification, daily at 7 AM: it would write to 30 people about 45 overdue library items, every day until they are back, weekends too
finance_studentPettyCashNotification, daily at 7 AM: it would write to 24 parents about petty cash that 25 students owe, every day until it is paid, weekends too
finance_staffPettyCashNotification, daily at 7 AM: it would write to 5 staff about petty cash they owe, every day until it is paid, weekends too
schoolAdmin_tutorDailyEmailSummary, daily at 4 PM: it would write to 20 tutors and heads of year each school day, about the day's attendance" "$rc
$out"
echo "9 2 53 4 1 1 0" > /t/count-userAdmin_statusCheckAndFix; echo on > /t/mail; cmd "$wed 09:05" waiting; has "the administrator and an Education Kit's Moodle are named" "userAdmin_statusCheckAndFix, daily at 1 AM: $change. The site's administrator is one of those set to Left. This is an Education Kit, so the students and staff set to Left can't sign in to Moodle either
userAdmin_removeStale" "$out"
has "... and that a site with a mail server reaches people" "The site has its own mail server, so what these tasks write reaches people" "$out"
echo "0 0 0 0 0 0 0" > /t/count-userAdmin_statusCheckAndFix; tick "2026-12-26 01:00"; is "the status check waits at a school where it would change nobody too" "" "$ran"
for z in America/Los_Angeles UTC; do echo "$z" > /t/zone; cmd "$wed 09:05" waiting; has "a site that still has a zone nobody chose ($z) is told so" "The site's time zone is $z, where it is 09:05 now. A site has it when nobody chose one. If the school is somewhere else, its scheduled mail goes out at the wrong hour: an administrator changes it in Gibbon, under Admin, System Admin, System Settings" "$out"; done; rm /t/zone
for bad_answer in "" "1" "x y" "3 4 5"; do echo "$bad_answer" > /t/count-library_overdueNotification; cmd "$wed 09:05" waiting; has "a count that answers '$bad_answer' says so" "library_overdueNotification, daily at 7 AM: what it would do today can't be counted" "$out"; done
site; tick "$wed 09:00"; tick "$thu 16:00"
cmd "$fri 05:00" on library_overdueNotification; is "on: the school's yes" "0 library_overdueNotification is on. It runs daily at 7 AM in Europe/London, where it is 05:00 now, from tomorrow" "$rc $out"
tick "$fri 07:00"; is "... not today" "" "$(grep -o library_overdue <<< "$ran")"; tick "2026-12-26 07:00"; is "... from tomorrow" "library_overdue" "$(grep -o library_overdue <<< "$ran")"
cmd "2026-12-26 08:00" on library_overdueNotification; is "on again changes nothing" "0 library_overdueNotification is already on 2026-12-26 ok" "$rc $out $(cat "$S/task-library_overdueNotification")"
cmd "2026-12-26 08:00" off schoolAdmin_parentDailyEmailSummary; is "off, for a task with no switch in Gibbon" "0 schoolAdmin_parentDailyEmailSummary is off" "$rc $out"
to 2026-12-26 16:00; is "... which then doesn't run" "dailySummary" "$ran"
cmd "2026-12-26 17:00" on schoolAdmin_parentWeeklyEmailSummary; is "a task that runs already is on" "schoolAdmin_parentWeeklyEmailSummary is already on" "$out"
cmd "2026-12-26 17:00" off schoolAdmin_parentWeeklyEmailSummary; cmd "$mon 17:00" on schoolAdmin_parentWeeklyEmailSummary; is "a weekly one turned on again waits for the week after" "schoolAdmin_parentWeeklyEmailSummary is on. It runs on Fridays at 4 PM in Europe/London, where it is 17:00 now, from 2027-01-08" "$out"
cmd "$mon 17:00" status; is "status has a line for each task" "0 16" "$rc $(wc -l <<< "$out")"
has "... with its hour, its state and its last run" "schoolAdmin_parentDailyEmailSummary      daily at 4 PM       off; last run $thu" "$out"
has "... and those that wait" "schoolAdmin_tutorDailyEmailSummary       daily at 4 PM       waits for the school's yes; no run yet" "$out"
for a in "on" "on nothing" "waiting x" "moved x" "--all"; do cp -a "$S" /t/before; cmd "$mon 17:00" $a; is "gibbon-cron.sh $a: refused, and nothing changes" "64 same" "$rc $(diff -r "$S" /t/before > /dev/null && echo same)"; rm -rf /t/before; done
out="$(setpriv --reuid=www-data --regid=www-data --init-groups bash "$cron" on library_overdueNotification 2>&1)"; is "www-data can't turn one on" "1 Run this as root (sudo). Nothing was done" "$? $out"
fi

if section "A copy of a site (D504-47)"; then
site; dns "org-2-tkt-1.svc.cluster.local svc.cluster.local cluster.local"; tick "$wed 09:00"
is "the source keeps its namespace beside the records" org-2-tkt-1 "$(cat "$S/tasks-site")"
for t in library_overdueNotification finance_staffPettyCashNotification; do cmd "$wed 09:01" on "$t"; done; tick "$thu 16:00"; tick "$thu 07:00"
cp -a "$S" /t/source; dns "org-2-tkt-9.svc.cluster.local svc.cluster.local cluster.local"; start
tick "$fri 09:00"; is "a copy runs nothing: not upkeep" "" "$ran"; tick "$mon 07:00"; is "... not the source's choices" "" "$ran"; tick "2027-01-01 16:00"; is "... not the summaries" "" "$ran"
is "... and the log says so once" 1 "$(logged "No task starts by itself: this site is a copy of org-2-tkt-1 and has its people")"
echo "641 328" > /t/count-schoolAdmin_parentDailyEmailSummary; echo "641 328" > /t/count-schoolAdmin_parentWeeklyEmailSummary; echo "1 137 226" > /t/count-behaviour_lettersNegative; echo "0 0 0" > /t/count-behaviour_lettersPositive
cmd "2027-01-01 17:00" waiting; is "waiting says why, and names all fifteen" "This site is a copy of org-2-tkt-1 and has its people, so every scheduled task waits here until it is turned on 15" "$(sed -n 3p <<< "$out") $(tail -n +4 <<< "$out" | grep -c ', .* at .*: ')"
has "... with whom the parents' daily summary would write to" "schoolAdmin_parentDailyEmailSummary, daily at 4 PM: it would write to 641 parents of 328 families each school day, about the day's attendance" "$out"
has "... and the weekly one" "schoolAdmin_parentWeeklyEmailSummary, Friday at 4 PM: it would write to 641 parents of 328 families each week, with a summary for each of their children" "$out"
has "... and the letters that are on" "behaviour_lettersNegative, daily at 7 AM: it would write to nobody about old records. 137 students are at a level or one record from it, so their 226 parents can get a letter after the student's next record" "$out"
has "... and those that are off in Gibbon" "behaviour_lettersPositive, daily at 7 AM: these letters are off in Gibbon's Behaviour Settings, so it would write to no parent" "$out"
# reads TASK COUNTS TEXT: what "waiting" says of a task whose count answers COUNTS (D504-99: a count of 1 reads as one).
reads() { echo "$2" > "/t/count-$1"; cmd "2027-01-01 17:00" waiting; is "$1 with $2" "$3" "$(sed -n "s/^$1, [^:]*: //p" <<< "$out")"; }
left="to Left, so they can't sign in: their end date has passed, or the parent has no active child. It would set"
reads userAdmin_statusCheckAndFix "1 1 1 1 0 0 1" "it would set 1 student, 1 staff member and 1 parent $left 1 person to Full, because their start date has come. Until it runs, 1 person whose end date has passed can still sign in"
reads userAdmin_statusCheckAndFix "1 2 0 2 0 0 2" "it would set 1 student, 2 staff and 0 parents $left 2 people to Full, because their start date has come. Until it runs, 2 people whose end date has passed can still sign in"
reads userAdmin_removeStaleNotifications "1 1" "it would delete 1 notice older than 3 months for good, 1 unread"
reads userAdmin_removeStaleNotifications "2 1" "it would delete 2 notices older than 3 months for good, 1 of them unread"
reads library_overdueNotification "1 1" "it would write to 1 person about 1 overdue library item, every day until it is back, weekends too"
reads library_overdueNotification "1 2" "it would write to 1 person about 2 overdue library items, every day until they are back, weekends too"
reads finance_studentPettyCashNotification "1 1" "it would write to 1 parent about petty cash that 1 student owes, every day until it is paid, weekends too"
reads finance_studentPettyCashNotification "2 1" "it would write to 2 parents about petty cash that 1 student owes, every day until it is paid, weekends too"
reads finance_staffPettyCashNotification "1" "it would write to 1 staff member about petty cash they owe, every day until it is paid, weekends too"
reads schoolAdmin_tutorDailyEmailSummary "1" "it would write to 1 tutor or head of year each school day, about the day's attendance"
reads schoolAdmin_parentDailyEmailSummary "1 1" "it would write to 1 parent of 1 family each school day, about the day's attendance"
reads schoolAdmin_parentDailyEmailSummary "2 1" "it would write to 2 parents of 1 family each school day, about the day's attendance"
reads schoolAdmin_parentWeeklyEmailSummary "1 1" "it would write to 1 parent of 1 family each week, with a summary for each of their children"
reads schoolAdmin_parentWeeklyEmailSummary "2 1" "it would write to 2 parents of 1 family each week, with a summary for each of their children"
reads behaviour_lettersNegative "1 1 1" "it would write to nobody about old records. 1 student is at a level or one record from it, so their 1 parent can get a letter after the student's next record"
reads behaviour_lettersNegative "1 1 2" "it would write to nobody about old records. 1 student is at a level or one record from it, so their 2 parents can get a letter after the student's next record"
cmd "2027-01-01 17:00" on schoolAdmin_parentDailyEmailSummary; tick "2027-01-02 16:00"; is "one that is turned on there runs, and no other" "parentDaily" "$ran"
start; tick "2027-01-03 09:00"; tick "2027-01-03 16:00"; is "... after a restart or a restore of the copy too" "parentDaily" "$ran"
dns "org-2-tkt-12.svc.cluster.local svc.cluster.local cluster.local"; start; tick "2027-01-04 09:00"; tick "2027-01-04 16:00"; is "a copy of the copy waits with that one too" "" "$ran"
rm -rf "$S"; cp -a /t/source "$S"; dns "org-2-tkt-1.svc.cluster.local svc.cluster.local cluster.local"; start; tick "2027-01-05 06:00"; tick "2027-01-05 07:00"; has "the source, restored into its own namespace, goes on with its choices" "library_overdue staff" "$(sed 's/finance_//; s/staffPettyCash //' <<< "$ran")"
rm -rf "$S"; cp -a /t/source "$S"; dns "org-2-tkt-9.svc.cluster.local svc.cluster.local cluster.local"; start; tick "2027-01-05 06:00"; cmd "2027-01-05 06:30" off attendance_dailyIncompleteEmail
cmd "2027-01-05 06:31" moved; is "moved: a copy that replaces its source says what it took over" "0 This site takes over the scheduled tasks of org-2-tkt-1, from tomorrow. If org-2-tkt-1 still runs, turn them off there, or people get every mail twice" "$rc $(head -1 <<< "$out")"
has "... and shows them" "library_overdueNotification              daily at 7 AM       on; no run yet; it can run after 2027-01-05" "$out"; has "... with the choice made on the copy" "attendance_dailyIncompleteEmail          daily at 10 AM      off" "$out"
tick "2027-01-05 07:00"; is "... nothing runs that day" "" "$ran"; tick "2027-01-06 07:00"; is "... from the next day its source's tasks run there" "line:Negative:2027-01-06 lettersNegative line:Positive:2027-01-06 lettersPositive library_overdue staffPettyCash staff_FirstAidExpiry" "$ran"
to 2027-01-06 16:00; is "... and the parents' summary" "dailySummary parentDaily" "$ran"
cmd "2027-01-06 17:00" moved; is "moved on a site that isn't a copy changes nothing" "0 This site isn't a copy, so nothing was changed" "$rc $out"
site; dns "."; tick "$wed 09:00"; to $thu 16:00; is "a Compose site keeps no name and runs" "dailySummary parentDaily no" "$ran $([ -e "$S/tasks-site" ] && echo yes || echo no)"
dns "org-2-tkt-1.svc.cluster.local svc.cluster.local"; start; tick "$fri 09:00"; to $fri 16:00; is "... and in a cluster from then on it is no copy" "dailySummary parentDaily org-2-tkt-1" "$ran $(cat "$S/tasks-site")"
fi

if section "The switches in Gibbon"; then
four="behaviour_lettersNegative behaviour_lettersPositive attendance_dailyIncompleteEmail attendance_dailyIncompleteEmail_byClass"
site; tick "$wed 09:00"; echo "$four" > /t/switched; to $thu 10:00; cmd "$thu 10:05" status
is "a task that is off in Gibbon isn't called on, and has no last run" "2 2 0" "$(grep -cE "^behaviour_letters(Negative|Positive) +daily at 7 AM +off in Gibbon's Behaviour Settings$" <<< "$out") $(grep -cE "^attendance_dailyIncompleteEmail(_byClass)? +daily at 10 AM +off in Gibbon's Attendance Settings$" <<< "$out") $(grep -E 'letters|dailyIncomplete' <<< "$out" | grep -c 'last run')"
has "... and the others are" "staff_FirstAidExpiryNotification         daily at 7 AM       on; last run $thu" "$out"
echo behaviour_lettersPositive > /t/switched; cmd "$thu 10:05" status; is "one of the two" "1 1" "$(grep -c "^behaviour_lettersPositive .*off in Gibbon's Behaviour Settings$" <<< "$out") $(grep -c "^behaviour_lettersNegative .*on; last run $thu$" <<< "$out")"
: > /t/no-switches; cmd "$thu 10:05" status; has "a switch that can't be read is said" "on (its switch in Gibbon's Behaviour Settings can't be read now); last run $thu" "$out"; rm /t/no-switches
cmd "$thu 10:05" off behaviour_lettersPositive; cmd "$thu 10:05" status; has "the school's no comes first" "behaviour_lettersPositive                daily at 7 AM       off; last run $thu" "$out"
cmd "$thu 10:05" on behaviour_lettersPositive; is "turned on while its switch is off: the answer says so" "behaviour_lettersPositive is on. It runs daily at 7 AM in Europe/London, where it is 10:05 now, from tomorrow. It writes to nobody until it is turned on in Gibbon's Behaviour Settings too" "$out"
cmd "$thu 10:05" on behaviour_lettersPositive; is "... the second time too" "behaviour_lettersPositive is already on. It writes to nobody until it is turned on in Gibbon's Behaviour Settings too" "$out"
echo org-9-tkt-9 > "$S/tasks-site"; dns "org-2-tkt-1.svc.cluster.local svc.cluster.local"; echo attendance_dailyIncompleteEmail > /t/switched; cmd "$thu 10:05" waiting
is "on a copy, waiting says it of the attendance reminders" "attendance_dailyIncompleteEmail, daily at 10 AM: this reminder is off in Gibbon's Attendance Settings, so it would write to nobody|attendance_dailyIncompleteEmail_byClass, daily at 10 AM: it would write to the class teachers whose attendance is missing" "$(grep dailyIncomplete <<< "$out" | paste -sd'|')"
fi

if section "Root's folder"; then
site; tick "$wed 09:00"; mv "$S" /var/www/html/.x; mkdir "$S"; chown www-data "$S"; tick "$thu 16:00"; tick "$thu 16:01"
is "a folder that isn't root's: nothing starts, and one line says so" " 1" "$ran $(logged 'No task starts: /var/www/html/.clouve-state')"
rm -rf "$S" /var/www/html/.x; mkdir -m 700 "$S"; echo secret > /t/s; ln -s /t/s "$S/task-schoolAdmin_parentDailyEmailSummary"; tick "$thu 16:02"; is "a link in it is replaced, never written through" "secret" "$(cat /t/s)"
rm /var/www/html/config.php; tick "$fri 16:00"; is "with no config.php nothing starts" "" "$ran"
fi

if section "The time zone typed at the launch (D504-50)"; then
zone() { GIBBON_TIMEZONE="$1" php -n "$C/time-zone.php" 2> /t/zone-err; }
site
for z in "Europe/London" "europe/london" "London" " london "; do is "\"$z\" is Europe/London, and nothing is logged" "Europe/London 0" "$(zone "$z") $(wc -c < /t/zone-err)"; done
is "a city of two words" "America/New_York" "$(zone "new york")"
for z in "Asia/Calcutta Asia/Kolkata" "Europe/Kiev Europe/Kyiv" "America/Buenos_Aires America/Argentina/Buenos_Aires" "US/Eastern America/New_York" "Etc/UTC UTC" "GMT UTC" "UTC UTC" "EST America/New_York" "est America/New_York" "MST America/Denver" "EST5EDT America/New_York" "HST Pacific/Honolulu"; do is "${z% *}, a name a browser may give, is ${z#* }" "${z#* } 0" "$(zone "${z% *}") $(wc -c < /t/zone-err)"; done
for z in "{browser.timeZone}" undefined Etc/GMT+5; do is "\"$z\": the default, and a line that names it" "America/Los_Angeles 1" "$(zone "$z") $(grep -cF "GIBBON_TIMEZONE \"$z\" isn't" /t/zone-err)"; done
# The start's own line, on a site that has its config.php and on one that hasn't: an Upgrade can bring the field with
# nothing filled in.
start_zone() { GIBBON_TIMEZONE="{browser.timeZone}" GIBBON_INSTALL_PATH="$1" GIBBON_PACKAGE_INSTALLER="$C" bash -c "$(grep '^GIBBON_TIMEZONE="' "$C/entrypoint.sh"); echo \"\$GIBBON_TIMEZONE\"" 2> /t/zone-err; }
is "an installed site's start says nothing about it" "America/Los_Angeles 0" "$(start_zone /var/www/html) $(wc -c < /t/zone-err)"
is "... and a new site's start does" "America/Los_Angeles 1" "$(start_zone /none) $(grep -c 'GIBBON_TIMEZONE "{browser.timeZone}"' /t/zone-err)"
is "nothing typed: the default, with no line" "America/Los_Angeles 0" "$(zone "") $(wc -c < /t/zone-err)"
is "a name that Gibbon doesn't list: the default, and a line that names it" "America/Los_Angeles ⚠ Warning: GIBBON_TIMEZONE \"Londn/x\" isn't a time zone that Gibbon lists, so a new site gets America/Los_Angeles. An administrator changes it in Gibbon, under Admin, System Admin, System Settings" "$(zone "Londn/x") $(cat /t/zone-err)"
fi

if section "The cron line (D504-74)"; then
# The start's cron line is every minute whatever GIBBON_CRON_INTERVAL says (D504-74): a site can still have one in its
# settings, and 5.0.3's listings of the way back carry a date that never comes.
interval() { rm -f /etc/cron.d/gibbon-cron; (if [ "$1" = unset ]; then unset GIBBON_CRON_INTERVAL; else export GIBBON_CRON_INTERVAL="$1"; fi; bash -c "$(sed -n '/^GIBBON_CRON_INTERVAL=\|^if .*GIBBON_CRON_INTERVAL/,/^chmod 0644 .etc.cron.d.gibbon-cron/p' "$C/entrypoint.sh")") > /t/interval 2>&1
  echo "$(grep -vE '^(#|$)' /etc/cron.d/gibbon-cron | tr '\n' '|') $(grep -c "GIBBON_CRON_INTERVAL.*no longer does anything" /t/interval)"; }
every='* * * * * root /clouve/gibbon/installer/gibbon-cron.sh|'; mkdir -p /t
for v in unset '* * * * *'; do is "GIBBON_CRON_INTERVAL $v: every minute, and nothing in the log" "$every 0" "$(interval "$v")"; done
for v in '0 6 * * *' '0 0 31 2 *' '@daily' 'at 6'; do is "GIBBON_CRON_INTERVAL $v: every minute, and one line in the log" "$every 1" "$(interval "$v")"; done
fi

exit "$bad"
IN
  pids=()
  for n in 0 1 2; do docker exec -i -e "THIRD=$n" "$P-run$n" bash -s < "$TMP/runner.sh" > "$TMP/run$n" 2>&1 & pids+=($!); done
  for n in 0 1 2; do wait "${pids[n]}" || FAILED=1; cat "$TMP/run$n"; done
fi
if wanted site; then
  bad=0
  ok() { printf '  PASS %s\n' "$1"; }
  no() { bad=1; printf '  FAIL %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"; }
  is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "$2" "$3"; fi; }
  has() { case "$3" in *"$2"*) ok "$1" ;; *) no "$1" "...$2..." "$3" ;; esac; }
  # shellcheck source=lib/apache-ready.sh
  . "$REPO/tests/lib/apache-ready.sh"
  TEST_PW="t-$RANDOM$RANDOM$RANDOM"; export TEST_PW MYSQL_PASSWORD="$TEST_PW" MYSQL_ROOT_PASSWORD="$TEST_PW" DB_PASSWORD="$TEST_PW" GIBBON_PASSWORD="T-$TEST_PW" CLOUVE_OPS_PASSWORD="$TEST_PW"
  # sendmail's stand-in: a file for each mail, in the folder that MAILS names, or /tmp/mails-to for a task that the runner
  # starts (it hands a task none of its own environment).
  printf '#!/bin/bash\nd=/tmp/mails/${MAILS:-$(cat /tmp/mails-to)}; mkdir -p "$d" 2> /dev/null; cat > "$(mktemp "$d/m.XXXXXX")"\n' > "$TMP/sendmail"; chmod 755 "$TMP" "$TMP/sendmail"
  docker network create --internal "$P-net" > /dev/null || exit 2
  # shellcheck disable=SC2046  # one option or none
  docker run -d --name "$P-db" $(cpus) --network "$P-net" --pull=never -e MYSQL_DATABASE=gibbon -e MYSQL_USER=gibbon -e MYSQL_PASSWORD -e MYSQL_ROOT_PASSWORD -v "$P-data:/var/lib/mysql" "$DB_IMAGE" > /dev/null || exit 2
  # shellcheck disable=SC2046
  docker run -d --name "$P-app" $(cpus) --network "$P-net" --pull=never -e GIBBON_HOST=gibbon -e "DB_HOST=$P-db" -e DB_NAME=gibbon -e DB_USER=gibbon -e DB_PASSWORD -e GIBBON_AUTOINSTALL=1 -e GIBBON_URL=http://school.example.test \
    -e "GIBBON_SYSTEM_NAME=Sample School" -e "GIBBON_ORGANISATION_NAME=Sample School" -e GIBBON_FIRSTNAME=Sample -e GIBBON_LASTNAME=Admin -e GIBBON_EMAIL=admin@example.test -e GIBBON_USERNAME=admin -e GIBBON_PASSWORD -e DEMO_DATA=N \
    -e GIBBON_TIMEZONE=london -e "GIBBON_CRON_INTERVAL=0 0 31 2 *" -e CLOUVE_OPS_PASSWORD -v "$P-html:/var/www/html" -v "$TMP/sendmail:/usr/sbin/sendmail:ro" "$APP_IMAGE" > /dev/null || exit 2
  A="$P-app" cron=/clouve/gibbon/installer/gibbon-cron.sh L=/var/log/gibbon-cron.log
  apache_ready "$A" 300 || { echo "  FAIL the site doesn't start"; docker logs --tail 20 "$A"; exit 1; }
  sql() { docker exec -i "$P-db" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --default-character-set=utf8mb4 -uroot -N -B "$@" gibbon' sh "$@"; }
  one() { sql <<< "$1" | tr '\t' ' ' | paste -sd' '; }
  change() { sql <<< "$1"; }
  tick() { docker exec -e "GIBBON_CRON_NOW=$1" "$A" sh -c 'echo "$1" > /tmp/mails-to; exec "$2"' sh "${2:-other}" "$cron"; }
  cmd() { docker exec -e "GIBBON_CRON_NOW=$1" "$A" "$cron" "${@:2}" 2>&1; }
  logged() { docker exec "$A" grep -cF -- "$1" "$L"; }
  # people FOLDER: how many addresses its mails went to, the admin's own notice left out.
  people() { docker exec "$A" sh -c 'cat /tmp/mails/$1/m.* 2> /dev/null' sh "$1" | grep -iE '^(To|Cc|Bcc):' | grep -oE '[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+' | grep -vx admin@example.test | sort -u | wc -l; }
  mails() { docker exec "$A" sh -c 'ls /tmp/mails/$1 2> /dev/null | wc -l' sh "$1"; }
  # do_task TASK...: each runs side by side as www-data from cli/, its mails in a folder of its own.
  do_task() { local t pids=() rc=0; for t in "$@"; do docker exec -u www-data -w /var/www/html/cli -e "MAILS=$t" "$A" php "$t.php" > "$TMP/$t.out" 2>&1 & pids+=($!); done; for t in "${pids[@]}"; do wait "$t" || rc=1; done; return "$rc"; }
  yes_list="userAdmin_statusCheckAndFix userAdmin_removeStaleNotifications library_overdueNotification finance_studentPettyCashNotification finance_staffPettyCashNotification schoolAdmin_tutorDailyEmailSummary"
  today="$(docker exec -e TZ=Europe/London "$A" date +%F)"
  friday="$(date -d "$today $((7 + (12 - $(date -d "$today" +%u)) % 7)) days" +%F)"   # the Friday after the coming one

  # Cron's own ticks, in a site whose settings have the interval that 5.0.3's listings of the way back carry (a date that
  # never comes). Then cron stops, and what its ticks recorded goes: the rest of this part sets the clock by hand.
  echo "Cron in a site that still has GIBBON_CRON_INTERVAL in its settings (D504-74)"
  for ((i = 0; i < 100; i++)); do docker exec "$A" test -e /run/gibbon-cron.ticked && break; sleep 1; done
  is "cron starts the runner within two minutes" ticked "$(docker exec "$A" sh -c '[ -e /run/gibbon-cron.ticked ] && echo ticked')"
  docker_log_whole "$A" || no "the start's log is read whole before it is searched" "the whole log" "it may lack lines"
  is "... and the start says once that the interval does nothing" 1 "$(grep -c 'GIBBON_CRON_INTERVAL.*no longer does anything' <<< "$DOCKER_LOG")"
  docker exec "$A" sh -c 'service cron stop > /dev/null; flock /run/gibbon-cron.lock rm -f /run/gibbon-cron.ticked /run/gibbon-cron.said-* /var/www/html/.clouve-state/task-*; : > /var/log/gibbon-cron.log'

  echo "A new site, installed by the image"
  is "the time zone typed at the launch (\"london\") is Gibbon's (D504-50)" Europe/London "$(one "SELECT value FROM gibbonSetting WHERE name='timezone'")"
  tick "$today 09:00"; has "status names it" "The site's time zone is Europe/London, where it is 09:01 now" "$(cmd "$today 09:01" status)"
  is "the school's week ends on Friday, with two days off after it" "5 2" "$(docker exec -u www-data -w /var/www/html/cli "$A" php /clouve/gibbon/installer/gibbon-tasks.php clock | awk '/^answer / { print $4, $5 }')"
  switches() { cmd "$today 09:01" status | sed -nE "s/^([a-zA-Z_]+) .* off in Gibbon's (.*) Settings$/\1 \2/p" | paste -sd,; }
  is "the behaviour letters are off in Gibbon on a new site, and status says so" "behaviour_lettersNegative Behaviour,behaviour_lettersPositive Behaviour" "$(switches)"
  change "UPDATE gibbonSetting SET value='Y' WHERE scope='Behaviour' AND name='enableNegativeBehaviourLetters'; UPDATE gibbonSetting SET value='N' WHERE name='attendanceCLINotifyByClass'"
  is "... and it follows the settings" "behaviour_lettersPositive Behaviour,attendance_dailyIncompleteEmail_byClass Attendance" "$(switches)"
  change "UPDATE gibbonSetting SET value='N' WHERE scope='Behaviour' AND name='enableNegativeBehaviourLetters'; UPDATE gibbonSetting SET value='Y' WHERE name='attendanceCLINotifyByClass'"
  for t in $yes_list; do cmd "$today 09:01" on "$t" > /dev/null; done
  tick "$friday 16:00"; docker exec "$A" cat "$L" > "$TMP/log1"
  is "every task on the list completed, once, and none failed (D504-33)" "15 15 0" "$(grep -c 'Gibbon Cron Completed' "$TMP/log1") $(grep 'Gibbon Cron Completed' "$TMP/log1" | sort -u -k6 | wc -l) $(grep -c 'Gibbon Cron Failed' "$TMP/log1")"
  is "... with no PHP error in the log" "" "$(grep -m3 -E 'PHP (Fatal|Warning|Parse)' "$TMP/log1")"

  echo "A school with old records"
  docker exec "$A" sh -c 'cat "/clouve/$GIBBON_PATH/gibbon_demo.sql"' > "$TMP/demo.sql"
  sql --force < "$TMP/demo.sql" > /dev/null 2>&1   # Gibbon's installer runs each statement by itself too, and goes on after one that fails
  sql < "$REPO/tests/lib/gibbon-school.sql" || no "the school's data goes in" "" "an SQL error"
  is "the school has more than 300 students, 60 of them with behaviour records" "yes 60" "$([ "$(one "SELECT COUNT(*) FROM gibbonStudentEnrolment")" -gt 300 ] && echo yes) $(one "SELECT COUNT(DISTINCT gibbonPersonID) FROM gibbonBehaviour WHERE comment='x'")"
  # As a copy it lists all fifteen.
  docker exec "$A" sh -c 'cp /etc/resolv.conf /tmp/resolv; sed "/^search/d; /^options/d" /tmp/resolv > /tmp/r; printf "search org-2-tkt-9.svc.cluster.local svc.cluster.local\n" >> /tmp/r; cat /tmp/r > /etc/resolv.conf; echo org-2-tkt-1 > /var/www/html/.clouve-state/tasks-site'
  out="$(cmd "$today 09:00" waiting)"; docker exec "$A" sh -c 'cat /tmp/resolv > /etc/resolv.conf; rm /var/www/html/.clouve-state/tasks-site'
  is "waiting counts for each of the fifteen" "15 0" "$(grep -cE '^[A-Za-z_]+, .* at .*: it would |^behaviour_lettersPositive, .*: these letters are off' <<< "$out") $(grep -c "can't be counted" <<< "$out")"
  do_task library_overdueNotification finance_studentPettyCashNotification finance_staffPettyCashNotification schoolAdmin_tutorDailyEmailSummary schoolAdmin_parentDailyEmailSummary schoolAdmin_parentWeeklyEmailSummary || no "the six tasks end well" 0 "$(tail -n 2 "$TMP"/*.out)"
  has "library: the people it counted get the mails, one for each item" "it would write to $(people library_overdueNotification) people about $(mails library_overdueNotification) overdue library items" "$out"
  has "petty cash, students: the parents it counted" "it would write to $(people finance_studentPettyCashNotification) parents about petty cash that 25 students owe" "$out"
  has "petty cash, staff: the staff it counted" "it would write to $(people finance_staffPettyCashNotification) staff about petty cash they owe" "$out"
  is "... every one of these six mailed somebody" 6 "$(for t in library_overdueNotification finance_studentPettyCashNotification finance_staffPettyCashNotification schoolAdmin_tutorDailyEmailSummary schoolAdmin_parentDailyEmailSummary schoolAdmin_parentWeeklyEmailSummary; do [ "$(people "$t")" -gt 0 ] && echo "$t"; done | wc -l)"
  has "the tutors' summary: the tutors and heads of year it counted" "it would write to $(people schoolAdmin_tutorDailyEmailSummary) tutors and heads of year" "$out"
  has "the parents' daily summary: the parents and families it counted" "schoolAdmin_parentDailyEmailSummary, daily at 4 PM: it would write to $(people schoolAdmin_parentDailyEmailSummary) parents of $(($(mails schoolAdmin_parentDailyEmailSummary) - 1)) families" "$out"
  has "the parents' weekly summary: the parents it counted" "schoolAdmin_parentWeeklyEmailSummary, Friday at 4 PM: it would write to $(people schoolAdmin_parentWeeklyEmailSummary) parents of" "$out"
  now_left="SELECT COUNT(*) FROM gibbonPerson p JOIN gibbonRole r ON r.gibbonRoleID=p.gibbonRoleIDPrimary WHERE p.status='Left' AND r.category"
  left="$(one "$now_left='Student'; $now_left='Staff'; $now_left='Parent'")"; full="$(one "SELECT COUNT(*) FROM gibbonPerson WHERE status='Expected'")"; old="$(one "SELECT COUNT(*), SUM(status='New') FROM gibbonNotification WHERE timestamp < NOW() - INTERVAL 4 MONTH")"
  do_task userAdmin_statusCheckAndFix; do_task userAdmin_removeStaleNotifications
  read -r a b c <<< "$left"; read -r x y z <<< "$(one "$now_left='Student'; $now_left='Staff'; $now_left='Parent'")"
  has "the status check: the students, staff and parents it counted are set to Left, and as many to Full" "it would set $((x - a)) students, $((y - b)) staff and $((z - c)) parents to Left, so they can't sign in: their end date has passed, or the parent has no active child. It would set $((full - $(one "SELECT COUNT(*) FROM gibbonPerson WHERE status='Expected'"))) people to Full" "$out"
  has "... 11 students, 2 staff and at least one parent among them" "11 2 yes 3" "$((x - a)) $((y - b)) $([ "$z" -gt "$c" ] && echo yes) $full"
  has "... and the 13 people past their end date who can still sign in" "Until it runs, 13 people whose end date has passed can still sign in" "$out"
  has "the old notices it counted, and the unread ones among them" "it would delete ${old% *} notices older than 3 months for good, ${old#* } of them unread" "$out"
  is "... are gone, and last week's stays" "0 1" "$(one "SELECT COUNT(*) FROM gibbonNotification WHERE text='old'; SELECT COUNT(*) FROM gibbonNotification WHERE text='new'")"

  echo "The behaviour letters' starting line"
  for t in $yes_list; do cmd "$friday 17:00" off "$t" > /dev/null; done
  day() { date -d "$friday $1 days" +%F; }
  letters() { tick "$(day "$1") 07:00" "letters$1"; }
  parent_of="SELECT COUNT(DISTINCT a.email) FROM gibbonPerson a JOIN gibbonFamilyAdult f ON f.gibbonPersonID=a.gibbonPersonID AND f.contactEmail='Y' JOIN gibbonFamilyChild c ON c.gibbonFamilyID=f.gibbonFamilyID WHERE a.status='Full' AND a.email<>'' AND c.gibbonPersonID IN"
  # to_parents DAY: how many parents the mails of that day's letters went to.
  to_parents() { { echo "CREATE TEMPORARY TABLE t (e VARCHAR(200)); INSERT INTO t VALUES ('')"; docker exec "$A" sh -c 'cat /tmp/mails/$1/m.* 2> /dev/null' sh "letters$1" | grep -iE '^To:' | grep -oE '[A-Za-z0-9._+-]+@[A-Za-z0-9.-]+' | sort -u | sed "s/.*/,('&')/"; echo "; SELECT COUNT(DISTINCT p.email) FROM t JOIN gibbonPerson p ON p.email=t.e JOIN gibbonRole r ON r.gibbonRoleID=p.gibbonRoleIDPrimary WHERE r.category='Parent';"; } | sql; }
  # nobody DAY: that number, and yes when the run did write its notice to the admin.
  nobody() { echo "$(to_parents "$1") $([ "$(mails "letters$1")" -gt 0 ] && echo yes)"; }
  # more IDS: one more record for each of these students.
  more() { change "INSERT INTO gibbonBehaviour (gibbonSchoolYearID,date,gibbonPersonID,type,descriptor,level,comment,followup,gibbonPersonIDCreator,timestamp) SELECT DISTINCT gibbonSchoolYearID,CURDATE(),gibbonPersonID,'Negative','x','x','x','',1,NOW() FROM gibbonBehaviour WHERE type='Negative' AND gibbonPersonID IN ($1)"; }
  mark() { one "SELECT value FROM gibbonSetting WHERE scope='Clouve' AND name='behaviourLettersNegative'"; }
  levels="$(one "SELECT GROUP_CONCAT(value ORDER BY name SEPARATOR '/') FROM gibbonSetting WHERE name LIKE 'behaviourLettersNegativeLetter_Count'")"
  students="$(one "SELECT GROUP_CONCAT(id) FROM (SELECT gibbonPersonID id FROM gibbonBehaviour JOIN gibbonPerson USING (gibbonPersonID) WHERE type='Negative' AND gibbonPerson.status='Full' GROUP BY 1 HAVING COUNT(*)=${levels%%/*} ORDER BY 1 LIMIT 3) x")"
  parents="$(one "$parent_of ($students)")"
  letters 1; is "the first run writes to no parent about four months of records" "0 yes" "$(nobody 1)"
  is "... and keeps the day and the levels" "$(day 1) $levels" "$(mark)"
  more "$students"; letters 2; is "three students get a new record: their parents get the letter, nobody else does" "$parents yes" "$(to_parents 2) $([ "$parents" -gt 0 ] && echo yes)"
  letters 3; is "the next day it goes to nobody again" "0 yes" "$(nobody 3)"
  more "$students"; letters 6; is "three days with no run, and new records in them: nobody is written to" "0 yes" "$(nobody 6)"
  is "... a student who has a letter keeps that one row, at today's number of records" "3 0" "$(one "SELECT COUNT(*), SUM(l.recordCountAtCreation<>(SELECT COUNT(*) FROM gibbonBehaviour b WHERE b.type='Negative' AND b.gibbonPersonID=l.gibbonPersonID)) FROM gibbonBehaviourLetter l WHERE l.type='Negative' AND l.gibbonPersonID IN ($students)")"
  change "UPDATE gibbonSetting SET value='1' WHERE name='behaviourLettersNegativeLetter1Count'"; letters 7; is "the school lowers a level: nobody is written to about old records" "0 yes" "$(nobody 7)"
  change "UPDATE gibbonSetting SET value='$(day 3) 1/${levels#*/}' WHERE scope='Clouve'; DELETE FROM gibbonBehaviourLetter"; letters 8; is "a restore that brings back an older mark and no letters: nobody is written to again" "0 yes" "$(nobody 8)"

  echo "Gibbon's own faults, on a site that already runs this Gibbon (gibbon-repairs.sh)"
  # The site's files as Gibbon ships them, one of them with a change of the school's.
  docker exec -i "$A" bash -s <<'IN'
eval "$(sed -n '/^REPAIRS=(/,/^)/p' /clouve/gibbon/installer/gibbon-repairs.sh)"
cd /var/www/html || exit
for ((i = ${#REPAIRS[@]} - 3; i >= 0; i -= 3)); do
  T_FROM="${REPAIRS[i + 2]}" T_TO="${REPAIRS[i + 1]}" php -n -r 'file_put_contents($argv[1], str_replace(getenv("T_FROM"), getenv("T_TO"), file_get_contents($argv[1])));' "${REPAIRS[i]}"
done
IN
  is "undoing the repairs gives Gibbon's own files" ok "$(docker exec -w /var/www/html "$A" sha256sum --status -c /clouve/gibbon/repairs.sums && echo ok)"
  docker exec "$A" sh -c 'echo "// ours" >> /var/www/html/modules/Attendance/src/AttendanceView.php; md5sum < /var/www/html/modules/Attendance/src/AttendanceView.php > /tmp/ours'
  docker restart "$A" > /dev/null; apache_ready "$A" 300 || no "the site starts again" "" "$(docker logs --tail 5 "$A" 2>&1)"
  same() { docker exec "$A" sh -c 'cmp -s "/var/www/html/$1" "/clouve/$GIBBON_PATH/$1" && stat -c %U "/var/www/html/$1"' sh "$1"; }
  is "a start repairs the two that are Gibbon's own" "www-data www-data" "$(same cli/schoolAdmin_tutorDailyEmailSummary.php) $(same cli/attendance_weeklySummaryEmail.php)"
  is "... and leaves the one the school changed" ok "$(docker exec "$A" sh -c '[ "$(md5sum < /var/www/html/modules/Attendance/src/AttendanceView.php)" = "$(cat /tmp/ours)" ] && echo ok')"
  is "... and the next first tick knows that the container has just started" gone "$(docker exec "$A" sh -c 'ls /run/gibbon-cron.* > /dev/null 2>&1 || echo gone')"
  docker exec "$A" sh -c 'cp "/clouve/$GIBBON_PATH/modules/Attendance/src/AttendanceView.php" /var/www/html/modules/Attendance/src/AttendanceView.php'
  change "UPDATE gibbonSetting SET value='Sunday' WHERE name='firstDayOfTheWeek'; DELETE FROM gibbonNotification"
  do_task attendance_weeklySummaryEmail; one "SELECT text FROM gibbonNotification; SELECT actionLink FROM gibbonNotification" > "$TMP/weekly"
  is "the weekly attendance summary has the week's 40 absences where the week starts on Sunday (D504-52)" 40 "$(grep -oE 'gibbonPersonID=[0-9]+' "$TMP/weekly" | sort -u | wc -l)"
  is "... and its link has both dates" yes "$(grep -qE 'dateStart=[^&]+&(amp;)?dateEnd=' "$TMP/weekly" && echo yes)"
  [ "$bad" -eq 0 ] || FAILED=1
fi
[ "$FAILED" -eq 0 ] || { echo; echo "Gibbon scheduled-task checks failed."; exit 1; }
echo; echo "Gibbon scheduled-task checks passed."
