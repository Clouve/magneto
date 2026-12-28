#!/bin/bash
# ============================================================================
# make.sh: makes Gibbon's ready-made database again (release 5.0.6)
# ============================================================================
# A first install of Gibbon loads image/installer/gibbon-ready.sql.gz instead of running gibbon.sql, whose 414 ALTER
# TABLE statements take most of the install (image/installer/ready-db.sh). Run this when gibbon.sql changes, which is
# when GIBBON_VERSION in image/Dockerfile does: build the image, run this, build the image again, run
# tests/gibbon-ready-db.test.sh, and commit both files. If it is forgotten, new sites are installed by Gibbon's own
# installer, which is slower and just as right, and that test fails.
#
# It starts a throwaway MySQL from the app's own database image, with no network. There the image's Gibbon runs its
# gibbon.sql with the functions its installer uses (Gibbon\Install\Installer), as www-data. Then mysqldump writes the
# tables, and after them each table's rows in one statement of its own. Nothing else is in that database: no person, no setting of a
# site's, no password. The script stops without writing when what it made has any line but a table's definition, a
# table's rows and the few settings it writes itself, so no comment, DEFINER, tablespace, GTID_PURGED or DROP, and no
# table with a name that the start wouldn't remove again after a failed install (it removes gibbon...). It also stops when
# gibbon.sql made a procedure, a function, an event or a trigger: mysqldump leaves them out here, so sites made from the file
# would lack them.
# It writes, in image/installer/:
#   gibbon-ready.sql.gz  the database. The same image gives the same bytes.
#   gibbon-ready.json    its record: the app, its version, the MySQL series, the SHA-256 of gibbon.sql (source, which
#                        source.sh prints) and of the .sql.gz (sha256), how many tables and rows it has, and when it was made. The start reads all
#                        but the last.
#
# Usage: apps/gibbon/ready-db/make.sh [--image REF] [--mysql REF] [--out FOLDER]
#   --image REF   the Gibbon image (default r0.clv.zone/e2eorg/gibbon:latest, what ./build.sh gibbon makes)
#   --mysql REF   its database image (default r0.clv.zone/e2eorg/gibbon-mysql:latest)
#   --out FOLDER  another folder for the two files (default image/installer)
# Needs Docker. About a minute.
# ============================================================================
set -euo pipefail

usage() { awk 'NR > 1 && /^#/ { if ($0 !~ /^# =+$/) { sub(/^# ?/, ""); print }; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
app_image=r0.clv.zone/e2eorg/gibbon:latest
db_image=r0.clv.zone/e2eorg/gibbon-mysql:latest
out="$(dirname "$here")/image/installer"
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

name="gibbon-ready-db-$$"
work="$(mktemp -d)"
cleanup() {
  docker rm -f -v "$name" > /dev/null 2>&1 || :
  rm -rf -- "$work"
}
trap cleanup EXIT

# Throwaway passwords, in the environment only: docker run -e NAME takes the value from this shell's.
MYSQL_ROOT_PASSWORD="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
MYSQL_PASSWORD="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
export MYSQL_ROOT_PASSWORD MYSQL_PASSWORD
echo "Starting a throwaway database ($db_image) ..."
docker run -d --name "$name" --network none --tmpfs /var/lib/mysql -e MYSQL_DATABASE=gibbon -e MYSQL_USER=gibbon -e MYSQL_PASSWORD \
  -e MYSQL_ROOT_PASSWORD "$db_image" > /dev/null
# in_db COMMAND...: COMMAND in the database's container, with the user's password for the client.
in_db() { MYSQL_PWD="$MYSQL_PASSWORD" docker exec -i -e MYSQL_PWD "$name" "$@"; }
# Over TCP: the image's first start answers on its socket alone while it sets the database up.
for ((i = 0; ; i++)); do
  [ "$(in_db mysql -h127.0.0.1 -ugibbon -N -B -e 'SELECT 1' gibbon 2> /dev/null)" != 1 ] || break
  if ((i >= 120)); then
    echo "✗ Error: the throwaway database didn't start" >&2
    exit 1
  fi
  sleep 1
done
series="$(in_db mysql -h127.0.0.1 -ugibbon -N -B -e 'SELECT VERSION()' gibbon)"
[[ "$series" =~ ^([0-9]+\.[0-9]+)\. ]] || { echo "✗ Error: the database's version reads \"$series\"" >&2; exit 1; }
series="${BASH_REMATCH[1]}"

echo "Running the image's gibbon.sql on it ..."
# As Installer::install() runs it, on a connection of Gibbon's own. The password comes on stdin.
# shellcheck disable=SC2016  # PHP code
docker run --rm -i --network "container:$name" --user www-data --entrypoint php "$app_image" -r '
  use Gibbon\Install\{Context, Installer};
  $package = "/clouve/" . getenv("GIBBON_PATH");
  require "$package/vendor/autoload.php";
  $installer = (new ReflectionClass(Installer::class))->newInstanceWithoutConstructor();
  $connection = (new Gibbon\Database\MySqlConnector())->connect(["databaseServer" => "127.0.0.1", "databaseName" => "gibbon",
    "databaseUsername" => "gibbon", "databasePassword" => rtrim(fgets(STDIN), "\n")], true);
  $sql = $installer->getInstallSql(Context::fromEnvironment()->setInstallPath($package));
  $sql = Installer::removeSqlRemarks($sql);
  $installer->runQueries($connection->getConnection(), Installer::splitSql($sql));
' <<< "$MYSQL_PASSWORD"

more="$(in_db mysql -h127.0.0.1 -ugibbon -N -B gibbon << 'SQL'
SELECT CONCAT('  ', LOWER(routine_type), ' ', routine_name) FROM information_schema.routines WHERE routine_schema = DATABASE();
SELECT CONCAT('  event ', event_name) FROM information_schema.events WHERE event_schema = DATABASE();
SELECT CONCAT('  trigger ', trigger_name) FROM information_schema.triggers WHERE trigger_schema = DATABASE();
SQL
)"
[ -z "$more" ] || { printf "✗ Error: gibbon.sql makes these too, and the file can't hold them, so nothing was written:\n%s\n" "$more" >&2; exit 1; }

echo "Writing it out ..."
dump() {
  in_db mysqldump -h127.0.0.1 -ugibbon --no-tablespaces --set-gtid-purged=OFF --compact --skip-triggers \
    --default-character-set=utf8mb4 "$@" gibbon
}
{
  # What mysqldump's own first lines set, for this connection alone, without its comments. SET NAMES comes first: the
  # start runs with LANG=C, where the client would talk latin1. A client that vanishes with its node is dropped after a
  # minute, and no statement is in a transaction with another, so it leaves no lock. The time zone is gibbon.sql's.
  echo "SET NAMES utf8mb4;"
  echo "SET SESSION wait_timeout = 60;"
  echo "SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO';"
  echo "SET SESSION time_zone = '+00:00';"
  echo "SET SESSION foreign_key_checks = 0;"
  echo "SET SESSION unique_checks = 0;"
  dump --no-data | sed '/^\/\*![0-9]* SET /d'
  dump --no-create-info --order-by-primary --complete-insert --hex-blob --tz-utc
} > "$work/ready.sql"

# in_app COMMAND...: COMMAND in the Gibbon image, with nothing of a site's.
in_app() { docker run --rm -i --network none --entrypoint "$1" "$app_image" "${@:2}"; }
# shellcheck disable=SC2016  # for the sh in the image
read -r version tables < <(in_app sh -c 'echo "$GIBBON_VERSION $(grep -c "^CREATE TABLE" "/clouve/$GIBBON_PATH/gibbon.sql")"' < /dev/null)
source="$(in_app sh < "$here/source.sh")"
# Only these lines: the settings above, a table's definition and its rows.
# shellcheck disable=SC2016  # the backticks are SQL's
bad="$(LC_ALL=C grep -nvE '^(SET (NAMES|SESSION) [^;]*;|CREATE TABLE `gibbon[A-Za-z0-9_]*` \(|  [`A-Z].*|\) ENGINE=InnoDB( AUTO_INCREMENT=[0-9]+)? DEFAULT CHARSET=utf8mb3( COMMENT=.*)?;|INSERT INTO `gibbon[A-Za-z0-9_]*` .*;)$' \
  "$work/ready.sql" | cut -c1-120 || :)"
[ -z "$bad" ] || { printf '✗ Error: what was made has lines that the file must not have, so nothing was written:\n%s\n' "$bad" >&2; exit 1; }
# shellcheck disable=SC2016  # the backticks are SQL's
names="$(sed -n 's/^CREATE TABLE `\([^`]*\)` ($/\1/p' "$work/ready.sql")"
if [ "$(grep -c . <<< "$names")" != "$tables" ]; then
  echo "✗ Error: gibbon.sql makes $tables tables and what was made has $(grep -c . <<< "$names"), so nothing was written" >&2
  exit 1
fi

# shellcheck disable=SC2016  # the backticks are SQL's
rows="$(in_db mysql -h127.0.0.1 -ugibbon -N -B gibbon <<< "SELECT SUM(n) FROM ($(sed 's/.*/SELECT COUNT(*) AS n FROM `&`/; $!s/$/ UNION ALL/' <<< "$names")) AS c;")"
[[ "$rows" =~ ^[1-9][0-9]*$ ]] || { echo "✗ Error: the rows can't be counted, so nothing was written" >&2; exit 1; }

# gzip and the checksum come from the image, so every machine writes the same bytes; -n keeps the time out of them.
in_app gzip -n -9 -c < "$work/ready.sql" > "$work/gibbon-ready.sql.gz"
sum="$(in_app sha256sum < "$work/gibbon-ready.sql.gz")"
cat > "$work/gibbon-ready.json" <<JSON
{
  "app": "gibbon",
  "version": "$version",
  "mysql": "$series",
  "source": "$source",
  "sha256": "${sum%% *}",
  "tables": "$tables",
  "rows": "$rows",
  "made": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
JSON
chmod 644 "$work/gibbon-ready.sql.gz" "$work/gibbon-ready.json"
cp "$work/gibbon-ready.sql.gz" "$work/gibbon-ready.json" "$out/"
echo "✓ Made gibbon-ready.sql.gz ($(($(wc -c < "$out/gibbon-ready.sql.gz") / 1024)) KB, $tables tables, $rows rows) and gibbon-ready.json for Gibbon $version in $out"
