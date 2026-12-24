# Custom ownCloud Docker Image
# Extends the official ownCloud image with custom initialization
#
# PINNED: owncloud/server:10.16.6, the version the listing names. A FROM with no tag would take whatever :latest is
# at each build (build.sh builds with --pull). A version bump changes this line and appVersion in
# clv-docker-compose.yml; the image's own start-up runs ownCloud's upgrade on an installed site.

FROM owncloud/server:10.16.6

# Set labels for documentation
LABEL maintainer="Clouve Team"
LABEL description="Custom ownCloud image with automatic initialization"

# Install dependencies for database connectivity and utilities. tini is PID 1 from 5.0.3: it keeps the container's
# environment, the owner's password included, for the container's life, passes the stop signal on and reaps what the
# start leaves behind, while the start, cron and Apache run without the owner's password (installer/entrypoint.sh,
# D503-134)
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    default-mysql-client \
    tini \
    && rm -rf /var/lib/apt/lists/* \
    && [ -x /usr/bin/tini ]

# The base image ships empty folders in /mnt/data, its volume (config, files and sessions; 10.16.0 has certs too).
# Docker copies them into a new named volume, which then holds something, and the install gate takes a volume that
# holds anything but lost+found for a used one: it doesn't install there. ownCloud's own start makes the folders it
# uses at every start (/etc/owncloud.d/10-folders.sh), so the image keeps none, and a Docker volume starts as empty as
# a cluster's new disk. The build fails if the base ever puts anything else there.
RUN find /mnt/data -mindepth 1 -maxdepth 1 -type d -empty -delete && [ -z "$(ls -A /mnt/data)" ]

# Create directory for our custom entrypoint script
RUN mkdir -p /clouve/app/installer

# Copy our custom entrypoint script and the helper it sources for its reads and writes on the data volume
COPY installer/entrypoint.sh /clouve/app/installer/entrypoint.sh
COPY installer/root-paths.sh /clouve/app/installer/root-paths.sh
# The signal lines (D503-570): installer/clouve-signal.sh, which the install gate sources and writes its STOPPED lines with
COPY installer/clouve-signal.sh /clouve/app/installer/clouve-signal.sh
# The signal lines (D503-570): this image ships installer/clouve-signal.sh, so it carries the label thermo's first-party
# rule reads (D503-666; tests/install-gate-lib.test.sh checks it in every Dockerfile whose image ships the file).
LABEL io.clouve.signal=1
# The install gate (the same install-gate.sh as the Moodle, Gibbon and Odoo images') and ownCloud's side of it. ownCloud's
# own start sources post-install.sh right after its install step, and it records a finished first install (D503-219)
COPY installer/install-gate.sh installer/install-record.sh /clouve/app/installer/
# The four core tables repair.sh makes on a first install cut before 5.0.3 that a later start finished without them
# (D503-276; installer/core-tables.sql)
COPY installer/core-tables.sql /clouve/app/installer/core-tables.sql
COPY installer/post-install.sh /etc/post_install.d/10-clouve-installed.sh
# Ends the stand-in's set-up page and the set-up's limit right before Apache starts (installer/standin-stop.sh), after
# the entrypoint has ended both: a second guard
COPY installer/standin-stop.sh /etc/pre_server.d/10-clouve-standin-stop.sh
# The first install (D503-134, D503-139): the step the entrypoint runs with the owner's password on its stdin, Clouve's
# copy of upstream's install step, and the occ call that takes the password on stdin and builds its arguments in PHP.
# Then Clouve's copy of upstream's /usr/bin/server, which the entrypoint execs, so Apache is tini's child
COPY installer/first-install.sh installer/30-install.sh installer/occ-install.sh installer/occ-install.php \
    installer/server.sh /clouve/app/installer/
# Support's repair of a stopped site: puts 'installed' => true back into config.php (README, "A first install that was
# stopped part way")
COPY installer/repair.sh /clouve/app/installer/repair.sh

# Make the entrypoint script, the repair and the start's own programs executable
RUN chmod +x /clouve/app/installer/entrypoint.sh /clouve/app/installer/repair.sh \
    /clouve/app/installer/first-install.sh /clouve/app/installer/occ-install.sh /clouve/app/installer/server.sh \
    && chmod 644 /clouve/app/installer/30-install.sh /clouve/app/installer/occ-install.php

# Four of upstream's scripts that Clouve's copies stand in for (D503-134, D503-139). /etc/entrypoint.d/30-admin.sh, which
# every step of ownCloud's start sources, gave OWNCLOUD_ADMIN_PASSWORD the default admin: Clouve's installer/30-admin.sh
# has no password default, and upstream's stays at /clouve/app/upstream/30-admin.sh, never run. /etc/owncloud.d/
# 30-install.sh stays for every start (it finds the site installed and runs the migrate); the first install runs
# Clouve's installer/30-install.sh. /usr/bin/server, and apachectl's steps before it runs apache2, are what
# installer/server.sh does. The checksums stop the build when a new base image changes one of them, so that Clouve's
# copy is compared with it again.
ARG UPSTREAM_ADMIN_SHA256=d375b2580c2d5ec0976f687fa19a56f64126c366f539cf6e2bfaba97052bbeed
ARG UPSTREAM_INSTALL_SHA256=bc76939a00243f993646bcb850f7c7b0409a21233ab73392f556b300559e1372
ARG UPSTREAM_SERVER_SHA256=1e596dd1bdc90908876c58006ca3ccd6cd0f45763bacc6bbd8184c348a6a33e2
ARG UPSTREAM_APACHE2CTL_SHA256=4c17df4f909e414efcbd6bf43bb6ddc5913e31f4b4a1b839898cce2fdd513c35
RUN for pair in "${UPSTREAM_ADMIN_SHA256}  /etc/entrypoint.d/30-admin.sh:installer/30-admin.sh:UPSTREAM_ADMIN_SHA256" \
        "${UPSTREAM_INSTALL_SHA256}  /etc/owncloud.d/30-install.sh:installer/30-install.sh:UPSTREAM_INSTALL_SHA256" \
        "${UPSTREAM_SERVER_SHA256}  /usr/bin/server:installer/server.sh:UPSTREAM_SERVER_SHA256" \
        "${UPSTREAM_APACHE2CTL_SHA256}  /usr/sbin/apache2ctl:installer/server.sh:UPSTREAM_APACHE2CTL_SHA256"; do \
        sum="${pair%%:*}"; rest="${pair#*:}"; copy="${rest%%:*}"; arg="${rest#*:}"; \
        if ! echo "$sum" | sha256sum -c --status -; then \
            echo "ERROR: the base image's ${sum#*  } is not the one $copy was written from." >&2; \
            echo "Compare it with $copy, carry its changes over, then set $arg to its sha256." >&2; \
            exit 1; \
        fi; \
    done \
    && mkdir -p /clouve/app/upstream \
    && mv /etc/entrypoint.d/30-admin.sh /clouve/app/upstream/30-admin.sh \
    && chmod 644 /clouve/app/upstream/30-admin.sh
COPY installer/30-admin.sh /etc/entrypoint.d/30-admin.sh
RUN chmod 755 /etc/entrypoint.d/30-admin.sh

# ownCloud's /etc/owncloud.d/25-chown.sh, which `owncloud server` sources as root at every start, gives the code tree
# and the data volume to www-data:root with `find ... | xargs chown www-data:root`. chown without -h follows a link,
# and the volume is www-data's, so a link there gave its target (any file of root's in the container) to www-data.
# Clouve's installer/25-chown.sh does the same work with `find -P ... -execdir chown -h`, which never follows a link
# (installer/25-chown.sh says how). The checksum stops the build when a new base image changes upstream's script, so
# that Clouve's copy is compared with it again before it replaces it. Upstream's file stays in the image, never run,
# at /clouve/app/upstream/25-chown.sh (tests/owncloud-domain-marker.test.sh runs both on the same made-up volume).
ARG UPSTREAM_CHOWN_SHA256=469b27f2a660298c6610c7dc8c1d435692bc2bc107d981fe0e5eaec1eed37bf3
RUN if ! echo "${UPSTREAM_CHOWN_SHA256}  /etc/owncloud.d/25-chown.sh" | sha256sum -c --status -; then \
        echo "ERROR: the base image's /etc/owncloud.d/25-chown.sh is not the one installer/25-chown.sh was written from." >&2; \
        echo "Compare it with installer/25-chown.sh, carry its changes over, then set UPSTREAM_CHOWN_SHA256 to its sha256." >&2; \
        exit 1; \
    fi \
    && mkdir -p /clouve/app/upstream \
    && mv /etc/owncloud.d/25-chown.sh /clouve/app/upstream/25-chown.sh \
    && chmod 644 /clouve/app/upstream/25-chown.sh
COPY installer/25-chown.sh /etc/owncloud.d/25-chown.sh
RUN chmod 755 /etc/owncloud.d/25-chown.sh

# ownCloud's 20-config.sh and 45-php.sh, sourced as root at every start, write overwrite.config.php and
# objectstore.config.php into the volume's config folder with `gomplate -o`, which writes through a link that www-data
# put at either name (a file of root's anywhere then held the rendered config). Clouve's copies render to stdout and
# put the result in place with safe_put (root-paths.sh), from inside the checked folder, never through a link. The same
# checksum gate as for 25-chown.sh, and upstream's files stay at /clouve/app/upstream/, never run.
ARG UPSTREAM_CONFIG_SHA256=9016c44196a93e7eced87ccc408431f13329921fc71ff720e4743cf15f5c3d04
ARG UPSTREAM_PHP_SHA256=cb97f5b8734040aa04c78d91c2b1b3ccb5023135cab6b7c03356a2f018810fe8
RUN if ! echo "${UPSTREAM_CONFIG_SHA256}  /etc/owncloud.d/20-config.sh" | sha256sum -c --status -; then \
        echo "ERROR: the base image's /etc/owncloud.d/20-config.sh is not the one installer/20-config.sh was written from." >&2; \
        echo "Compare it with installer/20-config.sh, carry its changes over, then set UPSTREAM_CONFIG_SHA256 to its sha256." >&2; \
        exit 1; \
    fi
RUN if ! echo "${UPSTREAM_PHP_SHA256}  /etc/owncloud.d/45-php.sh" | sha256sum -c --status -; then \
        echo "ERROR: the base image's /etc/owncloud.d/45-php.sh is not the one installer/45-php.sh was written from." >&2; \
        echo "Compare it with installer/45-php.sh, carry its changes over, then set UPSTREAM_PHP_SHA256 to its sha256." >&2; \
        exit 1; \
    fi \
    && mv /etc/owncloud.d/20-config.sh /clouve/app/upstream/20-config.sh \
    && mv /etc/owncloud.d/45-php.sh /clouve/app/upstream/45-php.sh \
    && chmod 644 /clouve/app/upstream/20-config.sh /clouve/app/upstream/45-php.sh
COPY installer/20-config.sh /etc/owncloud.d/20-config.sh
COPY installer/45-php.sh /etc/owncloud.d/45-php.sh
RUN chmod 755 /etc/owncloud.d/20-config.sh /etc/owncloud.d/45-php.sh

# The stand-in (standin/, the same files in every image that has one; tests/standin.test.sh): a static page on the
# app's port while the site is stopped at the install gate or a first install runs (design-kit 14.2, d6 m3). A static
# busybox in /clouve/standin, which no volume covers, serves it as nobody through setpriv. The build fails if that
# busybox's nc can't run a program for each connection, or setpriv is missing. The help text goes to a grep that reads
# it all (grep -c): grep -q stops at its match and can end busybox with SIGPIPE, which fails the build at random under a
# base whose SHELL turns on pipefail, as odoo:19.0's does (F-21; tests/dockerfile-early-grep.test.sh).
COPY standin /clouve/standin
RUN apt-get update && apt-get install -y --no-install-recommends busybox-static \
    && cp "$(command -v busybox)" /clouve/standin/busybox \
    && rm -rf /var/lib/apt/lists/* \
    && chown -R root:root /clouve/standin \
    && chmod 755 /clouve/standin /clouve/standin/busybox \
    && chmod 644 /clouve/standin/standin.sh /clouve/standin/answer.sh /clouve/standin/page.html.tpl \
    && /clouve/standin/busybox nc --help 2>&1 | grep -c -- '-e PROG' > /dev/null \
    && [ -x /usr/bin/setpriv ]

# Apache's access log goes to stderr with the rest of the app's output: the container's stdout carries only Clouve's
# signal lines (installer/clouve-signal.sh, D503-570). Upstream's default, /dev/stdout, is stderr anyway once the
# entrypoint's signal_start has run; this states it.
ENV OWNCLOUD_ACCESSLOG_LOCATION=/dev/stderr

# Set our custom entrypoint (which will call the original entrypoint at /usr/bin/entrypoint)
# We don't rename or modify the original entrypoint - it stays at its original location
ENTRYPOINT ["/clouve/app/installer/entrypoint.sh"]

# Default command (can be overridden)
CMD ["owncloud", "server"]

