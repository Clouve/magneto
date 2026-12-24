#!/bin/bash

# ============================================================================
# build.sh refuses an image folder with files that only their owner can read
# ============================================================================
# COPY keeps the build folder's modes. A copy of this repo made under umask 077
# has files of mode 600, and an image built from it has files that the app's
# own user can't read: such a Gibbon image ran no scheduled task, and nothing
# said why (release 5.0.4, D504-88). So before any docker call build.sh stops
# at a target whose image/ holds a file or folder that others can't read, names
# up to three of them, and prints the one command that puts it right. It
# changes no mode itself. With --all, one such target stops them all.
#
# Runs a copy of build.sh against two fake apps in a temporary directory, with
# `docker` stubbed on PATH. Nothing is built or pushed, and no Docker daemon is
# needed.
#
# Usage: bash tests/build-closed-files.test.sh [path/to/build.sh]
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_SH="${1:-$SCRIPT_DIR/../build.sh}"
umask 022

FAILED=0
pass() { printf '  PASS %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }
assert_contains() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else
  fail "$1"; printf '       wanted: %q\n' "$3"; fi; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
M="$WORK/magneto"
IMG="$M/apps/alpha/image"
mkdir -p "$IMG/db" "$IMG/installer" "$M/apps/beta/image" "$WORK/bin"
cp "$BUILD_SH" "$M/build.sh"
chmod 755 "$M/build.sh"
for f in "$IMG/Dockerfile" "$IMG/db/Dockerfile" "$M/apps/beta/image/Dockerfile"; do printf 'FROM scratch\n' > "$f"; done
printf 'APP_IMAGE="alpha"\nDB_IMAGE="alpha-db"\nDB_NAME="DB"\n' > "$IMG/build.config"
printf 'APP_IMAGE="beta"\n' > "$M/apps/beta/image/build.config"
for f in "$IMG/db/my.cnf" "$IMG/installer/tasks.php" "$IMG/installer/zone.php" "$IMG/installer/start.sh" "$M/apps/alpha/notes"; do echo x > "$f"; done
cat > "$WORK/bin/docker" <<'IN'
#!/bin/bash
echo "docker $*" >> "$CALLS"
[ "$1 $2" != "context show" ] || echo default
IN
chmod 755 "$WORK/bin/docker"
export CALLS="$WORK/calls"

open() { chmod 755 "$IMG" "$IMG/db" "$IMG/installer" "$IMG/installer/start.sh"; chmod 644 "$IMG"/{Dockerfile,build.config,db/*,installer/*.php} "$M/apps/alpha/notes"; }
modes() { (cd "$M/apps" && find . | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(ls -ld "$f" | cut -c1-10)" "$f"; done); }
# build ARG...: build.sh in the sandbox; sets RC, OUT and MADE (how many docker calls it made).
build() {
  : > "$CALLS"
  OUT="$(cd "$M" && env -u REGISTRY -u NEW_DISK_GATE -u PUSH_NEEDS_DATED_TAG PATH="$WORK/bin:$PATH" ./build.sh "$@" 2>&1)"; RC=$?
  MADE="$(grep -c . "$CALLS")"
}
# refused LABEL NAMED FILE...: the last build stopped before any docker call and named these, NAMED of them in all.
refused() {
  local label="$1" named="$2" f; shift 2
  assert_eq "$label: refused, with no docker call" "1 0" "$RC $MADE"
  for f in "$@"; do assert_contains "... it names $f" "$OUT" "$IMG/$f"; done
  assert_eq "... $named named" "$named" "$(grep -c "^    $IMG" <<< "$OUT")"
}

echo "An open folder"
open; build alpha
assert_eq "builds" 0 "$RC"
assert_eq "... the app and its database" 2 "$(grep -c 'buildx build' "$CALLS")"
chmod 600 "$M/apps/alpha/notes"; build alpha
assert_eq "a closed file beside image/ is no matter: no image gets it" 0 "$RC"

echo "A file or folder that others can't read"
open; chmod 600 "$IMG/installer/tasks.php"; build alpha; refused "a file" 1 installer/tasks.php
open; chmod 640 "$IMG/installer/tasks.php"; build alpha; refused "one that its group can read" 1 installer/tasks.php
open; chmod 600 "$IMG/db/my.cnf"; build alpha; refused "a file of the app's database image" 1 db/my.cnf
open; chmod 700 "$IMG/installer"; build alpha; refused "a folder" 1 installer
open; chmod 754 "$IMG/installer"; build alpha; refused "a folder that others can list and not enter" 1 installer
open; chmod 751 "$IMG/installer"; build alpha; refused "one they can enter and not list" 1 installer

echo "A copy made under umask 077"
open; chmod -R go= "$IMG"; was="$(modes)"; build alpha; refused "the whole folder" 3
assert_eq "... build.sh changed no mode" "$was" "$(modes)"
build alpha --cleanup --prune; assert_eq "--cleanup --prune: refused before anything is removed" "1 0" "$RC $MADE"
build --all; assert_eq "--all: refused before any target is built" "1 0" "$RC $MADE"
assert_contains "... it says whose folder it is" "$OUT" "$IMG"
build alpha; fix="$(sed -n 's/^    \(chmod .*\)$/\1/p' <<< "$OUT")"
assert_eq "it prints one command" "chmod -R u=rwX,go=rX $IMG" "$fix"
[[ "$fix" != "chmod -R u=rwX,go=rX $IMG" ]] || $fix
build alpha; assert_eq "... after which the same build goes through" "0 2" "$RC $(grep -c 'buildx build' "$CALLS")"
assert_eq "... a script stays one, and a file doesn't become one" "-rwxr-xr-x -rw-r--r--" \
  "$(ls -l "$IMG/installer/start.sh" | cut -c1-10) $(ls -l "$IMG/installer/tasks.php" | cut -c1-10)"

echo "A checkout whose path has a space"
open; cp -R "$M" "$WORK/my magneto"; M="$WORK/my magneto"; IMG="$M/apps/alpha/image"
chmod 600 "$IMG/installer/tasks.php"; build alpha; refused "a file" 1 installer/tasks.php
(cd "$WORK" && bash -c "$(sed -n 's/^    \(chmod .*\)$/\1/p' <<< "$OUT")") > /dev/null 2>&1
assert_eq "... the command, pasted as printed, puts it right" "-rw-r--r--" "$(ls -l "$IMG/installer/tasks.php" | cut -c1-10)"
build alpha; assert_eq "... and the build goes through" "0 2" "$RC $(grep -c 'buildx build' "$CALLS")"

echo
if [ "$FAILED" -eq 0 ]; then echo "build.sh closed-file checks passed."; else echo "build.sh closed-file checks failed."; exit 1; fi
