<?php
// The names a new Moodle gets from the launch form (release 5.0.6): the site's short name (MOODLE_SHORTNAME) and the
// admin's full name (MOODLE_FULLNAME). install.sh runs it once, for a site's first install (tests/moodle-names.test.sh).
//   php -n site-names.php short           prints the short name, for install.php's --shortname.
//   php site-names.php admin <Moodle>     sets the admin's name, as www-data, right after install.php, which has no
//                                         option for it. The name comes from the environment and never goes on a
//                                         command line, and an error never shows it.
// Loading the file from another script only defines the two functions.

// Spaces and line breaks around the text go, and one space stays between words. Bytes that aren't UTF-8 become "?".
function moodle_tidy_name(string $typed): string {
    return trim((string) preg_replace('/[\s\p{Z}]+/u', ' ', mb_scrub($typed, 'UTF-8')));
}

// The short name, or the site's name where none was typed. Tags go, because Moodle's own form refuses a short name that
// has one. install.php takes "0" for nothing and would stop. Moodle's column holds 255 characters, and a longer value
// would stop the install. So would an empty one: a site's name of spaces or tags alone stays as it is.
function moodle_short_name(string $short, string $site): string {
    $short = moodle_tidy_name(strip_tags($short));
    $name = $short !== '' && $short !== '0' ? $short : moodle_tidy_name(strip_tags($site));
    return $name === '' ? mb_substr($site, 0, 255, 'UTF-8') : rtrim(mb_substr($name, 0, 255, 'UTF-8'));
}

// The full name split at its last space. One word is the first name, and the last name isn't in the list, so it stays
// Moodle's own ("User"); with nothing typed the list is empty. Moodle's columns hold 100 characters each.
function moodle_admin_names(string $full): array {
    $words = explode(' ', moodle_tidy_name($full));
    $last = count($words) > 1 ? array_pop($words) : '';
    return array_filter(array_map(fn($name) => rtrim(mb_substr($name, 0, 100, 'UTF-8')),
        ['firstname' => implode(' ', $words), 'lastname' => $last]), fn($name) => $name !== '');
}

if (realpath($_SERVER['SCRIPT_FILENAME'] ?? '') !== __FILE__) {
    return;
}
if (($argv[1] ?? '') === 'short') {
    echo moodle_short_name((string) getenv('MOODLE_SHORTNAME'), (string) getenv('MOODLE_SITE_NAME')), "\n";
} else if (($argv[1] ?? '') === 'admin' && moodle_admin_names((string) getenv('MOODLE_FULLNAME'))) {
    define('CLI_SCRIPT', true);
    try {
        require($argv[2] . '/config.php');
        // Moodle's profile form takes tags out of a name, and its pages count on that.
        $names = moodle_admin_names(clean_param((string) getenv('MOODLE_FULLNAME'), PARAM_NOTAGS));
        if ($names) {
            $DB->update_record('user', (object) (['id' => get_admin()->id] + $names));
        }
    } catch (Throwable $e) {
        fwrite(STDERR, get_class($e) . " while the admin's name was set\n"); // its message can hold the name
        exit(1);
    }
}
