#!/bin/bash
# ============================================================================
# make.sh: makes Moodle's ready-made database again (release 5.0.6)
# ============================================================================
# A first install of Moodle loads image/installer/moodle-ready.sql.gz instead of having Moodle's installer make every
# table and row one by one, which takes most of the install (image/installer/ready-db.sh). Run this when the image's Moodle
# changes (MOODLE_RELEASE or the archive's SHA-256 in image/Dockerfile): build the image, run this, build the image
# again, run tests/moodle-ready-db.test.sh, and commit both files. If it is forgotten, new sites are installed by
# Moodle's own installer, which is slower and just as right, and that test fails.
#
# It installs Moodle twice, side by side, each with a throwaway MySQL from the app's own database image and no network.
# The two differ in address, names, email, password, start and time zone. Each is dumped right after Moodle's own
# install.php, and mark.py takes every value of a site's own out: a marker, nothing or the time of the load comes in its
# place. Both then have to give the same bytes. So a new Moodle that makes one more value for each site stops this
# script, which names the table, row and column, instead of giving every customer the same one. It also writes nothing
# when a line isn't a table, a row or one of its few settings (no comment, DEFINER, tablespace, GTID_PURGED or DROP),
# when a table's name isn't one that the start would remove again after a failed install (mdl_...), when Moodle's
# installer makes a procedure, a function, an event or a trigger, which the file can't hold, or when a key, a password's
# hash, a date of the install or anything either site was given is left.
# It writes, in image/installer/:
#   moodle-ready.sql.gz  the database. The same image gives the same bytes.
#   moodle-ready.json    its record: the app, Moodle's release, the MySQL series, the collation of the tables, the versions
#                        hash of the code (source), how many tables and rows, the SHA-256 of the .sql.gz and when it was
#                        made. The start reads all but the last.
#
# Usage: apps/moodle/ready-db/make.sh [--image REF] [--mysql REF] [--out FOLDER]
#   --image REF   the Moodle image (default r0.clv.zone/e2eorg/moodle:latest, what ./build.sh moodle makes)
#   --mysql REF   its database image (default r0.clv.zone/e2eorg/moodle-mysql:latest)
#   --out FOLDER  another folder for the two files (default image/installer)
# Needs Docker and python3. About two minutes.
# ============================================================================
set -euo pipefail

usage() { awk 'NR > 1 && /^#/ { if ($0 !~ /^# =+$/) { sub(/^# ?/, ""); print }; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
installer="$(dirname "$here")/image/installer"
app_image=r0.clv.zone/e2eorg/moodle:latest
db_image=r0.clv.zone/e2eorg/moodle-mysql:latest
out="$installer"
if [ $# -eq 1 ] && { [ "$1" = -h ] || [ "$1" = --help ]; }; then
  usage
  exit 0
fi
while [ $# -gt 0 ]; do
  case "$1:${2:-}" in
    --image:?*) app_image="$2" ;;
    --mysql:?*) db_image="$2" ;;
    --out:?*) out="$2" ;;
    *)
      echo "make.sh takes --image REF, --mysql REF and --out FOLDER; it was given: $*. Nothing was made." >&2
      exit 2
      ;;
  esac
  shift 2
done
for image in "$app_image" "$db_image"; do
  docker image inspect "$image" > /dev/null 2>&1 || { echo "✗ Error: no image $image on this machine" >&2; exit 1; }
done
[ -d "$out" ] || { echo "✗ Error: no folder $out" >&2; exit 1; }
# READY_DB_MARK, as the start uses it. The file only defines functions and names.
# shellcheck source-path=SCRIPTDIR source=../image/installer/ready-db.sh
. "$installer/ready-db.sh"

name="${MOODLE_READY_PREFIX:-moodle-ready-db}-$$"
work="$(mktemp -d)"
cleanup() {
  docker rm -f -v "$name-a" "$name-b" "$name-a-app" "$name-b-app" > /dev/null 2>&1 || :
  rm -rf -- "$work"
}
trap cleanup EXIT

# Throwaway passwords, in the environment or on stdin only: docker run -e NAME takes the value from this shell's.
password() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }
MYSQL_ROOT_PASSWORD="$(password)"
MYSQL_PASSWORD="$(password)"
export MYSQL_ROOT_PASSWORD MYSQL_PASSWORD

# in_db SITE COMMAND...: COMMAND in that site's database container, with the user's password for the client.
in_db() { MYSQL_PWD="$MYSQL_PASSWORD" docker exec -i -e MYSQL_PWD "$name-$1" "${@:2}"; }

# install_moodle SITE HOST ZONE NAME SHORTNAME USERNAME EMAIL: a new Moodle at https://HOST in a new database, dumped to
# $work/SITE.sql, and what it was given to $work/SITE.json. HOST has an address only for site a.
install_moodle() {
  local site="$1" host="$2" zone="$3" from i more add=()
  [ "$site" != a ] || add=(--add-host "$host:127.0.0.1")
  docker run -d --name "$name-$site" --network none ${add[@]+"${add[@]}"} --tmpfs /var/lib/mysql -e TZ="$zone" -e MYSQL_DATABASE=moodle \
    -e MYSQL_USER=moodle -e MYSQL_PASSWORD -e MYSQL_ROOT_PASSWORD "$db_image" > /dev/null
  # Over TCP: the image's first start answers on its socket alone while it sets the database up.
  for ((i = 0; ; i++)); do
    [ "$(in_db "$site" mysql -h127.0.0.1 -umoodle -N -B -e 'SELECT 1' moodle 2> /dev/null)" != 1 ] || break
    if ((i >= 120)); then
      echo "✗ Error: the throwaway database didn't start" >&2
      return 1
    fi
    sleep 1
  done
  from="$(date +%s)"
  # As install.sh runs it, but for the time zone: www-data, the two passwords on its stdin.
  # shellcheck disable=SC2016  # for the container's shell, and PHP code
  printf '%s\n%s\n' "$(password)" "$MYSQL_PASSWORD" | docker run --rm -i --name "$name-$site-app" --network "container:$name-$site" \
    --entrypoint bash "$app_image" -c '
      set -e
      . /clouve/moodle/installer/site-user.sh
      cp -a "/clouve/$MOODLE_PATH/." /var/www/html/
      chown www-data:www-data /var/www/html /var/moodledata
      as_site_user php -d date.timezone="$1" -r '\''
        $in = explode("\n", (string) stream_get_contents(STDIN));
        $_SERVER["argv"] = $argv = array_merge(array_slice($argv, 1), ["--adminpass=" . $in[0], "--dbpass=" . $in[1]]);
        $_SERVER["argc"] = $argc = count($argv);
        require $argv[0];
      '\'' -- /var/www/html/admin/cli/install.php --lang=en --wwwroot="https://$2" --dataroot=/var/moodledata --dbtype=mysqli \
        --dbhost=127.0.0.1 --dbname=moodle --dbuser=moodle --dbport=3306 --prefix=mdl_ --non-interactive --agree-license \
        --fullname="$3" --shortname="$4" --summary="Moodle Learning Management System" --adminuser="$5" --adminemail="$6"
    ' _ "$zone" "$host" "${@:4}" > "$work/$site.log" 2>&1 || {
    echo "✗ Error: the throwaway install $site ended with an error:" >&2
    tail -n 15 "$work/$site.log" >&2
    return 1
  }
  python3 -Ic 'import json, sys
keys = ["host", "zone", "name", "shortname", "username", "email"]
site = dict(zip(keys, sys.argv[4:]), address="https://" + sys.argv[4], until=int(sys.argv[3]))
site["from"] = int(sys.argv[2])
json.dump(site, open(sys.argv[1], "w"))' "$work/$site.json" "$from" "$(date +%s)" "${@:2}"
  # The dump below takes tables and rows. Anything else would be missing on every site made from the file.
  more="$(in_db "$site" mysql -h127.0.0.1 -umoodle -N -B moodle -e "
    SELECT CONCAT(LOWER(routine_type), ' ', routine_name) FROM information_schema.routines WHERE routine_schema = 'moodle'
    UNION ALL SELECT CONCAT('event ', event_name) FROM information_schema.events WHERE event_schema = 'moodle'
    UNION ALL SELECT CONCAT('trigger ', trigger_name) FROM information_schema.triggers WHERE trigger_schema = 'moodle'
    ORDER BY 1")"
  if [ -n "$more" ]; then
    echo "✗ Error: the ready-made file can hold tables and rows only, and Moodle's installer also makes: ${more//$'\n'/, }" >&2
    return 1
  fi
  in_db "$site" mysqldump -h127.0.0.1 -umoodle --no-tablespaces --set-gtid-purged=OFF --compact --skip-triggers --complete-insert \
    --skip-extended-insert --order-by-primary --hex-blob --tz-utc --default-character-set=utf8mb4 moodle > "$work/$site.sql"
}

echo "Installing Moodle twice in throwaway containers ($app_image, $db_image) ..."
install_moodle a first.ready-db.invalid UTC "The First Ready School" "First Ready" first_ready_admin first@one.invalid &
a=$!
sleep 2 # the two start at different seconds
install_moodle b second.example.invalid Asia/Riyadh "Another, 'Second' Place" "Place 2nd" Second_Place_Admin other@two.invalid &
b=$!
rc=0
wait "$a" || rc=1
wait "$b" || rc=1
[ "$rc" = 0 ] || exit 1

echo "Taking every value of a site's own out ..."
series="$(in_db a mysql -h127.0.0.1 -umoodle -N -B -e 'SELECT VERSION()' moodle)"
[[ "$series" =~ ^([0-9]+\.[0-9]+)\. ]] || { echo "✗ Error: the database's version reads \"$series\"" >&2; exit 1; }
series="${BASH_REMATCH[1]}"
# in_app COMMAND...: COMMAND in the Moodle image, with nothing of a site's.
in_app() { docker run --rm -i --network none --entrypoint "$1" "$app_image" "${@:2}"; }
# shellcheck disable=SC2016  # for the shell in the image
IFS=$'\t' read -r release code < <(in_app sh -c 'printf "%s\t%s\n" "$MOODLE_RELEASE" "/clouve/$MOODLE_PATH"')
source="$(in_app sh < "$here/source.sh")"
[[ "$source" =~ ^[0-9a-f]{40}$ ]] || { echo "✗ Error: the versions hash of the image's Moodle reads \"$source\"" >&2; exit 1; }
in_app php -n -- "$code" < "$here/random-fields.php" > "$work/tasks"
counts="$(python3 -I "$here/mark.py" --mark "$READY_DB_MARK" --source "$source" --tasks "$work/tasks" \
  --site "$work/a.json" "$work/a.sql" --site "$work/b.json" "$work/b.sql" --out "$work/ready.sql")" || {
  echo "✗ Error: nothing was written" >&2
  exit 1
}
read -r tables rows collation <<< "$counts"

# gzip and the checksum come from the image, so every machine writes the same bytes; -n keeps the time out of them.
in_app gzip -n -9 -c < "$work/ready.sql" > "$work/moodle-ready.sql.gz"
sum="$(in_app sha256sum < "$work/moodle-ready.sql.gz")"
cat > "$work/moodle-ready.json" <<JSON
{
  "app": "moodle",
  "version": "$release",
  "mysql": "$series",
  "collation": "$collation",
  "source": "$source",
  "tables": "$tables",
  "rows": "$rows",
  "sha256": "${sum%% *}",
  "made": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
JSON
chmod 644 "$work/moodle-ready.sql.gz" "$work/moodle-ready.json"
cp "$work/moodle-ready.sql.gz" "$work/moodle-ready.json" "$out/"
echo "✓ Made moodle-ready.sql.gz ($(($(wc -c < "$out/moodle-ready.sql.gz") / 1024)) KB, $tables tables, $rows rows) and moodle-ready.json in $out, from Moodle $release and MySQL $series"
