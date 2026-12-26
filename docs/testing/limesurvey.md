# Testing the LimeSurvey image

Design and runbooks: `apps/limesurvey/README.md` ("What a start does", "The in-place upgrade", "The SuiteCRM plugin", "Runbook for
staff"); the plugin's own rules are in `apps/limesurvey/image/installer/SuiteCRMIntegration/README.md`. Every test builds the two
images, or takes `--image limesurvey=<ref> --image limesurvey-mariadb=<ref>`. All need Docker; each header lists its cases.

```bash
bash tests/limesurvey-image.test.sh           # what the two images hold
bash tests/limesurvey-entrypoint.test.sh      # a new install and what every start does. About 2 minutes
bash tests/limesurvey-apache.test.sh          # what Apache serves, denies and logs, and its keep-alive timeout
bash tests/limesurvey-upgrade.test.sh [--old-image <version>=<ref>]... [--snapshot <version>=<volume>]... [<case>...]    # 6.16.1 and 6.17.18 sites upgraded in place. About 12 minutes; git
bash tests/limesurvey-plugin.test.sh          # the SuiteCRM plugin, against a stand-in for SuiteCRM
bash tests/limesurvey-plugin-plan.test.sh [--image <php image>]    # the plugin's plan is the sync's own dry run; no LimeSurvey runs
bash tests/limesurvey-workers.test.sh [measure|cap]...    # Apache's worker limit follows the memory limit. About 6 minutes
bash tests/install-gate.test.sh limesurvey    # the install gate (install-gate.md)
./test.sh apps/limesurvey                     # the URL round trip; the log says "PUBLIC_URL has changed"
```

The upgrade's cases: `upgrade`, `upgrade-6.17`, `failure`, `kills`, `kills-random`, `bad-dump`, `no-space`, `full-volume`,
`stuck-state`, `stop`, `untrusted-state`, `runbook`, `refusals`. `runbook` runs the README's code blocks as written, so a change
to one of them needs that case. `--snapshot 6.16.1=<volume>` keeps the seeded old site for the next run.

`limesurvey-plugin` needs the npm registry once for a small Node image (`LS_PLUGIN_JS_IMAGE` names one that is already built).
`tests/crm-kit.test.sh` covers the real pair (`customer-kit.md`).

Shared tests that take `limesurvey`: `new-disk-start`, `admin-password`, `app-ops-password`, `start-exec-env`, `ssh-host-keys`,
`clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- The image has LimeSurvey 7.10.0 from upstream's zip with its checksum, upstream's fix 6487164b in `Update_700.php`, and the
  in-app updater off. The MariaDB image refuses a data directory that a newer MariaDB wrote. Every dump is loaded as www-data
  with the client's `--sandbox`.
- A quiet keep-alive connection must outlast Traefik's 4 s: still open after 4 s, closed by 7 s.
- Apache's worker limit is 41 at the Customer Kit's 1 GB and 150 with no memory limit.
- The plugin: Leads and Cases are the only targets, an encrypted question can't be mapped, a sync log keeps what was sent only
  for a sync that failed, no answer, password, client secret or token goes into a log, and every token is signed out when its
  request ends. A question's own mappings are the source; the table of mappings is a copy.
