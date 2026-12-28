#!/bin/bash
# The owner's password and CLOUVE_OPS_PASSWORD in the SuiteCRM, LimeSurvey, WordPress, Moodle, Nextcloud, Gibbon and
# ownCloud images (release 5.0.3, D503-6 item 204, D503-134 and D503-139, the design's section 1): tini is PID 1 and keeps the container's whole environment for the AI Assistant, and no
# other process holds either password. Each app is installed for real, with its manifest's settings (each secret a
# random value) and no network: its database image with --network none, the app in the database's network namespace,
# each of the app's volumes new and empty, as on a cluster. The invariants, as the design numbers them:
#   I1  PID 1's environment holds every variable the container was given, the owner's password and
#       CLOUVE_OPS_PASSWORD with their values.
#   I2  From the container's start to the end of a restart, no process of the container's own tree but PID 1 holds the
#       owner's password, CLOUVE_OPS_PASSWORD or one of the other secrets the start unsets (SuiteCRM's
#       CLV_CRM_LINK_SECRET; LimeSurvey's SUITECRM_LINK_CLIENT_SECRET and an older Customer Kit manifest's
#       SUITECRM_ADMIN_PASSWORD and SUITECRM_DB_PASSWORD; each test run gives them made-up values) in its environment (a
#       poller as root reads every process's environment every 50 ms; the design's one exception, tini's child and its
#       forks before they exec, is left out). Once Apache serves, none of them holds a variable whose name says
#       PASSWORD, SECRET or TOKEN, PHP under Apache finds none of the passwords through getenv() or phpinfo(), and no
#       file in /run, /tmp or /var/tmp holds one. Only the start's steps that need the database password hold it (DB_STEPS,
#       D503-1102), except where Apache keeps it (KEPT). The image's www-data helper (sc_as_www, ls_www) passes no password
#       from its caller's environment, and puts none of its caller's values on a command line on the way. LimeSurvey's
#       steps read the database password on stdin only when their environment has none and stdin isn't a terminal
#       (ls_read_db_password), and tool.php writes no config.php without one.
#   I3  No password on any process's command line in that time (the same poller), and none in the container's log.
#       Gibbon and Moodle make a new site from the image's ready-made database or with their own installer (release
#       5.0.6). The run above takes the first way, and one more first install takes the second, with the same poller. The
#       log has to say which way each one went.
#   I4  The owner signs in with the deployment's password, and a wrong one is refused (and Moodle's old default,
#       Admin@123, and ownCloud's, admin). A first start without the owner's password stops with a line that names the
#       variable, and leaves the volume as it found it. Every app has an install gate and waits there instead of
#       ending (D503-665, D503-1222): the STOPPED line, the stand-in's stopped page (Gibbon's, SuiteCRM's and
#       LimeSurvey's with their clouve-ops sshd), and the gate's state folder with its note as the only thing on the
#       volume. An installed site starts without it, as 5.0.2's does (LimeSurvey's too, which 5.0.2's didn't).
#   I5  A stop request (docker stop, the image's stop signal, 30 s grace) ends the container with status 0 within
#       the grace: while it waits for the database, during the install (SuiteCRM and LimeSurvey; the others run their
#       install in the foreground, which a stop request doesn't cut), and once Apache serves. WordPress, Moodle and
#       Nextcloud end within 12 s while they wait for a database that refuses, and for one that takes the connection
#       and never answers. With that silent database, WordPress, Moodle and Nextcloud each log a try that ended within
#       15 s (each try is bounded, so the start never hangs on one: D503-898).
#   I6  No zombies after 40 clouve-ops SSH sessions (not ownCloud, which has no clouve-ops sshd).
#   I7  What the AI Assistant's fetch takes from PID 1 (magneto-agent sidecar-env-fetcher.sh: every variable but
#       _clv_skip_var's names) is the same, name for name and value for value, as on 5.0.2's image, except the
#       changes the design names. Not ownCloud, which has no AI Assistant (its 5.0.2 PID 1 was apachectl, with
#       ownCloud's settings' defaults).
#   I8  WordPress and Nextcloud: every run of PHP that www-data planted, during a restart and a page load, is
#       www-data's (uid 33), in no group of root's, and can't read PID 1's environment: a must-use plugin for
#       WordPress (5.0.2's start runs wp-cli as root), a line at the end of Nextcloud's config.php (the start's repair
#       of the database settings includes it) and in a config/*.config.php of its own (occ and pages include it, and
#       config.php's rewrites leave it). Its record takes a write as root, which a file of www-data's in /tmp doesn't
#       (fs.protected_regular).
#       For Nextcloud the restart also finds what a backup the old container cut off leaves (maintenance mode on, the
#       AI Assistant's marker with no lock on it), so the start's own occ calls that clear it run the line too. And
#       once more on the clone (I10) after www-data turned config.php into a link to a file of root's (one of the
#       image's config samples). Nextcloud's own occ switches a root caller to config.php's owner but keeps root's
#       supplementary groups (switchToConfigFileOwner), and through a link that owner is root, so the start's occ
#       must itself be www-data's (setpriv --init-groups); the record names the groups for that reason.
#   I9  tini is PID 1 and Apache its child, after a first install that served without a restart, and after a
#       restart.
#   I10 Nextcloud: a restart warns of no setting that "is not set" or "could not be read", and a copy whose config.php
#       names another database host (as a clone's does) is put right at its start and serves. WordPress: the
#       wordpress skill's wp.sh command (wp-remote.sh, from ../magneto-skills) still works as clouve-ops.
# The poller writes only kinds of password, process names and argument names, and the test prints only names and
# counts: the passwords reach a container on stdin or in a mode-600 env file, never on a command line.
#
# Usage: bash tests/admin-password.test.sh [--image NAME=REF]... [--old-ref GIT_REF] [APP]...
#   APP is suitecrm, limesurvey, wordpress, moodle, nextcloud, gibbon or owncloud (default: all seven). NAME is an app or
#   its database image (suitecrm-mariadb, limesurvey-mariadb, wordpress-mariadb, moodle-mysql, nextcloud-mariadb,
#   gibbon-mysql, owncloud-mariadb: this checkout's images, built when not given), or the same with -old (5.0.2's images, built from GIT_REF when not given; default e5ddd17, magneto's
#   prod-r501 tag, which 5.0.2 runs). ADMIN_PASSWORD_TEST_PREFIX names this run's containers, volumes and images
#   (default apw-t-<pid>-). Needs Docker and python3 with PyYAML. About 25 minutes for SuiteCRM and LimeSurvey.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# docker_log_caught_up: a log read once Docker has copied everything the container printed so far
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# apache_ready: when Apache serves (PID 1 up to 5.0.2, tini's apache2 child from 5.0.3), and APACHE_PID
# shellcheck source=lib/apache-ready.sh
. "$SCRIPT_DIR/lib/apache-ready.sh"
# sshd_up: a wait for the clouve-ops sshd before the first SSH session
# shellcheck source=lib/sshd-up.sh
. "$SCRIPT_DIR/lib/sshd-up.sh"
PREFIX="${ADMIN_PASSWORD_TEST_PREFIX:-apw-t-$$-}"
OLD_REF=e5ddd17
READY_SECONDS=900
GRACE=30

ALL=(suitecrm limesurvey wordpress moodle nextcloud gibbon owncloud)
declare -A DB_OF=([suitecrm]=suitecrm-mariadb [limesurvey]=limesurvey-mariadb [wordpress]=wordpress-mariadb
  [moodle]=moodle-mysql [nextcloud]=nextcloud-mariadb [gibbon]=gibbon-mysql [owncloud]=owncloud-mariadb)
# WordPress, Moodle and Nextcloud: a first start without the owner's password waits at the install gate (I4, D503-665);
# the others, whose checks differ, are in GATE_WAITS
GATED="wordpress moodle nextcloud"
# The site's address. A new Moodle uses the ready-made database only with an https address.
declare -A ADDRESS=([moodle]="https://localhost")
# What the log of a first install says when it came from the ready-made database, and when the app's own installer made it
# (CLOUVE_READY_DATABASE=off).
declare -A READY_WAY=([moodle]="[clouve-start] Moodle was installed from the ready-made database."
  [gibbon]="[clouve-start] Gibbon was installed from the ready-made database.")
declare -A OWN_WAY=([moodle]="[clouve-start] Moodle was installed by its own installer."
  [gibbon]="[clouve-start] Gibbon was installed by its own installer.")
declare -A PORT=([suitecrm]=80 [limesurvey]=8080 [wordpress]=80 [moodle]=80 [nextcloud]=80 [gibbon]=80 [owncloud]=8080)
# The address that answers 200 once the app serves, from inside the container. WordPress, Moodle and Nextcloud
# answer on their site address's host only (localhost here), and Nextcloud's / is a redirect to its sign-in.
declare -A READY_URL=([suitecrm]="http://127.0.0.1/" [limesurvey]="http://127.0.0.1:8080/" [wordpress]="http://localhost/"
  [moodle]="http://localhost/login/index.php" [nextcloud]="http://localhost/status.php" [gibbon]="http://localhost/"
  [owncloud]="http://localhost:8080/status.php")
# What each start logs at the named points of I5. A start whose install a stop request can't end (WordPress, Moodle and
# Nextcloud run it in the foreground: it ends when the step ends, or at the grace's SIGKILL) has no install line.
declare -A WAIT_LINE=([suitecrm]="waiting for the database" [limesurvey]="waiting for the database"
  [wordpress]="Waiting for database to be ready" [moodle]="Waiting for mysql server"
  [nextcloud]="waiting for the database at" [gibbon]="Waiting for mysql server" [owncloud]="Database not ready yet")
declare -A INSTALL_LINE=([suitecrm]="new install: SuiteCRM" [limesurvey]="new install: copying LimeSurvey"
  [wordpress]="" [moodle]="" [nextcloud]="" [gibbon]="" [owncloud]="")
# How soon a stop request ends the start while it waits for the database (I5): within the grace for SuiteCRM and
# LimeSurvey, whose waits run in the background, and within 12 s for the others, whose each try is bounded (timeout 10).
declare -A WAIT_STOP=([suitecrm]=30 [limesurvey]=30 [wordpress]=12 [moodle]=12 [nextcloud]=12 [gibbon]=12 [owncloud]=12)
# What a start logs when a try that the silent database never answers has ended (I5, D503-898): without the bound on
# each try (timeout 10), the start would wait on its first try for ever and log none of these.
declare -A ENDED_TRY=([suitecrm]="" [limesurvey]="" [wordpress]="Database not ready yet" [moodle]="still waiting for mysql server"
  [nextcloud]="no answer within 10 s" [gibbon]="" [owncloud]="")
# I7's named changes: names whose projection may differ from 5.0.2's (section 1, "What PID 1's environment holds").
# CLOUVE_OPS_PASSWORD is skipped by the fetch, so it never shows here. Nextcloud's start no longer exports its marker.
# Moodle's and Gibbon's TIMESTAMP is the time its start began, so it differs between any two starts. ownCloud has no
# AI Assistant, and no I7.
declare -A I7_NAMED=([suitecrm]="" [limesurvey]="" [wordpress]="" [moodle]="TIMESTAMP" [nextcloud]="CLV_NC_ENTRYPOINT_REEXEC"
  [gibbon]="TIMESTAMP" [owncloud]="")
# The images with no clouve-ops sshd (no I6) and no AI Assistant (no I7): ownCloud (ASK-29).
declare -A NO_AGENT=([owncloud]=1)
# The images whose first start without the owner's password stops at the install gate and waits (D503-665, D503-1222),
# with the state folder on the volume that holds the gate's note.
declare -A GATE_WAITS=([gibbon]=.clouve-state [owncloud]=.clouve-state [suitecrm]=tmp/clouve-backup [limesurvey]=clouve)
# I1's named changes: what a start takes out of PID 1's environment when it cleans it before the exec into tini
# (section 1, step 1): WordPress's WORDPRESS_DEBUG when it says off, as the manifest's 'false' does. 5.0.2's PID 1
# lacked it too (I7).
declare -A CLEANED=([suitecrm]="" [limesurvey]="" [wordpress]="WORDPRESS_DEBUG" [moodle]="" [nextcloud]="" [gibbon]=""
  [owncloud]="")
# The other secrets each start unsets, given made-up values (I2).
declare -A EXTRA_SECRETS=([suitecrm]="CLV_CRM_LINK_SECRET"
  [limesurvey]="SUITECRM_LINK_CLIENT_SECRET SUITECRM_ADMIN_PASSWORD SUITECRM_DB_PASSWORD" [wordpress]="" [moodle]="GIBBON_DB_PASSWORD"
  [nextcloud]="" [gibbon]="" [owncloud]="")
# The secret-named variables a row of section 1 keeps in Apache's environment: WordPress's wp-config.php reads its
# database password with getenv_docker() at every request, and ownCloud's config template OWNCLOUD_DB_PASSWORD.
declare -A KEPT=([suitecrm]="" [limesurvey]="" [wordpress]="WORDPRESS_DB_PASSWORD" [moodle]="" [nextcloud]=""
  [gibbon]="" [owncloud]="OWNCLOUD_DB_PASSWORD")
# Settings the image's own start exports in every process, with a name like a secret's and a value that isn't one
# (NAME=VALUE, upstream ownCloud's defaults in /etc/entrypoint.d). secret_names leaves such a name out only while every
# process but PID 1 that has it holds exactly this value.
declare -A DEFAULTS=([owncloud]="OWNCLOUD_SECRET= OWNCLOUD_REDIS_PASSWORD= OWNCLOUD_OBJECTSTORE_SECRET=
  OWNCLOUD_MAIL_SMTP_PASSWORD= OWNCLOUD_TOKEN_AUTH_ENFORCED= OWNCLOUD_LOST_PASSWORD_LINK= APACHE_SERVER_TOKENS=Prod")
# Each image's www-data helper: the lib that defines it, and its name.
declare -A WWW_HELPER=([suitecrm]="/clouve/suitecrm/installer/lib.sh sc_as_www"
  [limesurvey]="/clouve/limesurvey/installer/lib.sh ls_www" [wordpress]="/clouve/wordpress/installer/lib.sh wp_www"
  [moodle]="/clouve/moodle/installer/site-user.sh as_site_user" [nextcloud]="/clouve/nextcloud/installer/lib.sh nc_www"
  [gibbon]="/clouve/gibbon/installer/site-user.sh as_site_user" [owncloud]="/clouve/app/installer/occ-install.sh oc_www")
# The settings the www-data steps read from their environment, which the helper must still pass: SuiteCRM's
# install-args.php and settings.php; LimeSurvey's tool.php, console-install.php, ClouveCommand, the plugin's and the
# demo survey's scripts, and ls_load_dump's one call (MYSQL_PWD, MYSQL_TCP_PORT). The passwords among what they read
# come on stdin instead.
declare -A WWW_NAMES=([suitecrm]="DATABASE_HOST DATABASE_PORT DATABASE_NAME DATABASE_USER SUITECRM_URL
  SUITECRM_ADMIN_USER CLV_SC_DEMO_DATA"
  [limesurvey]="LS_ROOT DB_TYPE DB_HOST DB_PORT DB_NAME DB_USERNAME DB_TABLE_PREFIX DB_MYSQL_ENGINE DB_CHARSET DB_SOCK
  BASE_URL PUBLIC_URL HOST_INFO URL_FORMAT SHOW_SCRIPT_NAME TABLE_SESSION DEBUG DEBUG_SQL ENCRYPT_KEYPAIR
  ENCRYPT_SECRET_BOX_KEY ADMIN_USER ADMIN_NAME ADMIN_EMAIL DEMO_DATA_SOURCE DEMO_DATA_LANG ENABLE_SUITECRM_INTEGRATION
  SUITECRM_URL CLV_LS_TEST_PAUSE MYSQL_PWD MYSQL_TCP_PORT"
  [wordpress]="WORDPRESS_DB_HOST WORDPRESS_DB_USER WORDPRESS_DB_PASSWORD WORDPRESS_DB_NAME WORDPRESS_DB_CHARSET
  WORDPRESS_DB_COLLATE WORDPRESS_TABLE_PREFIX WORDPRESS_DEBUG WORDPRESS_CONFIG_EXTRA WORDPRESS_AUTH_KEY
  WORDPRESS_SECURE_AUTH_KEY WORDPRESS_LOGGED_IN_KEY WORDPRESS_NONCE_KEY WORDPRESS_AUTH_SALT WORDPRESS_SECURE_AUTH_SALT
  WORDPRESS_LOGGED_IN_SALT WORDPRESS_NONCE_SALT"
  [moodle]="DB_HOST DB_NAME DB_USER MOODLE_URL MOODLE_SITE_NAME MOODLE_SHORTNAME MOODLE_FULLNAME MOODLE_EMAIL
  MOODLE_USERNAME MOODLE_LOG_LEVEL MOODLE_INSTALL_PATH MOODLEDATA_PATH"
  [nextcloud]="NEXTCLOUD_DB_HOST NEXTCLOUD_DB_NAME NEXTCLOUD_DB_USER NEXTCLOUD_URL NEXTCLOUD_ADMIN_USER
  NEXTCLOUD_ADMIN_EMAIL NEXTCLOUD_DATA_DIR"
  [gibbon]="DB_HOST DB_NAME DB_USER DEMO_DATA GIBBON_TITLE GIBBON_FIRSTNAME GIBBON_LASTNAME GIBBON_EMAIL GIBBON_USERNAME
  GIBBON_URL GIBBON_SYSTEM_NAME GIBBON_ORGANISATION_NAME GIBBON_ORGANISATION_INITIALS GIBBON_INSTALL_TYPE GIBBON_TIMEZONE
  GIBBON_COUNTRY GIBBON_CURRENCY"
  [owncloud]="OWNCLOUD_VOLUME_FILES OWNCLOUD_DB_TYPE OWNCLOUD_DB_NAME OWNCLOUD_DB_USERNAME OWNCLOUD_DB_HOST
  OWNCLOUD_DB_PREFIX OWNCLOUD_ADMIN_USERNAME OWNCLOUD_DB_PASSWORD OWNCLOUD_DOMAIN OWNCLOUD_TRUSTED_DOMAINS")
# Every secret the helper check gives the caller (each a made-up value); a name in the app's WWW_NAMES is a setting
# there instead.
SECRET_NAMES="A_PASSWORD DATABASE_PASSWORD DB_PASSWORD CLOUVE_OPS_PASSWORD CLV_CRM_LINK_SECRET SUITECRM_ADMIN_PASSWORD
  SUITECRM_LINK_CLIENT_SECRET SUITECRM_DB_PASSWORD ADMIN_PASSWORD WORDPRESS_ADMIN_PASSWORD WORDPRESS_DB_PASSWORD
  MOODLE_PASSWORD GIBBON_DB_PASSWORD NEXTCLOUD_ADMIN_PASSWORD NEXTCLOUD_DB_PASSWORD MYSQL_PASSWORD MYSQL_ROOT_PASSWORD
  GIBBON_PASSWORD OWNCLOUD_ADMIN_PASSWORD OWNCLOUD_DB_PASSWORD"
declare -A IMAGE=()

usage() {
  sed -n 's/^# \{0,1\}//; /^Usage:/,/About 25 minutes/p' "${BASH_SOURCE[0]}" >&2
  exit 2
}
APPS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == ?*=?* ]] || usage
      case "${2%%=*}" in
        suitecrm|suitecrm-mariadb|limesurvey|limesurvey-mariadb|wordpress|wordpress-mariadb|moodle|moodle-mysql) ;;
        nextcloud|nextcloud-mariadb|gibbon|gibbon-mysql|owncloud|owncloud-mariadb) ;;
        suitecrm-old|suitecrm-mariadb-old|limesurvey-old|limesurvey-mariadb-old|wordpress-old|wordpress-mariadb-old) ;;
        moodle-old|moodle-mysql-old|nextcloud-old|nextcloud-mariadb-old) ;;
        gibbon-old|gibbon-mysql-old|owncloud-old|owncloud-mariadb-old) ;;
        *) usage ;;
      esac
      IMAGE[${2%%=*}]="${2#*=}"
      shift
      ;;
    --old-ref) [ -n "${2:-}" ] || usage; OLD_REF="$2"; shift ;;
    suitecrm|limesurvey|wordpress|moodle|nextcloud|gibbon|owncloud) APPS+=("$1") ;;
    *) usage ;;
  esac
  shift
done
[ "${#APPS[@]}" -gt 0 ] || APPS=("${ALL[@]}")

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
RESET=$'\033[0m'
FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$RESET" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$RESET" "$1"; FAILED=1; }
assert_eq() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; fi
}
note() { printf '       %s\n' "$1"; }
# prefixed TEXT: each line of stdin, after TEXT.
prefixed() { local l; while IFS= read -r l; do printf '%s%s\n' "$1" "$l"; done; }

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi

WORK="$(mktemp -d)"
chmod 700 "$WORK"
BUILT=()
remove_test_things() {
  local name
  while IFS= read -r name; do
    case "$name" in "$PREFIX"*) docker rm -f -v "$name" >/dev/null 2>&1 ;; esac
  done < <(docker ps -a --format '{{.Names}}' 2>/dev/null)
  while IFS= read -r name; do
    case "$name" in "$PREFIX"*) docker volume rm -f "$name" >/dev/null 2>&1 ;; esac
  done < <(docker volume ls -q 2>/dev/null)
}
# shellcheck disable=SC2329  # the EXIT trap runs it
cleanup() {
  local image
  remove_test_things
  for image in "${BUILT[@]}"; do docker rmi -f "$image" >/dev/null 2>&1; done
  rm -rf "${WORK:?}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
remove_test_things

# context NAME: the image's build folder, relative to the repo.
context() {
  local base="${1%-old}"
  case "$base" in
    suitecrm) echo apps/suitecrm/image ;;
    suitecrm-mariadb) echo apps/suitecrm/image/mariadb ;;
    limesurvey) echo apps/limesurvey/image ;;
    limesurvey-mariadb) echo apps/limesurvey/image/mariadb ;;
    wordpress) echo apps/wordpress/image ;;
    wordpress-mariadb) echo apps/wordpress/image/mariadb ;;
    moodle) echo apps/moodle/image ;;
    moodle-mysql) echo apps/moodle/image/mysql ;;
    nextcloud) echo apps/nextcloud/image ;;
    nextcloud-mariadb) echo apps/nextcloud/image/mariadb ;;
    gibbon) echo apps/gibbon/image ;;
    gibbon-mysql) echo apps/gibbon/image/mysql ;;
    owncloud) echo apps/owncloud/image ;;
    owncloud-mariadb) echo apps/owncloud/image/mariadb ;;
  esac
}
# image_for NAME: builds NAME (from this checkout, or from OLD_REF for a -old name) unless --image gave it.
image_for() {
  local name="$1" dir log
  if [ -z "${IMAGE[$name]:-}" ]; then
    IMAGE[$name]="clouve-test/$name:${PREFIX}apw"
    dir="$REPO_DIR/$(context "$name")"
    if [[ "$name" == *-old ]]; then
      dir="$WORK/src-$name"
      mkdir -p "$dir"
      git -C "$REPO_DIR" archive "$OLD_REF" "$(context "$name")" |
        tar -x -C "$dir" --strip-components="$(context "$name" | tr '/' '\n' | wc -l)" || return 1
    fi
    if log="$(docker build -t "${IMAGE[$name]}" "$dir" 2>&1)"; then
      BUILT+=("${IMAGE[$name]}")
    else
      printf '%s\n' "$log" | tail -n 15 | sed 's/^/       /'
      return 1
    fi
  fi
  docker image inspect "${IMAGE[$name]}" >/dev/null 2>&1
}

# env_files APP: from the app's clv-docker-compose.yml, $WORK/APP.app.env and $WORK/APP.db.env (mode 600) and
# $WORK/APP.want (mode 600: "owner=", "db=" and "ops=" lines, the poller's input). Prints "user=<admin login>" (the
# value of the app's applicationUsername variable whose name ends in _USER, or _USERNAME as Moodle's does: SuiteCRM
# signs in with it as given),
# "owner=<VAR>", "db=<VAR>" (the app's database password variable) and "vol=<path>" per volume of the app.
env_files() {
  python3 -I - "$REPO_DIR/apps/$1/clv-docker-compose.yml" "$WORK/$1" "${ADDRESS[$1]:-http://localhost}" <<'PY'
import os, secrets, sys
import yaml
manifest, out, address = sys.argv[1:4]
doc = yaml.safe_load(open(manifest))
fills = {"{org.name}": "Test Org", "{user.firstName}": "Test", "{user.lastName}": "User",
         "{user.userEmail}": "admin@example.test"}
made, want = {}, []
def secret(original, admin=False):
    if original not in made:
        made[original] = ("Aa1!-" if admin else "pw-") + secrets.token_hex(10)
    return made[original]
app = db = None
for name, svc in doc["services"].items():
    purpose = ((svc.get("x-clouve-metadata") or {}).get("purpose") or "")
    if purpose == "Database": db = svc
    elif app is None: app = svc
for svc, suffix in ((app, "app"), (db, "db")):
    types = svc.get("x-clouve-environment-types") or {}
    lines = []
    for var, value in (svc.get("environment") or {}).items():
        value, kind = str(value), types.get(var, "static")
        if kind == "secret":
            value = secret(value)
            if suffix == "app" and "PASSWORD" in var:
                print("db=%s" % var); want.append("db=" + value)
        elif kind == "applicationPassword":
            value = secret(value, admin=True); print("owner=%s" % var); want.append("owner=" + value)
        elif kind == "containerReference": value = "127.0.0.1"
        elif kind == "applicationUrl": value = address
        elif kind == "applicationHost": value = "localhost"
        else:
            for k, v in fills.items(): value = value.replace(k, v)
        if kind == "applicationUsername" and var.endswith(("_USER", "_USERNAME")): print("user=%s" % value)
        if "\n" in value: sys.exit("a value with a line break can't go in an env file")
        lines.append("%s=%s" % (var, value))
    if suffix == "app":
        for v in svc.get("volumes") or []:
            print("vol=%s" % str(v).split(":", 1)[1])
    path = "%s.%s.env" % (out, suffix)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, ("\n".join(lines) + "\n").encode()); os.close(fd)
fd = os.open(out + ".want", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, ("\n".join(want) + "\n").encode()); os.close(fd)
PY
}
rand() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }

# db_sql DB QUERY: a query's rows, as root in the database container (the password from its own environment).
db_sql() {
  # shellcheck disable=SC2016  # the script is for the sh in the container
  docker exec "$1" sh -c 'c=mariadb; command -v mariadb >/dev/null 2>&1 || c=mysql
    MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$c" -uroot -N -B -e "$1"' _ "$2" 2>/dev/null
}
# start_db NAME IMAGE ENV: a database container with no network. 0 once it answers.
start_db() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --pull=never --name "$1" --network none --env-file "$3" \
    "$2" >/dev/null || return 1
  local i
  for ((i = 0; i < 120; i++)); do
    [ "$(db_sql "$1" "SELECT 1")" = 1 ] && return 0
    sleep 1
  done
  return 1
}
# volumes APP TAG: --mount options for the app's volumes, each new and empty (no copy of the image's files), named
# <prefix><app>-<tag>-<n>.
volumes() {
  local n=0 v
  for v in "${VOLS[@]}"; do
    n=$((n + 1))
    printf -- '--mount\ntype=volume,src=%s%s-%s-%s,dst=%s,volume-nocopy\n' "$PREFIX" "$1" "$2" "$n" "$v"
  done
}
# start_app NAME IMAGE ENV DB TAG [MORE docker run OPTIONS...]: the app in DB's network namespace, with its volumes.
start_app() {
  local name="$1" image="$2" env="$3" db="$4" tag="$5" mounts
  shift 5
  mapfile -t mounts < <(volumes "$APP" "$tag")
  local net=(--network none)
  [ -z "$db" ] || net=(--network "container:$db")
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --pull=never --name "$name" "${net[@]}" \
    --env-file "$env" -e "CLOUVE_OPS_PASSWORD=$OPS_PW" "${mounts[@]}" "$@" "$image" >/dev/null
}
# serves CONTAINER SECONDS: 0 once Apache serves and GET / answers 200 from Apache (not the stand-in).
serves() {
  local end=$((SECONDS + $2)) h
  while [ "$SECONDS" -lt "$end" ]; do
    if apache_ready "$1"; then
      h="$(docker exec "$1" curl -s -o /dev/null -D - -w '%{http_code}' "${READY_URL[$APP]}" 2>/dev/null |
        tr -d '\r')"
      if [[ "$h" == *200 ]] && ! grep -qi '^X-Clouve-Standin' <<< "$h"; then return 0; fi
    fi
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || return 1
    sleep 3
  done
  return 1
}
# wait_log CONTAINER TEXT SECONDS: 0 once the log holds TEXT.
wait_log() {
  local end=$((SECONDS + $3))
  while [ "$SECONDS" -lt "$end" ]; do
    # docker logs: read again until the line is there
    grep -qF -- "$2" < <(docker logs "$1" 2>&1) && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || return 1
    sleep 1
  done
  return 1
}
# poller_start CONTAINER: copies the poller in and starts it as root, the passwords on its stdin.
poller_start() {
  docker exec -i -u 0 "$1" sh -c 'cat > /tmp/kit-apw-poll.php && rm -f /tmp/kit-apw.stop' \
    < "$SCRIPT_DIR/lib/admin-password-poll.php" 2>/dev/null || return 1
  docker exec --privileged -i -u 0 "$1" php /tmp/kit-apw-poll.php poll /tmp/kit-apw.out < "$WORK/$APP.want" >/dev/null 2>&1 &
  POLLER=$!
}
# poller_stop CONTAINER FILE: stops the poller and appends what it found to FILE.
poller_stop() {
  docker exec -u 0 "$1" touch /tmp/kit-apw.stop 2>/dev/null
  # One that died on the way would have found nothing.
  wait "$POLLER" 2>/dev/null || fail "the poller looked at every process until it was stopped"
  docker exec -u 0 "$1" sh -c 'cat /tmp/kit-apw.out 2>/dev/null; rm -f /tmp/kit-apw.out' >> "$2" 2>/dev/null
}
# The start's steps that may hold the database password in their environment (D503-1102): each needs it for its own
# call, and so may what that step starts. Anything else that holds it fails the run: the entrypoint keeps it in a shell
# variable it never exports, so the clouve-ops sshd, the stand-in and every other step start without it. Names as
# /proc/PID/comm has them, at most 15 characters. An app whose KEPT names its database password isn't judged: Apache and
# every step have it by design. SuiteCRM's steps read it on stdin, and Nextcloud's one step that holds it is the design's
# exception below.
declare -A DB_STEPS=([suitecrm]="" [limesurvey]="mariadb mariadb-dump" [moodle]="mysql mysqldump update-config.s upgrade.sh"
  [nextcloud]="" [gibbon]="mysql school-year.sh update-config.s")
# judge_log LABEL: I3 from the container's whole log (DOCKER_LOG).
judge_log() {
  local l leaked=0
  while IFS= read -r l; do
    [ -n "${l#*=}" ] && grep -qF -- "${l#*=}" <<< "$DOCKER_LOG" && leaked=$((leaked + 1))
  done < "$WORK/$APP.want"
  assert_eq "$1 holds none of the passwords (I3)" "0" "$leaked"
}
# judge_way WAY OTHER: the log says once that the first install went WAY, and never OTHER.
judge_way() {
  assert_eq "the first install went the way it had to: ${1#*] }" "1 0" "$(grep -cF -- "$1" <<< "$DOCKER_LOG") $(grep -cF -- "$2" <<< "$DOCKER_LOG")"
}
# judge_poll FILE LABEL: I2 and I3 from the poller's findings.
judge_poll() {
  local owner cmd db step others ended unread
  unread="$(grep -E '^unread ' "$1")"
  if [ -z "$unread" ]; then
    pass "$2: the poller could read every process it found alive (D506-124)"
  else
    fail "$2: the poller could read every process it found alive (D506-124)"
    prefixed '       not read: ' <<< "$(cut -d' ' -f3- <<< "$unread" | sort -u | head -n 12)"
  fi
  owner="$(grep -E '^env (owner|ops|extra) ' "$1")"
  cmd="$(grep -E '^cmd ' "$1")"
  db="$(grep -E '^env db ' "$1" | cut -d' ' -f4-6 | sort -u | paste -sd ',' -)"
  if [ -z "$owner" ]; then
    pass "$2: no process but PID 1 held the owner's password, CLOUVE_OPS_PASSWORD or another unset secret (I2)"
  else
    fail "$2: no process but PID 1 held the owner's password, CLOUVE_OPS_PASSWORD or another unset secret (I2)"
    prefixed '       held: ' <<< "$(cut -d' ' -f2- <<< "$owner" | sort -u | head -n 12)"
  fi
  if [ -z "$cmd" ]; then
    pass "$2: no password on a command line (I3)"
  else
    fail "$2: no password on a command line (I3)"
    prefixed '       on: ' <<< "$(cut -d' ' -f2- <<< "$cmd" | sort -u | head -n 12)"
  fi
  [ -z "$db" ] || note "start steps that held the database password: $db"
  if [ -n "${KEPT[$APP]}" ]; then
    note "every step may hold the database password: the site reads it from Apache's environment (${KEPT[$APP]})"
  else
    # The finding's last field is the process's name and those above it; a step on DB_STEPS among them allows it. One that
    # had ended before its name could be read ("?") is counted, not judged: what it was isn't known.
    others="$(grep -E '^env db ' "$1" | awk -v allowed="${DB_STEPS[$APP]}" '
      BEGIN { n = split(allowed, a, " "); for (i = 1; i <= n; i++) ok[a[i]] = 1 }
      $NF ~ /^[?]/ { next }
      { m = split($NF, c, /[,>]/); for (i = 1; i <= m; i++) if (c[i] in ok) next; print $NF }' | sort -u)"
    ended="$(grep -cE '^env db .* [?][^ ]*$' "$1")"
    [ "$ended" = 0 ] || note "$ended of them had ended before their names could be read"
    if [ -z "$others" ]; then
      pass "$2: only the steps that need the database password held it (${DB_STEPS[$APP]:-none}; D503-1102)"
    else
      fail "$2: only the steps that need the database password held it (${DB_STEPS[$APP]:-none}; D503-1102)"
      prefixed '       held: ' <<< "$(head -n 12 <<< "$others")"
    fi
  fi
  # The design's one named exception (section 1, step 3): Nextcloud's first-install step and its helpers.
  step="$(grep -E '^step ' "$1" | cut -d' ' -f2,4 | tr ' ' ':' | sort -u | paste -sd ',' -)"
  if [ -n "$step" ] && [ "$APP" != nextcloud ]; then
    fail "$2: only Nextcloud has a first-install step that holds a password (I2)"
    prefixed '       held: ' <<< "$step"
  elif [ -n "$step" ]; then
    note "Nextcloud's first-install step and its helpers held: $step"
  fi
}
# projection CONTAINER FILE: what the AI Assistant's fetch takes from PID 1, "NAME <sha256 of the value>" per line,
# sorted (the skip rule is magneto-agent sidecar-env-fetcher.sh's _clv_skip_var).
projection() {
  # shellcheck disable=SC2016  # the script is for the bash in the container
  docker exec -u 0 "$1" bash -c '
    while IFS= read -r -d "" e; do
      k="${e%%=*}"; v=""; [[ "$e" == *=* ]] && v="${e#*=}"
      case "$k" in
        PATH|PWD|OLDPWD|SHLVL|HOME|USER|LOGNAME|MAIL|TERM|SHELL|HOSTNAME|HOSTTYPE|MACHTYPE|OSTYPE|IFS) continue ;;
        BASH|BASH_*|COLUMNS|LINES|OPTIND|RANDOM|SECONDS|UID|EUID|PPID|GROUPS|FUNCNAME|_) continue ;;
        KUBERNETES_*|*_PORT|*_SERVICE_*|*_TCP_*) continue ;;
        CLOUVE_OPS_PASSWORD|MAGNETO_AGENT_*|CLV_SIDECAR_HOSTS|CLV_SIDECAR_NAMESPACES) continue ;;
      esac
      [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
      printf "%s %s\n" "$k" "$(printf %s "$v" | sha256sum | cut -c1-64)"
    done < /proc/1/environ | LC_ALL=C sort' > "$2" 2>/dev/null
}
# secret_names CONTAINER: "COMM:NAME" for each variable named for a password, secret or token in a process but PID 1
# (the poller's names mode), leaving out the row's Kept names and the DEFAULTS that hold their value; joined by commas.
secret_names() {
  local d skip="${KEPT[$APP]}"
  for d in ${DEFAULTS[$APP]:-}; do
    # shellcheck disable=SC2016  # the script is for the sh in the container; it prints a count, never a value
    [ "$(docker exec --privileged -u 0 "$1" sh -c 'for p in /proc/[0-9]*; do
        [ "$p" = /proc/1 ] || tr "\0" "\n" 2>/dev/null < "$p/environ"
      done 2>/dev/null | grep "^${1%%=*}=" | grep -cvxF -- "$1"' _ "$d")" != 0 ] || skip+=" ${d%%=*}"
  done
  { docker exec --privileged -i -u 0 "$1" sh -c 'cat > /tmp/kit-apw-poll.php && php /tmp/kit-apw-poll.php names' \
    < "$SCRIPT_DIR/lib/admin-password-poll.php" 2>/dev/null || echo "0 poller (failed)"; } |
    awk -v kept=" $skip " 'index(kept, " " $3 " ") == 0 {print $2 ":" $3}' | sort -u | paste -sd ',' -
}
# zombies CONTAINER: how many processes in the container are zombies.
zombies() {
  # shellcheck disable=SC2016  # the script is for the sh in the container
  docker exec "$1" sh -c 'n=0; for s in /proc/[0-9]*/stat; do read -r l < "$s" 2>/dev/null || continue
    r=${l##*) }; [ "${r%% *}" = Z ] && n=$((n + 1)); done; echo $n' 2>/dev/null
}
# stop_ends CONTAINER LABEL [LIMIT]: docker stop with the grace, then the container's status and how long the stop
# took, which must be under LIMIT seconds (default: the grace).
stop_ends() {
  local start code end took limit="${3:-$GRACE}"
  start="$(date +%s%N)"
  docker stop -t "$GRACE" "$1" >/dev/null 2>&1
  # The end is Docker's FinishedAt: on a busy machine docker stop returned 15 s after it (D506-122).
  read -r code end < <(docker inspect -f '{{.State.ExitCode}} {{.State.FinishedAt}}' "$1" 2>/dev/null)
  took=$(($(date -d "${end:-none}" +%s%N 2>/dev/null) - start))
  if [ "$took" -lt 0 ]; then
    fail "$2: a stop request ends it with status 0 within $limit s (Docker names no end after the request: \"$end\") (I5)"
  elif [ "$code" = 0 ] && [ "$took" -lt "$((limit * 1000000000))" ]; then
    pass "$2: a stop request ends it with status 0 within $limit s ($((took / 1000000)) ms) (I5)"
  else
    fail "$2: a stop request ends it with status 0 within $limit s (status $code after $((took / 1000000)) ms) (I5)"
  fi
}
# hung_try CONTAINER: 0 once a connection to port 3306 is open in CONTAINER's network namespace (the start is inside a
# try that the database never answers), within 60 s. /proc/net/tcp: remote port 0CEA, state 01 (established).
hung_try() {
  local i
  for ((i = 0; i < 120; i++)); do
    # shellcheck disable=SC2016  # the script is for the sh in the container
    docker exec "$1" sh -c 'grep -qiE "^ *[0-9]+: [0-9A-F]+:[0-9A-F]+ [0-9A-F]+:0CEA 01 " /proc/net/tcp' 2>/dev/null &&
      return 0
    sleep 0.5
  done
  return 1
}
# silent_db NAME: a stand-in database in a container of its own with no network: it takes connections on 3306 and never
# answers them (the app's image's PHP keeps each one open). 0 once it listens.
silent_db() {
  # shellcheck disable=SC2016  # PHP code
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --pull=never --name "$1" --network none --entrypoint php \
    "${IMAGE[$APP]}" -r '$s = stream_socket_server("tcp://127.0.0.1:3306"); $k = [];
      while ($c = @stream_socket_accept($s, -1)) { $k[] = $c; }' >/dev/null || return 1
  local i
  for ((i = 0; i < 30; i++)); do
    docker exec "$1" php -r 'exit(@fsockopen("127.0.0.1", 3306) ? 0 : 1);' 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

# The helper check's script, for the bash in an app image: it sources the lib, gives every name in WWW_NAMES a
# made-up setting and every other name in SECRET_NAMES a made-up secret, and runs the helper on env, with shims for
# env, setpriv, runuser, su and sudo first on PATH that record their arguments. It prints what env printed, then
# "KIT-ARGV <n>": how many of the recorded command lines hold one of the made-up values.
HELPER_CHECK=$(cat <<'SH'
. "$1" >/dev/null 2>&1 || exit 9
helper=$2 secrets=$3
shift 3
for n in "$@"; do export "$n=kit-v-$n"; done
for n in $secrets; do case " $* " in *" $n "*) ;; *) export "$n=kit-secret-$n" ;; esac; done
shim=$(mktemp -d) && chmod 755 "$shim" && : > "$shim/argv" && chmod 666 "$shim/argv"
for c in env setpriv runuser su sudo; do
  r=$(command -v "$c") || continue
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> %s/argv\nexec %s "$@"\n' "$shim" "$r" > "$shim/$c"
  chmod 755 "$shim/$c"
done
PATH="$shim:$PATH" "$helper" env 2>/dev/null
echo "KIT-ARGV $(grep -c -e kit-v- -e kit-secret- "$shim/argv")"
SH
)

for APP in "${APPS[@]}"; do
  echo
  echo "$APP"
  DB_IMAGE="${DB_OF[$APP]}"
  if ! image_for "$DB_IMAGE" || ! image_for "$APP"; then fail "$APP: the images build or are on this machine"; continue; fi
  info="$(env_files "$APP")" || { fail "$APP: the settings can be read from the manifest"; continue; }
  OWNER_VAR="$(sed -n 's/^owner=//p' <<< "$info" | head -n 1)"
  ADMIN_USER="$(sed -n 's/^user=//p' <<< "$info" | head -n 1)"
  mapfile -t VOLS < <(sed -n 's/^vol=//p' <<< "$info")
  # ownCloud's manifest turns on Redis, its cache, in a container of its own that this test doesn't run.
  [ "$APP" != owncloud ] || sed -i 's/^OWNCLOUD_REDIS_ENABLED=.*/OWNCLOUD_REDIS_ENABLED=false/' "$WORK/$APP.app.env"
  OPS_PW="$(rand)"
  printf 'ops=%s\n' "$OPS_PW" >> "$WORK/$APP.want"
  OWNER_PW="$(sed -n 's/^owner=//p' "$WORK/$APP.want")"
  D="$PREFIX$APP-db" A="$PREFIX$APP" hash=""
  for v in ${EXTRA_SECRETS[$APP]}; do
    o="$(rand)"
    printf '%s=pw-%s\n' "$v" "$o" >> "$WORK/$APP.app.env"
    printf 'extra=pw-%s\n' "$o" >> "$WORK/$APP.want"
  done

  echo " I2: the www-data helper passes no password from its caller's environment, and puts no value on a command line"
  read -r lib helper <<< "${WWW_HELPER[$APP]}"
  # shellcheck disable=SC2086  # the names are words
  # CLOUVE_OCC_INSTALL_LIB=1: ownCloud's occ-install.sh, sourced, only defines its helper.
  seen="$(docker run --rm --pull=never --network none ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -e CLOUVE_OCC_INSTALL_LIB=1 --entrypoint bash \
    "${IMAGE[$APP]}" -c "$HELPER_CHECK" _ "$lib" "$helper" "$SECRET_NAMES" ${WWW_NAMES[$APP]})"
  missing=""
  for n in ${WWW_NAMES[$APP]}; do grep -qxF "$n=kit-v-$n" <<< "$seen" || missing+="${missing:+,}$n"; done
  assert_eq "$helper gives www-data none of the passwords and secrets it isn't for, and every setting its steps read (I2)" \
    "0 none" "$(grep -c '=kit-secret-' <<< "$seen") ${missing:-none}"
  assert_eq "$helper puts none of its caller's values on a command line on the way (env, setpriv, runuser, su, sudo) (I3)" \
    "0" "$(sed -n 's/^KIT-ARGV //p' <<< "$seen")"
  if [ "$APP" = limesurvey ]; then
    # A step the start runs reads the database password on stdin; a run by hand finds it in its environment and
    # reads nothing, and never waits on a terminal. tool.php refuses to write config.php without one.
    # shellcheck disable=SC2016  # the scripts are for the bash in the container
    got="$(printf 'from-stdin\n' | docker run -i --rm --pull=never --network none --entrypoint bash "${IMAGE[$APP]}" -c '
      . "$1" >/dev/null 2>&1 || exit 9
      ( unset DB_PASSWORD; ls_read_db_password; printf "%s " "${LS_DB_PW-unset}" )
      ( DB_PASSWORD=x; export DB_PASSWORD; ls_read_db_password; printf "%s" "${LS_DB_PW-unset}" )' _ "$lib" 2>/dev/null)"
    tty="$(docker run -t --rm --pull=never --network none --entrypoint bash "${IMAGE[$APP]}" -c '
      . "$1" >/dev/null 2>&1 || exit 9; unset DB_PASSWORD; timeout 10 bash -c ". \"\$1\"; ls_read_db_password; echo back" _ "$1"' \
      _ "$lib" 2>/dev/null | tr -d '\r')"
    assert_eq "ls_read_db_password reads stdin only when DB_PASSWORD isn't set, and not from a terminal" \
      "from-stdin unset back" "$got $tty"
    tool="$(docker run --rm --pull=never --network none --entrypoint bash "${IMAGE[$APP]}" -c '
      mkdir -p /tmp/x/application/config && chown -R www-data /tmp/x
      LS_ROOT=/tmp/x DB_PASSWORD=x setpriv --reuid=www-data --regid=www-data --init-groups -- \
        php -d display_errors=0 /clouve/limesurvey/installer/tool.php write-config < /dev/null > /dev/null 2>&1
      echo "$? $(ls /tmp/x/application/config | wc -l)"' 2>/dev/null)"
    assert_eq "tool.php write-config with no database password on stdin: status 2, no config.php" "2 0" "$tool"
  fi

  echo " I4: a first start without the owner's password"
  grep -v "^$OWNER_VAR=" "$WORK/$APP.app.env" > "$WORK/$APP.nopw.env"
  if start_db "$D-nopw" "${IMAGE[$DB_IMAGE]}" "$WORK/$APP.db.env"; then
    start_app "$A-nopw" "${IMAGE[$APP]}" "$WORK/$APP.nopw.env" "$D-nopw" nopw
    if [ -n "${GATE_WAITS[$APP]:-}" ]; then
      # These stop at the install gate as its other stops do (D503-665): the STOPPED line, the note, the stand-in's
      # stopped page, and the clouve-ops sshd (not ownCloud, which has none), whose password the start feeds it on stdin.
      if wait_log "$A-nopw" "STOPPED $APP: $OWNER_VAR is empty" 180; then
        pass "it stops at the install gate (I4)"
      else
        fail "it stops at the install gate (I4)"
        docker logs --tail 10 "$A-nopw" 2>&1 | sed 's/^/       | /'
      fi
      sleep 3
      assert_eq "and waits, as the gate's other stops do (D503-665) (I4)" "true" \
        "$(docker inspect -f '{{.State.Running}}' "$A-nopw" 2>/dev/null)"
      assert_eq "behind the stand-in's stopped page on port ${PORT[$APP]} (I4)" "1" \
        "$(docker exec "$A-nopw" curl -s -o /dev/null -D - "http://127.0.0.1:${PORT[$APP]}/" 2>/dev/null | tr -d '\r' |
          grep -ci "^X-Clouve-Standin: $APP\$")"
      if [ -z "${NO_AGENT[$APP]:-}" ]; then
        # shellcheck disable=SC2016  # the script is for the bash in the container
        who="$(printf '%s\n' "$OPS_PW" | docker exec -i "$A-nopw" bash -c '
          IFS= read -r T_PW; export T_PW
          d="$(mktemp -d)"; printf "#!/bin/sh\nprintf \"%%s\\n\" \"\$T_PW\"\n" > "$d/askpass"; chmod 700 "$d/askpass"
          for i in $(seq 1 30); do
            r="$(SSH_ASKPASS="$d/askpass" SSH_ASKPASS_REQUIRE=force timeout 30 ssh -o StrictHostKeyChecking=no \
              -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
              clouve-ops@127.0.0.1 id -un </dev/null 2>/dev/null)"
            [ -n "$r" ] && break; sleep 1
          done
          rm -rf "$d"; echo "$r"' 2>/dev/null)"
        assert_eq "and its clouve-ops sshd lets support in (the gate's wait gives it its password) (I4)" "clouve-ops" "$who"
      fi
    elif [[ " $GATED " == *" $APP "* ]]; then
      # The app's install gate checks the password (D503-665): the start installs nothing and waits, with the stand-in's
      # stopped page on port 80 and its state folder with the note as all it leaves on the volume.
      wait_log "$A-nopw" "STOPPED $APP: $OWNER_VAR is empty" 120 || true
      standin=""
      for ((i = 0; i < 30; i++)); do
        standin="$(docker exec "$A-nopw" curl -s -o /dev/null -D - http://127.0.0.1/ 2>/dev/null | tr -d '\r' | sed -n 's/^X-Clouve-Standin: *//Ip')"
        [ -z "$standin" ] || break
        sleep 1
      done
      assert_eq "it installs nothing and waits, with the stand-in answering (I4, D503-665)" "true $APP" \
        "$(docker inspect -f '{{.State.Running}}' "$A-nopw" 2>/dev/null) $standin"
    else
      for ((i = 0; i < 120; i++)); do
        [ "$(docker inspect -f '{{.State.Running}}' "$A-nopw" 2>/dev/null)" = true ] || break
        sleep 1
      done
      assert_eq "it stops (I4)" "false" "$(docker inspect -f '{{.State.Running}}' "$A-nopw" 2>/dev/null)"
    fi
    docker_log_caught_up "$A-nopw" "" 10 >/dev/null 2>&1 || true
    # "not set", or the install gate's STOPPED line where the gate checks it (Moodle: "MOODLE_PASSWORD is empty")
    # docker logs: exactly one line must be there, so a line that is still missing fails
    line="$(docker logs "$A-nopw" 2>&1 | grep -F "$OWNER_VAR" | grep -Eci "not set|STOPPED [a-z]+: $OWNER_VAR is empty")"
    assert_eq "its log has one line that names $OWNER_VAR (I4)" "1" "$line"
    docker rm -f "$A-nopw" >/dev/null 2>&1
    # The app's other volumes that mount inside this one (LimeSurvey's upload/) have their mount folders made there
    # by Docker, as by Kubernetes: those folders, empty, don't count. Where the start waits at the gate, the gate's
    # record folder (root's, 700) and its note are the only write (D503-665), and are listed apart.
    nested=()
    for v in "${VOLS[@]:1}"; do case "$v" in "${VOLS[0]}"/*) nested+=("${v#"${VOLS[0]}"/}") ;; esac; done
    if [[ " $GATED " == *" $APP "* ]]; then
      state=.clouve-state
      [ "$APP" != nextcloud ] || state=_oc_upgrade # from release 5.0.6 (D506-120)
      # shellcheck disable=SC2016  # the script is for the sh in the container
      left="$(docker run --rm --network none ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} \
        --mount "type=volume,src=${PREFIX}$APP-nopw-1,dst=/v" --entrypoint sh "${IMAGE[$APP]}" \
        -c 'cd /v && stat -c %u:%g:%a . && find . -mindepth 1 -printf "%P %U:%m\n" | sort' | xargs)"
      assert_eq "and leaves the volume as it found it but for the gate's own state folder, root's, with its note (I4, D503-665)" \
        "0:0:755 $state 0:700 $state/needs-attention 0:600" "$left"
    else
    # shellcheck disable=SC2016  # the script is for the sh in the container
    left="$(docker run --rm --network none ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -e "G=${GATE_WAITS[$APP]:-}" \
      --mount "type=volume,src=${PREFIX}$APP-nopw-1,dst=/v" --entrypoint sh "${IMAGE[$APP]}" \
      -c 'cd /v || exit 1
        for p in "$@"; do while [ "$p" != . ] && [ "$p" != / ]; do echo "./$p"; p=$(dirname "$p"); done; done > /tmp/m
        : > /tmp/g; [ -z "$G" ] || printf "%s\n" "./${G%%/*}" "./$G" "./$G/needs-attention" > /tmp/g
        find . -mindepth 1 | grep -vxF -f /tmp/g > /tmp/l
        n=$(grep -vxF -f /tmp/m /tmp/l | wc -l)
        for m in $(cat /tmp/m); do [ -d "$m" ] && [ -z "$(find "$m" -mindepth 1 ! -type d)" ] || n=$((n + 1)); done
        g=""; [ -z "$G" ] || g=" $(stat -c %u:%g:%a "$G" 2>/dev/null) $(stat -c %u:%g "$G/needs-attention" 2>/dev/null)"
        echo "$(stat -c %u:%g:%a .) $n$g"' _ "${nested[@]}")"
    if [ -n "${GATE_WAITS[$APP]:-}" ]; then
      assert_eq "and leaves the volume as it found it but for the gate's note: root's, 755, ${GATE_WAITS[$APP]} (root's, 700) with needs-attention, nothing else (I4)" \
        "0:0:755 0 0:0:700 0:0" "$left"
    else
      assert_eq "and leaves the volume as it found it: root's, 755, empty but for its other volumes' mount folders (I4)" \
        "0:0:755 0" "$left"
    fi
    fi
  else
    fail "$APP: the database starts (no-password case)"
  fi
  docker rm -f -v "$A-nopw" "$D-nopw" >/dev/null 2>&1

  echo " I5: a stop request while the start waits for the database"
  start_app "$A-wait" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "" wait
  if wait_log "$A-wait" "${WAIT_LINE[$APP]}" 120; then
    stop_ends "$A-wait" "while it waits for a database that refuses" "${WAIT_STOP[$APP]}"
  else
    fail "the start waits for the database"
  fi
  docker rm -f -v "$A-wait" >/dev/null 2>&1
  if [ "${WAIT_STOP[$APP]}" -lt "$GRACE" ]; then
    if silent_db "$D-silent"; then
      start_app "$A-silent" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "$D-silent" silent
      if wait_log "$A-silent" "${WAIT_LINE[$APP]}" 120 && hung_try "$D-silent"; then
        if [ -n "${ENDED_TRY[$APP]}" ]; then
          if wait_log "$A-silent" "${ENDED_TRY[$APP]}" 15; then
            pass "$APP: a try the database never answers ends: within 15 s the start logs \"${ENDED_TRY[$APP]}\" (I5)"
          else
            fail "$APP: a try the database never answers ends: within 15 s the start logs \"${ENDED_TRY[$APP]}\" (I5)"
          fi
        fi
        stop_ends "$A-silent" "while it waits for a database that never answers" "${WAIT_STOP[$APP]}"
      else
        fail "the start waits for a database that never answers"
      fi
    else
      fail "the database that never answers listens"
    fi
    docker rm -f -v "$A-silent" "$D-silent" >/dev/null 2>&1
  fi

  [ -n "${INSTALL_LINE[$APP]}" ] && echo " I5: a stop request during the install"
  if [ -z "${INSTALL_LINE[$APP]}" ]; then
    :
  elif start_db "$D-cut" "${IMAGE[$DB_IMAGE]}" "$WORK/$APP.db.env"; then
    start_app "$A-cut" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "$D-cut" cut
    if wait_log "$A-cut" "${INSTALL_LINE[$APP]}" 300; then
      stop_ends "$A-cut" "during the install"
    else
      fail "the install starts"
    fi
  else
    fail "$APP: the database starts (install-stop case)"
  fi
  docker rm -f -v "$A-cut" "$D-cut" >/dev/null 2>&1

  echo " A first install, then a restart, with the poller"
  if ! start_db "$D" "${IMAGE[$DB_IMAGE]}" "$WORK/$APP.db.env"; then fail "$APP: the database starts"; continue; fi
  if [ "$APP" = wordpress ]; then
    # D503-594 on a first start: a must-use plugin records who runs it, so the first install's own wp-cli calls (core
    # install, eval, the options, the rewrite rules) are checked too. It sits in the image's copy of WordPress, which
    # the start copies into the docroot: with a file in the docroot itself, the volume isn't new and the install gate
    # stops. The record is a file in wp-content, which a run as root can append to.
    mkdir -p "$WORK/mu-plugins"
    # shellcheck disable=SC2016  # PHP code
    printf '%s\n' '<?php' '@file_put_contents("/var/www/html/wp-content/kit-apw-first.runs", posix_geteuid() . " " . PHP_SAPI . "\n", FILE_APPEND);' \
      > "$WORK/mu-plugins/kit-apw-first.php"
    chmod 755 "$WORK/mu-plugins"; chmod 644 "$WORK/mu-plugins/kit-apw-first.php"
    first_mount=(-v "$WORK/mu-plugins:/usr/src/wordpress/wp-content/mu-plugins:ro")
  else
    first_mount=()
  fi
  start_app "$A" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "$D" main "${first_mount[@]}"
  poller_start "$A" || fail "the poller starts"
  if serves "$A" "$READY_SECONDS"; then
    pass "$APP installs, and Apache serves"
  else
    fail "$APP installs, and Apache serves"
    docker logs --tail 20 "$A" 2>&1 | sed 's/^/       | /'
  fi
  if [ "$APP" = wordpress ]; then
    first_runs="$(docker exec -u 0 "$A" cat /var/www/html/wp-content/kit-apw-first.runs 2>/dev/null | grep ' cli$')"
    first_n="$(grep -c . <<< "$first_runs")"
    if [ "$first_n" -ge 3 ] && ! grep -qv '^33 ' <<< "$first_runs"; then
      pass "the first install's wp-cli calls load the site's plugins as www-data, uid 33 each time ($first_n runs) (D503-594)"
    else
      fail "the first install's wp-cli calls load the site's plugins as www-data, uid 33 each time (D503-594)"
      note "wp-cli runs: $(cut -d' ' -f1 <<< "$first_runs" | sort | uniq -c | awk '{print "uid " $2 " x" $1}' | paste -sd ',' -)"
    fi
    docker exec -u 0 "$A" rm -f /var/www/html/wp-content/mu-plugins/kit-apw-first.php /var/www/html/wp-content/kit-apw-first.runs
  fi
  : > "$WORK/$APP.poll"
  poller_stop "$A" "$WORK/$APP.poll"
  # I9's shape, on every image: tini is PID 1, and Apache is its child (apache_ready found it so; APACHE_PID).
  apache_ready "$A" 5 || :
  assert_eq "tini is PID 1 and Apache its child, after the first start's install (I9)" "tini 1" \
    "$(docker exec "$A" cat /proc/1/comm 2>/dev/null) $(docker exec "$A" sh -c "cut -d' ' -f4 /proc/${APACHE_PID:-0}/stat" 2>/dev/null)"

  # I1: PID 1's environment, names and values.
  # shellcheck disable=SC2016  # the script is for the bash in the container
  docker exec -i -u 0 "$A" bash -c '
    declare -A want=()
    while IFS= read -r l; do want[${l%%=*}]=${l#*=}; done
    declare -A got=()
    while IFS= read -r -d "" e; do got[${e%%=*}]=${e#*=}; done < /proc/1/environ
    missing=0 differs=0
    for k in "${!want[@]}"; do
      if [ -z "${got[$k]+set}" ]; then missing=$((missing + 1)); echo "missing $k" >&2
      elif [ "${got[$k]}" != "${want[$k]}" ]; then differs=$((differs + 1)); echo "differs $k" >&2; fi
    done
    echo "$missing $differs"' < <(grep -v '^#' "$WORK/$APP.app.env"; printf 'CLOUVE_OPS_PASSWORD=%s\n' "$OPS_PW") \
    > /dev/null 2> "$WORK/$APP.i1"
  # The app's own aliases and the names its start cleans may differ from what the orchestrator set; they are not
  # passwords. The passwords must be there as given.
  pw_names="$(grep -E "^(missing|differs) ($OWNER_VAR|CLOUVE_OPS_PASSWORD)$" "$WORK/$APP.i1" | paste -sd ',' -)"
  assert_eq "PID 1 holds the owner's password and CLOUVE_OPS_PASSWORD with their values (I1)" "" "$pw_names"
  assert_eq "PID 1 holds every variable the container was given, but those its start cleans (I1)" "" \
    "$(read -r -a cleaned <<< "${CLEANED[$APP]}"
      grep '^missing ' "$WORK/$APP.i1" | cut -d' ' -f2 | grep -vxF -f <(printf '%s\n' "${cleaned[@]}" '') | sort |
      paste -sd ',' -)"

  # I2 once Apache serves: names, files, and PHP under Apache.
  # shellcheck disable=SC2016  # the script is for the sh in the container
  files="$(docker exec -i -u 0 "$A" sh -c 'w=$(mktemp /dev/shm/kit-apw.XXXXXX) && cut -d= -f2- > "$w" &&
    grep -rlF -f "$w" /run /tmp /var/tmp 2>/dev/null; rm -f "$w"' < "$WORK/$APP.want" | paste -sd ',' -)"
  assert_eq "once Apache serves, no file in /run, /tmp or /var/tmp holds a password (I2)" "" "$files"
  names="$(secret_names "$A")"
  assert_eq "once Apache serves, no process but PID 1 holds a variable named for a password, secret or token, but the Kept ones (I2)" \
    "" "$names"
  docroot="$(docker exec "$A" sh -c "grep -h -m1 '^[[:space:]]*DocumentRoot' /etc/apache2/sites-enabled/*.conf | awk '{print \$2}'")"
  # ownCloud's names a variable (\${APACHE_DOCUMENT_ROOT}), set in Apache's own environment.
  if [[ "$docroot" == '${'*'}' ]]; then
    v="${docroot#\$\{}"; v="${v%\}}"
    docroot="$(docker exec -u 0 "$A" sh -c 'tr "\0" "\n" < "/proc/$1/environ" | sed -n "s/^$2=//p"' _ "${APACHE_PID:-0}" "$v")"
  fi
  # The probe sits in a folder of its own whose .htaccess turns mod_rewrite off: a front controller (Nextcloud's
  # .htaccess sends every other .php to index.php) would never run it.
  docker exec -i -u 0 "$A" sh -c "mkdir -p '$docroot/kit-apw-probe' &&
    printf '<IfModule mod_rewrite.c>\nRewriteEngine Off\n</IfModule>\n' > '$docroot/kit-apw-probe/.htaccess' &&
    cat > '$docroot/kit-apw-probe/probe.php' && chmod -R a+rX '$docroot/kit-apw-probe'" <<'PHP'
<?php
ob_start(); phpinfo(); $info = ob_get_clean();
file_put_contents('/tmp/kit-apw-php.txt', var_export(getenv(), true) . "\n" . var_export($_SERVER, true) . "\n" .
    var_export($_ENV, true) . "\n" . $info);
echo 'written';
PHP
  probe="$(docker exec "$A" curl -s "http://127.0.0.1:${PORT[$APP]}/kit-apw-probe/probe.php")"
  assert_eq "PHP under Apache runs the probe" "written" "$probe"
  # shellcheck disable=SC2016  # the script is for the sh in the container
  # A row that keeps the database password in Apache's environment (WordPress) leaves it out of this check.
  found="$(docker exec -i -u 0 "$A" sh -c 'cut -d= -f2- > /tmp/kit-apw.want; grep -cF -f /tmp/kit-apw.want /tmp/kit-apw-php.txt
    rm -f /tmp/kit-apw.want /tmp/kit-apw-php.txt' < <(if [ -n "${KEPT[$APP]}" ]; then grep -v '^db=' "$WORK/$APP.want"
      else cat "$WORK/$APP.want"; fi) 2>/dev/null)"
  docker exec -u 0 "$A" rm -rf "$docroot/kit-apw-probe"
  assert_eq "PHP finds none of the passwords through getenv(), \$_SERVER, \$_ENV or phpinfo() (I2)" "0" "${found:-?}"

  # I4: the owner signs in; a wrong password doesn't, nor the image's old default (Moodle's Admin@123). Each sign-in
  # reads the password on stdin, in a process of the test's own (docker exec), after the poller has stopped.
  user=""
  case "$APP" in
    suitecrm)
      # shellcheck disable=SC2016  # the script is for the bash in the container
      signin='J="$(mktemp)"; B="$(mktemp)"; trap "rm -f \"$J\" \"$B\"" EXIT
        IFS= read -r p
        curl -s -o /dev/null -c "$J" http://127.0.0.1/
        curl -s -o /dev/null -b "$J" -c "$J" http://127.0.0.1/session-status
        X="$(awk "\$6==\"XSRF-TOKEN\"{print \$7}" "$J")"
        T_U="$1" T_P="$p" php -r "echo json_encode([\"username\" => getenv(\"T_U\"), \"password\" => getenv(\"T_P\")]);" > "$B"
        curl -s -b "$J" -c "$J" -H "Content-Type: application/json" -H "X-XSRF-TOKEN: $X" --data-binary "@$B" \
          http://127.0.0.1/login | grep -c login_success' ;;
    limesurvey)
      hash="$(db_sql "$D" "SELECT password FROM limesurvey.lime_users WHERE users_name='$ADMIN_USER'")"
      # shellcheck disable=SC2016  # PHP code
      signin='IFS= read -r p; T_P="$p" T_H="$2" php -r "echo password_verify(getenv(\"T_P\"), getenv(\"T_H\")) ? 1 : 0;"' ;;
    wordpress)
      # WordPress's own sign-in check, as www-data with the site's settings.
      user=www-data
      # shellcheck disable=SC2016  # PHP code
      signin='IFS= read -r p; cd /var/www/html && T_U="$1" T_P="$p" php -d display_errors=0 -r "
        define(\"WP_USE_THEMES\", false); require \"/var/www/html/wp-load.php\";
        \$u = wp_authenticate(getenv(\"T_U\"), getenv(\"T_P\")); echo is_wp_error(\$u) ? 0 : 1;"' ;;
    moodle)
      # Moodle's own sign-in check, as www-data (CLI_SCRIPT, no session, no lockout counted against the test). Moodle
      # keeps logins in lower case, and its sign-in form lowers what is typed, so this does too.
      user=www-data
      # shellcheck disable=SC2016  # PHP code
      signin='IFS= read -r p; T_U="$1" T_P="$p" php -d display_errors=0 -r "
        define(\"CLI_SCRIPT\", true); require \"/var/www/html/config.php\"; \$r = null;
        \$u = authenticate_user_login(core_text::strtolower(getenv(\"T_U\")), getenv(\"T_P\"), true, \$r);
        echo \$u ? 1 : 0;"' ;;
    nextcloud)
      # Nextcloud's provisioning API with basic auth, the credentials in curl's config on stdin: 200 or 401.
      # shellcheck disable=SC2016  # the script is for the bash in the container
      signin='IFS= read -r p; c="$(printf "user = \"%s:%s\"\n" "$1" "$p" | curl -s -o /dev/null -w "%{http_code}" -K - \
        -H "OCS-APIRequest: true" http://localhost/ocs/v1.php/cloud/user)"; [ "$c" = 200 ] && echo 1 || echo 0' ;;
    gibbon)
      # Gibbon's own check of the stored password: passwordStrong, the SHA-256 of passwordStrongSalt and the password
      # (or a password_hash() value where the salt is empty).
      hash="$(db_sql "$D" "SELECT passwordStrong, passwordStrongSalt FROM \`$(sed -n 's/^DB_NAME=//p' "$WORK/$APP.app.env")\`.gibbonPerson WHERE username='$ADMIN_USER'")"
      # shellcheck disable=SC2016  # PHP code
      signin='IFS= read -r p; T_P="$p" T_H="$2" php -r "
        [\$h, \$s] = array_pad(explode(\"\t\", getenv(\"T_H\"), 2), 2, \"\");
        \$p = getenv(\"T_P\"); if (\$h === \"\") { echo 0; exit; }
        echo (\$s !== \"\" ? hash_equals(\$h, hash(\"sha256\", \$s . \$p)) : password_verify(\$p, \$h)) ? 1 : 0;"' ;;
    owncloud)
      # ownCloud's provisioning API (OCS v2: real HTTP codes) with basic auth, the credentials in curl's config on stdin.
      # shellcheck disable=SC2016  # the script is for the bash in the container
      signin='IFS= read -r p; c="$(printf "user = \"%s:%s\"\n" "$1" "$p" | curl -s -o /dev/null -w "%{http_code}" -K - \
        -H "OCS-APIRequest: true" http://localhost:8080/ocs/v2.php/cloud/user)"; [ "$c" = 200 ] && echo 1 || echo 0' ;;
  esac
  ok="$(printf '%s\n' "$OWNER_PW" | docker exec -i ${user:+-u "$user"} "$A" bash -c "$signin" _ "$ADMIN_USER" "${hash:-}" 2>/dev/null)"
  assert_eq "the owner signs in with the deployment's password (I4)" "1" "$ok"
  ok="$(printf '%s\n' "wrong-$OWNER_PW" | docker exec -i ${user:+-u "$user"} "$A" bash -c "$signin" _ "$ADMIN_USER" "${hash:-}" 2>/dev/null)"
  assert_eq "a wrong password is refused (I4)" "0" "$ok"
  if [ "$APP" = moodle ]; then
    ok="$(printf '%s\n' "Admin@123" | docker exec -i -u www-data "$A" bash -c "$signin" _ "$ADMIN_USER" 2>/dev/null)"
    assert_eq "Moodle's old default password is refused (I4)" "0" "$ok"
  fi
  if [ "$APP" = owncloud ]; then
    ok="$(printf '%s\n' "admin" | docker exec -i "$A" bash -c "$signin" _ "$ADMIN_USER" 2>/dev/null)"
    assert_eq "ownCloud's old default password, admin, is refused (I4)" "0" "$ok"
  fi

  # I6: zombies after 40 clouve-ops SSH sessions, from a client container in the same network namespace.
  if [ -n "${NO_AGENT[$APP]:-}" ]; then
    note "$APP has no clouve-ops sshd: no I6"
  else
  sshd_up "$A" || fail "the clouve-ops sshd listens within 60 s"
  before="$(zombies "$A")"
  # shellcheck disable=SC2016  # the script is for the bash in the container
  printf '%s\n' "$OPS_PW" | docker run -i --rm --pull=never ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} \
    --network "container:$D" --entrypoint bash "${IMAGE[$APP]}" -c '
    IFS= read -r T_PW; export T_PW
    d="$(mktemp -d)"; printf "#!/bin/sh\nprintf \"%%s\\n\" \"\$T_PW\"\n" > "$d/askpass"; chmod 700 "$d/askpass"
    ok=0
    for i in $(seq 1 40); do
      SSH_ASKPASS="$d/askpass" SSH_ASKPASS_REQUIRE=force timeout 30 ssh -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
        clouve-ops@127.0.0.1 "sleep 0.1 & true" </dev/null >/dev/null 2>&1 && ok=$((ok + 1))
    done
    rm -rf "$d"; echo "$ok"' > "$WORK/$APP.ssh" 2>/dev/null
  assert_eq "40 clouve-ops SSH sessions sign in" "40" "$(cat "$WORK/$APP.ssh")"
  after=""
  for ((i = 0; i < 20; i++)); do
    after="$(zombies "$A")"
    [ "${after:-1}" -le "${before:-0}" ] && break
    sleep 0.5
  done
  if [ -n "$after" ] && [ "$after" -le "${before:-0}" ]; then
    pass "no zombies after 40 SSH sessions ($before before, $after after) (I6)"
  else
    fail "no zombies after 40 SSH sessions ($before before, ${after:-?} after) (I6)"
  fi
  fi

  projection "$A" "$WORK/$APP.proj.new"

  if [ "$APP" = wordpress ] || [ "$APP" = nextcloud ]; then
    # I8: PHP that www-data planted records who runs it and whether that process can read PID 1's environment: for
    # WordPress a must-use plugin, as a site admin's upload would be; for Nextcloud a line at the end of config.php,
    # which www-data can change and every PHP run of Nextcloud's includes (occ, a page, the start's repair of the
    # database settings). The restart's start and one page load run it. The record is a file in a folder of
    # www-data's without the sticky bit: with fs.protected_regular (2 here), root can't open another user's file in
    # /tmp to append, so a record there misses exactly the runs I8 is for (a mutant that ran wp-cli as root passed
    # that way). A write as root is checked to land first.
    docker exec -u www-data "$A" sh -c 'rm -rf /tmp/kit-apw-i8.d && mkdir -m 777 /tmp/kit-apw-i8.d &&
      : > /tmp/kit-apw-i8.d/runs && chmod 666 /tmp/kit-apw-i8.d/runs'
    # shellcheck disable=SC2016  # PHP code
    docker exec -u 0 "$A" php -r '@file_put_contents("/tmp/kit-apw-i8.d/runs", "root-probe\n", FILE_APPEND);'
    assert_eq "I8's record takes a write as root (a folder without the sticky bit)" "root-probe" \
      "$(docker exec -u 0 "$A" cat /tmp/kit-apw-i8.d/runs 2>/dev/null)"
    docker exec -u www-data "$A" sh -c ': > /tmp/kit-apw-i8.d/runs'
    # shellcheck disable=SC2016  # PHP code
    i8_php='@file_put_contents("/tmp/kit-apw-i8.d/runs", (function_exists("posix_geteuid") ? posix_geteuid() : -1) . " " . (@file_get_contents("/proc/1/environ") !== false ? "readable" : "not-readable") . " " . (in_array(0, (array) @posix_getgroups(), true) || @posix_getegid() === 0 ? "root-group" : "no-root-group") . " " . PHP_SAPI . "\n", FILE_APPEND);'
    if [ "$APP" = wordpress ]; then
      docker exec -i -u www-data "$A" sh -c 'mkdir -p /var/www/html/wp-content/mu-plugins &&
        cat > /var/www/html/wp-content/mu-plugins/kit-apw-i8.php' <<< "<?php
$i8_php"
    else
      # What the AI Assistant's backup.sh leaves when its container stops mid-backup: maintenance mode on, and its
      # marker (root's folder, mode 700; the file root's, 600) with no lock on it. The restart clears both with occ.
      # This comes before the line: maintenance:mode writes config.php anew, which drops anything added to it before.
      docker exec -u www-data "$A" php /var/www/html/occ maintenance:mode --on >/dev/null 2>&1
      docker exec -u 0 "$A" sh -c 'install -d -o root -g root -m 700 /var/www/html/data/clouve-backups &&
        printf "kit-apw-i8\n" > /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS &&
        chmod 600 /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS'
      assert_eq "before the restart: maintenance mode is on, and a cut-off backup's marker is there" "on there" \
        "$(docker exec -u www-data "$A" php /var/www/html/occ maintenance:mode 2>/dev/null | grep -o 'enabled' |
          sed 's/enabled/on/') $(docker exec -u 0 "$A" sh -c '[ -f /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS ] && echo there')"
      # The line goes at the end of config.php, which the start's repair of the database settings includes alone, and
      # into a config/kit-apw-i8.config.php of its own: every Nextcloud run includes that file too, and Nextcloud's own
      # writes of config.php (the restart's maintenance:mode --off among them) leave it as it is.
      docker exec -i -u www-data "$A" sh -c 'cat >> /var/www/html/config/config.php' <<< "$i8_php // kit-apw-i8"
      docker exec -i -u www-data "$A" sh -c 'cat > /var/www/html/config/kit-apw-i8.config.php' <<< "<?php
$i8_php
\$CONFIG = [];"
      assert_eq "before the restart: the line is at the end of config.php and in a config file of its own" "1 1" \
        "$(docker exec -u 0 "$A" sh -c 'grep -c kit-apw-i8 /var/www/html/config/config.php; grep -c file_put_contents \
          /var/www/html/config/kit-apw-i8.config.php' 2>/dev/null | paste -sd ' ' -)"
    fi
  fi

  # The restart: a stop request once Apache serves (I5), then a start on the same volumes, with the poller.
  restart_from="$(docker_log_lines "$A")"
  stop_ends "$A" "once Apache serves"
  docker start "$A" >/dev/null
  poller_start "$A" || fail "the poller starts after the restart"
  if serves "$A" 300; then pass "the restart serves again"; else fail "the restart serves again"; fi
  poller_stop "$A" "$WORK/$APP.poll"
  apache_ready "$A" 5 || :
  assert_eq "tini is PID 1 and Apache its child, after the restart (I9)" "tini 1" \
    "$(docker exec "$A" cat /proc/1/comm 2>/dev/null) $(docker exec "$A" sh -c "cut -d' ' -f4 /proc/${APACHE_PID:-0}/stat" 2>/dev/null)"
  if [ "$APP" = wordpress ]; then
    # D503-594: the start's own wp-cli calls (siteurl and home, at least) load the site's plugins, so each runs as
    # www-data. The must-use plugin's command-line runs before any page load are the restart's, and each is uid 33.
    i8_start="$(docker exec -u 0 "$A" cat /tmp/kit-apw-i8.d/runs 2>/dev/null | grep ' cli$')"
    i8_n="$(grep -c . <<< "$i8_start")"
    if [ "$i8_n" -ge 2 ] && ! grep -qv '^33 ' <<< "$i8_start"; then
      pass "the restart's wp-cli calls load the site's plugins as www-data, uid 33 each time ($i8_n runs) (D503-594)"
    else
      fail "the restart's wp-cli calls load the site's plugins as www-data, uid 33 each time (D503-594)"
      note "wp-cli runs before any page: $(cut -d' ' -f1 <<< "$i8_start" | sort | uniq -c | awk '{print "uid " $2 " x" $1}' | paste -sd ',' -)"
    fi
    # And no --allow-root is left: in the image's own files, and anywhere in the checkout's apps/wordpress (the image
    # doesn't ship its Dockerfile).
    allow_root="$(docker exec -u 0 "$A" grep -rl -e '--allow-root' /clouve/wordpress /clouve/context 2>/dev/null;
      grep -rl -e '--allow-root' "$REPO_DIR/apps/wordpress")"
    assert_eq "no --allow-root is left in the image's files or in apps/wordpress (D503-594)" "" "$allow_root"
  fi
  if [ "$APP" = wordpress ] || [ "$APP" = nextcloud ]; then
    docker exec "$A" curl -s -o /dev/null http://localhost/ 2>/dev/null
    i8="$(docker exec -u 0 "$A" cat /tmp/kit-apw-i8.d/runs 2>/dev/null | sort | uniq -c | awk '{print $2 ":" $3 ":" $4 "x" $1}' | paste -sd ',' -)"
    i8_what="a site's must-use plugin"
    [ "$APP" = nextcloud ] && i8_what="the PHP line in config.php"
    if [ -n "$i8" ] && ! grep -qvE '^33:not-readable:no-root-groupx[0-9]+$' < <(tr ',' '\n' <<< "$i8"); then
      pass "every run of $i8_what, the restart's and a page's, is www-data's, in no group of root's, and can't read PID 1's environment (I8)"
    else
      fail "every run of $i8_what, the restart's and a page's, is www-data's, in no group of root's, and can't read PID 1's environment (I8)"
      note "runs (uid:PID 1's environment:root's group x count): ${i8:-none}"
    fi
    docker exec -u 0 "$A" rm -rf /var/www/html/wp-content/mu-plugins/kit-apw-i8.php /tmp/kit-apw-i8.d
    [ "$APP" = nextcloud ] && docker exec -u www-data "$A" sh -c "sed -i '/kit-apw-i8/d' /var/www/html/config/config.php &&
      rm -f /var/www/html/config/kit-apw-i8.config.php"
  fi
  if [ "$APP" = wordpress ]; then
    # The wordpress skill's wp.sh takes WordPress's settings from PID 1's environment (tini's from 5.0.3), read as PID
    # 1's owner, and runs wp as www-data with them. Its remote command, run as clouve-ops in the container, as the
    # skill runs it over SSH: wp reaches the database. It needs the magneto-skills checkout beside this one.
    wp_lib="$REPO_DIR/../magneto-skills/plugins/wordpress/skills/wordpress/scripts/lib/wp-remote.sh"
    if [ -f "$wp_lib" ]; then
      # shellcheck source=/dev/null  # the skill's file, in the other repo
      remote="$(. "$wp_lib" && wp_remote_command option get siteurl)"
      assert_eq "the wordpress skill's wp.sh command reads PID 1's settings and reaches the database" \
        "$(sed -n 's/^WORDPRESS_SITE_URL=//p' "$WORK/$APP.app.env")" \
        "$(docker exec -u clouve-ops "$A" bash -c "$remote" < /dev/null 2>/dev/null)"
    else
      fail "the wordpress skill's wp-remote.sh is beside this checkout (../magneto-skills), so wp.sh can be checked"
    fi
  fi
  if [ "$APP" = nextcloud ]; then
    # I10: the hooks run with no database password from 5.0.3, and read none: a restart warns of nothing.
    restart_log="$(docker_log_after "$A" "$restart_from")" || restart_log="(the restart's log could not be read)"
    assert_eq "the restart logs no \"is not set\" warning (I10)" "0" \
      "$(grep -c -e 'is not set' -e 'could not be read' <<< "$restart_log")"
    assert_eq "the restart turned off the maintenance mode a cut-off backup left on, and removed its marker (I8)" "1 gone" \
      "$(grep -c 'Maintenance mode, which it had turned on, is off again, and its marker is gone' <<< "$restart_log") $(
        docker exec -u 0 "$A" sh -c '[ -e /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS ] || echo gone')"
  fi
  judge_poll "$WORK/$APP.poll" "through the first install and a restart"
  names="$(secret_names "$A")"
  assert_eq "after the restart, no process but PID 1 holds a variable named for a password, secret or token, but the Kept ones (I2)" \
    "" "$names"

  # I3: the log.
  docker_log_caught_up "$A" "" || fail "the container's log is read whole before it's searched"
  judge_log "the container's log"
  if [ -n "${READY_WAY[$APP]:-}" ]; then
    judge_way "${READY_WAY[$APP]}" "${OWN_WAY[$APP]}"
    echo " A first install by the app's own installer, with the poller"
    if start_db "$D-own" "${IMAGE[$DB_IMAGE]}" "$WORK/$APP.db.env"; then
      start_app "$A-own" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "$D-own" own -e CLOUVE_READY_DATABASE=off
      poller_start "$A-own" || fail "the poller starts"
      if serves "$A-own" "$READY_SECONDS"; then pass "$APP installs, and Apache serves"
      else fail "$APP installs, and Apache serves"; docker logs --tail 20 "$A-own" 2>&1 | sed 's/^/       | /'; fi
      : > "$WORK/$APP.poll-own"
      poller_stop "$A-own" "$WORK/$APP.poll-own"
      judge_poll "$WORK/$APP.poll-own" "through the first install by its own installer"
      docker_log_caught_up "$A-own" "" || fail "the container's log is read whole before it's searched"
      judge_log "that container's log"
      judge_way "${OWN_WAY[$APP]}" "${READY_WAY[$APP]}"
    else
      fail "$APP: the database starts (its own installer)"
    fi
    docker rm -f -v "$A-own" "$D-own" >/dev/null 2>&1
  fi

  echo " I4: an installed site starts without the owner's password"
  docker stop -t "$GRACE" "$A" >/dev/null 2>&1
  start_app "$A-nopw2" "${IMAGE[$APP]}" "$WORK/$APP.nopw.env" "$D" main
  if serves "$A-nopw2" 300; then pass "the installed site serves without $OWNER_VAR (I4)"
  else fail "the installed site serves without $OWNER_VAR (I4)"; docker logs --tail 10 "$A-nopw2" 2>&1 | sed 's/^/       | /'; fi
  if [ "$APP" = nextcloud ]; then
    # I10: a clone's config.php still names the database host of the deployment it was copied from. The start's
    # repair (nc_repair_db_config, as www-data with the password on its stdin) puts this deployment's back before
    # any hook or occ call, and the site starts.
    echo " I10: a clone's config.php, naming another database host"
    # config.php's dbhost, read from the file (occ can't start with a host that doesn't resolve).
    # shellcheck disable=SC2016  # PHP code
    dbhost_of() { docker exec -u www-data "$1" php -r '$CONFIG = []; include "/var/www/html/config/config.php"; echo $CONFIG["dbhost"] ?? "";' 2>/dev/null; }
    docker exec -u www-data "$A-nopw2" php /var/www/html/occ config:system:set dbhost --value=clone-source-db.invalid >/dev/null 2>&1
    assert_eq "config.php names another database host, as a clone's does" "clone-source-db.invalid" "$(dbhost_of "$A-nopw2")"
    docker rm -f "$A-nopw2" >/dev/null 2>&1
    start_app "$A-clone" "${IMAGE[$APP]}" "$WORK/$APP.app.env" "$D" main
    if serves "$A-clone" 300; then pass "the clone's start repairs config.php and serves (I10)"
    else fail "the clone's start repairs config.php and serves (I10)"; docker logs --tail 10 "$A-clone" 2>&1 | sed 's/^/       | /'; fi
    assert_eq "config.php names this deployment's database host again (I10)" \
      "$(sed -n 's/^NEXTCLOUD_DB_HOST=//p' "$WORK/$APP.app.env")" \
      "$(dbhost_of "$A-clone")"
    if docker_log_caught_up "$A-clone" ""; then
      assert_eq "the clone's start logs no \"is not set\" warning (I10)" "0" "$(grep -c 'is not set' <<< "$DOCKER_LOG")"
    else
      fail "the clone's log is read whole before it's searched"
    fi
    # I8 with config.php a link to a file of root's. www-data owns the config folder, so it can put a link at
    # config.php to one of the image's root-owned samples (it sets $CONFIG, so Nextcloud reads on) and add a
    # *.config.php of its own. occ run as root switches to config.php's owner first (Nextcloud's occ,
    # switchToConfigFileOwner), and through the link that owner is root, so a root occ would run www-data's file as
    # root. The install gate takes a config.php that is a link for a missing one, so the start stops there, before
    # any occ. The record takes root's write (checked); the site is put back after.
    i8l_php="${i8_php//kit-apw-i8.d/kit-apw-i8l.d}"
    docker exec -u www-data "$A-clone" sh -c 'rm -rf /tmp/kit-apw-i8l.d && mkdir -m 777 /tmp/kit-apw-i8l.d &&
      : > /tmp/kit-apw-i8l.d/runs && chmod 666 /tmp/kit-apw-i8l.d/runs' 2>/dev/null
    docker exec -u 0 "$A-clone" sh -c 'echo root-probe >> /tmp/kit-apw-i8l.d/runs && install -d -o root -g root -m 700 \
      /var/www/html/data/clouve-backups && printf "kit-apw-i8l\n" > /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS &&
      chmod 600 /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS' 2>/dev/null
    docker exec -i -u www-data "$A-clone" sh -c 'cd /var/www/html/config && : > /tmp/kit-apw-i8l.d/runs &&
      cp -p config.php config.php.kit-apw-i8l && ln -sfn /usr/src/nextcloud/config/apcu.config.php config.php &&
      cat > kit-apw-i8l.config.php' <<< "<?php
$i8l_php
\$CONFIG = [];"
    assert_eq "before the clone's restart: config.php is a link to a file of root's, beside a *.config.php of www-data's" \
      "0 33" "$(docker exec -u 0 "$A-clone" stat -L -c %u /var/www/html/config/config.php 2>/dev/null) $(
        docker exec -u 0 "$A-clone" stat -c %u /var/www/html/config/kit-apw-i8l.config.php 2>/dev/null)"
    docker stop -t "$GRACE" "$A-clone" >/dev/null 2>&1
    docker start "$A-clone" >/dev/null 2>&1
    i8l_step=0
    for _ in $(seq 1 100); do
      # docker logs: read again until the line is there
      i8l_step="$(docker logs "$A-clone" 2>/dev/null | grep -c 'STOPPED nextcloud: config.php is gone')"
      [ "$i8l_step" -gt 0 ] && break
      sleep 3
    done
    assert_eq "the clone's restart stops at the install gate, before any occ (I8)" "1" "$i8l_step"
    rm -f "$WORK/i8l.runs"
    docker cp "$A-clone:/tmp/kit-apw-i8l.d/runs" "$WORK/i8l.runs" >/dev/null 2>&1
    i8l="$(sort "$WORK/i8l.runs" 2>/dev/null | uniq -c | awk '{print $2 ":" $3 ":" $4 "x" $1}' | paste -sd ',' -)"
    if [ -f "$WORK/i8l.runs" ] && [ -z "$i8l" ]; then
      pass "with config.php a link to a file of root's, the restart runs www-data's config file as nobody, root included (I8)"
    else
      fail "with config.php a link to a file of root's, the restart runs www-data's config file as nobody, root included (I8)"
      note "runs (uid:PID 1's environment:root's group x count): ${i8l:-none}"
      # docker logs: printed for a look
      note "the restart's lines about it: $(docker logs "$A-clone" 2>&1 | grep -e 'kit-apw-i8l' -e 'config.php' | tail -n 6 | paste -sd '|' -)"
    fi
    docker exec -u www-data "$A-clone" sh -c 'cd /var/www/html/config && mv -f config.php.kit-apw-i8l config.php &&
      rm -f kit-apw-i8l.config.php; rm -rf /tmp/kit-apw-i8l.d' >/dev/null 2>&1
    docker exec -u 0 "$A-clone" rm -f /var/www/html/data/clouve-backups/BACKUP-IN-PROGRESS >/dev/null 2>&1
    docker rm -f "$A-clone" >/dev/null 2>&1
  fi
  docker rm -f "$A-nopw2" >/dev/null 2>&1

  # I7: the fetch's projection against 5.0.2's image, on its own first install with the same settings.
  echo " I7: what the AI Assistant's fetch takes from PID 1, against 5.0.2's image ($OLD_REF)"
  if [ -n "${NO_AGENT[$APP]:-}" ]; then
    note "$APP has no AI Assistant: no I7"
  elif image_for "$DB_IMAGE-old" && image_for "$APP-old"; then
    if start_db "$D-old" "${IMAGE[$DB_IMAGE-old]}" "$WORK/$APP.db.env"; then
      start_app "$A-old" "${IMAGE[$APP-old]}" "$WORK/$APP.app.env" "$D-old" old
      if serves "$A-old" "$READY_SECONDS"; then
        projection "$A-old" "$WORK/$APP.proj.old"
        diffs="$(LC_ALL=C join -a1 -a2 -e - -o 0,1.2,2.2 "$WORK/$APP.proj.old" "$WORK/$APP.proj.new" | awk '
          $2 == "-" {print $1 ":only-new"; next} $3 == "-" {print $1 ":only-old"; next} $2 != $3 {print $1 ":differs"}')"
        unnamed=""
        for d in $diffs; do
          [[ " ${I7_NAMED[$APP]} " == *" ${d%%:*} "* ]] || unnamed+="${unnamed:+,}$d"
        done
        assert_eq "the projection is 5.0.2's but for the named changes (I7)" "" "$unnamed"
        [ -z "$diffs" ] || note "differences: $(paste -sd ',' - <<< "$diffs")"
      else
        fail "5.0.2's image installs and serves (I7)"
      fi
    else
      fail "5.0.2's database starts (I7)"
    fi
  else
    fail "5.0.2's images build or are on this machine (I7)"
  fi
  docker rm -f -v "$A-old" "$D-old" "$A" "$D" >/dev/null 2>&1
done

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sAdmin password checks passed.%s\n' "$GREEN" "$RESET"
  exit 0
fi
printf '%sAdmin password checks failed.%s\n' "$RED" "$RESET"
exit 1
