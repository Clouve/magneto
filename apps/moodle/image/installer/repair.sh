#!/bin/bash
# ============================================================================
# repair.sh: support puts back the piece whose loss stopped Moodle (design-kit d6 m4, WORDS 25/26)
# ============================================================================
# When the install gate's STOPPED line ends with "Clouve support puts the missing piece back from the image, which
# keeps everything on the site", support runs this as root in the waiting Moodle container (kubectl exec or docker
# exec, where the deployment's settings are in the environment), then restarts the container. It puts back the one
# piece the line names, and only while the site's database still holds the finished site:
#   config.php is gone: a new one, as install.php writes it (install_generate_configphp), from the deployment's
#     settings (DB_HOST, DB_NAME, DB_USER, DB_PASSWORD, MOODLE_URL) and the collation of the site's tables, www-data's,
#     mode 644; only when nothing at all is at /var/www/html/config.php and the database's rolesactive is 1.
#   the mark that Moodle's install finished is gone (mdl_config's rolesactive isn't 1): set to 1 again, only when
#     config.php is there and the gate recorded the site as installed (.clouve-state/installed), so 5.0.3's install
#     got to its end and the site's own code took the mark away.
# Anything else changes nothing and says why in one line: a site whose config.php and finished install, or whose
# settings table, are gone needs the restore from a backup, unless the gate has no record that its install finished
# and it never served: its first install was cut before 5.0.3, and the README's steps for that ("A first install that
# was stopped part way") install it again. Status 0 when it put a piece back, 1 when not, 2 when it is
# given an argument other than -h or --help alone (nothing is done then; D503-1300).
# It runs no PHP and nothing of the site's. config.php is made from inside /var/www/html (in_folder: cd -P and a
# /bin/pwd -P check) with perl's O_CREAT|O_EXCL|O_NOFOLLOW, so a link, or anything else www-data puts at the name
# first, makes it fail; the password reaches the file through perl's environment, never a command line, and nothing
# of the file is printed. (tests/moodle-cut-install.test.sh, finished)
set -u
# -h or --help, alone, prints the lines above. Any other argument is refused, with status 2, before anything is read
# or changed (D503-1300).
case "$#:${1:-}" in
  0:) ;;
  1:-h | 1:--help)
    awk 'NR > 1 && /^#/ { if ($0 !~ /^# =+$/) { sub(/^# ?/, ""); print }; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
    exit 0
    ;;
  *)
    echo "repair.sh takes no argument (only -h or --help, alone, which print what it does);" \
      "it was given: $*. Nothing was changed." >&2
    exit 2
    ;;
esac
export MOODLE_INSTALL_PATH=/var/www/html MOODLEDATA_PATH=/var/moodledata
I=/clouve/moodle/installer
# shellcheck source-path=SCRIPTDIR source=stamp.sh
. "$I/stamp.sh"
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP="$MOODLE_INSTALL_PATH"

say() { echo "[clouve-repair] $*"; }
# needs_restore WHAT: the refusal for a site that only a restore has, or, with no record that its install finished,
# one whose first install may have been cut before 5.0.3 (the README's steps install it again and lose nothing).
needs_restore() {
  if gate_has installed; then
    say "$1: there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
  else
    say "$1, and this site has no record that its first install finished on 5.0.3 or later. Nothing was changed. If the site never served, follow the README's steps for a first install cut before 5.0.3 (A first install that was stopped part way); otherwise it needs the restore from a backup."
  fi
}
if [[ "$(id -u)" != 0 ]]; then
  say "Run this as root in the Moodle container. Nothing was changed."
  exit 1
fi
for v in DB_HOST DB_NAME DB_USER DB_PASSWORD; do
  if [[ -z "${!v:-}" ]]; then
    say "$v isn't set, so this isn't the Moodle container's own environment: run it with kubectl exec or docker exec. Nothing was changed."
    exit 1
  fi
done
if ! active="$(mdl_rolesactive)"; then
  say "The site's database can't be read, so nothing was changed. Run this again once it answers."
  exit 1
fi

# The new config.php, written by perl from inside the site's folder.
# shellcheck disable=SC2016  # perl code, for perl
CONFIG_PERL='
use strict;
use warnings;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
sub str { my $s = shift; $s =~ s/([\\\x27])/\\$1/g; return "\x27$s\x27"; }
my $t = "<?php  // Moodle configuration file\n\n"
  . "unset(\$CFG);\nglobal \$CFG;\n\$CFG = new stdClass();\n\n"
  . "\$CFG->dbtype    = \x27mysqli\x27;\n"
  . "\$CFG->dblibrary = \x27native\x27;\n"
  . "\$CFG->dbhost    = " . str($ENV{DB_HOST}) . ";\n"
  . "\$CFG->dbname    = " . str($ENV{DB_NAME}) . ";\n"
  . "\$CFG->dbuser    = " . str($ENV{DB_USER}) . ";\n"
  . "\$CFG->dbpass    = " . str($ENV{DB_PASSWORD}) . ";\n"
  . "\$CFG->prefix    = \x27mdl_\x27;\n"
  . "\$CFG->dboptions = array (\n"
  . "  \x27dbpersist\x27 => 0,\n"
  . "  \x27dbport\x27 => 3306,\n"
  . "  \x27dbsocket\x27 => \x27\x27,\n"
  . "  \x27dbcollation\x27 => " . str($ENV{CLV_COLLATION}) . ",\n"
  . ");\n\n"
  . "\$CFG->wwwroot   = " . str($ENV{CLV_WWWROOT}) . ";\n"
  . "\$CFG->dataroot  = " . str($ENV{MOODLEDATA_PATH}) . ";\n"
  . "\$CFG->admin     = \x27admin\x27;\n\n"
  . "\$CFG->directorypermissions = 02777;\n\n"
  . "require_once(__DIR__ . \x27/lib/setup.php\x27);\n\n"
  . "// There is no php closing tag in this file,\n"
  . "// it is intentional because it prevents trailing whitespace problems!\n";
my (undef, undef, $uid, $gid) = getpwnam("www-data") or exit 3;
sysopen(my $fh, "config.php", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) or exit 2;
(print {$fh} $t) or exit 3;
chown($uid, $gid, $fh) or exit 3;
chmod(0644, $fh) or exit 3;
close($fh) or exit 3;
exit 0;
'

if [[ ! -e "$MOODLE_INSTALL_PATH/config.php" && ! -L "$MOODLE_INSTALL_PATH/config.php" ]]; then
  if [[ "$active" != 1 ]]; then
    needs_restore "config.php is gone, and so is the finished install in the site's database"
    exit 1
  fi
  collation="$(_mdl_sql "SELECT table_collation FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'mdl_config'" 2>/dev/null)"
  if [[ ! "$collation" =~ ^[A-Za-z0-9_]+$ ]]; then
    say "The collation of the site's tables can't be read, so nothing was changed. Run this again once the database answers."
    exit 1
  fi
  rc=0
  in_folder "$MOODLE_INSTALL_PATH" env CLV_COLLATION="$collation" CLV_WWWROOT="${MOODLE_URL:-http://localhost}" \
    MOODLEDATA_PATH="$MOODLEDATA_PATH" perl -e "$CONFIG_PERL" || rc=$?
  case "$rc" in
    0) say "config.php is back in $MOODLE_INSTALL_PATH, made from the deployment's settings. Restart the container: its start finds Moodle installed and serves the site." ;;
    2) say "Something was put at $MOODLE_INSTALL_PATH/config.php while this ran, so nothing was written. Look at what it is, move it aside, and run this again." ;;
    *) say "config.php couldn't be written, so the site is as it was. Nothing else was changed." ;;
  esac
  [[ "$rc" == 0 ]]
  exit
fi

case "$active" in
  1)
    say "config.php is there and the site's database marks Moodle's install as finished, so Moodle counts as installed and there is nothing to put back. Restart the container."
    exit 1
    ;;
  -)
    needs_restore "Moodle's settings table (mdl_config) is gone from the site's database"
    exit 1
    ;;
esac
if ! gate_has installed; then
  say "This site has no record that its first install finished on 5.0.3 or later, so its first install may have been cut off before 5.0.3: follow the README's steps for that (A first install that was stopped part way). Nothing was changed."
  exit 1
fi
# install.php's own statement: the row is there with another value, or it was removed.
if [[ -n "$active" ]]; then
  _mdl_sql "UPDATE mdl_config SET value = '1' WHERE name = 'rolesactive'" 2>/dev/null
else
  _mdl_sql "INSERT INTO mdl_config (name, value) VALUES ('rolesactive', '1')" 2>/dev/null
fi
if [[ "$(mdl_rolesactive 2>/dev/null)" != 1 ]]; then
  say "The mark that Moodle's install finished couldn't be set again in the site's database. Nothing else was changed."
  exit 1
fi
say "The site's database marks Moodle's install as finished again (rolesactive 1). Restart the container: its start finds Moodle installed and serves the site."
