# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**Magneto** is a Docker Compose-based system for packaging containerized applications (WordPress, Moodle, Gibbon, LimeSurvey, Odoo, OwnCloud, Nextcloud, SuiteCRM, AI Studio) for deployment in Kubernetes-based marketplace environments. It provides standardized structures for single applications and multi-application bundles.

## Common Commands

### Build Images
```bash
# Build a specific app (multi-platform: amd64 + arm64)
./build.sh wordpress
./build.sh apps/wordpress

# Build all apps
./build.sh --all

# Build and push to this machine's rig's Harbor (<RIG_REGISTRY_HOST>/e2eorg from devenv/rig --env; REGISTRY picks
# another registry). --tag pushes that one dated tag; without it a push tags :<DATE> and also moves :latest
./build.sh wordpress --push --tag 2026.11.11

# Rebuild from scratch, uploading every layer fresh (prunes the builder's cache first)
./build.sh wordpress --push --prune

# Environment-specific builds
./build-e2e.sh wordpress     # <RIG_REGISTRY_HOST>/e2eorg: this machine's rig's Harbor (devenv/rig --env)
./build-dev.sh wordpress
./build-prod.sh wordpress
./build-uat.sh wordpress

# UAT and prod pushes are gated: build-uat.sh/build-prod.sh --push refuse an app until
# `bash tests/new-disk-start.test.sh <app>` has passed on its current source (see "Testing on new cluster disks").
# --skip-new-disk-check pushes anyway, for emergencies only.
# A push to dev's, UAT's or prod's registry, or any other but this machine's rig's, also needs --tag <YYYY.MM.DD>, a
# real date (a hyphen suffix such as 2026.11.11-2 is fine), that none of the app's images has there yet: build.sh
# refuses one without it (dev.cr0.io and dev.reg.clouve.com, demo.cr0.io and demo.reg.clouve.com, cr0.io and
# registry.clouve.com, and any Harbor a new environment brings), before building, however REGISTRY is set and
# whichever script calls it.
# It looks every image up first (docker buildx imagetools inspect) and refuses when one has the tag already, or when
# the lookup doesn't say exactly that the image isn't there. Images reach an environment only as new dated tags,
# through a listing's new version, never over a dated tag or as :latest (tests/build-push-tag.test.sh). Pushes to this
# machine's own rig's Harbor need neither (its RIG_REGISTRY_HOST from devenv/rig --env: r0.clv.zone on rig 0,
# r1.clv.zone on rig 1), so the E2E suite can re-push its fixture tag; PUSH_NEEDS_DATED_TAG=1 turns both
# rules on there. The other rig's Harbor follows both rules, and so does every registry on a machine that isn't a rig
# and any registry under clouve.com or cr0.io that a rig definition names.
# With no REGISTRY, build.sh --push and build-e2e.sh push to the machine's own rig, and push nothing on a machine that
# isn't a rig or has no devenv checkout beside magneto (build.sh says why: run devenv/rig --set <rig> on a rig's own
# machine, or set REGISTRY). A local build with no REGISTRY tags r0.clv.zone/e2eorg/<image> on every machine, the
# names the compose files run.
# A push to a project that isn't Clouve's own sets the label io.clouve.signal=0 on every image, e2eorg included (so
# build-e2e.sh, and build.sh --push with no REGISTRY). The app images' Dockerfiles say 1, which marks Clouve's own
# images, and thermo refuses to stage a listing with such an image unless its organization is a house organization
# (CLV_HOUSE_ORG_IDS); E2E Org isn't one. Pushes to Clouve's own projects (clouveinc, clouveinc4, clouveinc8 and
# clouveinc327, build.sh's HOUSE_PROJECTS) and to gcr.io, and local builds, keep the Dockerfile's label
# (tests/build-push-tag.test.sh).
# A local build pushed by hand with docker push still says 1, so push with these scripts.
# A rebuilt image with openssh-server goes to an environment only after that environment's AI Assistant image is
# magneto-agent 4.5.3 or later (it saves no sibling host keys) and its AI Assistants have restarted onto it. Where such
# an image runs, the AI Assistant image never goes back below 4.5.3 (README.md, "The clouve-ops SSH channel").
./build-uat.sh wordpress --push --tag 2026.11.11
```

### Switch Registry Users
Docker stores one credential per registry, and the Docker Desktop credential
helper silently ignores overwrites — `docker login` as a new user "succeeds"
but pushes keep using the old (project-scoped) robot. Always logout first:
```bash
./logout.sh                           # remove the stored credential for this machine's rig's Harbor image host, where a
                                      # plain --push goes (RIG_REGISTRY_HOST from devenv/rig --env; nothing on a machine
                                      # that isn't a rig)
./logout.sh r0.clv.zone               # ...for a named registry: rig 0's Harbor, another rig's, or any other
docker login <registry> -u 'robot$<project>+<name>' -p '<secret>'
```

### Push Failures on a Rig's Harbor
- **`unexpected status from HEAD request ... 401 Unauthorized`**: the robot belongs to
  another Harbor project, or to the other rig's Harbor. Robots are project-scoped and
  belong to one Harbor, and `build-e2e.sh` and a plain `build.sh --push` push to `e2eorg`
  on this machine's rig, so log in to that rig's Harbor with its own `robot$e2eorg+...`:
  - rig 0 (clouve-jobs): `r0.clv.zone`, a robot issued on rig 0, rig0.clouve.dev, to ca@clouve.com;
  - rig 1 (clouve-dev): `r1.clv.zone`, a robot issued on rig 1, rig1.clouve.dev, the same way.
    Rig 0's robot gets the same 401 there.
- **`unknown: blob sha256:... not found`**, with only never-pushed images succeeding:
  Harbor's database was recreated but its storage kept older repositories (a rebuilt
  kind cluster that reused the shared e2e bucket). BuildKit remembers which repositories
  already hold each layer and asks Harbor to mount it from there instead of uploading;
  the new database has never seen the layer, so Harbor rejects the mount. Fix: add
  `--prune` (full rebuild, then every layer is uploaded). strato's `setup-harbor` now
  gives each new kind cluster its own storage folder, so this shouldn't recur there.

### Start / Stop Applications
```bash
# Start an app
./start.sh wordpress
./start.sh apps/wordpress

# Start fresh (remove volumes)
./start.sh wordpress --cleanup

# New volumes start like new cluster disks: root's top folder, lost+found, none of the image's files (see
# "Volumes on a cluster" below). --docker-volumes gives Docker's copy of the image instead, for debugging only.
./start.sh wordpress --docker-volumes

# Stop an app
./stop.sh wordpress

# Stop and remove persistent data
./stop.sh wordpress --cleanup

# Agent-enabled apps: give the local AI Assistant model access from your shell.
# Local runs only; Clouve deployments use a managed key and never read these.
export MAGNETO_AGENT_LLM_BASE_URL=https://llm.example.com MAGNETO_AGENT_LLM_KEY=<litellm-key>
# ...or: export ANTHROPIC_API_KEY=<your-anthropic-key>
./start.sh wordpress

# start.sh, stop.sh, logs.sh, status.sh and test.sh run the docker compose plugin, or docker-compose where Docker has
# no plugin (lib/compose.sh), and stop with one message when the machine has neither. -h or --help, alone, prints
# start.sh's, stop.sh's and status.sh's help (test.sh's anywhere) with status 0, and an argument a script doesn't take
# is refused with status 2, with no docker call (D503-1301, D503-1306). Stubbed docker and docker-compose, no daemon
# needed
bash tests/compose-command.test.sh
# start.sh's address list leaves out a port the app exposes but doesn't publish, and test.sh finds the app's container
# on 127.0.0.1, on every interface or both; LimeSurvey's, SuiteCRM's and the Customer Kit's compose files publish on
# 127.0.0.1 only. Stubbed docker, curl and sleep, no daemon needed
bash tests/start-test-ports.test.sh
```

### Monitoring & Debugging
```bash
# View logs (follow mode)
./logs.sh wordpress -f

# View last N lines for a specific service
./logs.sh wordpress wordpress -n 50

# Check health and resource usage
./status.sh wordpress
```

### Testing URL Change Detection
```bash
# Test dynamic URL substitution without modifying files
./test.sh apps/wordpress
./test.sh apps/wordpress custom.domain.com custom2.domain.com 8090
./test.sh apps/limesurvey
./test.sh apps/suitecrm
# -h or --help anywhere prints the usage. Another option, more than four arguments, a domain that isn't a host name or
# a port that isn't a number from 1 to 65535 is refused with status 2 before Compose runs (D503-1301;
# tests/compose-command.test.sh)
# A change counts only when the app's image logs its own line for one, matched whole with the colours taken out
# (test.sh's url_change_line: Moodle's, Gibbon's and Odoo's "  ✓ URL has changed!", never their "Checking if
# MOODLE_URL has changed..." that every start prints; D503-207). The readiness wait polls the port 80/tcp is published
# on, else the one the compose file publishes on TEST_PORT, never the first one listed (AI Studio's is SSH's; D503-208).
# An app whose docker-compose.yml takes no ${TEST_DOMAIN} (AI Studio, the bundles) has no URL to change: test.sh
# tests only that it starts and answers, and says so. A new app that takes ${TEST_DOMAIN} needs its line in
# url_change_line first. The first start installs the app and may take FIRST_START_WAIT (600 s, more than the longest
# start a manifest allows, Moodle's 510 s); when it never answers, the test fails there, so no install is stopped part
# way for a URL change. A start or a stop that Compose can't make ends the test there too, with Compose's own message
# (D504-81). Those helpers on canned docker logs, docker port output and compose files, and the steps with stand-ins,
# with a stand-in docker. No Docker needed; python3 with PyYAML reads the manifests' longest start
bash tests/test-sh-checks.test.sh
```

### Testing build.sh
```bash
# --prune flag, and -h or --help alone printing the usage while an unknown argument exits 2 (D503-1306): stubbed
# docker, builds and pushes nothing, no daemon needed
bash tests/build-prune.test.sh
# Every build pulls its base image (--pull), a --tag push names that one tag and no :latest, and a push refuses an
# app whose Dockerfiles name a base with no tag or with :latest. Stubbed docker
bash tests/build-pull.test.sh
# A push to dev's, UAT's or prod's registry without a dated --tag is refused (one line, no docker call), through the
# wrappers or build.sh with REGISTRY set by hand, in every target mode, and so is a date that doesn't exist; a tag
# one of the app's images already has, or a lookup that fails, is refused before anything is built (with --all,
# before any target is); no refusal echoes the tag typed; the four wrappers pass their arguments on unchanged; local
# builds work as before; build.sh --push and build-e2e.sh push to the machine's own rig, and only that rig's Harbor is
# exempt from both rules (a stubbed devenv/rig, as rig 0's machine, rig 1's and one that isn't a rig). Stubbed docker
bash tests/build-push-tag.test.sh
# An image/ folder with a file or folder that others can't read is refused before any docker call, with up to three of
# them named and the one command that puts it right (D504-88). Stubbed docker
bash tests/build-closed-files.test.sh
# logout.sh with no registry named clears this machine's rig's image host, and nothing on a machine that isn't a rig;
# a named registry is cleared on any machine. -h or --help, alone, prints its help; more than one argument, or one
# that isn't a registry's host, is refused with status 2 before devenv or docker is asked (D503-1304). Stubbed docker
# and devenv/rig
bash tests/logout.test.sh
# Every FROM and COPY --from names a tag other than :latest, so --pull never moves a base to a new major version.
# The scan checks itself on a probe first. No Docker needed
bash tests/dockerfile-base-tags.test.sh
# No RUN line in a Dockerfile under apps/ or bundles/ pipes into a grep that stops early (grep -c ... > /dev/null
# instead): odoo:19.0's SHELL runs bash with pipefail, and a base can turn it on (F-21, D503-732; "Pipes into a grep
# that stops early" below). SuiteCRM's Dockerfile is left out until KIT's bundles change its two lines. No Docker needed
bash tests/dockerfile-early-grep.test.sh
```

### Checking manifests
```bash
# Every apps/*/ and bundles/*/ marketplace manifest against the publish wizard's limits (every container's admin path
# and version), the container name rule, the host alias rules (README.md, "Host aliases") and the database password
# rotation's rules (README.md, "Database password rotation"). Needs python3 with PyYAML
./check-manifests.sh
# The checks themselves, on manifests written for each case (good ones and one per rule), and its arguments: it takes
# none; -h or --help, alone, prints its header, and any other argument checks nothing, status 2 (D503-1306)
bash tests/check-manifests.test.sh
# The AI Assistant's listing copy: each agent-enabled container's title is the app's own name. A sentence that offers
# more usage, names an allowance, says what the price includes or says no API key is needed says it of a paid plan,
# and a description that mentions any of these also says that a free trial or free services use the customer's own
# Claude subscription. No description uses Clouve's internal words (Magneto Agent, AI agent, DevOps agent, AI
# operator, tenant, MUC). Needs python3 with PyYAML
bash tests/listing-ai-copy.test.sh
# The same rules on one text, such as a listing's own description from the publish wizard (the SEO page's About
# text, which no manifest holds). It prints which rules pass, never the text. Save the text in a file first, so that
# quotes and $ in it reach the test unchanged
bash tests/listing-ai-copy.test.sh --text "$(cat description.txt)"
# The rules themselves, on texts written to break each one and on texts that keep them all
bash tests/listing-ai-copy-rules.test.sh
# What the Gibbon listing and the Education Kit's Gibbon text say the AI Assistant does when someone is added: it checks
# the details and points to Gibbon's own form (it doesn't add people itself), and in the kit it then runs Moodle's sync
# when the admin says so. Needs python3 with PyYAML
bash tests/gibbon-listing-text.test.sh
# Moodle and its database have prod's memory in apps/moodle and the Education Kit: memoryBase 2 (2 GiB at X-Small, 4, 8
# and 16 above), the value prod's listings were published with. Needs python3 with PyYAML
bash tests/moodle-memory.test.sh
# Two staff texts that 5.0.3 made wrong (D503-1356, D503-1359): bundles/crm-kit/README.md gives the SuiteCRM plugin's
# own rule for its table of mappings (a question save updates it; a table held for 10 s waits for the next save or
# Check Status), and apps/nextcloud/README.md's SSH channel section says that only the database container unsets
# CLOUVE_OPS_PASSWORD after starting the SSH kit (mariadb/entrypoint.sh still does), the nextcloud one in step 2.
# No Docker
bash tests/readme-text.test.sh
```

### Testing on new cluster disks
```bash
# Every app and bundle must start the way a cluster starts a new install: each volume a new disk, each container
# judged by its own x-clouve-healthcheck probe within Kubernetes' deadline, then a 90 s settle period. Builds the app
# first (host platform) and records a pass for that exact source on this machine, which build-uat.sh and build-prod.sh
# require before they push (a run with a shorter --settle doesn't count). Run it after every change to an app's image,
# entrypoint or compose files, on the machine that will push. Needs Docker, python3 with PyYAML
bash tests/new-disk-start.test.sh <app-or-bundle>      # or --all
# After a fix to an app that already has installs: the previous build installs, the fix restarts on the same volumes,
# and each volume's top folder must keep its owner and mode. This run records no pass, so a push needs the plain run
# above as well
bash tests/new-disk-start.test.sh <app> --upgrade-from <previous dated tag>
# Starting from what an environment's tenants run: pull each container's image the listing pins, by digest (a listing
# that pins :latest: read the digest :latest has now, before any push), tag every one of them with one name of its own
# (r0.clv.zone/e2eorg/<repo>:envpin), then run --no-build --upgrade-from envpin and check the log names that tag for
# every service. The runner refuses --upgrade-from latest and a tag only some of the target's images have
# (tests/new-disk-upgrade-tags.test.sh)
docker pull <registry>/<org>/<repo>@sha256:<digest> && docker tag <registry>/<org>/<repo>@sha256:<digest> r0.clv.zone/e2eorg/<repo>:envpin
bash tests/new-disk-start.test.sh --no-build --upgrade-from envpin <app>
# A pass counts only for a git work tree (its source hash comes from git ls-files), so a UAT or prod build runs from a
# work tree at the release's commit, never from a git archive copy, and never with --skip-new-disk-check:
git -C <magneto checkout> worktree add --detach <folder> <tag or commit> && cd <folder>   # then the two runs above
# The volume helper, start.sh, the runner and the push gate themselves, on fake apps (about 10 minutes)
bash tests/new-disk-volumes.test.sh
# Its bash 3.2 checks run in mirror.gcr.io/library/bash:3.2, pulled when it's missing. When it can't be pulled, the test
# says why and fails those checks as "not checked" instead of passing them. Two runs on one machine take turns, on a
# lock in the machine-local locks folder (lib/new-disk-passes.sh, nd_lock_dir: $CLOUVE_LOCAL/locks, else
# devenv/.local/locks beside this clone, else $XDG_RUNTIME_DIR or /tmp), and a run that can't take turns says so. Those
# three behaviours through a stand-in docker for that one image; the rest runs on the real daemon. Needs Docker and the
# image (pulled when missing). About 7 minutes
bash tests/new-disk-volumes-bash32.test.sh
# --upgrade-from's image lookup on a fake docker: no latest, no target with the tag on only some images
bash tests/new-disk-upgrade-tags.test.sh
# A stand-in that answers an image's health check during an install or upgrade (LimeSurvey, SuiteCRM) is not the app:
# the runner waits for the app itself. The runner's own code, with made-up answers. No Docker needed
bash tests/new-disk-standin.test.sh
# Where lib/new-disk-passes.sh keeps the pass records and the base of the tests' caches (nd_cache_base: $CLOUVE_LOCAL/
# cache, else devenv/.local/cache beside this clone, else the per-user cache; MAGNETO_NEW_DISK_PASS_DIR beats them), and
# the tests' machine-local locks (nd_lock_dir), on copies of the library. No Docker needed
bash tests/new-disk-passes-dir.test.sh
```

### Testing the Customer Kit
```bash
# bundles/crm-kit with the manifest's own settings, on new disks: the four probes, Clouve's SuiteCRM plugin for
# LimeSurvey, the demo survey, a response over HTTP that becomes a lead (and a support request a case) in a real
# SuiteCRM, the plugin's endpoints, the link's own SuiteCRM user and OAuth2 client (5.0.3: LimeSurvey holds nothing of
# SuiteCRM's admin or database, the records are the link user's, and no token of the link stays behind), the status
# check's sign-in (still ready with the main admin's password changed and the admin off; not ready with the client's
# secret changed, the link's user off or the client deleted, and a restart of SuiteCRM puts both back), the refusal of
# a mapping on an encrypted question, the demo survey's mappings in the plugin's table, and the clouve-ops channel on
# all four containers. It also compares the manifest with the one before LimeSurvey 7: only the versions, the
# descriptions, x-clouve-agent, the link's settings (5.0.3) and the databases' x-clouve-database-password (4.5.6) may
# differ. About three minutes with the four images built (--image NAME=REF)
bash tests/crm-kit.test.sh
# An old kit first (LimeSurvey 6.16.1 and SuiteCRM 8.9.1 from this repo's earlier Dockerfiles, MariaDB 11.8 and 12.1,
# a lead made through the plugin), then the new images on copies of its volumes: both apps upgrade in one start,
# nothing the customer had is lost (the plugin's table of mappings gains no row), the link works, a response sent
# while SuiteCRM upgrades is logged as failed, and a plugin the old image marked as faulty is loaded again. About ten
# minutes
bash tests/crm-kit.test.sh --upgrade-from
# Not a test: Apache's KeepAliveTimeout on both apps, measured on a kit that `crm-kit.test.sh --keep new` left up,
# through Traefik v3.7.18 set up as the clusters' is (their image by digest; it drops a connection to the app after 4 s
# of quiet, D502-194), with a pool of connections of its own for each client. It first checks that Traefik's 4 s close
# is in force (Traefik's connection to the app still there 2 s after a request and gone 6 s after), then, at 5 s and
# at 2 s: that the value is in force, how long one more request waits with every worker holding an idle connection,
# and how many POSTs come back non-2xx when they arrive just as Apache or Traefik closes an idle connection. The two
# values take turns (N slices of M minutes each, default 5 of 1), so a change in the machine's load falls on both
# alike. It prints the numbers design-kit.md's section 8 reads, and exits 1 when a measurement didn't run
bash tests/kit-keepalive-measure.sh --prefix <kit prefix> [--slices N] [--minutes M] [--streams S] [--no-race] [limesurvey|suitecrm]...
```

### Testing the AI Assistant personas
```bash
# Renders every apps/<app>/image/context/<app>/CONTEXT.md.tpl with envsubst, as the Magneto Agent does, using
# Kubernetes-style hosts (tkt-7-<app>): each persona must give the SSH command for ${<APP>_HOST}, never write a
# password into the text (clouve-ops, database or Odoo master: name the variable and fetch it with
# ${NAME:-$(clv-secret NAME)}, which works on an agent with clv-secret and on one without, never
# ${THE_VARIABLE} or printenv), leave no {user.*}/{org.*} placeholder, and AI Studio's must say the user's work
# is on the workspace. Needs envsubst.
bash tests/persona-hosts.test.sh
# The gibbon, moodle and wordpress personas' commands run as written: every ssh command passes
# StrictHostKeyChecking=accept-new and UserKnownHostsFile=/dev/null (checked with ssh -G, which connects to nothing),
# SSHPASS is set on each command, no tail of Apache's error log, no password rotation through the environment
# (gibbon and moodle name the Rotate database password action where it is shown, and Clouve support otherwise), and
# wordpress runs wp through the skill's wp.sh. ai-studio's sshpass commands and the SSH options of nextcloud's,
# limesurvey's and suitecrm's too. Needs ssh and python3
bash tests/persona-ssh-commands.test.sh
# When an app's image stops at its install gate (D503-350; every app with one, D503-1346), its persona's operating rules name the
# needs-attention note and the sudo cat that reads it, say the site is stopped, not starting, and to tell the owner the
# note's reason, say never to remove the note or the installed record or empty a volume, and name the stand-in's
# X-Clouve-Standin header, both its titles and the skill's verify-health.sh. The rules stay numbered, and envsubst
# leaves the rule as written. Needs envsubst
bash tests/persona-stop-note.test.sh          # a new install-gate.sh needs a row here and in magneto-skills' tests/standin-table.test.sh
bash tests/suitecrm-standin-page.test.sh      # SuiteCRM's stopped page names the AI Assistant only where there is one (D503-1360)
```

### Testing the Gibbon image
```bash
# school-year.sh: the Current school year comes from the install date, not the seed data (no MySQL or Docker needed)
bash tests/gibbon-school-year.test.sh
# The start never reads or writes through a link that www-data put on the site's volume (installer/root-paths.sh, the
# same file as ownCloud's): clouve/ and clouve/installed/ are real folders again (a link is removed, not followed), the
# install markers count only as regular files and are written into a new file made with O_EXCL and renamed into place,
# update-config.sh edits config.php only as a regular file (a link, a folder or a pipe there is left with a warning;
# config.php keeps its owner, group and mode), upgrade.sh copies the package one folder at a time from inside it
# (copy_tree: a link where the package has a file or a folder is replaced, never written through), the uploads cache
# is emptied from inside it (a linked uploads/ is left alone), refresh-vendor.sh works from inside each folder, a
# start removes the .<name>.<16 hex> files a cut-off write left, and the Education Kit's SQL goes into a file made by
# mktemp, never a fixed name in /tmp. auto.php, each chmod as www-data and cron's PHP run
# as www-data without CLOUVE_OPS_PASSWORD, and after each www-data step reap_www_data (installer/www-data.sh, whose
# functions are the Moodle image's word for word) ends every process of www-data's, or stops the start when it can't
# make sure (each call `reap_www_data STEP || exit 1`, a statement of its own). Unit and static cases need no
# Docker (shims, and a flipper that exchanges a folder with an outside link, which needs python3); refresh-vendor.sh
# and reap_www_data in php:8.3-apache; then a real site where www-data plants links at the marker, both folders,
# config.php (to the process's environment), uploads/cache, uploads, index.php and lib/, leftovers of a cut-off write, a
# stand-in installer leaves a process that swaps clouve/installed for an outside link, and PHP goes in config.php
# before a reinstall: nothing outside the volume changes, no password reaches the log or a file www-data can read,
# the left process is gone, and that PHP never runs as root (./build.sh gibbon first, or --image NAME=REF;
# --no-docker runs only the first part). Needs Docker
bash tests/gibbon-root-paths.test.sh [--image <name>=<ref>]... [--no-docker]
# Gibbon's scheduled tasks (installer/gibbon-cron.sh, whose head has the rules; release 5.0.4). runner: first the image
# as it was built, whose files the site's user and clouve-ops can read (D504-88), then this checkout's
# script in it with a stand-in clock and stand-in tasks. Each task starts at its hour in the site's own zone,
# once a day or a week whatever restarts, never late to people; six wait for the school's yes, and on a copy all wait
# (GIBBON_CRON_NOW stands in for the time). site: a real Gibbon with tests/lib/gibbon-school.sql, its mail kept in
# files on a network with no way out: every task completes, what `waiting` counts is what the task then does, the
# behaviour letters never go out about old records, and gibbon-repairs.sh changes only Gibbon's own files. A task that
# is added to TASKS needs its row in the README and in the Gibbon skill's playbooks/scheduled-tasks.md. Needs Docker
bash tests/gibbon-tasks.test.sh [--image gibbon=<ref>] [--image gibbon-mysql=<ref>] [runner|site]...
bash tests/closed-folders.test.sh [--image <app>=<ref>]... [<app>]...   # folders and files www-data cannot open: each start step ends as 5.0.2 left them
# A container's log can lag what it printed: Docker copies each stream into the log on its own, so a read made the
# moment the app answers can miss the start's last lines (the Gibbon root-path test once missed its reap line under
# load). tests/lib/docker-log-wait.sh's docker_log_caught_up CONTAINER SINCE [SECONDS] writes a mark into the
# container's stdout and stderr and reads the log until both marks are there, the stdout mark on stdout (a mark that
# reaches stderr returns 1: nothing then shows stdout caught up). Where a signal writer runs (installer/clouve-signal.sh)
# the stdout mark goes through its FIFO, as root; elsewhere both go to PID 1's fd 1 and 2, as PID 1's own user. The
# tests that read a start's log once,
# right after it answers, use it, and fail when it returns 1 where a short log could pass a check. Each docker exec it
# makes is bounded by the wait's limit (timeout), so a hung container can't hold a test. docker_log_lines and
# docker_log_after, the line-count slices around a restart, give no count when the wait fails and no slice after no
# count, so an earlier start's lines never reach a check (D503-188's rule). whole_log CONTAINER, in the same file, is the
# read to use in a test's main shell: it reads a running or a stopped container's whole log into DOCKER_LOG, and is a
# FAIL when it can't; inside $( ) use docker_log_whole and its status. A check that
# a line is not in a log must read it so: a password check above all. This test fails on a docker logs in any test or
# library with no "# docker logs: <why>" above its statement (docker logs --tail, for a look after a failure, needs
# none; D503-146, D503-1371). lib/signal-stream.sh and lib/stdout-check.sh's stdout_streams, which look for lines that
# mustn't be on a stream, read it whole too: a log they can't read whole is a problem line, or "log-lag" (D503-1338).
# Taking the marks out keeps the text a mark was written after on the same line (docker_log_unmark, D503-1339). Its
# cases are on a fake docker whose stderr
# falls behind stdout, one whose exec never returns and one whose docker logs fails, one with a signal writer and one
# whose PID 1 has moved its stdout to stderr. No daemon needed
bash tests/docker-log-wait.test.sh
```

### The signal writer (stdout is for Clouve's signal lines)
```bash
# installer/clouve-signal.sh (D503-570; Odoo's copy is the master, the same bytes in all eight app images): an
# entrypoint's first command, signal_start, makes /run/clouve-signal (root's, 700) with a FIFO, starts one writer of
# root's, with an empty environment, that alone holds the container's stdout, and sends the entrypoint's own stdout,
# and so every process it starts, to stderr. signal_line writes a line to the writer (control characters removed, cut
# to 1000 bytes, never blocking: a writer that is gone gives "[clouve-signal] LOST <line>" on stderr) and waits, up to
# 2 s, until the writer has taken it, so a start that ends right after it doesn't take the line along; the writer
# passes only lines with a lower-case tag, `[name] `, and drops any other with a note on stderr. The start runs these
# functions before it unsets the container's passwords, so every program they start (dd, rm, mkdir, mkfifo, setsid,
# env, find, sleep, timeout) gets PATH alone as its environment: _signal_bare runs it from a subshell as
# `exec -c env PATH="$PATH" PROGRAM` (D503-771, D503-887): exec -c starts env with an empty environment. Never env -i,
# which itself starts with the whole one, and never an unset of each exported name, which misses an entry whose name
# isn't a shell name. Whether a writer runs
# is the FIFO's answer (a reader there), never a pid file, so a docker restart starts exactly one. With no writer (no
# /run/clouve-signal: an entrypoint that hasn't called signal_start), signal_line prints to its own stdout; when the
# folder is there but can't be reached (a process of www-data's), the line is LOST, never plain output (D503-673). An
# image that ships the file carries LABEL io.clouve.signal=1 in its last stage (D503-666). tests/lib/stdout-check.sh's
# stdout_check CONTAINER says whether only the writer holds stdout (tini as PID 1 allowed), and its stdout_streams
# CONTAINER ERE counts the pattern on each stream and stdout's other lines, which the image tests pin. The Moodle,
# Gibbon, ownCloud and Odoo entrypoints call signal_start first, before anything that can fork (round 12). Cases in
# the bases the images build on (php:8.3-apache, Odoo's and ownCloud's, run as root with no network): the streams,
# www-data's attempts (EACCES; its signal_line says LOST), a second start after an exec, gate steps' lines from
# processes the start didn't run, the tag rule, a killed writer, two docker restarts, a leak stdout-check names, the
# writer's empty environment, 20 starts that write a line and end at once (none lost), and signal_start's wait for its
# writer, by what it does (a stand-in signal_writer_pids that counts its calls: found at the 6th, it returns then; never
# found, 100 calls and about 2 s), and the programs the file starts (stand-ins first on PATH count the password names
# each was started with: none for the file's, both for a control the start runs itself; D503-771); then the file in
# each of the eight app images, the programs case included (default
# r0.clv.zone/e2eorg/<app>:latest). About 4 minutes.
# Needs Docker
bash tests/clouve-signal.test.sh [--base <ref>]... [--image <app>=<ref>]... [bases|apps]...
```

### Testing the Moodle image
```bash
# upgrade.sh keeps the plugins that admins added through Moodle's UI when a newer Moodle replaces the code tree. It
# holds back, in clouve/upgrade-stash/, the ones the new Moodle ships itself or whose version.php says they won't work
# with it (incompatible, a supported range that covered the old branch but not the new, a missing dependency). When
# Moodle's upgrade fails twice, it holds back the added plugin Moodle failed on, or all of them when Moodle names none.
# A site with an added plugin newer than the new Moodle's own copy isn't touched (status 3; the entrypoint keeps the old
# code running). A start that is cut off runs the upgrade again, after clearing the upgrade lock that Moodle leaves
# when its upgrade is cut off. The old Moodle's Classic theme is never copied back, and after the upgrade a config.php
# line that only forces Classic becomes a comment (php -l checked). The last run uses the real metadata of the previous
# pinned Moodle and the Dockerfile's, downloaded once (about 190 MB, checksums checked) into
# magneto/moodle-tarballs under devenv/.local/cache (on Clouve's machine, else your per-user cache folder). Needs Docker: it runs in php:8.3-apache, the image's base
bash tests/moodle-upgrade-plugins.test.sh
# The same, with real plugins as the added ones: a folder of plugin ZIPs as Install plugins takes them
MOODLE_PLUGIN_ZIPS=<folder> bash tests/moodle-upgrade-plugins.test.sh
# A real site through a real upgrade: the image at --from installs a site with made-up data, the added plugins (ZIPs
# or stand-ins) and the Classic theme everywhere, then the image at --to (default latest) starts on the same volumes.
# Checks that the upgrade runs once in maintenance mode, the plugins and data are there, everything is on Boost, GET /
# answers 200, cron runs and a restart doesn't upgrade again. --cut-off kills the container during Moodle's database
# upgrade and starts it again; --newer-core-plugin checks that a site with an added plugin newer than the new Moodle's
# own copy stays on its old code and says why. About 5 minutes. Needs Docker and python3. Two images with the same
# Moodle have no upgrade to test: it says so and exits 2. A release that keeps Moodle's version (5.0.3's does) is
# checked with tests/new-disk-start.test.sh moodle --upgrade-from <previous dated tag> instead
bash tests/moodle-site-upgrade.test.sh --from <previous dated tag> [--plugin-zips <folder>] [--cut-off]
bash tests/moodle-site-upgrade.test.sh --from <previous dated tag> --newer-core-plugin
# The Education Kit's Moodle keeps its copy of Gibbon's database password (auth_db and enrol_database) in step with the
# deployment's at every start, so a database password rotation reaches it: gibbon-integration-password.sh with a
# stand-in Moodle, in php:8.3-cli with no network. Needs Docker
bash tests/moodle-gibbon-password.test.sh
# The Moodle and Moodle MySQL images ship no SSH host keys, and each container makes its own (./build.sh moodle first).
# Needs Docker
bash tests/moodle-ssh-host-keys.test.sh [--tag <tag>]
# The entrypoint runs as root and reads the version stamp (clouve/installed/version) from the volume, which www-data can
# change. installer/stamp.sh takes it only from a regular file of 1 to 18 digits (so -gt can't wrap). Each read, write
# and removal runs inside its folder after cd -P and a /bin/pwd -P check (getcwd; bash's builtin pwd -P reads the path
# again, which an atomic exchange can pass), by plain names, so a folder swapped for a link mid-call moves the folder,
# not the work. It writes the stamp, the release's timestamp and the Gibbon integration's
# marker into a new file it creates itself (a random name, dd conv=excl, so a link put there fails the write) and
# renames that into place, so nothing outside the volume is written, removed or has its mode changed through a link (a
# regular file swapped in before the rename becomes the stamp, which www-data could write anyway), and it removes a
# link at clouve/ or clouve/installed/ without following it. Unit and static cases need no Docker (shims put links
# where the work is about to go, and a flipper exchanges a folder with an outside link hundreds of times, which needs
# python3: without it those cases are skipped with a message); then a real site where www-data plants
# a command in the stamp, a link to the process's environment, and links at both folders: no command runs, no password reaches
# the log, nothing outside the volume changes, no upgrade runs and GET / answers 200; and an older stamp of digits
# still upgrades the site (./build.sh moodle first, or --image NAME=REF; --no-docker runs only the first part). Needs
# Docker
bash tests/moodle-version-stamp.test.sh [--image <name>=<ref>]... [--no-docker]
# Root never runs the site's code: moodle-cron.sh runs cron.php as www-data (runuser), and so do install.sh
# (install.php), the Education Kit's cache purge and every Moodle CLI run of upgrade.sh, all without
# CLOUVE_OPS_PASSWORD. After each such step, installer/www-data.sh's reap_www_data ends every process of www-data's: a
# kill -1 from a process www-data can't signal (perl as root, under env -i, sets its real uid to an unused 65533 and its
# effective uid to www-data's, its saved uid staying root's), then a /proc check by uid, never by name, that counts a
# process whose main thread has ended while another thread runs, with one [clouve-www-data] line with the count. A
# reap that can't make sure none is left ends the start: every call is `reap_www_data STEP || exit 1`, a statement of
# its own, never in $( ), a pipeline or an if. So nothing the site's code left behind can swap a folder for a link
# while root works there. A link that code made before its step ended is checked for after the reap: the entrypoint
# checks clouve/ and clouve/installed/ again after the install, the Education Kit's purge and the upgrade, and
# upgrade.sh uses a plugin folder from added-plugins.php's plan (which the site's code decides) only when it and every
# folder on the way to it are real folders, in the old code, the new code and the stash (a refusal is a
# [clouve-upgrade] warning), and empties moodledata's caches from inside each folder (in_folder). Where
# root reads or changes a file on the volume, it doesn't follow a link at that file or wait on a pipe there: config.php,
# the stamp and markers, vendor/'s records, and version.php and an added theme's config.php (dd with nofollow and
# nonblock; only digits or a yes or a no come out). An installed site whose clouve/installed/ is gone isn't installed
# again (install.php loads config.php).
# config.php is read and changed only as a regular file, through update-config.sh --read and --edit: perl opens it with
# O_NOFOLLOW and checks the open file, and a change is a new file made with O_EXCL, given config.php's owner, group and
# mode and renamed over it; a link, a folder or a pipe there is left as it is, with one warning, and the start goes on.
# Static cases, then update-config.sh on this machine (needs perl) with config.php a link to the process's environment or to a
# secret, a folder or a pipe, and shims that put links where the next read, write or rename goes; refresh-vendor.sh as
# root in php:8.3-apache with clouve/installed/ or vendor.clouve-new swapped for an outside link mid-run;
# reap_www_data there on detached, double-forked and forking processes of www-data's and one whose main thread has
# ended while another runs (nobody's and a root process named www-data left alone), a hammer of www-data's that sends
# SIGKILL to all it may next to a chain of forks (three times: the chain stops, the reap says so, the hammer ends
# nothing of the reap's), a reap that must end the start (uid 65533 in use, a process that stays) and one whose listed
# pid is gone already (under set -e it goes on), static checks that every reap call is `|| exit 1` on its own, 20
# reaps, install.sh with a
# stand-in install.php and moodle-cron.sh with a stand-in cron.php, all while pollers of www-data's read every other
# process's environment for CLOUVE_OPS_PASSWORD (gcc builds the two small C programs); the image's upgrade.sh
# as root with a plan that names a file read through a link, a plugin folder that is a link, a plugin that is a file and
# a held-back plugin reached through a link, moodledata/cache a link to root's folder, a link left at clouve/ by
# added-plugins.php's own run, a link inside a kept plugin on the way to another's place, and links Moodle's upgrade
# leaves before a plugin is held back or saved and at upgrade-previous.done and upgrade-stash (nothing outside the
# volumes changes, each refusal is a [clouve-upgrade] warning, the upgrade finishes); then a real site (cron
# every minute) where a probe in config.php and in an added plugin's version.php records who runs them: cron never as
# root, no PHP sees CLOUVE_OPS_PASSWORD during an upgrade, a config.php linked to the process's environment leaks nothing and
# is left a link, a removed clouve/installed/ runs no PHP as root, and in an upgrade where each step's PHP leaves a
# detached process that swaps clouve/ for an outside link as soon as root makes clouve/upgrade-previous.partial (and
# reads the others' environments), no swap happens, none of them sees CLOUVE_OPS_PASSWORD, and every such process is
# gone. About 8 minutes (./build.sh moodle first, or --image NAME=REF; --no-docker runs only the static and config.php
# cases). Needs Docker
bash tests/moodle-root-paths.test.sh [--image <name>=<ref>]... [--no-docker]
# The install gate (D503-212): whether a start installs Moodle, from root's record in /var/www/html/.clouve-state
# (installer/install-gate.sh, shared with Gibbon, ownCloud and Odoo; Moodle's own test: config.php and rolesactive 1).
# installing is written after the MOODLE_PASSWORD check and before the install's first write, installed after its
# last. A cut first install is removed (the mdl_ tables once the database is quiet, /var/www/html but the record and
# lost+found, moodledata) and runs again; any other site that isn't installed stops with its STOPPED line and note and
# waits with sshd and no Apache, while the stand-in's stopped page answers on port 80. Its line names what is gone,
# and ends with support's repair (installer/repair.sh puts config.php or the rolesactive mark back) or, when only a
# backup has the site, the dated restore. Cases: unit (this checkout's installer files as root in the image: the
# ownership pass, upgrade.sh's code_entries, the own test, what a stop names, the database check and the redo on a
# stand-in database), no-password (a stop like the gate's others: the line, the note, the stand-in's stopped page, the
# clouve-ops sshd; the note is the only write, D503-665), install-xml and plugins (a real first start killed there, with
# the set-up page answering until then, a start with no password, then two more starts), finished (starts that
# www-data prepared: a removed clouve/, a forged record, config.php removed: no start installs or removes anything;
# the README's repair, run as written, puts config.php back byte for byte and the mark rolesactive back, and the next
# start serves; a settings table gone gets the restore line, and repair.sh refuses), runbook (a site the 5.0.2 image
# started and that was killed: this image stops on it, repair.sh points to the README's steps, and those commands, run
# as written, install it again), window (D503-277: a 5.0.2 install held between rolesactive and the default settings,
# then this image: the next start applies the settings once). In every case each STOPPED line, the no-password starts'
# included, is on the container's stdout and not its stderr, stdout holds nothing but signal lines, and only the
# signal writer holds it (tests/lib/stdout-check.sh's stdout_streams, D503-570). About 40 minutes (./build.sh moodle
# first, or --image NAME=REF; moodle-old, the 5.0.2 image, defaults to the tag 2026.12.09). Needs Docker
bash tests/moodle-cut-install.test.sh [--image <name>=<ref>]... [unit|no-password|install-xml|plugins|finished|runbook|window]...
# A new Moodle has the time zone typed at the launch (MOODLE_TIMEZONE), old names made today's, and UTC with a line in
# the log for any other text; an Upgrade, a clone and a resume keep the zone the admin chose (installer/time-zone.php,
# install.sh; release 5.0.4, D504-55). listing needs python3 with PyYAML, image looks at the image as it was built (the
# files that www-data and clouve-ops read, D504-88), names and step take this checkout's files in the image, sites five real sites side by side (./build.sh moodle first, or --image NAME=REF; moodle-old as above). About
# 5 minutes. Needs Docker
bash tests/moodle-time-zone.test.sh [--image <name>=<ref>]... [listing|image|names|step|sites]...
```

### Testing the install gate (all eight app images)
```bash
# installer/install-gate.sh is the same file, byte for byte, in the eight images, and each entrypoint (SuiteCRM's and
# LimeSurvey's through lib.sh) and Dockerfile takes it; six entrypoints take gate_decide's status in one case: 0 goes on, 3 waits with gate_wait, any other ends
# the start (D503-939). Then the library as root in php:8.3-apache with no network: the record's folder counts only as
# root's with mode 700 (anything else at the name is moved aside, never read or followed), gate_set and gate_has never
# go through a link, what counts as a new volume, every row of design-kit 14.2's table with stand-ins for the image's
# own test and database check (only an installed site's start writes, and only its record; a forged folder moved aside
# counts as content; a renamed record gets a new one and one warning that names the old, odd names included),
# GATE_BEFORE_RECORD's check (D503-920: it runs only on a site with no record that is about to be recorded, after the
# record's folder is checked, and only its status 0 records; 3 is a stop the caller waits on, anything else ends the
# start; the container's environment can't set it), the password
# check (with none, a stop like the others: its line and the note, the note the only write; D503-665), the redo's three
# lines (WORDS 36), the STOPPED line with the repair or the restore ending and its note (six
# keys, since kept, last_good), and the wait (the stand-in's stopped page first, its command detached, TERM ends it).
# The STOPPED lines go out through signal_line: with a signal writer on stdout alone (stdout-check passes) and every
# other line on stderr, without one on the start's own stdout; the limit's kill spares the writer. installer/
# clouve-signal.sh is the same file in the eight images, and each Dockerfile takes it; a Dockerfile whose image ships
# it has LABEL io.clouve.signal=1 once, in its last stage, and no other has it (D503-666). About 40 seconds. Needs Docker
bash tests/install-gate-lib.test.sh [--image <ref>]
# WordPress's and Nextcloud's own side of the gate (D503-216, D503-217), on new cluster disks with no network: a first
# start killed at each step is done again from the start; a failed, hung or finished one; no password; a site 5.0.2 cut,
# with the README's redo; 5.0.2's site upgraded, and the way back. For WordPress also an admin with 5.0.2's random
# password (D503-895) and the logins the platform makes from names such as José_García (D503-1062, D503-1063). SuiteCRM and
# LimeSurvey (D503-1222) run cut, failed, finished, no-password, limit and upgrade too, and kit-stops: every other state
# a start must not install on, with one line that Clouve's site-stopped alert counts once. site-code is SuiteCRM's alone: a
# site with no record whose own code empties it in the start that upgrades it gets no new install. About 60 minutes for
# everything, or name an app and cases. Needs Docker
bash tests/install-gate.test.sh [--image <name>=<ref>]... [wordpress|nextcloud|suitecrm|limesurvey]... [static|cut|failed|finished|no-password|limit|runbook|d895|logins|upgrade|kit-stops|site-code]...
# The stand-in in the WordPress and Nextcloud images: tests/standin.test.sh's own checks, run on these two. About a
# minute. Needs Docker
bash tests/kit-standin.test.sh [--image <app>=<ref>]... [static|wordpress|nextcloud]...
# The stand-in (image/standin/, the same three files in the Moodle, Gibbon, ownCloud and Odoo images, copied to
# /clouve/standin with a static busybox): while a start waits after a stop, and while a first install or its redo
# runs, a static page answers on the app's port. GET or HEAD of / and the probe's path get 200 and the page (WORDS 34),
# anything else 503 with Retry-After, every answer X-Clouve-Standin: <app>; busybox nc listens as nobody with only the
# capability to bind a low port, each answer runs as nobody with no capability and no environment, nothing comes back
# from the request, a client that sends nothing is let go, standin_stop frees the port, a start and stop under set -e
# (as every entrypoint runs) don't end the start, and settings that aren't valid or a port something else holds only
# warn. static checks the copies, the Dockerfiles and the entrypoints (no Docker);
# each app's case runs its built image with no network (--image <app>=<ref>; default r0.clv.zone/e2eorg/<app>:latest).
# WordPress and Nextcloud take the same folder and Dockerfile block. About 2 minutes. Needs Docker
bash tests/standin.test.sh [--image <app>=<ref>]... [static|moodle|gibbon|owncloud|odoo]...
# Gibbon (D503-218): Gibbon's own test is config.php (a regular file that isn't empty) and a person in gibbonPerson; a
# cut first install loses its gibbon tables and everything on the volume but the record, then runs again; Apache
# denies /installer at every start, and the version marker comes after the install. Cases: unit (this checkout's
# installer files in the image: the own test, the redo on a stand-in database, upgrade.sh's ownership pass, the Apache
# deny), no-password (a stop like the gate's others, with the clouve-ops sshd, the note its only write; D503-665),
# copy, database and after-auto (a real first start killed while the code is copied, while auto.php makes the tables,
# and after auto.php; then a start with no password and two more starts), finished (starts that www-data prepared;
# config.php removed while Apache runs sends GET / to the installer, which answers 403; the stop's stand-in page;
# INSTALL-GATE.md's repair, run as written, puts config.php back with the site's settings and a new guid, and the next
# start serves; people gone get the restore line), runbook (installer/INSTALL-GATE.md's commands, run as written on a
# site the 5.0.2 image cut), window (D503-275: a 5.0.2 first install cut after auto.php made the admin and before it
# marked them as staff and wrote the install's settings, which that image's next start served so, as an Education Kit
# site: this image's start marks the admin as staff, writes the settings, sets the school years from today's date and
# makes the three Moodle views, and a second start changes nothing more), mid-settings (D503-892: a cut inside
# auto.php's settings loop, with no record: the start records it with the settings written), staff-removed (D503-892: a
# finished site whose school removed the admin's staff row and chose gibbon.sql's values: nothing of it changes), views
# (D503-921: the Education Kit's views come from any start while their marker is missing: a first install whose
# integration SQL fails, then the bundle's; a 5.0.2 site cut after auto.php), install-steps (D503-938: a first install
# whose school years or one of whose settings can't be written ends before the record, with its line, and the next start
# installs again, with them). unit also checks the finish's school years and the gate with the finish as its check, each
# database read failing in turn (D503-920), and gibbon.sql's years that can't be read or a comparison tool that exits 1
# or isn't there, each of which ends the start (D503-937). In every case each
# STOPPED line, the no-password starts' included, is on the container's stdout and not its stderr, stdout holds
# nothing but signal lines, and only the signal writer holds it (tests/lib/stdout-check.sh's stdout_streams,
# D503-570). About 20 minutes (./build.sh gibbon first, or --image NAME=REF; gibbon-old defaults to the tag
# 2026.12.09). Needs Docker
bash tests/gibbon-cut-install.test.sh [--image <name>=<ref>]... [unit|no-password|copy|database|after-auto|finished|window|mid-settings|staff-removed|runbook|views|install-steps]...
# ownCloud (D503-219): the wrapper decides before ownCloud's own start runs (upstream's test: 'installed' => true in
# config.php), and installer/post-install.sh, sourced by that start right after its install, writes installed;
# 25-chown.sh leaves the record root's. Cases: unit, no-password (a stop like the gate's others, the note its only
# write; D503-665), install (a real first start killed in occ maintenance:install once its first table is there, then
# a start with no password and two more starts), finished (the stop's stand-in page on 8080 with no AI Assistant line;
# the README's repair, run as written, puts 'installed' => true back and nothing else, and the next start serves;
# config.php gone gets the restore line), after-users (D503-276: a 5.0.2 first install killed once oc_users, the 11th
# of the 22 core tables, was there, which that image's next start finished with core tables missing: this image's
# start stops for support with a STOPPED line that names the missing tables and records nothing installed, repair.sh
# makes them, and the next start serves and records the site), core-tables (installer/core-tables.sql, which repair.sh
# makes the tables from, is what a first install on this image makes), runbook (the README's commands on a site the
# 5.0.2 image cut). In every case each STOPPED line, the no-password starts' included, is on the container's stdout
# and not its stderr, stdout holds nothing but signal lines, and only the signal writer holds it
# (tests/lib/stdout-check.sh's stdout_streams, D503-570). Apache's access log goes to stderr
# (OWNCLOUD_ACCESSLOG_LOCATION). About 15 minutes (./build.sh owncloud first, or --image NAME=REF; owncloud-old
# defaults to the tag 2026.12.09). Needs Docker
bash tests/owncloud-cut-install.test.sh [--image <name>=<ref>]... [unit|no-password|install|finished|after-users|core-tables|runbook]...
# Support's repair (installer/repair.sh in the Moodle, Gibbon and ownCloud images), with this checkout's installer
# files, as root with no network, with stand-ins for mysql and perl: the piece goes back (a new config.php that PHP
# reads back with the deployment's settings, a password with quotes, a backslash, $ and a backtick byte for byte, and
# for Gibbon a new guid in Gibbon's own form; Moodle's rolesactive mark; ownCloud's installed line, nothing else in
# config.php changed, or the core tables a 5.0.2 install left out, made from installer/core-tables.sql (D503-276)), a
# link put at config.php just before the write or while the database is asked is never written through, a folder, link
# or empty file at Gibbon's config.php is renamed aside unread, and every refusal (nothing to put back, the restore
# (for ownCloud also a recorded site with a core table gone), the steps for a first install cut before 5.0.3, the
# database down or its tables unreadable, a setting missing, not root) writes nothing; no password on a command line
# or in the output. On a site it would repair, -h or --help alone prints repair.sh's header with status 0, and any
# other argument is refused with status 2, with no call and nothing written (D503-1300). About a minute. Needs Docker
bash tests/repair.test.sh [--image <app>=<ref>]... [moodle|gibbon|owncloud]...
# The same argument rule for the other two support scripts run as root, each on a site it would act on: SuiteCRM's
# release-scheduler.sh on a held scheduler (the hold kept, no call to a stand-in php; D503-1299) and Nextcloud's
# repair.sh on a site whose version.php is gone (nothing copied; D503-1300). The bare call releases or repairs, as
# the control. Its usage case, without Docker, runs this test and tests/repair.test.sh with a case name they don't
# take: each prints its three Usage lines, nothing more, with status 2 (D503-1337). Under a minute. Needs Docker
bash tests/support-args.test.sh [--image <app>=<ref>]... [usage|suitecrm|nextcloud]...
# The set-up's limit (D503-381), in each image with an install step that is a stub that sleeps (limit 30 s): the set-up
# page answers while it sleeps; at the limit the start stops with one STOPPED line, the note and the stopped page, and
# the stub never wakes; docker stop ends it on the image's stop signal with status 0, and the next start redoes the
# install and stops at the limit again. Every STOPPED line is on stdout alone, and the limit's kill spares the signal
# writer (D503-570). ownCloud's and Odoo's real installs finish within a 60 s limit, and 30 s past it the app still
# answers itself: the start ended the limit's watchdog (D503-540). About 20 minutes (--image NAME=REF: the four apps
# and their databases). Needs Docker
bash tests/install-limit.test.sh [--image <name>=<ref>]... [moodle|gibbon|owncloud|odoo|owncloud-finished|odoo-finished]...
```

### Testing Gibbon's and Moodle's PHP libraries
```bash
# The images update libraries in vendor/ that have critical advisories (Gibbon: twig/twig, phpoffice/phpspreadsheet;
# Moodle: mtdowling/jmespath.php), and installer/refresh-vendor.sh puts them on sites that already run the same app
# version, before Apache starts, when the site's package list and every package file still match what a Clouve image
# put there (apps/gibbon/README.md and apps/moodle/README.md, "The PHP libraries on an installed site"). Its cases as
# root in php:8.3-apache with no network: the package-list id and file list (packages under vendor/composer/
# included), the swap, a vendor/ whose list or files someone changed left alone, other versions skipped, cut-off
# starts finished, links, hard links and pipes never followed, a full disk, a leftover that can't be removed. Every
# write, rename and removal runs from inside its folder after a /bin/pwd -P check, and the image's vendor/ is copied
# into a folder the script has just made (tests/gibbon-root-paths.test.sh and tests/moodle-root-paths.test.sh swap
# folders for links mid-run). Needs Docker
bash tests/vendor-refresh.test.sh
# The built images: the fixed versions and no other package changed, upstream's id and file list recorded, then a
# site the old images installed starts on the new ones (vendor/ refreshed once); Gibbon signs in, serves its Twig
# pages, exports a report as XLSX and never serves clouve/; Moodle signs in and serves its dashboard and runs
# JmesPath\search(). --image NAME=REF (gibbon, moodle, their -mysql images, and the same with -old); old images are
# built from --old-ref otherwise. Needs Docker
bash tests/php-vendor.test.sh [--image <name>=<ref>]... [--old-ref <commit>] [gibbon|moodle]
```

### Testing the ownCloud image
```bash
# owncloud/server at the listing's appVersion and mariadb 12.3; a new install with no network reaches status.php,
# passes the manifest's health check and ownCloud's own integrity check (with a control that the check runs); a restart
# that finds Apache's pid file naming a live PID serves again, and the entrypoint's pid file line, run beside an Apache
# that serves, keeps its pid file (D503-154); and a site ownCloud 10.16.0 installed on MariaDB 11.4 moves to the current
# images with its files. Needs Docker
bash tests/owncloud-image.test.sh [--image <name>=<ref>]...
# Root never follows www-data's links on the data volume. The wrapper reads its domain marker
# (/mnt/data/.owncloud_domain) only as a regular file, with O_NOFOLLOW and O_NONBLOCK, logs the old domain only when it
# is a host name, writes the marker into a new file that replaces a link without following it (installer/root-paths.sh,
# the same file as Gibbon's), and runs no occ: it runs before ownCloud's own start links the config folder, so occ
# there finds no installed ownCloud, and that start writes the domain into overwrite.config.php (D503-200). The image
# has no www-data.sh, and a changed domain's start logs no failed occ call and no success line. Three of ownCloud's own
# start steps are Clouve's copies, each behind a checksum of upstream's script (the build stops when a new base image
# changes one; upstream's stay at /clouve/app/upstream/):
# 25-chown.sh (find -P ... -execdir chown -h, so a link never gives its target to www-data), and 20-config.sh and
# 45-php.sh (overwrite.config.php and objectstore.config.php go through safe_put, from inside the checked config
# folder; a linked config folder stops the start with a line that names it). Static cases, the helpers and the copied
# steps in the image (each gives real files the owner, group, mode and content upstream's gives them), then a real
# install where www-data plants a link to a root-only file at the marker, text that isn't a host name, an older domain
# (the domain change still runs), links to root's files in /etc at two depths, links, dangling links, pipes and
# cut-off leftovers at the two config files, a pipe and a link to a folder at the marker, and the config folder as a
# link. The same site, made again with the listing's OWNCLOUD_PROTOCOL, makes https links outside a web request, keeps
# them after a changed domain, and still follows the scheme of a visitor's request (D504-8).
# --no-docker runs only the static cases. Needs Docker
bash tests/owncloud-domain-marker.test.sh [--image <name>=<ref>]... [--no-docker]
# The gate before an ownCloud listing version goes to an environment. First list every ownCloud and owncloud-mariadb
# image that environment's ownCloud deployments run, paused ones included (read-only: kubectl get on each cluster
# context, and a registry lookup per image; it prints references and digests only). It exits 1 when a context can't
# be read (and prints no list) or a line says unreadable: fix that and run it again. Then pull each image by digest
bash tests/owncloud-images.sh <kube context>...
# Then run the gate on all of them, each as <ref>@<digest> (or the reference as printed when it already has
# @sha256:), never the tag alone: pulling by digest doesn't move a local tag. Publish only when it prints both
# "ownCloud pin <version>: ok" and "MariaDB pin <series>: ok" (exit 0): neither app runs older code on newer data
bash tests/owncloud-pin-check.sh --owncloud <ref>@<digest>... --mariadb <ref>@<digest>...
# The two tools' own cases, with a stub kubectl and docker (owncloud-images.sh: -h or --help, alone, prints its
# usage, and a context that is empty or starts with - exits 2 before kubectl runs; D503-1306). No cluster or Docker
# needed
bash tests/owncloud-images.test.sh
bash tests/owncloud-pin-check.test.sh
```

### Testing the WordPress image
```bash
# A real install with no network: WORDPRESS_DEBUG='false' (or off, no, in any case) leaves WP_DEBUG off as Apache and
# wp.sh see it, 1 keeps it on, and the admin password is set byte for byte with nothing in the log. From 5.0.3 only
# the signal writer holds the container's stdout, and nothing but the test's marks reaches it (D503-570). Needs Docker
bash tests/wordpress-debug.test.sh [--image wordpress=<ref> --image wordpress-mariadb=<ref>]
# No root step of the start writes under the docroot through a path www-data can swap (from 5.0.3 the official
# image's step runs as www-data): a real install, then what www-data could leave there, a link at wp-config.php (to
# /etc/ld.so.preload, and to a file of root's), a wp-config-docker.php of its own and a link at wp-content/uploads to
# a folder of root's. Each start stops with its line or serves, and nothing of root's changes. The uploads step refuses
# a folder swapped for a link just as it moves in. Only the signal writer holds the container's stdout, after the
# first start and after a restart. Every case fails on 5.0.2's image. Needs Docker
bash tests/wordpress-root-paths.test.sh [--image <name>=<ref>]...
```

### Testing the AI Studio image
```bash
# The deployment's address shows the fixed page on port 80 (busybox httpd as nobody, link from AI_STUDIO_APP_HOST),
# never the Vite dev server; 5173 still serves Vite for previews. --static needs no Docker
bash tests/ai-studio-page.test.sh [--static | --image <ref>]
# The seeded starter's page names only ways into MongoDB that work (mongo-express, or the AI Assistant running mongosh),
# and no seed file offers a tunnel, port forwarding or ssh -L/-R. The starter's packages are the same in every build:
# backend/ and frontend/ each have a package-lock.json that npm ci takes (every package from registry.npmjs.org; each
# package with a native binding for linux x64 has its arm64 one too; each glibc or musl binding records its libc, so
# npm ci on Ubuntu skips the musl ones), and the Dockerfile installs both with npm ci. A change to a seed package.json
# needs its lock written again from nothing with npm 11 (in that folder: remove package-lock.json, run npx -y npm@11
# install --package-lock-only, then npm audit): npm 10 and older write no libc, and npm 11 adds none to the entries an
# old lock already has. Needs python3, no Docker
bash tests/ai-studio-seed.test.sh
```

### Testing the Nextcloud image
```bash
# Installer scripts (lib.sh, the probe, the settings script, the hooks, the build's edits to the official entrypoint), run inside nextcloud:35.0.2-apache with no network. Needs Docker
bash tests/nextcloud-image.test.sh
# The root entrypoint in the built image (./build.sh nextcloud first): cleaned login and email in PID 1's environment, MYSQL_* only before the first install, CLOUVE_OPS_PASSWORD kept from Valkey and later processes, a missing admin password, a new disk's root-owned top folder given to www-data, the official entrypoint's lock opened read-only and version.php read as www-data.
# From 5.0.3, while the start waits for its database, only the signal writer holds the container's stdout, and nothing
# but the test's marks reaches it (D503-570). Needs Docker
bash tests/nextcloud-entrypoint.test.sh
# The database image: Nextcloud's settings, the buffer pool sized from the memory limit, the clouve-ops sshd. Needs Docker
bash tests/nextcloud-mariadb.test.sh
# Both compose files against the platform's rules (variables, probe, listing text). Needs only python3 with PyYAML, like check-manifests.sh
bash tests/nextcloud-manifest.test.sh
```

### Testing the LimeSurvey image
```bash
# Every test here builds the two images, or takes --image limesurvey=<ref> --image limesurvey-mariadb=<ref>.
# From 5.0.3 limesurvey-entrypoint and limesurvey-upgrade also look at each container before they remove it
# (tests/lib/signal-stream.sh, D503-570): its stdout holds only signal lines and the tests' marks, and its stderr none
# of the lines Clouve's alerts count. A container an old image made is left out.
# What the two images hold: LimeSurvey 7.10.0 from upstream's zip with its checksum, upstream's fix 6487164b in
# Update_700.php, the in-app updater off, /clouve root's, the folders the Apache drop-in denies, the build id, no SSH
# host key, this checkout's persona and installer, every dump loaded as www-data with the client's --sandbox, no
# version banners, sshd with no forwarding, only sudo and unix_chkpwd with a set-ID bit; and the MariaDB 11.8 image,
# whose wrapper refuses a data directory that a newer MariaDB wrote, which has its base's updates and makes root for
# localhost only. Needs Docker
bash tests/limesurvey-image.test.sh
# A new install on new cluster disks, and what every start does: PID 1's environment for the AI Assistant, the
# stand-in on the health check's port, no password on a command line or in the log, config.php following PUBLIC_URL
# and a rotated database password, allowed_hosts.php, a cut-off install done again, a restore the skill has under
# way, and starts that stop at the install gate (no code on the volume but tables in the database, and a lost
# database). Needs Docker. About
# 2 minutes
bash tests/limesurvey-entrypoint.test.sh
# What the running site serves and logs: no query string and no Referer in the access log, Apache's log and run
# folders closed to www-data through a reload, clouve/, node_modules/ and installer/ denied, and no PHP file in
# upload/ run or served, cookies Secure behind the ingress's forwarded HTTPS, and a quiet keep-alive connection
# still open after 4 s (the clusters' Traefik lets go first) and closed by 7 s. Needs Docker
bash tests/limesurvey-apache.test.sh
# A real LimeSurvey 6 site (6.16.1 and 6.17.18, built from this repo's earlier Dockerfile, on mariadb:11.8) with
# surveys, responses, an added plugin and an added theme, upgraded in place by the new image. The health check holds
# through an upgrade slowed past 105 s; a failed database update ends on a working 6.16.1; kills in every phase, at
# test pauses and in one live state after another, end on one whole version; a dump that is cut short is never
# loaded; a volume that fills up; a stop request; a planted state folder; the README's runbook, run as written; the
# starts that wait for repair (an install stamp over another install's tables among them).
# Cases: upgrade, upgrade-6.17, failure, kills, kills-random, bad-dump, no-space, full-volume, stuck-state, stop,
# untrusted-state, runbook, refusals (default: all, about 12 minutes). --old-image 6.16.1=<ref> and 6.17.18=<ref>
# take old images that are already built, and --snapshot 6.16.1=<volume> keeps the seeded old site for the next run.
# Needs Docker and git
bash tests/limesurvey-upgrade.test.sh [--old-image <version>=<ref>]... [--snapshot <version>=<volume>]... [<case>...]
# Clouve's SuiteCRM plugin on LimeSurvey 7, against a stand-in for SuiteCRM that takes only the link's client
# (client_credentials) and counts the tokens it gives and the ones signed out: registered and on, its settings from the
# environment (SuiteCRM's address, the link's fixed client ID and its secret, stored encrypted), an older image's
# SuiteCRM admin and database passwords gone after one start (no plugin_settings row holds one as stored, decrypted or
# base64), the ten AJAX endpoints closed to callers without rights, the
# question editor's script (run in jsdom, and kept off respondents' pages), a response over HTTP that becomes a lead, Leads and Cases as the only
# targets, every token signed out when its request ends, no answer in any log, and a sync log that keeps what was sent
# only for a sync that failed. Check Status's rows: the plugin on, SuiteCRM's address, the sign-in with the link's
# client (401: client ID or secret; 500 "Not Authorized": the link's user is off), Leads' and Cases' field lists and the
# encrypted questions; skipped when an earlier check failed, never longer than its 10 s limit, and no password, client
# secret or token in its answer or a log. An encrypted question can't be mapped and a sync sends nothing of it
# (D503-151). The status check takes POST with LimeSurvey's CSRF token. The demo import fills the
# plugin's table of mappings (a copy; a sync reads the question), and a question saved in LimeSurvey's editor keeps
# its mappings as sent; the table follows each save once LimeSurvey has stored it, forty saves at once lose none, and
# with its lock held past 10 s by another session the next save or a status check rebuilds it (a save that waits out
# the lock while another request rebuilds the table included); a copy that fails for another reason is logged by its
# error's class and leaves the same flag. Answers reach a text field as readable text (a list's option, a yes, a
# multiple choice, an array, a ranking), with LimeSurvey's own words in the language the response started in (German and
# Dutch, and Hausa's "Na'am" unescaped), and a value that is not UTF-8 fails its record with the encoder's reason
# instead of going with an empty body. The Customer Kit's test covers the real pair. Needs Docker, and the npm registry
# once for a small Node image (LS_PLUGIN_JS_IMAGE names one that is already built)
bash tests/limesurvey-plugin.test.sh
# Apache's worker limit follows the container's memory limit (41 at the Customer Kit's 1 GB, 150 with none): the
# arithmetic, the conf and log line a start writes, and 40 survey submits at once at 1 GB while SuiteCRM takes
# connections and never answers, so each holds its worker: Apache stays within the limit, nothing is killed for
# memory, every submit is answered within 60 s. The measure case prints what the limit is made of (a worker's private
# memory, the other processes, a stalled burst's anonymous memory). Needs Docker. About 6 minutes
bash tests/limesurvey-workers.test.sh [measure|cap]...
# ./test.sh apps/limesurvey passes too: the image's stand-in doesn't count as the app, and the log says
# "PUBLIC_URL has changed"
```

### Testing the SuiteCRM image
```bash
# Every test here builds the two images, or takes --image suitecrm=<ref> --image suitecrm-mariadb=<ref>.
# From 5.0.3 suitecrm-entrypoint, suitecrm-upgrade and suitecrm-self-upgrade also look at each container before they
# remove it (tests/lib/signal-stream.sh, D503-570): its stdout holds only signal lines and the tests' marks, and its
# stderr none of the lines Clouve's alerts count. A container an old image made is left out.
# What the two images hold: SuiteCRM 8.10.2 from the release zip with its checksum, on php:8.3-apache, nothing
# fetched over plain HTTP, /clouve root's, no compiler left, the image's own entries on SuiteCRM's keep-list, the
# Apache drop-in (HTTPS behind the ingress, the client's address, no query string in the log), no SSH host key, this
# checkout's persona and installer, the PHP libraries moved to fixed releases in the package and the zip, root using
# the state folder only from inside it, every dump loaded as www-data with --sandbox, no version banners, sshd with no
# forwarding, only sudo and unix_chkpwd with a set-ID bit, the upgrade's merge of a customer's folder over the new
# code's (as www-data: same files dropped, changed ones kept as .kept-N, folders merged, links moved and never
# followed); and the MariaDB 12.3 image, whose wrapper refuses a data directory that a newer MariaDB wrote, and which
# has its base's updates and makes root for localhost only. Needs Docker and python3
bash tests/suitecrm-image.test.sh
# A new install on a new cluster disk at the Customer Kit's 1 GB, and what every start does: PID 1's environment for
# the AI Assistant, the stand-in (X-Clouve-Standin: suitecrm), no password on a command line or in any log, the
# scheduler and the Messenger worker running as www-data, Secure cookies behind forwarded HTTPS, uploads served as
# sandboxed files, a quiet keep-alive connection still open after 4 s and closed by 7 s, a stand-in that never runs as
# root, sshd sign-ins in the log, settings that follow a new address and a rotated database password, a cut-off
# install done again, and the starts that stop or wait for repair, a stamp that www-data swapped for a folder, and a
# folder named with a command in its name. Cases:
# wait, refuse, install, restart, cut-off, stamp-swap, demo, password, address, empty-db, odd-name. It makes a
# network on 198.51.100.0/24, so run one copy at a time. Needs Docker. About 5 minutes
bash tests/suitecrm-entrypoint.test.sh [<case>...]
# A real 8.9.1 site (this repo's earlier image, on MariaDB 12.1) with records, a second user with a role, a custom
# field, files in uploads/ and public/media-upload/, an outgoing mail account and the Customer Kit's OAuth2 client,
# upgraded in place by the new image, in 28 cases: plain, slowed past 105 s, the stale-cache data loss, a failure of
# either upgrade command, kills in every phase and at several moments, a dump that is cut short, too little space, a
# state folder that is not root's any more, root-owned files, the held scheduler, the README's runbook, run as
# written. About 80 minutes for all cases; naming cases limits the run. SUITECRM_TEST_GOLD=<dir> keeps the 8.9.1
# site between runs, and runs with different SUITECRM_TEST_PREFIX values can then share it side by side.
# --image suitecrm-old=<ref> and suitecrm-mariadb-old=<ref> take old images that are already built. Needs Docker
# and git
bash tests/suitecrm-upgrade.test.sh [<case>...]
# A site that this image installed, upgraded by a later one: the same image with a rehearsal package (the release
# zip with another VERSION in it) upgrades it. Cases: plain, kill (between SuiteCRM's two commands), migration (the
# first command changes the database, and the way back loads the dump), other-version (a roll-back), and www-data
# swapping folders under the way back: restore-swap, remove-swap, chown-swap, tmp-move and tmp-race (tmp/ moved, with
# root's folders in it), locked-folder (a folder www-data can't write in), load (the www-data client and its options
# file), and forged (a forged state folder put back with the README's commands: no table dropped). Needs Docker and
# python3. About 55 minutes
bash tests/suitecrm-self-upgrade.test.sh [<case>...]
# ./test.sh apps/suitecrm passes too: the image's stand-in doesn't count as the app, and the log says "the site
# address in SuiteCRM's settings is now <url>"
# The V8 API with the image's fixed copies of ModuleService.php and RelationshipService.php (installer/legacy-fixes,
# listed in its FIXES file). files: each copy is SuiteCRM's own file but for tests/lib/suitecrm-legacy-fixes.diff's
# lines, and the package and the kept zip hold them. access: a start puts a copy only over SuiteCRM's own file (a
# changed one gets a warning); a user's lists and their page counts keep to the rows the role gives (D503-167), list
# at None refuses the list, business hours are refused (D503-223), and the link's user gets no record but its creates
# in every module, Users and Employees too, and no relationship (D503-6). link: the Customer Kit's link as a start
# with CLV_CRM_LINK_SECRET sets it up (D503-150): its user (portal-only, no usable password, in no Assigned to list
# and no security group), role, client and hooks, its ended tokens removed; a lead or a case it makes is created by
# it with the assignee SuiteCRM gives (AOP's for a case), and it can't read or change it, even once assigned to it; a
# sign-out removes its token row; with SuiteCRM's own V8 files put back, the role and the hooks alone still refuse it
# a lead it made and everything in a module the role gives no rights for; a start whose hook file www-data can't read
# turns the link's user off and ends its tokens, and the next start sets the link up again. Naming link runs access's
# site and checks too. Needs Docker and GNU patch
bash tests/suitecrm-v8-access.test.sh [--image <name>=<ref>]... [files|access|link]...
# The SuiteCRM tests' shared lib: two runs at once, of different test files or of one file with different
# SUITECRM_TEST_PREFIX values (the default holds the run's PID), never remove each other's images (each run tags what it builds with its own SC_PREFIX,
# and its cleanup removes only that). Needs Docker
bash tests/suitecrm-test-lib.test.sh
```

### Testing the Odoo image
```bash
# addons_path names /mnt/extra-addons as a pattern, so an empty folder logs no warning
bash tests/odoo-addons-path.test.sh
# Without Docker: odoo.conf locks the database manager (list_db = False, and a dbfilter, never db_name, for the
# deployment's database) and has proxy_mode = True; lib.sh's secret-name rule is magneto-agent's, and odoo_unset_secrets takes every secret and
# PGPASSWORD out of Odoo's environment; the markers are written under env -i; the Dockerfile copies lib.sh
bash tests/odoo-entrypoint.test.sh
# The Odoo persona's commands run as written: the config on every odoo command, backup.sh piped into
# the Odoo container, restarts by SIGHUP to PID 1, nothing that prints odoo.conf's passwords, both host-key options
# and SSHPASS on every clouve-ops@ command, and what the image does to the database manager
bash tests/odoo-persona-commands.test.sh
# tini is PID 1: no zombies after clouve-ops SSH sessions, the SIGHUP restart still works, and docker stop ends Odoo
# and then PostgreSQL on their stop signals, never at docker's kill (by their exit status, not by time; PostgreSQL with
# a clean shutdown). Builds both Odoo images and runs them with no network.
# Needs Docker
bash tests/odoo-init.test.sh
# Odoo's own address and the proxy (D504-24): web.base.url stays the site's https address after sign-ins through the
# proxy, from inside the deployment and at another address; ten wrong passwords from one visitor don't close the
# sign-in to the others; a new ODOO_URL changes the address and no ODOO_URL leaves it. --image odoo-old=REF makes the
# site on an older image first. Needs Docker
bash tests/odoo-base-url.test.sh [--image <name>=<ref>]...
# No image with the clouve-ops sshd ships SSH host keys (Odoo, WordPress, Gibbon, Nextcloud, LimeSurvey, SuiteCRM,
# AI Studio and their database images), and each container makes its own. Naming images limits the run. Needs Docker
bash tests/ssh-host-keys.test.sh [--image <name>=<ref>]... [<name>...]
# odoo-postgres's gosu is built from upstream's source with the Dockerfile's Go (past CVE-2025-68121): root's,
# mode 755, static, and it still drops to postgres. Needs Docker
bash tests/odoo-postgres-gosu.test.sh
# Odoo runs as the odoo user and no password is on a command line or in the log: through the first start and a
# SIGHUP restart, for odoo commands root runs with sudo, and on a new and an upgraded disk; odoo.conf is odoo's,
# mode 600; the clouve-ops SSH check passes before and after the restart. No drop to odoo gets a secret or
# PGPASSWORD (a stand-in setpriv logs names). The database manager is locked from the first install on (a backup
# POST with the right master password gets no ZIP), backups and odoo db load still work, /web/login serves with a
# second database, and the AI Assistant's one-task open step opens and closes it. Modules of root's in
# /mnt/extra-addons go to odoo at every start, and the pass over /var/lib/odoo runs once per volume. Links and files
# that code running as odoo could leave in /var/lib/odoo (the install marker as a link, backups as a file or a link)
# never make root write to or change anything outside it, and the database container keeps CLOUVE_OPS_PASSWORD out
# of PostgreSQL's environment while tini keeps it for the AI Assistant. Needs Docker
bash tests/odoo-non-root.test.sh
# odoo-non-root's restart check on a stub docker: a start count it couldn't read (docker logs failed) is no count, so
# the start line already in the log never passes for the restart's (D503-188). No daemon needed
bash tests/odoo-restart-count.test.sh
# The install gate for Odoo (D503-210, D503-213, D503-148): root's record in /var/lib/odoo/.clouve-state/ (mode 700)
# holds installing during a first install, installed after it, last-good from each start that finds Odoo installed,
# and a stop's note (installer/install-gate.sh, shared with Moodle, Gibbon and ownCloud; installer/install-state.sh).
# Cases: cut-base and cut-admin (a first start killed during odoo -i base or in the admin step: the next start drops
# the database and installs again, and the admin signs in with ODOO_ADMIN_PASSWORD); forged (on a finished site odoo
# drops the database, removes .odoo_initialized and plants an auto_install module, then renames the record's folder,
# and on a 5.0.2 site makes a record folder of its own: no start installs again or runs the module, each logs its
# STOPPED line, leaves the note and waits with only the stand-in's stopped page on 8069); no-password (a first start
# with no ODOO_ADMIN_PASSWORD stops the same way, with one line that names it: the note is the only thing written, and
# no database is made; D503-665); to-upgrade (an installed site whose base module is marked 'to upgrade' counts as
# installed: no stop, no install); legacy (a 5.0.2 site gets its record and serves; a 5.0.2 site whose first install
# was cut isn't installed again by itself, and the README's commands for support, run as written, install it);
# admin-502 (D503-274: a first start of the 5.0.2 image killed in the admin step left Odoo's own admin, admin with the
# password admin; this image's first start on such a site records it, refuses admin/admin and gives the admin the
# deployment's login and password); admin-login (D503-891, D503-893: an admin with the password admin under any login:
# with no ODOO_ADMIN_PASSWORD the start stops as at the gate's other stops, with it the admin gets the deployment's
# password under the same login); admin-taken (D503-894, D503-924: the login stays admin when another user has the
# address, and the admin's partner gets the address all the same); admin-refusals (D503-894, D503-920, D503-923,
# D503-937: each refusal of the check, with stand-ins, among them a python3 that exits 1 or 2 or isn't there and a
# passlib that can't be imported, none of which reads as not admin; the gate with the check as GATE_BEFORE_RECORD, each
# database read failing in turn, records nothing; the empty password's stop with a record folder odoo made writes its
# note in a new one of root's); signals (D503-570: a sign-in whose login is "x", a newline and a forged STOPPED
# line, with a wrong password, through the form and JSON-RPC: Odoo logs it, so the forged text is a line of its own,
# on stderr only, while stdout holds signal lines alone and only the writer holds it; the control, a first start with
# no admin password, puts the gate's real STOPPED line on stdout); static (no Docker). Every STOPPED line the cases
# see is on stdout alone too. About 8 minutes (./build.sh odoo first, or --image NAME=REF; odoo-old, the 5.0.2 image,
# defaults to the tag 2026.12.09). Needs Docker
bash tests/odoo-install-record.test.sh [--image <name>=<ref>]... [static|cut-base|cut-admin|forged|no-password|to-upgrade|legacy|admin-502|admin-login|admin-taken|admin-refusals|signals]...
# The checks of ssh-host-keys.test.sh, with a fake docker: no daemon needed
bash tests/ssh-host-keys-checks.test.sh
```

### Checking the database images
```bash
# Each database image: zombies after 40 clouve-ops SSH sessions, and what happens when a background job left by a
# session is killed (PostgreSQL can end its connections and restart). Under tini, sshd's parent has to be PID 1.
# Also: no CLOUVE_OPS_PASSWORD in the database server's own environment, a clean docker stop, and a clouve-ops sign-in
# after a restart. Needs Docker
bash tests/db-image-zombies.test.sh
# clouve-ops signs in to each database image with its password, in an unconfined container on an Ubuntu host too (D504-7),
# and nobody else does; /etc/shadow stays root's after a rewrite and a restart. Needs Docker
bash tests/db-image-ssh-sign-in.test.sh [--image <name>=<ref>]... [<name>...]
# gosu in the MySQL and MariaDB images is 1.20 built with a current Go (the bases' 1.19 was built with Go 1.24.6,
# CVE-2025-68121), with the base's path, owner and mode, and still starts the server as mysql. Needs Docker
bash tests/db-image-gosu.test.sh [--image <name>=<ref>]... [<name>...]
# The MySQL images ship no MySQL Shell (its bundled Python carried a critical certifi advisory), and nothing named
# after it is left; mysqld, mysql and mysqldump still run. Needs Docker
bash tests/mysql-image-shell.test.sh [--image <name>=<ref>]... [gibbon-mysql|moodle-mysql]
# Passwords stay off command lines in the Gibbon, Moodle, WordPress, LimeSurvey and SuiteCRM images:
# update-config.sh logs none and gives mysql, sed and awk none (config.php gets it as a PHP string), Moodle's install
# gives php none, and no script of the five images passes one as an option or expands one into an outside command's
# arguments, double-quoted text included (the scan reads quotes as the shell does, and checks itself on a probe
# first). Fake mysql, sed, awk and php; no Docker
bash tests/installer-db-password.test.sh
# A rotated database password reaches WordPress, Odoo, Nextcloud and ownCloud at their next start (release 4.5.6): each
# installs from its manifest, the user's password is changed in the database, the app with the old password can't
# serve, and made again with the new one it serves without a database error. No network: the app shares the
# database's network namespace. Needs Docker and the images built (--image NAME=REF)
bash tests/db-password-restart.test.sh [--image <name>=<ref>]... [wordpress|odoo|nextcloud|owncloud]
# CLOUVE_OPS_PASSWORD stays out of Apache in the five app containers (a PHP probe as www-data finds none, and Apache's
# own process holds none), from 5.0.3 PID 1 (tini) still holds it for the AI Assistant, clouve-ops still signs in, no
# password reaches the log, and Moodle's admin signs in with the password given at install. Installs each app for
# real with no network. Needs Docker
bash tests/app-ops-password.test.sh [--image <name>=<ref>]... [wordpress|gibbon|moodle|limesurvey|suitecrm]
# The owner's password, CLOUVE_OPS_PASSWORD and the start's other secrets in the SuiteCRM, LimeSurvey, WordPress, Moodle
# and Nextcloud images (from 5.0.3): tini is PID 1 and keeps the container's whole environment for the AI Assistant, and
# no other process holds one of them (a poller as root reads every process's environment and command line every 50 ms
# through a first install and a restart; tini's child and its forks, before they exec anything, are the one exception).
# Once Apache serves, no process holds a variable named for a password, secret or token, PHP under Apache finds none,
# and no file in /run or /tmp holds one. The www-data helpers pass none on and put no value on a command line, a first
# start without the owner's password stops with one line and an untouched volume, the owner signs in, a stop request
# ends each phase with status 0, 40 SSH sessions leave no zombie, tini is still PID 1 with Apache its child after a
# restart, and what the AI Assistant's fetch takes from PID 1 matches 5.0.2's image (built from --old-ref, default
# e5ddd17). In WordPress and Nextcloud, PHP that www-data planted (a must-use plugin; a line in config.php and a
# config/*.config.php of its own) runs only as www-data, in no group of root's, through a restart and a page load:
# Nextcloud's also when a backup that was cut off makes the start run occ, and when www-data has made config.php a link
# to a file of root's. Nextcloud's restart warns of no setting that "is not set", and a clone's start puts its own
# database host back in config.php. Installs each app for real with no network. Needs Docker and python3 with PyYAML.
# About 25 minutes for SuiteCRM and LimeSurvey, and 2 to 10 for each of the others
bash tests/admin-password.test.sh [--image <name>=<ref>]... [--old-ref <commit>] [suitecrm|limesurvey|wordpress|moodle|nextcloud]...
# The same rule without the timing: a stand-in for rm, cat, php and sixteen other programs, first on the image's PATH,
# writes down which of the start's passwords each was started with (names only), while LimeSurvey's and SuiteCRM's
# starts run with made-up ones and no network. No program either start runs may get one, the signal writer's steps
# included (since D503-771 each starts with PATH alone). Needs Docker. About 30 seconds
bash tests/start-exec-env.test.sh [--image limesurvey=<ref>] [--image suitecrm=<ref>] [limesurvey|suitecrm]...
# The tests' one rule for "Apache serves", tests/lib/apache-ready.sh's apache_ready CONTAINER [SECONDS]: PID 1 is
# apache2 (the images up to 5.0.2), or PID 1 is tini and a process of root's whose parent is PID 1 is apache2 (from
# 5.0.3, where tini runs the start-up and the start-up becomes Apache). It sets APACHE_PID, so a check of Apache's own
# environment reads that process, never tini's, which keeps the container's whole environment. A loop inside a
# container runs the same look from APACHE_READY_LOOK. Its cases in php:8.3-apache with no network: both shapes, four
# where neither holds (the wait runs out), Apache that starts during the wait, and a container that stops. Needs Docker
bash tests/apache-ready.test.sh
# app-ops-password and odoo-non-root name their containers, volumes and image tags with their run's PID, so two runs at
# once don't touch each other's. No Docker needed
bash tests/test-run-names.test.sh
```

### Pipes into a grep that stops early
Under `set -o pipefail`, a pipe into a grep that can stop before its input ends (`-q`, `--quiet`, `--silent`, `-m`,
`-l`, `-L`) fails at random on a busy machine: grep exits at its first match, and the command writing into it dies of
SIGPIPE on its next write. Give grep its text with `grep -q x < <(cmd)` or `grep -q x <<< "$out"`, and keep the output
in a variable first when the writer's exit status matters (`out="$(cmd)" && grep -q x <<< "$out"`). A test that sources
`tests/lib/early-grep.sh` and calls `early_grep_check pass fail <file>...` fails on such a line in the files it names.
It also catches `|&`, a grep after `timeout 5`, `sudo` or `env`, and a pipe split over several lines. A line that only a
shell without pipefail runs, such as a script for the `sh` in a container, can end with `# no pipefail` and the reason,
and the check skips it. For a pipe split over lines, the marker goes at the end of its last line. magneto-skills, strato
and tunnel have the same two files, byte for byte, so change all four repos together. A Dockerfile's RUN lines keep the
same rule whatever their shell, since a base image's SHELL can turn pipefail on (odoo:19.0's does):
`tests/dockerfile-early-grep.test.sh` reads every Dockerfile through the same check.
```bash
# The check against samples it must flag and samples it must pass. No Docker
bash tests/early-grep.test.sh
```

## Architecture

### Project Layout
```
apps/<app-name>/           # Individual application packages
bundles/<bundle-name>/     # Multi-app combinations
build.sh                   # Multi-platform image builder
start.sh / stop.sh         # Orchestration scripts
logs.sh / status.sh        # Monitoring utilities
test.sh                    # URL substitution testing
```

### Application Package Structure
Each app in `apps/` contains:
- `docker-compose.yml` — Local development/testing configuration
- `clv-docker-compose.yml` — Marketplace manifest with Clouve metadata extensions
- `image/Dockerfile` — Custom application container
- `image/build.config` — Image name and registry configuration
- `image/installer/entrypoint.sh` — Container initialization logic
- Optional: `image/<db>/Dockerfile` for custom database containers

### Compose Files Per App
The key distinction between the compose files:
- **`docker-compose.yml`**: Uses `.data/` volume mounts for local persistence, supports `TEST_DOMAIN`/`TEST_PORT` env var substitution for URL testing
- **`clv-docker-compose.yml`**: Marketplace manifest — no host volume mounts, uses Clouve-specific YAML extensions for orchestration metadata
- **`clv-docker-compose-basic.yml`** (retired on 2026-10-18): the AI-disabled twin of the marketplace manifest. No app has one now. Each app has one manifest, and the AI Assistant is chosen at install. An agent-capable app (wordpress, moodle, gibbon, odoo, nextcloud, limesurvey, suitecrm; also `bundles/education-kit/` and `bundles/crm-kit/`) carries `x-clouve-agent: enabled: true` in that manifest, and its appTitle is the app's own name ("Moodle", never "Moodle with AI Assistant"), because the deployment page shows the title whether or not the customer added the AI Assistant. The images also run without the AI Assistant: the `clouve-ops` sshd in them starts only when the platform injects `CLOUVE_OPS_PASSWORD`.

### Clouve Metadata Extensions
The `clv-docker-compose.yml` files use custom YAML extensions to describe how the marketplace orchestrates the app:

- **`x-clouve-metadata`**: Per-container purpose (`app`, `database`), resource limits, protocol
- **`x-clouve-environment-types`**: Declares how each env var is handled:
  - `static`: fixed value
  - `secret`: auto-generated secure password
  - `containerReference`: reference to another container's name/IP
  - `applicationUrl` / `applicationHost`: replaced with the container's own URL (`https://<host>`) or host
  - `applicationAliasUrl` / `applicationAliasHost`: the same for one of the container's host aliases; the value is the alias's name, which must be an alias of that container
  - `applicationUsername` / `applicationPassword`: user credentials
  - `userConfigurable`: user can modify at deploy time
- **`x-clouve-healthcheck`**: HTTP/TCP/command-based health checks for the marketplace
- **`x-clouve-bundle-metadata`**: App title, version, icon (only the path the publish wizard's upload wrote for the listing's own organization; leave it out of a manifest you write), description, admin path (`adminPath`)
- **`x-clouve-host-aliases`** (release 4.5.2): up to 3 more hosts for a public Frontend or Backend container. Alias `studio` on a deployment at `acme-12.clouve.app` answers at `studio-acme-12.clouve.app`, a sibling host under the environment's wildcard certificate (never `studio.acme-12.clouve.app`), on the same container and port; the app tells its hosts apart by `Host`. Each entry has `name` (required) and the text fields of `x-clouve-bundle-metadata`: `appTitle` (the wizard asks for it, and for the owning container's; without one, the name with a capital first letter), `appDescription` (empty: "<title> application"), `appVersion` (the owner's when empty) and `adminPath` (a container's rules, which the owner's own `adminPath` then has to keep too). The icon is a PNG uploaded in the wizard, with no manifest field; a manifest downloaded from the wizard leaves alias icons out, so they are uploaded again after a re-upload. The customer sees each alias as its own app with its own custom-domain field, and a domain saved on an alias goes into the owning container's environment. Rules, checked at upload, save and publish: a name matches `^[a-z][a-z0-9]{1,14}$`; it isn't `default`, `ai`, `icon`, `gcp`, `aws`, `azure`, `clv`, `magneto-agent` or `oauth2-proxy`; it isn't a container's name (lower-cased, public or not) or another alias's; never on the AI Assistant; no `{{` or `}}` in an alias's title or description, or in the owning container's title, description or version. A later version may add, remove, rename or move aliases (since 4.5.6; a running deployment takes them when it is upgraded, README.md "New versions and running deployments"), and installs and copies keep every host of the deployment within 63 characters. `./check-manifests.sh` checks magneto's manifests against the rules a file can show, and needs a container with aliases to state `isPublic` and `purpose` in its `x-clouve-metadata` (an upload would guess them). Spec: README.md, "Host aliases".
- **`x-clouve-database-password`** (release 4.5.6): on a Database service, `engine: mysql | mariadb | postgres`. The organization's admin (or Clouve support) can then rotate the app user's password from the deployment's Settings tab: Clouve sets a new one in the database and in the deployment's settings, and restarts every container that reads it, then the AI Assistant. Every reader must read the password from its environment at start or at each request (the house images do; the Education Kit's Moodle also brings its copy of Gibbon's password in step, `gibbon-integration-password.sh`). Rules, checked by `./check-manifests.sh`, thermo and Tropo: only on a Database container, never the AI Assistant; one engine; exactly one of the engine's password variables typed `secret`; its user variable typed `static` and not `root` (PostgreSQL's may be left out). Spec: README.md, "Database password rotation".
- **`x-clouve-volumes`**: Volume sizing and human-readable descriptions
- **`x-clouve-agent`**: AI Assistant opt-in for agent-capable apps: `enabled`, `skills.url` (plus optional `skills.git`), and optional `advanced.sidecarPullTimeout` / `advanced.passthroughEnv`. There is no `advanced.client` (one built-in client; uploads reject any value other than `null` or `claude-code`) and no API key: Clouve manages model access, with one key per paid deployment (a free trial or free services use the customer's own Claude subscription). `quota` is retired (Clouve sets the usage allowance; uploads ignore it); the publisher's AI Assistant fee is a pricing setting in the publish wizard, not a manifest field. Spec: README.md, "AI Assistant (`x-clouve-agent`)".

Rules thermo checks at upload, every save, a reviewer's download and publish (release 4.5.3; spec: README.md, "Values Clouve refuses"):
- No `{{` or `}}` in variables, `image`, the health check path, volumes, chart fields, global secret names or the AI Assistant's `skills.url` and `skills.git.username`, and no placeholder: Clouve writes its own expressions, such as `tkt-{{ticket.id}}-<name>`, after the check (single braces such as `{user.userEmail}` are fine). Variable and global secret names keep Kubernetes' env-name rule: letters, digits, `.`, `-` and `_`, no digit first, not `.`, `..` or a `..` start. No line breaks or other control characters in `image`, the health check path, volume names, mount paths or chart fields.
- Every container's `adminPath`, with host aliases or without: `/` first, then letters, digits and `- _ . ~ % /`, no `//`, at most 256 characters.
- A container's name (`x-clouve-metadata.containerName`) is a DNS-1123 label: 1 to 63 lower-case letters, digits and hyphens, starting and ending with a letter or a digit.
- Icons (`appIcon`, alias icons, the listing's logo) come only from the listing's own organization's uploads.

Template variables available in manifest values: `{user.userEmail}`, `{user.firstName}`, `{org.name}`, and for a `userConfigurable` value `{browser.timeZone}`

### Bundles
Bundles in `bundles/` combine multiple apps with integration:
- Each service's environment variables can cross-reference other services via `containerReference` type
- Used for SSO, enrollment sync, shared databases between apps
- Example: `bundles/education-kit/` integrates Gibbon + Moodle
- Example: `bundles/crm-kit/` (the Customer Kit) runs LimeSurvey + SuiteCRM. Clouve's SuiteCRM plugin for LimeSurvey (`apps/limesurvey/image/installer/SuiteCRMIntegration/`) turns survey responses into leads and cases, and the AI Assistant has both skills (`?plugins=limesurvey,suitecrm`). `bundles/crm-kit/README.md` says what the link needs from each side and what breaks it

### Build System
`build.sh` reads `image/build.config` from each app directory to determine image names and registry paths. It uses Docker Buildx for multi-platform builds (`linux/amd64` + `linux/arm64`).

`COPY` keeps the build folder's file modes, so `build.sh` refuses an `image/` folder that has a file or folder others can't read, as a copy made under `umask 077` does, and prints the `chmod` command that puts it right.

### Volumes on a cluster
A new volume on a cluster is an empty disk: a top folder of root's (mode 755), `lost+found`, and none of the files the image keeps at that path. Docker named volumes copy the image's folder in instead, which is how Nextcloud's first GKE install broke on 2026-10-26 while every local test passed. So an image's entrypoint starts as root and, before the app's user runs anything, makes each volume's top folder usable when it is root's; it keeps the files it needs outside volume paths and copies them in when they're missing; it treats `lost+found` as empty; and it switches to the app's user only after that. A fix for an app with installs changes only what a working install never has, and passes `--upgrade-from`. `./start.sh` and `tests/new-disk-start.test.sh` reproduce the cluster's volumes locally. The full rules are in README.md, "Volumes on a cluster".

### The clouve-ops SSH channel
An image the AI Assistant works in runs an sshd for `clouve-ops`. It ships no SSH host keys (`rm -f /etc/ssh/ssh_host_*` in the `RUN` that installs openssh-server), so each container makes its own at start; every image does this since 4.5.5. AI Assistants older than magneto-agent 4.5.3 save each sibling's key and refuse a changed one, so a rebuilt image with openssh-server goes to an environment only after its AI Assistant image is 4.5.3 or later and its AI Assistants have restarted onto it, and the AI Assistant image never goes back below 4.5.3 where such an image runs. PID 1 has to reap what SSH sessions leave behind: tini is PID 1 when the server doesn't reap them (Odoo, MySQL, MariaDB) or takes one for a crashed process of its own (PostgreSQL then ends every connection and restarts). A database image also starts its sshd detached, `( start-clouve-ops-sshd.sh & )`, so that sshd's parent is tini. Every image unsets `CLOUVE_OPS_PASSWORD` once its sshd start has its own copy, before it execs a server that runs code a tenant controls or reaches: the database server, or Apache and the app (PHP reads Apache's environment); `tests/app-ops-password.test.sh` and `tests/db-image-zombies.test.sh` check it. Both Odoo images and the six MySQL and MariaDB images do all of this. The full rules are in README.md, "The clouve-ops SSH channel".

### LimeSurvey and SuiteCRM: install, upgrade and the stand-in
Both images keep the app's code outside the volume (`/clouve/limesurvey/package`, `/clouve/suitecrm/app`). Their entrypoint starts as root and, before Apache starts, installs a new site or upgrades an older one in place: LimeSurvey 6 to 7.10.0, SuiteCRM 8.9.1 to 8.10.2. An upgrade makes a backup first, and puts the old version back and keeps it running when the upgrade fails. While an install or an upgrade runs, a stand-in answers the health check on the app's port (`standin-router.php` on PHP's built-in server): `GET /` gets 200, everything else 503 with `Retry-After`, and every answer has the header `X-Clouve-Standin`. `./test.sh` and `tests/new-disk-start.test.sh` read that header, so they never take the stand-in for the app. When a start finds a site that a person has to repair, the container doesn't exit. It waits with a "needs attention" page and the sshd up, and logs one `[clouve-upgrade] FAILED` line. From 5.0.3 only a record of root's in the state folder lets a start install (the install gate, `install-gate.sh`, D503-1222): code or tables gone from an installed site, a volume that isn't new, a first install past its time limit, or no owner's password stop the start the same way, with one `[clouve-start] STOPPED <app>:` line instead. The platform sees a healthy pod then, so those lines are what staff and alerts look for. The AI Assistant can't read the container's log, so the waiting image also leaves a root-owned note, `needs-attention`, in its state folder, with the same six `key=value` lines in both images: `reason` (the FAILED or STOPPED line's words), `since`, `from`, `to`, `kind` (`repair`, `restore` while the skill's restore is under way, or `password`) and `last_good`. Each image keeps its state in a folder of root's on the volume, mode 700: `/var/www/html/clouve/` for LimeSurvey and `/var/www/html/tmp/clouve-backup/` for SuiteCRM. A folder there that is not root's any more is moved aside and never read. `apps/limesurvey/README.md` and `apps/suitecrm/README.md` have the state files, the log lines and the staff runbook, and the upgrade tests run each runbook's code blocks as written.

### AI Studio (`apps/ai-studio/`)
The AI Studio app is an Ubuntu 26.04 LTS workspace **pre-seeded with a running MERN starter project** (Node.js 22 LTS, MongoDB 7.0, Express API on `:4000`, Vite React frontend on `:5173`, mongo-express on `:8081` — all supervised by `supervisord` as PID 1; there is no systemd in the container). It is **not** a UI host — it is a sibling workspace operated by the Magneto Agent. The user talks to the agent in the chat UI (provided automatically because `x-clouve-agent: enabled: true` is always set in [apps/ai-studio/clv-docker-compose.yml](apps/ai-studio/clv-docker-compose.yml)), and the agent SSHes in as `clouve-ops` (passwordless sudo) to iterate on the seeded project at `/home/clouve-ops/projects/starter/`, install software, run services, and verify deploys. In a cluster deploy the dev servers are reached through the fleet clv-proxy at `https://<port>-<workspace-id>.<base>/`, which signs the user in first. The deployment's own address goes to port 80, where an image-owned supervisor program (`page`, busybox httpd as nobody) serves a fixed page that points to the AI Assistant at `ai-<AI_STUDIO_APP_HOST>` (an `applicationHost` variable); before 4.5.5 it showed the Vite dev server to anyone. Four volumes (`/home`, `/usr`, `/opt`, `/var`) persist across pod restarts, so apt-installed packages, user files and Mongo data survive. The agent's behavioral contract lives in the `ai-studio` skill at [magneto-skills/plugins/ai-studio/](../magneto-skills/plugins/ai-studio/); the per-tenant persona is templated from [apps/ai-studio/image/context/ai-studio/CONTEXT.md.tpl](apps/ai-studio/image/context/ai-studio/CONTEXT.md.tpl); the seed app sources live in [apps/ai-studio/image/seed/](apps/ai-studio/image/seed/). Local dev: `./build.sh ai-studio && ./start.sh ai-studio`, then browse the seeded app at `http://localhost:5173` (API `:4000`, mongo-express `:8082`) or `ssh -p 2222 clouve-ops@localhost` (password `clouve_ops_dev_password`, set in [apps/ai-studio/docker-compose.yml](apps/ai-studio/docker-compose.yml)).

## Known Issues

### Untrusted TLS certificates break WebSocket (ttyd terminal) on Kubernetes
The Magneto Agent's web terminal (ttyd) relies on WebSocket (`wss://`). Browsers silently reject WebSocket connections when the TLS certificate is not trusted — the page and HTTP requests work (user accepted the cert warning), but `new WebSocket("wss://...")` fails before the request ever leaves the browser. Symptoms: the terminal iframe loads but stays blank; the AI client never spawns (or appears to spawn-and-exit); server logs show repeated `/_clv/chat/token` fetches with zero `/_clv/chat/*/ws` entries. This bites any deployment that includes `x-clouve-agent: enabled: true` — including AI Studio.

**Root cause on the kind / clv local cluster:** The `selfsigned` cert-issuer strategy installs the `gcp-prod` ClusterIssuer with `spec.selfSigned: {}` — each tenant ingress gets a unique self-signed leaf with no shared CA, so no amount of OS-keychain trust fixes them. Accepting the browser cert warning lets HTTP requests through but `new WebSocket("wss://...")` still rejects the connection.

**Diagnosis:**
```bash
# Check if the cert chain has no real issuer (empty issuer = self-signed leaf, no CA)
kubectl get secret <tls-secret> -n <ns> -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer -subject

# Confirm the ClusterIssuer is selfSigned and not CA-backed
kubectl get clusterissuer gcp-prod -o yaml | grep -A1 'spec:'
```

**Fix (kind / clv local clusters):** Pick the `dev` cert-issuer strategy — not `selfsigned` — when bringing up the local cluster. The `cluster/action` dispatcher only prompts for the strategy during `setup*` actions (see [strato/cluster/action](../../strato/cluster/action) lines 64–74, where `CERT_ISSUER_STRATEGY_ARR=("selfsigned" "dev")` is gated to actions `setup`, `setup-load-balancer`, and `setup-cert-issuers`):
```bash
./strato/cluster/action clv create                 # create the kind cluster
./strato/cluster/action clv setup                # pick "dev" at the strategy prompt
# (or, to re-issue on an existing cluster:)
./strato/cluster/action clv setup-cert-issuers   # pick "dev"
```
The `dev` strategy replaces the `selfSigned` `gcp-prod` ClusterIssuer with a **real public ACME issuer** — Google Trust Services (Google Public CA) — that solves DNS-01 against the `clouve.app` Cloud DNS zone (so the kind cluster needs valid GCP credentials for project `clouve-develop`). The resulting leaf certs chain to a publicly-trusted root already in every browser's trust store, so `wss://` upgrades validate without any local CA-trust step. See [strato/cluster/k8s/manifests/clouve-e2e/cert-issuers/dev/](../../strato/cluster/k8s/manifests/clouve-e2e/cert-issuers/dev/) for the issuer manifest that gets copied into place by `cluster/action` (lines 122–127).

**Fix (real prod clusters):** Same `dev`-style ACME ClusterIssuers — see the manifests linked above for working HTTP-01 / DNS-01 examples.

Docker deployments are unaffected (HTTP only, no TLS).
