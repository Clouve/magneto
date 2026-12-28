#!/bin/bash
# ============================================================================
# ready-db-record.test.sh: an app's ready-made database fits the app's current source (lib/ready-db-record.sh; release
# 5.0.6), and build.sh refuses a UAT or prod push when it doesn't
# ============================================================================
# When the first check fails for an app, its version, its MySQL or the file changed and nobody made the database again:
# run apps/<app>/ready-db/make.sh. New sites would be right, but slow to install.
#
#   1. Every app in apps/ that has one fits.
#   2. A made-up app, with one thing changed each time: what the check says about it.
#   3. The same with an image, on a stand-in for Docker: the image is asked with no network and no volume.
#   4. build.sh's ready_db_gate: refused to UAT and prod, a warning elsewhere.
#
# Usage: bash tests/ready-db-record.test.sh
# Needs python3. No Docker. A few seconds.
# ============================================================================

set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)" || exit 2
trap 'rm -rf -- "$WORK"' EXIT
FAILED=0
assert_eq() {
  if [[ "$3" == "$2" ]]; then printf '  \033[0;32mPASS\033[0m %s\n' "$1"; return; fi
  printf '  \033[0;31mFAIL\033[0m %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"
  FAILED=1
}
# shellcheck source=../lib/ready-db-record.sh
. "$REPO/lib/ready-db-record.sh"

echo "1. The apps in this checkout"
assert_eq "every ready-made database fits its app's version, MySQL series and file" "0 " "$(out="$(ready_db_record_check_all "$REPO")"; echo "$? $out")"

echo "2. A made-up app"
A="$WORK/apps/my-app"
made_up() {
  rm -rf -- "$WORK/apps"
  mkdir -p "$A/image/installer" "$A/image/mysql" "$A/ready-db"
  printf 'FROM php:8.3-apache\n# ENV MY_APP_VERSION=9\nENV MY_APP_VERSION=1.2.03\n' > "$A/image/Dockerfile"
  printf 'FROM debian:trixie-slim AS tini\nFROM --platform=$BUILDPLATFORM golang:1.26 AS gosu\nFROM mysql:8.0\n' > "$A/image/mysql/Dockerfile"
  echo "rows" > "$A/image/installer/my-app-ready.sql.gz"
  : > "$A/image/installer/ready-db.sh"
  echo "echo sum-1" > "$A/ready-db/source.sh"
  record 1.2.03 8.0
}
# record VERSION SERIES [APP [SOURCE [TABLES [ROWS]]]]
record() {
  printf '{\n  "app": "%s",\n  "version": "%s",\n  "mysql": "%s",\n  "source": "%s",\n  "sha256": "%s",\n  "tables": "%s",\n  "rows": "%s"\n}\n' "${3:-my-app}" "$1" "$2" "${4-sum-1}" \
    "$(python3 -Ic 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$A/image/installer/my-app-ready.sql.gz")" "${5-20}" "${6-300}" \
    > "$A/image/installer/my-app-ready.json"
}
says() { local out rc=0; out="$(ready_db_record_check "$A" "$@")" || rc=$?; echo "$rc $out"; }
no() { echo "1 my-app: its ready-made database doesn't fit its source: $1. Run apps/my-app/ready-db/make.sh"; }
made_up; assert_eq "all fits" "0 " "$(says)"
made_up; record 1.2.02 8.0; assert_eq "another version" "$(no "it was made for version 1.2.02, and image/Dockerfile has 1.2.03")" "$(says)"
made_up; echo 'ENV MY_APP_RELEASE=5.3' >> "$A/image/Dockerfile"; record 5.3 8.0; assert_eq "a Dockerfile with a release and a version: the release counts" "0 " "$(says)"
made_up; record 1.2.03 8.4; assert_eq "another MySQL series" "$(no "it was made for MySQL 8.4, and image/mysql/Dockerfile has 8.0")" "$(says)"
made_up; echo "more" >> "$A/image/installer/my-app-ready.sql.gz"; assert_eq "a file that changed" "$(no "image/installer/my-app-ready.sql.gz isn't the file its record names")" "$(says)"
made_up; rm "$A/image/installer/my-app-ready.sql.gz"; assert_eq "no file" "$(no "image/installer/my-app-ready.sql.gz is missing")" "$(says)"
made_up; rm "$A/image/installer/my-app-ready.json"; assert_eq "no record" "$(no "image/installer/my-app-ready.json is missing or can't be read")" "$(says)"
made_up; echo '{' > "$A/image/installer/my-app-ready.json"; assert_eq "a record that isn't JSON" "$(no "image/installer/my-app-ready.json is missing or can't be read")" "$(says)"
made_up; record 1.2.03 8.0 other; assert_eq "another app's record" "$(no "it was made for the app other, and the folder's name has my-app")" "$(says)"
made_up; record 1.2.03 8.0 my-app ""; assert_eq "a record with no source" "$(no "its record doesn't say what it was made from")" "$(says)"
# The start reads the record one key a line, as make.sh writes it, and takes the slow way when it finds none.
R="$A/image/installer/my-app-ready.json"
UNLIKE="image/installer/my-app-ready.json isn't written as make.sh writes it, and a start reads it line by line"
made_up; sed -i.old 's/^  "/    "/' "$R"; assert_eq "a record with other spaces" "$(no "$UNLIKE")" "$(says)"
made_up; tr -d '\n' < "$R" > "$R.new"; mv "$R.new" "$R"; assert_eq "... on one line" "$(no "$UNLIKE")" "$(says)"
made_up; awk '{ printf "%s\r\n", $0 }' "$R" > "$R.new"; mv "$R.new" "$R"; assert_eq "... with Windows line ends" "$(no "$UNLIKE")" "$(says)"
made_up; sed -i.old 's/"tables": "20"/"tables": 20/' "$R"; assert_eq "... with a number that has no quotes" "$(no "$UNLIKE")" "$(says)"
made_up; record 1.2.03 8.0 my-app sum-1 20 "?"; assert_eq "a record whose rows aren't a whole number" "$(no "its record has no whole number of rows")" "$(says)"
made_up; record 1.2.03 8.0 my-app sum-1 0; assert_eq "... whose tables are none" "$(no "its record has no whole number of tables")" "$(says)"
made_up; grep -v '"rows"' "$R" | sed 's/"20",/"20"/' > "$R.new"; mv "$R.new" "$R"; assert_eq "... with no rows at all" "$(no "its record has no whole number of rows")" "$(says)"
made_up; echo 'FROM php:8.3-apache' > "$A/image/Dockerfile"; assert_eq "no version in the Dockerfile" "$(no "version can't be read from image/Dockerfile")" "$(says)"
made_up; echo 'FROM mariadb:11.8' > "$A/image/mysql/Dockerfile"; assert_eq "no MySQL in the database's Dockerfile" "$(no "MySQL can't be read from image/mysql/Dockerfile")" "$(says)"
made_up; record 1.2.02 8.4; assert_eq "two things: a line for each" 2 "$(ready_db_record_check "$A" | grep -c '^my-app: .*Run apps/my-app/ready-db/make.sh$')"
made_up; assert_eq "all the apps: one that fits" "0 " "$(out="$(ready_db_record_check_all "$WORK")"; echo "$? $out")"
record 1.2.02 8.0; assert_eq "... one that doesn't" "$(no "it was made for version 1.2.02, and image/Dockerfile has 1.2.03")" "$(out="$(ready_db_record_check_all "$WORK")"; echo "$? $out")"
rm "$A"/image/installer/*; assert_eq "an app without one: nothing to say" "0 " "$(says)"
assert_eq "... and none in the whole checkout is a failure" "1 no app in $WORK/apps has a ready-made database" "$(out="$(ready_db_record_check_all "$WORK")"; echo "$? $out")"
made_up; mkdir "$WORK/nopy"; printf '#!/bin/sh\nexit 3\n' > "$WORK/nopy/python3"; chmod 755 "$WORK/nopy/python3"
assert_eq "python3 fails" "$(no "python3 failed, so nothing could be compared")" "$(PATH="$WORK/nopy:$PATH"; says)"

echo "3. With an image"
mkdir "$WORK/bin"
# The stand-in runs what it is given on stdin, as the image's sh would. ID_GONE: no such image. SAYS: what the app's command prints.
cat > "$WORK/bin/docker" <<'STUB'
#!/bin/bash
echo "$*" >> "$CALLS"
case "$1" in
  image) [ -z "${ID_GONE:-}" ] ;;
  run) [ -z "${RUN_FAILS:-}" ] && if [ -n "${SAYS:-}" ]; then echo "$SAYS"; else sh; fi ;;
esac
STUB
chmod 755 "$WORK/bin/docker"
export CALLS="$WORK/calls"
PATH="$WORK/bin:$PATH"
made_up; : > "$CALLS"; assert_eq "the image's sum is the record's" "0 " "$(says my-image)"
assert_eq "... it was asked with no network and no volume" "run --rm -i --network none --entrypoint sh my-image" "$(cat "$CALLS")"
assert_eq "the image has another sum" "$(no "what it was made from has changed since: the image's sum is sum-2")" "$(SAYS=sum-2 says my-image)"
assert_eq "the app's command fails in it" "$(no "the image my-image doesn't say what the file has to be made from (apps/my-app/ready-db/source.sh failed in it)")" "$(RUN_FAILS=1 says my-image)"
rm "$A/ready-db/source.sh"; assert_eq "the app has no such command" "$(no "apps/my-app/ready-db/source.sh is missing, so the image can't be asked what the file has to be made from")" "$(says my-image)"
mkdir "$WORK/passes"
printf 'source=abc\nsettle=90\nimage=r0.clv.zone/e2eorg/my-app-mysql:latest sha256:11\nimage=r0.clv.zone/e2eorg/my-app:latest sha256:22\nimage=x/my-app-agent sha256:33\n' > "$WORK/passes/my-app"
assert_eq "the app's own image in a new-disk pass" "sha256:22" "$(ready_db_record_image my-app "$WORK/passes/my-app")"
printf 'image=my-app unknown\n' > "$WORK/passes/none"; assert_eq "... none when the pass doesn't know it" "" "$(ready_db_record_image my-app "$WORK/passes/none")"

echo "4. build.sh's ready_db_gate"
eval "$(sed -n '/^ready_db_gate() {/,/^}/p' "$REPO/build.sh")"
nd_pass_dir() { echo "$WORK/passes"; }
# gate [NAME=VALUE]...: what the gate prints and ends with, for a push to UAT or prod unless a setting says otherwise
# shellcheck disable=SC2034  # ready_db_gate reads them
gate() {
  local out rc
  : > "$CALLS"
  # As in build.sh: with set -e, and without the check's functions, which this test has read already. No || here: bash
  # would ignore the set -e.
  out="$(set -e; unset -f ready_db_record_check ready_db_record_check_all ready_db_record_image; SCRIPT_DIR="$REPO" PUSH_IMAGES=true NEW_DISK_GATE=1 SKIP_NEW_DISK_CHECK=false CHECK_TAGS_ONLY=false; for v in "$@"; do export "${v?}"; done; ready_db_gate "$A" 2>&1)"
  rc=$?
  echo "$rc $out"
}
OVERRIDE="  (or push anyway with --skip-new-disk-check)"
WRONG="$(no "it was made for version 1.2.02, and image/Dockerfile has 1.2.03")"; WRONG="${WRONG#1 }"
made_up; assert_eq "all fits: the push goes on" "0 " "$(gate)"
assert_eq "... after it asked the image of the new-disk pass" "image inspect sha256:22|run --rm -i --network none --entrypoint sh sha256:22|" "$(tr '\n' '|' < "$CALLS")"
assert_eq "a plugin or a table changed, which only the image can say: refused" "1 ✗ $(no "what it was made from has changed since: the image's sum is sum-2" | cut -c3-)
$OVERRIDE" "$(gate SAYS=sum-2)"
assert_eq "the pass's image is gone: refused" "1 ✗ my-app: the image that its new-disk pass ran on isn't on this machine, so its ready-made database can't be compared with it. Run bash tests/new-disk-start.test.sh my-app
$OVERRIDE" "$(gate ID_GONE=1)"
record 1.2.02 8.0
assert_eq "another version: refused" "1 ✗ $WRONG
$OVERRIDE" "$(gate)"
assert_eq "... before any call to Docker" "" "$(cat "$CALLS")"
assert_eq "... to any other registry: a warning, and the push goes on" "0 ⚠ $WRONG" "$(gate NEW_DISK_GATE=)"
assert_eq "... with --skip-new-disk-check: the same warning" "0 ⚠ $WRONG" "$(gate SKIP_NEW_DISK_CHECK=true)"
assert_eq "... a build that pushes nothing: no word" "0 " "$(gate PUSH_IMAGES=false)"
assert_eq "... the check of the tags alone: no word" "0 " "$(gate CHECK_TAGS_ONLY=true)"
assert_eq "lib/ready-db-record.sh is missing: refused" "1 ✗ $WORK/lib/ready-db-record.sh is missing, so the ready-made databases can't be checked
$OVERRIDE" "$(gate "SCRIPT_DIR=$WORK")"
# A check that fails and says nothing: broken LIB... writes another lib/ready-db-record.sh.
broken() { mkdir -p "$WORK/broken/lib"; printf '%s\n' "$@" > "$WORK/broken/lib/ready-db-record.sh"; }
UNKNOWN="my-app: its ready-made database couldn't be checked"
broken 'ready_db_record_check() { return 1; }'
assert_eq "the check fails without a line: refused" "1 ✗ $UNKNOWN
$OVERRIDE" "$(gate "SCRIPT_DIR=$WORK/broken")"
assert_eq "... to any other registry: a warning, and the push goes on" "0 ⚠ $UNKNOWN" "$(gate "SCRIPT_DIR=$WORK/broken" NEW_DISK_GATE=)"
broken 'ready_db_record_check() { [ "$#" = 1 ]; }' 'ready_db_record_image() { echo sha256:22; }'
assert_eq "... only when it asks the image: refused" "1 ✗ $UNKNOWN
$OVERRIDE" "$(gate "SCRIPT_DIR=$WORK/broken")"
broken 'ready_db_record_check() {'
assert_eq "the check can't be read as shell: refused" "1 ✗ $UNKNOWN
$OVERRIDE" "$(out="$(gate "SCRIPT_DIR=$WORK/broken")"; echo "${out%% *} $(tail -n 2 <<< "$out")")"
assert_eq "... to any other registry: a warning, and the push goes on" "0 ⚠ $UNKNOWN" "$(out="$(gate "SCRIPT_DIR=$WORK/broken" NEW_DISK_GATE=)"; echo "${out%% *} $(tail -n 1 <<< "$out")")"
assert_eq "build.sh runs it right after the new-disk gate, for one app and for --all" 2 \
  "$(grep -A1 -E '^ *new_disk_gate ("\$TARGET_DIR"|\$\{GATE_DIRS)' "$REPO/build.sh" | grep -cE '^ *ready_db_gate ("\$TARGET_DIR"|\$\{GATE_DIRS)')"
assert_eq "they use nothing that bash 3.2 lacks" "" \
  "$( (cat "$REPO/lib/ready-db-record.sh"; sed -n '/^ready_db_gate()/,/^}/p' "$REPO/build.sh") |
    grep -nE 'mapfile|readarray|declare -A|local -A|local -n|declare -n|\$\{[A-Za-z_][A-Za-z0-9_]*(,,|\^\^)|\[\[ -v|\|&|&>>')"

echo
if [ "$FAILED" = 0 ]; then echo "The ready-made databases' checks passed."; else echo "The ready-made databases' checks FAILED."; fi
exit "$FAILED"
