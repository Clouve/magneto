# Custom WordPress Docker Image
# Extends the official WordPress image with pre-installed wp-cli and custom initialization

FROM wordpress:6.9.0

# Set labels for documentation
LABEL maintainer="Clouve Team"
LABEL description="Custom WordPress image with wp-cli and automatic initialization"

# Install dependencies for wp-cli and database connectivity, plus the
# clouve-ops SSH channel (openssh-server + sudo) and tini, which the entrypoint
# makes PID 1 (it keeps the container's environment for the AI Assistant and
# reaps what SSH sessions leave behind). The upgrade takes the base
# image's own packages to their newest versions in the same Debian release
# (no major bumps): WordPress stays on wordpress:6.9.0. Installing
# openssh-server makes SSH host keys, and they go again at the end: kept, they
# would ship in the pushed image and every tenant would share one host key.
# Each container makes its own at start (ssh-keygen -A in
# start-clouve-ops-sshd.sh).
RUN apt-get update && apt-get -y upgrade && apt-get install -y --no-install-recommends \
    curl \
    default-mysql-client \
    openssh-server \
    sudo \
    tini \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/ssh/ssh_host_*

# Operator account used by the magneto-agent container's Claude Code agent for
# shell access into this container. The account password is set at runtime by
# /clouve/wordpress/installer/start-clouve-ops-sshd.sh from the per-pod
# CLOUVE_OPS_PASSWORD env var (same value on all three services).
# Passwordless sudo: the agent is a DevOps engineer with full root,
# gated by the safety rules in CONTEXT.md.tpl and the WordPress DevOps Skill
# rather than by sudoers.
RUN useradd --create-home --shell /bin/bash --comment "Clouve operator (Claude Code)" clouve-ops && \
    echo "clouve-ops ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/clouve-ops && \
    chmod 0440 /etc/sudoers.d/clouve-ops

# Install wp-cli
RUN curl -s -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
    && chmod +x wp-cli.phar \
    && mv wp-cli.phar /usr/local/bin/wp

# Check that wp-cli runs, as www-data: the image runs every wp-cli call as www-data and never as root (D503-594).
RUN setpriv --reuid=www-data --regid=www-data --init-groups -- wp --version

# Configure PHP settings for WordPress
RUN { \
    echo 'upload_max_filesize = 100M'; \
    echo 'post_max_size = 100M'; \
    echo 'memory_limit = 512M'; \
} > /usr/local/etc/php/conf.d/wordpress.ini

# Copy the installer scripts (entrypoint + clouve-ops sshd helper/config)
COPY installer /clouve/wordpress/installer
# The signal lines (D503-570): this image ships installer/clouve-signal.sh, so it carries the label thermo's first-party
# rule reads (D503-666; tests/install-gate-lib.test.sh checks it in every Dockerfile whose image ships the file).
LABEL io.clouve.signal=1

# Make the installer scripts executable
RUN chmod +x /clouve/wordpress/installer/*.sh

# Persona pulled at init by Magneto Agent's sidecar-fetcher over clouve-ops SSH.
# The plugin-name subdir (`context/wordpress/`) makes the persona self-identifying
# in the sidecar→Magneto-Agent merge: tar c on /clouve/context/ emits
# ./wordpress/CONTEXT.md.tpl.
COPY context/ /clouve/context/

# clouve-ops sshd hardening drop-in (installer/clouve-ops-sshd.conf is
# part of the COPY above). Lands as a sshd_config.d snippet that the
# system-wide sshd_config Include picks up.
RUN cp /clouve/wordpress/installer/clouve-ops-sshd.conf /etc/ssh/sshd_config.d/clouve-ops.conf

# The stand-in (standin/, the same files in every image that has one; tests/standin.test.sh and
# tests/kit-standin.test.sh): a static page on the app's port while the site is stopped at the install gate or a first
# install runs (design-kit 14.2, d6 m3). A static busybox in /clouve/standin, which no volume covers, serves it as
# nobody through setpriv. The build fails if that busybox's nc can't run a program for each connection, or setpriv is
# missing.
COPY standin /clouve/standin
RUN apt-get update && apt-get install -y --no-install-recommends busybox-static \
    && cp "$(command -v busybox)" /clouve/standin/busybox \
    && rm -rf /var/lib/apt/lists/* \
    && chown -R root:root /clouve/standin \
    && chmod 755 /clouve/standin /clouve/standin/busybox \
    && chmod 644 /clouve/standin/standin.sh /clouve/standin/answer.sh /clouve/standin/page.html.tpl \
    && /clouve/standin/busybox nc --help 2>&1 | grep -c -- '-e PROG' > /dev/null \
    && [ -x /usr/bin/setpriv ]

# Set our custom entrypoint (which runs the original entrypoint's install step, docker-ensure-installed.sh, as www-data)
# We don't rename or modify the original entrypoint - it stays at its original location
ENTRYPOINT ["/clouve/wordpress/installer/entrypoint.sh"]

# Default command (can be overridden)
CMD []

