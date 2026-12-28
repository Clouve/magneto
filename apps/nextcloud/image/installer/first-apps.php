<?php
// The two questions of the first-install steps (lib.sh, nc_first_install_steps) that occ has no right answer to, about an
// app that app:install brings (D506-37). Run it as www-data; it refuses root, since it runs Nextcloud's own code.
//
//   first-apps.php whole APP    Is the copy of APP in custom_apps/ whole? Nextcloud's copy goes on past a file that it
//                               can't write, so on a full disk app:install ends well with empty files, and such an app
//                               can take the whole site down once it is on. This is the check of occ integrity:check-app,
//                               which compares each file with the signature that the app came with, but for two things.
//                               occ passes an app that has no signature file. And occ keeps the result, which the admin's
//                               overview page and the weekly check then take for a check of the whole site: here it is
//                               removed again, so both look for themselves, as on any new site.
//                               Status 0: whole. A file that the signature doesn't name is the publisher's slip and breaks
//                               nothing, so it doesn't count. Status 1: not whole; stderr has the first names. Nextcloud
//                               lists only one of the files that have the same content, so one can stand for many empty
//                               files.
//   first-apps.php tables APP   Removes the tables in TABLES that a stopped app:install left in the database, and prints
//                               their names. Nextcloud makes an app's tables first and records its migrations after that,
//                               so once it has been stopped in between, every later install fails with "The table with
//                               name ... already exists". They go only when all of this holds: APP has no row in
//                               oc_migrations, APP has no installed_version, and every one of the tables that is there is
//                               empty. A site that ever had the app keeps everything.
//                               Status 0: they are gone, or none was there (nothing printed). Status 3: they stay, and
//                               stdout says why.
//
// Any other status: it could not be found out, or a table could not be removed; stderr says why.
// tests/nextcloud-image.test.sh runs both on a SQLite install, and tests/nextcloud-store.test.sh on MariaDB with the apps
// of the real app store.

// The tables that an app's migrations make without asking whether they are there, for the apps that the first install
// brings. As of Calendar 6.7.2: Version2040Date20210908101001 and Version3000Date20211109132439. Its other four tables, and
// all of those of Contacts 8.10.2 and Team folders 23.0.3, are asked for first. When a new version needs others here,
// tests/nextcloud-store.test.sh fails.
const TABLES = [
    'calendar' => ['calendar_appt_configs', 'calendar_appt_bookings'],
];

[$what, $app] = [$argv[1] ?? '', $argv[2] ?? ''];
if ($argc !== 3 || !in_array($what, ['whole', 'tables'], true) || !preg_match('/^[a-z][a-z0-9_]*$/', $app)) {
    fwrite(STDERR, "Usage: first-apps.php whole|tables APP\n");
    exit(2);
}
if (posix_getuid() === 0) {
    fwrite(STDERR, "first-apps.php: run it as www-data, not as root\n");
    exit(2);
}

if ($what === 'tables' && !isset(TABLES[$app])) {
    exit(0);
}

try {
    define('OC_CONSOLE', 1);
    chdir('/var/www/html');
    require '/var/www/html/lib/base.php';
    exit($what === 'whole' ? whole($app) : tables($app));
} catch (Throwable $e) {
    fwrite(STDERR, "first-apps.php $what $app: " . $e->getMessage() . "\n");
    exit(4);
}

function whole(string $app): int
{
    $key = \OC\IntegrityCheck\Checker::CACHE_KEY;
    try {
        $wrong = \OCP\Server::get(\OC\IntegrityCheck\Checker::class)->verifyAppSignature($app, "/var/www/html/custom_apps/$app", true);
    } finally {
        \OCP\Server::get(\OCP\IAppConfig::class)->deleteKey('core', $key);
        \OCP\Server::get(\OCP\ICacheFactory::class)->createDistributed($key)->remove($key);
    }
    unset($wrong['EXTRA_FILE']);
    foreach ($wrong as $kind => $files) {
        $names = $kind === 'EXCEPTION' ? [$files['message']] : array_keys($files);
        fwrite(STDERR, "first-apps.php: $app: $kind: " . implode(', ', array_slice($names, 0, 3)) . "\n");
    }
    return $wrong === [] ? 0 : 1;
}

function tables(string $app): int
{
    $there = array_filter(TABLES[$app], static fn (string $table): bool => rows($table) !== null);
    if ($there === []) {
        return 0;
    }
    $why = match (true) {
        rows('migrations', ['app' => $app]) !== 0 => 'migrations of it are recorded',
        rows('appconfig', ['appid' => $app, 'configkey' => 'installed_version']) !== 0 => 'it has an installed_version',
        array_filter($there, static fn (string $table): bool => rows($table) !== 0) !== [] => 'one of them has rows',
        default => '',
    };
    if ($why !== '') {
        echo "the tables of $app stay: $why\n";
        return 3;
    }
    $db = \OCP\Server::get(\OCP\IDBConnection::class);
    foreach ($there as $table) {
        $db->dropTable($table);
    }
    $prefix = \OCP\Server::get(\OCP\IConfig::class)->getSystemValueString('dbtableprefix', 'oc_');
    echo implode(', ', array_map(static fn (string $table): string => $prefix . $table, $there)), "\n";
    return 0;
}

// rows: 1 when TABLE has a row (that matches), 0 when it has none, null when there is no such table. It asks the table
// itself, not the list of tables: a CREATE TABLE of the install that was just stopped can still be running, and this waits
// for it.
function rows(string $table, array $match = []): ?int
{
    $query = \OCP\Server::get(\OCP\IDBConnection::class)->getQueryBuilder();
    $query->selectAlias($query->createFunction('1'), 'one')->from($table)->setMaxResults(1);
    foreach ($match as $column => $value) {
        $query->andWhere($query->expr()->eq($column, $query->createNamedParameter($value)));
    }
    try {
        return $query->executeQuery()->fetchOne() === false ? 0 : 1;
    } catch (\OCP\DB\Exception $e) {
        if ($e->getReason() === \OCP\DB\Exception::REASON_DATABASE_OBJECT_NOT_FOUND) {
            return null;
        }
        throw $e;
    }
}
