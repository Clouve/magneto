<?php
// php moodle-ready-use.php <Moodle's folder>: what a school does first on a new site, with Moodle's own functions
// (tests/moodle-ready-db.test.sh): a course and an external tool in it. Then it checks that the site's two signing keys
// work and are the ones that the site publishes. Prints "<course> <tool> <what each key does> <the guest's account>".
define('CLI_SCRIPT', true);
require($argv[1] . '/config.php');
require_once($CFG->dirroot . '/course/lib.php');
require_once($CFG->dirroot . '/course/modlib.php');
require_once($CFG->dirroot . '/mod/lti/locallib.php');
\core\session\manager::set_user(get_admin());
$course = create_course((object) ['fullname' => 'Algebra', 'shortname' => 'ALG', 'category' => 1]);
$tool = create_module((object) ['modulename' => 'lti', 'course' => $course->id, 'section' => 0, 'visible' => 1, 'name' => 'Sample tool',
    'introeditor' => ['text' => '', 'format' => FORMAT_HTML, 'itemid' => 0], 'typeid' => 0, 'toolurl' => 'https://tool.example.test/launch',
    'resourcekey' => 'sample', 'password' => 'sample', 'launchcontainer' => LTI_LAUNCH_CONTAINER_WINDOW, 'instructorchoicesendname' => 1,
    'instructorchoicesendemailaddr' => 1, 'instructorchoiceacceptgrades' => 0]);
$number = fn(string $n) => rtrim(strtr(base64_encode($n), '+/', '-_'), '=');
$keys = [];
foreach ([['mod_lti', 'privatekey', 'kid', \mod_lti\local\ltiopenid\jwks_helper::get_jwks()],
    ['enrol_lti', 'lti_13_privatekey', 'lti_13_kid', null]] as [$plugin, $name, $kid, $published]) {
    $key = openssl_pkey_get_private(get_config($plugin, $name));
    $parts = openssl_pkey_get_details($key);
    openssl_sign('sample', $signed, $key, OPENSSL_ALGO_SHA256);
    $good = $parts['bits'] === 2048 && openssl_verify('sample', $signed, $parts['key'], OPENSSL_ALGO_SHA256) === 1;
    if ($published) {
        $good = $good && $published['keys'][0]['kid'] === get_config($plugin, $kid) && $published['keys'][0]['n'] === $number($parts['rsa']['n']);
    }
    $keys[] = $plugin . ($good ? '-signs' : '-broken');
}
// Moodle's own installer gives the guest's account the password "guest", which nobody can sign in with.
$keys[] = validate_internal_user_password($DB->get_record('user', ['id' => $CFG->siteguest]), 'guest') ? 'guest-as-ever' : 'guest-differs';
echo $course->id, ' ', $tool->coursemodule, ' ', implode(' ', $keys), "\n";
