# WordPress Docker Application

Custom WordPress Docker image with pre-installed wp-cli and automatic initialization.

## Quick Start

```bash
# Build the image
docker-compose build

# Start containers
docker-compose up -d

# Stop containers
docker-compose down
```

## Access WordPress

- **URL**: http://localhost:8080
- **Admin Username**: admin
- **Admin Password**: admin_password
- **Admin Email**: admin@example.com

## Configuration

Edit `docker-compose.yml` to customize environment variables:

```yaml
environment:
  WORDPRESS_DB_HOST: wordpress-mariadb
  WORDPRESS_DB_NAME: wordpress
  WORDPRESS_DB_USER: wordpress
  WORDPRESS_DB_PASSWORD: wordpress_password
  WORDPRESS_SITE_TITLE: My WordPress Site
  WORDPRESS_ADMIN_USER: admin
  WORDPRESS_ADMIN_PASSWORD: admin_password
  WORDPRESS_ADMIN_EMAIL: admin@example.com
  WORDPRESS_SITE_URL: http://localhost:8080
  WORDPRESS_TABLE_PREFIX: wp_
  WORDPRESS_DEBUG: "false"
```

## Verification

```bash
# Check container status
docker-compose ps

# View logs
docker-compose logs -f wordpress

# Test WordPress
curl http://localhost:8080

# Check database connection
docker-compose exec wordpress mysql -h wordpress-mariadb -u wordpress -pwordpress_password -e "SELECT 1;"
```

## Features

- ✅ Custom Docker image with pre-installed wp-cli (v2.12.0)
- ✅ Multi-platform support (amd64 and arm64 architectures)
- ✅ Automatic WordPress initialization
- ✅ Database connectivity with retry logic
- ✅ Installation state detection (skips re-installation on restart)
- ✅ Data persistence across container restarts
- ✅ Self-contained Docker image

## What the start-up does

`image/installer/entrypoint.sh` runs as root. From release 5.0.3:

1. It unsets `WORDPRESS_DEBUG` when it says off (`false`, `off` or `no`, in any case): the official `wp-config.php` turns WP_DEBUG on for any value that isn't empty. As the container's first process it then execs tini, which becomes PID 1, keeps the container's environment for the AI Assistant (its `wp.sh` reads the `WORDPRESS_*` settings from `/proc/1/environ`), runs the script again as its child, passes the stop signal on and reaps what SSH sessions leave behind.
2. As tini's child, it keeps the owner's password and `CLOUVE_OPS_PASSWORD` in shell variables and takes them out of its environment, so nothing it starts holds them. A first start without `WORDPRESS_ADMIN_PASSWORD` stops before it changes anything.
3. It starts the clouve-ops sshd, with the password on the start script's stdin.
4. It waits for the database, each try bounded (5 s to connect, 10 s in all). Then the install gate decides whether this start installs WordPress, does a cut first install again, starts the installed site, or stops (see [Whether a start installs WordPress](#whether-a-start-installs-wordpress)). The gate comes before anything is written on the volume.
5. When the start goes on and the disk is new (the docroot's top folder is root's), it gives that folder to www-data, mode 1777, as in the official image, and touches nothing in it. Then the official image's own step, `docker-ensure-installed.sh`, runs as www-data: it copies WordPress's files in when they are missing and writes `wp-config.php` when it is missing. Root never writes under the docroot: a site's code can put a link at any name there, and as www-data a link leads only to a file www-data could write anyway. When the step fails, the start stops with `WordPress's files or wp-config.php could not be set up as www-data (exit <n>)`.
6. It installs WordPress when the gate says so, or brings the site's address up to date. Every wp-cli call runs as www-data with only the `WORDPRESS_*` settings `wp-config.php` reads (`installer/lib.sh`, `wp_www`), never as root, because wp-cli loads the site's own code. `wp core install` gets no password (wp-cli makes a random one), and the owner's password then reaches wp-cli on its stdin. A step of the first install that fails ends the start before Apache, and the next start does the install again. The first install's own settings (timezone UTC, permalinks `/%postname%/`, `WP_DEBUG_DISPLAY` off) come before the gate records the site as installed.
7. It gives `wp-content/uploads` to www-data, from inside the folder, and leaves it as it is, with a warning, when it is a link or not a folder. Then it becomes Apache, tini's child. Apache keeps the `WORDPRESS_DB_*` settings in its environment: `wp-config.php` reads them at every request.

A stop request ends a wait at once, and any other step when it ends, with status 0.

## Whether a start installs WordPress

Up to 5.0.2 a start took any database with a `wp_options` table for an installed site, and installed WordPress over anything else. A first start cut part way left a site that every later start took for installed: it answered "Error establishing a database connection", or it served but nobody could sign in with the deployment's admin login and password. A site whose options table went missing, or whose `WORDPRESS_TABLE_PREFIX` changed, got a second install, which runs the site's own files with the owner's password.

From 5.0.3 the start decides with the install gate (`image/installer/install-gate.sh`, the same file as the Moodle, Gibbon, ownCloud, Odoo, Nextcloud, SuiteCRM and LimeSurvey images'; WordPress's side is `image/installer/install-record.sh`). Root keeps a record in `/var/www/html/.clouve-state/`, a folder of root's with mode 700: `installing` (written before the install's first write), `installed` (written after the first install's last step, its settings included), `last-good` (each start that finds the site installed) and `needs-attention` (the note of a start that stops). Each holds a UTC time. Anything at that name but a folder of root's with mode 700 is moved aside and never read.

WordPress's own test asks the database for the options table under the deployment's prefix (`${WORDPRESS_TABLE_PREFIX}options`). It has three answers: the table is there; it isn't (MySQL's error 1146, or `information_schema` lists no such table); or the database gave another error 5 times. Then the start ends with
`[clouve-start] WordPress's database didn't answer whether WordPress is installed (<the error's class>) after 5 tries, so the start ends here and the next one asks again. Nothing was changed.`

A site whose owner gave its tables another prefix, in the database and in `wp-config.php`, has no such table, and 5.0.2 served it (D503-1115). So when the table isn't there, the test also looks for another WordPress in the database: an options and a users table with the same prefix. If the site's own `wp-config.php` names that prefix (wp-cli reads it as www-data), the site counts as installed. If it doesn't, WordPress isn't installed, and the start stops with the line below.

Each start decides, in this order:

1. `installed` is in the record: the site starts when the table is there, and stops when it isn't.
2. `installing` without `installed`: a first install was cut off. The start logs
   `[clouve-start] WordPress's first install on this volume was cut off on <YYYY-MM-DD HH:MM> UTC, so it is done again from the start: the cut install's tables and files are removed first.`,
   waits until the site's database user runs no other statement, drops every table with the site's prefix, empties `/var/www/html` (the record and `lost+found` stay) and installs again.
3. No record: a site with the table (every site installed before 5.0.3) gets `installed` and starts, after the check below. A new volume and a database with no table of the site's and no other WordPress get a first install. Anything else stops.

A site with no record whose table is there may be one that 5.0.2 cut between `wp core install` and its password step: its admin has a random password that nobody was given (D503-895). Before the gate records such a site, the start reads the admin's row and meta with root's `mysql`. When anybody has used the admin pages (a `session_tokens`, `<prefix>dashboard_quick_press_last_post_id` or `<prefix>user-settings` meta of any user), the site isn't a cut one, and it starts whatever its admin's login is. When nobody has and the admin's password isn't the deployment's, the start sets the password to `WORDPRESS_ADMIN_PASSWORD` without running any of the site's code: the image's own `class-phpass.php` makes the hash, which WordPress takes at the next sign-in and moves to its current hash. Then it sets the timezone and the permalinks, each only while it still has the value WordPress's install gives it, and logs
`[clouve-start] A first install cut off before 5.0.3 left WordPress's admin with a random password, and the admin had never signed in. The admin's password is now the deployment's (WORDPRESS_ADMIN_PASSWORD).`
A `wp-config.php` can give the users' tables names of their own (`CUSTOM_USER_TABLE`, `CUSTOM_USER_META_TABLE`). When the prefix's own tables show no use, the start asks `wp-config.php` for those names, with wp-cli as www-data, and reads use, the admin and the password there (D503-1165).
The admin is the user with the login WordPress made of `WORDPRESS_ADMIN_USER`: the platform makes that setting from the owner's name, and WordPress stores `José_García` as `Jose_Garcia` and `Sean_O'Brien` as `Sean_OBrien` (the image's own `sanitize_user` says which). A site's one user is the admin whatever their login.
An admin who changed the password and signed in keeps it. A password that was changed and never used to sign in leaves no trace, so it goes back to the deployment's. That covers a finished reset, and a site that was only used through the AI Assistant or wp-cli.

A read that fails is tried 5 times, 5 seconds apart. Then the start ends with the line below, and the next one asks again (D503-1116). The same goes when PHP can't check the password or the login:
`[clouve-start] This start couldn't check whether WordPress's first install was cut off before 5.0.3: <what it couldn't read>. So it ends here, and the next one asks again. Nothing was changed.`
When the database answers and it's still open whether the install was cut, the start stops, with the STOPPED line below. That happens only when:

- nobody has used it, and it has no user, or its table of users or of their meta doesn't exist;
- nobody has used it and no user is an administrator: 5.0.2 was cut after it made the admin and before it gave the role (D503-1063);
- nobody has used it, and `WORDPRESS_ADMIN_PASSWORD` is empty;
- nobody has used it, it has several users, and WordPress can't make a login of `WORDPRESS_ADMIN_USER` (nothing is left of it, or it's over 60 characters);
- the table prefix isn't one WordPress takes.

A first install checks `WORDPRESS_ADMIN_PASSWORD` before it writes anything on the site. With none, the start stops as described below, with this line, and the next start installs WordPress once the deployment's settings have a password:
`[clouve-start] STOPPED wordpress: WORDPRESS_ADMIN_PASSWORD is empty, so WordPress isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed.`
It also needs a login that WordPress can store. When nothing is left of `WORDPRESS_ADMIN_USER`, or it's over 60 characters, `wp core install` would report success and make no user (D503-1119), so the start stops with
`[clouve-start] STOPPED wordpress: WordPress can't make a login of WORDPRESS_ADMIN_USER, so WordPress isn't installed. A login has 1 to 60 characters: letters without accents, digits, spaces and _ . @ -. Nothing was changed. Clouve support sets another admin login in the deployment's settings and starts the container again.`

While a first install or its redo runs, the stand-in (`/clouve/standin`, the same files as the other gate images') shows "WordPress is being set up" on port 80: `/` gets 200, anything else 503, and every answer has the header `X-Clouve-Standin: wordpress`. The set-up has a limit, 30 minutes (`CLOUVE_INSTALL_LIMIT_SECONDS` sets another, from 30 to 86400 seconds). First installs measured by `tests/install-gate.test.sh` took 4 seconds; past the limit the start stops with
`[clouve-start] STOPPED wordpress: WordPress's first install didn't finish within 30 minutes, so it was stopped and nothing more was changed. The site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs WordPress again from the start.`

A start that stops changes nothing on the site. It logs one `[clouve-start] STOPPED wordpress: <reason>` line on the container's stdout, leaves the note `.clouve-state/needs-attention` (`reason`, `since`, `from`, `to`, `kind=repair`, `last_good`), keeps sshd up for the AI Assistant and never starts Apache, while the stand-in shows "WordPress needs Clouve support" on port 80. The health check passes on that page, so the pod isn't restarted, and every later start stops the same way until support acts. The reasons:

- The options table is gone on a site the gate recorded: only a backup has the site's settings.
  `[clouve-start] STOPPED wordpress: WordPress's options table is gone, but this volume already holds a site, so it isn't installed again. An install would run the site's own files with the owner's password. Nothing was changed. Clouve support restores the deployment from its newest backup from before <date>, or, if the site stops the same way on that one, from before <last good date>. What changed on the site after that backup is lost.`
- No record, and the table is gone on a volume that holds files: the line starts as above and ends with the steps below instead of the restore:
  `... Nothing was changed. There's no record that this site's first install finished, so it may have been cut off before 5.0.3. If the site never served, Clouve support installs it again, and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support restores it from a backup.`
- The table is gone, the database holds a WordPress with another prefix, and `wp-config.php` doesn't name that prefix. The redo below refuses this site.
  `[clouve-start] STOPPED wordpress: The database has no WordPress options table with the site's table prefix (<the setting's>), but it holds a WordPress with another prefix (<the other>), and the site's wp-config.php doesn't name that one. So WordPress isn't installed again. Nothing was changed. If those tables are the site's, Clouve support sets WORDPRESS_TABLE_PREFIX to their prefix and starts the container again. If not, Clouve support restores the deployment from a backup.`
- No record, the table is there, and the D503-895 check can't tell (the reasons are above):
  `[clouve-start] STOPPED wordpress: There's no record that WordPress's first install on this volume finished, and this start can't tell whether it was cut off before 5.0.3: <what it found>. Nothing was changed. If the site never served, Clouve support installs it again and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support restores it from a backup.`

### A first install that was stopped part way

The gate does a cut first install again by itself only when its record says one began. For a site that 5.0.2 cut, support says so with `image/installer/redo-first-install.sh`, which checks first, with positive evidence, that nobody has used the site: the redo removes every table with the site's prefix and everything on the volume.

1. Take a backup of the deployment from its Backups tab, and keep it until the redone site is checked.
2. As root in the WordPress container (`kubectl exec` or `docker exec`, where the deployment's settings are in the environment), run the checks. They change nothing:
   ```bash
   /clouve/wordpress/installer/redo-first-install.sh
   ```
   Each check prints one line, OK or REFUSED: the database answers and holds no WordPress with another prefix; at most one user, in the tables WordPress makes itself (a site whose `wp-config.php` names others with `CUSTOM_USER_TABLE` or `CUSTOM_USER_META_TABLE`, or that has tables but no users table, is refused); nobody has signed in or asked for a password reset; no post, page or comment but the ones the install makes; no upload; no plugin or theme file that the image's WordPress doesn't have. The last line starts `[clouve-redo] Every check passed.` or `[clouve-redo] Some checks failed`. When one fails, don't go on: the site may have been used, and it needs the restore from a backup. When check 1 names another prefix whose tables are the site's, it needs that prefix in `WORDPRESS_TABLE_PREFIX` instead, as the last line says.
3. Record the redo, then restart the container:
   ```bash
   /clouve/wordpress/installer/redo-first-install.sh --apply
   ```
   The next start logs the redo's line, removes the cut install's tables and files, installs WordPress and serves it, and the admin signs in with the deployment's password. It also removes the stop's note.

### The way back to 5.0.2

5.0.2's image ignores `.clouve-state/` and starts a site 5.0.3 installed as it always did (`tests/install-gate.test.sh`, upgrade). A later start of 5.0.3 finds its record as it left it.

## Files

- `image/Dockerfile` - Custom WordPress image definition
- `image/installer/entrypoint.sh` - The start-up, above
- `image/installer/install-gate.sh` - The install gate's record, decision, stop and set-up limit (shared, byte for byte, with the other gate images)
- `image/installer/install-record.sh` - WordPress's own test, the redo, and the check for an admin 5.0.2 left with a random password
- `image/installer/redo-first-install.sh` - Support's step for a first install cut before 5.0.3
- `image/standin/` - The stand-in's page while WordPress is stopped or being set up
- `image/installer/lib.sh` - `wp_www`, which runs a command as www-data with only WordPress's settings
- `image/installer/root-paths.sh` - Root's reads and writes on www-data's volume (the same file as Gibbon's)
- `image/installer/start-clouve-ops-sshd.sh` - The clouve-ops sshd for the AI Assistant
- `image/build.config` - Build configuration for the centralized build script
- `docker-compose.yml` - Container orchestration
- `start.sh` - Start containers
- `stop.sh` - Stop containers

## Troubleshooting

### Container won't start
```bash
docker-compose logs wordpress
docker-compose logs wordpress-mariadb
```

### WordPress shows installation screen
```bash
docker-compose exec wordpress sh -c 'MYSQL_PWD="$WORDPRESS_DB_PASSWORD" mysql -h wordpress-mariadb -u wordpress -e "SELECT 1 FROM wp_options LIMIT 1;" wordpress'
```

### "WordPress needs Clouve support" on port 80
The start stopped. Its reason is the `[clouve-start] STOPPED wordpress:` line in the log, and in the note:
```bash
docker-compose exec -u 0 wordpress cat /var/www/html/.clouve-state/needs-attention
```
Never remove the note or `.clouve-state/installed`. See [Whether a start installs WordPress](#whether-a-start-installs-wordpress).

### Database connection fails
```bash
docker-compose ps
docker-compose exec wordpress-mariadb healthcheck.sh --connect --innodb_initialized
```

## Building and Pushing Images

To build and push images, use the centralized build script located in the parent directory:

```bash
# Build images locally (amd64 only)
cd ..
./build.sh wordpress

# Build and push multi-platform images to registry (amd64 + arm64)
cd ..
./build.sh wordpress --push
```

For more information about the build system, see the [Build Script Documentation](../README.md).

## Production Deployment

Before deploying to production:
1. Update all credentials in `docker-compose.yml`
2. Change `WORDPRESS_SITE_URL` to your domain
3. Update `WORDPRESS_ADMIN_PASSWORD` to a secure password
4. Update `WORDPRESS_DB_PASSWORD` to a secure password
5. Build and test: `docker-compose build && docker-compose up -d`
6. Verify WordPress loads and database is connected

