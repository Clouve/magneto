#!/bin/bash
# ============================================================================
# New-disk pass records folder test
# ============================================================================
# Where lib/new-disk-passes.sh keeps its records (and the base the other tests'
# caches use, nd_cache_base):
#   1. $CLOUVE_LOCAL/cache/magneto/new-disk-passes when CLOUVE_LOCAL is set;
#   2. else devenv/.local/cache/magneto/new-disk-passes when devenv/.local is
#      beside the clone;
#   3. else $XDG_CACHE_HOME/magneto/new-disk-passes (the old place);
#   and MAGNETO_NEW_DISK_PASS_DIR beats all three.
# And where the tests keep their machine-local locks (nd_lock_dir), on the same
# chain: $CLOUVE_LOCAL/locks, else devenv/.local/locks beside the clone (never
# /tmp on Clouve's machines), else $XDG_RUNTIME_DIR, else /tmp; a locks folder
# it makes has mode 700, and one it can't make gives its path and status 1.
# Each case runs on a copy of the library inside a temp folder, so the clone's
# own surroundings never matter. No Docker, no network. bash 3.2 safe.
#
# Usage: bash tests/new-disk-passes-dir.test.sh
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2> /dev/null; rm -rf "$WORK"' EXIT
FAILED=0

assert_eq() {
  if [ "$3" = "$2" ]; then echo "  PASS $1"; else
    echo "  FAIL $1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; FAILED=1; fi
}

# make_clone NAME: a clone folder holding only lib/new-disk-passes.sh; prints its path
make_clone() {
  mkdir -p "$WORK/$1/clone/lib"
  cp "$REPO/lib/new-disk-passes.sh" "$WORK/$1/clone/lib/"
  printf '%s\n' "$WORK/$1/clone"
}
# pass_dir CLONE [VAR=value...]: nd_pass_dir as the clone's library prints it, with only those variables set
pass_dir() {
  local clone="$1"
  shift
  env -i PATH="$PATH" HOME="$WORK/home" "$@" bash -c '. "$1/lib/new-disk-passes.sh" && nd_pass_dir' _ "$clone"
}

echo "new-disk pass records folder"

c="$(make_clone one)"
assert_eq "CLOUVE_LOCAL set" "/l/cache/magneto/new-disk-passes" "$(pass_dir "$c" CLOUVE_LOCAL=/l)"

mkdir -p "$WORK/one/devenv/.local"
assert_eq "CLOUVE_LOCAL beats devenv/.local beside the clone" "/l/cache/magneto/new-disk-passes" \
  "$(pass_dir "$c" CLOUVE_LOCAL=/l)"

c="$(make_clone two)"
mkdir -p "$WORK/two/devenv/.local"
assert_eq "devenv/.local beside the clone" "$WORK/two/devenv/.local/cache/magneto/new-disk-passes" \
  "$(pass_dir "$c" XDG_CACHE_HOME="$WORK/xdg")"

c="$(make_clone three)"
assert_eq "neither: XDG_CACHE_HOME" "$WORK/xdg/magneto/new-disk-passes" "$(pass_dir "$c" XDG_CACHE_HOME="$WORK/xdg")"
assert_eq "neither, no XDG_CACHE_HOME: the home cache" "$WORK/home/.cache/magneto/new-disk-passes" "$(pass_dir "$c")"

touch "$WORK/three/devenv"  # a file named devenv is not a devenv/.local folder
assert_eq "a devenv that is not a folder doesn't count" "$WORK/xdg/magneto/new-disk-passes" \
  "$(pass_dir "$c" XDG_CACHE_HOME="$WORK/xdg")"

assert_eq "MAGNETO_NEW_DISK_PASS_DIR wins" "/p" "$(pass_dir "$c" CLOUVE_LOCAL=/l MAGNETO_NEW_DISK_PASS_DIR=/p)"

# lock_dir CLONE [VAR=value...]: "FOLDER STATUS" from nd_lock_dir in the clone's library, with only those variables set
lock_dir() {
  local clone="$1"
  shift
  env -i PATH="$PATH" HOME="$WORK/home" "$@" bash -c '. "$1/lib/new-disk-passes.sh" && d="$(nd_lock_dir)"; echo "$d $?"' \
    _ "$clone"
}

echo "the tests' machine-local locks folder"

c="$(make_clone four)"
mkdir -p "$WORK/four/devenv/.local"
assert_eq "CLOUVE_LOCAL set: its locks folder, made" "$WORK/cl/locks 0" "$(lock_dir "$c" CLOUVE_LOCAL="$WORK/cl")"
assert_eq "  with mode 700" "drwx------" "$(ls -ld "$WORK/cl/locks" 2>&1 | cut -c1-10)"
assert_eq "devenv/.local beside the clone: its locks folder, not /tmp" "$WORK/four/devenv/.local/locks 0" \
  "$(lock_dir "$c" XDG_RUNTIME_DIR="$WORK/run")"
assert_eq "  made there" "yes" "$([ -d "$WORK/four/devenv/.local/locks" ] && echo yes)"

c="$(make_clone five)"
assert_eq "neither: XDG_RUNTIME_DIR" "$WORK/run 0" "$(lock_dir "$c" XDG_RUNTIME_DIR="$WORK/run")"
assert_eq "neither, no XDG_RUNTIME_DIR: /tmp" "/tmp 0" "$(lock_dir "$c")"
: > "$WORK/a-file"
assert_eq "a locks folder that can't be made: its path, status 1" "$WORK/a-file/locks 1" \
  "$(lock_dir "$c" CLOUVE_LOCAL="$WORK/a-file")"
if [ "$(id -u)" -ne 0 ]; then    # root enters any folder
  c="$(make_clone six)"
  mkdir -p "$WORK/six/devenv/.local" && chmod 000 "$WORK/six/devenv/.local"
  assert_eq "a devenv/.local it can't enter: its locks path, status 1 (never /locks)" \
    "$WORK/six/clone/../devenv/.local/locks 1" "$(lock_dir "$c")"
  chmod 700 "$WORK/six/devenv/.local"
fi

[ "$FAILED" -eq 0 ] && echo "All checks passed" || echo "Some checks failed"
exit "$FAILED"
