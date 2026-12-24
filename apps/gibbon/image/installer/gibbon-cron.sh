#!/bin/bash
# Gibbon's scheduled tasks: the runner that cron starts, and the commands that show and change them.
#
#   gibbon-cron.sh             one tick: starts what is due (/etc/cron.d/gibbon-cron, every minute)
#   gibbon-cron.sh status      each task: when it runs, whether it is on, and its last run
#   gibbon-cron.sh waiting     the tasks that wait for the school's yes, and what each would do today
#   gibbon-cron.sh on TASK     the school's yes: the task runs from its next day (a weekly one, its next week)
#   gibbon-cron.sh off TASK    stops a task, one that has no switch in Gibbon too
#   gibbon-cron.sh moved       on a copy that replaces the site it was copied from: takes over that site's choices
#
# Gibbon has no dispatcher of its own: its cli/ folder has one PHP script for each task, and its documentation asks for
# a crontab line for each. The table below has the ones that run by themselves. system_backgroundProcessor.php isn't
# in it: Gibbon starts that one, with arguments.
#
# The rules (release 5.0.4, D504-33, D504-45 and D504-47):
#   - By itself a task starts only when the school can turn it off in Gibbon, when it writes only to staff who asked
#     for it, or when it is one of the parents' two summaries, which always ran. Every other task waits for the
#     school's yes, on every site: it changes accounts, deletes, or writes to people and has no switch.
#   - A task runs once a day from its hour, or once a week on the last school day of the week (gibbonDaysOfWeek; Friday
#     when that can't be read), in the site's own time zone (Gibbon's setting).
#   - A task that writes to people never writes twice. When the container starts after its hour, it counts as run that
#     day, or that week, whatever its record says: an Upgrade, a moved pod and a restore look the same from here, and in
#     each the mails may have gone. The same with no record on the volume. It never starts after 8 PM.
#   - A task that writes to the admin alone runs when the container is back, the same day.
#   - A copy of a site waits with every task until each is turned on there: it has its source's people, and its mail
#     server. A copy is known by its namespace, the first search domain in /etc/resolv.conf, which isn't the one kept
#     beside the records. A Compose site has none, and is never taken for a copy. Nor is a copy whose source had no name
#     kept yet: one made before the source first ran this image.
#   - A failed task isn't recorded as done. One that writes to the admin alone is tried again after 1 hour, then after
#     6, then the next day. One that writes to people may have written to some of them, so it waits for its next day.
#   - One runner works at a time: a task can take longer than the minute until the next tick.
#
# The records are root's, in the install gate's folder on the site's volume (.clouve-state): task-<name> has the day
# and the result, choice-<name> has on or off and the namespace it was made in, tasks-site has the site's namespace. The
# output and a line for each start and end go to /var/log/gibbon-cron.log, where the Gibbon skill reads them.

set -u

GIBBON_PATH="/var/www/html"
LOG_FILE="/var/log/gibbon-cron.log"
RUN_DIR="/run"
here="$(dirname -- "${BASH_SOURCE[0]}")"

# as_site_user: runs a command as www-data with none of the start's passwords (site-user.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=site-user.sh
. "$here/site-user.sh"
# _gate_make and _gate_in: root's folder on the volume, never through a link (install-gate.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$here/install-gate.sh"
GATE_TOP="$GIBBON_PATH"

# task  hour  days(daily|weekly)  who it writes to(people|admin)  start(self|yes)
TASKS="
userAdmin_statusCheckAndFix              01 daily  admin  yes
userAdmin_removeStaleNotifications       01 daily  admin  yes
behaviour_lettersNegative                07 daily  people self
behaviour_lettersPositive                07 daily  people self
library_overdueNotification              07 daily  people yes
finance_studentPettyCashNotification     07 daily  people yes
finance_staffPettyCashNotification       07 daily  people yes
staff_FirstAidExpiryNotification         07 daily  people self
attendance_dailyIncompleteEmail          10 daily  people self
attendance_dailyIncompleteEmail_byClass  10 daily  people self
behaviour_dailySummaryEmail              16 daily  people self
schoolAdmin_parentDailyEmailSummary      16 daily  people self
schoolAdmin_tutorDailyEmailSummary       16 daily  people yes
attendance_weeklySummaryEmail            16 weekly people self
schoolAdmin_parentWeeklyEmailSummary     16 weekly people self
"
LAST_HOUR=20       # a task that writes to people doesn't start from this hour on
TIME_LIMIT=10800   # seconds until a task that hangs is ended

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE"; }

# say_once KEY LINE: logs LINE, once until KEY is cleared (a tick comes every minute). say_over KEY clears it.
say_once() {
  [ "$(cat "$RUN_DIR/gibbon-cron.said-$1" 2> /dev/null)" = "$2" ] && return 0
  log "$2"
  printf '%s\n' "$2" > "$RUN_DIR/gibbon-cron.said-$1"
}
say_over() { rm -f -- "$RUN_DIR/gibbon-cron.said-$1"; }

# ask WORD...: gibbon-tasks.php's answer, the part of its last line after "answer ". Status 1 when it gives none:
# Gibbon prints an error page and exits 0 when its database doesn't answer.
ask() {
  local out
  out="$(cd "$GIBBON_PATH/cli" 2> /dev/null && as_site_user timeout -k 10 300 /usr/local/bin/php "$here/gibbon-tasks.php" "$@" 2> /dev/null)" || return 1
  out="$(tail -n 1 <<< "$out")"
  [ "${out#answer }" != "$out" ] && printf '%s\n' "${out#answer }"
}

# clock: sets DAY (2026-12-23), TIME (16:05), ZONE (the site's time zone), WEEKDAY (Friday: the last school day of the
# week), WEEKLY (the date of the next one, today included) and WEEK (the last school day of the week that counts as run
# when nothing says that a weekly task did: this week's, and at a weekend the one that has just ended).
# GIBBON_CRON_NOW="2026-12-25 16:00" stands in for the day and the time in the tests and in a rig check.
clock() {
  local now last off since
  now="$(ask clock)"
  [[ "$now" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})\ ([0-9]{2}:[0-9]{2})\ ([1-7])\ ([0-6])\ ([A-Za-z0-9_/+-]+)$ ]] || return 1
  DAY="${BASH_REMATCH[1]}" TIME="${BASH_REMATCH[2]}" last="${BASH_REMATCH[3]}" off="${BASH_REMATCH[4]}" ZONE="${BASH_REMATCH[5]}"
  [ -z "${GIBBON_CRON_NOW:-}" ] || DAY="${GIBBON_CRON_NOW% *}" TIME="${GIBBON_CRON_NOW#* }"
  since=$((($(date -d "$DAY" +%u) - last + 7) % 7))
  WEEKLY="$(day_on "$DAY" $(((7 - since) % 7)))"
  WEEK="$WEEKLY"
  [ "$since" -gt "$off" ] || WEEK="$(day_on "$DAY" "-$since")"
  WEEKDAY="$(LC_ALL=C date -d "$WEEKLY" +%A)"
}
day_on() { date -d "$1 $2 days" +%F; }

# record NAME [TEXT]: with TEXT, writes S/NAME (root's, mode 600); without, prints what is in it.
record() {
  if [ $# -gt 1 ]; then
    printf '%s\n' "$2" | _gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_write_here "$1"
  else
    _gate_in "$GATE_TOP/$GATE_STATE_NAME" _gate_read_here "$1" 2> /dev/null
  fi
}

# where_am_i: sets NAMESPACE (empty outside Kubernetes), SOURCE (the namespace kept with the records) and COPY (1 when
# this site is a copy of the one that made them). With KEEP, keeps the name when none is kept yet.
where_am_i() {
  local first
  first="$(awk '$1 == "search" { d = $2 } END { print d }' /etc/resolv.conf 2> /dev/null)"
  NAMESPACE="" COPY=0
  [[ ! "$first" =~ ^([a-z0-9-]+)\.svc\. ]] || NAMESPACE="${BASH_REMATCH[1]}"
  SOURCE="$(record tasks-site)"
  if [ -z "$SOURCE" ]; then
    [ -z "$NAMESPACE" ] || [ "${1:-}" != KEEP ] || record tasks-site "$NAMESPACE"
  elif [ -n "$NAMESPACE" ] && [ "$NAMESPACE" != "$SOURCE" ]; then
    COPY=1
  fi
}
# state_of NAME START: on, off or waits. On a copy only a choice made there counts.
state_of() {
  local c ns
  read -r c ns _ <<< "$(record "choice-$1")"
  if [ -n "$c" ] && { [ "$COPY" -eq 0 ] || [ "$ns" = "$NAMESPACE" ]; }; then echo "$c"
  elif [ "$COPY" -eq 0 ] && [ "$2" = self ]; then echo on
  else echo waits; fi
}
choose_now() { record "choice-$1" "$2 ${NAMESPACE:--} $(date -u +%F)"; }
# counted DAYS: the day up to which a task counts as run when nothing says that it did.
counted() { if [ "$1" = weekly ]; then echo "$WEEK"; else echo "$DAY"; fi; }
label() { case "$1" in 01) echo "1 AM" ;; 07) echo "7 AM" ;; 10) echo "10 AM" ;; 16) echo "4 PM" ;; esac; }
when() { if [ "$2" = weekly ]; then echo "$WEEKDAY at $(label "$1")"; else echo "daily at $(label "$1")"; fi; }

# Four tasks have a switch of their own in Gibbon, and do nothing while it is off. switch_page TASK: the page it is on.
# read_switches: sets OFF_THERE, the tasks whose switch is off (none when no switch is), or nothing when they can't be read.
switch_page() { case "$1" in behaviour_letters*) echo "Behaviour Settings" ;; attendance_dailyIncomplete*) echo "Attendance Settings" ;; esac; }
read_switches() { OFF_THERE="$(ask switched-off)" || OFF_THERE=""; }
off_there() { [[ " $OFF_THERE " == *" $1 "* ]]; }

# words COUNT ONE MANY: the words that go with a count: ONE after 1, MANY after any other.
words() { if [ "$1" -eq 1 ]; then echo "$2"; else echo "$3"; fi; }

# would TASK: sets WOULD, what the task would do today in words, by Gibbon's own rules; status 1 when it can't be told.
would() {
  local n
  case "$1" in
    attendance_dailyIncomplete*)
      if off_there "$1"; then WOULD="this reminder is off in Gibbon's Attendance Settings, so it would write to nobody"; return; fi ;;
  esac
  case "$1" in
    attendance_dailyIncompleteEmail) WOULD="it would write to the tutors whose attendance is missing" ; return ;;
    attendance_dailyIncompleteEmail_byClass) WOULD="it would write to the class teachers whose attendance is missing"; return ;;
    behaviour_dailySummaryEmail | attendance_weeklySummaryEmail | staff_FirstAidExpiryNotification) WOULD="it would write to the staff who asked for it"; return ;;
  esac
  read -r -a n <<< "$(ask count "$1")"
  [[ ${#n[@]} -gt 0 && "${n[*]}" =~ ^[0-9\ ]+$ ]] || return 1
  case "$1:${#n[@]}" in
    userAdmin_statusCheckAndFix:7)
      WOULD="it would set ${n[0]} $(words "${n[0]}" student students), ${n[1]} $(words "${n[1]}" "staff member" staff) and ${n[2]} $(words "${n[2]}" parent parents) to Left, so they can't sign in: their end date has passed, or the parent has no active child. It would set ${n[3]} $(words "${n[3]}" person people) to Full, because their start date has come"
      [ "${n[4]}" -eq 0 ] || WOULD="$WOULD. The site's administrator is one of those set to Left"
      [ "${n[5]}" -eq 0 ] || WOULD="$WOULD. This is an Education Kit, so the students and staff set to Left can't sign in to Moodle either"
      [ "${n[6]}" -eq 0 ] || WOULD="$WOULD. Until it runs, ${n[6]} $(words "${n[6]}" person people) whose end date has passed can still sign in" ;;
    userAdmin_removeStaleNotifications:2) WOULD="it would delete ${n[0]} $(words "${n[0]}" notice notices) older than 3 months for good, ${n[1]} $(words "${n[0]}" unread "of them unread")" ;;
    library_overdueNotification:2) WOULD="it would write to ${n[0]} $(words "${n[0]}" person people) about ${n[1]} overdue library $(words "${n[1]}" "item, every day until it is" "items, every day until they are") back, weekends too" ;;
    finance_studentPettyCashNotification:2) WOULD="it would write to ${n[0]} $(words "${n[0]}" parent parents) about petty cash that ${n[1]} $(words "${n[1]}" "student owes" "students owe"), every day until it is paid, weekends too" ;;
    finance_staffPettyCashNotification:1) WOULD="it would write to ${n[0]} $(words "${n[0]}" "staff member" staff) about petty cash they owe, every day until it is paid, weekends too" ;;
    schoolAdmin_tutorDailyEmailSummary:1) WOULD="it would write to ${n[0]} $(words "${n[0]}" "tutor or head of year" "tutors and heads of year") each school day, about the day's attendance" ;;
    schoolAdmin_parentDailyEmailSummary:2) WOULD="it would write to ${n[0]} $(words "${n[0]}" parent parents) of ${n[1]} $(words "${n[1]}" family families) each school day, about the day's attendance" ;;
    schoolAdmin_parentWeeklyEmailSummary:2) WOULD="it would write to ${n[0]} $(words "${n[0]}" parent parents) of ${n[1]} $(words "${n[1]}" family families) each week, with a summary for each of their children" ;;
    behaviour_letters*:3)
      if [ "${n[0]}" -eq 0 ]; then WOULD="these letters are off in Gibbon's Behaviour Settings, so it would write to no parent"
      else WOULD="it would write to nobody about old records. ${n[1]} $(words "${n[1]}" "student is" "students are") at a level or one record from it, so their ${n[2]} $(words "${n[2]}" parent parents) can get a letter after the student's next record"; fi ;;
    *) return 1 ;;
  esac
}

# run_task NAME WHO DAYS TRIES: runs a task that is due and records the result.
run_task() {
  local task="$1" who="$2" tries="$4" done_day out rc=0 what=""
  done_day="$(counted "$3")"
  log "========================================"
  log "Gibbon Cron Started: $task"
  RAN=1
  # Recorded before it starts: a container that ends in the middle doesn't write to the same people again.
  if [ "$who" = people ] && ! record "task-$task" "$done_day started"; then
    log "Gibbon Cron Failed: $task (its record can't be written, so it wasn't started)"
    return
  fi
  case "$task" in
    behaviour_letters*)
      if ! ask starting-line "${task#behaviour_letters}" "$DAY" > /dev/null; then
        record "task-$task" "$done_day failed"
        log "Gibbon Cron Failed: $task (its starting line can't be set, so it wasn't started)"
        return
      fi ;;
  esac
  out="$(mktemp)" || return
  # Gibbon's scripts look for Gibbon in the folder they are started from (getcwd), so that is cli/. PHP runs as
  # www-data, as Apache does: the cache files that Twig makes under uploads/cache would be root's otherwise, and
  # Apache would answer 500 because it can't write there. setpriv, in as_site_user, is on cron's PATH (/usr/bin:/bin);
  # php is not. The lock (9) stays with the runner.
  (cd "$GIBBON_PATH/cli" && as_site_user timeout -k 60 "$TIME_LIMIT" /usr/local/bin/php "$task.php") > "$out" 2>&1 9>&- || rc=$?
  cat "$out" >> "$LOG_FILE"
  [ -z "$(tail -c 1 "$out")" ] || echo >> "$LOG_FILE"
  if [ "$rc" -ne 0 ]; then
    what="exit $rc"
  elif grep -qi '<!DOCTYPE html' "$out"; then
    what="exit 0, but it printed Gibbon's error page"
  fi
  rm -f -- "$out"
  if [ -z "$what" ]; then
    record "task-$task" "$done_day ok"
    log "Gibbon Cron Completed: $task"
  elif [ "$who" = people ]; then
    record "task-$task" "$done_day failed"
    log "Gibbon Cron Failed: $task ($what). It writes to people, so it waits for its next day"
  else
    retry "$task" "$tries" "$what"
  fi
}

# retry NAME TRIES WHAT: records a failed task of upkeep, with the time it is tried again.
retry() {
  local next
  case "$2" in 0) next=1 ;; 1) next=6 ;; *) next=24 ;; esac
  next=$((10#${TIME%:*} + next))
  if [ "$next" -lt 24 ]; then
    next="$(printf '%02d' "$next"):${TIME#*:}"
    record "task-$1" "$DAY retry $next $(($2 + 1))"
    log "Gibbon Cron Failed: $1 ($3). It is tried again at $next in the site's time zone"
  else
    record "task-$1" "$DAY failed"
    log "Gibbon Cron Failed: $1 ($3). It is tried again tomorrow"
  fi
}

# consider NAME HOUR DAYS WHO START: starts the task when it is due.
consider() {
  local task="$1" day result at tries latest
  [ -f "$GIBBON_PATH/cli/$task.php" ] && [ "$(state_of "$task" "$5")" = on ] || return
  read -r day result at tries <<< "$(record "task-$task")"
  # A record from further ahead than a move of the time zone or a week explains came from a wrong clock, and would stop
  # the task until its day.
  latest="$(day_on "$DAY" 1)"
  [ "$3" = daily ] || latest="$(day_on "$DAY" 7)"
  if { [ -z "$day" ] && [ "$4" = people ]; } || [[ "$day" > "$latest" ]]; then
    record "task-$task" "$(counted "$3") counted"
    return
  fi
  [[ ! "$TIME" < "$2:00" ]] || return
  [ "$3" = daily ] || [ "$DAY" = "$WEEKLY" ] || return
  [ "$4" = admin ] || [[ "$TIME" < "$LAST_HOUR:00" ]] || return
  if [ "$result" = retry ] && [ "$day" = "$DAY" ]; then
    [[ ! "$TIME" < "$at" ]] || return
  else
    tries=0
    # A school that moves its last school day by a day or two gets no second weekly mail in the same week.
    [ "$3" = daily ] || latest="$(day_on "$DAY" -3)"
    [ "$3" = weekly ] || latest="$DAY"
    [[ "$day" < "$latest" ]] || return
  fi
  run_task "$task" "$4" "$3" "$tries"
}

# first_tick: the container has just started. A task that writes to people and whose hour has passed counts as run. Status
# 1 when that can't be recorded: the records may be from before a restore, so nothing starts until it is.
first_tick() {
  local task hour days who start day names="" rc=0
  while read -r task hour days who start; do
    [ "$who" = people ] && [ "$(state_of "$task" "$start")" = on ] || continue
    [ "$days" = daily ] || [ "$DAY" = "$WEEKLY" ] || continue
    [[ ! "$TIME" < "$hour:00" ]] || continue
    read -r day _ <<< "$(record "task-$task")"
    [[ "$day" < "$DAY" ]] || continue
    if record "task-$task" "$DAY counted"; then names="$names${names:+, }$task"; else rc=1; fi
  done <<< "$TASKS"
  [ -z "$names" ] || log "Gibbon Cron Skipped: the container started after the hour of these tasks, so they count as run and nobody gets a second mail: $names"
  return "$rc"
}

tick() {
  local task hour days who start
  touch "$LOG_FILE"
  exec 9> "$RUN_DIR/gibbon-cron.lock"
  flock -n 9 || exit 0
  # Gibbon's own Core::isInstalled() takes a config.php that isn't empty for an installed Gibbon.
  if [ ! -s "$GIBBON_PATH/config.php" ]; then
    log "Gibbon not yet installed ($GIBBON_PATH/config.php missing or empty). Skipping tick."
    exit 0
  fi
  if ! _gate_make > /dev/null 2>&1; then
    say_once state "No task starts: $GATE_TOP/$GATE_STATE_NAME, where the runs are recorded, isn't root's folder. The container's next start repairs it"
    exit 0
  fi
  say_over state
  if ! clock; then
    say_once clock "No task starts: Gibbon doesn't give the time, so its database may be down"
    exit 0
  fi
  say_over clock
  where_am_i KEEP
  if [ "$COPY" -eq 1 ]; then
    say_once copy "No task starts by itself: this site is a copy of $SOURCE and has its people. Each task waits until it is turned on here ($0 on TASK)"
  fi
  if [ ! -e "$RUN_DIR/gibbon-cron.ticked" ]; then
    if ! first_tick; then
      say_once records "No task starts yet: the records on the site's volume can't be written. It may be full"
      exit 0
    fi
    say_over records
    : > "$RUN_DIR/gibbon-cron.ticked"
  fi
  while read -r task hour days who start; do
    [ -n "$task" ] || continue
    RAN=0
    consider "$task" "$hour" "$days" "$who" "$start"
    # A task can take hours: the next one is judged by the time it starts at.
    [ "$RAN" -eq 0 ] || clock || break
  done <<< "$TASKS"
}

# need_site: the commands stop here when the site can't answer them.
need_site() {
  if [ "$(id -u)" -ne 0 ]; then echo "Run this as root (sudo). Nothing was done" >&2; exit 1; fi
  if [ ! -s "$GIBBON_PATH/config.php" ] || ! _gate_make > /dev/null 2>&1 || ! clock; then
    echo "Gibbon doesn't answer, so nothing was done" >&2
    exit 1
  fi
  where_am_i
}

row_of() { awk -v t="$1" '$1 == t' <<< "$TASKS"; }
zone_line() {
  case "$ZONE" in
    # What a site has when nobody chose: time-zone.php's default, and what a browser that hides its zone gives.
    America/Los_Angeles | UTC) echo "The site's time zone is $ZONE, where it is $TIME now. A site has it when nobody chose one. If the school is somewhere else, its scheduled mail goes out at the wrong hour: an administrator changes it in Gibbon, under Admin, System Admin, System Settings" ;;
    *) echo "The site's time zone is $ZONE, where it is $TIME now" ;;
  esac
}
mail_line() {
  case "$(ask mail)" in
    on) echo "The site has its own mail server, so what these tasks write reaches people" ;;
    off) echo "The site has no mail server of its own, so people see what these tasks write only in Gibbon. That changes on the day the school sets one" ;;
  esac
}

status() {
  local task hour days who start day result at state page
  need_site
  read_switches
  zone_line
  copy_line
  while read -r task hour days who start; do
    [ -n "$task" ] || continue
    state="$(state_of "$task" "$start")"
    page="$(switch_page "$task")"
    if [ "$state" = on ] && off_there "$task"; then
      printf '%-40s %-19s %s\n' "$task" "$(when "$hour" "$days")" "off in Gibbon's $page"
      continue
    fi
    [ "$state" != on ] || [ -z "$page" ] || [ -n "$OFF_THERE" ] || state="on (its switch in Gibbon's $page can't be read now)"
    [ "$state" != waits ] || state="waits for the school's yes"
    read -r day result at _ <<< "$(record "task-$task")"
    case "$result" in
      ok) result="last run $day" ;;
      counted) result="no run yet; it can run after $day" ;;
      started) result="started $day and didn't end" ;;
      failed) result="failed $day" ;;
      retry) result="failed $day, tried again at $at" ;;
      *) result="no run yet" ;;
    esac
    printf '%-40s %-19s %s; %s\n' "$task" "$(when "$hour" "$days")" "$state" "$result"
  done <<< "$TASKS"
}

copy_line() { [ "$COPY" -eq 0 ] || echo "This site is a copy of $SOURCE and has its people, so every scheduled task waits here until it is turned on"; }

waiting() {
  local task hour days who start
  need_site
  read_switches
  zone_line
  mail_line
  copy_line
  while read -r task hour days who start; do
    [ -n "$task" ] && [ "$(state_of "$task" "$start")" = waits ] || continue
    would "$task" || WOULD="what it would do today can't be counted"
    printf '%s, %s: %s\n' "$task" "$(when "$hour" "$days")" "$WOULD"
  done <<< "$TASKS"
}

# choose on|off TASK
choose() {
  local task hour days who start now too=""
  read -r task hour days who start <<< "$(row_of "$2")"
  if [ -z "$task" ]; then
    echo "There is no scheduled task named $2, so nothing was changed. $0 status lists them" >&2
    exit 64
  fi
  need_site
  if [ "$1" = on ]; then
    read_switches
    ! off_there "$task" || too=". It writes to nobody until it is turned on in Gibbon's $(switch_page "$task") too"
  fi
  now="$(state_of "$task" "$start")"
  if [ "$now" = "$1" ]; then echo "$task is already $1$too"; exit 0; fi
  # Turned on, it counts as run today (or this week), so it never starts in the middle of a day.
  if { [ "$1" = off ] || record "task-$task" "$(counted "$days") counted"; } && choose_now "$task" "$1"; then
    if [ "$1" = off ]; then
      echo "$task is off"
    elif [ "$days" = weekly ]; then
      echo "$task is on. It runs on ${WEEKDAY}s at $(label "$hour") in $ZONE, where it is $TIME now, from $(day_on "$WEEK" 7)"
    else
      echo "$task is on. It runs daily at $(label "$hour") in $ZONE, where it is $TIME now, from tomorrow$too"
    fi
  else
    echo "$task wasn't changed: its record on the site's volume can't be written" >&2
    exit 1
  fi
}

# moved: this copy replaces the site it was copied from. That site's choices count here from now on, and so do its
# tasks that need none. Each task counts as run today (or this week). The site's name is written last: until then this
# is still a copy.
moved() {
  local task hour days who start chosen
  need_site
  if [ "$COPY" -eq 0 ]; then echo "This site isn't a copy, so nothing was changed"; exit 0; fi
  while read -r task hour days who start; do
    [ -n "$task" ] || continue
    read -r chosen _ <<< "$(record "choice-$task")"
    if ! record "task-$task" "$(counted "$days") counted" || { [ -n "$chosen" ] && ! choose_now "$task" "$chosen"; }; then
      echo "The choices weren't taken over: the records on the site's volume can't be written. Nothing runs yet" >&2
      exit 1
    fi
  done <<< "$TASKS"
  record tasks-site "$NAMESPACE" || exit 1
  echo "This site takes over the scheduled tasks of $SOURCE, from tomorrow. If $SOURCE still runs, turn them off there, or people get every mail twice"
  status
}

usage() { echo "Usage: gibbon-cron.sh [status | waiting | on TASK | off TASK | moved]"; }

case "$#:${1:-}" in
  0:) tick ;;
  1:status) status ;;
  1:waiting) waiting ;;
  1:moved) moved ;;
  2:on | 2:off) choose "$1" "$2" ;;
  1:-h | 1:--help) usage ;;
  *) echo "ERROR: gibbon-cron.sh doesn't take these arguments, so nothing was done" >&2; usage >&2; exit 64 ;;
esac
