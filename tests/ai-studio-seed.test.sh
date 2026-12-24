#!/bin/bash
# ============================================================================
# AI Studio's starter project offers only ways in that work
# ============================================================================
# Every new AI Studio workspace starts with the seed project (apps/ai-studio/image/seed/), whose page shows a "What's
# running" table in its footer. Since release 4.5.5 there is no outside SSH or raw TCP path into the workspace, but the
# footer's MongoDB row still said "tunnel in for native clients" (D503-5). The checks, on the source, no Docker:
#   - the MongoDB row says the database is loopback only and names the two ways that work: mongo-express, and asking
#     the AI Assistant to run mongosh, as the seed's README says;
#   - no file of the seed offers a tunnel or port forwarding (node_modules aside);
#   - the starter's packages are the same in every build (D503-157): backend/ and frontend/ each have a
#     package-lock.json that npm ci takes (lockfile version 3, its root entry the package.json's name, version and
#     dependency ranges), every package in it comes from registry.npmjs.org with a sha512 integrity, each linux
#     binding for glibc or musl records its libc (so npm ci on the image's Ubuntu skips the musl ones), each package
#     with a native binding for linux x64 has its arm64 one too, in the lock and in its optionalDependencies (the
#     frontend's rolldown and lightningcss among them), and the Dockerfile installs both folders with npm ci, never
#     npm install. Needs python3.
#
# Usage: bash tests/ai-studio-seed.test.sh
# Exit status: 0 when every check passes, 1 when one fails.
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SEED="$(cd "$SCRIPT_DIR/.." && pwd)/apps/ai-studio/image/seed"
APP="$SEED/frontend/src/App.jsx"

GREEN=$'\033[0;32m'
RED=$'\033[0;31m'
NC=$'\033[0m'
FAILED=0
pass() { printf '  %sPASS%s %s\n' "$GREEN" "$NC" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$RED" "$NC" "$1"; FAILED=1; }
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else
    fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi
}

echo
echo "AI Studio's starter project (apps/ai-studio/image/seed)"
row="$(grep -E '<th>MongoDB</th>' "$APP" || true)"
assert_eq "the footer has one MongoDB row" 1 "$(grep -c . <<< "$row")"
cell="$(sed -nE 's|.*<th>MongoDB</th><td>[^<]*</td><td>([^<]*)</td>.*|\1|p' <<< "$row")"
assert_eq "it names only what works: mongo-express, or the AI Assistant running mongosh" \
  "loopback only: browse it in mongo-express, or ask the AI Assistant to run mongosh" "$cell"
readme="$(tr '\n' ' ' < "$SEED/README.md")"
if [[ "$readme" == *"Browse data with mongo-express, or ask the AI Assistant to run \`mongosh\` for you."* &&
      "$readme" == *"There is no outside SSH or raw TCP path into the workspace"* ]]; then
  pass "the seed's README says the same"
else
  fail "the seed's README says the same"
fi
# grep_whole GREP-ARGS...: grep's output and error lines, and when grep stopped before it had read every file (exit 2;
# 1 is "nothing found") a last line that says so: an answer cut short is never empty, so a check that wants none
# can't pass on part of one. Checked first on a folder that isn't there and on a search that finds nothing.
grep_whole() {
  local out rc
  out="$(grep "$@" 2>&1)"
  rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  [ "$rc" -le 1 ] || printf '(stopped before it had read every file: grep exited %s)\n' "$rc"
}
cut="$(grep_whole -rn tunnel "$SEED/no-such-folder")"
assert_eq "an answer cut short says so (grep on a missing folder)" \
  "(stopped before it had read every file: grep exited 2)" "$(tail -n 1 <<< "$cut")"
assert_eq "... and grep finding nothing gives nothing" "" "$(grep_whole -n 'no line has this' "$SEED/README.md")"
assert_eq "no file of the seed offers a tunnel or port forwarding" "" \
  "$(grep_whole -rniE 'tunnel|port[ -]?forward|ssh -[LR]' --exclude-dir=node_modules "$SEED")"

echo
echo "The starter's packages are the same in every build (D503-157)"
# lock_checks DIR: one line per check, "PASS <label>" or "FAIL <label>: <why>"
lock_checks() {
  python3 -I - "$1" <<'PY'
import json, os, sys
d = sys.argv[1]; name = os.path.basename(d)
def out(ok, label, why=""):
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else ": " + why))
lock_path = os.path.join(d, "package-lock.json")
if not os.path.isfile(lock_path):
    out(False, f"{name}/ has a package-lock.json", "there is none"); sys.exit(0)
out(True, f"{name}/ has a package-lock.json")
pkg = json.load(open(os.path.join(d, "package.json"))); lock = json.load(open(lock_path))
root = lock.get("packages", {}).get("", {})
want = {k: pkg.get(k) for k in ("name", "version", "dependencies", "devDependencies")}
have = {k: root.get(k) for k in want}
out(lock.get("lockfileVersion") == 3 and want == have, f"... npm ci takes it: lockfile version 3, the root entry is package.json's",
    f"lockfileVersion {lock.get('lockfileVersion')}, differs in " + ", ".join(k for k in want if want[k] != have[k]))
bad = [k for k, v in lock["packages"].items() if k and not v.get("link")
       and not (str(v.get("resolved", "")).startswith("https://registry.npmjs.org/")
                and str(v.get("integrity", "")).startswith("sha512-"))]
out(not bad, f"... every package from registry.npmjs.org with a sha512 integrity ({len(lock['packages']) - 1})", ", ".join(bad[:5]))
# npm skips a binding built for the other C library only when the lock records its libc; without it, npm ci installs
# the musl bindings beside the glibc ones (D503-157 round 2). A name that ends in -gnu or -musl says which one it is.
libc_want = {"-gnu": ["glibc"], "-musl": ["musl"]}
wrong = [f"{k[len('node_modules/'):]} ({v.get('libc')})" for k, v in lock["packages"].items()
         for end, want in libc_want.items() if k.endswith(end) and v.get("os") == ["linux"] and v.get("libc") != want]
out(not wrong, "... each linux binding for glibc or musl records its libc, so npm ci skips the other's",
    "no libc, or not its name's: " + ", ".join(wrong[:6]))
# Every package that brings a native binding for linux x64 (glibc) brings arm64's too: the image is built for both.
# Vite 8 loads two: rolldown's and lightningcss's.
natives, miss = [], []
for k, v in lock["packages"].items():
    opt = v.get("optionalDependencies", {})
    for x64 in [d for d in opt if d.endswith("linux-x64-gnu")]:
        natives.append(k.rsplit("node_modules/", 1)[-1])
        arm64 = x64[:-len("linux-x64-gnu")] + "linux-arm64-gnu"
        miss += [n for n in (x64, arm64) if n not in opt or "node_modules/" + n not in lock["packages"]]
if name == "frontend":
    absent = [p for p in ("rolldown", "lightningcss") if p not in natives]
    out(not absent and not miss,
        f"... every native binding for linux x64 and arm64, in the lock and its package's optionalDependencies ({', '.join(sorted(natives))})",
        "packages without a linux-x64-gnu binding: " + ", ".join(absent) if absent else "missing " + ", ".join(miss))
PY
}
for dir in backend frontend; do
  while IFS= read -r line; do
    case "$line" in
      "PASS "*) pass "${line#PASS }" ;;
      "FAIL "*) fail "${line#FAIL }" ;;
      *) fail "the lock check printed: $line" ;;
    esac
  done < <(lock_checks "$SEED/$dir" 2>&1)
done
DOCKERFILE="$SEED/../Dockerfile"
# The seed's RUN: from the COPY of seed/ to npm cache clean.
seed_run="$(sed -n '/^COPY seed\//,/npm cache clean/p' "$DOCKERFILE")"
assert_eq "the Dockerfile installs the seed's two folders with npm ci" 2 "$(grep -c 'npm ci --no-audit --no-fund' <<< "$seed_run")"
assert_eq "... and never with npm install" 0 "$(grep -c 'npm install' <<< "$seed_run")"

echo
if [[ "$FAILED" -eq 0 ]]; then
  printf '%sAll AI Studio seed checks passed.%s\n' "$GREEN" "$NC"
else
  printf '%sAI Studio seed checks failed.%s\n' "$RED" "$NC"
  exit 1
fi
