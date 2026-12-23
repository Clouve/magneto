<?php
// occ maintenance:install, run in this process with its arguments built here, so no password is on a command line
// (D503-139). installer/occ-install.sh runs it as www-data in /var/www/owncloud: the owner's password on stdin, one line;
// the rest from the environment, as upstream's /usr/bin/owncloud install took it (OWNCLOUD_VOLUME_FILES, the
// OWNCLOUD_DB_* settings, OWNCLOUD_ADMIN_USERNAME). It then runs ownCloud's console.php as occ does (occ is console.php
// and nothing else; console.php checks that it runs as config.php's owner, www-data).

$adminPassword = rtrim((string) fgets(STDIN), "\n");
if ($adminPassword === '') {
    fwrite(STDERR, "[clouve-start] ERROR: occ-install.php got no password on its stdin, so ownCloud is not installed\n");
    exit(1);
}
$env = static function (string $name): string {
    $value = getenv($name);
    return is_string($value) ? $value : '';
};
$argv = ['occ', 'maintenance:install', '--no-interaction', '--data-dir', $env('OWNCLOUD_VOLUME_FILES')];
foreach ([
    'OWNCLOUD_DB_TYPE' => '--database', 'OWNCLOUD_DB_NAME' => '--database-name',
    'OWNCLOUD_DB_USERNAME' => '--database-user', 'OWNCLOUD_DB_HOST' => '--database-host',
    'OWNCLOUD_DB_PREFIX' => '--database-table-prefix', 'OWNCLOUD_ADMIN_USERNAME' => '--admin-user',
    'OWNCLOUD_DB_PASSWORD' => '--database-pass',
] as $name => $option) {
    if ($env($name) !== '') {
        array_push($argv, $option, $env($name));
    }
}
array_push($argv, '--admin-pass', $adminPassword);
unset($adminPassword);
$argc = count($argv);
$_SERVER['argv'] = $argv;
$_SERVER['argc'] = $argc;
require '/var/www/owncloud/console.php';
