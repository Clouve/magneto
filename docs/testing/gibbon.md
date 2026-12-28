# Testing the Gibbon image

Design and runbooks: `apps/gibbon/README.md` (60 KB; find the section with `grep -n '^##' apps/gibbon/README.md`), above all
"What the start does on the site's volume", "Scheduled Tasks" and "The PHP libraries on an installed site"; support's repair
is in `apps/gibbon/image/installer/INSTALL-GATE.md`. Build first with `./build.sh gibbon`, or pass `--image NAME=REF`. All need
Docker unless a line says otherwise; each header lists its cases.

```bash
bash tests/gibbon-school-year.test.sh     # the Current school year comes from the install date, not the seed data. No Docker
bash tests/gibbon-root-paths.test.sh [--image <name>=<ref>]... [--no-docker]    # the start never follows www-data's links
bash tests/gibbon-tasks.test.sh [--image gibbon=<ref>] [--image gibbon-mysql=<ref>] [runner|site]...    # the scheduled tasks
bash tests/gibbon-listing-text.test.sh    # the listing's text (manifests-and-personas.md). No Docker
bash tests/education-kit-views.test.sh    # what the Education Kit's Moodle reads: usernames, courses, enrolments. PyYAML

# The PHP libraries (vendor/), Gibbon's and Moodle's
bash tests/vendor-refresh.test.sh         # installer/refresh-vendor.sh, as root in php:8.3-apache with no network
bash tests/php-vendor.test.sh [--image <name>=<ref>]... [--old-ref <commit>] [gibbon|moodle]    # the built images, and an old site on them

bash tests/gibbon-cut-install.test.sh     # the install gate (install-gate.md). About 20 minutes

bash tests/gibbon-ready-db.test.sh [<case>...]    # the ready-made database: both ways give the same site, and every way it can fail
bash tests/gibbon-ready-db.test.sh time           # the database step both ways at the listing's limits. On a quiet machine
```

Shared tests that take `gibbon`: `new-disk-start`, `install-limit`, `standin`, `repair`, `admin-password`, `app-ops-password`,
`closed-folders`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- `installer/root-paths.sh` is the same file as ownCloud's and WordPress's, and the functions of `installer/www-data.sh` are the
  Moodle image's word for word. Change the copies together. Each reap is `reap_www_data STEP || exit 1`, a statement of its
  own.
- The rules of the scheduled tasks are at the head of `installer/gibbon-cron.sh`. Each task starts at its hour in the site's
  own zone, once a day or a week whatever restarts, never late to people; six wait for the school's yes, and on a copy of a
  site all wait. A task that is added to `TASKS` needs its row in `apps/gibbon/README.md` and in the Gibbon skill's
  `playbooks/scheduled-tasks.md` (magneto-skills). `GIBBON_CRON_NOW` stands in for the time in the test.
- The images update libraries in `vendor/` that have critical advisories (Gibbon: `twig/twig`, `phpoffice/phpspreadsheet`;
  Moodle: `mtdowling/jmespath.php`). `refresh-vendor.sh` puts them on a site that already runs the same app version, before
  Apache starts, only when the site's package list and every package file still match what a Clouve image put there.
- `gibbon-ready.sql.gz` and `gibbon-ready.json` belong to one `gibbon.sql`. After a change of `GIBBON_VERSION`, run
  `apps/gibbon/ready-db/make.sh` (the README, "The ready-made database"). Until that is done `tests/ready-db-record.test.sh` and the `record` case fail, and
  `build.sh` refuses a push to UAT or prod.
- `tests/lib/compare-installs.py` compares two sites and allows only the differences in `tests/lib/compare-installs-gibbon.json`.
  An entry names a table, a column and what both values have to be. Add one only for a value that every site makes for itself.
- The Education Kit's SQL goes into a file made by `mktemp`, never a fixed name in `/tmp`.
- The Education Kit's Moodle views give usernames in lower case and a course's number with its zeros. Without either, Moodle's
  sync leaves people out and still exits 0. Moodle's `unenrolaction` is 3, so a person who leaves a class keeps their grades.
  A course's short name has its school year: Moodle makes no second course with a name it has. Both syncs are switched on.
  A new version of the views or the settings reaches a running kit only by hand (the kit's README).
- The Education Kit's three Moodle views come from any start while their marker is missing. A first install whose school years
  or settings can't be written ends before the record, and the next start installs again.
