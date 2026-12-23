# shellcheck shell=bash
# ============================================================================
# WordPress's side of the install gate (install-gate.sh): its own test, its database check and its redo
# ============================================================================
# Up to 5.0.2 a start installed WordPress whenever `SELECT 1 FROM wp_options` failed, for any reason, and went on to
# Apache when the install failed. A first start cut off during the install (the pod restarted, evicted or out of
# memory) left a site that never served or that nobody could sign in to, and every later start took it for installed
# (D503-216). Now install-gate.sh decides, from root's record in /var/www/html/.clouve-state, with these functions:
#   gate_app_installed  WordPress's own test, which has three answers (design-kit 14.2, WORDS 35): the options table
#                       answers a SELECT (installed); MySQL says the table doesn't exist (error 1146), or
#                       information_schema lists no such table (not installed, unless the site's wp-config.php names
#                       the prefix of another WordPress in the database, D503-1115); anything else after the tries
#                       (unknown): the start logs WORDS 35's line and ends, with no note and nothing changed.
#   gate_db_empty       no table with the site's prefix in the database, and no WordPress under another prefix.
#   gate_volumes_new    install-gate.sh's, except that the image's own skeleton counts as new too: the official image
#                       keeps wp-content/ with empty cache/, plugins/ and themes/ at /var/www/html, and Docker copies it
#                       into a new named volume (a cluster's new disk has none of it).
#   wp_redo_cut_install for S/installing without S/installed: what the cut install made goes (the site's tables once
#                       the killed install's statements have ended, then everything on the volume but S and
#                       lost+found, removed as www-data), and the start installs as on a new volume.
# Nothing of the start's ownership passes reaches S: the top folder's claim changes the folder alone, and the uploads
# step works inside wp-content/uploads. These functions need db_query's settings (DB_HOST, DB_PORT and the
# WORDPRESS_DB_* settings) and WP_DIR. None of them prints anything that was in a file or the database.
# ============================================================================

INSTALL_STATE_NAME=.clouve-state
# How long the redo waits for the cut-off install's last statements to end in the database, in seconds.
INSTALL_REDO_WAIT=180
# WordPress's own test, and each read of wp_admin_check: how many tries, and the pause between two, before the answer
# counts as unknown.
WP_TEST_TRIES=5
WP_TEST_PAUSE=5

# wp_prefix: WORDPRESS_TABLE_PREFIX (wp_ by default), when it is one WordPress takes (letters, digits and _); status 1
# otherwise.
wp_prefix() {
  local p="${WORDPRESS_TABLE_PREFIX:-wp_}"
  [[ "$p" =~ ^[A-Za-z0-9_]{1,32}$ ]] || return 1
  printf '%s\n' "$p"
}

# _wp_like PREFIX: PREFIX as a LIKE pattern for every table that starts with it (_ escaped).
_wp_like() { printf '%s\n' "${1//_/\\\\_}%"; }

# _wp_sql QUERY: one query on the site's database, rows tab-separated with no header, MySQL's own message on stderr.
# The password goes in the client's environment, never on its command line; 5 s to connect, 10 s in all.
_wp_sql() {
  MYSQL_PWD="${WORDPRESS_DB_PASSWORD:-}" timeout 10 mysql --connect-timeout=5 -h "$DB_HOST" -P "$DB_PORT" \
    -u "${WORDPRESS_DB_USER:-}" -N -B "${WORDPRESS_DB_NAME:-}" -e "$1"
}

# wp_table_count: how many tables with the site's prefix the database has; status 1 when it can't be read.
wp_table_count() {
  local p n
  p="$(wp_prefix)" || return 1
  n="$(_wp_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_wp_like "$p")'" 2>/dev/null)" ||
    return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  echo "$n"
}

# wp_other_prefixes: the table prefixes, one per line, of every other WordPress in the database: an options and a users
# table with the same prefix, which isn't the site's (D503-1115). A prefix WordPress doesn't take is printed as "?".
# Status 1 when the database can't be read.
wp_other_prefixes() {
  local p rows x
  p="$(wp_prefix)" || return 1
  rows="$(_wp_sql "SELECT CONCAT('=', LEFT(o.table_name, CHAR_LENGTH(o.table_name) - 7)) FROM information_schema.tables o JOIN information_schema.tables u ON u.table_schema = o.table_schema AND BINARY u.table_name = BINARY CONCAT(LEFT(o.table_name, CHAR_LENGTH(o.table_name) - 7), 'users') WHERE o.table_schema = DATABASE() AND BINARY RIGHT(o.table_name, 7) = BINARY 'options' ORDER BY 1" 2>/dev/null)" ||
    return 1
  while IFS= read -r x; do
    [[ "$x" == =* && "$x" != "=$p" ]] || continue
    x="${x#=}"
    [[ "$x" =~ ^[A-Za-z0-9_]{1,64}$ ]] || x="?"
    printf '%s\n' "$x"
  done <<< "$rows"
}

# wp_config_prefix: the table prefix the site's own wp-config.php sets, whatever way it sets it. wp-cli reads it as
# www-data (lib.sh's wp_www), which runs that file, with no password but the database's; the caller uses the answer only
# when the database holds a WordPress with that prefix. Nothing when there is no wp-config.php or it names none; status 2
# when wp-cli didn't end within 60 s.
wp_config_prefix() {
  local x rc=0
  [[ -f "$WP_DIR/wp-config.php" ]] || return 0
  x="$(cd -P -- "$WP_DIR" && wp_www timeout 60 wp config get table_prefix --type=variable --skip-plugins --skip-themes 2>/dev/null < /dev/null)" || rc=$?
  [[ "$rc" != 124 ]] || return 2
  x="${x##*$'\n'}"
  if [[ "$rc" == 0 && "$x" =~ ^[A-Za-z0-9_]{1,64}$ ]]; then printf '%s\n' "$x"; fi
  return 0
}

# wp_config_user_tables: the tables of the site's users when its wp-config.php gives them names of their own (WordPress's
# CUSTOM_USER_TABLE and CUSTOM_USER_META_TABLE, for users that sites share; D503-1165), as lines "users NAME" and
# "usermeta NAME", a NAME being a table's, or a database's and a table's with a dot. wp-cli reads them as wp_config_prefix
# does. Nothing when wp-config.php names none or wp-cli can't read it; status 2 when wp-cli didn't end within 60 s.
wp_config_user_tables() {
  local out rc=0
  [[ -f "$WP_DIR/wp-config.php" ]] || return 0
  out="$(cd -P -- "$WP_DIR" && wp_www timeout 60 wp config list DB_USER CUSTOM_USER_TABLE CUSTOM_USER_META_TABLE --strict --fields=name,value --format=csv --skip-plugins --skip-themes 2>/dev/null < /dev/null)" || rc=$?
  [[ "$rc" != 124 ]] || return 2
  sed -nE 's/^CUSTOM_USER_TABLE,([A-Za-z0-9_$]+(\.[A-Za-z0-9_$]+)?)$/users \1/p; s/^CUSTOM_USER_META_TABLE,([A-Za-z0-9_$]+(\.[A-Za-z0-9_$]+)?)$/usermeta \1/p' <<< "$out"
}

# _wp_elsewhere: for a site whose options table isn't there under the setting's prefix. Status 0 when the database holds
# another WordPress whose prefix the site's own wp-config.php names: someone gave the tables another prefix, and
# WordPress serves the site with them, as it did on 5.0.2 (WP_SITE_PREFIX is that prefix). 1 when it doesn't, with the
# other prefixes in WP_OTHER_PREFIXES; 2 when it can't tell yet (WP_TEST_CLASS).
_wp_elsewhere() {
  local x
  WP_SITE_PREFIX=""
  WP_OTHER_PREFIXES="$(wp_other_prefixes)" || { WP_TEST_CLASS="the list of its tables can't be read"; return 2; }
  [[ -n "$WP_OTHER_PREFIXES" ]] || return 1
  x="$(wp_config_prefix)" || { WP_TEST_CLASS="wp-config.php couldn't be read within 60 s"; return 2; }
  [[ -n "$x" ]] && grep -qxF -- "$x" <<< "$WP_OTHER_PREFIXES" || return 1
  WP_SITE_PREFIX="$x"
}

# _wp_options_once: one try of the test. Status 0 when the options table answers, 1 when it isn't there (MySQL's
# error 1146, or information_schema, read after another error, lists no such table), 2 when the answer is unknown, with
# its class in WP_TEST_CLASS: MySQL's error number, "no answer within 10 s", or mysql's exit status. When it isn't there,
# _wp_elsewhere has the last word.
_wp_options_once() {
  local p out rc=0 n err
  p="$(wp_prefix)" || { WP_TEST_CLASS="WORDPRESS_TABLE_PREFIX isn't a table prefix WordPress takes"; return 2; }
  out="$(_wp_sql "SELECT 1 FROM \`${p}options\` LIMIT 1" 2>&1 >/dev/null)" || rc=$?
  [[ "$rc" == 0 ]] && return 0
  if grep -qE '^ERROR 1146 ' <<< "$out"; then
    _wp_elsewhere
    return
  fi
  err="$(grep -m1 -oE '^ERROR [0-9]+' <<< "$out")" || err=""
  if [[ "$rc" == 124 ]]; then
    WP_TEST_CLASS="no answer within 10 s"
  elif [[ -n "$err" ]]; then
    WP_TEST_CLASS="MySQL error ${err#ERROR }"
  else
    WP_TEST_CLASS="mysql exit $rc"
  fi
  n="$(_wp_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = '${p}options'" 2>/dev/null)" ||
    return 2
  [[ "$n" == 0 ]] || return 2
  _wp_elsewhere
}

# wp_options_test: WordPress's own test, run once per start and kept (WP_TEST_RESULT): status 0 installed, 1 not
# installed, 2 unknown after WP_TEST_TRIES tries (WP_TEST_CLASS says why). A stop request ends the tries (stopped).
wp_options_test() {
  local i rc
  if [[ -n "${WP_TEST_RESULT:-}" ]]; then return "$WP_TEST_RESULT"; fi
  for ((i = 1; i <= WP_TEST_TRIES; i++)); do
    rc=0
    _wp_options_once || rc=$?
    if [[ "$rc" != 2 ]]; then
      WP_TEST_RESULT=$rc
      return "$rc"
    fi
    if declare -F stopped > /dev/null; then stopped; fi
    ((i == WP_TEST_TRIES)) || { if declare -F pause > /dev/null; then pause "$WP_TEST_PAUSE"; else sleep "$WP_TEST_PAUSE"; fi; }
  done
  WP_TEST_RESULT=2
  return 2
}

# wp_test_unknown_line: WORDS 35, for a start whose test stayed unknown.
wp_test_unknown_line() {
  echo "[clouve-start] WordPress's database didn't answer whether WordPress is installed (${WP_TEST_CLASS:-no answer}) after $WP_TEST_TRIES tries, so the start ends here and the next one asks again. Nothing was changed." >&2
}

# gate_app_installed: install-gate.sh's test (wp_options_test). For a site that isn't installed it also says what is
# gone (WORDS 25) and what support does: only a restore has the options table (GATE_REPAIR=no) on a site the gate
# recorded as installed; with no record the first install may have been cut before 5.0.3, and the README has its steps
# (GATE_REPAIR=first).
# shellcheck disable=SC2034  # GATE_GONE and GATE_REPAIR are install-gate.sh's (gate_stop)
gate_app_installed() {
  local rc=0
  wp_options_test || rc=$?
  [[ "$rc" == 1 ]] || return "$rc"
  GATE_GONE="WordPress's options table is gone"
  if gate_has installed; then GATE_REPAIR=no; else GATE_REPAIR=first; fi
  return 1
}

# wp_other_prefix_reason: the reason of the STOPPED line for a site whose options table is gone while the database holds
# another WordPress (WP_OTHER_PREFIXES) that the site's wp-config.php doesn't name (D503-1115).
wp_other_prefix_reason() {
  local list
  list="$(head -n 5 <<< "$WP_OTHER_PREFIXES" | paste -sd ' ' -)"
  printf '%s\n' "The database has no WordPress options table with the site's table prefix ($(wp_prefix)), but it holds a WordPress with another prefix (${list// /, }), and the site's wp-config.php doesn't name that one. So WordPress isn't installed again. Nothing was changed. If those tables are the site's, Clouve support sets WORDPRESS_TABLE_PREFIX to their prefix and starts the container again. If not, Clouve support restores the deployment from a backup."
}

# gate_db_empty: status 0 when the database has no table with the site's prefix and no other WordPress, 1 when it has
# one, 2 when it can't be read.
gate_db_empty() {
  local n
  [[ -z "${WP_OTHER_PREFIXES:-}" ]] || return 1
  n="$(wp_table_count)" || return 2
  [[ "$n" == 0 ]]
}

# _wp_skeleton_here: in /var/www/html, status 0 when it holds nothing but lost+found (root's), S, and the official
# image's skeleton: a folder wp-content holding at most the empty folders cache, plugins and themes. find follows no
# link, so a link at any of those names is content.
_wp_skeleton_here() {
  local out
  out="$(find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$INSTALL_STATE_NAME" \
    ! \( -name wp-content -type d \) -print -quit)" || return 1
  [[ -z "$out" ]] || return 1
  [[ -d wp-content && ! -L wp-content ]] || return 0
  out="$(find wp-content -mindepth 1 ! \( -type d \( -path wp-content/cache -o -path wp-content/plugins -o \
    -path wp-content/themes \) \) -print -quit)" || return 1
  [[ -z "$out" ]]
}

# gate_volumes_new: install-gate.sh's rule for WordPress's one volume, with the image's skeleton counted as new.
gate_volumes_new() {
  _gate_in "$WP_DIR" _wp_skeleton_here 2>/dev/null
}

# _wp_busy_connections: how many other connections of the site's database user are running a statement (MySQL goes
# on running a killed client's statement; without the PROCESS privilege the user sees only its own connections).
_wp_busy_connections() {
  _wp_sql "SELECT COUNT(*) FROM information_schema.processlist WHERE user = SUBSTRING_INDEX(USER(), '@', 1)
    AND id <> CONNECTION_ID() AND command NOT IN ('Sleep', 'Daemon')"
}

# _wp_wait_for_quiet_database: status 0 once no other connection of the user runs a statement; 1 when one still does
# after INSTALL_REDO_WAIT seconds, 2 when the count can't be read. Logs one line when it has to wait.
_wp_wait_for_quiet_database() {
  local end=$((SECONDS + INSTALL_REDO_WAIT)) n said=false
  while :; do
    n="$(_wp_busy_connections 2>/dev/null)" || return 2
    [[ "$n" =~ ^[0-9]+$ ]] || return 2
    [[ "$n" == 0 ]] && return 0
    if [[ "$said" == false ]]; then
      gate_redo_waiting "$n" "$INSTALL_REDO_WAIT"
      said=true
    fi
    ((SECONDS < end)) || return 1
    sleep 2
  done
}

# _wp_drop_tables: drops every table (and view) with the site's prefix. A name with anything but letters, digits and _
# stops it (status 3) before anything is dropped.
_wp_drop_tables() {
  local p rows t kind tables="" views=""
  p="$(wp_prefix)" || return 1
  rows="$(_wp_sql "SELECT table_name, table_type FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name LIKE '$(_wp_like "$p")'")" ||
    return 1
  while IFS=$'\t' read -r t kind; do
    [[ -n "$t" ]] || continue
    [[ "$t" == "$p"* && "$t" =~ ^[A-Za-z0-9_]+$ ]] || return 3
    if [[ "$kind" == VIEW ]]; then views+="${views:+, }\`$t\`"; else tables+="${tables:+, }\`$t\`"; fi
  done <<< "$rows"
  if [[ -n "$views" ]]; then _wp_sql "DROP VIEW IF EXISTS $views" || return 1; fi
  if [[ -n "$tables" ]]; then _wp_sql "SET FOREIGN_KEY_CHECKS = 0; DROP TABLE IF EXISTS $tables" || return 1; fi
}

# _wp_empty_as_www_data: from inside /var/www/html, removes every entry but a lost+found folder of root's and S, as
# www-data with an empty environment (design-kit 14.2's redo step 3): www-data owns all that the cut install made, and
# root follows no link. 5.0.2 ran wp-cli as root, though, which leaves empty folders of root's (uploads/<year>/<month>)
# that www-data can't remove: root removes those first, by rmdir alone, so it can take no file and follow no link. Then,
# as root, status 0 only when nothing else is left.
_wp_empty_as_www_data() {
  find -P . -xdev -depth -mindepth 2 ! -path "./$INSTALL_STATE_NAME/*" ! -path './lost+found/*' -type d -user root -empty \
    -delete 2>/dev/null || true
  env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp \
    setpriv --reuid=www-data --regid=www-data --init-groups -- \
    find . -mindepth 1 -maxdepth 1 ! \( -name lost+found -type d -user root \) ! -name "$INSTALL_STATE_NAME" \
    -exec rm -rf -- {} + 2>/dev/null
  [[ -z "$(_gate_other_entry "$GATE_TOP")" ]]
}

# wp_redo_cut_install: for S/installing without S/installed. Logs its line (WORDS 36), waits until the cut install's
# statements have ended in the database, drops the site's tables and checks that none is left, then empties the volume
# (S and lost+found stay), so that the start installs as on a new site. Status 1, after one line that says what is left
# (gate_redo_failed), when a step fails; S/installing stays until an install has finished, so the next start tries again.
wp_redo_cut_install() {
  local n rc=0
  gate_redo_line
  _wp_wait_for_quiet_database || rc=$?
  case "$rc" in
    0) ;;
    1) gate_redo_failed "the cut install's database statements still run after $INSTALL_REDO_WAIT s"; return 1 ;;
    *) gate_redo_failed "the site's database can't be read"; return 1 ;;
  esac
  _wp_drop_tables || rc=$?
  case "$rc" in
    0) ;;
    3) gate_redo_failed "a table in the site's database has a name the redo doesn't expect, so no table was removed"; return 1 ;;
    *) gate_redo_failed "the site's tables couldn't all be removed"; return 1 ;;
  esac
  n="$(wp_table_count)" || n=""
  if [[ "$n" != 0 ]]; then
    gate_redo_failed "${n:-some} of the site's tables are still there after they were removed"
    return 1
  fi
  if ! _gate_in "$WP_DIR" _wp_empty_as_www_data; then
    gate_redo_failed "some files in $WP_DIR couldn't be removed"
    return 1
  fi
  # The next decision of this start reads the database again.
  WP_TEST_RESULT=""
}

# wp_version_of FILE: the WordPress version that FILE (a wp-includes/version.php) names, read as www-data with no
# environment, never through a link or a pipe; nothing when it names none.
wp_version_of() {
  local v
  v="$(env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp \
    setpriv --reuid=www-data --regid=www-data --init-groups -- \
    dd if="$1" iflag=nofollow,nonblock bs=65536 count=1 status=none 2>/dev/null |
    sed -n "s/^\$wp_version = '\([0-9A-Za-z.-]*\)';.*/\1/p")"
  [[ "$v" =~ ^[0-9]+(\.[0-9]+){1,2}(-[A-Za-z0-9]+)?$ ]] && printf '%s\n' "$v"
  return 0
}

# D503-895: 5.0.2's first install ran `wp core install` with no password, so wp-cli made a random one, and then set the
# deployment's password in a second process (wp eval). A start killed between the two left an admin nobody can sign in
# as, and 5.0.2's next start served the site. A start that finds no record (neither S/installed nor S/installing) on a
# site whose options table is there runs wp_admin_check before the gate records the site as installed. It sets
# WP_ADMIN_WHY and returns:
#   0  nothing to do. Someone has used the admin pages, whoever they are and whatever the admin's login is (a
#      session_tokens, dashboard_quick_press_last_post_id or user-settings entry in any user's meta: a sign-in that ended
#      with a sign-out removes session_tokens, but its first look at the dashboard left the other two). Or nobody has, and
#      the admin signs in with the deployment's password, or the site's users were changed, which a cut install can't do:
#      it has several users and none has the admin's login, or another user is the administrator;
#   1  nobody has ever used the admin pages and the deployment's password doesn't match: the caller sets it
#      (wp_admin_set_password) and applies the first install's settings, which that install never reached;
#   2  an answer that leaves it open whether the install was cut (WP_ADMIN_WHY says which, in words for the STOPPED line):
#      the caller stops. A site someone has used never gets here; the README lists every reason;
#   3  no answer: a read failed WP_TEST_TRIES times, or PHP didn't run (WP_ADMIN_WHY says which). The caller ends the start
#      with nothing changed, and the next one asks again (D503-1116).
# A site whose tables have another prefix (WP_SITE_PREFIX, D503-1115) was changed by its owner, so it isn't a cut one: 0.
# Use is read before anything else can stop the site: from the prefix's own table of the users' meta, then from the tables
# that wp-config.php names (wp_config_user_tables), which every later read uses too (D503-1165).
# The admin is the user with the login WordPress made of WORDPRESS_ADMIN_USER (wp_stored_login), or the site's one user
# when that isn't theirs: a cut install has one user, the admin.
# The deployment's password is the caller's unexported wp_admin_password. The database is read with root's client (no
# code of the site runs), and the password is checked as www-data, with no environment, by the image's own copy of
# WordPress's check (wp_check_password without the site's plugins' filter), the password and the hash on its stdin.
# The site served under 5.0.2, so its files are the site's: no process that loads them ever gets the password (the
# design's 14.2). WP_ADMIN_ID is the admin's user id and WP_USERS the users' table, for wp_admin_set_password.
# shellcheck disable=SC2016  # PHP code
WP_HASH_PHP='
$in = explode("\n", (string) stream_get_contents(STDIN), 2);
$hash = $in[0];
$password = trim($in[1] ?? "");
if (strlen($hash) <= 32) {
    $ok = hash_equals($hash, md5($password));
} elseif (strlen($password) > 4096) {
    $ok = false;
} elseif (str_starts_with($hash, "\$wp")) {
    $ok = password_verify(base64_encode(hash_hmac("sha384", $password, "wp-sha384", true)), substr($hash, 3));
} elseif (str_starts_with($hash, "\$P\$")) {
    require "/usr/src/wordpress/wp-includes/class-phpass.php";
    $ok = (new PasswordHash(8, true))->CheckPassword($password, $hash);
} else {
    $ok = password_verify($password, $hash);
}
echo $ok ? "match\n" : "differs\n";'
# wp_stored_login: the login WordPress stores for WORDPRESS_ADMIN_USER. The platform makes that setting from the owner's
# name, and WordPress takes out of a login what it doesn't keep: Jose_Garcia for José_García, Sean_OBrien for Sean_O'Brien
# (D503-1062). The image's own sanitize_user (strict, as wp_insert_user calls it) makes it, as www-data, with no
# environment, no site code and the setting on stdin. The first install ran in WordPress's default language, en_US.
# Status 1, and nothing printed, when it isn't one WordPress takes (1 to 60 characters); 2 when PHP didn't run.
# shellcheck disable=SC2016  # PHP code
WP_LOGIN_PHP='
define("ABSPATH", "/usr/src/wordpress/");
define("WPINC", "wp-includes");
function get_locale() { return "en_US"; }
foreach (["compat-utf8", "compat", "plugin", "utf8", "formatting"] as $f) {
    require ABSPATH . WPINC . "/$f.php";
}
echo sanitize_user((string) stream_get_contents(STDIN), true), "\n";'
wp_stored_login() {
  local login
  login="$(printf '%s\n' "${WORDPRESS_ADMIN_USER:-}" |
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp \
      setpriv --reuid=www-data --regid=www-data --init-groups -- php -d display_errors=stderr -r "$WP_LOGIN_PHP" 2>/dev/null)" ||
    return 2
  [[ "$login" =~ ^[A-Za-z0-9\ _.@-]{1,60}$ ]] || return 1
  printf '%s\n' "$login"
}
# _wp_read QUERY WHAT: QUERY's rows in WP_READ. Status 1 when MySQL says a table it reads doesn't exist (error 1146: an
# answer); 3, with WP_ADMIN_WHY, when no try of WP_TEST_TRIES got an answer. It runs in the caller's shell, so that a stop
# request ends the tries (stopped).
_wp_read() {
  local i rc out err
  for ((i = 1; i <= WP_TEST_TRIES; i++)); do
    rc=0
    # The rows on fd 3, mysql's messages in err: a warning never passes for a row. Exit 11 for error 1146.
    out="$({ err="$(_wp_sql "$1" 2>&1 >&3)" && exit 0; grep -qE '^ERROR 1146 ' <<< "$err" && exit 11; exit 1; } 3>&1)" || rc=$?
    if [[ "$rc" == 0 ]]; then
      WP_READ="$out"
      return 0
    fi
    WP_READ=""
    [[ "$rc" != 11 ]] || return 1
    if declare -F stopped > /dev/null; then stopped; fi
    ((i == WP_TEST_TRIES)) || { if declare -F pause > /dev/null; then pause "$WP_TEST_PAUSE"; else sleep "$WP_TEST_PAUSE"; fi; }
  done
  WP_ADMIN_WHY="$2 can't be read"
  return 3
}

# _wp_read_use PREFIX TABLE: _wp_read for how many traces of use the users' meta in TABLE holds.
_wp_read_use() {
  _wp_read "SELECT COUNT(*) FROM $2 WHERE meta_key IN ('session_tokens', '${1}dashboard_quick_press_last_post_id', '${1}user-settings')" "the users' meta"
}

wp_admin_check() {
  local p login="" lrc=0 rc mrc=0 row="" id hash users verdict names x meta
  WP_ADMIN_WHY="" WP_ADMIN_ID=""
  [[ -z "${WP_SITE_PREFIX:-}" ]] || return 0
  p="$(wp_prefix)" || { WP_ADMIN_WHY="the site's table prefix isn't one WordPress takes"; return 2; }
  # Use first: a site someone has used is never stopped, whatever its tables or its admin are (D503-1062, D503-1165).
  WP_USERS="\`${p}users\`" meta="\`${p}usermeta\`"
  _wp_read_use "$p" "$meta" || mrc=$?
  ((mrc != 3)) || return 3
  ((mrc != 0)) || [[ "$WP_READ" == 0 ]] || return 0
  names="$(wp_config_user_tables)" || { WP_ADMIN_WHY="wp-config.php couldn't be read within 60 s"; return 3; }
  x="$(sed -n 's/^users //p' <<< "$names")"
  [[ -z "$x" ]] || WP_USERS="\`${x/./\`.\`}\`"
  x="$(sed -n 's/^usermeta //p' <<< "$names")"
  if [[ -n "$x" ]]; then
    meta="\`${x/./\`.\`}\`" mrc=0
    _wp_read_use "$p" "$meta" || mrc=$?
    ((mrc != 3)) || return 3
    ((mrc != 0)) || [[ "$WP_READ" == 0 ]] || return 0
  fi
  rc=0; _wp_read "SELECT COUNT(*) FROM $WP_USERS" "the site's users table" || rc=$?
  ((rc != 3)) || return 3
  ((rc == 0)) || { WP_ADMIN_WHY="the site has no users table, so nobody can sign in"; return 2; }
  users="$WP_READ"
  [[ "$users" != 0 ]] || { WP_ADMIN_WHY="the site has no user, so nobody can sign in"; return 2; }
  ((mrc == 0)) || { WP_ADMIN_WHY="the site has no table of its users' meta, so nobody can manage it"; return 2; }
  login="$(wp_stored_login)" || lrc=$?
  if ((lrc == 0)); then
    _wp_read "SELECT ID, user_pass FROM $WP_USERS WHERE user_login = '$login' LIMIT 1" "the site's users table" || return 3
    row="$WP_READ"
  elif [[ "$users" != 1 ]]; then
    ((lrc == 1)) || { WP_ADMIN_WHY="the login WordPress made of WORDPRESS_ADMIN_USER couldn't be worked out"; return 3; }
    WP_ADMIN_WHY="the site has several users, and WordPress can't have made a login of WORDPRESS_ADMIN_USER"
    return 2
  fi
  if [[ -z "$row" ]]; then
    [[ "$users" == 1 ]] || return 0
    _wp_read "SELECT ID, user_pass FROM $WP_USERS LIMIT 1" "the site's users table" || return 3
    row="$WP_READ"
  fi
  id="${row%%$'\t'*}" hash="${row#*$'\t'}"
  [[ "$id" =~ ^[0-9]+$ && "$hash" != "$row" ]] || { WP_ADMIN_WHY="the admin's row can't be read"; return 3; }
  # wp_install makes the user first and gives it the administrator role in a later step (D503-1063).
  _wp_read "SELECT COUNT(*), COALESCE(SUM(user_id = $id), 0) FROM $meta WHERE meta_key = '${p}capabilities' AND meta_value LIKE '%\"administrator\"%'" "the users' meta" ||
    return 3
  [[ "${WP_READ%%$'\t'*}" != 0 ]] || { WP_ADMIN_WHY="no user is an administrator, so nobody can manage the site"; return 2; }
  [[ "${WP_READ#*$'\t'}" != 0 ]] || return 0
  [[ -n "${wp_admin_password:-}" ]] || { WP_ADMIN_WHY="WORDPRESS_ADMIN_PASSWORD is empty, so the admin's password can't be checked"; return 2; }
  verdict="$(printf '%s\n%s\n' "$hash" "$wp_admin_password" |
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp \
      setpriv --reuid=www-data --regid=www-data --init-groups -- php -d display_errors=stderr -r "$WP_HASH_PHP" 2>/dev/null)"
  case "$verdict" in
    match) return 0 ;;
    differs) WP_ADMIN_ID="$id"; return 1 ;;
  esac
  WP_ADMIN_WHY="the admin's password couldn't be checked"
  return 3
}

# wp_admin_set_password: for wp_admin_check's status 1, sets the admin's (WP_ADMIN_ID's) password to the deployment's
# without any code of the site. The image's own copy of WordPress's portable hasher (class-phpass.php, whose $P$ hashes
# every WordPress since 2.5 checks, and rehashes in its own form at the next sign-in) makes the hash as www-data, with
# no environment and the password on its stdin, trimmed as wp_set_password stores it; root's database client writes it,
# with the reset key cleared as wp_set_password clears it, the statement on its stdin. Then wp_admin_check must find the
# password the deployment's. Status 0 when it is.
# shellcheck disable=SC2016  # PHP code
WP_HASHER_PHP='
$password = trim((string) stream_get_contents(STDIN));
if ($password === "" || strlen($password) > 4096) {
    exit(1);
}
require "/usr/src/wordpress/wp-includes/class-phpass.php";
echo (new PasswordHash(8, true))->HashPassword($password), "\n";'
wp_admin_set_password() {
  local id="${WP_ADMIN_ID:-}" hash
  [[ "$id" =~ ^[0-9]+$ && -n "${WP_USERS:-}" && -n "${wp_admin_password:-}" ]] || return 1
  hash="$(printf '%s\n' "$wp_admin_password" |
    env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp \
      setpriv --reuid=www-data --regid=www-data --init-groups -- php -d display_errors=stderr -r "$WP_HASHER_PHP" 2>/dev/null)" ||
    return 1
  [[ "$hash" =~ ^\$P\$[./0-9A-Za-z]{31}$ ]] || return 1
  printf "UPDATE %s SET user_pass = '%s', user_activation_key = '' WHERE ID = %s;\n" "$WP_USERS" "$hash" "$id" |
    MYSQL_PWD="${WORDPRESS_DB_PASSWORD:-}" timeout 10 mysql --connect-timeout=5 -h "$DB_HOST" -P "$DB_PORT" \
      -u "${WORDPRESS_DB_USER:-}" "${WORDPRESS_DB_NAME:-}" > /dev/null 2>&1 || return 1
  wp_admin_check
}

# wp_admin_unproven_reason: the reason of the STOPPED line for wp_admin_check's status 2 (D503-895). The caller logs it
# through install-gate.sh's stop (the note, then the stopped page and the wait).
wp_admin_unproven_reason() {
  printf '%s\n' "There's no record that WordPress's first install on this volume finished, and this start can't tell whether it was cut off before 5.0.3: $WP_ADMIN_WHY. Nothing was changed. If the site never served, Clouve support installs it again and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support restores it from a backup."
}
