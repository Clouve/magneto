# Nextcloud with AI Assistant

This directory holds the Nextcloud bundle for the Clouve marketplace: a Nextcloud 35 image, a MariaDB image and the manifests that describe them. It is meant for small teams and businesses that want their own file sync and share service: staff accounts, Team folders, links for clients, calendars and contacts. The people who talk to the AI Assistant are business owners and office managers, not developers, and the assistant must not lose their files or lock them out.

The listing is called "Nextcloud with AI Assistant". There is one manifest, and the customer chooses the AI Assistant when they install. The assistant is the Magneto Agent container, which the platform adds to the deployment. It works through the `nextcloud` plugin in the `magneto-skills` repo and the persona in `image/context/nextcloud/CONTEXT.md.tpl`.

## Overview

- Nextcloud 35.0.2, from `nextcloud:35.0.2-apache` (Debian 13, PHP 8.5, Apache prefork), for amd64 and arm64.
- MariaDB 12.3, the newest release that Nextcloud 35 supports.
- Valkey 8.1, a Redis-compatible cache, inside the Nextcloud container. It adds no container and no price.
- An SSH server and a `clouve-ops` account in both containers, which the AI Assistant uses to run `occ` and other commands.

Both base images are pinned to an exact tag. A floating tag would let a newer release ship under the volumes of running deployments at the next rebuild, and a new image upgrades the data as soon as it starts. Raise a tag on purpose, and never to `latest`. If a `--push` build fails with `429 Too Many Requests` on a base image, change only that `FROM` line to `mirror.gcr.io/library/<image:tag>` and say why in a one-line comment.

The Nextcloud image extends the official one, as the packaging guide describes. The official `/entrypoint.sh` stays where it is, and `installer/entrypoint.sh` gets the container ready and then calls it. The official entrypoint copies the code onto the volume, installs or upgrades Nextcloud, runs the hooks in `/docker-entrypoint-hooks.d/` and starts Apache.

## Containers, ports and volumes

| Container | Built from | Port | Volume | Size |
|---|---|---|---|---|
| `nextcloud` | `nextcloud:35.0.2-apache` | 80, public | `nextclouddata` at `/var/www/html` | 100 GB |
| `nextcloud-mariadb` | `mariadb:12.3` | 3306, internal | `dbdata` at `/var/lib/mysql` | 10 GB |

The `nextclouddata` volume holds the code, `config/`, `custom_apps/`, `themes/` and the users' files in `data/`. The sizes are for the smallest plan, and larger plans multiply them. The app asks for `memoryBase: 2` and `cpuBase: 1`, and the database for `memoryBase: 1` and `cpuBase: 0.5`. The app gets more memory because of previews: in a test, 24 photo previews generated at once peaked at about 1 GB. The database has no health check in the manifest, as in the other apps.

The third container, `magneto-agent`, is not in the manifest. The platform adds it to deployments that use the AI Assistant. The local `docker-compose.yml` lists it, so a local run has the same three containers.

## Environment variables

The meaning of each type is in the packaging guide (`../../README.md`, "Environment Variable Types"). Every value is quoted and non-empty, and no name ends in `_PORT`, because the agent drops those.

### nextcloud

| Variable | Manifest value | Type | Used for |
|---|---|---|---|
| `NEXTCLOUD_DB_HOST` | `nextcloud-mariadb` | `containerReference` | The database host |
| `NEXTCLOUD_DB_NAME` | `nextcloud` | `static` | The database name |
| `NEXTCLOUD_DB_USER` | `nextcloud` | `static` | The database user |
| `NEXTCLOUD_DB_PASSWORD` | `nextcloud-mariadb-password` | `secret` | The database password |
| `NEXTCLOUD_URL` | `http://localhost` | `applicationUrl` | The address people use. The platform sets it to the deployment's URL, and to a custom domain once one is added |
| `NEXTCLOUD_ADMIN_USER` | `{user.firstName}_{user.lastName}` | `applicationUsername` | The admin login, cleaned as described below |
| `NEXTCLOUD_ADMIN_EMAIL` | `{user.userEmail}` | `applicationUsername` | The admin's email. It is shown with the password, because email sign-in works |
| `NEXTCLOUD_ADMIN_PASSWORD` | `nextcloud-admin-password` | `applicationPassword` | The admin password at the first install |

### nextcloud-mariadb

| Variable | Manifest value | Type | Used for |
|---|---|---|---|
| `MYSQL_DATABASE` | `nextcloud` | `static` | The database to create |
| `MYSQL_USER` | `nextcloud` | `static` | The database user |
| `MYSQL_PASSWORD` | `nextcloud-mariadb-password` | `secret` | The user's password. It is the same placeholder as `NEXTCLOUD_DB_PASSWORD`, so both containers get one generated value |
| `MYSQL_ROOT_PASSWORD` | `nextcloud-mariadb-root-password` | `secret` | The root password |

The platform also sets `CLOUVE_OPS_PASSWORD` on all three containers, and `MAGNETO_AGENT_*` and `CLV_SIDECAR_*` on the agent. None of them is in the manifest. `NEXTCLOUD_DB_*` reach the agent unchanged, and the persona refers to `NEXTCLOUD_DB_HOST`, `NEXTCLOUD_DB_NAME` and `NEXTCLOUD_DB_USER` in braces, because those are the names the agent can fill in.

The image also reads `PHP_MEMORY_LIMIT` and `PHP_UPLOAD_LIMIT`. The official image defines both as `512M`, and the manifest leaves them alone.

## The admin login

Nextcloud logins allow letters, digits, spaces and `_ . @ ' -`, up to 64 characters. The platform fills `NEXTCLOUD_ADMIN_USER` from the customer's first and last name, and the first install must not fail on whatever arrives. So the entrypoint cleans the name first:

1. A value that still holds `{user.` is an unfilled template, and the login is `admin`.
2. It decodes HTML entities. The platform sends `O'Brien` as `O&apos;Brien`.
3. It transliterates to ASCII with PHP's intl extension, so `José` becomes `Jose`.
4. It replaces every other disallowed character with `_`, collapses runs of spaces and underscores, and trims both ends. A leading hyphen goes too, because `occ` would read a login such as `-x` as an option.
5. It drops a leading `null_` or `undefined_` and a trailing `_null` or `_undefined`, which an empty first or last name leaves behind.
6. It cuts the result to 64 characters. An empty result, or a name Nextcloud refuses (`.`, `..`, `.htaccess` and a few more), becomes `admin`.

| The platform sends | The login is |
|---|---|
| `José_García` | `Jose_Garcia` |
| `Anne_O&apos;Brien` | `Anne_O'Brien` |
| `Иван_Петров` | `Ivan_Petrov` |
| `{user.firstName}_{user.lastName}` unfilled, or nothing | `admin` |

Deployments installed before 5.0.3 can hold the customer's own spelling in their settings, so `occ user:list` is the way to see the real login. The customer can also sign in with their email, which the first install saves for the admin.

## What the start-up does

`installer/entrypoint.sh` runs as root. From release 5.0.3 tini is PID 1 and runs the script as its child. The script never writes a password to a log or a command line, and from 5.0.3 no process but tini holds the admin's, the database's or the clouve-ops password in its environment, with one exception: the first install's child step (step 10). It does these things in order:

1. It puts the cleaned login in `NEXTCLOUD_ADMIN_USER` and the decoded email in `NEXTCLOUD_ADMIN_EMAIL`. Before the first install only (no `version.php` on the volume yet) it also copies the database settings into the `MYSQL_*` variables the official entrypoint reads, and it sizes the preview concurrency (step 4). As the container's first process it then reads Apache's `envvars` and execs tini, which keeps that environment for the container's life and runs the script again as its child. The AI Assistant reads this container's environment from `/proc/1/environ` as soon as sshd answers, and that file shows the environment PID 1 was started with, so the assistant reads the real login and not the customer's spelling, and the same names 5.0.2's PID 1 (Apache) had. tini passes the stop signal on to its child and reaps what SSH sessions leave behind.
2. As tini's child, the script traps the stop signal, copies the passwords into shell variables and takes them, and the `MYSQL_*` copies, out of its environment, so nothing it starts later has one. A missing `NEXTCLOUD_DB_*` variable stops the start. In a start that takes long, the set-up page then goes up on port 80, before the database answers (see [The set-up page](#the-set-up-page)).
3. PHP's limits go into `conf.d/zz-clouve.ini` as plain values: `memory_limit`, `upload_max_filesize` and `post_max_size` from `PHP_MEMORY_LIMIT` and `PHP_UPLOAD_LIMIT`, and `apc.shm_size=64M`. The official `nextcloud.ini` reads them from the environment, which `occ` run through `sudo` doesn't have. Without this file `occ` would run at 128 MB and print a warning on stdout that breaks `--output=json`.
4. Apache's worker count and the preview concurrency follow the container's memory limit (see "Memory limits").
5. Valkey starts, and the script waits up to 30 seconds for a `PING`. It also makes `/run/clouve/tmp` (mode 700, owned by www-data), the private folder for files that carry a secret. If a restore was cut off, it leaves a note for the hooks in `/run/clouve` (see "Starts that were cut off").
6. The clouve-ops sshd starts in the background when `CLOUVE_OPS_PASSWORD` is set. Its script reads the password on its stdin and gives it to `chpasswd` the same way, so sshd holds none. It starts this early so that the assistant can fetch its persona while Nextcloud installs.
7. The script waits up to 5 minutes for the database with a plain PDO connection that reads the password on its stdin, each try bounded to 10 seconds, and exits 1 if nothing answers. Then the install gate decides whether this start installs Nextcloud, does a cut first install again, starts the installed site, or stops (see [Whether a start installs Nextcloud](#whether-a-start-installs-nextcloud)). A first install checks `NEXTCLOUD_ADMIN_PASSWORD` before anything is written. Only a start that goes on changes the volume: if its top folder is root's, it becomes www-data's with mode 1777, as it is in the image. A new Kubernetes disk starts with a top folder of root's (mode 755, holding only `lost+found`), while Docker fills a new volume from the image, so only a cluster install needs this. Without it, www-data couldn't make the init lock in step 9, and the official entrypoint's read-only open of the lock would stop every start. Then, if `config.php` exists, it makes the database settings in that file match `NEXTCLOUD_DB_*`, as www-data with the password on stdin (see "Clones and custom domains").
8. If a backup was cut off, the script turns maintenance mode off and removes the backup's marker (see "Starts that were cut off").
9. www-data makes the init lock file (`nextcloud-init-sync.lock`) a plain file of its own, so the hooks, which run as www-data, can take the lock too. Root never creates anything at that path, because the folder is www-data's (on a new disk, step 2 makes it so): a link swapped in at the right moment would otherwise make root create a file wherever it pointed. The official entrypoint only opens it, read-only. Cron starts in the background (see "Cron").
10. The first install only: a child step, `NEXTCLOUD_UPDATE=1 /entrypoint.sh true`, copies the code onto the volume and installs Nextcloud. The build replaced the official entrypoint's install line with `installer/occ-install.sh`, which gives the two passwords to `occ maintenance:install` on its stdin, as www-data: upstream put them on occ's command line, where anyone who could list processes inside the container saw them. This step is upstream's code, whose helpers keep their environment, so it gets the admin and database passwords in its environment. It runs only on an empty volume and ends before Apache starts. The hooks skip their work in it (they see `CLV_NC_FIRST_INSTALL_STEP=1`), and the next step runs them. The install gate's `installing` comes before this step and `installed` right after it; a step that fails ends the start, and the next start installs again from the start.
11. The official entrypoint runs again, as a child of the script. It upgrades a site with older code, finds nothing to copy, install or upgrade on a site that is up to date, and runs the `before-starting` hook. The script waits for it, because the set-up page is root's and has to stay up until that work is done. If it fails, the start ends with its status and no Apache, or it stops at an app that `occ` can't load (see [An app that keeps Nextcloud from starting](#an-app-that-keeps-nextcloud-from-starting)). When that work is done, the page goes, and the script becomes Apache, tini's child. The official entrypoint gets the command `apache2 -v`, which only prints Apache's version: it does its work only for a command named `apache`. While a restore is cut off and the image's Nextcloud is not the code on the volume, the script starts Apache on the volume's code instead, without the official entrypoint, so no upgrade runs on a half-restored database and the assistant can still reach the pod. The start after the restore upgrades as usual.

The official entrypoint runs as root on www-data's `/var/www/html`, so the build changes three of its lines (`installer/patch-official-entrypoint.sh`, which fails the build when any of them isn't there as expected). It opens the init lock read-only, where `9>` would create, truncate and follow a symlink. It runs the volume's `version.php`, which is PHP that www-data can change, as www-data through upstream's own `run_as`, and stops the start unless that prints a version number. And it installs through `occ-install.sh` (step 10).

### Hooks

The official entrypoint runs these four as www-data, with the environment the root entrypoint passes on, which holds no password from 5.0.3. A hook that exits with a failure ends the start, and the container restarts, except when an app keeps `occ` from working ([below](#an-app-that-keeps-nextcloud-from-starting)). In the first install's child step (step 10 above) the `post-installation` and `before-starting` hooks exit 0 at once, and the `before-starting` hook of the start that follows does their work.

| Hook | Runs | What it does |
|---|---|---|
| `pre-installation` | Before the first install | Deletes `config/CAN_INSTALL`, so a half-finished install can never show the web installer. `occ maintenance:install` works without it. |
| `post-installation` | Once, after the first install | Up to 5.0.2 it ran `nextcloud-config.sh`, then the first-install settings below. From 5.0.3 it runs only in the first install's child step, where it does nothing, and the `before-starting` hook runs both. It always exits 0. |
| `post-upgrade` | After the official entrypoint has upgraded Nextcloud | Runs `db:add-missing-indices`, `db:add-missing-columns`, `db:add-missing-primary-keys` and `maintenance:repair --include-expensive`, then writes the version to the marker `clouve post_upgrade_done`. It always exits 0. |
| `before-starting` | At every start, before Apache | Refuses to start when Nextcloud isn't installed (the install gate stops such a start before the hook; the hook's check stays as a second one). While a restore is cut off it stops nothing: when `occ status` fails or `nextcloud-config.sh` fails, it warns and goes on, so Apache starts and the assistant can reach the pod. Finishes an upgrade that was cut off. Runs `nextcloud-config.sh`. Runs the first-install settings while they aren't done (on a new site, or when a first start was cut off before they were done), and the post-upgrade steps if a start was cut off during them or they never ran for this version. |

The first install sets these, one step at a time. A step that fails logs a warning and the next one runs, because a first install that worked must not turn into a failed start over one setting:

- the admin's email, so email sign-in works;
- background jobs by cron, with the window for heavy daily jobs at 01:00 to 06:00 UTC (`maintenance_window_start=1`), and `maintenance:repair --include-expensive`;
- trash kept at most 30 days and file versions at most 365 days (`trashbin_retention_obligation` as `auto, 30`, `versions_retention_obligation` as `auto, 365`);
- AppAPI (`app_api`) disabled, because Clouve can't run external apps;
- `files_external_allow_create_new_local` off, `files_sharing hide_disabled_user_shares` set to `yes`, the update checker off (the version comes from the image) and `serverid` 1;
- Calendar, Contacts and Team folders (the `groupfolders` app), installed from the Nextcloud app store. If one of them is in `custom_apps/` already, the hook enables that copy instead. The exception is an app whose install didn't end well (the next four items). If the store can't be reached, the start goes on without them, and the AI Assistant can add them later. The three downloads together get 5 minutes, and an app that no time is left for is skipped with a warning. Run from `occ`, Nextcloud sets no time limit on the download itself, so a download server that stalls would otherwise hold up the first start indefinitely. The limit is for all three together because the platform waits 10 minutes for a launch. Each enable, which downloads nothing, is stopped after 5 minutes of its own.
  - An install that was cut off, by the time limit or because the container ended, leaves a part of the app in `custom_apps/`. The hook never switches on such a part (D506-37). It removes the part, and after a container that ended the next start installs the app again. It knows the part by a note, `custom_apps/.clouve-installing-<app>`, which is there from before the install until the copy has passed its check.
  - A cut-off install of Calendar can also leave two empty tables in the database, and every later install then fails with `The table with name ... already exists`. The hook removes them with the part, but only when Calendar has no row in `oc_migrations` and no `installed_version`, and both tables are empty. Their names are in `installer/first-apps.php`, and `tests/nextcloud-store.test.sh` fails when a new Calendar needs others.
  - On a full disk Nextcloud's copy goes on past the files that it can't write, and `app:install` still ends well. Such an app can take the whole site down once it is on. So the hook installs each app switched off, compares its files with the signature that came with them, which is Nextcloud's own check, and enables it only when they match. A copy that doesn't match is removed with a warning, and the start goes on without the app.
  - A start repairs nothing on a site that is set up already. If an older image left an app there with files missing, the AI Assistant can find it and install it again.

The last steps write two markers: the version to the app config value `clouve post_upgrade_done`, because a fresh install needs none of the post-upgrade steps, and the current time to `clouve first_install_done`. A first start cut off before then leaves no marker, so at a later start the `before-starting` hook runs the same steps again under the init lock and writes the markers when they are done. If the start was cut off during the repair, maintenance mode is still on, and the hook turns it off first.

### Starts that were cut off

`occ maintenance:repair` turns maintenance mode on for its whole run and puts back the value it found only at the end. A container killed during a repair leaves maintenance mode on with no upgrade pending: Nextcloud answers every page with 503, and the health check still passes, so nothing restarts it. The first-install settings and the post-upgrade steps both run that repair, so each writes a marker when it finishes, and a later start finishes whatever was left undone:

- `clouve first_install_done` (app config) is missing after a first start cut off during the first-install settings. The `before-starting` hook turns maintenance mode off if it is on, and runs the settings again under the init lock. With that marker missing, Apache hasn't served since the install, so nobody can have turned maintenance mode on deliberately.
- `clouve post_upgrade_done` (app config) holds the version whose post-upgrade steps last ran to the end. The steps delete it first and write it last, so a start cut off during them always leaves it missing, and the `before-starting` hook then turns maintenance mode off if it is on and runs them again under the init lock. (If the steps can't delete the marker, they don't run at all.) When the next start is itself an upgrade, `occ upgrade` keeps the maintenance mode it finds on, so the `post-upgrade` hook turns it off first when the marker is missing. If it can't, the steps still run but write no marker, so a later start tries again. A marker that names another version means the steps never began for this one, as after an upgrade that the AI Assistant finished at runtime with `occ.sh --init-lock upgrade`. The hook then runs them and leaves maintenance mode as it is: someone else turned it on, maybe on purpose. The `post-upgrade` hook, too, leaves maintenance mode alone when it finds the marker there.
- A repair that dies on the way, such as an app's repair step that throws an Error (occ doesn't catch one), leaves maintenance mode on too. The steps then turn it off again. If they can't, they write no marker, so the next start tries again.
- `data/clouve-backups/BACKUP-IN-PROGRESS` belongs to the AI Assistant's `backup.sh`. It writes the file, with the backup's name on the first line, just before it turns maintenance mode on, and removes it just after it turns maintenance mode off. It holds an exclusive `flock` on the file all that time. It writes no marker when it leaves maintenance mode alone (with `--no-maintenance`, or when maintenance mode was already on). A marker still there at a start, with nobody holding its lock, means the backup died with the old container. The root entrypoint, which can enter the root-only backups folder, then turns maintenance mode off, removes the marker and logs one line that names the backup. A marker that is locked belongs to a backup the AI Assistant started in this container, and the root entrypoint leaves it and maintenance mode alone. It reads the name only from a file root owns, and never uses it as a path. While an upgrade is pending, it waits for a later start.
- `data/clouve-backups/RESTORE-IN-PROGRESS` is there after a restore that was cut off or failed half way. Then none of the above runs, so nobody gets into a half-restored instance, and an upgrade to a newer image waits too (step 11). The start still goes on when occ can't run, and the health check counts the pod as healthy, so the assistant can reach it to finish or undo the restore. The hooks run as www-data and can't see into the backups folder, so the root entrypoint leaves a note at `/run/clouve/restore-cut-off` for them.

Don't edit or delete the two `clouve` markers. Without `clouve first_install_done`, the next start applies the first-install defaults again, over any change made since.

### Settings kept in step with the environment

`nextcloud-config.sh` runs at every start from the `before-starting` hook. Nextcloud writes `config.php` only when a value changes, so a restart that changes nothing leaves the file alone.

| Setting | Value |
|---|---|
| `dbhost`, `dbname`, `dbuser`, `dbpassword` | From `NEXTCLOUD_DB_*`, set by the root entrypoint before the hooks run (step 7 of the start-up), not by this script, from 5.0.3. A clone gets a new database host in its environment and keeps the old one in `config.php`. |
| `overwrite.cli.url` | `NEXTCLOUD_URL`. A change logs `Nextcloud URL has changed: <old> -> <new>`, the line `./test.sh` looks for. |
| `overwriteprotocol` | `https` when the URL is https. Removed when it is http, so local runs work. |
| `trusted_domains` | `localhost` and the URL's host, each added when missing. Nothing is removed, so a custom domain added later leaves the Clouve host working. With a domain chosen at the install, the Clouve host answers HTTP 400 (see "Clones and custom domains"). |
| `trusted_proxies`, indexes 0 to 2 | `10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`, the ranges the image's Apache already trusts for `X-Real-IP`. |
| `memcache.distributed`, `memcache.locking` | `\OC\Memcache\Redis`, which talks to Valkey. |
| `redis` | `host` is `/run/clouve/valkey/valkey.sock` and `port` is `0`, a unix socket. |
| `preview_concurrency_new`, `preview_concurrency_all` | From the memory limit (see "Memory limits"). |
| `files.chunked_upload.max_size` | `41943040` (40 MiB) when it is unset, 0 or less (chunking off) or above 50 MiB. A value from 1 byte to 50 MiB stays (see "Uploads"). |

A hand edit of these keys reverts at the next restart, with two exceptions: `trusted_domains` only gets its two entries back and keeps any extra ones, and a chunk size from 1 byte to 50 MiB stays. `overwritehost` stays unset on purpose. It would make every Host trusted, but once a customer adds a custom domain whose DNS isn't live yet, logins on the Clouve host would redirect to a host that doesn't resolve.

The script gets no database password and needs none from 5.0.3. Up to 5.0.2 it set the four database settings itself, through a mode 600 JSON file in `/run/clouve/tmp` that `occ config:import` read; the next start still deletes any such file that a killed run of an older image left behind. The script exits 1 only when `occ` won't start. Every other failure is a warning, and the script goes on with the next setting.

### Clones and custom domains

When a customer adds a custom domain, the platform replaces the Clouve host with the new one in the app's environment and restarts the app, and the ingress keeps serving both hosts. The next start sets `overwrite.cli.url`, adds the new host to `trusted_domains` and keeps the old one. A later change back adds nothing and logs the change line again. `./test.sh apps/nextcloud` runs that round trip locally.

When the customer chooses a custom domain at the install, the platform sets it before the app's first start. `NEXTCLOUD_URL` then never holds the Clouve host, and no other setting in the container names it. So `trusted_domains` has only `localhost` and the domain, and Nextcloud answers the Clouve host with HTTP 400, even while the domain's DNS isn't live yet. To open the site there, add the host with `occ config:system:set trusted_domains 2 --value=<the Clouve host>`. Index 2 is free after such an install; if a host was added since, use the next free index, or the command replaces that host. The image keeps extra entries.

A clone copies the volumes and rewrites the environment to new hosts, but `config.php` on the copied volume still names the old database. `occ` can't start against a database it can't reach, not even for `config:system:set`. So once the database answers, the entrypoint fixes the four database settings in `config.php` with a short PHP script that doesn't use `occ`, before the official entrypoint runs. The script runs as www-data and never as root, because `config.php` is code that www-data can change. The password reaches it on its stdin. It replaces the file by rename, so a failure leaves `config.php` as it was, and the file keeps its owner and mode. It runs at every start, before the official entrypoint and the hooks, so `nextcloud-config.sh` no longer needs a repair of its own.

### Memory limits

At every start the entrypoint reads the container's memory limit (cgroup v2 `memory.max`, then v1; `max` or no file means no limit). Apache's `MaxRequestWorkers` is the limit in MB divided by 50, at least 10 and at most 150, and `ServerLimit` matches it. `preview_concurrency_new` and `preview_concurrency_all` are 1 and 2 below 1536 MB, 2 and 4 below 3584 MB, and 4 and 8 from there up.

| Memory limit | Apache workers | `preview_concurrency_new` / `_all` |
|---|---|---|
| 512 MB | 10 | 1 / 2 |
| 1 GB | 20 | 1 / 2 |
| 2 GB | 40 | 2 / 4 |
| 4 GB | 81 | 4 / 8 |
| 8 GB or more, or no limit | 150 | 4 / 8 |

The database wrapper reads its own limit the same way and sizes InnoDB's buffer pool at a quarter of it, between 128 MB and 4096 MB (256 MB with no limit).

## Cron, Valkey and the health check

### Cron

Background jobs run from cron every 5 minutes. BusyBox `crond` runs the image's crontab for www-data (`*/5 * * * * php -f /var/www/html/cron.php`), and its jobs inherit the container's environment.

The entrypoint starts `crond` in the background, but only once `config.php` says `'installed' => true` and the volume's `version.php` is identical to the image's. On a start that upgrades, `config.php` already says installed while the official entrypoint is still copying the new code over the old, and `cron.php` must not run on that mix. `version.php` is the last file the copy writes. After that, `cron.php` skips itself until `occ upgrade` is done.

### Valkey

Valkey listens on a unix socket, `/run/clouve/valkey/valkey.sock` (mode 700, owned by www-data), and has no TCP port. It keeps nothing on disk, is capped at 128 MB and drops the least recently used key when it fills, because it holds only cache entries and short file locks. `start-valkey.sh` restarts it a second after any exit and logs one `[valkey] exited` line each time.

Web requests, cron and the assistant's `occ` commands share this one cache and lock store. Without a shared cache, `occ` changes reach the web pages late: mounts after up to 5 minutes, group names after 10 and user display names after up to 24 hours.

### The health check

The platform makes its startup, readiness and liveness probes from `x-clouve-healthcheck` (the repo's README, "Health Checks and Readiness"). It is a command and not an HTTP check, because kubelet sends the pod's IP as the Host header and Nextcloud answers any host outside `trusted_domains` with HTTP 400. The platform runs it as `sh -c /clouve/nextcloud/installer/healthcheck.sh`, and sh is dash, so the script stays POSIX. It reports:

0. Healthy while the install gate's record (`_oc_upgrade`, a folder of root's with mode 700) holds a stop's note: the start stopped on purpose and waits for Clouve support with the stand-in's page on port 80, and a restart can't help. Healthy too while it holds `installing` and no `installed`: a first install or its redo runs, and the set-up's own limit, not the probe, ends one that hangs.
1. Healthy while a restore is cut off, whatever else is true: the assistant's `RESTORE-IN-PROGRESS` says so, when it is a file of root's in a folder only root can write to. The root entrypoint's note in `/run/clouve` doesn't count: it is for the hooks, and it stays until the next start, also after a restore that the assistant finished without one. Nextcloud can't work while a restore is cut off, a restart can't help, and a pod that isn't Ready has no address for the assistant.
2. Healthy while the init lock is held, whatever else is true. The official entrypoint holds the lock during an install and an upgrade, the `before-starting` hook takes it to recover an interrupted upgrade, and the assistant's backups, restores and long `occ` jobs take it too. A container killed halfway through such a job is worse off than one that waits. The lock file is www-data's, so the probe asks it as www-data, with a shared lock that it gives up after 3 seconds, and only on a plain file: it never creates the file, it follows a link there only with www-data's rights, and liveness and readiness, which run at the same moment, never take the lock from each other. Only flock's "held" counts. For the same reason the build makes the official entrypoint open the lock read-only. At every start the official entrypoint also takes the lock for a moment, to compare the versions. On a plain start no page is up then, so the root entrypoint leaves the note `/run/clouve/plain-start` until a page goes up or Apache starts. While the note is there, the probe waits up to 6 seconds for the lock, and only a lock that is still held after that counts: a long job of the assistant's. The note is root's, in a folder only root can write to, and each start makes or removes it in its first step.
3. Unhealthy when Valkey doesn't answer `PING` within 3 seconds.
4. Otherwise it fetches `http://127.0.0.1/status.php` with `Host: localhost`, and it is healthy when the answer is HTTP 200 and the JSON says `"installed":true`. Maintenance mode and a pending upgrade also answer 200, so they count as healthy. A database that is down answers HTTP 500, and no answer at all is unhealthy.

The agent-enabled siblings sit behind headless Services, so a pod that isn't Ready drops out of DNS and the assistant loses its SSH connection to it. That is why a pod in maintenance mode has to stay healthy: it is the one the assistant needs to fix. The pod is also Ready during a first install or an upgrade, before Apache listens, because a liveness kill in the middle of one would do more harm. From release 5.0.6 [the set-up page](#the-set-up-page) answers on port 80 all that time. Before, nothing did during an upgrade or a first launch's last steps, and the ingress returned 502. A failing probe prints its reason on stderr, which kubelet shows in the probe-failed event.

The manifest numbers are `initialDelay` 60, `interval` 30, `timeout` 15, `failureThreshold` 15 and `successThreshold` 1. In a version published from release 5.0.6 on, the startup probe runs the command every 3 seconds until it passes once. After that the readiness probe runs with no delay, and the liveness probe once 60 seconds have passed since the container started. An earlier version keeps the two probes it was published with, readiness and liveness, both with the 60-second delay. A container that refuses the check from the start is restarted after about 10 minutes, or after about 8.5 in a version published before 5.0.6.

### The set-up page

The health check passes in several states in which Apache isn't running yet. The platform's wait at the end of a launch or an upgrade takes a passing check and a closed port for a finished start, so from release 5.0.6 the stand-in's page "Nextcloud is being set up" is on port 80 while the check can pass before Apache has the port (D506-12). The gaps that are left are short or rare:

- A start that is healthy from what an earlier one left (a stop's note, a first install or a restore that was cut off) passes for a fraction of a second before the page is up.
- When a start stops, at the install gate or at an app that `occ` can't load, the port is closed for a moment while the stopped page takes over.
- When the assistant holds the init lock during a plain start, the check passes after 6 seconds, and the start waits with no page until the assistant's job ends.
- When the assistant begins a restore during a plain start, the restore's marker makes the check pass at once, with no page until Apache starts.

The page answers `/` and `/status.php` with 200 and anything else with 503, and every answer has the header `X-Clouve-Standin: nextcloud`. It goes up in one of two ways:

- **At the end of step 2 of the start-up**, before the database answers, when `nc_long_start` (`installer/install-record.sh`) says that the start takes long: a first install, its redo, an upgrade (the volume's `version.php` isn't the image's), a start after a stop, or one with a cut-off restore. It reads files only.
- **When the `before-starting` hook asks for it**, before it finishes an upgrade, the first-install settings or the post-upgrade steps that an earlier start left undone. Only `occ` can tell that, so it is known late. The hook runs as www-data, which can't start the page, so it makes `/run/clouve/tmp/page-wanted` and waits for the root entrypoint's `/run/clouve/page-answer`, 20 seconds at most. Without an answer it logs a warning and does its work anyway.

The page stays up until the hooks have ended, right before Apache takes the port. That hand-over closes the port for about a second. The check fails then, except in a start with a cut-off restore, where it always passes. A plain restart of an installed site shows no page. A visitor sees the page in place of an error, and the page never changes what the health check says.

### Reloading Apache

Valkey's restart loop and `crond` ignore SIGHUP. Apache, once it serves (PID 1 up to 5.0.2; from 5.0.3 tini's child, and tini passes a `kill -HUP 1` on to it), answers an ungraceful restart (`apache2ctl restart` or `kill -HUP 1`) by sending SIGHUP to every process in its process group, and in this container that is every process the entrypoint started. Never run either command here. If Apache has to reload, run `apache2ctl graceful`, and only when Apache serves: PID 1 is apache2, or PID 1 is tini and a process of root's named apache2 has PID 1 for its parent (`tests/lib/apache-ready.sh` has the rule). While an install or an upgrade runs, Apache is not up yet, and `graceful` then starts an Apache of its own.

## The AI Assistant's SSH channel

Both images ship `openssh-server`, `sudo` and a `clouve-ops` account with passwordless sudo, so the assistant has effective root in the containers, held back only by the safety rules in its persona and skill. The password is `CLOUVE_OPS_PASSWORD`. The platform generates it and sets it on all three containers, and `start-clouve-ops-sshd.sh` applies it with `chpasswd` and runs `sshd -D`. The script starts sshd only when the variable is set.

- Each container makes its own SSH host keys when it starts (`ssh-keygen -A`). The images contain none, so no two deployments share a host key. A container that starts from the image again makes new keys. That happens at every restart on Kubernetes, and on Docker when the container is recreated (a plain `docker restart` keeps them). A saved key would then be stale, so the persona has the assistant connect with `UserKnownHostsFile=/dev/null` and `StrictHostKeyChecking=accept-new`: it saves no key and accepts the current one.
- In the database container, the entrypoint removes `CLOUVE_OPS_PASSWORD` from its own environment right after it starts the SSH kit. The kit was forked with the variable and keeps its own copy, which it gives to `chpasswd`, so the removal doesn't wait for it. The password logs in as `clouve-ops`, who has passwordless sudo, so any process that could read it could get root, and mariadbd would otherwise carry it: anything running as `mysql` can read mariadbd's environment. The official MariaDB entrypoint already drops its own passwords before it starts mariadbd. The nextcloud container's script takes the password out of its environment in step 2 of [What the start-up does](#what-the-start-up-does), before Valkey starts in step 5, and its SSH kit reads the password on its stdin (step 6), so no www-data process (Apache's PHP, the hooks, cron jobs) inherits it. The assistant doesn't need the variable from either container, because its environment reader skips it.
- `sudo` resets the environment, so `occ` run over SSH has none of the container's variables. That is why PHP's limits are plain values in `zz-clouve.ini`, and why the cache, URL and database settings live in `config.php`. `occ` then sees the same limits and settings as Apache, prints clean JSON with `--output=json` and uses the same Valkey. The assistant runs it as `sudo -u www-data php /var/www/html/occ ... -n`.

## Apache

The image adds two things to Apache's configuration when it is built, and the entrypoint adds a third at every start.

- An HSTS header, `max-age=15552000` without `includeSubDomains`. It is for Nextcloud's setup check, which falls back to `http://localhost` when it can't reach the public URL. The ingress sends its own header on TLS hosts.
- A rewrite rule inside `<VirtualHost *:80>` (`apache-wellknown.inc`) that sends `/.well-known/caldav` and `/.well-known/carddav` to `https://<host>/remote.php/dav/`. It applies only when `X-Forwarded-Proto` is `https`, so local http runs keep the stock redirect. Without it, calendar and contacts apps behind the TLS ingress are redirected to `http://`. A file in `conf-enabled` has no effect on this, so the Dockerfile inserts the rule into the default site and fails the build if the insert doesn't apply.
- `conf-enabled/zz-clouve-mpm.conf`, which the entrypoint writes at every start from the container's memory limit. It sets `ServerLimit` and `MaxRequestWorkers` (see "Memory limits").

## Uploads

The platform's ingress caps a request body at 50 MB and gives up on a connection that stays quiet for 60 seconds, and TLS ends there. That is no limit on a long transfer: a 200 MiB download through the AI Assistant's Files pane that took almost 4 minutes arrived whole on the test cluster. Nextcloud's default upload chunk is 100 MiB, which the cap would refuse. So at every start `nextcloud-config.sh` sets the system key `files.chunked_upload.max_size` to 40 MiB (41943040 bytes) when it is unset, above 50 MiB, or 0 or less. A value of 0 or less turns chunking off: the web UI then sends each file as one request, and anything over 50 MiB would get HTTP 413 too. With 40 MiB, the web UI uploads large files in chunks that fit. A value an admin sets from 1 byte to 50 MiB stays. Nextcloud 35 reads only this key: the older app key `files max_chunk_size` has no effect. A desktop or WebDAV client that sends bigger single requests gets HTTP 413 until its chunk size is lowered. The cap belongs to the platform, not to the image. PHP (`upload_max_filesize` and `post_max_size`, 512M) and Apache (`LimitRequestBody`, 1 GiB) both allow more.

## Whether a start installs Nextcloud

The official entrypoint copies `version.php` onto the volume before it runs the install. Up to 5.0.2, a first start cut off after that, or an install that failed, left a volume that every later start took for installed: the `before-starting` hook refused to start it, and the container restarted over and over. And `www-data`, which owns the volume, could remove `version.php` or the `'installed' => true` line and have the next start install over the site with the owner's password.

From 5.0.3 the root entrypoint decides with the install gate (`installer/install-gate.sh`, the same file as the Moodle, Gibbon, ownCloud, Odoo and WordPress images'; Nextcloud's side is `installer/install-record.sh`). Root keeps a record in `/var/www/html/_oc_upgrade/` ([Where the record is](#where-the-record-is)), a folder of root's with mode 700: `installing` (written before the install's first write), `installed` (written when the first install's child step ends, before any of the site's code has served), `last-good` (each start that finds the site installed) and `needs-attention` (the note of a start that stops). Each holds a UTC time. Anything at that name but a folder of root's with mode 700 is moved aside and never read, and the official entrypoint's `rsync` of new code leaves the folder alone (the build adds it to the upgrade's exclude list).

Nextcloud counts as installed when the volume has `version.php` and `config.php`, read as www-data, says `'installed' => true`. Each start decides, in this order:

1. `installed` is in the record: the site starts when Nextcloud counts as installed, and stops when it doesn't.
2. `installing` without `installed`: a first install was cut off. The start logs
   `[clouve-start] Nextcloud's first install on this volume was cut off on <YYYY-MM-DD HH:MM> UTC, so it is done again from the start: the cut install's tables and files are removed first.`,
   waits until the site's database user runs no other statement, drops every `oc_` table, empties `/var/www/html` (the record and `lost+found` stay) and installs again.
3. No record: a site that counts as installed (every site installed before 5.0.3) gets `installed` and starts. A new volume and a database with no `oc_` table get a first install. Anything else stops.

A first install checks `NEXTCLOUD_ADMIN_PASSWORD` before it writes anything on the site. With none, the start stops as described below, with this line, and the next start installs Nextcloud once the deployment's settings have a password:
`[clouve-start] STOPPED nextcloud: NEXTCLOUD_ADMIN_PASSWORD is empty, so Nextcloud isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed.`

While a first install or its redo runs, the stand-in (`/clouve/standin`, the same files as the other gate images') shows "Nextcloud is being set up" on port 80 (see [The set-up page](#the-set-up-page)). The set-up has a limit, 40 minutes (`CLOUVE_INSTALL_LIMIT_SECONDS` sets another, from 30 to 86400 seconds). First installs measured by `tests/install-gate.test.sh` took 31 seconds with no network; the app-store downloads of the first-install settings come later, in the `before-starting` hook, outside the limit. Past the limit the start stops with
`[clouve-start] STOPPED nextcloud: Nextcloud's first install didn't finish within 40 minutes, so it was stopped and nothing more was changed. The site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs Nextcloud again from the start.`

A start that stops changes nothing on the site, so no start ever shows Nextcloud's web installer. It logs one `[clouve-start] STOPPED nextcloud: <reason>` line on the container's stdout, leaves the note `_oc_upgrade/needs-attention` (`reason`, `since`, `from`, `to`, `kind=repair`, `last_good`), keeps sshd up for the AI Assistant and starts no cron and no Apache, while the stand-in shows "Nextcloud needs Clouve support" on port 80. The health check passes on that page, so the pod isn't restarted, and every later start stops the same way until support acts. The line names what is gone (`version.php`, the installed setting in `config.php`, both, or `config.php`) and what support does:

`[clouve-start] STOPPED nextcloud: version.php is gone, but this volume already holds a site, so it isn't installed again. An install would run the site's own files with the owner's password. Nothing was changed. Clouve support puts the missing piece back from the image, which keeps everything on the site.`

That is the repair below. When `config.php` is gone, the instance's secret and password salt went with it, and the line ends with the restore from a backup instead. On a site with no record, the line ends with the steps for a first install cut before 5.0.3: "There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the site never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support restores it from a backup."

### Where the record is

From 5.0.6 the record is in `_oc_upgrade/`. Up to 5.0.5 it was in `.clouve-state/`, as in the other images. Nextcloud's own check of its files (`occ integrity:check-core`, the admin's overview and a daily job) reads `/var/www/html` as www-data, and it ends with an exception at a folder it can't open. So the overview of every site said "Some files have not passed the integrity check", and a file that really was changed was never named (D506-120). The check leaves out a few top folders by name. `_oc_upgrade` is one of them, and nothing in Nextcloud writes to it or removes it. It isn't left over from an upgrade, whatever its name says: never remove it.

The first start on 5.0.6 moves the old folder there before anything reads it, and logs one line. Only a folder of root's with mode 700 moves. When both folders are there, after a way back to an older image, the one that was written last counts, and `.clouve-state` when both have the same time. If that one says neither `installed` nor `installing`, the start takes that from the other one. It takes `last-good` from there too when the one that counts has none. When the move fails, on a read-only disk for example, the start ends with an ERROR line and the next one tries again.

Nextcloud runs its check again once a day, so the overview clears within a day of the upgrade, or at once with Rescan. When the daily check finds a changed or an added file, Nextcloud gives the site's admins a notice, and an email where the site can send. The check doesn't leave out what a start moved aside, such as `_oc_upgrade.aside-<time>-<pid>`: it names the files in there. Look at what is in such a folder before you remove it.

### Putting back what a stop names

As root in the waiting Nextcloud container (`kubectl exec` or `docker exec`, where the deployment's settings are in the environment), then restart the container:

```bash
/clouve/nextcloud/installer/repair.sh
```

It works only on a site the gate recorded as installed. It copies `version.php` back from the image when `config.php`'s version is the image's, and puts `'installed' => true` back in `config.php` when the database still has Nextcloud's tables and a user. The rest of `config.php` stays as it is: it is read as text and written as www-data, never included or written by root. Anything else changes nothing and says why in one `[clouve-repair]` line.

### A first install that was stopped part way

The gate does a cut first install again by itself only when its record says one began. For a site that 5.0.2 cut, support says so with `installer/redo-first-install.sh`, which checks first, with positive evidence, that nobody has used the site: the redo removes every `oc_` table and everything on the volume, every user's files included.

1. Take a backup of the deployment from its Backups tab, and keep it until the redone site is checked.
2. As root in the Nextcloud container, run the checks. They change nothing:
   ```bash
   /clouve/nextcloud/installer/redo-first-install.sh
   ```
   Each check prints one line, OK or REFUSED: the database answers; `oc_users` has at most the install's admin; `oc_authtoken` has no row (nobody has signed in); `data/` holds no user's file but the skeleton files a new account gets. The last line starts `[clouve-redo] Every check passed.` or `[clouve-redo] Some checks failed`. When one fails, don't go on: the site may have been used, and it needs the repair or the restore from a backup.
3. Record the redo, then restart the container:
   ```bash
   /clouve/nextcloud/installer/redo-first-install.sh --apply
   ```
   The next start logs the redo's line, removes the cut install's tables and files, installs Nextcloud and serves it, and removes the stop's note.

For a local run with nothing to keep, `./start.sh nextcloud --cleanup` is quicker: it removes all the volumes and starts again.

### An app that keeps Nextcloud from starting

`occ` loads every app that is on before it runs a command. An app in `custom_apps/` with files missing ends every `occ` command, and so does one with code that PHP refuses. An `app:update` leaves the first when the container ends inside its copy, and a faulty release brings the second. Up to 5.0.5 such an app also ended every start seconds after it began, and SSH with it. From 5.0.6 the start stops instead (D506-89), like the install gate's stops above, but the note says `kind=app`:

`[clouve-start] STOPPED nextcloud: the app calendar keeps Nextcloud from starting: some of its files are missing, or PHP can't run them. Nothing was changed. The AI Assistant or Clouve support can move the app's folder out of the way and start the container again. Nextcloud then runs without calendar, and the app's data stays.`

The `before-starting` hook reads the app from occ's error: an exception that nothing caught, or a fatal error of PHP, has to name a file under `custom_apps/<app>/`. An app that is only in the stack trace doesn't count, because it may have asked a database that went away. After a cut-off copy of Team folders the error can name no file of the app, only a class that isn't there, such as `OCA\GroupFolders\Folder\FolderManager`. Then the app is the one folder in `custom_apps/` whose `appinfo/info.xml` has that namespace, or whose name fits it when `info.xml` has none or is missing, empty or cut off. Two such folders count as none, and a folder whose name begins with a dot doesn't count. The hook leaves the app's id in `/run/clouve/tmp/broken-app`, and the root entrypoint stops only when that is an app id and the database says that the app is on. When `occ` fails for any other reason, the start ends and the container restarts, and a cut-off restore still lets the start go on. The start itself switches no app off, moves no folder and changes no table.

The AI Assistant repairs this with its skill (`install-or-update-app.md`, "When occ itself stops at the app"). By hand, as root in the waiting container, with the app that the note names:

```bash
app=calendar
sudo -u www-data mv -T "/var/www/html/custom_apps/$app" "/var/www/html/custom_apps/.$app.moved-aside"
kill -TERM 1
```

`kill` ends the wait, and the container starts again. The next start looks again: it removes the note and serves Nextcloud without the app, or it stops at the next app that `occ` can't load. After that, `occ app:disable` and `occ app:install` bring the app back in a release that works, and its settings and tables are still there.

### The way back to 5.0.5

5.0.5's image keeps its record in `.clouve-state/` and doesn't read `_oc_upgrade/`. It starts an installed site, makes a record of its own, and logs that `_oc_upgrade` looks like Nextcloud's state folder under another name. Leave that folder where it is: the next start on 5.0.6 makes one record of the two. A site whose first install was cut off, or whose volume holds only a stop's note, stops on 5.0.5 instead of installing, because `_oc_upgrade` counts as content there. 5.0.5's `redo-first-install.sh` doesn't help: the redo can't remove that folder. Nothing is lost, and the next start on 5.0.6 goes on with the install (`tests/nextcloud-record.test.sh`, old, stop and cut).

### The way back to 5.0.2

5.0.2's image ignores the record and starts a site 5.0.3 installed as it always did (`tests/install-gate.test.sh`, upgrade). A later start of 5.0.3 finds its record as it left it.

## A half-finished first install

From 5.0.3 the install gate handles a first install that was cut off or failed, and stops a start on a volume that holds a Nextcloud that isn't installed (see [Whether a start installs Nextcloud](#whether-a-start-installs-nextcloud)). The `pre-installation` hook still deletes `config/CAN_INSTALL` before every first install, so the web installer has no way to open, and the `before-starting` hook still checks `occ status` as a second guard: when Nextcloud isn't installed it logs `Nextcloud is not installed; refusing to start. See apps/nextcloud/README.md, "A half-finished first install".` and exits 1. For a site whose first install was cut before 5.0.3, follow [A first install that was stopped part way](#a-first-install-that-was-stopped-part-way). Never reset a site that has users or files: restore it from a backup instead.

## Upgrades

The Nextcloud version comes from the image. Nothing re-applies a newer manifest to a running deployment, and only a new image reaches it, so any setting added later needs a default in the image.

To upgrade, raise the tag on the `FROM` line of `image/Dockerfile` and `appVersion` in `clv-docker-compose.yml`. They must name the same version, and `tests/nextcloud-manifest.test.sh` checks that. Then build and publish the images like any other app. Take a backup first; the AI Assistant has a script for it in its skill.

- One major version at a time. When the image is more than one major ahead of the volume (35 to 37, say), the official entrypoint prints an error and exits, and it refuses to downgrade. Go through each major in turn: 34 to 35, then 35 to 36.
- At the next start the official entrypoint copies the new code over the old and deletes the files it doesn't know, except `config/`, `data/`, `custom_apps/`, `themes/` and `version.php`. Don't keep your own files elsewhere in `/var/www/html`. Then it runs `occ upgrade`, and the `post-upgrade` hook adds the indexes, columns and primary keys the new version expects and runs the expensive repairs. From release 5.0.6 visitors see [the set-up page](#the-set-up-page) until Nextcloud is back.
- Every `occ upgrade` (the official entrypoint's, or the recovery's below) also updates each enabled app that has a newer release in the app store, with no time limit on the download when it runs from `occ` (`lib/private/Installer.php:238`). A download server that stalls then holds the init lock and keeps the site down while the probe reports healthy, and the image can't put a limit on the official entrypoint's own upgrade.
- The web updater is off (the official image disables it), and so is the update checker.
- The database image upgrades itself the same way: `MARIADB_AUTO_UPGRADE=1` is set in the image, and the official MariaDB entrypoint runs `mariadb-upgrade` when a newer engine starts on an older data directory.

### An upgrade that is cut off

The official entrypoint copies `version.php` before it runs `occ upgrade`, so a killed upgrade is never retried. It leaves maintenance mode on, the old version in `config.php` and log level 0. The `before-starting` hook finds this at the next start, because `occ status` says `needsDbUpgrade`, and finishes the job:

- It first turns maintenance mode off, and sets the log level back to 2 if it was 0. Nobody can use Nextcloud in the meantime: Apache isn't running yet, and while an upgrade is pending, Nextcloud's pages only say that it needs `occ upgrade`.
- It runs `occ upgrade` again while holding the init lock, so the health check counts the start as healthy for as long as the upgrade takes. `occ upgrade` then works as it does from the official entrypoint: it turns maintenance mode on, turns it off once the upgrade has worked, and puts back the log level it found. Run with maintenance mode already on, it would leave it on, and a second kill during the slow steps below would leave Nextcloud in maintenance mode with no pending upgrade for the next start to finish. So if maintenance mode doesn't go off before the upgrade, the hook tries again once the upgrade has worked.
- When the upgrade works, it runs the post-upgrade steps (the same four commands as the `post-upgrade` hook) under the same lock. A start cut off during them leaves the marker `clouve post_upgrade_done` missing, and the next start runs them again (see "Starts that were cut off").
- When the upgrade fails, it stays pending. Maintenance mode is on if the upgrade itself failed, and off if `occ upgrade` never got that far (flock couldn't open the lock file, or PHP died while occ started). Either way nobody can use Nextcloud until the upgrade is done. The hook logs a warning, sets the log level back if a crash left it at 0, and the start goes on. The pod stays reachable, so the AI Assistant can SSH in and find the cause. Then, as rule 4 of its persona says, it turns maintenance mode off (and the log level from 0 back to 2) and runs the upgrade under the init lock. The order matters: a successful `occ upgrade` that starts with maintenance mode on leaves it on.
- While `data/clouve-backups/RESTORE-IN-PROGRESS` exists, a restore was cut off. The hook then leaves the pending upgrade and maintenance mode alone, because finishing either one would let people into a half-restored instance. It learns of the marker from the root entrypoint's note, because www-data can't see into the backups folder.

## The database image

`image/mariadb/` builds `nextcloud-mariadb` from `mariadb:12.3`, the newest MariaDB that Nextcloud 35 supports (10.11 to 12.3).

- `/etc/mysql/conf.d/nextcloud.cnf` sets what Nextcloud needs: `READ-COMMITTED` isolation, the `ROW` binlog format, utf8mb4 with the `utf8mb4_bin` collation, one file per table, a 256M redo log (the server info check warns about anything below 128M), 200 connections and no name resolution.
- The wrapper `entrypoint.sh` writes `innodb_buffer_pool_size` to `/etc/mysql/conf.d/zz-clouve-memory.cnf` at every start (see "Memory limits"), starts the clouve-ops sshd, removes `CLOUVE_OPS_PASSWORD` from its own environment and then runs the official MariaDB entrypoint. If it can't write the file, MariaDB starts with its default pool.
- `MARIADB_AUTO_UPGRADE=1` is set in the image, not the manifest, for the reason given under "Upgrades".
- The clouve-ops sshd kit is copied from the WordPress images, with only the comments that name WordPress changed.

## Running locally

```bash
cd magneto
./build.sh nextcloud    # builds nextcloud and nextcloud-mariadb for this machine
./start.sh nextcloud    # starts nextcloud, nextcloud-mariadb and magneto-agent
```

The first start copies Nextcloud onto the volume, installs it and downloads the three apps, which takes about a minute. Watch `docker logs -f nextcloud_app` for `resuming normal operations`. A `healthy` status doesn't mean Nextcloud is ready yet, because the health check reports healthy while an install or upgrade holds the init lock.

| What | Where | Login |
|---|---|---|
| Nextcloud | http://localhost:8080 | `admin` / `Admin@123`, email `admin@example.com` |
| AI Assistant | http://localhost:8081 | `admin` / `Admin@123` |
| Database | `nextcloud-mariadb`, inside the compose network | `nextcloud` / `nextcloud_password`, root password `root_password` |
| clouve-ops over SSH | between the three containers | `clouve-ops` / `clouve_ops_dev_password` |

`NEXTCLOUD_URL` is `http://${TEST_DOMAIN:-t1.test.clv}:${TEST_PORT:-8080}`, so Nextcloud's own address is `http://t1.test.clv:8080` unless you set `TEST_DOMAIN` and `TEST_PORT`. Use `http://localhost:8080` in the browser: `localhost` is always a trusted domain, and `t1.test.clv` works only where that name resolves to your machine. These logins are for local runs only. On a Clouve deployment the platform generates the passwords and shows the login on the dashboard.

The AI Assistant needs model access, which a local run takes from your shell. A Clouve deployment uses a managed key and never reads these:

```bash
export MAGNETO_AGENT_LLM_BASE_URL=https://llm.example.com MAGNETO_AGENT_LLM_KEY=<litellm-key>
# or: export ANTHROPIC_API_KEY=<your-anthropic-key>
./start.sh nextcloud
```

Commands you are likely to need:

```bash
docker exec -u www-data nextcloud_app php occ status --output=json
docker exec -u www-data nextcloud_app php occ app:list
./stop.sh nextcloud                # stop and keep the data
./stop.sh nextcloud --cleanup      # stop and delete the volumes
./test.sh apps/nextcloud           # change the URL and check the log line
./test.sh apps/nextcloud custom.domain.com custom2.domain.com 8090
```

## Files

```
nextcloud/
├── README.md                       # This file
├── logo.png                        # 256x256, rendered from Nextcloud's logo.svg
├── docker-compose.yml              # Local run: nextcloud, nextcloud-mariadb and magneto-agent
├── clv-docker-compose.yml          # Marketplace manifest
└── image/
    ├── Dockerfile                  # The Nextcloud image
    ├── build.config                # Image names for build.sh
    ├── context/nextcloud/
    │   └── CONTEXT.md.tpl          # The AI Assistant's persona
    ├── installer/
    │   ├── entrypoint.sh           # Root wrapper around the official entrypoint
    │   ├── install-gate.sh         # The install gate (shared, byte for byte, with the other gate images)
    │   ├── install-record.sh       # Nextcloud's own test and the redo of a cut first install
    │   ├── repair.sh               # Support's step: puts back what a stop names
    │   ├── redo-first-install.sh   # Support's step for a first install cut before 5.0.3
    │   ├── clouve-signal.sh        # The signal writer: only Clouve's signal lines reach stdout
    │   ├── lib.sh                  # Shared functions: admin name, URLs, sizing, occ helpers
    │   ├── nextcloud-config.sh     # The settings kept in step with the environment
    │   ├── healthcheck.sh          # The startup, readiness and liveness probe
    │   ├── patch-official-entrypoint.sh  # The build's three edits to the official entrypoint
    │   ├── occ-install.sh          # The first install, with the passwords on occ-install.php's stdin
    │   ├── occ-install.php         # Builds maintenance:install's arguments in PHP and runs occ's console
    │   ├── first-apps.php          # Checks a new app's files, and removes the tables of a cut-off install
    │   ├── start-cron.sh           # Waits for an installed site of the image's version, then becomes crond
    │   ├── start-valkey.sh         # Starts Valkey and restarts it when it exits
    │   ├── valkey.conf
    │   ├── start-clouve-ops-sshd.sh
    │   ├── clouve-ops-sshd.conf
    │   ├── apache-clouve.conf      # The HSTS header
    │   ├── apache-wellknown.inc    # The CalDAV and CardDAV discovery redirect
    │   └── hooks/                  # pre-installation, post-installation, post-upgrade, before-starting
    ├── standin/                    # The stand-in's page while Nextcloud is stopped or being set up
    └── mariadb/
        ├── Dockerfile              # The database image
        ├── entrypoint.sh           # Sizes the buffer pool, starts the ops sshd, runs the official entrypoint
        ├── nextcloud.cnf
        ├── start-clouve-ops-sshd.sh
        └── clouve-ops-sshd.conf
```

## Tests

Run these from the repo root:

```bash
bash tests/nextcloud-image.test.sh       # needs Docker
bash tests/nextcloud-entrypoint.test.sh  # needs Docker and the image that ./build.sh nextcloud builds
bash tests/nextcloud-page.test.sh        # needs Docker and both images that ./build.sh nextcloud builds (about 3 minutes)
bash tests/nextcloud-mariadb.test.sh     # needs Docker
bash tests/nextcloud-manifest.test.sh    # needs only python3 with PyYAML
bash tests/nextcloud-store.test.sh       # needs Docker, both images and the internet (about 2 minutes)
bash tests/nextcloud-record.test.sh --image nextcloud-old=<ref>   # needs Docker, both images and one from 5.0.3 to 5.0.5 (about 1 minute)
bash tests/install-gate.test.sh nextcloud   # needs Docker; the install gate, with WordPress's (about 40 minutes for both)
```

- `nextcloud-image.test.sh` runs inside `nextcloud:35.0.2-apache` with no network, with the installer folder mounted read-only. It checks `lib.sh` (the admin-name cleanup, URL parsing, the memory sizing, the `trusted_domains` merge, the repair of `config.php`, the markers, a backup that was cut off, a new disk's top folder of root's, and the init lock file, also while a www-data process swaps a link in and out), `valkey.conf`, `start-valkey.sh`, `healthcheck.sh` (every state, first with fake `flock`, `valkey-cli` and `curl`, then with the real ones), `patch-official-entrypoint.sh` (on this image's own `/entrypoint.sh`, which it then runs: `version.php` runs as www-data and has to give a version number), and `nextcloud-config.sh` and the four hooks against a fake `occ`. The fake's repair turns maintenance mode on while it runs, as the real one does, so a start killed during it leaves maintenance mode on, and the next start has to turn it off. A last section runs the same scripts against a real SQLite install, kills a real repair half way with the help of a test app whose repair step waits, and takes about a minute and a half. Another runs `first-apps.php` on a SQLite install, with a small app of its own for the check of the files and a case for each condition under which Calendar's tables stay. `NC_TEST_SKIP_REAL=1` skips both.
- `nextcloud-entrypoint.test.sh` runs the image that `./build.sh nextcloud` builds (`r0.clv.zone/e2eorg/nextcloud`). It first checks that the image's installer, hooks and persona match the checkout, and stops when they don't. Then it starts the image with no network and a database host that doesn't resolve, so `installer/entrypoint.sh` stays in its wait for the database, and checks what the entrypoint did up to there: PID 1 is tini, and `/proc/1/environ` holds the cleaned login, the decoded email and the passwords, and the `MYSQL_*` copies only before the first install; nothing the entrypoint starts holds a password or a `MYSQL_*` copy; Valkey is started without `CLOUVE_OPS_PASSWORD`, and of root's processes only tini and the entrypoint (with its own subshells) still show it, so nothing started after the sshd has it, while `clouve-ops` still logs in over SSH. A first start without `NEXTCLOUD_ADMIN_PASSWORD` exits 1, prints no value and leaves no `version.php`. On a volume whose top folder is root's, with mode 755 and `lost+found` in it (a new Kubernetes disk), the start gives the folder to www-data with mode 1777, leaves `lost+found` alone and lets www-data make the init lock. A later start leaves a folder of www-data's with mode 755 as it is. With a restore marker in the root-only backups folder, the entrypoint leaves the note in `/run/clouve` that www-data can see, and a restart after the marker is gone removes it. In the image's `/entrypoint.sh`, the init lock is opened read-only and `version.php` is read through `run_as`. Last, root's `rsync`, with the options the official entrypoint gives its upgrade copy, copies into a tree of www-data's while a www-data loop swaps a destination folder for a link to a root-only folder (two runs of six copies): nothing is written or removed through the link. The test names its containers and volumes `nc-tf-ep-*` and removes them when it exits.
- `nextcloud-page.test.sh` starts Nextcloud and its database on new disks and reads the health check and port 80 several times a second, through a first launch, a plain restart, an upgrade, a redo, starts that were cut off or stopped, a start after a stop's note and one with a cut-off restore. It holds the last steps up with an `occ` that waits. In each, the page answers before the database does or before the long work begins, the check never passes on a closed port once the page is up, and the port is closed at most once, at the hand-over. A plain restart shows no page, and its check never passes on a closed port, though the test holds the init lock for 1.5 seconds. A failure in the last steps still ends the start, and so does a stop at the hand-over. A small app of its own, with a file missing and then with a class that PHP refuses, has to stop the start: one STOPPED line, the note, the stopped page, sshd, no cron, no restart and the same files and database as before. With the app repaired or its folder moved away, the next start has to serve Nextcloud. The upgrade starts from an older image given with `--image nextcloud-old=<ref>`; the newer version is the same image with a higher number in `version.php`.
- `nextcloud-mariadb.test.sh` builds the database image and starts it with a 512 MiB limit, with a 2 GiB limit and `CLOUVE_OPS_PASSWORD`, and with no limit. It checks Nextcloud's settings, the buffer pool, MariaDB 12.3, `MARIADB_AUTO_UPGRADE=1` and the clouve-ops sshd, including that mariadbd's environment has no `CLOUVE_OPS_PASSWORD` while clouve-ops can still log in. It also runs the wrapper alone against made-up cgroup trees. The build needs network access, and the test removes its `nc-t1-<pid>-*` containers, volumes and image when it exits.
- `nextcloud-manifest.test.sh` checks both compose files against the platform's rules: the variables, values and types, the secrets, container names, ports, volumes, the probe, the listing text, `x-clouve-agent`, and that the local file's service order and names suit `./test.sh`. It also checks that this README still has the heading `## A half-finished first install`, which the `before-starting` hook's refusal message cites. It builds nothing and starts nothing.
- `nextcloud-store.test.sh` runs both images with the real app store, so it needs the internet, and it exits 2 when the store doesn't answer. First it makes a new site, which has to have the three apps on. Then it puts the site back to the moment at which an `app:install` was killed after making Calendar's tables: the next start has to end with the same apps, tables and migrations. On a second site the apps get a disk of 70 MB, which Calendar doesn't fit on, and after that Calendar's install ends well with empty files. Both times no app with files missing may be on, and the sign-in page has to answer. On a third site a real `app:update` of Calendar is killed inside its copy: the next start has to stop at Calendar, and the skill's repair has to bring it back whole, for the same group and with the same tables. Nextcloud's own check of its code and of the three apps has to find nothing on the first site. Run it when Nextcloud, or one of the three apps, has a new version.
- `nextcloud-record.test.sh` checks where the install gate's record is. In a container without a site it runs the move from `.clouve-state` with every record that either folder can hold, kills the start before each change the move makes, lets each change fail once, and puts links, files and other people's folders at both names. On real sites `occ integrity:check-core` has to end with 0 and has to name a changed and an added file, no address may read the record, and a site that 5.0.5's image installed, stopped or cut off has to go on here, back on 5.0.5 and here again. Run it when Nextcloud has a new version: it shows whether the check still leaves out `_oc_upgrade`.

Three more checks cover this app:

- `./check-manifests.sh` checks that the listing description fits the publish wizard's 1000 characters.
- `bash tests/persona-hosts.test.sh` renders the persona the way the agent does and checks that it never carries a password.
- `./test.sh apps/nextcloud` runs the URL-change round trip against a real local stack.

## References

- Nextcloud admin manual: https://docs.nextcloud.com/server/35/admin_manual/
- `occ` commands: https://docs.nextcloud.com/server/35/admin_manual/occ_command.html
- The official Docker image: https://github.com/nextcloud/docker
- The packaging guide: `../../README.md`
