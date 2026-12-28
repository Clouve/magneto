# Testing the Moodle image

Design and runbooks: `apps/moodle/README.md` (90 KB; find the section with `grep -n '^##' apps/moodle/README.md`), above all
"Security notes: what the start runs as root", "Upgrading to a newer image", "The PHP libraries on an installed site" and
"Putting back what a stop names". The Education Kit's side is `bundles/education-kit/README.md`. Build first with
`./build.sh moodle`, or pass `--image NAME=REF`. All need Docker unless a line says otherwise; each header lists its cases.

```bash
# upgrade.sh keeps the plugins admins added when a newer Moodle replaces the code tree. The last run downloads the previous
# and the pinned Moodle once (about 190 MB, checksums checked) into magneto/moodle-tarballs under the test cache folder
bash tests/moodle-upgrade-plugins.test.sh
MOODLE_PLUGIN_ZIPS=<folder> bash tests/moodle-upgrade-plugins.test.sh    # with real plugins, ZIPs as Install plugins takes them

# A real site through a real upgrade from the image at --from to the one at --to (default latest). About 5 minutes; python3
bash tests/moodle-site-upgrade.test.sh --from <previous dated tag> [--plugin-zips <folder>] [--cut-off]
bash tests/moodle-site-upgrade.test.sh --from <previous dated tag> --newer-core-plugin

# Root never runs the site's code, and never reads or writes through a link the site left. About 8 minutes.
# --no-docker runs only the static and config.php cases (perl)
bash tests/moodle-root-paths.test.sh [--image <name>=<ref>]... [--no-docker]
bash tests/moodle-version-stamp.test.sh [--image <name>=<ref>]... [--no-docker]

# MOODLE_TIMEZONE sets a new site's time zone, and no later start touches it. About 5 minutes; listing needs PyYAML alone
bash tests/moodle-time-zone.test.sh [--image <name>=<ref>]... [listing|image|names|step|sites]...

# MOODLE_SHORTNAME and MOODLE_FULLNAME name a new site and its admin, and no later start touches them. About 5 minutes
bash tests/moodle-names.test.sh [--image <name>=<ref>]... [listing|names|step|sites]...

# The ready-made database: both ways give the same site, no two sites share a key, and every way it can fail. About 8 minutes
bash tests/moodle-ready-db.test.sh [--image <name>=<ref>]... [<case>...]
bash tests/moodle-ready-db.test.sh [--image <name>=<ref>]... time    # both ways at the listing's limits, on a quiet machine

# The Education Kit's Moodle waits up to 10 minutes for Gibbon on its first start, and makes its link by one restart when
# Gibbon comes later. clock and watch take seconds and no Docker, late and after about 8 minutes, never about 16
bash tests/moodle-gibbon-wait.test.sh [--image <name>=<ref>]... [clock|watch|late|never|after]...

# The Education Kit's Moodle keeps its copy of Gibbon's database password in step at every start
bash tests/moodle-gibbon-password.test.sh

bash tests/moodle-cut-install.test.sh        # the install gate (install-gate.md). About 40 minutes
bash tests/vendor-refresh.test.sh            # installer/refresh-vendor.sh, Gibbon's and Moodle's (gibbon.md)
bash tests/php-vendor.test.sh moodle         # the built image's fixed libraries, and an old site that starts on it
```

Shared tests that take `moodle`: `new-disk-start`, `install-limit`, `standin`, `repair`, `admin-password`, `app-ops-password`,
`closed-folders`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- `moodle-ready.sql.gz` and `moodle-ready.json` belong to one Moodle release, its plugins and the image's PHP extensions.
  After a change of any of them in the Dockerfile, run `apps/moodle/ready-db/make.sh` (the README, "The ready-made
  database"). Until then the `record` case fails after a change of the release or a plugin, and
  `tests/ready-db-record.test.sh` after a change of the release. After a change of the extensions only the cases
  `make` and `same` fail.
- `ready-db/mark.py` finds a date of the install by its second. A date without a time, such as that day's midnight, would be
  the same in both installs and stay in the file as a fixed date. Moodle 5.3 has none. After `make.sh` for a new Moodle, look
  for one among the numbers in the file that are dates.
- `tests/lib/compare-installs.py` compares two sites and allows only the differences in
  `tests/lib/compare-installs-moodle.json`. An entry names a table, a column and what both values have to be. Add one only
  for a value that every site makes for itself, and see that `ready-site.php` makes it.
- A new site with an `http://` address never uses the ready-made database. A test that has to cover it needs an `https://` one.
- Two images with the same Moodle have no upgrade to test: `moodle-site-upgrade` says so and exits 2. Check a release that
  keeps Moodle's version with `tests/new-disk-start.test.sh moodle --upgrade-from <previous dated tag>` instead.
- `upgrade.sh` holds back, in `clouve/upgrade-stash/`, an added plugin that the new Moodle ships itself or whose `version.php`
  says it won't work with it. A site with an added plugin newer than the new Moodle's own copy isn't touched (status 3; the
  entrypoint keeps the old code running). A start that is cut off runs the upgrade again, after clearing the lock that
  Moodle leaves. The old Moodle's Classic theme is never copied back.
- Every step that runs the site's PHP runs as www-data without `CLOUVE_OPS_PASSWORD`, and is followed by
  `reap_www_data STEP || exit 1`, a statement of its own, never in `$( )`, a pipeline or an `if`. After the reap the start
  checks again for links the step left.
- `config.php` is read and changed only through `update-config.sh --read` and `--edit`. Every write, rename and removal on the
  volume runs inside its folder after `cd -P` and a `/bin/pwd -P` check (bash's builtin `pwd -P` reads the path again, which an
  atomic exchange can pass), by plain names, into a new file that is renamed into place.
- The version stamp counts only as a regular file of 1 to 18 digits, so `-gt` can't wrap or run a command in it.
- The image as built must be readable for www-data and clouve-ops whatever modes the build folder had (`moodle-time-zone`'s
  `image` case; `build.sh` refuses closed files too).
