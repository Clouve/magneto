# Testing passwords, the clouve-ops sshd and the database images

README.md, "The clouve-ops SSH channel", has the rules these tests hold the images to. Run from the repo root. All need
Docker and use no network, unless a line says otherwise. Naming images or apps limits a run, and `--image NAME=REF` takes
one that is already built. Each header has the invariants and cases.

## App images

```bash
# tini is PID 1 and keeps the container's whole environment for the AI Assistant; no other process, file or log line holds
# the owner's password, CLOUVE_OPS_PASSWORD or the start's other secrets, through a first install and a restart. PHP that
# www-data planted runs only as www-data. Gibbon and Moodle are installed twice: from the ready-made database and by their
# own installer. Needs python3 with PyYAML. About 25 minutes for SuiteCRM and LimeSurvey, 2 to 10 for each of the others.
# --old-ref picks the 5.0.2 images' commit (default e5ddd17)
bash tests/admin-password.test.sh [--image <name>=<ref>]... [--old-ref <commit>] [suitecrm|limesurvey|wordpress|moodle|nextcloud|gibbon|owncloud]...

# The same rule without the timing: which programs a start runs with which passwords (names only). About 30 seconds
bash tests/start-exec-env.test.sh [--image limesurvey=<ref>] [--image suitecrm=<ref>] [limesurvey|suitecrm]...

# CLOUVE_OPS_PASSWORD stays out of Apache and PHP, and clouve-ops still signs in
bash tests/app-ops-password.test.sh [--image <name>=<ref>]... [wordpress|gibbon|moodle|limesurvey|suitecrm]

# No password on a command line in the Gibbon, Moodle, WordPress, LimeSurvey and SuiteCRM installers. No Docker
bash tests/installer-db-password.test.sh

# A rotated database password reaches the app at its next start (the other apps' own tests cover them)
bash tests/db-password-restart.test.sh [--image <name>=<ref>]... [wordpress|odoo|nextcloud|owncloud]

# No image with the clouve-ops sshd ships SSH host keys, and each container makes its own
bash tests/ssh-host-keys.test.sh [--image <name>=<ref>]... [<name>...]
bash tests/moodle-ssh-host-keys.test.sh [--tag <tag>]      # Moodle's two images; ./build.sh moodle first
bash tests/ssh-host-keys-checks.test.sh                    # the check itself, on a fake docker. No daemon

# A chmod -R by mistake left folders the app's user can't open: each start step puts them right. About 20 seconds
bash tests/closed-folders.test.sh [--image <app>=<ref>]... [moodle|gibbon|wordpress|owncloud|suitecrm|odoo]...
```

## Database images

```bash
# Zombies after 40 clouve-ops SSH sessions, a background job killed (PostgreSQL can end its connections and restart),
# sshd's parent under tini, no CLOUVE_OPS_PASSWORD in the server's environment, a clean docker stop
bash tests/db-image-zombies.test.sh [--image <name>=<ref>]... [<name>...]

# clouve-ops signs in, in an unconfined container on an Ubuntu host too, and nobody else does
bash tests/db-image-ssh-sign-in.test.sh [--image <name>=<ref>]... [<name>...]

# gosu is built with a current Go (the bases' was built with Go 1.24.6, CVE-2025-68121) and still starts the server as mysql
bash tests/db-image-gosu.test.sh [--image <name>=<ref>]... [<name>...]
bash tests/odoo-postgres-gosu.test.sh                      # the same for odoo-postgres

# The MySQL images ship no MySQL Shell (its bundled Python carried a critical certifi advisory)
bash tests/mysql-image-shell.test.sh [--image <name>=<ref>]... [gibbon-mysql|moodle-mysql]
```

A new database image goes into the lists in `tests/db-image-zombies.test.sh` and `tests/db-image-ssh-sign-in.test.sh`.
