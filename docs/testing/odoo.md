# Testing the Odoo image

Design and runbooks: `apps/odoo/image/README.md` ("Users and passwords", "The site's address and the proxy", "Initialization
Process"). Build first with `./build.sh odoo`, or pass `--image NAME=REF` (`odoo-old` is an older image). All need Docker
unless a line says otherwise; each header lists its cases.

```bash
bash tests/odoo-entrypoint.test.sh          # odoo.conf's lock and proxy mode, the secrets taken out of Odoo's environment. No Docker
bash tests/odoo-persona-commands.test.sh    # the persona's commands (manifests-and-personas.md). No Docker
bash tests/odoo-addons-path.test.sh         # an empty /mnt/extra-addons logs no warning
bash tests/odoo-init.test.sh                # tini is PID 1: no zombies, the SIGHUP restart, a clean docker stop. Builds both images
bash tests/odoo-base-url.test.sh [--image <name>=<ref>]...    # web.base.url behind the proxy, and one visitor's wrong passwords
bash tests/odoo-non-root.test.sh            # Odoo runs as odoo; no password on a command line or in a log; the database manager
bash tests/odoo-restart-count.test.sh       # odoo-non-root's restart check, on a stub docker. No daemon
bash tests/odoo-postgres-gosu.test.sh       # odoo-postgres's gosu
bash tests/odoo-install-record.test.sh [--image <name>=<ref>]... [static|cut-base|cut-admin|forged|no-password|to-upgrade|legacy|admin-502|admin-login|admin-taken|admin-refusals|signals]...    # the install gate. About 8 minutes
```

Shared tests that take `odoo`: `new-disk-start`, `install-limit`, `standin`, `closed-folders`, `db-password-restart`,
`ssh-host-keys`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- `odoo.conf` locks the database manager from the first install on: `list_db = False` and a `dbfilter`, never `db_name`, for the
  deployment's database, and `proxy_mode = True`. It is odoo's, mode 600. `addons_path` names `/mnt/extra-addons` as a pattern.
- `lib.sh`'s secret-name rule is magneto-agent's: keep the two in step. `odoo_unset_secrets` takes every secret and `PGPASSWORD`
  out of Odoo's environment, and the markers are written under `env -i`.
- Links and files that code running as odoo could leave in `/var/lib/odoo` never make root write to or change anything outside
  it.
- The gate also refuses a site whose admin's password is still `admin` (`GATE_BEFORE_RECORD`'s check): with
  `ODOO_ADMIN_PASSWORD` the admin gets the deployment's password, without it the start stops. The check returns 0 only on an
  answer it read, never on a failed python3 or passlib.
- Odoo logs a visitor's text, so a forged STOPPED line in a login must stay on stderr (the `signals` case).
