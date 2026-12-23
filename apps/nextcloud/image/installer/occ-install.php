<?php
// occ maintenance:install, run in this process with its arguments built here, so no password is on a command line.
// occ-install.sh runs it as www-data in /var/www/html: the admin's password, then the database's, one per line on
// stdin; the admin login, the database's host, name and user, and NEXTCLOUD_DATA_DIR when it is set, from the
// environment. It then runs Nextcloud's console.php as occ does (occ only adds a switch to config.php's owner, and
// www-data is that owner already).

$in = explode("\n", (string) stream_get_contents(STDIN));
$adminPassword = $in[0] ?? '';
$dbPassword = $in[1] ?? '';
$env = static function (string $name): string {
    $value = getenv($name);
    return is_string($value) ? $value : '';
};
foreach (['NEXTCLOUD_ADMIN_USER', 'NEXTCLOUD_DB_HOST', 'NEXTCLOUD_DB_NAME', 'NEXTCLOUD_DB_USER'] as $name) {
    if ($env($name) === '') {
        fwrite(STDERR, "[nextcloud] ERROR: $name is not set, so Nextcloud is not installed\n");
        exit(1);
    }
}
if ($adminPassword === '' || $dbPassword === '') {
    fwrite(STDERR, "[nextcloud] ERROR: occ-install.php got no password on its stdin, so Nextcloud is not installed\n");
    exit(1);
}

$argv = ['occ', 'maintenance:install', '-n',
    '--admin-user', $env('NEXTCLOUD_ADMIN_USER'), '--admin-pass', $adminPassword,
    '--database', 'mysql', '--database-name', $env('NEXTCLOUD_DB_NAME'), '--database-user', $env('NEXTCLOUD_DB_USER'),
    '--database-pass', $dbPassword, '--database-host', $env('NEXTCLOUD_DB_HOST')];
if ($env('NEXTCLOUD_DATA_DIR') !== '') {
    array_push($argv, '--data-dir', $env('NEXTCLOUD_DATA_DIR'));
}
unset($in, $adminPassword, $dbPassword);
$argc = count($argv);
$_SERVER['argv'] = $argv;
$_SERVER['argc'] = $argc;
require '/var/www/html/console.php';
