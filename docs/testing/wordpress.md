# Testing the WordPress image

Design and runbooks: `apps/wordpress/README.md` ("What the start-up does", "Whether a start installs WordPress"). All need
Docker; each header lists its cases.

```bash
bash tests/wordpress-debug.test.sh [--image wordpress=<ref> --image wordpress-mariadb=<ref>]    # WORDPRESS_DEBUG, the admin's password, stdout
bash tests/wordpress-root-paths.test.sh [--image <name>=<ref>]...      # no root step writes under the docroot through www-data's paths
bash tests/install-gate.test.sh wordpress                              # the install gate (install-gate.md)
```

Shared tests that take `wordpress`: `new-disk-start`, `kit-standin`, `admin-password`, `app-ops-password`, `closed-folders`,
`db-password-restart`, `ssh-host-keys`, `clouve-signal`; and the database image's in `passwords-and-ssh.md`.

## Rules

- `WORDPRESS_DEBUG` set to `false`, `off` or `no`, in any case, leaves `WP_DEBUG` off as Apache and `wp.sh` see it.
- From 5.0.3 the official image's own start step runs as www-data, so a link at `wp-config.php` leads only to a file www-data
  could write anyway. The uploads step refuses a folder swapped for a link.
- The platform makes logins from names such as José_García, which WordPress stores otherwise: the gate's `logins` case.
