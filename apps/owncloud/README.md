# ownCloud Application Bundle

This directory contains the production-ready ownCloud application bundle for the Clouve platform.

## Overview

ownCloud is a powerful, open-source file sync and share platform that enables businesses to securely store, access, and collaborate on files from anywhere. This bundle includes:

- **ownCloud Server**: The main application container based on the official `owncloud/server` image
- **MariaDB**: Database container for persistent data storage
- **Redis**: Caching layer for improved performance

## Architecture

The bundle follows the established Clouve patterns:

- Custom Dockerfile extending the official ownCloud image
- Non-invasive entrypoint wrapper at `/clouve/app/installer/entrypoint.sh`
- Automatic initialization on first run
- Production-ready configuration with health checks
- Persistent volumes for data and database

## Container Structure

### Main Application Container (`owncloud`)
- **Base Image**: `owncloud/server:10.16.6`
- **Port**: 8080 (HTTP)
- **Purpose**: Frontend application server
- **Data Volume**: `/mnt/data` - stores all ownCloud files and configuration

### Database Container (`owncloud-mariadb`)
- **Base Image**: `mariadb:12.3`, with gosu rebuilt from source as in the other database images
- **Port**: 3306
- **Purpose**: Database server
- **Data Volume**: `/var/lib/mysql` - stores database files

### Cache Container (`owncloud-redis`)
- **Base Image**: `redis:6`
- **Port**: 6379
- **Purpose**: Caching layer
- **Data Volume**: `/data` - stores Redis cache data

## Environment Variables

### ownCloud Application
- `OWNCLOUD_DOMAIN`: The host visitors use, with no scheme (e.g., `localhost:8080`)
- `OWNCLOUD_TRUSTED_DOMAINS`: Comma-separated list of trusted domains
- `OWNCLOUD_PROTOCOL`: `https` or `http` (the default), for the address of what ownCloud makes outside a web request,
  such as the links in the emails cron sends (`overwrite.cli.url`). The listing sets `https`, because the platform
  serves every site over TLS; `docker-compose.yml` leaves it out. A page's own links follow the visitor's request
  either way
- `OWNCLOUD_ADMIN_USERNAME`: Admin username for initial setup
- `OWNCLOUD_ADMIN_PASSWORD`: Admin password for initial setup
- `OWNCLOUD_DB_TYPE`: Database type (mysql)
- `OWNCLOUD_DB_HOST`: Database host (container reference)
- `OWNCLOUD_DB_NAME`: Database name
- `OWNCLOUD_DB_USERNAME`: Database username
- `OWNCLOUD_DB_PASSWORD`: Database password
- `OWNCLOUD_MYSQL_UTF8MB4`: Enable UTF8MB4 support (true)
- `OWNCLOUD_REDIS_ENABLED`: Enable Redis caching (true)
- `OWNCLOUD_REDIS_HOST`: Redis host (container reference)

### MariaDB Database
- `MYSQL_DATABASE`: Database name
- `MYSQL_USER`: Database user
- `MYSQL_PASSWORD`: Database password
- `MYSQL_ROOT_PASSWORD`: Root password
- `MARIADB_AUTO_UPGRADE`: Enable automatic upgrades (1)

## Files

```
owncloud/
├── README.md                          # This file
├── logo.png                           # ownCloud logo
├── docker-compose.yml                 # Local development/testing compose file
├── clv-docker-compose.yml            # Production compose file with Clouve metadata
└── image/
    ├── Dockerfile                     # Main application Dockerfile
    ├── build.config                   # Build configuration
    ├── db/
    │   └── Dockerfile                 # MariaDB Dockerfile
    ├── installer/
    │   ├── 20-config.sh               # Clouve's copy of ownCloud's config step (writes overwrite.config.php safely)
    │   ├── 25-chown.sh                # Clouve's copy of ownCloud's chown step (never follows a link; leaves .clouve-state root's)
    │   ├── 30-admin.sh                # Clouve's copy of ownCloud's admin settings (no password default)
    │   ├── 30-install.sh              # Clouve's copy of ownCloud's install step, for the first install (occ-install.sh)
    │   ├── 45-php.sh                  # Clouve's copy of ownCloud's PHP step (writes objectstore.config.php safely)
    │   ├── entrypoint.sh              # Custom entrypoint wrapper
    │   ├── first-install.sh           # The first install's step: the owner's password on stdin, then ownCloud's install
    │   ├── install-gate.sh            # The install gate, the same file as the Moodle, Gibbon and Odoo images'
    │   ├── core-tables.sql            # The four core tables a first install cut before 5.0.3 can lack (repair.sh makes them)
    │   ├── install-record.sh          # ownCloud's side of the gate: its own test, its database check, the redo
    │   ├── occ-install.sh             # occ maintenance:install with no password on a command line (with occ-install.php)
    │   ├── post-install.sh            # Records a finished first install (/etc/post_install.d/10-clouve-installed.sh)
    │   ├── repair.sh                  # Support's repair of a stopped site: puts 'installed' => true or missing core tables back
    │   ├── root-paths.sh              # Checks for root's reads and writes on the data volume
    │   └── server.sh                  # Clouve's copy of ownCloud's /usr/bin/server: the start becomes Apache
    └── standin/                       # The stand-in's page on port 8080 (the same files as Moodle's, Gibbon's and Odoo's)
```

## Building Images

To build the Docker images:

```bash
cd magneto
./build.sh owncloud
```

This will build both the application and database images.

## Running Locally

For local development and testing:

```bash
cd magneto/apps/owncloud
docker compose up -d
```

Access ownCloud at: http://localhost:8080

Default credentials:
- Username: `admin`
- Password: `Admin@123`

## Deployment

The `clv-docker-compose.yml` file contains the production configuration with all Clouve-specific metadata including:

- Health check configurations
- Volume specifications
- Environment variable types
- Resource allocations
- Public/private access flags

## Features

- **Automatic Installation**: First-time setup is handled automatically
- **Database Persistence**: All data persists across container restarts
- **Health Checks**: Built-in health monitoring for all containers
- **Redis Caching**: Improved performance with Redis integration
- **UTF8MB4 Support**: Full Unicode support for international characters
- **Secure Configuration**: Production-ready security settings

## Initialization Flow

1. Container starts: tini becomes PID 1 and runs the custom entrypoint wrapper, which takes the owner's password out
   of its environment
2. Wrapper waits for database to be ready
3. Decides whether this start installs ownCloud, with the install gate (below), and stops there when it mustn't
4. For a first install, runs the first-install step, and post-install.sh records it
5. Runs ownCloud's own start steps (`/usr/bin/entrypoint /usr/bin/owncloud true`)
6. Becomes Apache (installer/server.sh), and the server is ready for use

### The start, PID 1 and the owner's password

From 5.0.3 (D503-134, D503-139) tini is PID 1. It keeps the container's environment, the owner's password
(`OWNCLOUD_ADMIN_PASSWORD`) included, and runs the wrapper as its child. The wrapper copies the password into a shell
variable it never exports and unsets it, and `CLOUVE_OPS_PASSWORD` too, before it starts anything, so no process of the
start holds them: not ownCloud's start steps, not cron, not Apache. The database password (`OWNCLOUD_DB_PASSWORD`)
stays, because ownCloud's config template reads it with `getenv()` at every request.

A first install runs as its own step, `CLOUVE_FIRST_INSTALL=1 /usr/bin/entrypoint
/clouve/app/installer/first-install.sh`, with the password on its stdin. That step sources the steps of ownCloud's own
start a first install needs (10-folders, 15-database, Clouve's 20-config and 25-chown) and Clouve's copy of
`30-install.sh`, which runs `occ-install.sh` in place of upstream's `/usr/bin/owncloud install`. Upstream's put the
admin's and the database's passwords on occ's command line, where every process in the container could read them.
`occ-install.sh` gives `occ-install.php` the password on its stdin as www-data, and the PHP builds
`maintenance:install`'s arguments and runs ownCloud's console in the same process. Clouve's copy of
`/etc/entrypoint.d/30-admin.sh` has no password default (upstream's filled in `admin`). Then every start, the first
included, runs `/usr/bin/entrypoint /usr/bin/owncloud true` in the foreground (the migrate, the apps, the Apache
config and cron), and the wrapper execs `installer/server.sh`, Clouve's copy of `/usr/bin/server` and apachectl's
steps, which execs apache2: Apache is tini's child and stops on docker's SIGTERM. The Dockerfile's checksums stop the
build when a new base image changes one of upstream's scripts these copies stand in for.

A stop request (SIGTERM) during the start waits for the step that runs, then ends the start with status 0 before
Apache. `tests/admin-password.test.sh owncloud` checks all of this.

## Whether a start installs ownCloud

### A first install that was stopped part way

A first start can be stopped while ownCloud's own start runs `occ maintenance:install`: the kubelet restarts a pod
that misses its startup budget, and a node can be drained or run out of memory. The install leaves part of its tables
and a `config.php` without `'installed' => true`. Before 5.0.3, a later start ran the install again over them.
ownCloud makes its 22 core tables in order, and only when `oc_users`, the 11th, isn't there yet. If the cut came
before `oc_users`, every later start failed on a table that already exists ("Base table or view already exists"). If
it came after the admin was made, every later start failed on "The username is already being used". Either way the
pod restarted over and over, and the site never worked (D503-219). If the cut came between the two, the next start
skipped the tables and finished the install without up to four of them, and the site served (see below). And `www-data`, which owns
`/mnt/data`, could remove the setting and have the next start install over the site with the owner's password.

Now the wrapper decides before ownCloud's own start runs, with the install gate (`image/installer/install-gate.sh`,
the same file as the Moodle, Gibbon and Odoo images'; ownCloud's side is `image/installer/install-record.sh`). It keeps
a record in `/mnt/data/.clouve-state/`, root's with mode 700: `installing` (written just before the install's first
write, the domain marker included), `installed` (written by `image/installer/post-install.sh`, which ownCloud's own
start sources right after its install, once `owncloud installed` says so; when it doesn't, or the record can't be written, the start ends there,
before Apache, and the next start runs the install again), `last-good` (each start that finds the site
installed) and `needs-attention` (the note of a start that stops). Each holds a UTC time, `YYYY-MM-DDTHH:MM:SSZ`.
Anything at that name but a folder of root's with mode 700 is moved aside and never read, and ownCloud's ownership
step (`25-chown.sh`) leaves the folder root's.

ownCloud counts as installed when `/mnt/data/config/config.php`, read only as a regular file, says
`'installed' => true` (upstream's own test). Each start decides, in this order:

1. `installed` is in the record: the site starts when ownCloud counts as installed, and stops when it doesn't.
2. `installing` without `installed`: a first install was cut off. The start logs
   `[clouve-start] ownCloud's first install on this volume was cut off on <YYYY-MM-DD HH:MM> UTC, so it is done again from the start: the cut install's tables and files are removed first.`,
   waits until no other connection of the site's database user runs a statement (at most 180 s, with
   `[clouve-start] waiting up to 180 s for the cut install's database statements to end (<n> still running)`), drops
   every table with the site's prefix (`OWNCLOUD_DB_PREFIX`, `oc_` by default), checks that none is left, empties
   `/mnt/data` (the record and `lost+found` stay), and lets ownCloud's own start install as on a new site. When the
   database doesn't go quiet, or a table or a file is still there, the start ends with
   `[clouve-start] ownCloud's first install can't be done again yet: <what is left>. Nothing else was changed, and the next start tries again.`
3. No record: a site that counts as installed (every site installed before 5.0.3) gets `installed` written and
   starts. When the record's folder was renamed on such a site, the start also names the old one:
   `[clouve-start] /mnt/data/<name> looks like ownCloud's state folder under another name. It isn't read; a new one was made at /mnt/data/.clouve-state. Support can remove the old one.`
   A new volume (nothing but a `lost+found` of root's) and no table with the prefix: a first install. Anything else
   stops.

A first install checks `OWNCLOUD_ADMIN_PASSWORD` before it writes anything (before 5.0.3 ownCloud's own start took
`admin`; from 5.0.3 there is no default), and with none the start stops with
`[clouve-start] STOPPED owncloud: OWNCLOUD_ADMIN_PASSWORD is empty, so ownCloud isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed.`
Like the gate's other stops (below), it leaves the note, with `kind=password` (D503-910), and waits behind the stopped
page; the note is the only thing it writes.

A start that stops changes nothing on the site. It logs one line that names what is gone and what support does:

`[clouve-start] STOPPED owncloud: the installed setting in config.php is gone, but this volume already holds a site, so it isn't installed again. An install would run the site's own files with the owner's password. Nothing was changed. Clouve support puts the missing piece back from the image, which keeps everything on the site.`

That is the repair (see [Putting back what a stop names](#putting-back-what-a-stop-names)). When `config.php` itself is
gone, the instance's secret and password salt went with it, and the line says `config.php is gone` and ends with the
restore instead: "Clouve support restores the deployment from its newest backup from before <date>, or, if the site
stops the same way on that one, from before <last good date>. What changed on the site after that backup is lost."
(Without a `last-good`, the middle reads "or an older one if the site stops the same way on that one".) On a site
with no record, `repair.sh` doesn't write the setting back, so the line that names it ends with the steps below for a
first install cut before 5.0.3 instead:
"There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the site
never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that was
stopped part way). If it did serve, Clouve support restores it from a backup."

ownCloud also counts as installed only when its core tables are all there (D503-276). A first install cut before 5.0.3
once `oc_users` was there, which a 5.0.2 start then finished, lacks up to four of them: `oc_vcategory`,
`oc_vcategory_to_object`, `oc_privatedata` and `oc_file_locks`. ownCloud makes them from `db_structure.xml` only when
`oc_users` isn't there yet, and its migrations don't make them. Such a site served all the same. This image's start
stops on it with the line `[clouve-start] STOPPED owncloud: <n> of ownCloud's core tables aren't in the site's database
(<tables>), but this volume already holds a site, ...`. When the site has no record and every missing table is one of
those four, the line ends with the repair: they never held anything, so making them loses nothing. With no record and
another table missing, it ends with the steps for a first install cut before 5.0.3. On a site with a record, the
missing tables took the site's data with them, and the line ends with the restore.

The start also leaves the note `.clouve-state/needs-attention` (`reason`, `since`, `from`, `to`, `kind=repair`,
`last_good`) and waits with no Apache, while the stand-in shows a page on port 8080: "ownCloud needs Clouve support"
(`/clouve/standin`, the same files in the Moodle, Gibbon, ownCloud and Odoo images; Moodle's README, "A first install
that was stopped part way", says what it answers, and `tests/standin.test.sh` checks it). ownCloud has no AI Assistant,
so its page doesn't mention one, and its stop starts no sshd. `/` and `/status.php`, which the health check's command
asks, get 200, so the deployment stays ready and isn't restarted, and every later start stops the same way; anything
else gets 503, and every answer has the header `X-Clouve-Standin: owncloud`. During a first install or its redo the
same stand-in shows "ownCloud is being set up" through ownCloud's own install and the steps after it, so the health
check passes all the way through: the entrypoint ends it right before Apache, and so does
`/etc/pre_server.d/10-clouve-standin-stop.sh` (`image/installer/standin-stop.sh`), a second guard that ownCloud's
start sources there. A start that goes on removes the note.
The first install and its redo have 30 minutes (D503-381; Moodle's README, "The set-up's limit", says why and how):
past that, the start stops with the line "[clouve-start] STOPPED owncloud: ownCloud's first install didn't finish
within 30 minutes, ...", leaves the note and waits behind the stopped page, and the next start redoes the install.
From 5.0.3 the install and ownCloud's other start steps run as the entrypoint's children (see "The start, PID 1 and
the owner's password" below), so the limit's kill reaches them, and the entrypoint ends the limit right before Apache.

A site whose first install was stopped before 5.0.3 has no record, so this image stops on it: its `config.php` has no
`'installed' => true`. Support installs it again once they have checked that it never served (its log never reached
"Starting apache daemon...", and the admin can't sign in): on this image, as root in the waiting ownCloud container,

```bash
mkdir -p -m 700 /mnt/data/.clouve-state
date -u +%Y-%m-%dT%H:%M:%SZ > /mnt/data/.clouve-state/installing
```

then restart the container. The next start logs the `[clouve-start] ownCloud's first install on this volume was cut off`
line above and installs. (Such a site's STOPPED line names the installed setting and ends with these steps;
`repair.sh`, below, leaves it alone and points here too.) `tests/owncloud-cut-install.test.sh` checks all of this, and its `runbook` case runs these commands
as written, from this section.

### Putting back what a stop names

When a STOPPED line ends with "Clouve support puts the missing piece back from the image", support runs this as root in
the waiting ownCloud container (`kubectl exec` or `docker exec`, where the deployment's settings are), then restarts
the container:

```bash
/clouve/app/installer/repair.sh
```

It puts back one of two pieces:

- `'installed' => true` in `/mnt/data/config/config.php` (an `'installed' => false` line becomes true; with none, one
  goes in after `$CONFIG = array (`). It changes nothing else in the file, its owner, group and mode included, and
  never follows a link at the file. It does so only on a site whose record says its install finished and whose
  database says ownCloud's install ran (core's `installedat`).
- ownCloud's missing core tables, on a site with no record whose `config.php` says installed and whose missing tables
  are all among the four above. It makes each one empty, as a first install on this image makes it, from
  `image/installer/core-tables.sql` (`/clouve/app/installer/core-tables.sql` in the image) with the site's prefix put
  in, through the mysql client. Then it checks that none is missing, and the next start records the site as installed
  and serves it. When making one fails, its line names the table and the database's error; any it made before stay,
  empty, and running it again makes the rest.

It runs no PHP and nothing of the site's. In every other case it changes nothing, and its one `[clouve-repair]` line
says why: the site needs the restore, or its first install was cut before 5.0.3 (the steps above).
`tests/owncloud-cut-install.test.sh`'s `finished` case runs this block as written, its `after-users` case runs
`repair.sh` on a site a 5.0.2 start finished without the four tables, and its `core-tables` case checks
`core-tables.sql` against a first install on this image. `tests/repair.test.sh` checks each refusal and that a link put
at `config.php` is never written through.

## The domain marker

The wrapper keeps the last domain it saw in `/mnt/data/.owncloud_domain`, and logs `URL has changed!` when
`OWNCLOUD_DOMAIN` differs from it. It changes no setting itself: ownCloud's own start writes `overwrite.cli.url` and
the trusted domains into `overwrite.config.php` from the environment at every start, and those override
`config.php`'s. `overwrite.cli.url` starts with `OWNCLOUD_PROTOCOL`, which the listing sets to `https` (D504-8), so a
changed domain keeps it. The wrapper runs before that start links ownCloud's config folder to the volume, so `occ`
there finds no installed ownCloud. The wrapper runs as root, and the data volume belongs to www-data, so it reads the
marker only when it is a regular file, never through a link, and at most 300 bytes. The old domain goes to the log only
when it looks like a host name. A link, a folder or a pipe at the marker, or text that isn't a host name, is named in the log
and ignored, and the marker is written again into a new file that replaces whatever was there without following it
(`installer/root-paths.sh`, the same file as the Gibbon image's; `tests/owncloud-domain-marker.test.sh`).

## Who owns the data volume

At every start, ownCloud's own `/etc/owncloud.d/25-chown.sh` gives the code tree and the data volume to
`www-data:root`. Upstream's version did it with `find | xargs chown` without `-h`, so a link that www-data put on the
volume gave its target, any file of root's in the container, to www-data. The image replaces that script with
`installer/25-chown.sh`, which does the same work with `find -P ... -execdir chown -h` and never follows a link. Real
files and folders end with the same owner, group and mode as before. The build checks upstream's script against a
checksum (`UPSTREAM_CHOWN_SHA256` in the Dockerfile) and stops when a new base image changes it: compare the new
script with `installer/25-chown.sh`, carry its changes over, then update the checksum. Upstream's file stays in the
image at `/clouve/app/upstream/25-chown.sh`, never run, and `tests/owncloud-domain-marker.test.sh` runs both on the
same made-up volume.

## The config files ownCloud's start writes

At every start, ownCloud's own `20-config.sh` and `45-php.sh` render `overwrite.config.php` and
`objectstore.config.php` into the volume's config folder (`/mnt/data/config`) as root. Upstream's versions did it with
`gomplate -o`, which writes through a link that www-data put at either name: a file of root's anywhere in the
container then held the rendered config. The image runs Clouve's copies (`installer/20-config.sh`,
`installer/45-php.sh`): gomplate renders to its output, and `safe_put` (`installer/root-paths.sh`) writes that into a
new file it makes in the config folder, from inside the folder once the kernel has shown it to be `/mnt/data/config`,
then renames it over the old name. A link, a dangling link or a pipe at either name is replaced and never followed; a
regular file keeps its owner, group and read and write bits, as the write in place kept them. Because ownCloud's own
`occ` steps read every file of the config folder (as www-data) before `45-php.sh` writes `objectstore.config.php`,
Clouve's `20-config.sh` also removes anything at that name that isn't a regular file, without following it: a pipe
there would hold the start. The same checksum gate
as for `25-chown.sh` (`UPSTREAM_CONFIG_SHA256` and `UPSTREAM_PHP_SHA256`) stops the build when a new base image
changes either script, and upstream's files stay at `/clouve/app/upstream/`, never run.

When the config folder itself is a link (or has one on the way), nothing is written and the start stops with
`✗ Error: can't write /mnt/data/config/overwrite.config.php: its folder is missing or there is a link on the way to
it`. The folder holds the site's `config.php`, so the start doesn't replace the link with an empty folder: the
site's settings would be gone. To repair, stop the container, put the real folder back at
`/mnt/data/config` (from a throwaway container on the same volume), and start it again.

A start cut off between making one of these files and renaming it leaves `.<name>.<16 hex digits>` in the config
folder (or beside the domain marker); the next start removes such regular files. The wrapper runs no `occ` and no
process as www-data before ownCloud's own start.

## Volumes

- `ownclouddata`: Stores all ownCloud files, uploads, and configuration
- `dbdata`: Stores MariaDB database files
- `redisdata`: Stores Redis cache data

## Health Checks

- **ownCloud**: HTTP check on `/status.php` endpoint
- **MariaDB**: MySQL ping check
- **Redis**: Redis CLI ping check

## Notes

- The custom entrypoint is non-invasive and calls the original ownCloud entrypoint
- All ownCloud-specific initialization is handled by the official image
- Database credentials should be changed for production use
- The bundle supports both HTTP and HTTPS: set `OWNCLOUD_PROTOCOL` to the one visitors use

## Version

- ownCloud Server: 10.16.6 (`owncloud/server:10.16.6`)
- MariaDB: 12.3 (`mariadb:12.3`)
- Redis: 6

The image takes no `:latest`. A site moves to a new pin in place at its next start (`owncloud migrate`, and MariaDB's
`MARIADB_AUTO_UPGRADE`), but neither runs older code on data a newer version wrote. So before a new ownCloud listing
version goes to an environment, list every ownCloud and owncloud-mariadb image that environment's ownCloud
deployments run, paused ones included, with `bash tests/owncloud-images.sh <kube context>...` (read-only; it exits 1
and says why when a context or an image can't be read). Pull each one by digest, give `bash tests/owncloud-pin-check.sh`
every one as `<ref>@<digest>` (or the reference as printed when it already has `@sha256:`), never the tag alone, and
publish only when it prints both pins `ok`.
`tests/owncloud-image.test.sh` installs a 10.16.0 site on MariaDB 11.4 and moves it to the current images.

## Support

For issues or questions, refer to:
- [ownCloud Documentation](https://doc.owncloud.com/)
- [ownCloud Docker Hub](https://hub.docker.com/r/owncloud/server)

