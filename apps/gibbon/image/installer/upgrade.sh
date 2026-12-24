#!/bin/bash
set -e

# The site's folder belongs to www-data, so it can hold links where the package has files or folders. cp -prf wrote
# through them as root (a link at index.php made root overwrite the file it points to). copy_tree copies one folder
# at a time from inside it and replaces such a link instead (root-paths.sh, tests/gibbon-root-paths.test.sh).
# shellcheck source-path=SCRIPTDIR source=root-paths.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/root-paths.sh"
# shellcheck source-path=SCRIPTDIR source=www-data.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/www-data.sh"
# as_site_user: runs a command as www-data with none of the start's passwords (site-user.sh, beside this script).
# shellcheck source-path=SCRIPTDIR source=site-user.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/site-user.sh"

echo "Copying Gibbon package from $GIBBON_PACKAGE_PATH to $GIBBON_INSTALL_PATH ..."
if ! copy_tree "$GIBBON_PACKAGE_PATH" "$GIBBON_INSTALL_PATH"; then
  echo "✗ Error: can't copy the Gibbon package to $GIBBON_INSTALL_PATH" >&2
  exit 1
fi

# What chown -R and chmod -R 755 did, except that the install gate's record folder (.clouve-state, root's, mode 700)
# and everything in it stay as they are. find follows no link, and chown -h changes a link itself, never what it
# points to, as chown -R did. -execdir runs chown from inside each file's own folder and hands it the bare name, as
# chown -R works from each folder it opened: with -exec, chown got paths like ./a/b/f, and a folder on that path that
# www-data swapped for a link between find's read and chown's call sent root's chown wherever the link pointed. chmod
# runs as www-data once everything else is www-data's, so a link that www-data swaps in meanwhile can only lead chmod
# to www-data's own files, and through as_site_user, so with none of the start's passwords in its environment. chmod
# is given no link: one named on its command line is followed. Both work from inside the site's folder, and only on what
# isn't www-data's or 755 yet: -execdir starts one program for each folder (D503-1350). A folder that its owner can't
# enter (644, 600, 000) gets its chmod at once (\;), before find goes in, or find would fail there and end the start
# (FR5's M3); the site's own folder in such a mode is root's to open first.
echo "Setting ownership of all Gibbon files ..."
in_folder "$GIBBON_INSTALL_PATH" find . -path ./.clouve-state -prune -o \
  \( ! -user www-data -o ! -group www-data \) -execdir chown -h www-data:www-data -- {} +

echo "Setting permissions of all Gibbon files ..."
in_folder "$GIBBON_INSTALL_PATH" find . -maxdepth 0 ! -perm -500 -execdir chmod 755 . \;
in_folder "$GIBBON_INSTALL_PATH" as_site_user \
  find . -path ./.clouve-state -prune -o -type d ! -perm -500 -execdir chmod 755 -- {} \; \
  -o ! -type l ! -perm 755 -execdir chmod 755 -- {} +
reap_www_data "chmod 755" || exit 1
