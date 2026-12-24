FROM php:8.3-apache

ENV GIBBON_VERSION=30.0.01
ENV GIBBON_PATH=gibbon/gibbon-${GIBBON_VERSION}

# Setup server. tini becomes PID 1 at the start (installer/entrypoint.sh; release 5.0.3, D503-134): it keeps the
# container's environment for the AI Assistant, passes the stop signal on and reaps what SSH sessions leave behind.
# Installing openssh-server makes SSH host keys, and they go
# again at the end: kept, they would ship in the pushed image and every tenant
# would share one host key. Each container makes its own at start
# (ssh-keygen -A in start-clouve-ops-sshd.sh).
RUN apt-get update && apt-get -y upgrade && \
    apt-get install -y tini gettext-base locales git default-mysql-client cron \
        openssh-server sudo && \
    echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen && locale-gen && \
    rm -f /etc/ssh/ssh_host_*

# Operator account used by gibbon-magneto-agent's Claude Code agent for shell
# access into this container. The account password is set at runtime by
# /clouve/gibbon/installer/start-clouve-ops-sshd.sh from the per-pod
# CLOUVE_OPS_PASSWORD env var (same value on all three services).
# Passwordless sudo: the agent is a DevOps engineer with full root,
# gated by the safety rules in CLAUDE.md and the Gibbon DevOps Skill
# rather than by sudoers.
RUN useradd --create-home --shell /bin/bash --comment "Clouve operator (Claude Code)" clouve-ops && \
    echo "clouve-ops ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/clouve-ops && \
    chmod 0440 /etc/sudoers.d/clouve-ops

ADD https://github.com/mlocati/docker-php-extension-installer/releases/latest/download/install-php-extensions /usr/local/bin/
RUN chmod +x /usr/local/bin/install-php-extensions && \
    install-php-extensions pdo_mysql gd opcache zip gettext intl

RUN apt-get clean autoclean && \
    apt-get autoremove -y && \
    rm -rfv /var/lib/{apt,dpkg,cache,log}/

RUN a2enmod rewrite &&\
    a2enmod headers

RUN sed -i "s/Options Indexes FollowSymLinks/Options FollowSymLinks/g" /etc/apache2/apache2.conf
RUN echo "ServerTokens Prod\n" >> /etc/apache2/apache2.conf
RUN echo "ServerSignature Off\n" >> /etc/apache2/apache2.conf

RUN echo 'Header set X-Content-Type-Options: "nosniff"' >> /etc/apache2/conf-enabled/security.conf
RUN echo 'Header set X-Frame-Options: "sameorigin"' >> /etc/apache2/conf-enabled/security.conf
RUN echo 'Header set X-XSS-Protection "1; mode=block"' >> /etc/apache2/conf-enabled/security.conf
# clouve/ on the site is Clouve's own state (the installed versions, the libraries' marker and file list), never
# served (tests/php-vendor.test.sh).
RUN printf '<Directory /var/www/html/clouve>\n    Require all denied\n</Directory>\n' > /etc/apache2/conf-available/clouve-state.conf \
    && a2enconf clouve-state

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
RUN printf "expose_php=Off\nupload_max_filesize = 20M\npost_max_size = 20M\nmemory_limit = 512M\nmax_input_vars=8000" >> "$PHP_INI_DIR/php.ini"

WORKDIR /clouve
COPY installer ./gibbon/installer
# The signal lines (D503-570): this image ships installer/clouve-signal.sh, so it carries the label thermo's first-party
# rule reads (D503-666; tests/install-gate-lib.test.sh checks it in every Dockerfile whose image ships the file).
LABEL io.clouve.signal=1
RUN chmod +x ./gibbon/installer/*.sh

# Persona pulled at init by Magneto Agent's sidecar-fetcher over clouve-ops SSH.
# The plugin-name subdir (`context/gibbon/`) makes the persona self-identifying
# in the sidecar→AI-Studio merge: tar c on /clouve/context/ emits ./gibbon/CONTEXT.md.tpl.
COPY context/ /clouve/context/
# COPY keeps the build folder's modes, and in one made under a strict umask only root can read a file. Others than root
# read these two: the site's user runs gibbon-tasks.php, and clouve-ops hands the persona to the agent.
RUN chmod 644 ./gibbon/installer/gibbon-tasks.php /clouve/context/gibbon/CONTEXT.md.tpl \
    && chmod 755 /clouve/context /clouve/context/gibbon

# clouve-ops sshd hardening drop-in (installer/clouve-ops-sshd.conf is
# part of the COPY above). Lands as a sshd_config.d snippet that the
# system-wide sshd_config Include picks up.
RUN cp /clouve/gibbon/installer/clouve-ops-sshd.conf /etc/ssh/sshd_config.d/clouve-ops.conf
ADD https://github.com/GibbonEdu/core/releases/download/v${GIBBON_VERSION}/GibbonEduCore-InstallBundle.tar.gz ./gibbon/installer/

#Extract Gibbon
RUN mkdir -p ./${GIBBON_PATH}
RUN tar -xzf ./gibbon/installer/GibbonEduCore-InstallBundle.tar.gz -C ./${GIBBON_PATH}/
RUN tar -xzf ./gibbon/installer/i18n.tar.gz -C ./${GIBBON_PATH}/
RUN tar -xzf ./gibbon/installer/modules.tar.gz -C ./${GIBBON_PATH}/

# twig/twig and phpoffice/phpspreadsheet: the bundle's 3.11.3 and 1.30.0 have critical advisories. These versions are
# the newest at least 14 days old in Gibbon's own ranges (twig ^3.3, phpspreadsheet ^1.29), and the build checks each
# one's release commit too. One exception, for a security release (AJ, 2026-11-27): twig 3.31.1, out on 2026-11-24, is
# pinned before it is 14 days old. Nine advisories published on 2026-11-23 and 24 (sandbox bypasses and a missing
# autoescape; CVE-2026-133763 to 133772 except 133769, which is twig/html-extra's) affect every twig before it, 3.30.0
# included, and Composer refuses to install an affected version, so no Gibbon image could be built; the pin went to
# 3.31.1. The same again on 2026-12-21 (D503-897): four advisories published at 7:59 AM UTC (CVE-2026-156285 to
# 156288: embed blocks and macros that ignore an enclosing autoescape strategy, two sandbox bypasses) affect every twig
# before 3.32.1, out the same minute, so the pin is 3.32.1, on AJ's 2026-11-27 exception. TWIG_COMMIT is 3.32.1's
# commit, the one the v3.32.1 tag in twigphp/Twig points at (D503-907). phpspreadsheet 1.30.8 (2026-11-07, "Security
# patches") is the newest 1.x at least 14 days old; the 1.x branch gets no more fixes after 1.30.9.
# The bundle's composer.json resolves for PHP 8.0, and twig 3.20 and later need 8.1; this image runs PHP 8.3. The
# bundle's moneyphp/money (Gibbon's payment library) asks for the bcmath extension, which this image has never had;
# Composer is told so, and the update leaves that package as it is. Twig 3.32 doesn't need symfony/polyfill-php81 (PHP
# 8.3 has those functions), so Composer removes it. Upstream's id and file list are recorded first, so that
# refresh-vendor.sh can put the new libraries on sites the bundle installed (tests/php-vendor.test.sh).
ARG TWIG_VERSION=v3.32.1
ARG TWIG_COMMIT=8e37d923b298a6a82023b741ec49db46bf443689
ARG PHPSPREADSHEET_VERSION=1.30.8
ARG PHPSPREADSHEET_COMMIT=8cbf46b81d25f5e8af8b5710b841ec0462c63421
COPY --from=composer:2 /usr/bin/composer /usr/local/bin/composer
RUN cd /clouve/${GIBBON_PATH} \
    && /clouve/gibbon/installer/refresh-vendor.sh --id vendor > /clouve/gibbon/vendor-upstream.id \
    && grep -qE '^[0-9a-f]{64}$' /clouve/gibbon/vendor-upstream.id \
    && /clouve/gibbon/installer/refresh-vendor.sh --sums vendor > /clouve/gibbon/vendor-upstream.sums \
    && test -s /clouve/gibbon/vendor-upstream.sums \
    && export COMPOSER_ALLOW_SUPERUSER=1 \
    && composer config platform.php 8.3 \
    && composer update --no-dev --no-interaction --no-scripts --no-plugins --optimize-autoloader --ignore-platform-req=ext-bcmath \
        --with "twig/twig:${TWIG_VERSION}" --with "phpoffice/phpspreadsheet:${PHPSPREADSHEET_VERSION}" twig/twig phpoffice/phpspreadsheet \
    && php -n -r '$p = []; foreach (json_decode(file_get_contents("vendor/composer/installed.json"), true)["packages"] as $x) \
          $p[$x["name"]] = $x["version"] . "@" . ($x["dist"]["reference"] ?? ""); \
        exit(($p["twig/twig"] ?? "") === getenv("TWIG_VERSION") . "@" . getenv("TWIG_COMMIT") \
          && ($p["phpoffice/phpspreadsheet"] ?? "") === getenv("PHPSPREADSHEET_VERSION") . "@" . getenv("PHPSPREADSHEET_COMMIT") ? 0 : 1);'

# Some lines of Gibbon's own that its scheduled tasks need (installer/gibbon-repairs.sh). The build fails when this
# Gibbon doesn't have them.
RUN /clouve/gibbon/installer/gibbon-repairs.sh --build /clouve/${GIBBON_PATH} /clouve/gibbon/repairs.sums

#Gibbon Settings
RUN echo "" >> ./${GIBBON_PATH}/.htaccess &&  \
    echo "php_value max_input_vars 8000" >> ./${GIBBON_PATH}/.htaccess &&  \
    echo "" >> ./${GIBBON_PATH}/.htaccess
RUN cp ./gibbon/installer/auto.php ./${GIBBON_PATH}/installer/auto.php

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

ENTRYPOINT ["/clouve/gibbon/installer/entrypoint.sh"]
CMD ["apache2-foreground"]