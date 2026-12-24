<?php
// The end of Moodle's first install, for a site whose install stopped after it set rolesactive (D503-277).
// install_cli_database (lib/installlib.php) sets rolesactive to 1, then ends the upgrade flag, applies every admin
// setting's default, sets registerauth and the site's names, and asks for the site's registration. An install cut in
// between (before 5.0.3, which had no record of a running install) leaves a site that Moodle and the gate's own test
// take for installed, with none of those settings. entrypoint.sh runs this as www-data on an installed site when
// registerauth isn't in mdl_config; it does those steps again, except that settings that already have a value keep it
// (admin_apply_default_settings with $unconditional false, as admin/cli/upgrade.php uses), and the names only where
// they are still empty. It prints "finished" when it applied them and "not-ended" when rolesactive isn't 1, and nothing
// else, ever.
//
// Usage: CLV_SITE_NAME=<name> php finish-install.php <Moodle's folder>
define('CLI_SCRIPT', true);
// The cut install left the upgrade flag set; this script ends it, as the install would have done next.
define('NO_UPGRADE_CHECK', true);
ini_set('display_errors', '0');

$root = rtrim($argv[1] ?? '/var/www/html', '/');
ob_start();
require($root . '/config.php');
require_once($CFG->libdir . '/adminlib.php');
require_once($CFG->libdir . '/upgradelib.php');
ob_end_clean();

if ((string) get_config('core', 'rolesactive') !== '1') {
    echo "not-ended";
    exit(0);
}
if (get_config('core', 'registerauth') !== false) {
    exit(0);
}

ob_start();
upgrade_finished();
\core\session\manager::set_user(get_admin());
admin_apply_default_settings(null, false);
if (get_config('core', 'registerauth') === false) {
    set_config('registerauth', '');
}
$name = (string) getenv('CLV_SITE_NAME');
$site = $DB->get_record('course', ['format' => 'site'], 'id, fullname, shortname, summary', MUST_EXIST);
if ($name !== '' && $site->shortname === '') {
    $DB->set_field('course', 'shortname', $name, ['id' => $site->id]);
}
if ($name !== '' && $site->fullname === '') {
    $DB->set_field('course', 'fullname', $name, ['id' => $site->id]);
}
if ($site->summary === null || $site->summary === '') {
    $DB->set_field('course', 'summary', 'Moodle Learning Management System', ['id' => $site->id]);
}
set_config('registrationpending', 1);
if (!empty($CFG->setsitepresetduringinstall)) {
    \core_adminpresets\helper::change_default_preset($CFG->setsitepresetduringinstall);
}
ob_end_clean();
echo "finished";
