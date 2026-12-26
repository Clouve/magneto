# Testing the Nextcloud image

Design and runbooks: `apps/nextcloud/README.md`; its "Tests" section says in full what the four `nextcloud-*` tests check. Build
first with `./build.sh nextcloud`.

```bash
bash tests/nextcloud-image.test.sh        # the installer scripts, inside nextcloud:35.0.2-apache with no network. Needs Docker
bash tests/nextcloud-entrypoint.test.sh   # the root entrypoint in the built image. Needs Docker
bash tests/nextcloud-mariadb.test.sh      # the database image's settings, buffer pool and sshd. Needs Docker
bash tests/nextcloud-manifest.test.sh     # both compose files. python3 with PyYAML
bash tests/install-gate.test.sh nextcloud # the install gate (install-gate.md). Needs Docker
```

`apps/nextcloud/README.md` must keep the line `## A half-finished first install`, which a hook's refusal cites and
`nextcloud-manifest` checks.

Shared tests that take `nextcloud`: `new-disk-start`, `kit-standin`, `support-args`, `admin-password`, `db-password-restart`,
`ssh-host-keys`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.
