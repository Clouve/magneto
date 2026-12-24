#!/bin/bash
# ============================================================================
# repair.sh: support puts back the piece whose loss stopped Gibbon (design-kit d6 m4, WORDS 25/26)
# ============================================================================
# When the install gate's STOPPED line ends with "Clouve support puts the missing piece back from the image, which
# keeps everything on the site", support runs this as root in the waiting Gibbon container (kubectl exec or docker
# exec, where the deployment's settings are in the environment), then restarts the container. It puts back the one
# piece the line names, config.php, and only while the site's database still holds its people (gibbonPerson has a
# row): a new config.php with what Gibbon's installer writes there, from the deployment's settings (DB_HOST, DB_NAME,
# DB_USER, DB_PASSWORD), a new $guid (the key of everyone's session, so everyone signs in again, and nothing else
# changes), $caching 10 and no one allowed to impersonate; www-data's, mode 644. Something that isn't a regular file
# with text at config.php (a link, a folder, an empty file) is first moved aside, renamed in its folder and never
# followed, to config.php.aside-<time>-<pid>.
# Anything else changes nothing and says why in one line: no people in the database needs the restore from a backup,
# unless the gate has no record that the install finished and the site never served: its first install was cut
# before 5.0.3, and INSTALL-GATE.md's steps for that install it again. Status 0 when it put config.php back, 1 when
# not, 2 when it is given an argument other than -h or --help alone (nothing is done then; D503-1300).
# It runs no PHP and nothing of the site's. config.php is made from inside /var/www/html (in_folder: cd -P and a
# /bin/pwd -P check) with perl's O_CREAT|O_EXCL|O_NOFOLLOW, so anything www-data puts at the name in the meantime makes
# it fail; the password reaches the file through perl's environment, never a command line, and nothing of the file is
# printed. (tests/gibbon-cut-install.test.sh, finished)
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
export GIBBON_INSTALL_PATH=/var/www/html
I=/clouve/gibbon/installer
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. "$I/root-paths.sh"
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. "$I/install-gate.sh"
# shellcheck source-path=SCRIPTDIR source=install-record.sh
. "$I/install-record.sh"
GATE_TOP="$GIBBON_INSTALL_PATH"

say() { echo "[clouve-repair] $*"; }
# needs_restore WHAT: the refusal for a site that only a restore has, or, with no record that its install finished,
# one whose first install may have been cut before 5.0.3 (INSTALL-GATE.md's steps install it again and lose nothing).
needs_restore() {
  if gate_has installed; then
    say "$1: there is nothing to put back. Nothing was changed. The site needs the restore from a backup."
  else
    say "$1, and this site has no record that its first install finished on 5.0.3 or later. Nothing was changed. If the site never served, follow INSTALL-GATE.md's steps for a first install cut before 5.0.3 (A first install that was stopped part way); otherwise it needs the restore from a backup."
  fi
}
if [[ "$(id -u)" != 0 ]]; then
  say "Run this as root in the Gibbon container. Nothing was changed."
  exit 1
fi
for v in DB_HOST DB_NAME DB_USER DB_PASSWORD; do
  if [[ -z "${!v:-}" ]]; then
    say "$v isn't set, so this isn't the Gibbon container's own environment: run it with kubectl exec or docker exec. Nothing was changed."
    exit 1
  fi
done
if ! people="$(gibbon_people)"; then
  say "The site's database can't be read, so nothing was changed. Run this again once it answers."
  exit 1
fi
if in_folder "$GIBBON_INSTALL_PATH" _config_here 2>/dev/null; then
  if [[ "$people" != 0 ]]; then
    say "config.php is there and the site's database holds its people, so Gibbon counts as installed and there is nothing to put back. Restart the container."
  else
    needs_restore "The people in the site's database are gone"
  fi
  exit 1
fi
if [[ "$people" == 0 ]]; then
  needs_restore "config.php is gone, and so are the people in the site's database"
  exit 1
fi

# _aside_here: in the site's folder, moves whatever is at config.php (not a regular file with text) aside, by rename.
_aside_here() {
  [[ -e config.php || -L config.php ]] || return 0
  aside="config.php.aside-$(date -u +%Y%m%dT%H%M%SZ)-$$"
  mv -T -- config.php "$aside" || return 1
  echo "$aside"
}
if ! aside="$(in_folder "$GIBBON_INSTALL_PATH" _aside_here)"; then
  say "What is at $GIBBON_INSTALL_PATH/config.php couldn't be moved aside, so nothing was written."
  exit 1
fi
[[ -z "$aside" ]] || say "What was at config.php (not a file with settings) is now $GIBBON_INSTALL_PATH/$aside; nothing in it was read."

# shellcheck disable=SC2016  # perl code, for perl
CONFIG_PERL='
use strict;
use warnings;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW O_RDONLY);
sub str { my $s = shift; $s =~ s/([\\\x27])/\\$1/g; return "\x27$s\x27"; }
# A guid as the installer of Gibbon makes one (Installer::randomGuid): 36 characters, dashes at 9, 14, 19 and 24.
my @chars = split(//, "abcdefghijkmnopqrstuvwxyz023456789");
sysopen(my $rnd, "/dev/urandom", O_RDONLY) or exit 3;
my $guid = "";
for my $i (0 .. 35) {
    if ($i == 9 || $i == 14 || $i == 19 || $i == 24) { $guid .= "-"; next; }
    sysread($rnd, my $b, 1) == 1 or exit 3;
    $guid .= $chars[ord($b) % scalar(@chars)];
}
close($rnd);
my $t = "<?php\n"
  . "/**\n * Gibbon\x27s settings, written again by Clouve support\x27s repair (repair.sh) from the deployment\x27s settings.\n */\n"
  . "\$databaseServer = " . str($ENV{DB_HOST}) . ";\n"
  . "\$databaseUsername = " . str($ENV{DB_USER}) . ";\n"
  . "\$databasePassword = " . str($ENV{DB_PASSWORD}) . ";\n"
  . "\$databaseName = " . str($ENV{DB_NAME}) . ";\n\n"
  . "\$guid = " . str($guid) . ";\n\n"
  . "\$caching = 10;\n\n"
  . "\$allowImpersonateUser = [];\n";
my (undef, undef, $uid, $gid) = getpwnam("www-data") or exit 3;
sysopen(my $fh, "config.php", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) or exit 2;
(print {$fh} $t) or exit 3;
chown($uid, $gid, $fh) or exit 3;
chmod(0644, $fh) or exit 3;
close($fh) or exit 3;
exit 0;
'
rc=0
in_folder "$GIBBON_INSTALL_PATH" perl -e "$CONFIG_PERL" || rc=$?
case "$rc" in
  0) say "config.php is back in $GIBBON_INSTALL_PATH, made from the deployment's settings, with a new guid (everyone signs in again). Restart the container: its start finds Gibbon installed and serves the site." ;;
  2) say "Something was put at $GIBBON_INSTALL_PATH/config.php while this ran, so nothing was written. Run this again." ;;
  *) say "config.php couldn't be written, so the site is as it was. Nothing else was changed." ;;
esac
[[ "$rc" == 0 ]]
