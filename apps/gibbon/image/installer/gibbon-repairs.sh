#!/bin/bash
# Repairs five lines of Gibbon 30.0.01's own code that stop or spoil its scheduled tasks (release 5.0.4, D504-33 and
# D504-52).
#
#   gibbon-repairs.sh --build PACKAGE SUMS   when the image is built: changes the lines in the image's copy of Gibbon,
#                                            and writes the sha256 of each file as Gibbon ships it to SUMS. The build
#                                            fails when a line isn't there exactly once, so a new Gibbon version makes
#                                            whoever builds it look at this list.
#   gibbon-repairs.sh PACKAGE SITE SUMS      at each start: puts the image's file on the site where the site's file is
#                                            still the one Gibbon ships. A file that the school changed, or another
#                                            version's, is left alone.
#
# The site's copy is on its volume, and only an install or an upgrade copies the image's code there, so a line that is
# changed in the image alone never reaches a site already on this version.
set -uo pipefail
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/root-paths.sh"

# file, the line's text as Gibbon ships it, and what it becomes
REPAIRS=(
  # The tutors' daily summary: array_filter() on a query's result, not on its rows, ends the task (exit 255) at the
  # first form group. Not fixed in Gibbon 31.0.00.
  cli/schoolAdmin_tutorDailyEmailSummary.php
  '$tutors = $formGroupGateway->selectTutorsByFormGroup($gibbonFormGroupID);'
  '$tutors = $formGroupGateway->selectTutorsByFormGroup($gibbonFormGroupID)->fetchAll();'
  # The weekly attendance summary: nobody is signed in on the command line, so the roles are null and array_column()
  # ends the task. Not fixed in Gibbon 31.0.00.
  modules/Attendance/src/AttendanceView.php
  "array_column(\$session->get('gibbonRoleIDAll'), 0)"
  "array_column(\$session->get('gibbonRoleIDAll') ?? [], 0)"
  # The same task: array_reduce() passes no reference, so PHP writes a warning to the log for each attendance record.
  cli/attendance_weeklySummaryEmail.php
  'function ($carry, &$item) use (&$fields)'
  'function ($carry, $item) use (&$fields)'
  # The same task: PHP's "Sunday this week" is the coming Sunday, so where the week starts on Saturday or Sunday the
  # summary's days ended before they started, and it was always empty. Not fixed in Gibbon 31.0.00.
  cli/attendance_weeklySummaryEmail.php
  '$dateStart->modify("$firstDayOfTheWeek this week");'
  '$dateStart->modify("tomorrow")->modify("last $firstDayOfTheWeek");'
  # The same task: the link in its notice ran the two dates together.
  cli/attendance_weeklySummaryEmail.php
  ".'dateEnd='."
  ".'&dateEnd='."
)

_sum_here() {
  [[ -f "$1" && ! -L "$1" ]] || return 1
  dd if="$1" iflag=nofollow,nonblock bs=1M count=1 status=none 2> /dev/null | sha256sum | cut -d' ' -f1
}

if [ "${1:-}" = --build ] && [ $# -eq 3 ]; then
  : > "$3" || exit 1
  for ((i = 0; i < ${#REPAIRS[@]}; i += 3)); do
    file="$2/${REPAIRS[i]}"
    if [ "$(grep -cF -- "${REPAIRS[i + 1]}" "$file")" != 1 ]; then
      echo "gibbon-repairs.sh: ${REPAIRS[i]} doesn't have this line once: ${REPAIRS[i + 1]}" >&2
      echo "This Gibbon isn't the one these repairs were made for. Look at each repair again: drop it when Gibbon has its own." >&2
      exit 1
    fi
    # A file with more than one repair: the sum is the one from before the first.
    grep -qF -- "  ${REPAIRS[i]}" "$3" || printf '%s  %s\n' "$(_sum_here "$file")" "${REPAIRS[i]}" >> "$3"
    T_FROM="${REPAIRS[i + 1]}" T_TO="${REPAIRS[i + 2]}" php -n -r 'file_put_contents($argv[1],
      str_replace(getenv("T_FROM"), getenv("T_TO"), file_get_contents($argv[1])));' "$file" || exit 1
    grep -qF -- "${REPAIRS[i + 2]}" "$file" && php -n -l "$file" > /dev/null || exit 1
  done
elif [ $# -eq 3 ]; then
  while read -r sum path; do
    [ "$(in_folder "$(dirname -- "$2/$path")" _sum_here "${path##*/}")" = "$sum" ] || continue
    if safe_put "$2/$path" < "$1/$path"; then
      echo "Repaired a fault of Gibbon's own in $path"
    else
      echo "⚠ Warning: a fault of Gibbon's own in $path isn't repaired, so a scheduled task may fail" >&2
    fi
  done < "$3"
else
  echo "Usage: gibbon-repairs.sh --build PACKAGE SUMS | PACKAGE SITE SUMS" >&2
  exit 64
fi
