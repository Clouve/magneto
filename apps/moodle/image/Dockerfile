FROM php:8.3-apache

# Moodle version: one pinned build (see PINNED BUILD below). MOODLE_VERSION is the branch, MOODLE_RELEASE the release
# in the download's file name, which also names the folder of the code in the image (/clouve/moodle/moodle-5.3).
ENV MOODLE_VERSION=503
ENV MOODLE_RELEASE=5.3
ENV MOODLE_PATH=moodle/moodle-${MOODLE_RELEASE}

# Setup server and install dependencies. Installing openssh-server makes SSH host keys, and they're deleted again
# here: kept, they would ship in the pushed image and every tenant would have the same host key. Each container makes
# its own when its sshd starts (ssh-keygen -A in start-clouve-ops-sshd.sh); tests/moodle-ssh-host-keys.test.sh checks.
RUN apt-get update && apt-get -y upgrade && \
    apt-get install -y \
    tini \
    gettext-base \
    locales \
    git \
    default-mysql-client \
    libpng-dev \
    libjpeg-dev \
    libfreetype6-dev \
    libicu-dev \
    libxml2-dev \
    libzip-dev \
    libldap2-dev \
    libonig-dev \
    cron \
    unzip \
    openssh-server \
    sudo \
    && echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen && locale-gen \
    && rm -f /etc/ssh/ssh_host_*

# Operator account used by the magneto-agent container's Claude Code agent for shell
# access into this container. The account password is set at runtime by
# /clouve/moodle/installer/start-clouve-ops-sshd.sh from the per-pod
# CLOUVE_OPS_PASSWORD env var (same value on all three services).
# Passwordless sudo: the agent is a DevOps engineer with full root,
# gated by the safety rules in CONTEXT.md.tpl and the Moodle DevOps Skill
# rather than by sudoers.
RUN useradd --create-home --shell /bin/bash --comment "Clouve operator (Claude Code)" clouve-ops && \
    echo "clouve-ops ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/clouve-ops && \
    chmod 0440 /etc/sudoers.d/clouve-ops

# Install Composer (required for Moodle 5.1+ dependencies). Composer 2: build.sh pulls the newest image of this tag at
# every build, and a bare `composer` would take a new major version with no one choosing it.
COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer

# Install PHP extensions required by Moodle. After a change here, make the ready-made database again: Moodle has some of
# its settings only with their extension (ready-db/make.sh; README, "The ready-made database").
ADD https://github.com/mlocati/docker-php-extension-installer/releases/latest/download/install-php-extensions /usr/local/bin/
RUN chmod +x /usr/local/bin/install-php-extensions && \
    install-php-extensions \
    pdo_mysql \
    mysqli \
    gd \
    opcache \
    zip \
    gettext \
    intl \
    soap \
    xmlrpc \
    mbstring \
    exif \
    ldap

# Clean up apt cache
RUN apt-get clean autoclean && \
    apt-get autoremove -y && \
    rm -rfv /var/lib/{apt,dpkg,cache,log}/

# Enable Apache modules
RUN a2enmod rewrite && \
    a2enmod headers && \
    a2enmod ssl

# Apache security hardening
RUN sed -i "s/Options Indexes FollowSymLinks/Options FollowSymLinks/g" /etc/apache2/apache2.conf
RUN echo "ServerTokens Prod\n" >> /etc/apache2/apache2.conf
RUN echo "ServerSignature Off\n" >> /etc/apache2/apache2.conf

RUN echo 'Header set X-Content-Type-Options: "nosniff"' >> /etc/apache2/conf-enabled/security.conf
RUN echo 'Header set X-Frame-Options: "sameorigin"' >> /etc/apache2/conf-enabled/security.conf
RUN echo 'Header set X-XSS-Protection "1; mode=block"' >> /etc/apache2/conf-enabled/security.conf

# PHP configuration for Moodle
RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
RUN printf "expose_php=Off\n\
upload_max_filesize = 100M\n\
post_max_size = 100M\n\
memory_limit = 512M\n\
max_input_vars = 5000\n\
max_execution_time = 300\n\
opcache.enable = 1\n\
opcache.memory_consumption = 128\n\
opcache.max_accelerated_files = 10000\n\
opcache.revalidate_freq = 60\n\
opcache.use_cwd = 1\n\
opcache.validate_timestamps = 1\n\
opcache.save_comments = 1\n\
opcache.enable_file_override = 0\n" >> "$PHP_INI_DIR/php.ini"

# Configure Apache to use /public directory as document root for Moodle 5.1+
# This is the secure deployment model recommended by Moodle 5.1
# The /public directory contains the web-accessible files, while sensitive files remain in parent directory
# Note: SSL proxy configuration ($CFG->sslproxy = true) is added by install.sh for reverse proxy environments
RUN sed -i 's|DocumentRoot /var/www/html|DocumentRoot /var/www/html/public|g' /etc/apache2/sites-available/000-default.conf && \
    sed -i 's|<Directory /var/www/>|<Directory /var/www/html/public/>|g' /etc/apache2/apache2.conf

# Create working directory
WORKDIR /clouve

# Copy installer scripts
COPY installer ./moodle/installer
# The signal lines (D503-570): this image ships installer/clouve-signal.sh, so it carries the label thermo's first-party
# rule reads (D503-666; tests/install-gate-lib.test.sh checks it in every Dockerfile whose image ships the file).
LABEL io.clouve.signal=1

# Make installer scripts executable
RUN chmod +x ./moodle/installer/*.sh

# Persona pulled at init by Magneto Agent's sidecar-fetcher over clouve-ops SSH.
# The plugin-name subdir (`context/moodle/`) makes the persona self-identifying
# in the sidecar→Magneto-Agent merge: tar c on /clouve/context/ emits ./moodle/CONTEXT.md.tpl.
COPY context/ /clouve/context/
# COPY keeps the build folder's modes, and in one made under a strict umask only root can read a file. Others than root
# read these: www-data runs the .php files named here, and clouve-ops hands the persona to the agent.
RUN chmod 644 ./moodle/installer/added-plugins.php ./moodle/installer/finish-install.php \
        ./moodle/installer/gibbon-integration-password.php ./moodle/installer/site-names.php \
        ./moodle/installer/ready-site.php \
        /clouve/context/moodle/CONTEXT.md.tpl \
    && chmod 755 /clouve/context /clouve/context/moodle

# clouve-ops sshd hardening drop-in (installer/clouve-ops-sshd.conf is
# part of the COPY above). Lands as a sshd_config.d snippet that the
# system-wide sshd_config Include picks up.
RUN cp /clouve/moodle/installer/clouve-ops-sshd.conf /etc/ssh/sshd_config.d/clouve-ops.conf

# Note: Cron configuration is done dynamically at runtime in entrypoint.sh
# based on the MOODLE_CRON_INTERVAL environment variable

# Download and extract Moodle.
# PINNED BUILD: Moodle 5.3 (Build: 20261005), $version 2026100500, tag v5.3.0, released on 2026-10-05. The checksum
# is the one download.moodle.org publishes for this numbered release (moodle-5.3.tgz.sha256), so a different file fails
# the build here instead of shipping other code than tenant databases expect. Never pin moodle-latest-503.tgz: that is
# the weekly "5.3+" build, rebuilt every week. To adopt a newer numbered build (5.3.1, ...), set MOODLE_RELEASE to it
# (and MOODLE_VERSION for a new branch) and this checksum, in the same commit; the entrypoint then upgrades every
# site once, because the new $version is higher than the one its volume records.
ADD --checksum=sha256:7e5edf110555956571f40e42acffde0eb23681ebebd212a2fec0fe7d795dd511 \
    https://download.moodle.org/download.php/direct/stable${MOODLE_VERSION}/moodle-${MOODLE_RELEASE}.tgz ./moodle/installer/
RUN tar -xzf ./moodle/installer/moodle-${MOODLE_RELEASE}.tgz -C ./moodle/ && \
    mv ./moodle/moodle ./moodle/moodle-${MOODLE_RELEASE}

# Install Composer dependencies for Moodle 5.1+
# This is required as the Moodle download does not include the vendor directory
# The vendor directory contains third-party PHP libraries managed by Composer
# mtdowling/jmespath.php: Moodle pins 2.8.0, which has a critical advisory. 2.9.2 is the newest at least 14 days old,
# in aws/aws-sdk-php's range (^2.8.0), and the build checks its release commit too. Upstream's id and file list are
# recorded first, so that refresh-vendor.sh can put the new library on sites this Moodle installed
# (tests/php-vendor.test.sh).
ARG JMESPATH_VERSION=2.9.2
ARG JMESPATH_COMMIT=2157c5e50e813ec6a96c1eed3be7f64a20fb32a8
RUN cd ./moodle/moodle-${MOODLE_RELEASE} && \
    composer install --no-dev --classmap-authoritative && \
    /clouve/moodle/installer/refresh-vendor.sh --id vendor > /clouve/moodle/vendor-upstream.id && \
    grep -qE '^[0-9a-f]{64}$' /clouve/moodle/vendor-upstream.id && \
    /clouve/moodle/installer/refresh-vendor.sh --sums vendor > /clouve/moodle/vendor-upstream.sums && \
    test -s /clouve/moodle/vendor-upstream.sums && \
    composer require --no-interaction --no-scripts --update-no-dev --classmap-authoritative "mtdowling/jmespath.php:${JMESPATH_VERSION}" && \
    php -n -r '$p = []; foreach (json_decode(file_get_contents("vendor/composer/installed.json"), true)["packages"] as $x) \
          $p[$x["name"]] = $x["version"] . "@" . ($x["dist"]["reference"] ?? ""); \
        exit(($p["mtdowling/jmespath.php"] ?? "") === getenv("JMESPATH_VERSION") . "@" . getenv("JMESPATH_COMMIT") ? 0 : 1);' && \
    echo "✓ Composer dependencies installed successfully"

# Create moodledata directory with proper permissions
RUN mkdir -p /var/moodledata && \
    chown -R www-data:www-data /var/moodledata && \
    chmod -R 0777 /var/moodledata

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

# Set entrypoint
ENTRYPOINT ["/clouve/moodle/installer/entrypoint.sh"]
CMD ["apache2-foreground"]

