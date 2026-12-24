#!/bin/bash
# ============================================================================
# The bash 3.2 checks of tests/new-disk-volumes.test.sh on a machine without the image
# ============================================================================
# tests/new-disk-volumes.test.sh runs its bash 3.2 checks in mirror.gcr.io/library/bash:3.2. On a machine that hadn't
# pulled it yet, docker run pulled it itself and printed "Unable to find image ..." and its pull lines into the output
# a check compares, so 'bash 3.2 parses it' failed although bash 3.2 had parsed the file (release 5.0.1's UAT run).
# This test runs that test's sections 1, 2 and 4 with a docker on PATH that acts, for that one image, as a machine
# without it, and passes everything else to the real docker:
#   absent      the image isn't there and a pull brings it: every check passes, one quiet pull, no pull line anywhere;
#   unpullable  the pull fails: one plain line with docker's reason, each bash 3.2 check fails as not checked, and
#               nothing else fails.
# It also checks that every docker run of the image says --pull never, and that a second run of the test waits for
# the first (its names are fixed), on a lock in the machine-local locks folder: $CLOUVE_LOCAL/locks when CLOUVE_LOCAL
# is set (lib/new-disk-passes.sh, nd_lock_dir), made there with mode 700; a run that can't open its lock says so and
# goes on. Those three behaviours go through a stand-in docker for that one image; the rest runs on the real daemon.
# Needs Docker and the image (pulled first when it's missing). About 7 minutes.
#
# Usage: bash tests/new-disk-volumes-bash32.test.sh
# Exit status: 0 when every check passes, 1 when one fails, 2 without Docker or the image.
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEST="$SCRIPT_DIR/new-disk-volumes.test.sh"
IMG="mirror.gcr.io/library/bash:3.2"

RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
NC=$'\033[0m'
FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$NC" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$NC" "$1"; FAILED=1; }
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else
    fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi
}
assert_contains() {
  if [[ "$2" == *"$3"* ]]; then pass "$1"; else
    fail "$1"; printf '       wanted: %q\n' "$3"; fi
}
assert_lacks() {
  if [[ "$2" != *"$3"* ]]; then pass "$1"; else
    fail "$1"; printf '       did not want: %q\n' "$3"; fi
}
# count TEXT NEEDLE: how many lines of TEXT hold NEEDLE
count() { grep -cF -- "$2" <<< "$1"; }

REAL_DOCKER="$(command -v docker || true)"
if [[ -z "$REAL_DOCKER" ]] || ! "$REAL_DOCKER" info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
if ! "$REAL_DOCKER" image inspect "$IMG" >/dev/null 2>&1 && ! "$REAL_DOCKER" pull -q "$IMG" >/dev/null; then
  echo "This test needs $IMG, and it couldn't be pulled." >&2
  exit 2
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stand-in docker. For $IMG it keeps its own record of whether the image is there (a file in its state folder):
# image inspect fails until a pull, docker pull fails in unpullable mode, docker run --pull never fails with "No such
# image" until a pull, and a docker run without --pull never prints Docker's "Unable to find image" and pull lines
# first, as docker run does on a machine without the image. Everything else goes to the real docker.
mkdir -p "$WORK/shim"
cat > "$WORK/shim/docker" <<'EOF'
#!/bin/bash
names_img=0 never=0 prev=""
for a in "$@"; do
  [[ "$a" == "$ND32_IMG" ]] && names_img=1
  [[ "$prev" == --pull && "$a" == never ]] && never=1
  [[ "$a" == --pull=never ]] && never=1
  prev="$a"
done
pulled() { [[ -e "$ND32_STATE/pulled" ]]; }
if [[ "$names_img" == 1 ]]; then
  case "$1" in
    image)
      if [[ "${2:-}" == inspect ]] && ! pulled; then
        echo "Error response from daemon: No such image: $ND32_IMG" >&2; exit 1
      fi ;;
    pull)
      echo "pull" >> "$ND32_STATE/calls"
      if [[ "$ND32_MODE" == unpullable ]]; then
        echo "Error response from daemon: Get \"https://mirror.gcr.io/v2/\": dial tcp: lookup mirror.gcr.io: no such host" >&2
        exit 1
      fi
      touch "$ND32_STATE/pulled"
      if [[ " $* " == *" -q "* ]]; then echo "$ND32_IMG"; else
        printf '3.2: Pulling from library/bash\nDigest: sha256:0\nStatus: Downloaded newer image for %s\n' "$ND32_IMG"; fi
      exit 0 ;;
    run)
      if ! pulled; then
        if [[ "$never" == 1 ]]; then
          echo "docker: Error response from daemon: No such image: $ND32_IMG" >&2; exit 125
        fi
        echo "run-pulled" >> "$ND32_STATE/calls"
        printf "Unable to find image '%s' locally\n3.2: Pulling from library/bash\n" "$ND32_IMG" >&2
        if [[ "$ND32_MODE" == unpullable ]]; then
          echo "docker: Error response from daemon: Get \"https://mirror.gcr.io/v2/\": dial tcp: lookup mirror.gcr.io: no such host" >&2
          exit 125
        fi
        printf 'Status: Downloaded newer image for %s\n' "$ND32_IMG" >&2
        touch "$ND32_STATE/pulled"
      fi ;;
  esac
fi
exec "$ND32_REAL" "$@"
EOF
chmod +x "$WORK/shim/docker"

# run_mode MODE SECTION...: the test under the stand-in docker; sets OUT, RC and CALLS (the stand-in's pulls)
run_mode() {
  local mode="$1"; shift
  rm -rf "$WORK/state"; mkdir -p "$WORK/state"; : > "$WORK/state/calls"
  OUT="$(PATH="$WORK/shim:$PATH" ND32_MODE="$mode" ND32_STATE="$WORK/state" ND32_IMG="$IMG" ND32_REAL="$REAL_DOCKER" \
    bash "$TEST" "$@" 2>&1)"
  RC=$?
  CALLS="$(cat "$WORK/state/calls")"
}

NOT_CHECKED=": not checked, $IMG could not be pulled"

echo
echo "1. Every docker run of the image says --pull never"
runs="$(grep -n 'docker run' "$TEST" | grep -F '"$BASH32"' || true)"
assert_eq "five docker runs of the image" 5 "$(grep -c . <<< "$runs")"
assert_eq "... each with --pull never" "" "$(grep -vF -- '--pull never' <<< "$runs" || true)"

echo
echo "2. absent: the image isn't on the machine, and a pull brings it"
run_mode absent 1 2 4
assert_eq "exit 0" 0 "$RC"
assert_eq "... no check failed" 0 "$(count "$OUT" "FAIL$NC")"
[ "$RC" -eq 0 ] || grep -m 10 -F "FAIL" <<< "$OUT" | sed 's/^/       the run: /'
assert_contains "... bash 3.2 parses lib/new-disk-volumes.sh" "$OUT" "PASS$NC bash 3.2 parses it"
assert_contains "... start.sh and the others" "$OUT" "PASS$NC bash 3.2 parses start.sh, stop.sh, logs.sh, status.sh, test.sh and lib/compose.sh"
assert_contains "... lib/new-disk-passes.sh and build.sh" "$OUT" "PASS$NC bash 3.2 parses lib/new-disk-passes.sh and build.sh"
assert_contains "... and the stubbed run of the helper" "$OUT" "PASS$NC under bash 3.2, with stubs: exit 0"
assert_lacks "... no pull line in the output" "$OUT" "Unable to find image"
assert_lacks "... no Downloaded line" "$OUT" "Downloaded newer image"
assert_eq "... one pull, by the test itself, none by docker run" "pull" "$CALLS"

echo
echo "3. unpullable: the image isn't on the machine, and the pull fails"
run_mode unpullable 1 2 4
assert_eq "exit 1" 1 "$RC"
assert_eq "... one plain line with docker's reason" 1 \
  "$(count "$OUT" "Could not pull $IMG, the image the bash 3.2 checks run in: Error response from daemon: Get \"https://mirror.gcr.io/v2/\": dial tcp: lookup mirror.gcr.io: no such host")"
assert_contains "... lib/new-disk-volumes.sh not checked" "$OUT" "FAIL$NC bash 3.2 check of lib/new-disk-volumes.sh$NOT_CHECKED"
assert_contains "... start.sh and the others not checked" "$OUT" \
  "FAIL$NC bash 3.2 check of start.sh, stop.sh, logs.sh, status.sh, test.sh and lib/compose.sh$NOT_CHECKED"
assert_contains "... lib/new-disk-passes.sh and build.sh not checked" "$OUT" \
  "FAIL$NC bash 3.2 check of lib/new-disk-passes.sh and build.sh$NOT_CHECKED"
assert_eq "... and those are the only failures" 3 "$(count "$OUT" "FAIL$NC")"
assert_contains "... the scans that need no bash 3.2 still ran: lib/new-disk-volumes.sh" "$OUT" "PASS$NC it uses nothing bash 3.2 lacks"
assert_contains "... and lib/new-disk-passes.sh and build.sh" "$OUT" "PASS$NC they use nothing bash 3.2 lacks"
assert_lacks "... no pull line in the output" "$OUT" "Unable to find image"
assert_lacks "... no 'No such image'" "$OUT" "No such image"
assert_eq "... one pull tried, none by docker run" "pull" "$CALLS"

echo
echo "4. A second run waits for the first, on a lock in CLOUVE_LOCAL's locks folder"
# This machine's lock for the test, held while the runs below work, so no other run starts beside them (the names are
# fixed). The runs below use their own CLOUVE_LOCAL, so they don't wait on it.
MACHINE_LOCK="$(. "$SCRIPT_DIR/../lib/new-disk-passes.sh" && nd_lock_dir)/magneto-new-disk-volumes.lock"
exec 7>>"$MACHINE_LOCK"
flock 7    # waits for any run of the test that is going now
# run0 LOCAL: the test with no section (it only takes its lock and tidies up), CLOUVE_LOCAL=LOCAL, the stand-in docker
run0() {
  PATH="$WORK/shim:$PATH" ND32_MODE=absent ND32_STATE="$WORK/state" ND32_IMG="$IMG" ND32_REAL="$REAL_DOCKER" \
    CLOUVE_LOCAL="$1" bash "$TEST" 0
}
mkdir -p "$WORK/local"
LOCK="$WORK/local/locks/magneto-new-disk-volumes.lock"
run0 "$WORK/local" > "$WORK/first.out" 2>&1 7>&-
assert_eq "a run makes its lock in CLOUVE_LOCAL/locks, a folder of mode 700" "yes drwx------" \
  "$([[ -f "$LOCK" ]] && echo yes) $(ls -ld "$WORK/local/locks" 2>/dev/null | cut -c1-10)"
exec 8>>"$LOCK"
flock 8
run0 "$WORK/local" > "$WORK/second.out" 2>&1 7>&- 8>&- &   # the locks are this shell's, not the second run's
second=$!
waited=no
for _ in $(seq 1 300); do
  grep -qF "Waiting for another run of this test on this machine to end ($LOCK)." "$WORK/second.out" && { waited=yes; break; }
  kill -0 "$second" 2>/dev/null || break
  sleep 0.1
done
assert_eq "a second run says it is waiting, naming that lock" yes "$waited"
assert_eq "... and has done nothing else" 1 "$(grep -c . "$WORK/second.out")"
exec 8>&-
wait "$second"
assert_eq "once the first ends, it runs: exit 0" 0 "$?"
: > "$WORK/not-a-folder"
out="$(run0 "$WORK/not-a-folder" 2>&1 7>&-)"
assert_contains "a run that can't open its lock says so, plainly" "$out" \
  "Can't open this test's lock in $WORK/not-a-folder/locks, so this run doesn't wait for other runs of it on this machine."
exec 7>&-

echo
if [[ "$FAILED" -eq 0 ]]; then
  printf '%sAll bash 3.2 pull checks passed.%s\n' "$GREEN" "$NC"
else
  printf '%sbash 3.2 pull checks failed.%s\n' "$RED" "$NC"
  exit 1
fi
