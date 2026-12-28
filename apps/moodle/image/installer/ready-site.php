<?php
// Makes everything that is a site's own in a database that was just loaded from moodle-ready.sql.gz (ready-db.sh;
// release 5.0.6, tests/moodle-ready-db.test.sh).
//   php ready-site.php <Moodle's folder> <marker>     as www-data, once, from install.sh ready. The admin's password
//                                                     comes on stdin; the names and the email from the environment.
// The file has the marker, or nothing, wherever Moodle's installer makes a value for each site: its identifier, two
// signing keys, salts, password hashes, addresses, names and task times. Here Moodle's own functions make them, those
// that its installer calls, so an update of Moodle brings its own way along (the README, "The ready-made database",
// lists each one). Nothing is printed but the step that failed, and never a value. Status 0 only when all of it is done:
// rolesactive, which tells Moodle and the install gate that an install finished, comes last. install.sh then looks for
// the marker itself (ready_db_checked).

define('CLI_SCRIPT', true);
// As install.php does: nothing goes into Moodle's caches before the site has its own identifier.
define('CACHE_DISABLE_ALL', true);

$step = 'the start of Moodle';
$fail = function (Throwable $e) use (&$step) {
    fwrite(STDERR, '✗ Error: the new site couldn\'t be set up: ' . $step . ' (' . get_class($e) . ")\n");
    exit(1);
};
set_exception_handler($fail);
$password = rtrim((string) fgets(STDIN), "\n");
$mark = $argv[2];
require($argv[1] . '/config.php');
set_exception_handler($fail); // Moodle has set its own, which can print what a query held
require_once($CFG->libdir . '/adminlib.php');
require_once($CFG->libdir . '/upgradelib.php');
require_once($CFG->dirroot . '/mod/lti/upgradelib.php');
require_once($CFG->dirroot . '/enrol/lti/upgradelib.php');
$must = function (bool $good) {
    if (!$good) {
        throw new coding_exception('a check failed');
    }
};
$config = fn(string $name) => $DB->get_field('config', 'value', ['name' => $name]);

// Never on a site in use. And no copy of the identifier may be in moodledata yet: Moodle would go on with that one.
$step = 'this isn\'t a copy that was just loaded';
$must($config('rolesactive') === '0' && $config('siteidentifier') === '');
$must(!file_exists("$CFG->cachedir/bootstrap.php") && !file_exists("$CFG->localcachedir/bootstrap.php"));

// What admin/cli/install.php asks of its options, so that a setting that ends today's install ends this one.
$step = 'a name, the email or the password isn\'t one that Moodle\'s installer takes';
[$username, $email] = [(string) getenv('MOODLE_USERNAME'), (string) getenv('MOODLE_EMAIL')];
[$fullname, $shortname] = [(string) getenv('MOODLE_SITE_NAME'), (string) getenv('MOODLE_SHORTNAME')];
$must(!empty($fullname) && !empty($shortname) && !empty($username) && $username !== 'guest');
$must(!empty($password) && $password !== 'admin' && $email !== '' && validate_email($email));

// Some settings have another default while Moodle is being installed. Only here in memory: the database gets it last.
$CFG->rolesactive = '1';

// lib/db/install.php, xmldb_main_install().
$step = 'the site\'s identifier and address';
set_config('siteidentifier', random_string(32) . get_host_from_url($CFG->wwwroot));
$must(preg_match('@^(?:http[s]?://)?([A-Z0-9\-\.]+).*@i', $CFG->wwwroot, $host) === 1);
$ip = gethostbyname($host[1]);
$DB->update_record('mnet_host', ['id' => $CFG->mnet_localhost_id, 'wwwroot' => $CFG->wwwroot,
    'ip_address' => $ip === $host[1] ? 'UNKNOWN' : $ip]);
$DB->set_field('adminpresets', 'site', $CFG->wwwroot, ['site' => $mark]);

// Each function makes a new key where there is none.
$step = 'the keys that sign for other systems (LTI)';
set_config('privatekey', '', 'mod_lti');
set_config('lti_13_kid', '', 'enrol_lti');
$must(mod_lti_verify_private_key() === '' && enrol_lti_verify_private_key() === '');
foreach (['mod_lti' => 'privatekey', 'enrol_lti' => 'lti_13_privatekey'] as $plugin => $name) {
    $must(openssl_pkey_get_private(get_config($plugin, $name)) !== false);
}

// lib/installlib.php, install_cli_database().
$step = 'the accounts and the names';
$hash = \core\di::get(\core\authentication\password::class);
$DB->set_field('user', 'password', $hash->hash('guest'), ['id' => $CFG->siteguest]);
$DB->update_record('user', ['id' => get_admin()->id, 'password' => $hash->hash($password), 'email' => $email, 'username' => $username]);
set_config('supportemail', $email);
$DB->set_field('course', 'fullname', $fullname, ['format' => 'site']);
$DB->set_field('course', 'shortname', $shortname, ['format' => 'site']);

// The settings whose default is the site's own: whatever setting has the marker gets the default that Moodle's own
// settings give it, as admin_apply_default_settings() does. No default (a no-reply address where the site's host can't
// be in one) means no row, so the file's go: the setting's, and those of the two logs.
$step = 'the settings that are the site\'s own';
\core\session\manager::set_user(get_admin());
$caches = new \core_cache\allow_temporary_caches(); // until the script ends, as in admin_apply_default_settings()
$ismark = $DB->sql_compare_text('value') . ' = :mark';
$defaults = [];
$walk = function ($node) use (&$walk, &$defaults, $DB, $mark, $ismark) {
    if ($node instanceof admin_category) {
        array_map($walk, array_filter($node->children));
    } else if ($node instanceof admin_settingpage) {
        foreach ((array) $node->settings as $setting) {
            [$table, $of] = $setting->plugin === null ? ['config', []] : ['config_plugins', ['plugin' => $setting->plugin]];
            if (!$setting->nosave && $DB->record_exists_select($table, $ismark . ($of ? ' AND plugin = :plugin' : '') . ' AND name = :name',
                    ['mark' => $mark, 'name' => $setting->name] + $of)) {
                $value = $setting->get_defaultsetting();
                $defaults[(string) $setting->plugin][$setting->name] = $value === null ? null : (string) $value;
            }
        }
    }
};
$walk(admin_get_root(true, true));
foreach ($defaults as $plugin => $settings) {
    foreach ($settings as $name => $value) {
        set_config($name, $value, $plugin === '' ? null : $plugin); // null takes the row out
        $row = "name = :name AND $ismark AND " . ($plugin === '' ? 'plugin IS NULL' : 'plugin = :plugin');
        $which = ['name' => $name, 'mark' => $mark] + ($plugin === '' ? [] : ['plugin' => $plugin]);
        if ($value === null) {
            $DB->delete_records_select('config_log', $row, $which);
        } else {
            $DB->set_field_select('config_log', 'value', $value, $row, $which);
        }
    }
}
$events = $DB->get_records_select('logstore_standard_log', $DB->sql_like('other', '?'), ["%$mark%"], 'id', 'id, other');
foreach ($events as $event) {
    $other = \tool_log\helper\reader::decode_other($event->other);
    $must(array_key_exists($other['name'], $defaults[(string) $other['plugin']] ?? []));
    $value = $defaults[(string) $other['plugin']][$other['name']];
    if ($value === null) {
        $DB->delete_records('logstore_standard_log', ['id' => $event->id]);
    } else {
        $other['value'] = $value;
        $DB->set_field('logstore_standard_log', 'other', serialize($other), ['id' => $event->id]);
    }
}

// Each task's times as its component gives them, with a new draw where it leaves one to chance. While install.php makes
// them the site has no time zone yet, so the first runs are reckoned in PHP's own; only here in memory.
$step = 'the scheduled tasks';
$CFG->timezone = '99';
foreach ($DB->get_fieldset_sql('SELECT DISTINCT component FROM {task_scheduled}') as $component) {
    \core\task\manager::reset_scheduled_tasks_for_component($component);
}
// The tasks that wait to run once: queued again, for an id of their own and the time.
$step = 'the tasks that run once';
$tasks = $DB->get_records('task_adhoc', null, 'id');
$DB->delete_records('task_adhoc');
$DB->get_manager()->reset_sequence('task_adhoc');
foreach ($tasks as $task) {
    $task->nextruntime = 0;
    \core\task\manager::queue_adhoc_task(\core\task\manager::adhoc_task_from_record($task));
}

// The stored files that the database names: the four stamps for marking a PDF, from this image's code.
$step = 'the stored files';
$store = get_file_storage()->get_file_system();
foreach ($DB->get_records('files', null, 'id', 'id, contenthash, filename') as $file) {
    if ($file->filename === '.') {
        $store->add_file_from_string('');
        continue;
    }
    $path = "$CFG->dirroot/mod/assign/feedback/editpdf/pix/$file->filename";
    $must(sha1_file($path) === $file->contenthash);
    $store->add_file_from_path($path, $file->contenthash);
}
make_backup_temp_directory(''); // with the .htaccess that install_core() leaves in temp/

// The default theme's styles, as install.php does last, so that the first visitor doesn't wait for them.
$step = 'the theme';
upgrade_themes();

$step = 'the end of the install';
set_config('rolesactive', 1);
