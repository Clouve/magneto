# Gibbon's install gate

Whether a start installs Gibbon, and what support does when a start stops (D503-218). The gate is
`install-gate.sh`, the same file as the Moodle, ownCloud and Odoo images'; Gibbon's side is `install-record.sh`.
`tests/gibbon-cut-install.test.sh` checks all of this, and its `runbook` case runs this file's commands as written.

### A first install that was stopped part way

A first start can be stopped while the code is copied or `auto.php` runs: the kubelet restarts a pod that misses its
startup budget, and a node can be drained or run out of memory. Before 5.0.3 the entrypoint made `clouve/installed/`
before it ran the install, and installed only when that folder was missing, so the next start took such a site for
installed. A site cut before `auto.php` wrote `config.php` then sent every page to `installer/install.php`, Gibbon's web
installer, where anyone could choose the database and the admin; a site cut later had part of its tables and no admin.
And `www-data`, which owns `/var/www/html`, could remove `clouve/` and have the next start install over the site with
the owner's password.

The gate keeps a record in `/var/www/html/.clouve-state/`, root's with mode 700: `installing` (written just before the
install's first write), `installed` (written after its last, before Apache and cron start), `last-good` (each start
that finds the site installed) and `needs-attention` (the note of a start that stops). Each holds a UTC time,
`YYYY-MM-DDTHH:MM:SSZ`. Anything at that name but a folder of root's with mode 700 is moved aside and never read.
`upgrade.sh` leaves the folder root's. The scheduled tasks keep their records there too (`task-*`, `choice-*` and
`tasks-site`; `gibbon-cron.sh`). The gate doesn't read those.

A first install that can't write one of its settings (`auto.php`) or the school years (`school-year.sh`) ends there,
before `installed`, with one of these lines, and the next start installs again, as in 2 below (D503-938):
`Installer: settings failed, so the install ends here. The next start installs again.`
`✗ Error: could not set the school years from the install date, so the install ends here. The next start installs again.`

A new site's database comes from the image's ready-made copy (the README, "The ready-made database"). When an install from it
fails, the start says so, removes what it left as in 2 below, and installs with Gibbon's own installer without a restart. The record
stays at `installing` all the while. So a start that is cut off, whichever way it was installing, is done again as in 2, and
that install doesn't use the copy.

Gibbon counts as installed when `config.php` is a regular file that isn't empty (Gibbon's own test) and `gibbonPerson`
has a row: `gibbon.sql` adds no person, and `auto.php` adds the admin at its end. Each start decides, in this order:

1. `installed` is in the record: the site starts when Gibbon counts as installed, and stops when it doesn't.
2. `installing` without `installed`: a first install was cut off. The start logs
   `[clouve-start] Gibbon's first install on this volume was cut off on <YYYY-MM-DD HH:MM> UTC, so it is done again from the start: the cut install's tables and files are removed first.`,
   waits until no other connection of the site's database user runs a statement (at most 180 s, with
   `[clouve-start] waiting up to 180 s for the cut install's database statements to end (<n> still running)`), drops
   every table and view whose name starts with `gibbon`, checks that none is left, empties `/var/www/html` (the record
   and `lost+found` stay), and installs as on a new site. The Education Kit's three views (`moodleUser`,
   `moodleCourse`, `moodleEnrolment`) stay, and the install replaces them (`CREATE OR REPLACE VIEW`). When the
   database doesn't go quiet, or a table or a file is still there, the start ends with
   `[clouve-start] Gibbon's first install can't be done again yet: <what is left>. Nothing else was changed, and the next start tries again.`
3. No record: a site that Gibbon counts as installed (every site installed before 5.0.3) gets `installed` written and
   starts. When the record's folder was renamed on such a site, the start also names the old one:
   `[clouve-start] /var/www/html/<name> looks like Gibbon's state folder under another name. It isn't read; a new one was made at /var/www/html/.clouve-state. Support can remove the old one.`
   A new volume (nothing but a `lost+found` of root's) and no `gibbon` table: a first install. Anything else stops.

   Before it writes `installed` on a site with no record, the start finishes a first install that a 5.0.2 start cut
   inside `auto.php` after it made the admin (D503-275). The gate runs that finish itself (`GATE_BEFORE_RECORD` in
   `install-gate.sh`), after its check of the record's folder and its own read of the database, right before it writes
   the record, and writes it only when the finish succeeds (D503-920): no read the finish didn't make can record the
   site. Gibbon's own test passes on such a site, but the setting
   `registerGibbonSupport` (scope `System`) is still empty, as `gibbon.sql` ships it (D503-892). `auto.php` writes `Y`
   or `N` there as its last System setting, after the admin's staff row and the settings before it, and no page of
   Gibbon's changes it, so a finished site never has it empty, whatever its school changed since. A cut between
   that setting and Finance's email, the one statement after it, isn't seen. Through
   the mysql client, with none of the site's code, in one transaction and in Gibbon's own `sql_mode` (`''`, as
   `src/Database/MySqlConnector.php` sets it), the start adds the admin's staff row (`Teaching`, as `auto.php` does)
   when there is none, and gives each setting `auto.php` writes after the admin the value it would write from this
   start's settings, only where the setting still holds `gibbon.sql`'s value: a value the school changed stays.
   `install.sh` runs `school-year.sh` after `auto.php`, so such a site also has `gibbon.sql`'s school years (2025-2026
   Current). In the same transaction the start sets them as `school-year.sh` does, from today's date, while they are
   still exactly `gibbon.sql`'s and no student is enrolled (D503-921). It logs what it did:
   `[clouve-start] Gibbon's first install, before 5.0.3, was cut before it finished, so this start finished it: the admin is a teaching staff member now; <n> of the install's settings still had the values Gibbon ships with and now have the install's; the school years were set from today's date, as a first install sets them.`
   (each part only when it applies). When the school has changed its years, or has students enrolled, they stay, and
   the start says so:
   `[clouve-start] Gibbon's school years were left as they are: they aren't the ones Gibbon ships with, or students are enrolled already. The school moves to a new year with Gibbon's year rollover.`
   When it can't read the signs, the site's school years or `gibbon.sql`'s, when a command it runs fails or isn't
   there (D503-937), or when the write fails, the start ends before it records anything,
   with
   `[clouve-start] ERROR: this start can't read whether Gibbon's first install finished, so it ends here. Nothing was changed, and the next start checks again.`
   or
   `[clouve-start] ERROR: Gibbon's first install, before 5.0.3, was cut before it finished, and this start couldn't finish it, so it ends here. Nothing was changed, and the next start tries again.`,
   and the next start tries again. The Education Kit's Moodle views (`GIBBON_INTEGRATION_SQL_*`, with
   `ENABLE_MOODLE_INTEGRATION` true) come from the entrypoint's integration block, which runs at every start while
   its marker, `clouve/installed/.moodle-integration-setup`, is missing, as Moodle's half does (D503-921): a site
   recorded without them gets them, and SQL that fails is tried again at the next start.
   `tests/gibbon-cut-install.test.sh` checks all of it: `window` makes such a site with the 5.0.2 image (as an Education Kit site) and checks the finish,
   the school years and the views; `mid-settings` cuts inside the settings; `staff-removed` checks that a finished
   site whose school changed it is left alone; `views` checks the views on a first install whose SQL fails once and on
   a 5.0.2 site cut after `auto.php`; `unit` checks each refusal, the gate with each read failing in turn, and
   `gibbon.sql`'s years that can't be read or a command that fails or isn't there (D503-937); `install-steps` checks a
   first install whose school years or a setting can't be written (D503-938).

A first install checks `GIBBON_PASSWORD` before it writes anything, and with none the start stops with
`[clouve-start] STOPPED gibbon: GIBBON_PASSWORD is empty, so Gibbon isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed.`
Like the gate's other stops (below), it leaves the note, with `kind=password` (D503-910), starts the clouve-ops sshd
and waits behind the stopped page; the note is the only thing it writes.
The version marker, `clouve/installed/<version>`, is written after the install, never before.

A start that stops changes nothing on the site. It logs one line that names what is gone and what support does:

`[clouve-start] STOPPED gibbon: config.php is gone or empty, but this volume already holds a site, so it isn't installed again. An install would run the site's own files with the owner's password. Nothing was changed. Clouve support puts the missing piece back from the image, which keeps everything on the site.`

What it names comes from Gibbon's own test (`install-record.sh`). `config.php is gone or empty` (a link or a folder
there counts as gone), while the database still holds its people, ends with the repair, as above (see
[Putting back what a stop names](#putting-back-what-a-stop-names)). `the people in the site's database are gone` and
`config.php and the people in the site's database are gone` end with the restore instead: "Clouve support restores the
deployment from its newest backup from before <date>, or, if the site stops the same way on that one, from before
<last good date>. What changed on the site after that backup is lost." (Without a `last-good`, the middle reads "or an
older one if the site stops the same way on that one".)

The start also leaves the note `.clouve-state/needs-attention` for the AI Assistant (`reason`, `since`, `from`, `to`,
`kind=repair`, `last_good`), starts the clouve-ops sshd and waits with no Apache and no cron, while the stand-in shows
a page on port 80: "Gibbon needs Clouve support" (`/clouve/standin`, the same files in the Moodle, Gibbon, ownCloud and
Odoo images; Moodle's README, "A first install that was stopped part way", says what it answers, and
`tests/standin.test.sh` checks it). `/` and `/index.php`, the probe's path, get 200, so the deployment stays ready and
isn't restarted, and every later start stops the same way; anything else gets 503, and every answer has the header
`X-Clouve-Standin: gibbon`. While a first install or its redo runs, the same stand-in shows "Gibbon is being set up".
A start that goes on removes the note. The first install and its redo have 30 minutes (D503-381; Moodle's README, "The
set-up's limit", says why and how): past that, the start stops with the line "[clouve-start] STOPPED gibbon: Gibbon's
first install didn't finish within 30 minutes, ...", leaves the note, starts the clouve-ops sshd and waits behind the
stopped page, and the next start redoes the install. Apache never serves `/installer` (`apache-no-web-installer.conf`, put in place
at every start), so a site whose `config.php` goes while Apache runs answers 403 there, never with the web installer.

A site whose first install was stopped before 5.0.3 has no record, so this image stops on it. Its `config.php` is
missing, or `gibbonPerson` is missing or empty, so its line says the restore; `repair.sh` (below) leaves it alone and
points here. Support installs it again once they have checked that it never served (no person in `gibbonPerson`): on
this image, as root in the waiting Gibbon container,

```bash
mkdir -p -m 700 /var/www/html/.clouve-state
date -u +%Y-%m-%dT%H:%M:%SZ > /var/www/html/.clouve-state/installing
```

then restart the container. The next start logs the `[clouve-start] Gibbon's first install on this volume was cut off`
line above and installs.

### Putting back what a stop names

When a STOPPED line ends with "Clouve support puts the missing piece back from the image", support runs this as root in
the waiting Gibbon container (`kubectl exec` or `docker exec`, where the deployment's settings are), then restarts the
container:

```bash
/clouve/gibbon/installer/repair.sh
```

It puts back `config.php`, and only while the site's database still holds its people. The new `config.php` has what
Gibbon's installer writes there, from the deployment's settings, with a new `$guid`: everyone signs in again, and
nothing else changes. Whatever is at `config.php` that isn't a file with settings (a link, a folder, an empty file) is
first renamed aside to `config.php.aside-<time>-<pid>`, never followed or read. It runs no PHP and nothing of the
site's. In every other case it changes nothing, and its one `[clouve-repair]` line says why: the site needs the restore,
or its first install was cut before 5.0.3 (the steps above). `tests/gibbon-cut-install.test.sh`'s `finished` case runs
this block as written, and `tests/repair.test.sh` checks each refusal and that a link put at `config.php` is never
written through.
