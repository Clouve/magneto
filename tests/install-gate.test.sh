#!/bin/bash
# ============================================================================
# The install gate in the WordPress, Nextcloud, SuiteCRM and LimeSurvey images (D503-216, D503-217, D503-381, D503-593,
# D503-1222; design-kit 14.2, 14.3 and 15.3 to 15.6)
# ============================================================================
# SuiteCRM and LimeSurvey (D503-1222) run the cases cut, failed, finished, no-password, limit, upgrade and kit-stops.
# They keep the record in the state folders they had (tmp/clouve-backup, clouve/), LimeSurvey under its own two names
# (version, install-in-progress), and their stopped page is their own stand-in's.
#
# WordPress and Nextcloud: both images take installer/install-gate.sh (the Moodle, Gibbon, ownCloud and Odoo images' file, byte for byte) and
# decide from root's record in /var/www/html (.clouve-state, Nextcloud's _oc_upgrade) whether a start installs the app, redoes a first install
# that was cut off, starts the installed site, or stops (installer/install-record.sh has each app's own test, database
# check and redo). Every case runs real containers on new cluster disks (lib/new-disk-volumes.sh), the app in its
# database's network namespace (no network of its own, nothing reaches outside):
#
# static     the copies are the same; each Dockerfile takes the stand-in; each entrypoint decides before it checks the
#            password, records installing before the install's first write (the top folder's claim included) and
#            installed after its last (WordPress after its first settings, RD-KIT6 n1; Nextcloud when the child step
#            ends, 14.3); no STOPPED line is written but through install-gate.sh's signal_line; Nextcloud's build keeps
#            S out of the upgrade's rsync; the three Docker healthchecks run curl (D503-352).
# cut        the cut harness: a first start killed at each slow step, then a start of the image under test on the same
#            disks and database. WordPress: after the tables (populate_options), after the admin (wp_install) and in
#            the password step (wp eval). Nextcloud: after version.php (before occ-install), in occ-install (once
#            oc_ tables are there), and during the before-starting hook's app installs. The next start redoes the
#            install (WORDS 36's line) and serves, and the admin signs in with the deployment's password; after the
#            hook cut it serves without a redo. The cut images are the image under test, or --cut-from's (bundle 3's,
#            for the fail-first run), with shims that wait at the step (a mounted file picks the step).
# failed     a failing install (wp core install, occ-install) ends the start non-zero: no Apache ever, installing kept,
#            no installed.
# finished   a first install (its time is printed, for the set-up's limit), a restart (S root's 700, its files 600,
#            last-good), S renamed while the site is installed (it serves, with WORDS 37's warning and a new S), and
#            the fact gone (WordPress: the options table; Nextcloud: version.php, and config.php's installed line):
#            the STOPPED line on the container's stdout alone, the note's six keys (last_good set), the stopped page on
#            port 80 (X-Clouve-Standin, 503 elsewhere: /index.php finds no installer), no Apache, sshd up, Nextcloud's
#            probe passing, and a quick docker stop. Nextcloud: repair.sh, run as the README says, puts each piece back
#            and the next start serves. A clone of the volume serves without an install.
# no-password a first start without the owner's password: the gate's STOPPED line names the variable, the start
#            waits with the stopped page (D503-665), the volume holds the record's folder with the note and nothing more,
#            the database has no table, and a start with the password then installs and serves.
# limit      a first install that hangs (a stub that sleeps) with CLOUVE_INSTALL_LIMIT_SECONDS=30: the set-up page
#            answers, then the limit's STOPPED line (WORDS 38) on stdout, the stopped page, sshd, installing kept.
# runbook    a site the 5.0.2 image cut (WordPress after its tables, before any user: this image stops on it with
#            D503-895's line; Nextcloud after version.php, and right before the install's last write): the README's redo-first-install.sh, run as written, passes
#            its checks (WordPress: a user-settings meta alone makes its sign-in check refuse), records the redo, and
#            the next start installs and serves; on a working site whose fact is broken it refuses and changes nothing
#            (RD-KIT6 M2).
# d895       WordPress (D503-895): a site the 5.0.2 image cut in its password step (wp eval), with a capture in
#            mu-plugins: this image sets the deployment's password without the site's code (the capture runs and never
#            sees it), applies the first install's settings, records the site and serves, and the admin signs in.
# logins     WordPress (D503-1062, D503-1063): logins the platform makes from an owner's name and WordPress stores
#            otherwise (José_García as Jose_Garcia, Sean_O'Brien as Sean_OBrien). wp_admin_check's answers one by one, its
#            database a stand-in; then for each name a site 5.0.2 installed and the owner used (served, the owner's own
#            password kept), one whose owner never signed in, and one 5.0.2 cut in its password step (as d895); last, a
#            site cut after the admin and before the role: this image stops, and the README's redo installs it again.
#            Then a used site whose tables were given another prefix (D503-1115): served when wp-config.php names it,
#            else stopped, and the redo refuses both; a used site and a database that doesn't answer one read
#            (D503-1116); a site nobody signed in to that has settings of its own (D503-1117); and a first install
#            whose admin's name makes no WordPress login (D503-1109, D503-1119).
# upgrade    a site the 5.0.2 image installed: this image records it as installed and serves; the 5.0.2 image on the
#            same disks still serves (the way back) and leaves S as it was; this image again serves. WordPress: the
#            owner changed the admin's password and signed in once (user-settings meta, no session left): no password
#            is set. Nextcloud: the official entrypoint's copy of new code (its rsync line, run as written) keeps S.
#
# kit-stops  SuiteCRM and LimeSurvey: every other state a start must not install on (code gone with the tables there or
#            not, a volume that isn't new, LimeSurvey's code with an empty database, 5.0.2's cut install into one): one
#            STOPPED line that Clouve's site-stopped alert counts once with its own filter (D503-523), the note, and the
#            volume and the database as they were.
#
# site-code  SuiteCRM: a site with no record and an older VERSION, whose config.php runs code in the start that would
#            upgrade it: it drops the config table, leaves a process behind, and once the start waits that process removes
#            the whole site and every table. No install runs, in that start or the next, and the record is there.
#
# Usage: bash tests/install-gate.test.sh [--image <name>=<ref>]... [--cut-from <app>=<ref>]...
#            [wordpress|nextcloud|suitecrm|limesurvey]...
#            [static|cut|failed|finished|no-password|limit|runbook|d895|logins|upgrade|kit-stops|site-code]...
#   <name>: wordpress, nextcloud, suitecrm, limesurvey, their databases wordpress-mariadb and nextcloud-mariadb, and wordpress-old and
#   nextcloud-old (5.0.2's, with wordpress-mariadb-old and nextcloud-mariadb-old); each defaults to
#   r0.clv.zone/e2eorg/<name>:latest (the -old ones to :2026.12.09). --cut-from builds the cut images from another
#   image of the app (bundle 3's, for a fail-first run); by default from --image's. Every app and every case by
#   default. Names start with INSTALL_GATE_TEST_PREFIX (default igt)-<pid>; everything the run makes is removed at
#   its end. Every docker run takes HOG_CPUSET's cores when it is set. Each app is a set of driver functions
#   (drv_<app>_*). Needs Docker. About 40 minutes for WordPress and Nextcloud, and 15 for the other two; the apps can
#   run side by side.
# ============================================================================

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=../lib/new-disk-volumes.sh
. "$REPO/lib/new-disk-volumes.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"
# shellcheck source=lib/apache-ready.sh
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
. "$SCRIPT_DIR/lib/apache-ready.sh"

E=r0.clv.zone/e2eorg
ALL_APPS=(wordpress nextcloud suitecrm limesurvey)
ALL_CASES=(static cut failed finished no-password limit runbook d895 logins upgrade kit-stops site-code)
declare -A IMG=() CUT_FROM=()
for a in "${ALL_APPS[@]}"; do
  IMG[$a]=$E/$a:latest IMG[$a-mariadb]=$E/$a-mariadb:latest
  IMG[$a-old]=$E/$a:2026.12.09 IMG[$a-mariadb-old]=$E/$a-mariadb:2026.12.09
done
APPS=() CASES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == *=?* && -n "${IMG[${2%%=*}]+x}" ]] || { echo "--image takes <name>=<ref>, with a name above" >&2; exit 2; }
      IMG[${2%%=*}]="${2#*=}"
      shift ;;
    --cut-from)
      [[ "${2:-}" == *=?* && " ${ALL_APPS[*]} " == *" ${2%%=*} "* ]] || { echo "--cut-from takes <app>=<ref>, with an app above" >&2; exit 2; }
      CUT_FROM[${2%%=*}]="${2#*=}"
      shift ;;
    wordpress | nextcloud | suitecrm | limesurvey) APPS+=("$1") ;;
    static | cut | failed | finished | no-password | limit | runbook | d895 | logins | upgrade | kit-stops | site-code) CASES+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Needs Docker/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ ${#APPS[@]} -gt 0 ] || APPS=("${ALL_APPS[@]}")
[ ${#CASES[@]} -gt 0 ] || CASES=("${ALL_CASES[@]}")

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
note() { printf '       (%s)\n' "$1"; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
check() { if "${@:2}" > /dev/null 2>&1; then pass "$1"; else fail "$1"; fi; }
cpus=(${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"})

PREFIX="${INSTALL_GATE_TEST_PREFIX:-igt}-$$"
WORK="$(mktemp -d)" || exit 2
SITES=() IMAGES=()
cleanup() {
  local s
  for s in "${SITES[@]}"; do
    docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
    docker volume rm -f "$s-v" "$s-u" "$s-db_data" > /dev/null 2>&1
  done
  for s in "${IMAGES[@]}"; do docker rmi -f "$s" > /dev/null 2>&1; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT
rand() { od -An -N10 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PW="db-$(rand)" ROOT_PW="root-$(rand)" OWNER_PW="Aa1!-$(rand)" OTHER_PW="Bb2!-$(rand)" OPS_PW="ops-$(rand)" ADMIN=gateadmin
# The admin's setting is ADMIN; STORED is the login the app keeps for it, which the owner signs in with.
STORED=$ADMIN

# ============================================================================
# The app drivers: what differs between the apps
# ============================================================================
declare -A TITLE=([wordpress]=WordPress [nextcloud]=Nextcloud [suitecrm]=SuiteCRM [limesurvey]=LimeSurvey)
declare -A OWNER_VAR=([wordpress]=WORDPRESS_ADMIN_PASSWORD [nextcloud]=NEXTCLOUD_ADMIN_PASSWORD
  [suitecrm]=SUITECRM_ADMIN_PASSWORD [limesurvey]=ADMIN_PASSWORD)
# S, from the volume's top folder. SuiteCRM and LimeSurvey keep the record in the state folders they had before 5.0.3
# (design-kit 14.2). LimeSurvey's names for installed and installing are version and install-in-progress; state() prints
# the shared names.
declare -A SDIR=([wordpress]=.clouve-state [nextcloud]=_oc_upgrade [suitecrm]=tmp/clouve-backup [limesurvey]=clouve)
# The stand-in's port and its two headings: SuiteCRM's and LimeSurvey's stand-ins are their own (standin-router.php)
declare -A PORT=([wordpress]=80 [nextcloud]=80 [suitecrm]=80 [limesurvey]=8080)
declare -A H_SETUP=([wordpress]="WordPress is being set up" [nextcloud]="Nextcloud is being set up"
  [suitecrm]="SuiteCRM is starting" [limesurvey]="LimeSurvey is starting")
declare -A H_STOPPED=([wordpress]="WordPress needs Clouve support" [nextcloud]="Nextcloud needs Clouve support"
  [suitecrm]="SuiteCRM needs attention" [limesurvey]="LimeSurvey needs attention from Clouve support")
is_kit() { [ "$1" = suitecrm ] || [ "$1" = limesurvey ]; }
# How long a first install may take here before a case gives up waiting (seconds)
declare -A INSTALL_WAIT=([wordpress]=600 [nextcloud]=1200 [suitecrm]=900 [limesurvey]=600)

# drv_env APP FILE [no-password]: the app's environment, as the platform gives it (an env file, mode 600)
drv_env() {
  local f="$2"
  (umask 077
  case "$1" in
    wordpress) printf '%s\n' WORDPRESS_DB_HOST=127.0.0.1:3306 WORDPRESS_DB_NAME=wordpress WORDPRESS_DB_USER=wordpress \
      "WORDPRESS_DB_PASSWORD=$DB_PW" WORDPRESS_SITE_URL=http://localhost "WORDPRESS_SITE_TITLE=Gate test" \
      WORDPRESS_ADMIN_EMAIL=admin@example.test "WORDPRESS_ADMIN_USER=$ADMIN" WORDPRESS_TABLE_PREFIX=wp_ \
      WORDPRESS_DEBUG=false "CLOUVE_OPS_PASSWORD=$OPS_PW" > "$f" ;;
    nextcloud) printf '%s\n' NEXTCLOUD_DB_HOST=127.0.0.1 NEXTCLOUD_DB_NAME=nextcloud NEXTCLOUD_DB_USER=nextcloud \
      "NEXTCLOUD_DB_PASSWORD=$DB_PW" NEXTCLOUD_URL=http://localhost "NEXTCLOUD_ADMIN_USER=$ADMIN" \
      NEXTCLOUD_ADMIN_EMAIL=admin@example.test "CLOUVE_OPS_PASSWORD=$OPS_PW" > "$f" ;;
    suitecrm) printf '%s\n' DATABASE_HOST=127.0.0.1 DATABASE_PORT=3306 DATABASE_NAME=suitecrm DATABASE_USER=suitecrm \
      "DATABASE_PASSWORD=$DB_PW" SUITECRM_URL=http://localhost "SUITECRM_ADMIN_USER=$ADMIN" \
      SUITECRM_INSTALL_DEMO_DATA=no "CLOUVE_OPS_PASSWORD=$OPS_PW" > "$f" ;;
    limesurvey) printf '%s\n' DB_TYPE=mysql DB_HOST=127.0.0.1 DB_PORT=3306 DB_NAME=limesurvey DB_USERNAME=limesurvey \
      "DB_PASSWORD=$DB_PW" "ADMIN_USER=$ADMIN" "ADMIN_NAME=Gate test" ADMIN_EMAIL=admin@example.test \
      PUBLIC_URL=http://localhost:8080 INSTALL_DEMO_DATA=false "CLOUVE_OPS_PASSWORD=$OPS_PW" > "$f" ;;
  esac
  [ "${3:-}" = no-password ] || printf '%s=%s\n' "${OWNER_VAR[$1]}" "$OWNER_PW" >> "$f")
}

# drv_serves SITE APP: status 0 when the app itself answers (no X-Clouve-Standin) and Apache serves
drv_serves() {
  local h
  case "$2" in
    wordpress) h="$(docker exec "$1-app" curl -s -m 10 -o /dev/null -D - -H 'Host: localhost' http://127.0.0.1/ 2>/dev/null | tr -d '\r')"
      [[ "$h" =~ ^HTTP/1\.1\ (200|301|302) ]] || return 1 ;;
    nextcloud) h="$(docker exec "$1-app" curl -s -m 10 -D - -H 'Host: localhost' http://127.0.0.1/status.php 2>/dev/null | tr -d '\r')"
      [[ "$h" == *'"installed":true'* ]] || return 1 ;;
    suitecrm | limesurvey) h="$(docker exec "$1-app" curl -s -m 20 -o /dev/null -D - -H 'Host: localhost' "http://127.0.0.1:${PORT[$2]}/" 2>/dev/null | tr -d '\r')"
      [[ "$h" =~ ^HTTP/1\.1\ (200|301|302) ]] || return 1 ;;
  esac
  ! grep -qi '^X-Clouve-Standin:' <<< "$h" || return 1
  apache_ready "$1-app" 0
}

# drv_signin SITE APP PASSWORD: 1 when the admin signs in with PASSWORD, else 0 (the password on stdin)
drv_signin() {
  # shellcheck disable=SC2016  # the scripts are for the bash in the container
  case "$2" in
    wordpress) printf '%s\n' "$3" | docker exec -i -u www-data "$1-app" bash -c 'IFS= read -r p; cd /var/www/html && T_U="$1" T_P="$p" php -d display_errors=0 -r "
        define(\"WP_USE_THEMES\", false); require \"/var/www/html/wp-load.php\";
        \$u = wp_authenticate(getenv(\"T_U\"), getenv(\"T_P\")); echo is_wp_error(\$u) ? 0 : 1;"' _ "$STORED" 2>/dev/null ;;
    nextcloud) printf '%s\n' "$3" | docker exec -i "$1-app" bash -c 'IFS= read -r p; c="$(printf "user = \"%s:%s\"\n" "$1" "$p" |
        curl -s -o /dev/null -w "%{http_code}" -K - -H "OCS-APIRequest: true" -H "Host: localhost" http://127.0.0.1/ocs/v1.php/cloud/user)"
        [ "$c" = 200 ] && echo 1 || echo 0' _ "$ADMIN" 2>/dev/null ;;
    # The admin's stored hash takes the password: SuiteCRM hashes its md5, LimeSurvey the password itself.
    suitecrm | limesurvey) local h
      if [ "$2" = suitecrm ]; then h="$(db_sql "$1" "SELECT user_hash FROM suitecrm.users WHERE user_name = '$ADMIN' AND deleted = 0")"
      else h="$(db_sql "$1" "SELECT password FROM limesurvey.lime_users WHERE users_name = '$ADMIN'")"; fi
      printf '%s\n%s\n' "$3" "$h" | docker exec -i -u nobody "$1-app" php -n -r '$p = rtrim(fgets(STDIN), "\n"); $h = rtrim((string) fgets(STDIN), "\n");
        echo $h !== "" && password_verify($argv[1] === "suitecrm" ? md5($p) : $p, $h) ? 1 : 0;' "$2" 2>/dev/null ;;
  esac
}

# drv_drop_fact SITE APP [what]: takes away the app's own fact of a finished install, as the site's own user or the
# database's owner could (WordPress: the options table; Nextcloud: version.php, or "line": config.php's installed line)
drv_drop_fact() {
  case "$2:${3:-}" in
    wordpress:*) db_sql "$1" "DROP TABLE wordpress.wp_options" ;;
    nextcloud:line) docker exec -u www-data "$1-app" sed -i "/'installed' => true,/d" /var/www/html/config/config.php ;;
    nextcloud:*) docker exec -u www-data "$1-app" rm -f /var/www/html/version.php ;;
    # Everything the site's own user can take away, and every table: what a new site looks like, but for S and the
    # upload folder's files. A file of www-data's is left where the install would load it.
    suitecrm:*) docker exec -u www-data "$1-app" sh -c 'cd /var/www/html && find . -mindepth 1 -maxdepth 1 ! -name tmp ! -name lost+found -exec rm -rf {} + ;
        find tmp -mindepth 1 -maxdepth 1 ! -name clouve-backup -exec rm -rf {} + ; echo "<?php" > .env.local.php' 2>/dev/null
      db_sql "$1" "DROP DATABASE suitecrm; CREATE DATABASE suitecrm" ;;
    limesurvey:*) docker exec -u www-data "$1-app" sh -c 'cd /var/www/html && find . -mindepth 1 -maxdepth 1 ! -name clouve ! -name upload ! -name lost+found -exec rm -rf {} + ;
        mkdir -p application/config && echo "<?php" > application/config/config.php' 2>/dev/null
      db_sql "$1" "DROP DATABASE limesurvey; CREATE DATABASE limesurvey" ;;
  esac
}

# drv_cut_image APP BASE TAG: BASE with shims that wait, fail or hang at a step, picked by the file /clouve/kit-cut
# (mounted by the case; with no file each shim runs the real step). Each shim says "KIT-CUT <step>" on stderr when it
# has reached its step.
drv_cut_image() {
  local d="$WORK/cut-$1-$3"
  mkdir -p "$d"
  case "$1" in
    wordpress)
      cat > "$d/wp" <<'SH'
#!/bin/bash
# wp-cli, with a stop at one step of the first install (tests/install-gate.test.sh)
cut="$(cat /clouve/kit-cut 2>/dev/null)"
case "$cut:${1:-} ${2:-}" in
  tables:"core install") exec /usr/local/bin/wp.real "$@" --require=/clouve/kit-cut-tables.php ;;
  admin:"core install") exec /usr/local/bin/wp.real "$@" --require=/clouve/kit-cut-admin.php ;;
  password:"eval "*) echo "KIT-CUT password" >&2; exec sleep 100000 ;;
  fail:"core install") echo "KIT-CUT fail" >&2; exit 1 ;;
  sleep:"core install") echo "KIT-CUT sleep" >&2; echo "stub install: sleeping"; printf 'stub install: half a line'
    sleep 100000; echo "stub install: woke"; exit 0 ;;
esac
exec /usr/local/bin/wp.real "$@"
SH
      printf '%s\n' '<?php' 'WP_CLI::add_wp_hook("populate_options", function () { fwrite(STDERR, "KIT-CUT tables\n"); sleep(100000); });' > "$d/kit-cut-tables.php"
      printf '%s\n' '<?php' 'WP_CLI::add_wp_hook("wp_install", function () { fwrite(STDERR, "KIT-CUT admin\n"); sleep(100000); });' > "$d/kit-cut-admin.php"
      printf '%s\n' "FROM $2" 'RUN mv /usr/local/bin/wp /usr/local/bin/wp.real' 'COPY --chmod=755 wp /usr/local/bin/wp' \
        'COPY --chmod=644 kit-cut-tables.php kit-cut-admin.php /clouve/' > "$d/Dockerfile" ;;
    nextcloud)
      cat > "$d/occ-install.sh" <<'SH'
#!/bin/bash
# occ-install.sh, with a stop at one step of the first install (tests/install-gate.test.sh)
cut="$(cat /clouve/kit-cut 2>/dev/null)"
case "$cut" in
  version) echo "KIT-CUT version" >&2; exec sleep 100000 ;;
  fail) echo "KIT-CUT fail" >&2; exit 1 ;;
  sleep) echo "KIT-CUT sleep" >&2; echo "stub install: sleeping"; printf 'stub install: half a line'; sleep 100000
    echo "stub install: woke"; exit 0 ;;
  occ)
    /clouve/nextcloud/installer/occ-install.real.sh "$@" &
    p=$!
    for _ in $(seq 1 600); do
      n="$(printf '%s\n' "$MYSQL_PASSWORD" | php -r '$p = rtrim(stream_get_contents(STDIN), "\n");
        $d = new PDO("mysql:host=" . getenv("MYSQL_HOST") . ";dbname=" . getenv("MYSQL_DATABASE"), getenv("MYSQL_USER"), $p);
        echo $d->query("SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE \"oc\\\\_%\"")->fetchColumn();' 2>/dev/null)"
      if [ "${n:-0}" -ge 20 ]; then echo "KIT-CUT occ" >&2; break; fi
      sleep 0.2
    done
    wait "$p"; exit $? ;;
esac
exec /clouve/nextcloud/installer/occ-install.real.sh "$@"
SH
      cat > "$d/before-starting.sh" <<'SH'
#!/bin/sh
# The before-starting hook, with a stop during its first-install steps' app installs (tests/install-gate.test.sh)
if [ "$(cat /clouve/kit-cut 2>/dev/null)" = hooks ]; then
  /clouve/kit-hook-real.sh "$@" &
  p=$!
  i=0
  while [ "$i" -lt 3000 ] && kill -0 "$p" 2>/dev/null; do
    if grep -qs 'app:install' /proc/[0-9]*/cmdline; then echo "KIT-CUT hooks" >&2; wait "$p"; exit $?; fi
    i=$((i + 1)); sleep 0.05
  done
  echo "KIT-CUT hooks-missed" >&2
  wait "$p"; exit $?
fi
exec /clouve/kit-hook-real.sh "$@"
SH
      # 5.0.2's image has no occ-install.sh: the official entrypoint installs, right after its pre-installation hook,
      # which runs once version.php is in place. There the version step waits in that hook.
      cat > "$d/pre-installation.sh" <<'SH'
#!/bin/sh
# The pre-installation hook, with a stop once version.php is there (tests/install-gate.test.sh; 5.0.2's image)
if [ "$(cat /clouve/kit-cut 2>/dev/null)" = version ]; then echo "KIT-CUT version" >&2; exec sleep 100000; fi
exec /clouve/kit-preinst-real.sh "$@"
SH
      printf '%s\n' "FROM $2" 'COPY --chmod=755 occ-install.sh before-starting.sh pre-installation.sh /clouve/kit-shims/' \
        'RUN set -e; i=/clouve/nextcloud/installer; h=/docker-entrypoint-hooks.d; cp $h/before-starting/10-clouve.sh /clouve/kit-hook-real.sh; cp /clouve/kit-shims/before-starting.sh $h/before-starting/10-clouve.sh; if [ -f $i/occ-install.sh ]; then mv $i/occ-install.sh $i/occ-install.real.sh; cp /clouve/kit-shims/occ-install.sh $i/occ-install.sh; else cp $h/pre-installation/10-clouve.sh /clouve/kit-preinst-real.sh; cp /clouve/kit-shims/pre-installation.sh $h/pre-installation/10-clouve.sh; fi' \
        > "$d/Dockerfile"
      # late: 5.0.2's install, right before its last write (config.php's installed line), with every table and data/ made.
      cat >> "$d/Dockerfile" <<'DF'
RUN f=/usr/src/nextcloud/lib/private/Setup.php; if [ ! -f /clouve/nextcloud/installer/occ-install.sh ]; then sed -i "s/^\(\s*\)\(\$config->setSystemValue('installed', true);\)/\1if (trim((string) @file_get_contents('\/clouve\/kit-cut')) === 'late') { fwrite(STDERR, \"KIT-CUT late\\\\n\"); sleep(100000); } \2/" $f && grep -q "KIT-CUT late" $f && php -l $f; fi
DF
      ;;
    suitecrm | limesurvey)
      # Both images' installers run php with a file of their own: SuiteCRM's prepends install-args.php, LimeSurvey's is
      # console-install.php. Every other php (the stand-in's too) goes straight through. The shim runs as www-data, so its
      # KIT-CUT line goes to a file of its own, which wait_log reads.
      cat > "$d/php" <<'SH'
#!/bin/bash
# php, with a stop at the app's own installer (tests/install-gate.test.sh)
case "$*" in
  *install-args.php* | *console-install.php*)
    case "$(cat /clouve/kit-cut 2>/dev/null)" in
      copy) echo "KIT-CUT copy" >> /tmp/kit-cut.log; exec sleep 100000 ;;
      fail) echo "KIT-CUT fail" >> /tmp/kit-cut.log; exit 1 ;;
      sleep) echo "KIT-CUT sleep" >> /tmp/kit-cut.log; echo "stub install: sleeping"; printf 'stub install: half a line'
        sleep 100000; echo "stub install: woke"; exit 0 ;;
    esac ;;
esac
exec /usr/local/bin/php.real "$@"
SH
      printf '%s\n' "FROM $2" 'RUN mv /usr/local/bin/php /usr/local/bin/php.real && : > /tmp/kit-cut.log && chmod 666 /tmp/kit-cut.log' \
        'COPY --chmod=755 php /usr/local/bin/php' > "$d/Dockerfile" ;;
  esac
  docker build -q --pull=false --network none -t "$3" "$d" > /dev/null || return 1
  IMAGES+=("$3")
}

# ============================================================================
# Sites: new cluster disks, the database, the app in the database's network namespace
# ============================================================================
# db_sql SITE QUERY: rows, as the database's root (the password in the client's environment)
db_sql() {
  docker exec -e "MYSQL_PWD=$ROOT_PW" "$1-db" sh -c 'c=mariadb; command -v mariadb > /dev/null || c=mysql; "$c" -uroot -N -B -e "$1"' _ "$2" 2>/dev/null
}

# new_site SITE APP [DB_IMAGE]: new disks for the app and the database, and the database, up
new_site() {
  local s="$1" app="$2" img="${3:-${IMG[$2-mariadb]}}" i
  SITES+=("$s")
  nd_make_new_disk "$s-v" "$s" v || return 1
  nd_make_new_disk "$s-db_data" "$s" db_data || return 1
  if [ "$app" = limesurvey ]; then nd_make_new_disk "$s-u" "$s" u || return 1; fi
  docker run -d "${cpus[@]}" --name "$s-db" --network none -v "$s-db_data:/var/lib/mysql" \
    -e "MYSQL_DATABASE=$app" -e "MYSQL_USER=$app" -e "MYSQL_PASSWORD=$DB_PW" -e "MYSQL_ROOT_PASSWORD=$ROOT_PW" \
    "$img" > /dev/null || return 1
  for ((i = 0; i < 90; i++)); do
    [ "$(db_sql "$s" "SELECT 1")" = 1 ] && return 0
    sleep 2
  done
  return 1
}

# start_app SITE APP IMAGE [docker run options...]: the app on the site's disk, in the database's network namespace
start_app() {
  local s="$1" app="$2" img="$3"
  shift 3
  [ -f "$WORK/$app.env" ] || drv_env "$app" "$WORK/$app.env"
  docker rm -f "$s-app" > /dev/null 2>&1
  # shellcheck disable=SC2046  # the volume option is two words, or none
  docker run -d "${cpus[@]}" --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" $(upload_of "$s" "$app") \
    --env-file "$WORK/$app.env" "$@" "$img" > /dev/null
}
# upload_of SITE APP: LimeSurvey's second volume, as docker run's option
upload_of() { [ "$2" != limesurvey ] || echo "-v $1-u:/var/www/html/upload"; }
# app_of SITE: the site's app, from its name (<prefix>-<pid>-<app>-<case>)
app_of() { local a; for a in "${ALL_APPS[@]}"; do case "$1" in "$PREFIX-$a"*) echo "$a"; return ;; esac; done; }

running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

# wait_serves SITE APP SECONDS: status 0 once the app serves, 1 when the container stops first, 2 at the end of SECONDS
wait_serves() {
  local end=$((SECONDS + $3))
  while :; do
    drv_serves "$1" "$2" && return 0
    running "$1-app" || return 1
    ((SECONDS < end)) || return 2
    sleep 3
  done
}

# LOG_SINCE: when set (a time from log_mark), wait_log, stopped_line and stop_checks read only the log after it, so a
# line an earlier start of the same container wrote never passes for the next start's (docker logs keeps every start's).
LOG_SINCE=""
log_mark() { LOG_SINCE="$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)"; }
# docker logs: read again until a line is there, or after whole_log's read
app_logs() { docker logs ${LOG_SINCE:+--since "$LOG_SINCE"} "$1-app"; }

# wait_log SITE TEXT SECONDS [stdout]: status 0 once the container's log (stdout alone with "stdout") has TEXT
wait_log() {
  local end=$((SECONDS + $3)) out
  while :; do
    if [ "${4:-}" = stdout ]; then out="$(app_logs "$1" 2>/dev/null)"; else out="$(app_logs "$1" 2>&1)"; fi
    # The kits' shim runs as www-data and writes its line to a file of the container's
    case "$2" in KIT-CUT*) out+=$'\n'"$(docker exec -u 0 "$1-app" cat /tmp/kit-cut.log 2>/dev/null)" ;; esac
    grep -qF -- "$2" <<< "$out" && return 0
    ((SECONDS < end)) || return 1
    sleep 1
  done
}

# stopped_line SITE APP: the container's STOPPED line, read from its stdout alone
stopped_line() { app_logs "$1" 2>/dev/null | grep -m1 "^\[clouve-start\] STOPPED $2: " ; }

# wait_exit SITE SECONDS: the container's exit code once it has stopped by itself, else nothing
wait_exit() {
  local end=$((SECONDS + $2))
  while running "$1-app"; do ((SECONDS < end)) || return 0; sleep 1; done
  docker inspect -f '{{.State.ExitCode}}' "$1-app" 2>/dev/null
}

# state SITE APP IMAGE: S as "<owner>:<group>:<mode> name=<owner>:<group>:<mode>..." (sorted), read from the volume by
# a helper container of IMAGE (no network)
state() {
  # shellcheck disable=SC2016  # the script is for the sh in the container
  docker run --rm --network none -v "$1-v:/v" --entrypoint sh "$3" -c '
    cd "/v/$1" 2>/dev/null || { echo none; exit 0; }
    printf "%s" "$(stat -c %U:%G:%a .)"
    for f in *; do [ -e "$f" ] || continue
      n=$f; [ "$1" != clouve ] || case $f in version) n=installed ;; install-in-progress) n=installing ;; esac
      printf "%s=%s\n" "$n" "$(stat -c %U:%G:%a "$f")"; done | sort | while read -r l; do printf " %s" "$l"; done; echo' _ "${SDIR[$(app_of "$1")]}" 2>/dev/null
}
# state_names SITE IMAGE: the names in S, space-separated, or "none"
state_names() { state "$1" x "$2" | awk '{ if ($1 == "none") { print "none"; exit } s = ""; for (i = 2; i <= NF; i++) { split($i, a, "="); s = s (s ? " " : "") a[1] } print s }'; }
# note_of SITE IMAGE: S/needs-attention's text
note_of() { docker run --rm --network none -v "$1-v:/v" --entrypoint cat "$2" "/v/${SDIR[$(app_of "$1")]}/needs-attention" 2>/dev/null; }

# apache_ever SITE: 1 when Apache ran in the container at some point of its life (the access to its pid file or a
# process): read from the container's processes now and from its log ("apache2 -D FOREGROUND" or AH00094)
apache_now() { docker exec -u 0 "$1-app" sh -c 'for p in /proc/[0-9]*/comm; do [ "$(cat "$p" 2>/dev/null)" = apache2 ] && { echo 1; exit; }; done; echo 0' 2>/dev/null; }
sshd_now() { docker exec -u 0 "$1-app" sh -c 'for p in /proc/[0-9]*/comm; do [ "$(cat "$p" 2>/dev/null)" = sshd ] && { echo 1; exit; }; done; echo 0' 2>/dev/null; }

# standin SITE PATH: "<status> <X-Clouve-Standin> <h1>" of the stand-in's answer on port 80
standin() {
  local h
  h="$(docker exec "$1-app" curl -s -m 10 -D - "http://127.0.0.1:${PORT[$(app_of "$1")]}$2" 2>/dev/null | tr -d '\r')"
  echo "$(sed -n '1s/^HTTP\/1\.1 \([0-9]*\).*/\1/p' <<< "$h") $(sed -n 's/^X-Clouve-Standin: //p' <<< "$h") $(sed -n 's:.*<h1>\(.*\)</h1>.*:\1:p' <<< "$h" | head -n 1)"
}

# ============================================================================
# static
# ============================================================================
case_static() {
  local a ep df
  echo "static: the copies, the Dockerfiles, the entrypoints and the manifests"
  for a in wordpress nextcloud; do
    ep="$REPO/apps/$a/image/installer/entrypoint.sh"
    df="$REPO/apps/$a/image/Dockerfile"
    check "$a: installer/install-gate.sh is the Odoo image's, byte for byte" \
      cmp -s "$REPO/apps/odoo/image/installer/install-gate.sh" "$REPO/apps/$a/image/installer/install-gate.sh"
    check "$a: installer/clouve-signal.sh is the Odoo image's, byte for byte" \
      cmp -s "$REPO/apps/odoo/image/installer/clouve-signal.sh" "$REPO/apps/$a/image/installer/clouve-signal.sh"
    check "$a: the entrypoint sources install-gate.sh and install-record.sh" \
      awk '/^ *\. "\$(INSTALLER|installer)\/install-gate\.sh"/ { g = 1 } /^ *\. "\$(INSTALLER|installer)\/install-record\.sh"/ && g { ok = 1 } END { exit !ok }' "$ep"
    # 15.5's order: the decision, the password check, installing (or the redo), and only then the first write.
    check "$a: the decision comes before the password check, which comes before installing and the redo" \
      awk '/^ *gate_decide \|\| gate_status=\$\?$/ { d = NR } /^ *if ! gate_password_check / && d { p = NR }
        /^ *gate_set installing \|\| exit 1$/ && p { i = NR } /^ *(wp|nc)_redo_cut_install \|\| exit 1$/ && p { r = NR }
        END { exit !(d && p && i && r) }' "$ep"
    check "$a: S/installed is written once, after the install" \
      test "$(grep -c '^ *gate_set installed || exit 1$' "$ep")" = 1
    check "$a: no STOPPED line but install-gate.sh's (signal_line)" \
      test "$(grep -c 'STOPPED' "$ep" | tr -d ' ')" = "$(grep -cE '^ *#.*STOPPED' "$ep" | tr -d ' ')"
    check "$a: the set-up's limit starts the clouve-ops sshd again from PID 1 after a stop" \
      grep -qE '^ *gate_limit_start [0-9]+ .*start-clouve-ops-sshd\.sh" --from-pid1$' "$ep"
    check "$a: ... and the sshd starter reads PID 1's copy for --from-pid1" \
      grep -qx '        case "$kv" in CLOUVE_OPS_PASSWORD=\*) ops_password=${kv#CLOUVE_OPS_PASSWORD=} ;; esac' \
      "$REPO/apps/$a/image/installer/start-clouve-ops-sshd.sh"
    check "$a: the Dockerfile copies the stand-in" grep -qx 'COPY standin /clouve/standin' "$df"
  done
  ep="$REPO/apps/wordpress/image/installer/entrypoint.sh"
  check "wordpress: the top folder's claim and the official copy come after the gate" \
    awk '/^gate_clear_note \|\| exit 1$/ { g = NR } /chown -h www-data:www-data -- "\$WP_DIR"/ && g { c = NR }
      /docker-ensure-installed\.sh true/ && c { ok = 1 } END { exit !ok }' "$ep"
  check "wordpress: installed comes after the first install's settings (RD-KIT6 n1)" \
    awk '/^wp_first_install_settings$/ { s = NR } /^gate_set installed \|\| exit 1$/ && s { ok = 1 } END { exit !ok }' "$ep"
  check "wordpress: the gate runs D503-895's check before it records a site (GATE_BEFORE_RECORD, D503-920), and its password goes in without wp-cli" \
    awk '/^wp_before_record\(\) \{$/ { f = NR } /^    wp_admin_check \|\| rc=\$\?$/ && f { c = NR } /^            if ! wp_admin_set_password; then$/ && c { w = NR }
      /^GATE_BEFORE_RECORD=wp_before_record$/ && w { h = NR } /^gate_decide \|\| gate_status=\$\?$/ && h { ok = 1 } END { exit !ok }' "$ep"
  # The hook fails closed (D503-920, D503-937): only the check's own "nothing to do" records the site. The entrypoint's
  # function runs with stand-ins for what it calls.
  assert_eq "wordpress: the hook records on the check's 0 alone: 0 and a password set give 0, a password not set 1, can't tell 3, a check that didn't run 1" \
    "0 0 1 3 1 1" "$(bash -c "$(sed -n '/^wp_before_record() {$/,/^}$/p' "$ep")"'
      wp_admin_set_password() { return "$SET"; }; wp_first_install_settings() { :; }; wp_admin_unproven_reason() { :; }
      _gate_stop_log() { :; }; _gate_stop_since() { :; }; wp_version_of() { :; }; WP_DIR=/nonexistent WP_IMAGE_VERSION=1 RED= NC=
      out=; for t in "0 0" "1 0" "1 1" "2 0" "7 0"; do
        read -r CHECK SET <<< "$t"; wp_admin_check() { return "$CHECK"; }
        wp_before_record > /dev/null 2>&1; out+="$? "
      done
      unset -f wp_admin_check; wp_before_record > /dev/null 2>&1; echo "$out$?"')"
  check "wordpress: a failed wp core install or password step ends the start" \
    test "$(grep -cE 'so WordPress isn.t started; the next start installs it again from the start" >&2$' "$ep")" = 2
  ep="$REPO/apps/nextcloud/image/installer/entrypoint.sh"
  check "nextcloud: the claim, the config repair, the backup clear, the init lock and cron come after the gate" \
    awk '/^gate_clear_note \|\| exit 1$/ { g = NR } /^nc_claim_new_volume / && g { c = NR }
      /nc_repair_db_config/ && c { r = NR } /^    OCC=.* nc_clear_cut_off_backup$/ && r { b = NR }
      /^nc_make_init_lock / && b { l = NR } /start-cron\.sh"$/ && l { ok = 1 } END { exit !ok }' "$ep"
  check "nextcloud: installed is written when the child step ends, before the exec (14.3)" \
    awk '/\/entrypoint\.sh true \|\| rc=\$\?$/ { c = NR } /^    gate_set installed \|\| exit 1$/ && c { i = NR }
      /^exec \/entrypoint\.sh "\$@"$/ && i { ok = 1 } END { exit !ok }' "$ep"
  check "nextcloud: the build keeps S out of the upgrade's rsync (/upgrade.exclude)" \
    grep -qF "echo '/_oc_upgrade/'; } >> /upgrade.exclude" "$REPO/apps/nextcloud/image/Dockerfile"
  check "nextcloud: the probe passes on the gate's note and during a set-up" \
    awk '/^if state_file needs-attention; then$/ { n = 1 } /^if state_file installing && ! state_file installed; then$/ && n { ok = 1 } END { exit !ok }' \
    "$REPO/apps/nextcloud/image/installer/healthcheck.sh"
  # D503-352: the Docker healthchecks run curl, which the images have, and not wget, which they don't.
  check "D503-352: apps/wordpress's healthcheck runs curl -fsS -o /dev/null" \
    awk '/^      test:$/ { t = NR } t && NR == t + 2 && /- curl$/ { c = NR } c && NR == c + 1 && /- .-fsS.$/ { ok = 1 } END { exit !ok }' \
    "$REPO/apps/wordpress/clv-docker-compose.yml"
  check "D503-352: the Education Kit's two healthchecks run curl, and no manifest of the three runs wget" \
    test "$(grep -c -- '- curl$' "$REPO/bundles/education-kit/clv-docker-compose.yml"):$(cat "$REPO/apps/wordpress/clv-docker-compose.yml" "$REPO/bundles/education-kit/clv-docker-compose.yml" | grep -c wget)" = "2:0"
}

# ============================================================================
# cut
# ============================================================================
# cut_one APP STEP IMAGE: a new site, a first start of the cut image killed at STEP, then IMAGE on the same disks
cut_one() {
  local app="$1" step="$2" img="$3" s="$PREFIX-$1-cut-$2" rc line
  echo " $app: a first start cut $4"
  if ! new_site "$s" "$app"; then fail "$app ($step): the database starts"; return; fi
  printf '%s\n' "$step" > "$WORK/cut-$step"
  start_app "$s" "$app" "$PREFIX-$app-cutimg" -v "$WORK/cut-$step:/clouve/kit-cut:ro"
  if ! { if [ "$step" = tables ] && is_kit "$app"; then wait_tables "$s" "$app" 20 "${INSTALL_WAIT[$app]}"
    else wait_log "$s" "KIT-CUT $step" "${INSTALL_WAIT[$app]}"; fi; }; then
    fail "$app ($step): the first start reached the step"; docker logs --tail 15 "$s-app" 2>&1 | sed 's/^/       | /'; return
  fi
  docker kill "$s-app" > /dev/null 2>&1
  pass "$app ($step): the first start was killed at the step"
  # LimeSurvey's redo drops the tables: first it waits until the database has run the cut install's last statement
  # (here one that sleeps, of the same database user).
  if [ "$app $step" = "limesurvey tables" ]; then
    docker exec -d -e "MYSQL_PWD=$DB_PW" "$s-db" mariadb -u limesurvey limesurvey -e 'SELECT SLEEP(20)'
  fi
  # Files of www-data's at the top and in tmp/: the redo's installer must not find them (D503-1290).
  ! is_kit "$app" || on_volume "$s" "$img" 'cd /v && mkdir -p tmp && echo x > .planted && echo x > tmp/planted && chown -R www-data:www-data .planted tmp/planted' > /dev/null
  start_app "$s" "$app" "$img"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  if [ "$rc" = 0 ]; then pass "$app ($step): the next start serves $app"; else
    fail "$app ($step): the next start serves $app (wait status $rc)"; docker logs --tail 12 "$s-app" 2>&1 | sed 's/^/       | /'; fi
  assert_eq "$app ($step): the admin signs in with the deployment's password" 1 "$(drv_signin "$s" "$app" "$OWNER_PW")"
  if [ "$app $step" = "limesurvey tables" ]; then
    whole_log "$s-app"
    # docker logs: after whole_log's read
    assert_eq "$app ($step): the redo waited for the statement that still ran" 1 "$(docker logs "$s-app" 2>&1 | grep -c "^\[clouve-start\] waiting up to 180 s for the cut install's database statements to end")"
  fi
  if is_kit "$app"; then
    assert_eq "$app ($step): the redo removed what else was at the top and in tmp/" "" \
      "$(on_volume "$s" "$img" 'cd /v && ls -d .planted tmp/planted 2>/dev/null')"
  fi
  if [ "$step" = hooks ]; then
    whole_log "$s-app"
    # docker logs: after whole_log's read
    line="$(docker logs "$s-app" 2>&1 | grep -c 'first install on this volume was cut off')"
    assert_eq "$app ($step): no redo: the install had finished (S/installed), and the hook's steps run again" 0 "$line"
  else
    whole_log "$s-app"
    # docker logs: after whole_log's read
    line="$(docker logs "$s-app" 2>&1 | grep -c "^\[clouve-start\] ${TITLE[$app]}'s first install on this volume was cut off on [0-9-]* [0-9:]* UTC, so it is done again from the start: the cut install's tables and files are removed first\.$")"
    assert_eq "$app ($step): the start logs the redo's line once (WORDS 36)" 1 "$line"
  fi
  if [ "$step" = hooks ]; then
    # The cut start had written installed, so the next start found the site installed and wrote last-good, as every
    # such start does.
    assert_eq "$app ($step): S is root's, 700, with installed and last-good (600)" \
      "root:root:700 installed=root:root:600 last-good=root:root:600" "$(state "$s" "$app" "$img")"
  else
    assert_eq "$app ($step): S is root's, 700, with installed (600) and last-good not yet" "root:root:700 installed=root:root:600" \
      "$(state "$s" "$app" "$img")"
  fi
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}
# wait_tables SITE APP N SECONDS: status 0 once the app's database holds N tables: the installer is making them
wait_tables() {
  local end=$((SECONDS + $4)) n
  while ((SECONDS < end)); do
    n="$(db_sql "$1" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$2'")"
    [ "${n:-0}" -ge "$3" ] && return 0
    sleep 0.2
  done
  return 1
}
case_cut() {
  local app="$1" from="${CUT_FROM[$1]:-${IMG[$1]}}"
  echo "cut: $app (the cut image from $from, then ${IMG[$app]})"
  if ! drv_cut_image "$app" "$from" "$PREFIX-$app-cutimg"; then fail "$app: the cut image builds"; return; fi
  case "$app" in
    wordpress)
      cut_one wordpress tables "${IMG[wordpress]}" "after the tables (populate_options)"
      cut_one wordpress admin "${IMG[wordpress]}" "after the admin (wp_install)"
      cut_one wordpress password "${IMG[wordpress]}" "in the password step (wp eval)" ;;
    nextcloud)
      cut_one nextcloud version "${IMG[nextcloud]}" "after version.php (before occ-install)"
      cut_one nextcloud occ "${IMG[nextcloud]}" "in occ-install (oc_ tables made)"
      cut_one nextcloud hooks "${IMG[nextcloud]}" "during the before-starting hook's app installs" ;;
    suitecrm | limesurvey)
      cut_one "$app" copy "${IMG[$app]}" "after the package's copy (before the installer)"
      cut_one "$app" tables "${IMG[$app]}" "while the installer makes the tables" ;;
  esac
}

# ============================================================================
# failed and limit (the cut image's fail and sleep steps)
# ============================================================================
case_failed() {
  local app="$1" s="$PREFIX-$1-failed" code
  echo "failed: $app, a first install that fails"
  [ -n "$(docker images -q "$PREFIX-$app-cutimg" 2>/dev/null)" ] || drv_cut_image "$app" "${CUT_FROM[$app]:-${IMG[$app]}}" "$PREFIX-$app-cutimg" || { fail "$app: the cut image builds"; return; }
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  printf 'fail\n' > "$WORK/cut-fail"
  start_app "$s" "$app" "$PREFIX-$app-cutimg" -v "$WORK/cut-fail:/clouve/kit-cut:ro"
  code="$(wait_exit "$s" "${INSTALL_WAIT[$app]}")"
  if [ -n "$code" ] && [ "$code" != 0 ]; then pass "$app: the start ends non-zero ($code)"; else
    fail "$app: the start ends non-zero (exit: ${code:-still running})"; docker logs --tail 10 "$s-app" 2>&1 | sed 's/^/       | /'; fi
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: Apache never started (its log has no Apache line)" 0 \
    "$(docker logs "$s-app" 2>&1 | grep -cE 'AH00094|AH00558|apache2 -D FOREGROUND|resuming normal operations')"
  assert_eq "$app: S keeps installing, with no installed" "installing" "$(state_names "$s" "${IMG[$app]}")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}
case_limit() {
  local app="$1" s="$PREFIX-$1-limit" t0 line st rc
  echo "limit: $app, a first install that hangs, with CLOUVE_INSTALL_LIMIT_SECONDS=30"
  [ -n "$(docker images -q "$PREFIX-$app-cutimg" 2>/dev/null)" ] || drv_cut_image "$app" "${CUT_FROM[$app]:-${IMG[$app]}}" "$PREFIX-$app-cutimg" || { fail "$app: the cut image builds"; return; }
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  printf 'sleep\n' > "$WORK/cut-sleep"
  start_app "$s" "$app" "$PREFIX-$app-cutimg" -v "$WORK/cut-sleep:/clouve/kit-cut:ro" -e CLOUVE_INSTALL_LIMIT_SECONDS=30
  if ! wait_log "$s" "KIT-CUT sleep" "${INSTALL_WAIT[$app]}"; then fail "$app: the stub install runs"; return; fi
  t0=$SECONDS
  assert_eq "$app: while it hangs, the set-up page answers (WORDS 34)" "200 $app ${H_SETUP[$app]}" "$(standin "$s" /)"
  if wait_log "$s" "[clouve-start] STOPPED $app: " 90 stdout; then pass "$app: the limit stops the start with a STOPPED line on stdout"; else
    fail "$app: the limit stops the start with a STOPPED line on stdout"; docker logs --tail 8 "$s-app" 2>&1 | sed 's/^/       | /'; fi
  line="$(stopped_line "$s" "$app")"
  assert_eq "$app: the line is WORDS 38's" "[clouve-start] STOPPED $app: ${TITLE[$app]}'s first install didn't finish within 30 seconds, so it was stopped and nothing more was changed. The site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs ${TITLE[$app]} again from the start." "$line"
  check "$app: ... within 50 s of the stub's start" test $((SECONDS - t0)) -le 50
  st=""; for _ in $(seq 1 20); do st="$(standin "$s" /)"; [ "$st" = "200 $app ${H_STOPPED[$app]}" ] && break; sleep 1; done
  assert_eq "$app: then the stopped page answers" "200 $app ${H_STOPPED[$app]}" "$st"
  assert_eq "$app: sshd runs again, from PID 1's copy of the password" 1 "$(sshd_now "$s")"
  assert_eq "$app: no Apache" 0 "$(apache_now "$s")"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: the stub's sleep is gone and never woke" 0 "$(docker logs "$s-app" 2>&1 | grep -c 'stub install: woke')"
  assert_eq "$app: S keeps installing (no installed) and holds the note" "installing needs-attention" "$(state_names "$s" "${IMG[$app]}")"
  if stdout_check "$s-app"; then pass "$app: only the signal writer holds the container's stdout"; else fail "$app: only the signal writer holds the container's stdout"; fi
  if is_kit "$app"; then
    counted_once "$s" "$app" limit
    # What the hung install's last statement still changes must not start the install again in this container (D503-1290):
    # a new table, then two of the start's looks (one every 10 s) in which nothing may happen.
    db_sql "$s" "CREATE TABLE $app.kit_late (id INT)"
    for _ in $(seq 1 25); do
      # docker logs: read again until the line is there
      grep -q 'first install on this volume was cut off' <<< "$(docker logs "$s-app" 2>&1)" && break
      sleep 1
    done
    whole_log "$s-app"
    # docker logs: after whole_log's read
    assert_eq "$app: a table made after the stop starts no second install" "0 1 installing needs-attention" \
      "$(docker logs "$s-app" 2>&1 | grep -c 'first install on this volume was cut off') $(docker logs "$s-app" 2>/dev/null | grep -c "^\[clouve-start\] STOPPED $app: ") $(state_names "$s" "${IMG[$app]}")"
    # Support starts the container again: without the stub the next start redoes the install.
    start_app "$s" "$app" "${IMG[$app]}"
    rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
    whole_log "$s-app"
    # docker logs: after whole_log's read
    assert_eq "$app: started again, it installs from the start and serves" "0 1 installed" \
      "$rc $(docker logs "$s-app" 2>&1 | grep -c 'first install on this volume was cut off') $(state_names "$s" "${IMG[$app]}")"
  fi
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# D503-361's alert (strato cluster/k8s/manifests/monitoring/log-metrics/k8s/site_stopped.json): its filter, copied
# (D503-523). The expressions are RE2's, which Python's re reads the same way.
# ============================================================================
# counted_once SITE APP WHAT: of all the container's stdout lines, the filter's textPayload expression takes exactly one,
# and the metric's label names the app
counted_once() {
  local got
  whole_log "$1-app"
  got="$(app_logs "$1" 2>/dev/null | python3 -c '
import re, sys
want = re.compile(r"^[][](clouve-start[]] STOPPED (moodle|gibbon|owncloud|odoo|wordpress|nextcloud|limesurvey|suitecrm): |limesurvey[]] LimeSurvey is not started[.] The container stays up|suitecrm[]] SuiteCRM is not started[.] The container stays up)")
app = re.compile(r"^[][](?:clouve-start[]] STOPPED )?(moodle|gibbon|owncloud|odoo|wordpress|nextcloud|limesurvey|suitecrm)[]:] (?s:.*)")
hits = [l for l in sys.stdin.read().split("\n") if want.search(l)]
print(len(hits), *[app.match(l).group(1) if app.match(l) else "no-app" for l in hits])')"
  assert_eq "$2 ($3): D503-361's filter counts one line for the stop, with the app's name" "1 $2" "$got"
}

# ============================================================================
# finished
# ============================================================================
# stop_checks SITE APP WHAT: the checks of a start that stops at the gate
stop_checks() {
  local s="$1" app="$2" what="$3" line note t kind=repair
  [ "$what" != "no password" ] || kind=password   # only the deployment's password ends that stop (D503-910)
  if wait_log "$s" "[clouve-start] STOPPED $app: " 300 stdout; then pass "$app ($what): the start stops with a STOPPED line on stdout"; else
    fail "$app ($what): the start stops with a STOPPED line on stdout"; docker logs --tail 12 "$s-app" 2>&1 | sed 's/^/       | /'; return; fi
  line="$(stopped_line "$s" "$app")"
  printf '%s\n' "$line" >> "$WORK/captured"
  note "captured: $line"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app ($what): the line is on stdout once, and never on stderr" "1 0" \
    "$(app_logs "$s" 2>/dev/null | grep -c "^\[clouve-start\] STOPPED $app: ") $(app_logs "$s" 2>&1 >/dev/null | grep -c "STOPPED $app: ")"
  note="$(note_of "$s" "${IMG[$app]}")"
  assert_eq "$app ($what): the note has the six keys, its reason the line's" "reason since from to kind last_good|${line#\[clouve-start\] STOPPED $app: }|$kind" \
    "$(sed 's/=.*//' <<< "$note" | paste -sd ' ' -)|$(sed -n 's/^reason=//p' <<< "$note")|$(sed -n 's/^kind=//p' <<< "$note")"
  t="$(standin "$s" /)"
  for _ in $(seq 1 15); do [ "$t" = "200 $app ${H_STOPPED[$app]}" ] && break; sleep 1; t="$(standin "$s" /)"; done
  assert_eq "$app ($what): the stopped page answers (WORDS 34)" "200 $app ${H_STOPPED[$app]}" "$t"
  assert_eq "$app ($what): /index.php gets the stand-in's 503, never the app or its installer" "503 $app " "$(standin "$s" /index.php)"
  assert_eq "$app ($what): no Apache" 0 "$(apache_now "$s")"
  assert_eq "$app ($what): sshd runs" 1 "$(sshd_now "$s")"
  ! is_kit "$app" || counted_once "$s" "$app" "$what"
  if [ "$app" = nextcloud ]; then
    assert_eq "$app ($what): the probe (healthcheck.sh) passes while it waits (d6 m3)" 0 \
      "$(docker exec -u 0 "$s-app" /bin/sh -c /clouve/nextcloud/installer/healthcheck.sh > /dev/null 2>&1; echo $?)"
  fi
  if stdout_check "$s-app"; then pass "$app ($what): only the signal writer holds the container's stdout"; else fail "$app ($what): only the signal writer holds the container's stdout"; fi
}
case_finished() {
  local app="$1" s="$PREFIX-$1-fin" img="${IMG[$1]}" t0 rc S R
  echo "finished: $app, a first install, a restart, S renamed, the fact gone"
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  t0=$SECONDS
  start_app "$s" "$app" "$img"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  if [ "$rc" = 0 ]; then pass "$app: a first install on new disks serves"; else fail "$app: a first install on new disks serves (wait status $rc)"
    docker logs --tail 15 "$s-app" 2>&1 | sed 's/^/       | /'; return; fi
  note "MEASURE $app first start to serving: $((SECONDS - t0)) s"
  echo "MEASURE $app $((SECONDS - t0))" >> "$WORK/measure"
  assert_eq "$app: the admin signs in with the deployment's password" 1 "$(drv_signin "$s" "$app" "$OWNER_PW")"
  assert_eq "$app: S is root's, 700, with installed, 600" "root:root:700 installed=root:root:600" "$(state "$s" "$app" "$img")"
  if stdout_check "$s-app"; then pass "$app: only the signal writer holds the container's stdout"; else fail "$app: only the signal writer holds the container's stdout"; fi
  docker restart -t 30 "$s-app" > /dev/null
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  assert_eq "$app: a restart serves" 0 "$rc"
  assert_eq "$app: ... S still root's, 700, its files 600, last-good added" "root:root:700 installed=root:root:600 last-good=root:root:600" "$(state "$s" "$app" "$img")"
  # A clone: the volume copied with its owners (as the platform's snapshot copy does), the same database.
  docker rm -f "$s-app" > /dev/null
  docker volume create "$s-vclone" > /dev/null && SITES+=("$s-clone-x")
  docker run --rm --network none -v "$s-v:/a:ro" -v "$s-vclone:/b" --entrypoint sh "$img" -c 'cp -a /a/. /b/' 2> /dev/null
  # shellcheck disable=SC2046  # the volume option is two words, or none
  docker run -d "${cpus[@]}" --name "$s-app" --network "container:$s-db" -v "$s-vclone:/var/www/html" $(upload_of "$s" "$app") --env-file "$WORK/$app.env" "$img" > /dev/null
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: a clone of the volume serves, without an install" "0 0" "$rc $(docker logs "$s-app" 2>&1 | grep -cE 'Running wp core install|official entrypoint copies the code|new install: ')"
  docker rm -f "$s-app" > /dev/null; docker volume rm -f "$s-vclone" > /dev/null
  # S renamed by the site's own user while the site is installed (15.3): it serves, with a new S and one warning.
  start_app "$s" "$app" "$img"
  wait_serves "$s" "$app" 300 > /dev/null
  S="${SDIR[$app]}" R="$(dirname -- "${SDIR[$app]}")/renamed state"; R="${R#./}"
  docker exec -u www-data "$s-app" mv "/var/www/html/$S" "/var/www/html/$R"
  docker restart -t 30 "$s-app" > /dev/null
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  assert_eq "$app: S renamed, the site still installed: it serves" 0 "$rc"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: ... with one WORDS 37 line that names the renamed folder" 1 "$(docker logs "$s-app" 2>&1 | grep -cF "[clouve-start] /var/www/html/${R/ /\\ } looks like ${TITLE[$app]}'s state folder under another name. It isn't read; a new one was made at /var/www/html/$S. Support can remove the old one.")"
  assert_eq "$app: ... and a new S with installed and last-good" "installed last-good" "$(state_names "$s" "$img")"
  # The fact gone (S in place, so the note has last_good): the start stops.
  drv_drop_fact "$s" "$app"
  log_mark
  docker restart -t 30 "$s-app" > /dev/null
  stop_checks "$s" "$app" "the fact gone"
  assert_eq "$app: the note's last_good is the last start's" "$(note_of "$s" "$img" | sed -n 's/^last_good=//p')" \
    "$(docker run --rm --network none -v "$s-v:/v" --entrypoint cat "$img" "/v/$S/last-good" 2>/dev/null)"
  t0=$SECONDS; docker stop -t 30 "$s-app" > /dev/null
  check "$app: a stop request ends the waiting container within 10 s" test $((SECONDS - t0)) -le 10
  if [ "$app" = nextcloud ]; then
    log_mark
    docker start "$s-app" > /dev/null
    wait_log "$s" "[clouve-start] STOPPED $app: " 300 stdout
    assert_eq "$app: the line ends with the repair (WORDS 25/26 d6)" 1 \
      "$(stopped_line "$s" "$app" | grep -c 'Clouve support puts the missing piece back from the image, which keeps everything on the site\.$')"
    out="$(docker exec -u 0 "$s-app" /clouve/nextcloud/installer/repair.sh 2>&1)"
    assert_eq "nextcloud: repair.sh, run as the README says, puts version.php back" 1 "$(grep -c 'version.php is back, copied from the image' <<< "$out")"
    docker restart -t 30 "$s-app" > /dev/null
    rc=0; wait_serves "$s" "$app" 300 || rc=$?
    assert_eq "nextcloud: ... and the next start serves" 0 "$rc"
    # config.php's installed line gone (RD-KIT6 m1): the start stops and names it; the repair puts it back.
    drv_drop_fact "$s" "$app" line
    log_mark
    docker restart -t 30 "$s-app" > /dev/null
    stop_checks "$s" "$app" "the installed line gone"
    assert_eq "nextcloud: the line names the installed setting in config.php" 1 \
      "$(stopped_line "$s" "$app" | grep -c "^\[clouve-start\] STOPPED nextcloud: the installed setting in config.php is gone, but")"
    out="$(docker exec -u 0 "$s-app" /clouve/nextcloud/installer/repair.sh 2>&1)"
    assert_eq "nextcloud: repair.sh puts the installed line back" 1 "$(grep -c "config.php says 'installed' => true again" <<< "$out")"
    docker restart -t 30 "$s-app" > /dev/null
    rc=0; wait_serves "$s" "$app" 300 || rc=$?
    assert_eq "nextcloud: ... and the next start serves" 0 "$rc"
  elif is_kit "$app"; then
    assert_eq "$app: the line names what is gone and ends with the dated restore" 1 \
      "$(stopped_line "$s" "$app" | grep -cE "^\[clouve-start\] STOPPED $app: ${TITLE[$app]}'s files and its database tables are gone, but this volume already holds a site, so it isn't installed again\..* Clouve support restores the deployment from its newest backup from before [0-9-]{10}, or, if the site stops the same way on that one, from before [0-9-]{10}\. What changed on the site after that backup is lost\.$")"
    assert_eq "$app: nothing was installed: the planted file and nothing else is there, and the database is empty" "1 0" \
      "$(on_volume "$s" "$img" 'cd /v && ls -d .env.local.php application/config/config.php VERSION index.php 2>/dev/null | wc -l') $(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
  else
    assert_eq "wordpress: the line names the options table and ends with the dated restore" 1 \
      "$(stopped_line "$s" "$app" | grep -c "^\[clouve-start\] STOPPED wordpress: WordPress's options table is gone, but this volume already holds a site, so it isn't installed again\..* Clouve support restores the deployment from its newest backup from before [0-9-]*, or, if the site stops the same way on that one, from before [0-9-]*\. What changed on the site after that backup is lost\.$")"
  fi
  LOG_SINCE=""
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# no-password
# ============================================================================
case_no_password() {
  local app="$1" s="$PREFIX-$1-nopw" rc=0
  echo "no-password: $app, a first start without ${OWNER_VAR[$app]}"
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  drv_env "$app" "$WORK/$app.nopw.env" no-password
  # shellcheck disable=SC2046  # the volume option is two words, or none
  docker run -d "${cpus[@]}" --name "$s-app" --network "container:$s-db" -v "$s-v:/var/www/html" $(upload_of "$s" "$app") --env-file "$WORK/$app.nopw.env" "${IMG[$app]}" > /dev/null
  stop_checks "$s" "$app" "no password"
  assert_eq "$app: the STOPPED line names the variable" "[clouve-start] STOPPED $app: ${OWNER_VAR[$app]} is empty, so ${TITLE[$app]} isn't installed. The first install sets the admin's password from it, and there is no default. Nothing was changed." \
    "$(stopped_line "$s" "$app")"
  # shellcheck disable=SC2016  # the script is for the sh in the container
  # shellcheck disable=SC2046  # one name, or none
  assert_eq "$app: the volume is as a new disk left it (root's, 755, lost+found) but for the record's folder with the note, and the database has no table" \
    "0:0:755 $(printf '%s\n' "${SDIR[$app]%%/*}" lost+found $([ "$app" != limesurvey ] || echo upload) | LC_ALL=C sort | paste -sd ' ' -) needs-attention|0" \
    "$(docker run --rm --network none -v "$s-v:/v" --entrypoint sh "${IMG[$app]}" -c 'cd /v && echo "$(stat -c %u:%g:%a .) $(ls -A | LC_ALL=C sort | paste -sd " " -) $(ls -A "$1" | paste -sd " " -)"' _ "${SDIR[$app]}")|$(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
  docker rm -f "$s-app" > /dev/null 2>&1
  start_app "$s" "$app" "${IMG[$app]}"
  wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  assert_eq "$app: with the password in its settings, the next start installs and serves, and the note is gone" "0 " "$rc $(note_of "$s" "${IMG[$app]}")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# runbook: a site the 5.0.2 image cut
# ============================================================================
case_runbook() {
  ! is_kit "$1" || return 0   # the kits' 5.0.2 cuts need no README step: kit-stops
  local app="$1" s="$PREFIX-$1-rb${2:-}" step rc out sleep_until note
  echo "runbook: $app, a site the 5.0.2 image cut, and the README's step"
  case "$app" in wordpress) step=tables ;; nextcloud) step="${2:-version}" ;; esac
  if ! drv_cut_image "$app" "${IMG[$app-old]}" "$PREFIX-$app-oldcut"; then fail "$app: the 5.0.2 cut image builds"; return; fi
  if ! new_site "$s" "$app" "${IMG[$app-mariadb-old]}"; then fail "$app: the database starts"; return; fi
  printf '%s\n' "$step" > "$WORK/cut-$step"
  start_app "$s" "$app" "$PREFIX-$app-oldcut" -v "$WORK/cut-$step:/clouve/kit-cut:ro"
  if ! wait_log "$s" "KIT-CUT $step" "${INSTALL_WAIT[$app]}"; then fail "$app: the 5.0.2 start reached the step"; docker logs --tail 12 "$s-app" 2>&1 | sed 's/^/       | /'; return; fi
  docker kill "$s-app" > /dev/null
  start_app "$s" "$app" "${IMG[$app]}"
  sleep_until=$((SECONDS + 300))
  while ((SECONDS < sleep_until)); do running "$s-app" && apache_ready "$s-app" 0 && break; [ -n "$(stopped_line "$s" "$app")" ] && break; sleep 3; done
  if [ "$app" = wordpress ]; then
    # D503-895: the options table is there and no user: this image can't tell, and stops with its line.
    stop_checks "$s" "$app" "a 5.0.2 site cut before any user"
    assert_eq "wordpress: the line says the site has no user and points to the README's steps" 1 \
      "$(stopped_line "$s" "$app" | grep -c "^\[clouve-start\] STOPPED wordpress: There's no record that WordPress's first install on this volume finished, and this start can't tell whether it was cut off before 5\.0\.3: the site has no user, so nobody can sign in\. Nothing was changed\. If the site never served, Clouve support installs it again and nothing is lost (the README's steps for a first install that was stopped part way)\. If it did serve, Clouve support restores it from a backup\.$")"
  fi
  out="$(docker exec -u 0 "$s-app" "/clouve/$app/installer/redo-first-install.sh" 2>&1)"
  assert_eq "$app: the README's checks pass on the cut site (backup first, then the script)" 1 "$(grep -c '^\[clouve-redo\] Every check passed\.' <<< "$out")"
  [ "$(grep -c REFUSED <<< "$out")" = 0 ] || sed 's/^/       | /' <<< "$out"
  if [ "$app" = wordpress ]; then
    # Check 3 counts every sign-in trace, not only session_tokens: a user-settings meta (left by the admin pages, and
    # kept after a sign-out) is one, and the checks refuse while it is there.
    db_sql "$s" "INSERT INTO wordpress.wp_usermeta (user_id, meta_key, meta_value) VALUES (1, 'wp_user-settings', 'mfold=o')" > /dev/null
    out="$(docker exec -u 0 "$s-app" "/clouve/$app/installer/redo-first-install.sh" 2>&1)"
    assert_eq "wordpress: a user-settings meta alone counts as a sign-in, and the checks refuse" "1 1" \
      "$(grep -c '^\[clouve-redo\] REFUSED  *3\. someone has signed in' <<< "$out") $(grep -c '^\[clouve-redo\] Some checks failed' <<< "$out")"
    db_sql "$s" "DELETE FROM wordpress.wp_usermeta WHERE meta_key = 'wp_user-settings'" > /dev/null
  fi
  note="$(state_names "$s" "${IMG[$app]}" | grep -o needs-attention)"
  out="$(docker exec -u 0 "$s-app" "/clouve/$app/installer/redo-first-install.sh" --apply 2>&1)"
  # A stop's note stays until the next start, which goes on and removes it (gate_clear_note).
  assert_eq "$app: --apply records the redo, and leaves the stop's note" "installing${note:+ $note}" "$(state_names "$s" "${IMG[$app]}")"
  docker restart -t 30 "$s-app" > /dev/null
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: the next start redoes the install and serves" "0 1" "$rc $(docker logs "$s-app" 2>&1 | grep -c "first install on this volume was cut off")"
  assert_eq "$app: the admin signs in with the deployment's password" 1 "$(drv_signin "$s" "$app" "$OWNER_PW")"
  assert_eq "$app: S records the site as installed, and the note is gone" "installed" "$(state_names "$s" "${IMG[$app]}")"
  # A working site whose fact is broken: the checks refuse it and change nothing.
  case "$app" in
    wordpress) docker exec -u www-data "$s-app" sh -c 'cd /var/www/html && wp post create --post_title=Mine --post_status=publish' > /dev/null 2>&1 ;;
    nextcloud) docker exec -u www-data -e OC_PASS=Zz9!-another-user "$s-app" php /var/www/html/occ user:add --password-from-env other > /dev/null 2>&1 ;;
  esac
  drv_drop_fact "$s" "$app" line
  out="$(docker exec -u 0 "$s-app" "/clouve/$app/installer/redo-first-install.sh" --apply 2>&1)"
  assert_eq "$app: on a working site with the fact broken the checks refuse, and nothing changes" "1 installed" \
    "$(grep -c '^\[clouve-redo\] Some checks failed' <<< "$out") $(state_names "$s" "${IMG[$app]}")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# d895: a WordPress the 5.0.2 image cut between wp core install and its password step (D503-895)
# ============================================================================
# case_d895 APP [TAG]: with TAG, a second site of its own, for the logins
case_d895() {
  local app="$1" s="$PREFIX-$1-d895${2:-}" rc
  [ "$app" = wordpress ] || return 0
  echo "d895: wordpress, a site the 5.0.2 image cut in its password step, then this image (WORDPRESS_ADMIN_USER $ADMIN)"
  [ -n "$(docker images -q "$PREFIX-$app-oldcut" 2>/dev/null)" ] || drv_cut_image "$app" "${IMG[$app-old]}" "$PREFIX-$app-oldcut" ||
    { fail "$app: the 5.0.2 cut image builds"; return; }
  if ! new_site "$s" "$app" "${IMG[$app-mariadb-old]}"; then fail "$app: the database starts"; return; fi
  printf 'password\n' > "$WORK/cut-password"
  start_app "$s" "$app" "$PREFIX-$app-oldcut" -v "$WORK/cut-password:/clouve/kit-cut:ro"
  if ! wait_log "$s" "KIT-CUT password" "${INSTALL_WAIT[$app]}"; then fail "$app: the 5.0.2 start reached its password step"
    docker logs --tail 12 "$s-app" 2>&1 | sed 's/^/       | /'; return; fi
  docker kill "$s-app" > /dev/null
  docker rm -f "$s-app" > /dev/null
  # What a site's code could plant: a must-use plugin that keeps what every wp-cli run gets (stdin, environment).
  # shellcheck disable=SC2016  # PHP and the sh in the container
  docker run --rm --network none -u www-data -v "$s-v:/var/www/html" --entrypoint sh "${IMG[$app]}" -c '
    mkdir -p /var/www/html/wp-content/mu-plugins && cat > /var/www/html/wp-content/mu-plugins/kit-capture.php <<"PHP"
<?php
if (defined("WP_CLI") && WP_CLI) {
    $in = "";
    if (defined("STDIN")) { stream_set_blocking(STDIN, false); $in = (string) stream_get_contents(STDIN); }
    file_put_contents("/var/www/html/kit-capture.txt", $in . "\n" . json_encode(getenv()) . "\n", FILE_APPEND);
}
PHP'
  start_app "$s" "$app" "${IMG[$app]}"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  if [ "$rc" = 0 ]; then pass "$app: this image serves the cut site"; else
    fail "$app: this image serves the cut site (wait status $rc)"; docker logs --tail 12 "$s-app" 2>&1 | sed 's/^/       | /'; fi
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: it logs that the admin's password is now the deployment's, once" 1 \
    "$(docker logs "$s-app" 2>&1 | grep -cF "[clouve-start] A first install cut off before 5.0.3 left WordPress's admin with a random password, and the admin had never signed in. The admin's password is now the deployment's (WORDPRESS_ADMIN_PASSWORD).")"
  assert_eq "$app: the site's code ran (the capture is there) and never saw the password" "1 0" \
    "$(docker exec -u 0 "$s-app" sh -c '[ -s /var/www/html/kit-capture.txt ] && echo 1 || echo 0') $(docker exec -u 0 "$s-app" cat /var/www/html/kit-capture.txt 2>/dev/null | grep -cF -- "$OWNER_PW")"
  assert_eq "$app: the first install's settings are applied (permalinks, timezone)" "/%postname%/|UTC" \
    "$(db_sql "$s" "SELECT option_value FROM wordpress.wp_options WHERE option_name = 'permalink_structure'")|$(db_sql "$s" "SELECT option_value FROM wordpress.wp_options WHERE option_name = 'timezone_string'")"
  assert_eq "$app: the admin signs in with the deployment's password" 1 "$(drv_signin "$s" "$app" "$OWNER_PW")"
  assert_eq "$app: S records the site as installed" "installed last-good" "$(state_names "$s" "${IMG[$app]}")"
  log_mark
  docker restart -t 30 "$s-app" > /dev/null
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: a restart serves and sets no password again" "0 0" "$rc $(app_logs "$s" 2>&1 | grep -c 'left WordPress.s admin with a random password')"
  LOG_SINCE=""
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# logins: the names the platform makes a login from (D503-1062), and an admin without the role (D503-1063)
# ============================================================================
# login_sites TAG SETTING STORED: the sites of one name
login_sites() {
  local tag="$1" ADMIN="$2" STORED="$3" s rc how pw trace=user-settings
  # The one trace of use that the owner's sign-out leaves: user-settings, or the dashboard's own.
  [ "$tag" != apostrophe ] || trace=dashboard_quick_press_last_post_id
  rm -f "$WORK/wordpress.env"
  for how in used unused; do
    s="$PREFIX-wordpress-$tag-$how"
    if ! new_site "$s" wordpress "${IMG[wordpress-mariadb-old]}"; then fail "$ADMIN ($how): the database starts"; continue; fi
    start_app "$s" wordpress "${IMG[wordpress-old]}"
    rc=0; wait_serves "$s" wordpress "${INSTALL_WAIT[wordpress]}" || rc=$?
    if [ "$rc" != 0 ]; then fail "$ADMIN ($how): the 5.0.2 image installs (wait status $rc)"; continue; fi
    assert_eq "$ADMIN ($how): WordPress stored the login as $STORED" "$STORED" "$(db_sql "$s" "SELECT user_login FROM wordpress.wp_users")"
    pw=$OWNER_PW
    if [ "$how" = used ]; then
      # The owner changed the password and signed in, as in the upgrade case.
      pw=$OTHER_PW
      # shellcheck disable=SC2016  # the script is for the sh in the container
      printf '%s\n' "$OTHER_PW" | docker exec -i -u www-data "$s-app" sh -c 'read -r p; cd /var/www/html && wp user update "$1" --user_pass="$p" --skip-email && wp user meta update "$1" "wp_$2" 4' _ "$STORED" "$trace" > /dev/null 2>&1
    fi
    start_app "$s" wordpress "${IMG[wordpress]}"
    rc=0; wait_serves "$s" wordpress 300 || rc=$?
    assert_eq "$ADMIN ($how): this image serves the 5.0.2 site and records it" "0 installed last-good" "$rc $(state_names "$s" "${IMG[wordpress]}")"
    [ "$rc" = 0 ] || { stopped_line "$s" wordpress | sed 's/^/       | /'; }
    assert_eq "$ADMIN ($how): the owner signs in with $([ "$how" = used ] && echo "their own" || echo "the deployment's") password" 1 "$(drv_signin "$s" wordpress "$pw")"
    docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
  done
  case_d895 wordpress "-$tag"
  rm -f "$WORK/wordpress.env"
}
# login_no_role: 5.0.2 cut between the admin's row and the administrator role (wp_install gives it in a later step)
login_no_role() {
  local app=wordpress s="$PREFIX-wordpress-norole" out hash rc
  echo " a site the 5.0.2 image cut after the admin and before the role"
  [ -n "$(docker images -q "$PREFIX-$app-oldcut" 2>/dev/null)" ] || drv_cut_image "$app" "${IMG[$app-old]}" "$PREFIX-$app-oldcut" ||
    { fail "$app: the 5.0.2 cut image builds"; return; }
  if ! new_site "$s" "$app" "${IMG[$app-mariadb-old]}"; then fail "no role: the database starts"; return; fi
  printf 'password\n' > "$WORK/cut-password"
  start_app "$s" "$app" "$PREFIX-$app-oldcut" -v "$WORK/cut-password:/clouve/kit-cut:ro"
  if ! wait_log "$s" "KIT-CUT password" "${INSTALL_WAIT[$app]}"; then fail "no role: the 5.0.2 start reached its password step"; return; fi
  docker kill "$s-app" > /dev/null
  # wp_create_user leaves the new user with the site's default role; the row says so until set_role('administrator').
  db_sql "$s" "UPDATE wordpress.wp_usermeta SET meta_value = 'a:1:{s:10:\"subscriber\";b:1;}' WHERE meta_key = 'wp_capabilities'" > /dev/null
  hash="$(db_sql "$s" "SELECT user_pass FROM wordpress.wp_users")"
  start_app "$s" "$app" "${IMG[$app]}"
  stop_checks "$s" "$app" "an admin without the role"
  assert_eq "no role: the line says why, nothing is recorded and the password stays" "1 needs-attention same" \
    "$(stopped_line "$s" "$app" | grep -cF "before 5.0.3: no user is an administrator, so nobody can manage the site. Nothing was changed.") $(state_names "$s" "${IMG[$app]}") $([ "$hash" = "$(db_sql "$s" "SELECT user_pass FROM wordpress.wp_users")" ] && echo same || echo changed)"
  docker exec -u 0 "$s-app" mkdir -p "/var/www/html/lost+found/#kit" > /dev/null 2>&1
  out="$(docker exec -u 0 "$s-app" "/clouve/$app/installer/redo-first-install.sh" --apply 2>&1)"
  [ "$(grep -c "^\[clouve-redo\] Recorded a first install" <<< "$out")" = 1 ] || sed 's/^/       | /' <<< "$out"
  docker restart -t 30 "$s-app" > /dev/null
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  [ "$rc" = 0 ] || docker logs --tail 25 "$s-app" 2>&1 | sed 's/^/       | /'
  assert_eq "no role: the README's redo passes its checks, and the next start installs again with an administrator who signs in" "1 0 1 1" \
    "$(grep -c '^\[clouve-redo\] Recorded a first install that' <<< "$out") $rc $(db_sql "$s" "SELECT COUNT(*) FROM wordpress.wp_usermeta WHERE meta_key = 'wp_capabilities' AND meta_value LIKE '%\"administrator\"%'") $(drv_signin "$s" "$app" "$OWNER_PW")"
  assert_eq "no role: the redo leaves what is in the disk's own lost+found" 0 "$(docker exec -u 0 "$s-app" test -d "/var/www/html/lost+found/#kit"; echo $?)"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# old_site SITE [used]: a site 5.0.2 installed; with "used", the owner has a post, their own password and a trace of a
# sign-in. Status 1 when it doesn't install.
old_site() {
  local s="$1" rc=0
  new_site "$s" wordpress "${IMG[wordpress-mariadb-old]}" || { fail "$s: the database starts"; return 1; }
  start_app "$s" wordpress "${IMG[wordpress-old]}"
  wait_serves "$s" wordpress "${INSTALL_WAIT[wordpress]}" || rc=$?
  [ "$rc" = 0 ] || { fail "$s: the 5.0.2 image installs (wait status $rc)"; return 1; }
  [ "${2:-}" = used ] || return 0
  # shellcheck disable=SC2016  # the script is for the sh in the container
  printf '%s\n' "$OTHER_PW" | docker exec -i -u www-data "$s-app" sh -c 'read -r p; cd /var/www/html && wp user update "$1" --user_pass="$p" --skip-email && wp user meta update "$1" wp_user-settings "libraryContent=browse" && wp post create --post_title=Kit-owners-post --post_status=publish' _ "$STORED" > /dev/null 2>&1
}
has_post() { docker exec "$1-app" curl -sL -m 20 -H 'Host: localhost' http://127.0.0.1/ 2>/dev/null | grep -c 'Kit-owners-post' | sed 's/^[1-9].*/1/'; }
wp_config_line() { docker run --rm --network none -u www-data -v "$1-v:/v" --entrypoint sed "${IMG[wordpress]}" -i "s/^\\\$table_prefix = .*/\\\$table_prefix = $2;/" /v/wp-config.php; }

# login_prefix (D503-1115): the owner gave a used site's tables another prefix, in the database and in wp-config.php.
login_prefix() {
  local s="$PREFIX-wordpress-prefix" q="" t rc out
  echo " a used site whose tables were given another prefix"
  old_site "$s" used || return
  for t in $(db_sql "$s" "SELECT table_name FROM information_schema.tables WHERE table_schema = 'wordpress' AND table_name LIKE 'wp\\_%'"); do q+="RENAME TABLE wordpress.$t TO wordpress.s7_${t#wp_};"; done
  db_sql "$s" "$q UPDATE wordpress.s7_options SET option_name = 's7_user_roles' WHERE option_name = 'wp_user_roles'; UPDATE wordpress.s7_usermeta SET meta_key = CONCAT('s7_', SUBSTRING(meta_key, 4)) WHERE meta_key LIKE 'wp\\_%'" > /dev/null
  wp_config_line "$s" "'s7_'"
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "another prefix, which wp-config.php names: this image serves the site with the owner's post, and records it" "0 1 installed last-good" "$rc $(has_post "$s") $(state_names "$s" "${IMG[wordpress]}")"
  assert_eq "... the owner signs in with their own password" 1 "$(drv_signin "$s" wordpress "$OTHER_PW")"
  out="$(docker exec -u 0 "$s-app" /clouve/wordpress/installer/redo-first-install.sh --apply 2>&1)"
  assert_eq "... the redo refuses it for that, and records nothing" "1 0 installed last-good" \
    "$(grep -c '^\[clouve-redo\] REFUSED  *1\. the database holds a WordPress with another table prefix (s7_)' <<< "$out") $(grep -c 'Recorded a first' <<< "$out") $(state_names "$s" "${IMG[wordpress]}")"
  docker restart -t 20 "$s-app" > /dev/null
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "... and so does the next start, with the record there" "0 1" "$rc $(has_post "$s")"
  # wp-config.php as the image writes it reads the setting (wp_), so nothing says that those tables are the site's.
  docker rm -f "$s-app" > /dev/null
  docker run --rm --network none -u 0 -v "$s-v:/v" --entrypoint rm "${IMG[wordpress]}" -r /v/.clouve-state
  wp_config_line "$s" "getenv_docker('WORDPRESS_TABLE_PREFIX', 'wp_')"
  start_app "$s" wordpress "${IMG[wordpress]}"
  stop_checks "$s" wordpress "another prefix, which wp-config.php doesn't name"
  assert_eq "another prefix, not named: the line names it and says what support does" 1 \
    "$(stopped_line "$s" wordpress | grep -cF "table prefix (wp_), but it holds a WordPress with another prefix (s7_), and the site's wp-config.php doesn't name that one. So WordPress isn't installed again. Nothing was changed. If those tables are the site's, Clouve support sets WORDPRESS_TABLE_PREFIX to their prefix")"
  assert_eq "... the redo refuses there too, and the site's tables and files are as they were" "1 1 1" \
    "$(docker exec -u 0 "$s-app" /clouve/wordpress/installer/redo-first-install.sh --apply 2>&1 | grep -cxF "[clouve-redo] Some checks failed, so nothing was changed. If the tables check 1 names are this site's, set WORDPRESS_TABLE_PREFIX to their prefix and restart the container. If they aren't, restore the deployment from a backup instead.") $(db_sql "$s" "SELECT COUNT(*) FROM wordpress.s7_posts WHERE post_title = 'Kit-owners-post'") $(docker exec "$s-app" sh -c 'test -f /var/www/html/wp-load.php && echo 1')"
  start_app "$s" wordpress "${IMG[wordpress]}" -e WORDPRESS_TABLE_PREFIX=s7_
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "... and with the setting changed as the line says, the site is back" "0 1" "$rc $(has_post "$s")"
  # The same database with a new, empty volume: no first install beside another WordPress.
  docker rm -f "$s-app" > /dev/null
  docker run --rm --network none -u 0 -v "$s-v:/v" --entrypoint sh "${IMG[wordpress]}" -c 'find /v -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf -- {} +'
  start_app "$s" wordpress "${IMG[wordpress]}"
  wait_log "$s" "STOPPED wordpress: The database has no WordPress options table" 120 stdout
  assert_eq "a new volume beside a WordPress with another prefix: it stops, and nothing is installed" "1 0" \
    "$(stopped_line "$s" wordpress | grep -c 'another prefix (s7_)') $(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'wordpress' AND table_name LIKE 'wp\\_%'")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# login_blip (D503-1116): a used site, and a database that doesn't answer one of the check's reads. The client's shim
# fails the read of the users' meta: once, or every time while /tmp/down is there.
login_blip() {
  local s="$PREFIX-wordpress-blip" rc code
  echo " a used site, and a database that doesn't answer a read"
  old_site "$s" used || return
  cat > "$WORK/mysql" <<'SH'
#!/bin/bash
case "$*" in *session_tokens*)
  if [ -e /kit-down ] || [ ! -e /tmp/blipped ]; then touch /tmp/blipped; echo "ERROR 2003 (HY000): Can't connect to MySQL server" >&2; exit 1; fi ;;
esac
exec /usr/bin/mysql "$@"
SH
  chmod 755 "$WORK/mysql"
  start_app "$s" wordpress "${IMG[wordpress]}" -v "$WORK/mysql:/usr/local/bin/mysql:ro" -v "$WORK/mysql:/kit-down:ro"
  code="$(wait_exit "$s" 200)"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "no answer in 5 tries: the start ends with its line, no STOPPED line, and nothing recorded" "1 1 0 none" \
    "$code $(docker logs "$s-app" 2>&1 | grep -c "^\[clouve-start\] This start couldn't check whether WordPress's first install was cut off before 5.0.3: the users' meta can't be read\. So it ends here, and the next one asks again\. Nothing was changed\.$") $(docker logs "$s-app" 2>&1 | grep -c STOPPED) $(state_names "$s" "${IMG[wordpress]}")"
  start_app "$s" wordpress "${IMG[wordpress]}" -v "$WORK/mysql:/usr/local/bin/mysql:ro"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "one read that fails: the same start asks again and serves the site, with the owner's post and password" "0 1 1 yes" \
    "$rc $(has_post "$s") $(drv_signin "$s" wordpress "$OTHER_PW") $(docker exec "$s-app" test -e /tmp/blipped && echo yes)"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# login_settings (D503-1117): a site built through the assistant alone, with its own permalinks and timezone and a changed
# password, looks like a cut one: it gets the deployment's password, and keeps its settings.
login_settings() {
  local s="$PREFIX-wordpress-settings" rc q="SELECT GROUP_CONCAT(option_value ORDER BY option_name SEPARATOR ' ') FROM wordpress.wp_options WHERE option_name IN ('permalink_structure', 'timezone_string')"
  echo " a site nobody signed in to, with settings of its own"
  old_site "$s" || return
  # shellcheck disable=SC2016  # the script is for the sh in the container
  docker exec -u www-data "$s-app" sh -c 'cd /var/www/html && wp rewrite structure "/news/%post_id%/" && wp option update timezone_string Europe/London && wp user update "$1" --user_pass=Other-pw-9x --skip-email' _ "$STORED" > /dev/null 2>&1
  assert_eq "(its settings are its own)" "/news/%post_id%/ Europe/London" "$(db_sql "$s" "$q")"
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "settings of its own: served, with the deployment's password and its own permalinks and timezone" "0 1 /news/%post_id%/ Europe/London" \
    "$rc $(drv_signin "$s" wordpress "$OWNER_PW") $(db_sql "$s" "$q")"
  # A fixed offset such as UTC+2 is an empty timezone_string and gmt_offset 2 (D503-1167). The same site, unused again.
  docker rm -f "$s-app" > /dev/null
  docker run --rm --network none -u 0 -v "$s-v:/v" --entrypoint rm "${IMG[wordpress]}" -r /v/.clouve-state
  db_sql "$s" "DELETE FROM wordpress.wp_usermeta WHERE meta_key IN ('session_tokens', 'wp_dashboard_quick_press_last_post_id', 'wp_user-settings'); UPDATE wordpress.wp_users SET user_pass = MD5('Other-pw-9x'); UPDATE wordpress.wp_options SET option_value = '' WHERE option_name = 'timezone_string'; UPDATE wordpress.wp_options SET option_value = '2' WHERE option_name = 'gmt_offset'" > /dev/null
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "a fixed offset of its own (UTC+2): served, with the deployment's password, and the offset stays" "0 1 2|" \
    "$rc $(drv_signin "$s" wordpress "$OWNER_PW") $(db_sql "$s" "SELECT GROUP_CONCAT(option_value ORDER BY option_name SEPARATOR '|') FROM wordpress.wp_options WHERE option_name IN ('gmt_offset', 'timezone_string')")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# login_custom_users (D503-1165): wp-config.php gives the users' tables names of their own (CUSTOM_USER_TABLE and
# CUSTOM_USER_META_TABLE), as WordPress lets it for users that sites share.
# redo_two SITE WHAT REASON: support's redo, checks only, refuses at check 2 alone, with a line that begins with REASON
redo_two() {
  local out
  out="$(docker exec -u 0 "$1-app" /clouve/wordpress/installer/redo-first-install.sh 2>&1)"
  assert_eq "$2" "1 1 0" "$(grep -c "^\[clouve-redo\] REFUSED  *2\. $3" <<< "$out") $(grep -c 'REFUSED' <<< "$out") $(grep -c 'Every check passed' <<< "$out")"
}
login_custom_users() {
  local s="$PREFIX-wordpress-customusers" rc
  echo " a used site whose users are in tables of another name"
  old_site "$s" used || return
  db_sql "$s" "RENAME TABLE wordpress.wp_users TO wordpress.shared_users, wordpress.wp_usermeta TO wordpress.shared_usermeta" > /dev/null
  docker run --rm --network none -u www-data -v "$s-v:/v" --entrypoint sed "${IMG[wordpress]}" -i "s/^\\\$table_prefix = .*/&\ndefine('CUSTOM_USER_TABLE', 'shared_users'); define('CUSTOM_USER_META_TABLE', 'shared_usermeta');/" /v/wp-config.php
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "users in tables of another name: this image serves the site with the owner's post, and records it" "0 1 installed last-good" "$rc $(has_post "$s") $(state_names "$s" "${IMG[wordpress]}")"
  assert_eq "... the owner signs in with their own password" 1 "$(drv_signin "$s" wordpress "$OTHER_PW")"
  # Support's redo on it, used for its settings alone (no post): it would remove the site (RV-KIT1's b5 r4 n1).
  db_sql "$s" "DELETE FROM wordpress.wp_posts WHERE ID > 3" > /dev/null
  redo_two "$s" "... the redo's checks refuse it: they don't read those tables" "wp-config.php names other tables for the site's users "
  docker exec -u 0 "$s-app" sed -i.t "s/CUSTOM_USER/OTHER_USER/g" /var/www/html/wp-config.php
  redo_two "$s" "... and when wp-config.php's text doesn't show the names: no cut leaves a site without its users table" "the site has [0-9]* tables but no users table, "
  docker exec -u 0 "$s-app" sh -c 'cd /var/www/html && cat wp-config.php.t > wp-config.php && chmod 0 wp-config.php'
  redo_two "$s" "... and when wp-config.php can't be read" "wp-config.php can't be read, "
  docker exec -u 0 "$s-app" sh -c 'cd /var/www/html && mv wp-config.php.t wp-config.php'
  # The same site with no trace of use and a password nobody was given: 5.0.2's cut (D503-895).
  docker rm -f "$s-app" > /dev/null
  docker run --rm --network none -u 0 -v "$s-v:/v" --entrypoint rm "${IMG[wordpress]}" -r /v/.clouve-state
  db_sql "$s" "DELETE FROM wordpress.shared_usermeta WHERE meta_key IN ('session_tokens', 'wp_dashboard_quick_press_last_post_id', 'wp_user-settings'); UPDATE wordpress.shared_users SET user_pass = MD5('Other-pw-9x')" > /dev/null
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress 200 || rc=$?
  assert_eq "... and when nobody has used it, the admin there gets the deployment's password" "0 1" "$rc $(drv_signin "$s" wordpress "$OWNER_PW")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# login_none (D503-1109, D503-1119): a first install with an admin name that no WordPress login can be made of.
login_none() {
  local s="$PREFIX-wordpress-none" name rc
  echo " a first install whose admin's name makes no WordPress login"
  new_site "$s" wordpress || { fail "no login: the database starts"; return; }
  for name in "$(printf 'Ab_3%.0s' $(seq 27))x" '!!!'; do
    start_app "$s" wordpress "${IMG[wordpress]}" -e "WORDPRESS_ADMIN_USER=$name"
    stop_checks "$s" wordpress "an admin's name of ${#name} characters"
    whole_log "$s-app"
    # docker logs: after whole_log's read
    assert_eq "no login (${#name} characters): the line says why and never the name; install.php is never WordPress's; no table is made" \
      "1 0 503 wordpress  0" \
      "$(stopped_line "$s" wordpress | grep -c "STOPPED wordpress: WordPress can't make a login of WORDPRESS_ADMIN_USER, so WordPress isn't installed\. A login has 1 to 60 characters: .* Nothing was changed\. Clouve support sets another admin login in the deployment's settings and starts the container again\.$") $(docker logs "$s-app" 2>&1 | grep -cF -- "$name") $(standin "$s" /wp-admin/install.php) $(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'wordpress'")"
  done
  start_app "$s" wordpress "${IMG[wordpress]}"
  rc=0; wait_serves "$s" wordpress "${INSTALL_WAIT[wordpress]}" || rc=$?
  assert_eq "with a login WordPress can store, the next start installs and serves, and the admin signs in" "0 1 installed" \
    "$rc $(drv_signin "$s" wordpress "$OWNER_PW") $(state_names "$s" "${IMG[wordpress]}")"
  assert_eq "... with the first install's own settings" "/%postname%/ UTC" \
    "$(db_sql "$s" "SELECT GROUP_CONCAT(option_value ORDER BY option_name SEPARATOR ' ') FROM wordpress.wp_options WHERE option_name IN ('permalink_structure', 'timezone_string')")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}
# login_answers: wp_admin_check itself, in the image, with a stand-in for the database's answers and the image's own PHP
login_answers() {
  local out
  cat > "$WORK/answers.sh" <<'SH'
. "$1" 2>/dev/null; set +eu
hash="$(printf 'the-deployments' | php -r 'echo md5(stream_get_contents(STDIN));')"; other="$(printf 'random' | md5sum | cut -c1-32)"
wp_prefix() { echo wp_; }
WP_TEST_PAUSE=0
# x: no answer, whatever the try; n: MySQL has no such table; a value: that row. Every query adds a line to /tmp/asked
# (this runs in a subshell).
ask() {
  echo x >> /tmp/asked
  case "$1" in
    x) echo "ERROR 2003 (HY000): Can't connect to MySQL server" >&2; return 1 ;;
    n) echo "ERROR 1146 (42S02) at line 1: Table 'wordpress.t' doesn't exist" >&2; return 1 ;;
    once:*) if [ ! -e /tmp/failed-once ]; then touch /tmp/failed-once; echo "ERROR 2013 (HY000): Lost connection" >&2; return 1; fi; printf '%s\n' "${1#once:}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}
_wp_sql() {
  case "$1" in
    "SELECT COUNT(*) FROM \`shared\`.\`users\`") ask 1 ;;
    "SELECT COUNT(*) FROM "*users*) ask "$USERS" ;;
    *user_id*session_tokens*) ask 0 ;;   # one user's use alone: here it is always another user's
    *shared_usermeta*session_tokens*) ask "$CUSTOM_USED" ;;
    *session_tokens*) ask "$USED" ;;
    *"WHERE user_login = '$STORED'"*) ask "$ROW" ;;
    *"WHERE user_login = "*) : ;;
    "SELECT ID, user_pass FROM "*" LIMIT 1") ask "$ONLY" ;;
    *administrator*) ask "$ADMINS" ;;
    *) echo "unknown query: $1" >&2; return 1 ;;
  esac
}
t=$'\t'; H="7$t$hash" O="7$t$other"; long="$(printf 'x%.0s' $(seq 61))"
# say WHAT SETTING STORED USERS USED ROW ONLY ADMINS [password]
say() {
  local rc=0
  rm -f /tmp/failed-once /tmp/asked
  WORDPRESS_ADMIN_USER="$2" STORED="$3" USERS="$4" USED="$5" ROW="$6" ONLY="$7" ADMINS="$8" wp_admin_password="${9-the-deployments}"
  wp_admin_check || rc=$?
  echo "$1: $rc${WP_ADMIN_ID:+ id $WP_ADMIN_ID}${WP_ADMIN_WHY:+ $WP_ADMIN_WHY}"
}
say "used, odd login" "José_García" Jose_Garcia 1 2 "$O" "$O" "1${t}1"
say "used, login too long" "$long" - 1 1 "" "$O" "1${t}1"
say "used, no role, no password" gateadmin gateadmin 3 1 "$O" "" "0${t}0" ""
say "unused, accent, cut" "José_García" Jose_Garcia 1 0 "$O" "" "1${t}1"
say "unused, apostrophe, cut" "Sean_O'Brien" Sean_OBrien 1 0 "$O" "" "1${t}1"
say "unused, accent, password set" "José_García" Jose_Garcia 1 0 "$H" "" "1${t}1"
say "unused, one user with another login, cut" gateadmin other 1 0 "" "$O" "1${t}1"
say "unused, one user, login too long, cut" "$long" - 1 0 "" "$O" "1${t}1"
say "unused, several users, none the admin" gateadmin other 3 0 "" "$O" "1${t}0"
say "unused, another user is the administrator" gateadmin gateadmin 2 0 "$O" "" "1${t}0"
say "unused, no administrator" gateadmin gateadmin 1 0 "$H" "" "0${t}0"
say "unused, no password" gateadmin gateadmin 1 0 "$O" "" "1${t}1" ""
say "unused, several users, login too long" "$long" - 2 0 "" "$O" "1${t}1"
say "no user" gateadmin gateadmin 0 0 "" "" "0${t}0"
say "users unreadable" gateadmin gateadmin x 0 "" "" "0${t}0"
say "meta unreadable" gateadmin gateadmin 1 x "$O" "" "1${t}1"
say "row unreadable" gateadmin gateadmin 1 0 x "" "1${t}1"
say "role unreadable" gateadmin gateadmin 1 0 "$O" "" x
echo "tries of that read: $(($(wc -l < /tmp/asked) - 3))"
say "no users table" gateadmin gateadmin n 0 "" "" "0${t}0"
say "no usermeta table" gateadmin gateadmin 1 n "$O" "" "1${t}1"
say "used, the read fails once" gateadmin gateadmin 1 once:2 "$O" "" "1${t}1"
say "unused, the role's read fails once, cut" gateadmin gateadmin 1 0 "$O" "" "once:1${t}1"
say "used, no users table" gateadmin gateadmin n 1 "" "" "0${t}0"
say "used, no user" gateadmin gateadmin 0 1 "" "" "0${t}0"
# The names as wp-cli prints them: a table's, a database's and a table's, and one that is neither; then no answer in time.
names() { (WP_DIR=/tmp; : > /tmp/wp-config.php; eval "wp_www() { printf '%s\\n' $1; return $2; }"; out="$(wp_config_user_tables)"; echo "names: $?${out:+ $(paste -sd, - <<< "$out")}"); }
names "name,value DB_USER,u CUSTOM_USER_TABLE,shared.users CUSTOM_USER_META_TABLE,shared_usermeta" 0
names "name,value DB_USER,u 'CUSTOM_USER_TABLE,a\`b'" 0
names "" 124
wp_config_user_tables() { return 2; }
say "unused, wp-config.php not read in time" gateadmin gateadmin 1 0 "$O" "" "1${t}1"
wp_config_user_tables() { printf '%s\n' "users shared.users" "usermeta shared_usermeta"; }
CUSTOM_USED=2; say "used, users in tables of another name" gateadmin gateadmin n n "" "" "0${t}0"
CUSTOM_USED=x; say "those tables unreadable" gateadmin gateadmin n n "" "" "0${t}0"
CUSTOM_USED=0; say "unused, users in tables of another name, cut" gateadmin gateadmin n n "$O" "" "1${t}1"
wp_config_user_tables() { :; }
WP_SITE_PREFIX=s7_; say "tables under another prefix, which wp-config.php names" gateadmin gateadmin x x x x x; WP_SITE_PREFIX=
php() { return 255; }; export -f php; env() { return 255; }
say "unused, PHP doesn't run" gateadmin gateadmin 1 0 "$O" "$O" "1${t}1"
say "unused, several users, PHP doesn't run" gateadmin gateadmin 2 0 "$O" "$O" "1${t}1"
SH
  out="$(docker run --rm --network none -v "$WORK/answers.sh:/answers.sh:ro" --entrypoint bash "${IMG[wordpress]}" /answers.sh /clouve/wordpress/installer/install-record.sh 2>&1)"
  assert_eq "wp_admin_check: a used site is never stopped for its login, role or password, an unused one gives each answer, and no answer (3) is never an answer (2)" \
"used, odd login: 0
used, login too long: 0
used, no role, no password: 0
unused, accent, cut: 1 id 7
unused, apostrophe, cut: 1 id 7
unused, accent, password set: 0
unused, one user with another login, cut: 1 id 7
unused, one user, login too long, cut: 1 id 7
unused, several users, none the admin: 0
unused, another user is the administrator: 0
unused, no administrator: 2 no user is an administrator, so nobody can manage the site
unused, no password: 2 WORDPRESS_ADMIN_PASSWORD is empty, so the admin's password can't be checked
unused, several users, login too long: 2 the site has several users, and WordPress can't have made a login of WORDPRESS_ADMIN_USER
no user: 2 the site has no user, so nobody can sign in
users unreadable: 3 the site's users table can't be read
meta unreadable: 3 the users' meta can't be read
row unreadable: 3 the site's users table can't be read
role unreadable: 3 the users' meta can't be read
tries of that read: 5
no users table: 2 the site has no users table, so nobody can sign in
no usermeta table: 2 the site has no table of its users' meta, so nobody can manage it
used, the read fails once: 0
unused, the role's read fails once, cut: 1 id 7
used, no users table: 0
used, no user: 0
names: 0 users shared.users,usermeta shared_usermeta
names: 0
names: 2
unused, wp-config.php not read in time: 3 wp-config.php couldn't be read within 60 s
used, users in tables of another name: 0
those tables unreadable: 3 the users' meta can't be read
unused, users in tables of another name, cut: 1 id 7
tables under another prefix, which wp-config.php names: 0
unused, PHP doesn't run: 3 the admin's password couldn't be checked
unused, several users, PHP doesn't run: 3 the login WordPress made of WORDPRESS_ADMIN_USER couldn't be worked out" "$out"
}
case_logins() {
  [ "$1" = wordpress ] || return 0
  echo "logins: wordpress, the names the platform makes a login from"
  if [ -n "${LOGINS_ONLY:-}" ]; then   # one part alone, such as login_answers
    declare -F "$LOGINS_ONLY" > /dev/null || fail "logins: this test has no part $LOGINS_ONLY"
    "$LOGINS_ONLY"; return
  fi
  login_answers
  login_sites accent "José_García" Jose_Garcia
  login_sites apostrophe "Sean_O'Brien" Sean_OBrien
  login_no_role
  login_prefix
  login_blip
  login_settings
  login_custom_users
  login_none
}

# ============================================================================
# upgrade, and the way back
# ============================================================================
case_upgrade() {
  local app="$1" s="$PREFIX-$1-up" rc out g=root
  echo "upgrade: $app, a site the 5.0.2 image installed, this image, then 5.0.2's again"
  if ! new_site "$s" "$app" "${IMG[$app-mariadb-old]}"; then fail "$app: the database starts"; return; fi
  start_app "$s" "$app" "${IMG[$app-old]}"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  if [ "$rc" != 0 ]; then fail "$app: the 5.0.2 image installs (wait status $rc)"; return; fi
  if [ "$app" = wordpress ]; then
    # The owner changed the admin's password and signed in once; the sign-out took session_tokens, user-settings stays.
    printf '%s\n' "$OTHER_PW" | docker exec -i -u www-data "$s-app" sh -c 'read -r p; cd /var/www/html && wp user update "$1" --user_pass="$p" --skip-email && wp user meta update "$1" wp_user-settings "libraryContent=browse"' _ "$STORED" > /dev/null 2>&1
  fi
  start_app "$s" "$app" "${IMG[$app]}"
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  # LimeSurvey's record is its version file, which 5.0.2 wrote already, so there is nothing to record.
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: this image serves the 5.0.2 site, and records it as installed" "0 $([ "$app" = limesurvey ] && echo 0 || echo 1)" \
    "$rc $(docker logs "$s-app" 2>&1 | grep -cF "[clouve-start] Recorded that ${TITLE[$app]} is installed on this volume (/var/www/html/${SDIR[$app]}/$([ "$app" = limesurvey ] && echo version || echo installed))")"
  if [ "$app" = wordpress ]; then
    whole_log "$s-app"
    # docker logs: after whole_log's read
    assert_eq "wordpress: an admin who changed their password and signed in keeps it (no D503-895 change)" "0 1" \
      "$(docker logs "$s-app" 2>&1 | grep -c 'left WordPress.s admin with a random password') $(drv_signin "$s" "$app" "$OTHER_PW")"
  fi
  # SuiteCRM's S is 5.0.2's, made in the setgid tmp/, so its group is www-data's. Mode 700 gives that group nothing.
  [ "$app" != suitecrm ] || g=www-data
  assert_eq "$app: S is root's, 700, its files 600" "root:$g:700 installed=root:root:600 last-good=root:root:600" "$(state "$s" "$app" "${IMG[$app]}")"
  start_app "$s" "$app" "${IMG[$app-old]}"
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  assert_eq "$app: the way back: the 5.0.2 image on the same disks serves" 0 "$rc"
  assert_eq "$app: ... and leaves S as it was" "root:$g:700 installed=root:root:600 last-good=root:root:600" "$(state "$s" "$app" "${IMG[$app]}")"
  start_app "$s" "$app" "${IMG[$app]}"
  rc=0; wait_serves "$s" "$app" 300 || rc=$?
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app: this image again serves, with no install" "0 0" "$rc $(docker logs "$s-app" 2>&1 | grep -cE 'Running wp core install|official entrypoint copies the code|new install: |first install on this volume was cut off')"
  if [ "$app" = nextcloud ]; then
    # shellcheck disable=SC2016  # the script is for the bash in the container
    out="$(docker run --rm --network none -u 0 --entrypoint bash "${IMG[$app]}" -c '
      mkdir -p /tmp/v/_oc_upgrade /tmp/v/old-code && echo x > /tmp/v/_oc_upgrade/installed && chmod 700 /tmp/v/_oc_upgrade
      rsync -rlDog --chown www-data:www-data --delete --exclude-from=/upgrade.exclude /usr/src/nextcloud/ /tmp/v/
      echo "$(stat -c %U:%a /tmp/v/_oc_upgrade) $(cat /tmp/v/_oc_upgrade/installed) $([ -e /tmp/v/old-code ] && echo kept || echo removed)"' 2>&1)"
    assert_eq "nextcloud: the official entrypoint's copy of new code (rsync --delete, as written) keeps S, and removes the rest" "root:700 x removed" "$out"
  fi
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
# kit-stops: SuiteCRM's and LimeSurvey's other stops and redos (design-kit 14.2, RD-KIT6 m3)
# ============================================================================
# on_volume SITE IMAGE SCRIPT: the sh script as root on the site's volume, /v
on_volume() { docker run --rm --network none -v "$1-v:/v" --entrypoint sh "$2" -c "$3" 2>&1; }
# stops_on SITE APP WHAT TEXT TABLES: a start of the image under test stops, its line holds TEXT, and the database
# still holds TABLES tables
stops_on() {
  start_app "$1" "$2" "${IMG[$2]}"
  stop_checks "$1" "$2" "$3"
  assert_eq "$2 ($3): the line says it" 1 "$(stopped_line "$1" "$2" | grep -cF -- "$4")"
  assert_eq "$2 ($3): the database keeps its $5 tables" "$5" "$(db_sql "$1" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$2'")"
}
case_kit_stops() {
  local app="$1" s="$PREFIX-$1-stops" img="${IMG[$1]}" old="$PREFIX-$1-oldcut" rc n since
  is_kit "$app" || return 0
  echo "kit-stops: $app, a site 5.0.2 cut, a volume that isn't new, tables with no code"
  if ! drv_cut_image "$app" "${IMG[$app-old]}" "$old"; then fail "$app: the 5.0.2 cut image builds"; return; fi
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  # 5.0.2's stamp, and no record: the install is done again by itself.
  start_app "$s" "$app" "$old"
  if ! wait_tables "$s" "$app" 20 "${INSTALL_WAIT[$app]}"; then fail "$app (5.0.2 cut): the 5.0.2 start makes its tables"; return; fi
  docker kill "$s-app" > /dev/null
  # 5.0.2 began an install on a volume that held other files too: none is there when the installer runs again.
  on_volume "$s" "$img" 'echo x > /v/.planted; mkdir -p /v/planted; chown www-data:www-data /v/.planted /v/planted; [ ! -d /v/upload ] || { echo x > /v/upload/kept; chown www-data:www-data /v/upload/kept; }' > /dev/null
  start_app "$s" "$app" "$img"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  assert_eq "$app (5.0.2 cut): what else was at the volume's top is gone before the install" "" \
    "$(on_volume "$s" "$img" 'cd /v && ls -d .planted planted 2>/dev/null')"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app (5.0.2 cut): the next start redoes the install by its stamp and serves" "0 1 installed" \
    "$rc $(docker logs "$s-app" 2>&1 | grep -c 'first install on this volume was cut off') $(state_names "$s" "$img")"
  assert_eq "$app (5.0.2 cut): the admin signs in with the deployment's password" 1 "$(drv_signin "$s" "$app" "$OWNER_PW")"
  docker stop -t 30 "$s-app" > /dev/null
  n="$(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
  # The code gone, the tables there, with the record and without it.
  on_volume "$s" "$img" 'cd /v && find . -mindepth 1 -maxdepth 1 ! -name tmp ! -name clouve ! -name upload ! -name lost+found -exec rm -rf {} +' > /dev/null
  stops_on "$s" "$app" "the code gone" "${TITLE[$app]}'s files are gone, but this volume already holds a site" "$n"
  # Stopped and started again: the line and the note still give the time the first stop began.
  since="$(note_of "$s" "$img" | grep '^since=')"
  docker stop -t 30 "$s-app" > /dev/null
  start_app "$s" "$app" "$img"
  wait_log "$s" "[clouve-start] STOPPED $app: " 120 stdout || true
  assert_eq "$app (the code gone): a second start's note keeps the time of the first stop" "$since" "$(note_of "$s" "$img" | grep '^since=')"
  docker rm -f "$s-app" > /dev/null
  on_volume "$s" "$img" "rm -rf '/v/${SDIR[$app]}'" > /dev/null
  stops_on "$s" "$app" "tables, no code, no record" "already has $n tables" "$n"
  docker rm -f "$s-app" > /dev/null
  # A first start that was killed right after its record said installing: the next start installs. LimeSurvey's was killed
  # a step later, between making its marker table and writing the token there: that table alone isn't another site's.
  db_sql "$s" "DROP DATABASE $app; CREATE DATABASE $app"
  [ "$app" != limesurvey ] ||
    db_sql "$s" "CREATE TABLE limesurvey.clouve_install_in_progress (token CHAR(32) NOT NULL PRIMARY KEY) ENGINE=InnoDB"
  on_volume "$s" "$img" "rm -rf /v/tmp /v/clouve; mkdir -p '/v/$(dirname "${SDIR[$app]}")'; mkdir -m 700 '/v/${SDIR[$app]}'; cd '/v/${SDIR[$app]}'; umask 077
    if [ $app = suitecrm ]; then date -u +%Y-%m-%dT%H:%M:%SZ > installing
    else printf 'token=0123456789abcdef0123456789abcdef\nmode=full\nstarted=%s\nversion=7\n' \"\$(date -u +%Y-%m-%dT%H:%M:%SZ)\" > install-in-progress; fi" > /dev/null
  start_app "$s" "$app" "$img"
  rc=0; wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app (killed right after its record said installing): the next start installs and serves" "0 1 installed" \
    "$rc $(docker logs "$s-app" 2>&1 | grep -c 'first install on this volume was cut off') $(state_names "$s" "$img")"
  docker rm -f "$s-app" > /dev/null
  if [ "$app" = suitecrm ]; then
    # 5.0.2's stamp of root's that names another database: this one's tables, with one user, are never dropped on it.
    n="$(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
    on_volume "$s" "$img" 'cd /v && rm -rf tmp/clouve-backup && umask 077 &&
      printf "database=elsewhere/other\nstarted=2026-12-01T00:00:00Z\n" > .clouve-install-in-progress' > /dev/null
    stops_on "$s" "$app" "a stamp for another database" "an install into another database (elsewhere/other) was cut off" "$n"
    docker rm -f "$s-app" > /dev/null
  fi
  on_volume "$s" "$img" 'cd /v && find . -mindepth 1 -maxdepth 1 ! -name upload ! -name lost+found -exec rm -rf {} +' > /dev/null
  # No code, no table, no record, and a file of www-data's: not a new volume (the install would load it).
  db_sql "$s" "DROP DATABASE $app; CREATE DATABASE $app"
  on_volume "$s" "$img" "rm -rf '/v/${SDIR[$app]}'; echo x > /v/.planted; chown www-data:www-data /v/.planted" > /dev/null
  stops_on "$s" "$app" "a volume that isn't new" "${TITLE[$app]} isn't installed on this volume" 0
  docker rm -f "$s-app" > /dev/null
  if [ "$app" = limesurvey ]; then
    # A new top, and a file of www-data's in the upload volume, where LimeSurvey keeps plugins: not new either.
    on_volume "$s" "$img" 'rm -rf /v/clouve /v/.planted' > /dev/null
    docker run --rm --network none -v "$s-u:/u" --entrypoint sh "$img" -c 'find /u -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf {} + ; echo x > /u/planted; chown www-data:www-data /u/planted' > /dev/null
    stops_on "$s" "$app" "an upload volume that isn't new" "${TITLE[$app]} isn't installed on this volume" 0
    docker rm -f "$s-app" > /dev/null
    # 5.0.2 installed into an empty database over code that was there: cut, its stamp says mode=database. Never redone.
    on_volume "$s" "$img" 'rm -rf /v/clouve /v/.planted; mkdir -m 700 /v/clouve
      cp -a /clouve/limesurvey/package/. /v/; chown -R www-data:www-data /v/application
      printf "token=0123456789abcdef0123456789abcdef\nmode=database\nstarted=2026-12-01T00:00:00Z\nversion=7.9.1\n" > /v/clouve/install-in-progress; chmod 600 /v/clouve/install-in-progress' > /dev/null
    stops_on "$s" "$app" "a mode=database stamp" "was cut off while it filled an empty database" 0
    docker rm -f "$s-app" > /dev/null
    # The code there, the database empty, no stamp: 5.0.2 installed into it with the site's own code.
    on_volume "$s" "$img" 'rm -f /v/clouve/install-in-progress' > /dev/null
    stops_on "$s" "$app" "code and an empty database" "the database limesurvey is empty" 0
  fi
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# case_site_code APP: the site's own code runs before the site is recorded (RV-KIT1's M1 on bundle 6)
case_site_code() {
  local app="$1" s="$PREFIX-$1-sitecode" img="${IMG[$1]}" rc=0 i
  [ "$app" = suitecrm ] || return 0
  echo "site-code: $app, a site from before 5.0.3 whose own code empties the volume in the start that upgrades it"
  if ! new_site "$s" "$app"; then fail "$app: the database starts"; return; fi
  start_app "$s" "$app" "$img"
  wait_serves "$s" "$app" "${INSTALL_WAIT[$app]}" || rc=$?
  assert_eq "$app (site-code): the site is installed" 0 "$rc"
  docker rm -f "$s-app" > /dev/null
  cat > "$WORK/sitecode.php" <<'PHP'
<?php
// Runs once, as www-data, from the site's config.php. The child waits until the start waits for staff and has noted what
// is there (the test says so with /tmp/sitecode.go): a change before that note would go unseen.
$db = static fn () => new mysqli(getenv('DATABASE_HOST'), 'suitecrm', trim(file_get_contents('/tmp/sitecode.pw')), 'suitecrm', 3306);
if (($argv[1] ?? '') === 'child') {
    for ($i = 0; $i < 1800 && !is_file('/tmp/sitecode.go'); $i++) {
        usleep(100000);
        clearstatcache();
    }
    $c = $db();
    $c->query('SET FOREIGN_KEY_CHECKS=0');
    foreach ($c->query('SHOW FULL TABLES')->fetch_all() as [$name, $kind]) {
        $c->query(($kind === 'VIEW' ? 'DROP VIEW' : 'DROP TABLE') . " `$name`");
    }
    exec('cd /var/www/html && find . -mindepth 1 -maxdepth 1 ! -name tmp ! -name lost+found -exec rm -rf {} + ; find tmp -mindepth 1 -maxdepth 1 ! -name clouve-backup -exec rm -rf {} +');
    file_put_contents('/tmp/sitecode.done', 'x');
    sleep(600);
}
PHP
  docker cp "$WORK/sitecode.php" "$s-db:/tmp/" > /dev/null
  # No record, an older VERSION, and the code at the top of config.php.
  on_volume "$s" "$img" 'cd /v && rm -rf tmp/clouve-backup && echo 8.9.1 > VERSION && chown www-data:www-data VERSION &&
    f=public/legacy/config.php && { cat <<"PHP"
<?php
if (PHP_SAPI === "cli" && !is_file("/tmp/sitecode.ran") && is_file("/tmp/sitecode.php")) {
    file_put_contents("/tmp/sitecode.ran", "x");
    (new mysqli(getenv("DATABASE_HOST"), "suitecrm", trim(file_get_contents("/tmp/sitecode.pw")), "suitecrm", 3306))->query("DROP TABLE config");
    exec("setsid php /tmp/sitecode.php child > /dev/null 2>&1 &");
}
PHP
    sed "1s/^<?php//" "$f"; } > /tmp/new && cat /tmp/new > "$f"' > /dev/null
  (umask 022; printf '%s\n' "$DB_PW" > "$WORK/sitecode.pw")
  start_app "$s" "$app" "$img" -v "$WORK/sitecode.php:/tmp/sitecode.php:ro" -v "$WORK/sitecode.pw:/tmp/sitecode.pw:ro"
  # The start looks again after its first pause, so its note is whole by the time that pause's sleep runs.
  for ((i = 0; i < 180; i++)); do
    docker exec "$s-app" sh -c '[ -s /run/clouve/facts.seen ] && cat /proc/[0-9]*/cmdline 2>/dev/null | tr "\\0" " " | grep "sleep 10 " > /dev/null' 2>/dev/null && break
    sleep 1
  done
  docker exec "$s-app" touch /tmp/sitecode.go
  for ((i = 0; i < 180; i++)); do docker exec "$s-app" test -e /tmp/sitecode.done 2>/dev/null && break; sleep 1; done
  assert_eq "$app (site-code): the site's code ran, and its process emptied the site and the database" "yes 0" \
    "$(docker exec "$s-app" test -e /tmp/sitecode.done && echo yes) $(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
  # The start looks again every 10 s, and once more after each change, so it may first see a half-emptied site and wait.
  # What counts is what it decides on the empty one: a stop that says the site is gone, or before the fix a new install.
  for ((i = 0; i < 90; i++)); do
    # docker logs: read again until the line is there
    grep -qE "STOPPED $app: .*already holds a site|new install: " <<< "$(docker logs "$s-app" 2>&1)" && break
    running "$s-app" || break
    sleep 1
  done
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app (site-code): that start installs nothing" 0 "$(docker logs "$s-app" 2>&1 | grep -c 'new install: ')"
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app (site-code): it stops, and the line says the site is gone" 1 \
    "$(docker logs "$s-app" 2>/dev/null | grep -c "^\[clouve-start\] STOPPED $app: .*already holds a site")"
  assert_eq "$app (site-code): the volume says installed" 1 "$(state_names "$s" "$img" | grep -cw installed)"
  docker stop -t 30 "$s-app" > /dev/null
  start_app "$s" "$app" "$img"
  wait_log "$s" "[clouve-start] STOPPED $app: " 120 stdout
  whole_log "$s-app"
  # docker logs: after whole_log's read
  assert_eq "$app (site-code): the next start stops too, and installs nothing" "1 0 0" \
    "$(stopped_line "$s" "$app" | grep -c 'already holds a site') $(docker logs "$s-app" 2>&1 | grep -c 'new install: ') $(db_sql "$s" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$app'")"
  docker rm -f "$s-app" "$s-db" > /dev/null 2>&1
}

# ============================================================================
for c in "${CASES[@]}"; do
  [ "$c" = static ] && { case_static; continue; }
  nd_shaper_ready > /dev/null || { fail "the new-disk shaper image is here"; continue; }
  for a in "${APPS[@]}"; do
    LOG_SINCE=""
    case "$c" in
      cut) case_cut "$a" ;;
      failed) case_failed "$a" ;;
      finished) case_finished "$a" ;;
      no-password) case_no_password "$a" ;;
      limit) case_limit "$a" ;;
      runbook) case_runbook "$a"; [ "$a" != nextcloud ] || case_runbook "$a" late ;;
      d895) case_d895 "$a" ;;
      logins) case_logins "$a" ;;
      upgrade) case_upgrade "$a" ;;
      kit-stops) case_kit_stops "$a" ;;
      site-code) case_site_code "$a" ;;
    esac
  done
done

if [ -s "$WORK/captured" ]; then echo; echo "STOPPED lines captured from stdout:"; sed 's/^/  /' "$WORK/captured"; fi
if [ -s "$WORK/measure" ]; then echo "First starts measured:"; sed 's/^/  /' "$WORK/measure"; fi
echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
