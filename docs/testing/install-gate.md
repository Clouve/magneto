# The install gate, the stand-in and support's repair

From 5.0.3 a start installs an app only when root's own record allows it. Site code runs as www-data (or odoo) and owns the
volume, so nothing it can write, such as a marker file or `config.php`, may decide that. The eight app images with a gate
are Moodle, Gibbon, ownCloud, Odoo, WordPress, Nextcloud, SuiteCRM and LimeSurvey. The library's header
(`apps/moodle/image/installer/install-gate.sh`) has the whole decision; each app's README has its own test, its stop lines
and the runbook for support ("Whether a start installs ...", "A first install that was stopped part way", "Putting back what
a stop names"; Gibbon's is `apps/gibbon/image/installer/INSTALL-GATE.md`).

## Rules

- `install-gate.sh` and `clouve-signal.sh` are the same bytes in all eight images. Change every copy together.
- The record's folder is root's with mode 700: `.clouve-state` at the top of the main volume, SuiteCRM's
  `tmp/clouve-backup`, LimeSurvey's `clouve/`, and from 5.0.6 Nextcloud's `_oc_upgrade` (its README, "Where the record
  is"). Anything else at that name is moved aside, never read or followed.
- `installing` is written after the password check and before the install's first write, `installed` after its last. A first
  install that was cut off is removed and runs again. Any other site that isn't installed stops the start.
- A stop logs one `[clouve-start] STOPPED <app>:` line on stdout, leaves the note `needs-attention` (six keys, `since` and
  `last_good` among them) and waits with sshd up, no Apache, and the stand-in's stopped page on the app's port. The line
  names what is gone and ends with support's repair, or with the dated restore when only a backup has the site. A start
  with no owner's password stops the same way, and the note is its only write.
- `GATE_BEFORE_RECORD`'s check runs only on a site with no record that is about to be recorded. Only its status 0 records,
  3 is a stop the caller waits on, and anything else ends the start. The container's environment can't set it.
- In six entrypoints (all but SuiteCRM's and LimeSurvey's, which decide in their own) one case takes `gate_decide`'s status:
  0 goes on, 3 waits with `gate_wait`, any other ends the start.
- A first install has a time limit: 30 minutes, Moodle's 45 and Nextcloud's 40, or `CLOUVE_INSTALL_LIMIT_SECONDS`. Past it the
  start stops the same way. The limit's watchdog first stops every process below the start (SIGSTOP), then kills them all, so
  no step can go on to its next command, and what a step would tidy up at its end stays there. A step that is ended so has the
  status 137 (SIGKILL), where it was 143 before 5.0.6; the stopped start itself waits and has none. Only the signal writer is
  spared. The set-up page and sshd start again.
- An entrypoint looks for a stop request a last time right before it starts the server. In the images that stop on SIGWINCH
  (Gibbon, Moodle, WordPress, Nextcloud, SuiteCRM and LimeSurvey) Apache listens for it 0.05 to 0.16 seconds later. A stop in
  that time is lost, the site starts, and the platform kills it after the grace time. SIGTERM isn't lost there.
- The stand-in (`image/standin/`, the same three files in six images, copied to `/clouve/standin` with a static busybox;
  SuiteCRM and LimeSurvey have `standin-router.php`) serves a static page while a first install, its redo or a stop's wait
  runs. GET or HEAD of `/` and the probe's path get 200, anything else 503 with `Retry-After`, and every answer has
  `X-Clouve-Standin: <app>`. It runs as nobody with no environment, and nothing of the request comes back.
- A new image with a gate needs a row in `tests/persona-stop-note.test.sh` and in magneto-skills'
  `tests/standin-table.test.sh`.

## Tests

All need Docker, and run on new cluster disks with no network. Each header lists the cases.

```bash
# The library, the copies in the eight images, and the entrypoints' and Dockerfiles' use of them. About 40 seconds
bash tests/install-gate-lib.test.sh [--image <ref>]

# Each app's own side: a first start killed at each step, a failed, hung or finished one, no password, a site 5.0.2 cut,
# 5.0.2's site upgraded and the way back
bash tests/install-gate.test.sh [--image <name>=<ref>]... [wordpress|nextcloud|suitecrm|limesurvey]... [<case>...]   # about 60 minutes for everything
bash tests/moodle-cut-install.test.sh [--image <name>=<ref>]... [<case>...]      # about 40 minutes
bash tests/gibbon-cut-install.test.sh [--image <name>=<ref>]... [<case>...]      # about 20 minutes
bash tests/owncloud-cut-install.test.sh [--image <name>=<ref>]... [<case>...]    # about 15 minutes
bash tests/odoo-install-record.test.sh [--image <name>=<ref>]... [<case>...]     # about 8 minutes

# The stand-in
bash tests/standin.test.sh [--image <app>=<ref>]... [static|moodle|gibbon|owncloud|odoo]...     # about 2 minutes; static needs no Docker
bash tests/kit-standin.test.sh [--image <app>=<ref>]... [static|wordpress|nextcloud]...         # about a minute

# Support's scripts: repair.sh, SuiteCRM's release-scheduler.sh, and the arguments they refuse (status 2, nothing written)
bash tests/repair.test.sh [--image <app>=<ref>]... [moodle|gibbon|owncloud]...       # about a minute
bash tests/support-args.test.sh [--image <app>=<ref>]... [usage|suitecrm|nextcloud]...

# The time limit, with an install step that sleeps, and real installs that finish within it
bash tests/late-stop.test.sh      # a stop request in the last steps of a start, in seven apps. No Docker
bash tests/install-limit.test.sh [--image <name>=<ref>]... [moodle|gibbon|owncloud|odoo|owncloud-finished|odoo-finished|odoo-frozen|orphans]...   # about 20 minutes; orphans, what a stopped set-up leaves running, a minute and a half
```

The runbook and repair cases run the README's (or `INSTALL-GATE.md`'s) code blocks as they are written, so a change to one
of those blocks needs its test run.
