<?php
// php moodle-ready-tasks.php <Moodle's folder> <from> <until>: checks every scheduled task of a site that was just
// installed against its code (tests/moodle-ready-db.test.sh). A field that the component leaves to chance ('R') holds one
// number in its range; every other field holds the component's own value; the first run is one that this schedule gives,
// reckoned in PHP's own time zone, as install.php does, from a second between <from> and <until>, when the site was installed.
// Prints one line for each task that is wrong, then "<tasks> <fields left to chance>" and the drawn numbers, in order.
define('CLI_SCRIPT', true);
require($argv[1] . '/config.php');
[$from, $until] = [(int) $argv[2], (int) $argv[3]];
$ranges = ['minute' => 59, 'hour' => 23, 'day_of_week' => 6];
$CFG->timezone = '99';
$drawn = [];
$count = 0;
foreach ($DB->get_fieldset_sql('SELECT DISTINCT component FROM {task_scheduled}') as $component) {
    foreach (\core\task\manager::load_default_scheduled_tasks_for_component($component, false) as $default) {
        $count++;
        $class = '\\' . ltrim(get_class($default), '\\');
        $task = \core\task\manager::get_scheduled_task($class);
        if (!$task) {
            echo "$class isn't there\n";
            continue;
        }
        foreach (['minute', 'hour', 'day', 'month', 'day_of_week'] as $field) {
            [$want, $got] = [(string) $default->{"get_$field"}(), (string) $task->{"get_$field"}()];
            $chance = $want === 'R' && isset($ranges[$field]); // Moodle takes an R in the other fields for a value, as it is
            $wrong = $chance ? !(preg_match('/^\d{1,2}$/', $got) && $got <= $ranges[$field]) : $got !== $want;
            if ($wrong) {
                echo "$class $field: $got, and its code says $want\n";
            }
            if ($chance) {
                $drawn[] = $got;
            }
        }
        // The first run follows the schedule: it is the next time from the install's first or last second, or from one between.
        [$first, $last, $next] = [$task->get_next_scheduled_time($from), $task->get_next_scheduled_time($until), $task->get_next_run_time()];
        if ($next < $first || $next > $last || $task->get_next_scheduled_time($next - 60) != $next) {
            echo "$class: its first run is $next, and its schedule gives $first to $last\n";
        }
        if ($task->is_customised() || $task->get_disabled() != $default->get_disabled()) {
            echo "$class: customised or disabled\n";
        }
    }
}
$there = $DB->count_records('task_scheduled');
echo $there === $count ? '' : "$there tasks are there, and the code has $count\n";
echo $count, ' ', count($drawn), ' ', implode(',', $drawn), "\n";
