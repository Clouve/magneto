# Testing the repo's own scripts

`build.sh`, `logout.sh`, `start.sh`, `stop.sh`, `logs.sh`, `status.sh`, `test.sh`, and the scans over every Dockerfile.
Run from the repo root. None of these tests needs a Docker daemon: docker, docker-compose, curl, sleep and `devenv/rig`
are stand-ins. Each test's header lists its cases. How the scripts are used is in `DEVELOPER_GUIDE.md`; the push rules
are in `CLAUDE.md`, "Pushing images", and in `build.sh`'s header.

```bash
# build.sh, the build-*.sh wrappers and logout.sh
bash tests/build-prune.test.sh          # --prune; -h or --help alone prints the usage; an unknown argument exits 2
bash tests/build-pull.test.sh           # every build pulls its base (--pull); a --tag push names that one tag, no :latest
bash tests/build-push-tag.test.sh       # the dated-tag and new-tag rules, the rig's exemption, the io.clouve.signal label
bash tests/ready-db-record.test.sh      # each ready-made database fits its app; a UAT or prod push is refused when one doesn't. No Docker
bash tests/build-closed-files.test.sh   # an image/ folder with a file others can't read is refused before any docker call
bash tests/logout.test.sh               # which registry logout.sh clears, and the arguments it refuses

# start.sh, stop.sh, logs.sh, status.sh and test.sh
bash tests/compose-command.test.sh      # the docker compose plugin or docker-compose (lib/compose.sh), -h, refused arguments
bash tests/start-test-ports.test.sh     # start.sh's address list, and the port test.sh finds the app on
bash tests/test-sh-checks.test.sh       # test.sh's helpers and steps; python3 with PyYAML

# Every Dockerfile under apps/ and bundles/
bash tests/dockerfile-base-tags.test.sh    # every FROM and COPY --from names a tag other than :latest
bash tests/dockerfile-early-grep.test.sh   # no RUN line pipes into a grep that stops early

# Every shell test: the check itself (see writing-tests.md)
bash tests/early-grep.test.sh
```

## What the tests hold the scripts to

- `build.sh` refuses to push an app whose Dockerfiles name a base with no tag or with `:latest`, because `--pull` would
  then move the base to a new major version.
- No refusal echoes the tag that was typed. With `--all`, a refused tag stops the run before any target is built.
- The four wrappers (`build-e2e.sh`, `build-dev.sh`, `build-uat.sh`, `build-prod.sh`) pass their arguments on unchanged.
- SuiteCRM's Dockerfile is left out of `dockerfile-early-grep` until its two lines change.
- An argument a script doesn't take is refused with status 2, with no docker call. `-h` or `--help` alone prints the help
  with status 0 (`test.sh`'s anywhere on the line).
- `start.sh`'s address list leaves out a port the app exposes but doesn't publish. LimeSurvey's, SuiteCRM's and the
  Customer Kit's compose files publish on 127.0.0.1 only, so `test.sh` looks for a container on 127.0.0.1, on every
  interface or on both.

## How test.sh judges a URL change

`./test.sh apps/<app> [domain1] [domain2] [port]` starts the app at one address, then another, then the first again.

- A change counts only when the app's image logs its own line for one, matched whole with the colours taken out
  (`url_change_line` in `test.sh`). Moodle, Gibbon and Odoo print `  ✓ URL has changed!`; their "Checking if MOODLE_URL has
  changed..." comes at every start and doesn't count. A new app that takes `${TEST_DOMAIN}` needs its line in
  `url_change_line` first.
- The readiness wait polls the port that 80/tcp is published on, else the one the compose file publishes on `TEST_PORT`,
  never the first one listed (AI Studio's first is SSH's).
- An app whose `docker-compose.yml` takes no `${TEST_DOMAIN}` (AI Studio, the bundles) has no URL to change: `test.sh`
  tests only that it starts and answers, and says so.
- The first start installs the app and may take `FIRST_START_WAIT` (660 s, more than the longest start the platform
  allows, about 603 s for Moodle; 510 s in a version published before 5.0.6). When it never answers, the test fails there,
  so no install is stopped part way for a URL change. A start or a stop that Compose can't make ends the test too, with
  Compose's own message.
- A stand-in's answer (the header `X-Clouve-Standin`) doesn't count as the app.
- An unknown option, more than four arguments, a domain that isn't a host name, or a port outside 1 to 65535 is refused
  with status 2 before Compose runs.
