# Testing the SuiteCRM image

Design and runbooks: `apps/suitecrm/README.md` ("What happens at every start", "The upgrade from an older version", "Staff
runbook"). Every test builds the two images, or takes `--image suitecrm=<ref> --image suitecrm-mariadb=<ref>`. All need Docker;
each header lists its cases, and naming cases limits a run.

```bash
bash tests/suitecrm-image.test.sh                    # what the two images hold. python3
bash tests/suitecrm-entrypoint.test.sh [<case>...]   # a new install at 1 GB, restarts, the background jobs. About 5 minutes
bash tests/suitecrm-install-passwords.test.sh [<case>...]   # an install cut off in four ways leaves neither password behind. About 4 minutes
bash tests/suitecrm-upgrade.test.sh [<case>...]      # a real 8.9.1 site upgraded in place, 28 cases. About 80 minutes for all; git
bash tests/suitecrm-self-upgrade.test.sh [<case>...] # a site this image installed, upgraded by a later one. About 55 minutes; python3
bash tests/suitecrm-v8-access.test.sh [--image <name>=<ref>]... [files|access|link]...    # the V8 API's fixed copies, and the Customer Kit's link. GNU patch
bash tests/suitecrm-test-lib.test.sh                 # two runs at once never remove each other's images
bash tests/suitecrm-standin-page.test.sh             # the stopped page names the AI Assistant only where there is one
bash tests/install-gate.test.sh suitecrm             # the install gate (install-gate.md)
./test.sh apps/suitecrm                              # the URL round trip; the log says "the site address in SuiteCRM's settings is now <url>"
```

- `suitecrm-entrypoint` makes a network on 198.51.100.0/24, so run one copy at a time. Its cases: `wait`, `refuse`, `install`,
  `restart`, `cut-off`, `stamp-swap`, `demo`, `password`, `address`, `empty-db`, `odd-name`.
- `suitecrm-install-passwords`'s cases: `limit`, `stop`, `kill`, `fail`. It looks for the passwords themselves, on the whole
  volume and in the container's own files and log.
- `suitecrm-upgrade`: `SUITECRM_TEST_GOLD=<dir>` keeps the 8.9.1 site between runs, and runs with different
  `SUITECRM_TEST_PREFIX` values can then share it side by side. `--image suitecrm-old=<ref>` and `suitecrm-mariadb-old=<ref>` take
  old images that are already built. It runs the README's runbook as written, so a change to a code block there needs it.
- `suitecrm-self-upgrade`'s cases: `plain`, `kill`, `migration`, `other-version`, `restore-swap`, `remove-swap`, `chown-swap`,
  `tmp-move`, `tmp-race`, `locked-folder`, `load`, `forged`.

Shared tests that take `suitecrm`: `new-disk-start`, `support-args`, `admin-password`, `app-ops-password`, `start-exec-env`,
`closed-folders`, `ssh-host-keys`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- The image has SuiteCRM 8.10.2 from the release zip with its checksum, on php:8.3-apache, with nothing fetched over plain
  HTTP, no compiler left, and PHP libraries moved to fixed releases. The MariaDB 12.3 image refuses a data directory that a
  newer MariaDB wrote. Every dump is loaded as www-data with `--sandbox`.
- Root uses the state folder only from inside it. The upgrade merges a customer's folder over the new code's as www-data: the
  same files are dropped, changed ones kept as `.kept-N`, and links moved, never followed.
- `ModuleService.php` and `RelationshipService.php` are fixed copies (`installer/legacy-fixes`, listed in its `FIXES` file). Each is
  SuiteCRM's own file but for the lines in `tests/lib/suitecrm-legacy-fixes.diff`, and a start puts a copy only over SuiteCRM's
  own file: a changed one gets a warning.
- The Customer Kit's link user (portal-only, no usable password) gets no record but its creates in every module, and no
  relationship; the role and the hooks refuse it even with SuiteCRM's own V8 files put back. A start whose hook file www-data
  can't read turns the user off and ends its tokens.
