<?php
// php -n -- <Moodle's folder> < random-fields.php: one line for each scheduled task whose own schedule leaves a field to
// chance ('R' in its component's db/tasks.php): the class, a tab, and those fields. Every site draws its own times for
// them, so make.sh marks these fields in the ready-made database. It reads the code alone.
$out = [];
$files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($argv[1] . '/public', FilesystemIterator::SKIP_DOTS));
defined('MOODLE_INTERNAL') || define('MOODLE_INTERNAL', true);
$read = function (string $file): array {
    $tasks = [];
    include($file);
    return $tasks;
};
foreach (new RegexIterator($files, '~/db/tasks\.php$~') as $file) {
    foreach ($read($file->getPathname()) as $task) {
        $fields = array_keys(array_filter(array_intersect_key($task, ['minute' => 1, 'hour' => 1, 'dayofweek' => 1]), fn($v) => $v === 'R'));
        if ($fields) {
            $out['\\' . ltrim($task['classname'], '\\')] = implode(',', $fields);
        }
    }
}
ksort($out);
foreach ($out as $class => $fields) {
    echo $class, "\t", $fields, "\n";
}
