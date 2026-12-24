# Custom Odoo Docker Image
# Extends the base Odoo image with bundled initialization scripts and automatic setup

FROM odoo:19.0

# Set labels for documentation
LABEL maintainer="Clouve Team"
LABEL description="Custom Odoo image with automatic initialization and database setup"
LABEL version="19.0"

# Switch to root to install packages. The container stays root: the
# entrypoint needs root to give the volumes to odoo, write odoo.conf and start
# the clouve-ops sshd. Odoo itself never runs as root. The entrypoint starts it
# as the odoo user, and /usr/local/bin/odoo (below) does the same for every
# odoo command that root runs later.
USER root

# Install dependencies for database connectivity, health checks, the
# clouve-ops shell channel (openssh-server + sudo) used by the Magneto Agent,
# and tini, which runs as PID 1 (see ENTRYPOINT below). Installing
# openssh-server makes SSH host keys, and they're deleted again here: kept,
# they would ship in the pushed image and every tenant would have the same
# host key. Each container makes its own when its sshd starts (ssh-keygen -A
# in start-clouve-ops-sshd.sh).
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql-client \
    curl \
    netcat-openbsd \
    openssh-server \
    sudo \
    tini \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/ssh/ssh_host_*

# Operator account used by the Magneto Agent container's Claude Code agent for
# shell access into this container. Password is set at runtime by
# /clouve/odoo/installer/start-clouve-ops-sshd.sh from the per-pod
# CLOUVE_OPS_PASSWORD env var (same value on all three services). Passwordless
# sudo: the agent is a DevOps engineer with full root, gated by the safety rules
# in CONTEXT.md.tpl and the Odoo DevOps Skill rather than by sudoers.
RUN useradd --create-home --shell /bin/bash --comment "Clouve operator (Claude Code)" clouve-ops && \
    echo "clouve-ops ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/clouve-ops && \
    chmod 0440 /etc/sudoers.d/clouve-ops

# Create directory for installer scripts
RUN mkdir -p /clouve/odoo/installer

# Copy installer scripts
COPY installer/entrypoint.sh /clouve/odoo/installer/
# The signal lines (D503-570): installer/clouve-signal.sh, which the install gate sources and writes its STOPPED lines with
COPY installer/clouve-signal.sh /clouve/odoo/installer/
# The signal lines (D503-570): this image ships installer/clouve-signal.sh, so it carries the label thermo's first-party
# rule reads (D503-666; tests/install-gate-lib.test.sh checks it in every Dockerfile whose image ships the file).
LABEL io.clouve.signal=1
COPY installer/install.sh /clouve/odoo/installer/
COPY installer/update-config.sh /clouve/odoo/installer/
COPY installer/clouve-ops-sshd.conf /clouve/odoo/installer/
COPY installer/start-clouve-ops-sshd.sh /clouve/odoo/installer/
COPY installer/lib.sh /clouve/odoo/installer/
COPY installer/install-gate.sh installer/install-state.sh /clouve/odoo/installer/

# odoo for root: it drops to the odoo user (setpriv) and execs the real
# /usr/bin/odoo, so `sudo odoo ...` over the clouve-ops channel runs as odoo
# too and leaves no files of root's in /var/lib/odoo.
COPY installer/odoo /usr/local/bin/odoo

# Make installer scripts executable. The build stops if root's PATH or sudo's
# secure_path would find another odoo before /usr/local/bin/odoo. Any user may run
# that script, so it gets its mode here: COPY keeps the build folder's.
RUN chmod +x /clouve/odoo/installer/*.sh \
    && chmod 755 /usr/local/bin/odoo \
    && [ "$(command -v odoo)" = /usr/local/bin/odoo ] \
    && [ "$(sudo sh -c 'command -v odoo')" = /usr/local/bin/odoo ]

# clouve-ops sshd hardening drop-in (the system sshd_config Include picks it up).
RUN cp /clouve/odoo/installer/clouve-ops-sshd.conf /etc/ssh/sshd_config.d/clouve-ops.conf

# Persona pulled at init by the Magneto Agent's sidecar-fetcher over clouve-ops
# SSH. The plugin-name subdir (context/odoo/) makes the persona self-identifying
# in the sidecar->agent merge.
COPY context/ /clouve/context/

# The official image's entrypoint isn't used: it puts --db_host, --db_port,
# --db_user and --db_password on Odoo's command line for each one odoo.conf
# lacks, and any process in the container can read a command line. Our
# entrypoint waits for PostgreSQL itself and starts Odoo with odoo.conf only.
RUN rm -f /entrypoint.sh

# The stand-in (standin/, the same files in every image that has one; tests/standin.test.sh): a static page on the
# app's port while the site is stopped at the install gate or a first install runs (design-kit 14.2, d6 m3). A static
# busybox in /clouve/standin, which no volume covers, serves it as nobody through setpriv. The build fails if that
# busybox's nc can't run a program for each connection, or setpriv is missing. odoo:19.0's SHELL runs bash with
# pipefail, so the help text goes to a grep that reads it all: grep -q would stop at its match and could end busybox
# with SIGPIPE before it had written the rest, failing the build at random (F-21; tests/dockerfile-early-grep.test.sh).
COPY standin /clouve/standin
RUN apt-get update && apt-get install -y --no-install-recommends busybox-static \
    && cp "$(command -v busybox)" /clouve/standin/busybox \
    && rm -rf /var/lib/apt/lists/* \
    && chown -R root:root /clouve/standin \
    && chmod 755 /clouve/standin /clouve/standin/busybox \
    && chmod 644 /clouve/standin/standin.sh /clouve/standin/answer.sh /clouve/standin/page.html.tpl \
    && /clouve/standin/busybox nc --help 2>&1 | grep -c -- '-e PROG' > /dev/null \
    && [ -x /usr/bin/setpriv ]

# tini is PID 1 and runs our entrypoint as root, which ends by exec'ing Odoo
# as the odoo user (setpriv execs too, so Odoo is tini's own child). Odoo never
# reaps a process it didn't start, so while it was PID 1 every finished process
# whose parent had gone stayed a zombie (each clouve-ops SSH session left one).
# tini reaps them and passes signals on to Odoo: docker stop's SIGTERM, and the
# SIGHUP that restarts Odoo in place. The AI Assistant sends it with its skill's
# restart.sh, only when Odoo itself is tini's child: on a start that is stopped
# or installing, the signal ends the start (D503-1346).
ENTRYPOINT ["/usr/bin/tini", "--", "/clouve/odoo/installer/entrypoint.sh"]

# Default command (starts Odoo server)
CMD ["odoo"]

