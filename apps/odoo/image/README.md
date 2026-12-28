# Odoo Custom Docker Images

This directory contains the custom Docker images for the Odoo application bundle. These images extend the official Odoo and PostgreSQL images with automatic initialization, bundled scripts, and Clouve-specific optimizations.

## Directory Structure

```
image/
├── Dockerfile                    # Custom Odoo image
├── build.config                  # Build configuration
├── installer/
│   ├── entrypoint.sh            # Main entrypoint script (runs as root, starts Odoo as odoo)
│   ├── install.sh               # Installation/initialization script
│   ├── lib.sh                   # What entrypoint.sh and install.sh share (secret names, dbfilter)
│   ├── update-config.sh         # Sets web.base.url from ODOO_URL at every start, and keeps it
│   ├── odoo                     # /usr/local/bin/odoo: runs Odoo as the odoo user
│   ├── start-clouve-ops-sshd.sh # The clouve-ops sshd for the AI Assistant
│   └── clouve-ops-sshd.conf     # sshd settings for clouve-ops
└── postgres/
    └── Dockerfile               # Custom PostgreSQL image (and a stage that builds gosu)
```

## Images

### 1. Odoo Application Image (`r0.clv.zone/e2eorg/odoo`)

**Base Image:** `odoo:19.0`

**Enhancements:**
- Odoo runs as the `odoo` user, never as root (see "Users and passwords" below)
- Bundled initialization scripts (no host mounts required)
- Automatic database connection with retry logic
- PostgreSQL client tools for database connectivity
- Health check utilities (curl, netcat)
- Idempotent operations (safe to restart)
- Installation state detection

**Added Tools:**
- `postgresql-client` - PostgreSQL command-line tools
- `curl` - HTTP client for health checks
- `netcat-openbsd` - Network connectivity testing
- `tini` - PID 1: it runs the entrypoint, reaps finished processes whose parent has gone (such as what an SSH
  session leaves behind) and passes signals on to Odoo
- `openssh-server` and `sudo` - The clouve-ops channel for the AI Assistant. The image holds no SSH host keys: each
  container makes its own when its sshd starts, and the PostgreSQL image does the same

**Entrypoint Flow:**
0. tini starts as PID 1 and runs the entrypoint, as root
1. Wait for PostgreSQL to be ready (with retry logic)
2. Write `/etc/odoo/odoo.conf`: the `odoo` user's, mode 600, with the database manager locked (`list_db = False`)
   and a `dbfilter` for the deployment's database
3. Give the volumes to the `odoo` user (a new disk, or files of root's that an older image left)
4. Check if Odoo is already initialized (marker file), and run the installation script if not
5. Set `web.base.url` from `ODOO_URL`, and start the clouve-ops sshd (as root, detached, so its parent is tini)
6. Start the Odoo server as the `odoo` user, with `odoo.conf` and no password on its command line or in its
   environment

### 2. PostgreSQL Database Image (`r0.clv.zone/e2eorg/odoo-postgres`)

**Base Image:** `postgres:18`

**Purpose:**
- Re-packaged official PostgreSQL image, with the clouve-ops channel for the AI Assistant (`openssh-server` and
  `sudo`) and no SSH host keys: each container makes its own when its sshd starts
- `CLOUVE_OPS_PASSWORD` stays out of PostgreSQL's environment: the entrypoint starts the sshd, then takes the
  password out of the environment it starts PostgreSQL with, and PID 1 (tini) keeps it for the AI Assistant's settings
  read. Odoo's database role is the superuser, and a superuser can read the server's environment
  (`COPY ... FROM PROGRAM 'env'`), so code running as `odoo` could otherwise log in as clouve-ops and sudo to root
- `tini` as PID 1, with PostgreSQL as its child. The entrypoint starts the sshd detached, so its parent is tini too.
  PostgreSQL then never sees a process it didn't start: when one of those ends with an error or a signal, PostgreSQL
  takes it for a crashed server process and ends every connection to restart
- `gosu`, which the postgres image's own entrypoint uses to drop from root to the `postgres` user, is built from
  upstream's source in a `golang` stage (gosu 1.20 at a pinned commit, static, no cgo) and copied over the base
  image's at `/usr/local/bin/gosu`, root's, mode 755. postgres:18 ships gosu 1.19 built with Go 1.24.6, whose
  standard library has CVE-2025-68121; 1.20 also has CVE-2026-61801's fix (its `github.com/moby/sys/user` v0.4.1),
  and the MySQL and MariaDB images build the same release. `bash tests/odoo-postgres-gosu.test.sh` checks it
- Hosted in Clouve registry to avoid Docker Hub rate limits
- Multi-platform support (amd64, arm64)
- Optimized for Odoo compatibility

## Building Images

### Prerequisites

- Docker with BuildKit enabled
- Multi-platform build support (buildx)
- Access to `r0.clv.zone/e2eorg` registry

### Build Commands

**Build Odoo image:**
```bash
cd magneto/apps/odoo/image
docker buildx build --platform linux/amd64,linux/arm64 \
  -t r0.clv.zone/e2eorg/odoo \
  -t r0.clv.zone/e2eorg/odoo:19.0 \
  --push .
```

**Build PostgreSQL image:**
```bash
cd magneto/apps/odoo/image/postgres
docker buildx build --platform linux/amd64,linux/arm64 \
  -t r0.clv.zone/e2eorg/odoo-postgres \
  -t r0.clv.zone/e2eorg/odoo-postgres:18 \
  --push .
```

### Using build.config

The `build.config` file defines:
- `APP_IMAGE="odoo"` - Application image name
- `POSTGRES_IMAGE="odoo-postgres"` - Database image name
- `POSTGRES_NAME="PostgreSQL"` - Human-readable database name

This configuration is used by build scripts to automate the image building process.

## Environment Variables

### Odoo Container

| Variable | Description | Default |
|----------|-------------|---------|
| `ODOO_DB_HOST` | PostgreSQL hostname | `db` |
| `ODOO_DB_USER` | PostgreSQL username | `odoo` |
| `ODOO_DB_PASSWORD` | PostgreSQL password | `odoo` |
| `DB_PORT` | PostgreSQL port | `5432` |
| `ODOO_DB_NAME` | Odoo database name | `odoo` |
| `ODOO_ADMIN_EMAIL` | Admin user email (used as login) | `admin@example.com` |
| `ODOO_ADMIN_PASSWORD` | Admin user password, set at the first install | none: a first install without one stops |
| `ODOO_MASTER_PASSWORD` | Master password for database management | (auto-generated) |
| `ODOO_URL` | The site's address, with its scheme (see "The site's address and the proxy" below) | none: Odoo keeps the address it has |

### PostgreSQL Container

| Variable | Description | Default |
|----------|-------------|---------|
| `POSTGRES_DB` | Database name | `postgres` |
| `POSTGRES_USER` | Database username | `odoo` |
| `POSTGRES_PASSWORD` | Database password | `odoo` |

## Users and passwords

The container starts as root: tini, the entrypoint and the clouve-ops sshd run as root. Odoo never runs as root.

- The entrypoint ends with `exec /usr/local/bin/odoo ... -c /etc/odoo/odoo.conf`. That script drops to the `odoo`
  user (its user, group and own groups, through `setpriv`) and execs the real `/usr/bin/odoo`. Every step is an exec,
  so the Odoo server is tini's child, and a `SIGHUP` to PID 1 (the odoo skill's
  `restart.sh` sends it, and only while Odoo itself runs) still reaches it. Odoo re-executes itself in place, still as `odoo`. `setpriv` also sets `no_new_privs`, which Odoo and
  everything it starts keep (`wkhtmltopdf` for PDF reports, for one): none of them can gain rights through a setuid
  program such as `sudo` or `su`.
- `/usr/local/bin/odoo` comes before `/usr/bin/odoo` in root's PATH and in sudo's `secure_path`, and the build fails
  if it doesn't. So the Odoo commands that root runs run as `odoo` too: `sudo odoo shell ...`,
  `sudo odoo ... --stop-after-init`, and the `odoo db dump` in the AI Assistant's `backup.sh`. Their arguments,
  stdin, environment and exit status stay the same, and `HOME` becomes `/var/lib/odoo`. A root Odoo would leave files
  of root's in `/var/lib/odoo` (filestore folders, sessions), and the server couldn't write to them after that. Since
  these commands run as `odoo`, the files they read or write must be ones `odoo` can reach: `/tmp` and
  `/var/lib/odoo/backups` work, but a home folder such as `/home/clouve-ops` (mode 0750) or `/root` doesn't.
- Before anything runs as `odoo`, the entrypoint gives the top folders of `/var/lib/odoo` and `/mnt/extra-addons` to
  `odoo` while they are root's (a new cluster disk), and keeps their mode. It also gives `odoo` every file in
  `/var/lib/odoo` that isn't `odoo`'s, since older images ran Odoo as root and left such files. That pass reads the
  whole folder, filestore included, so it runs once per volume: it then writes `/var/lib/odoo/.odoo_owner_pass` (as
  `odoo`), and later starts skip it, which keeps them inside the 10 minutes or so that the health check allows (360 s in
  a version published before 5.0.6). Every file in
  `/mnt/extra-addons` that isn't `odoo`'s goes to `odoo` at every start: a module copied in as root can be unreadable
  to `odoo`, modules come and go between starts, and the folder is small. `lost+found` stays as it is in both.
- A deployment moved back to an image from before 2026-11-03 and then forward again keeps the files of root's that
  the older image wrote, since the skip marker is already there. `sudo rm /var/lib/odoo/.odoo_owner_pass` runs the
  pass again at the next start.
- The entrypoint makes `/var/lib/odoo/backups` as `odoo`'s when it is missing, and sets it to mode 700 at every start,
  so only `odoo` and root can read the backups. The dump, which runs as `odoo`, couldn't write into a folder of
  root's. The odoo skill's `backup.sh` (0.1.5 on) makes a missing folder as `odoo`'s, mode 700, too; older ones made
  it as root's, and with those a folder that goes missing while the container runs fails the backup until the next
  start.
- Root never follows a link in `odoo`'s folders, because code running as `odoo` can leave one there. The ownership
  pass uses `find` (which doesn't follow links) and `chown -h`. A file or a link where the `backups` folder should be
  is removed before the folder is made. The install marker (`/var/lib/odoo/.odoo_initialized`) is written as `odoo`,
  after root removes whatever was at that path. Since 5.0.3 only images before 5.0.3 read it, for the way back.
- Whether a start installs Odoo comes from a record only root can write: `/var/lib/odoo/.clouve-state/`, root's, mode
  700 (installer/install-gate.sh, the same file as the Moodle, Gibbon and ownCloud images'; installer/install-state.sh
  has Odoo's own test and redo). `odoo` owns `/var/lib/odoo`, and as the database's owner it can drop its database, so
  code running as `odoo` could make an earlier image install again, and the admin step then ran the modules in
  `/mnt/extra-addons` with the admin's password (D503-210). Now a site whose record says installed is never installed
  again, and the ownership pass leaves the record's folder alone. Anything else at that name is moved aside to
  `.clouve-state.aside-<time>-<pid>` and never read.
- Odoo gets the database password from `odoo.conf` only. The file is `odoo`'s, mode 600 from the moment it is made, so
  no other user can read it. Odoo writes to it too, when someone sets a new master password in its database manager,
  which is locked unless opened for one task (below); the next start writes `ODOO_MASTER_PASSWORD` back.
- The database manager is locked at every start. `odoo.conf` gets `list_db = False`, so Odoo refuses every
  `/web/database` action and the database list, and `dbfilter = ^<ODOO_DB_NAME>\Z`, so a browser reaches the
  deployment's database only: a session, an `X-Odoo-Database` header or a `?db=` for any other name is ignored. It
  is `dbfilter`, not `db_name`: Odoo 19 creates a missing `db_name` database at every start and every restart, with
  the admin password `admin`. `odoo db` (dump, load) turns the lock off for itself, so backups and restores work.
  The AI Assistant can open the manager for one task (`sed` to `list_db = True` and the SIGHUP restart, then back:
  the odoo skill's `playbooks/harden-db-manager.md`), and a new container locks it again. An `ODOO_DB_NAME` that
  Odoo's database manager would refuse stops the entrypoint; the message names the rule, not the value. The filter
  limits the browser only: Odoo's cron thread runs the scheduled jobs of every database the `odoo` role owns, and
  XML-RPC and JSON-RPC reach any of them by name. So the odoo skill neutralizes every copy under another name in the
  command that makes it, and drops a copy once its task is done.
- No password goes on a command line, where any process in the container can read it. The official image's
  `/entrypoint.sh` put `--db_host`, `--db_port`, `--db_user` and `--db_password` on Odoo's command line for each one
  `odoo.conf` lacks. The Dockerfile removes it, and the entrypoint waits for PostgreSQL itself. The installer hands the
  admin's password to its `odoo shell` step through that command's environment.
- The entrypoint takes every variable whose name is a secret's out of the environment it passes to Odoo, and
  `PGPASSWORD`; `install.sh` does the same before its `odoo` commands. A name is a secret's when one of its
  `_`-separated words is PASSWORD, PASSWD, PASS, PWD, SECRET, KEY, TOKEN, CREDENTIAL, PRIVATE or AUTH (or a plural):
  the rule in `lib.sh` is magneto-agent's own. Any process of `odoo`'s could read them there, and
  `CLOUVE_OPS_PASSWORD` would give it root over SSH. Odoo would also take a `PGPASSWORD` over `odoo.conf`. The
  install marker and the ownership-pass marker are written as `odoo` with no environment but `PATH`. PID 1 keeps
  every value, because the AI Assistant reads its settings from PID 1's environment.
- Without `ODOO_MASTER_PASSWORD`, the entrypoint makes up a new master password at every start and writes it to
  `odoo.conf` (`admin_passwd`) only. The log says where it is, never what it is.

`bash tests/odoo-non-root.test.sh` checks all of this on a running pair of containers built from the current source,
on new disks and on a disk with files of root's, and `bash tests/odoo-entrypoint.test.sh` checks `lib.sh` and the
`odoo.conf` the entrypoint writes without Docker. The first takes a few minutes, the first install included.

## The site's address and the proxy

On the platform, Traefik ends TLS in front of Odoo and tells Odoo about each request in `X-Forwarded-*` headers. The
image writes `proxy_mode = True` into `odoo.conf`, so Odoo takes the address, the scheme and the visitor's own address
from them (D504-24). Before 5.0.4 it didn't. Odoo then took every site for http, and every visitor for one client, the
proxy, so ten wrong passwords from one person closed the sign-in to everybody for a minute.

- What Odoo trusts: the last value of `X-Forwarded-For`, `-Proto` and `-Host`, and only in a request that has
  `X-Forwarded-Host`. Traefik drops what a visitor sends in these headers and writes its own, with no
  `forwardedHeaders` setting on the platform that says otherwise. A request that doesn't come through Traefik can claim
  any address: only the deployment's own containers can send one. Don't put this image behind a proxy that passes a
  visitor's `X-Forwarded-*` on.
- `web.base.url`, the address in Odoo's emails and links, comes from `ODOO_URL` at every start. Odoo itself sets it
  again at each sign-in by an admin, to the address that sign-in came to, unless `web.base.url.freeze` is set. The start
  sets that too, because a container of the deployment signs in at `http://odoo:8069`. A new `ODOO_URL` still changes
  the address at the next start, and a change made by hand lasts until then. A restore into the live database brings
  the backup's address with the setting that keeps it, so the odoo skill's `site-address.sh` runs `update-config.sh`
  after one.
- If people sign in to Odoo through the company's own provider (Odoo's `auth_oauth`), the return address Odoo sends
  changes from `http://<site>/auth_oauth/signin` to `https://`. Add the https one at the provider before the Upgrade, or
  it refuses those sign-ins.
- With no `ODOO_URL` the start changes neither setting.

`bash tests/odoo-base-url.test.sh` checks this on a running site.

## Initialization Process

### First-Time Setup

1. **PostgreSQL Readiness Check**
   - Uses `pg_isready` to verify database is accepting connections
   - Retries up to 60 times with 2-second intervals
   - Fails if database doesn't become ready

2. **The decision** (before anything is written to a volume; design-kit 14.2 and 15.5)
   - `.clouve-state/installed`: never installed again. With an installed Odoo in the database, the start goes on
     and writes `.clouve-state/last-good` (the time). Without one, it stops (below).
   - `.clouve-state/installing` without `installed`: a first install was stopped part way, and nothing but Odoo's own
     installer has run since it began. The start logs `[clouve-start] Odoo's first install on this volume was cut off
     on <YYYY-MM-DD HH:MM> UTC, so it is done again from the start: the cut install's tables and files are removed
     first.`; the database it made is dropped, its filestore folder removed, and Odoo is installed again. When the
     database can't be dropped or the folder removed, the start ends with `[clouve-start] Odoo's first install can't
     be done again yet: <what is left>. Nothing else was changed, and the next start tries again.`
   - Neither: a site from before 5.0.3 with an installed Odoo gets `.clouve-state/installed` at this start and goes
     on (when the record's folder was renamed on such a site, the start also logs `[clouve-start]
     /var/lib/odoo/<name> looks like Odoo's state folder under another name. It isn't read; a new one was made at
     /var/lib/odoo/.clouve-state. Support can remove the old one.`). When both volumes are new (nothing but a
     `lost+found` of root's) and there is no database of the site's name, this is a first install: root writes
     `.clouve-state/installing` first, before any other write.
   - Anything else, such as a record that says installed while the database holds no installed Odoo, or a volume that
     already holds a site: Odoo isn't installed again. The start logs one line, `[clouve-start] STOPPED odoo: the
     installed Odoo in the database 'odoo' is gone, but this volume already holds a site, so it isn't installed
     again. ...`, leaves the note `.clouve-state/needs-attention` for the AI Assistant (`reason`, `since`, `from`,
     `to`, `kind=repair`, `last_good`), starts sshd and waits with no Odoo. Odoo's fact is its database, which no
     image has, so the line ends with the restore: support restores the deployment from a backup taken before
     `since`, or before `last_good` if the site stops the same way on that one. While it waits, the stand-in
     (`/clouve/standin`, the same files in the Moodle, Gibbon, ownCloud and Odoo images; Moodle's README, "A first
     install that was stopped part way", says what it answers, and `tests/standin.test.sh` checks it) shows "Odoo
     needs Clouve support" on port 8069: `/` and `/web/health`, the probe's path, get 200, so the deployment stays
     ready and isn't restarted; anything else gets 503, and every answer has the header `X-Clouve-Standin: odoo`.
     During a first install or its redo the same stand-in shows "Odoo is being set up". It stops just before Odoo
     starts, and a start that goes on removes the note. The first install and its redo have 30 minutes (D503-381;
     Moodle's README, "The set-up's limit", says why and how): past that, the start stops with the line
     `[clouve-start] STOPPED odoo: Odoo's first install didn't finish within 30 minutes, ...`, leaves the note, starts
     sshd and waits behind the stopped page, and the next start redoes the install.
   - A first install with no `ODOO_ADMIN_PASSWORD` stops with one line that names it, since there is no default
     password. Like the other stops, it leaves the note, with `kind=password` (D503-910), starts sshd and waits behind
     the stopped page; the note is the only thing it writes.

3. **Database Initialization**
   - Verifies PostgreSQL connection using `psql`
   - Creates necessary directories (the entrypoint has already given them to the `odoo` user)
   - Sets up Odoo data directory (`/var/lib/odoo`)
   - Sets up addons directory (`/mnt/extra-addons`), the custom-modules volume. The `odoo.conf` that the
     entrypoint writes on every start lists it in `addons_path` as the pattern `/mnt/extra-addons*`, so Odoo
     skips it without a warning while it holds no module and loads it at the next start once one is there
   - Installs `base` into a new database, then sets the admin's login and password. When the database is there
     already, or the admin step fails, the install stops, and the next start installs again.

4. **The record**
   - `.clouve-state/installed` (the time, written by root), and `.clouve-state/installing` removed
   - `.odoo_initialized`, for images before 5.0.3

### Subsequent Restarts

- Finds `.clouve-state/installed` and an installed Odoo in the database, and writes `.clouve-state/last-good`
- Skips initialization steps
- Directly starts Odoo server
- Preserves all data and configuration

### A first install that was stopped part way

Before 5.0.3, a first start stopped during `odoo -i base` (a pod moved off a node, killed for its start-up time, out
of memory) left a database that wasn't installed, and every later start took it for installed. Such a site never
worked. On the 5.0.2 image its log has "First-time initialization detected" followed in the same start by "Database
'odoo' already exists. Skipping database initialization.", and then Odoo's "Database odoo not initialized, you can
force it with `-i base`" at every request, which answer 500. Its database has no `ir_module_module` table, or one where
`base` isn't installed. On 5.0.3 images, a start on such a site logs "[clouve-start] STOPPED odoo: the installed Odoo
in the database 'odoo' is gone, but this volume already holds a site, so it isn't installed again." and waits with no
Odoo.

A first install stopped on a 5.0.3 image installs again by itself. For a site from before, Clouve support first
checks with the owner that the site never worked, then runs these commands as root in the Odoo container (`sudo`
over the AI Assistant's clouve-ops channel, or `kubectl exec`) and restarts the container. They change nothing
when either folder of modules holds a file: a site where modules were added has worked, and support restores
it from a backup instead. The next start drops the database, installs Odoo again and sets the admin's password from
the deployment's settings.

```bash
if [ -n "$(find /mnt/extra-addons /var/lib/odoo/addons -type f -print -quit 2>/dev/null)" ]; then
  echo "A folder of modules holds files: restore this deployment from a backup instead"
else
  mkdir -p -m 700 /var/lib/odoo/.clouve-state
  date -u +%Y-%m-%dT%H:%M:%SZ > /var/lib/odoo/.clouve-state/installing
fi
```

The test's `legacy` case runs these commands as written, from this section, on such a site
(`tests/odoo-install-record.test.sh`).

### An admin whose password is still admin

Two kinds of first install before 5.0.3 left an admin whose password is `admin`:
- A first start stopped after `odoo -i base` and before the step that sets the admin's login and password left the
  admin as Odoo's own data makes it: login `admin`, password `admin` (D503-274). The next 5.0.2 start skipped the
  install ("Database 'odoo' already exists") and never set them, so the site served with admin and admin.
- A first install with `ODOO_ADMIN_PASSWORD` empty gave the admin the password `admin` (5.0.2's default) under the
  login `ODOO_ADMIN_EMAIL`, or `admin@example.com` when that was empty too (D503-891).

On a 5.0.3 image, a start that finds Odoo installed and no record runs a check first. The gate runs it after checking
the record's folder and reading the database itself, right before it writes the record, and writes the record only when
the check passes (D503-920). It works as root and runs none of the site's code. It asks whether the user with id 2,
whatever its login, has a password that `admin` matches (passlib, Odoo's own way of checking it; the hash goes to python
on stdin, never on a command line). It answers no with a status that no failure of python or passlib gives, so a
python that fails or isn't there, or a passlib it can't import, counts as a failed check (D503-937). When `admin`
matches, the start gives that user a pbkdf2-sha512 hash of
`ODOO_ADMIN_PASSWORD` (600,000 rounds, Odoo 19's default), in one transaction. A login that is still `admin` also
becomes `ODOO_ADMIN_EMAIL`, unless another user has that login (then it stays `admin`), and the admin's partner gets
that address as its email in both cases (D503-924). Any other login stays as it is, and so does its partner's email. The
start logs one of:
`[clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin, which anyone can guess. The admin now signs in with the address in ODOO_ADMIN_EMAIL and the deployment's password.`
`[clouve-start] Odoo's admin still signed in with Odoo's own login and password, admin and admin, which anyone can guess. The admin now signs in with the login admin and the deployment's password (another user has the address in ODOO_ADMIN_EMAIL).`
`[clouve-start] Odoo's admin still signed in with the password admin, which anyone can guess. The admin now signs in with the same login and the deployment's password.`
Odoo makes each session's token from the user's password, so every session signed in with the password `admin` ends
then. With `ODOO_ADMIN_PASSWORD` empty, the start stops as at the gate's other stops (D503-893), with
`[clouve-start] STOPPED odoo: the admin's password is still admin, which anyone can guess, and ODOO_ADMIN_PASSWORD is empty, so the start ends here. Nothing was changed. Clouve support sets the deployment's admin password, and the next start gives it to the admin.`
on the container's stdout, the note `needs-attention` (that line's reason, kind `password`), the stand-in's stopped page
on port 8069 and the clouve-ops sshd. Nothing else is written. When any read of the check, the check itself or the
change fails, the start ends with one `[clouve-start] ERROR:` line and records nothing, and the next start checks again.
So no start records such a site while the password `admin` still signs in. The start changes only the password, the
partner's email and, for the login `admin`, the login. It doesn't look at what was done while the password `admin`
worked (users added, API keys; D503-896). `tests/odoo-install-record.test.sh`'s `admin-502` case makes the first kind of
site with the 5.0.2 image and checks it; `admin-login`, `admin-taken` and `admin-refusals` check the second kind, the
empty password's stop (with a record folder odoo made too, D503-923), a login another user has, and each refusal
(D503-894; a python3 that exits 1 or 2 or isn't there and a passlib that can't be imported among them, D503-937), and
`admin-refusals` also runs the gate's decision with each of its database reads failing in turn: none records the site
(D503-920).

## Authentication

### Login Credentials

After automatic initialization, you can log in with:
- **Email/Login**: Value from `ODOO_ADMIN_EMAIL` environment variable (default: `admin@example.com`)
- **Password**: Value from `ODOO_ADMIN_PASSWORD` environment variable, which has no default
- **Database**: Value from `ODOO_DB_NAME` environment variable (default: `odoo`)

### Email-Based Login

This custom Docker image is configured to support **email-based authentication** out of the box. The admin user's login field is automatically set to the email address specified in the `ODOO_ADMIN_EMAIL` environment variable.

**How it works:**
- The `ODOO_ADMIN_EMAIL` environment variable serves dual purpose: it sets both the login field and email field
- During initialization, the admin user's `login` field in the database is set to this email address
- Users can log in using their email address as the username
- This eliminates redundancy and potential configuration errors

**Example:**
- ✅ **Login with email**: `admin@example.com` / `Admin@123`
- ✅ **Login field in database**: `admin@example.com`
- ✅ **Email field in database**: `admin@example.com`

**Configuration:**

In `docker-compose.yml`:
```yaml
environment:
  ODOO_ADMIN_EMAIL: admin@example.com
  ODOO_ADMIN_PASSWORD: Admin@123
```

In `clv-docker-compose.yml` (production template):
```yaml
environment:
  ODOO_ADMIN_EMAIL: applicationEmail
  ODOO_ADMIN_PASSWORD: applicationPassword
```

**Benefits:**
- ✅ **Single source of truth**: One variable for both login and email
- ✅ **No redundancy**: Eliminates potential configuration mismatches
- ✅ **User-friendly**: Login with email address
- ✅ **Modern UX**: Consistent with modern web applications
- ✅ **No custom modules**: Works with Odoo's standard authentication
- ✅ **Simple configuration**: Fewer environment variables to manage

**Note:** While the login field is set to an email address, Odoo still uses its standard username-based authentication internally. The email address simply serves as the username value.

### Password Management

Passwords are hashed using Odoo's built-in password hashing mechanism (pbkdf2_sha512). The automatic initialization script:
1. Creates the admin user during database initialization
2. Sets the password using Odoo's ORM (which automatically hashes it)
3. Stores the hashed password in the `res_users` table

To change the admin password after initialization:
1. Log in to Odoo with the current credentials
2. Navigate to Settings → Users & Companies → Users
3. Select the admin user
4. Click "Change Password"

## Differences from Official Images

### Odoo Image

| Feature | Official Image | Custom Image |
|---------|---------------|--------------|
| Initialization | Manual | Automatic |
| Database Wait | None | Built-in retry logic |
| Scripts | Host-mounted | Bundled in image |
| State Detection | None | Marker file system |
| PostgreSQL Tools | Not included | Included |
| Health Checks | Basic | Enhanced with curl |

### PostgreSQL Image

| Feature | Official Image | Custom Image |
|---------|---------------|--------------|
| Registry | Docker Hub | Clouve Registry |
| Rate Limits | Yes | No |
| Multi-platform | Manual | Automated |

## Comparison with WordPress Bundle

The Odoo custom images follow the same patterns as the WordPress bundle:

**Similarities:**
- Bundled entrypoint scripts (no host mounts)
- Automatic initialization on first run
- Database connection retry logic
- Installation state detection
- Multi-platform support
- Custom registry hosting

**Differences:**
- Odoo uses PostgreSQL instead of MariaDB
- Odoo initialization is simpler (no wp-cli equivalent needed)
- Odoo database creation happens via web UI on first access
- WordPress installs via CLI, Odoo via web interface

## Testing

### Local Build and Test

```bash
# Build images locally
cd magneto/apps/odoo
docker-compose build

# Start containers
docker-compose up -d

# Check logs
docker-compose logs -f odoo

# Access Odoo
open http://localhost:8069
```

### Verify Initialization

```bash
# Run the image's own checks: Odoo as the odoo user, no password on a command line
bash tests/odoo-non-root.test.sh    # from the magneto folder

# Check the install record (root's folder, mode 700, holding installed)
docker exec odoo_app ls -la /var/lib/odoo/.clouve-state

# Check PostgreSQL connection
docker exec odoo_app pg_isready -h odoo-postgres -U odoo

# Check Odoo process
docker exec odoo_app ps aux | grep odoo
```

## Troubleshooting

### Database Connection Issues

```bash
# Check PostgreSQL is running
docker-compose ps odoo-postgres

# Test connection manually
docker exec odoo_app psql -h odoo-postgres -U odoo -d postgres -c "SELECT 1"

# Check environment variables
docker exec odoo_app env | cut -d= -f1 | grep -E "ODOO_DB_HOST|ODOO_DB_USER|ODOO_DB_PASSWORD"
```

### Initialization Problems

```bash
# Removing a marker doesn't install Odoo again on a site that has an installed Odoo or a record of one.
# A first install that was stopped part way: see "A first install that was stopped part way" above.
# For a new, empty site locally, remove the volumes instead
./stop.sh odoo --cleanup && ./start.sh odoo

# Watch initialization logs
docker-compose logs -f odoo
```

### Build Issues

```bash
# Clean build (no cache)
docker-compose build --no-cache

# Check Dockerfile syntax
docker build --check image/

# Verify base image availability
docker pull odoo:19.0
docker pull postgres:18
```

## Maintenance

### Updating Base Images

When new versions of Odoo or PostgreSQL are released:

1. Update `FROM` line in Dockerfiles
2. Update version tags in build commands
3. Test thoroughly in development
4. Update `clv-docker-compose.yml` with new tags
5. Rebuild and push to registry

### Breaking Changes and Upgrade Notes

#### PostgreSQL 18 Volume Mount Change

**Important:** PostgreSQL 18+ changed the recommended data directory structure. When upgrading from PostgreSQL 16 or earlier:

**Old mount point (PostgreSQL ≤17):**
```yaml
volumes:
  - postgres_data:/var/lib/postgresql/data
```

**New mount point (PostgreSQL 18+):**
```yaml
volumes:
  # PostgreSQL 18+ uses /var/lib/postgresql as the mount point
  # This allows pg_upgrade to work properly with version-specific subdirectories
  - postgres_data:/var/lib/postgresql
```

**Why this change?**
- PostgreSQL 18+ stores data in version-specific subdirectories (e.g., `/var/lib/postgresql/18/data`)
- This enables proper `pg_upgrade --link` functionality for major version upgrades
- The new structure is more flexible for managing multiple PostgreSQL versions

**Migration Path:**
If you have existing data on PostgreSQL 16 or earlier:
1. Backup your database using `pg_dump`
2. Update volume mount to `/var/lib/postgresql`
3. Recreate containers with fresh volumes
4. Restore data using `pg_restore`

Alternatively, use `pg_upgrade` for in-place upgrades (advanced users only).

### Security Updates

- Monitor official image security advisories
- Rebuild images when base images are updated
- Update dependencies in Dockerfile if needed
- Test after rebuilding

## Registry Management

### Pushing Images

```bash
# Login to registry
docker login r0.clv.zone

# Push Odoo image
docker push r0.clv.zone/e2eorg/odoo
docker push r0.clv.zone/e2eorg/odoo:19.0

# Push PostgreSQL image
docker push r0.clv.zone/e2eorg/odoo-postgres
docker push r0.clv.zone/e2eorg/odoo-postgres:18
```

### Pulling Images

```bash
# Pull latest versions
docker pull r0.clv.zone/e2eorg/odoo
docker pull r0.clv.zone/e2eorg/odoo-postgres

# Pull specific versions
docker pull r0.clv.zone/e2eorg/odoo:19.0
docker pull r0.clv.zone/e2eorg/odoo-postgres:18
```

## License

These custom images are based on:
- Official Odoo image (LGPL-3.0)
- Official PostgreSQL image (PostgreSQL License)

Custom scripts and modifications are maintained by the Clouve Platform team.

