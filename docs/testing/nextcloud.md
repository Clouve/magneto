# Testing the Nextcloud image

Design and runbooks: `apps/nextcloud/README.md`; its "Tests" section says in full what the seven `nextcloud-*` tests check. Build
first with `./build.sh nextcloud`.

```bash
bash tests/nextcloud-image.test.sh        # the installer scripts, inside nextcloud:35.0.2-apache with no network. Needs Docker
bash tests/nextcloud-entrypoint.test.sh   # the root entrypoint in the built image. Needs Docker
bash tests/nextcloud-page.test.sh         # the set-up page through every kind of start. Needs Docker and both images. About 3 minutes
bash tests/nextcloud-mariadb.test.sh      # the database image's settings, buffer pool and sshd. Needs Docker
bash tests/nextcloud-manifest.test.sh     # both compose files. python3 with PyYAML
bash tests/nextcloud-store.test.sh        # the three first-start apps from the real app store. Needs Docker, both images and the internet. About 2 minutes
bash tests/nextcloud-record.test.sh --image nextcloud-old=<ref>   # the install gate's record: its place, its move, and Nextcloud's integrity check. Needs Docker, both images and one from 5.0.3 to 5.0.5. About 1 minute
bash tests/install-gate.test.sh nextcloud # the install gate (install-gate.md). Needs Docker
```

`apps/nextcloud/README.md` must keep the line `## A half-finished first install`, which a hook's refusal cites and
`nextcloud-manifest` checks.

Shared tests that take `nextcloud`: `new-disk-start`, `kit-standin`, `support-args`, `admin-password`, `db-password-restart`,
`ssh-host-keys`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.
