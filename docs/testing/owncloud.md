# Testing the ownCloud image

Design and runbooks: `apps/owncloud/README.md`, above all "Whether a start installs ownCloud", "The domain marker", "Who owns
the data volume" and "The config files ownCloud's start writes". Build first with `./build.sh owncloud`, or pass
`--image NAME=REF`. All need Docker unless a line says otherwise; each header lists its cases.

```bash
bash tests/owncloud-image.test.sh [--image <name>=<ref>]...                          # a new install, a restart, a 10.16.0 site moved to this image
bash tests/owncloud-domain-marker.test.sh [--image <name>=<ref>]... [--no-docker]    # the start never follows www-data's links
bash tests/owncloud-cut-install.test.sh                                              # the install gate (install-gate.md). About 15 minutes
```

Shared tests that take `owncloud`: `new-disk-start`, `install-limit`, `standin`, `repair`, `admin-password`, `closed-folders`,
`db-password-restart`, `clouve-signal`.

## Before an ownCloud listing version goes to an environment

Neither ownCloud nor MariaDB runs older code on data that a newer one wrote, so check what the environment runs first.

```bash
# 1. Every ownCloud and owncloud-mariadb image that environment's deployments run, paused ones included. Read-only: kubectl
#    get on each cluster context, and a registry lookup per image; it prints references and digests only. It exits 1 when a
#    context can't be read (and prints no list) or a line says unreadable: fix that and run it again.
bash tests/owncloud-images.sh <kube context>...
# 2. Pull each image by digest, then run the gate on all of them, each as <ref>@<digest> (or the reference as printed when it
#    already has @sha256:), never the tag alone: pulling by digest doesn't move a local tag.
bash tests/owncloud-pin-check.sh --owncloud <ref>@<digest>... --mariadb <ref>@<digest>...
# The two tools' own cases, with a stub kubectl and docker. No cluster or Docker needed
bash tests/owncloud-images.test.sh
bash tests/owncloud-pin-check.test.sh
```

Publish only when step 2 prints both `ownCloud pin <version>: ok` and `MariaDB pin <series>: ok` (exit 0).

## Rules

- Three of ownCloud's own start steps are Clouve's copies: `25-chown.sh`, `20-config.sh` and `45-php.sh`. The build checks
  upstream's scripts against their checksums and stops when a new base image changes one. Upstream's stay at
  `/clouve/app/upstream/`.
- `installer/root-paths.sh` is the same file as Gibbon's and WordPress's. The wrapper runs no `occ`: it runs before
  ownCloud's own start links the config folder, so `occ` there finds no installed ownCloud. That start writes the domain into
  `overwrite.config.php`.
- `installer/core-tables.sql`, which `repair.sh` makes missing tables from, must be what a first install on this image makes
  (the `core-tables` case).
- Apache's access log goes to stderr (`OWNCLOUD_ACCESSLOG_LOCATION`).
