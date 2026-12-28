#!/bin/bash
# ============================================================================
# installer/install-gate.sh, the install gate the Moodle, Gibbon, ownCloud and Odoo images share (design-kit 14.2 and
# 15.5; D503-210, D503-212, D503-213, D503-218, D503-219)
# ============================================================================
# The eight copies (WordPress's, Nextcloud's, SuiteCRM's and LimeSurvey's too) are the same file, byte for byte, and so are installer/clouve-signal.sh's eight (D503-570), which
# each image ships next to its entrypoint and install-gate.sh sources; every Dockerfile whose image ships it has
# `LABEL io.clouve.signal=1`, the marker thermo's first-party rule reads, and no other Dockerfile has it (D503-666); the
# library writes its STOPPED lines only with signal_line, in _gate_stop_log, which each of its three stops calls. Then the library itself, as root in php:8.3-apache with no network and no database (the image's own
# test and database check are stand-ins), first with no signal writer started, as an entrypoint before the writer
# runs (signal_line then writes to the caller's stdout, so every line lands in the case's file):
#   the record's folder S counts only as a folder of root's with mode 700: a link, a folder of www-data's or one with
#   mode 755 is moved aside (renamed, never followed) and never read, and a file at S's name too;
#   gate_set writes root's files (mode 600) with a UTC time, makes S when it is missing, and writing installed removes
#   installing; gate_has counts only a regular file, never a link; gate_time gives only a time;
#   gate_volumes_new: nothing but a lost+found of root's (and S, on the main volume only);
#   gate_decide, every row of 14.2's table, and which decisions write: only installed writes (S/installed when it is
#   missing, and S/last-good); a stop, an install and a redo leave every volume as it was; a database that can't be
#   read ends the start with one line; a forged S that was moved aside counts as content (15.3); GATE_BEFORE_RECORD's
#   check (D503-920) runs only on a site with no record that is about to be recorded, after S's check, and only its
#   status 0 records (3 is a stop for the caller to wait on, anything else status 1); the environment can't set it;
#   gate_password_check, with no password, stops as the gate's other stops do (D503-665): its line names the
#   variable, and the note (six keys, the line's reason) is the only thing written; S renamed on a site still installed gets a new S and
#   one warning that names the renamed folder, and S renamed with the fact gone stops (d6 m2, WORDS 37); the redo's
#   three lines (WORDS 36); gate_stop's line (WORDS 25 with the repair sentence for GATE_REPAIR=yes, the README's
#   first-install steps for GATE_REPAIR=first, RV-MKT1 r8 m3, else the backup sentence, with and without last-good)
#   and its note (six keys, root's, mode 600, since kept from an earlier
#   note); gate_clear_note; gate_wait starts its command detached and ends at once on TERM.
# Then with the writer, in a container whose PID 1 runs signal_start first, as the entrypoints do (D503-570): only the
# two STOPPED lines reach the container's stdout, every other line goes to stderr, and only the writer holds stdout
# (tests/lib/stdout-check.sh). The set-up limit's cases start the writer too, and its kill leaves it alone, so the
# STOPPED line reaches stdout and nothing else does; one case (over-plain) runs with no writer.
#
# Usage: bash tests/install-gate-lib.test.sh [--image <ref>]   (default php:8.3-apache, the Gibbon and Moodle images'
# base). Every docker run takes HOG_CPUSET's cores when it is set. Needs Docker. About 20 seconds.

set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
IMAGE=php:8.3-apache
while [ $# -gt 0 ]; do
  case "$1" in
    --image) IMAGE="${2:?--image takes a reference}"; shift ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^base)/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'
FAILED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

LIB="$REPO/apps/odoo/image/installer/install-gate.sh"
SIG="$REPO/apps/odoo/image/installer/clouve-signal.sh"
# shellcheck source=lib/docker-log-wait.sh
. "$SCRIPT_DIR/lib/docker-log-wait.sh"
# shellcheck source=lib/stdout-check.sh
. "$SCRIPT_DIR/lib/stdout-check.sh"
echo "the eight copies"
for app in moodle gibbon owncloud wordpress nextcloud suitecrm limesurvey; do
  if cmp -s "$LIB" "$REPO/apps/$app/image/installer/install-gate.sh"; then
    pass "apps/$app's install-gate.sh is apps/odoo's, byte for byte"
  else
    fail "apps/$app's install-gate.sh is apps/odoo's, byte for byte"
  fi
done
for f in apps/moodle/image/installer/entrypoint.sh apps/gibbon/image/installer/entrypoint.sh \
  apps/owncloud/image/installer/entrypoint.sh apps/odoo/image/installer/entrypoint.sh; do
  if grep -qE '^\. "?[^ ]*/install-gate\.sh"?$' "$REPO/$f"; then pass "$f sources it"; else fail "$f sources it"; fi
done
# Each entrypoint takes gate_decide's status in one case: 0 goes on, 3 (a check that stopped the start) waits as at
# the gate's other stops, any other ends the start; none ends the start on 3 with `|| exit` (D503-939).
for f in apps/moodle/image/installer/entrypoint.sh apps/gibbon/image/installer/entrypoint.sh \
  apps/owncloud/image/installer/entrypoint.sh apps/odoo/image/installer/entrypoint.sh; do
  got="$(awk '/^gate_decide \|\| gate_status=\$\?$/ { n = NR } n && NR > n && NR <= n + 5 { print }' "$REPO/$f" |
    sed -E 's/^ +//; s/^3\) gate_wait( [^;#]+)? ;;( +#.*)?$/3) gate_wait ;;/' | tr '\n' '|')"
  # shellcheck disable=SC2016  # the entrypoints' text, as they have it
  if [[ "$(grep -c '^gate_status=0$' "$REPO/$f")|$got|$(grep -cE '^[^#]*gate_decide \|\| (exit|true|:)' "$REPO/$f")" == \
    '1|case "$gate_status" in|0) ;;|3) gate_wait ;;|*) exit 1 ;;|esac||0' ]]; then
    pass "$f: gate_decide's status in one case: 0 goes on, 3 waits (gate_wait), any other ends the start (D503-939)"
  else
    fail "$f: gate_decide's status in one case: 0 goes on, 3 waits (gate_wait), any other ends the start (D503-939)"
    printf '       got: %s\n' "$got"
  fi
done
# design-kit 15.5's order in each entrypoint: the decision, then the password check, then S/installing (the first
# line of each that isn't a comment).
first_line() { grep -nE "$1" "$2" | grep -vE '^[0-9]+:[[:space:]]*#' | head -n 1 | cut -d: -f1; }
for f in apps/moodle/image/installer/entrypoint.sh apps/gibbon/image/installer/entrypoint.sh \
  apps/owncloud/image/installer/entrypoint.sh apps/odoo/image/installer/entrypoint.sh; do
  d="$(first_line '(^|[^_[:alnum:]])gate_decide([^_[:alnum:]]|$)' "$REPO/$f")"
  w="$(first_line 'gate_password_check ' "$REPO/$f")"
  i="$(first_line 'gate_set installing' "$REPO/$f")"
  if [[ -n "$d" && -n "$w" && -n "$i" ]] && (( d < w && w < i )); then
    pass "$f: the decision (line $d), then the password check ($w), then installing ($i)"
  else
    fail "$f: the decision, then the password check, then installing (lines ${d:-none}, ${w:-none}, ${i:-none})"
  fi
done
if grep -qx 'COPY installer/install-gate.sh installer/install-record.sh /clouve/app/installer/' \
  "$REPO/apps/owncloud/image/Dockerfile"; then pass "ownCloud's Dockerfile copies it"; else
  fail "ownCloud's Dockerfile copies it"; fi
if grep -q '^COPY installer/install-gate.sh installer/install-state.sh ' "$REPO/apps/odoo/image/Dockerfile"; then
  pass "Odoo's Dockerfile copies it"; else fail "Odoo's Dockerfile copies it"; fi
for app in moodle gibbon; do
  if grep -q '^COPY installer \./'"$app"'/installer$' "$REPO/apps/$app/image/Dockerfile"; then
    pass "$app's Dockerfile copies the whole installer folder"; else fail "$app's Dockerfile copies the whole installer folder"; fi
done
# The set-up's limit ends with the start through the shell's one EXIT trap (gate_limit_start sets it): a later trap for
# EXIT (or 0, its other name) in the entrypoint's shell would replace it. An entrypoint may use one before that, cleared
# again before its first gate_limit_start (Nextcloud's wait for its database does).
echo "no EXIT trap but the library's (D503-1105)"
# exit_traps FILE: "LINE set|clear" for each trap command that names EXIT (in any case, as bash reads it) or 0. Only the
# words after a trap's command are its signals: in trap 'rm -f x; exit 143' TERM, exit is part of the command (D503-1180).
exit_traps() {
  awk '{ l = $0; sub(/^[ \t]*#.*/, "", l)
    while (match(l, /(^|[^[:alnum:]_.\/-])trap[ \t]+/)) {
      before = substr(l, 1, RSTART); l = substr(l, RSTART + RLENGTH)
      gsub(/\047[^\047]*\047|"([^"\\]|\\.)*"/, "", before)
      if (before ~ /[ \t]#/) break
      sub(/^--[ \t]+/, "", l)
      if (!match(l, /^(\047[^\047]*\047|"([^"\\]|\\.)*"|\\.|[^ \t\047"\\;&|)])+/)) continue
      cmd = substr(l, 1, RLENGTH); l = substr(l, RLENGTH + 1)
      match(l, /^[^;&|)}#]*/); names = toupper(substr(l, 1, RLENGTH)); gsub(/["\047]/, "", names)
      if (names ~ /^[ \t]*$/) { names = " " toupper(cmd); cmd = "-" }
      if ((names " ") ~ /[ \t](EXIT|SIGEXIT|0)[ \t]/) print NR, (cmd == "-" ? "clear" : "set")
    } }' "$1"
}
# trap_state FILE: "ok", or the lines that break the rule. Without a gate_limit_start (a sourced file) any trap does.
trap_state() {
  local limit
  limit="$(first_line '(^|[^_[:alnum:]])gate_limit_start[[:space:]]' "$1")"
  exit_traps "$1" | awk -v limit="${limit:-0}" '
    limit == 0 || $1 > limit { bad = bad " " $1; next }
    { open = $2 == "set" ? $1 : "" }
    END { print (bad open == "" ? "ok" : "line" bad (open == "" ? "" : " " open)) }'
}
planted="$(mktemp)"
while IFS='|' read -r want text; do
  printf '%b\n' "$text" > "$planted"
  got="$(trap_state "$planted")"
  if [ "$got" = "$want" ]; then pass "a made-up file: $text: $want"; else fail "a made-up file: $text: $want (got $got)"; fi
done << 'PLANTED'
line 2|gate_limit_start 5 x\ntrap 'rm -f x' EXIT
line 2|gate_limit_start 5 x\n  foo; trap 'rm -f x' TERM 0
line 2|gate_limit_start 5 x\ntrap 'rm -f x' Exit
line 1|trap 'rm -f x' EXIT\ngate_limit_start 5 x
line 2|gate_limit_start 5 x\ntrap - EXIT
line 1|trap 'rm -f x' EXIT
ok|trap 'rm -f x' EXIT\ntrap - EXIT\ngate_limit_start 5 x
ok|gate_limit_start 5 x\ntrap 'exit 0' TERM INT
ok|gate_limit_start 5 x\ntrap 'rm -f x; exit 143' TERM
ok|gate_limit_start 5 x\ntrap "echo \\"a b\\"; exit 0" TERM
line 2|gate_limit_start 5 x\ntrap 'rm -f x; exit 143' TERM 'EXIT'
line 2|gate_limit_start 5 x\ntrap 'exit 143' TERM; trap 'echo " # x"' EXIT
line 2|gate_limit_start 5 x\ntrap EXIT
ok|gate_limit_start 5 x # not after a trap x EXIT
PLANTED
rm -f -- "$planted"
gated=("$REPO"/apps/*/image/installer/install-gate.sh)
if [ "${#gated[@]}" -ge 4 ]; then pass "finds the images with the gate (${#gated[@]})"; else fail "finds the images with the gate (${#gated[@]})"; fi
for f in "${gated[@]}"; do
  dir="${f%/install-gate.sh}"
  app="${dir#"$REPO"/apps/}" && app="${app%%/*}"
  # The file that starts the limit. SuiteCRM and LimeSurvey start it in a job of the entrypoint's, whose lib.sh takes the
  # gate; their stand-in is their own (standin-router.php).
  main=entrypoint.sh
  case "$app" in suitecrm) main=install.sh ;; limesurvey) main=site.sh ;; esac
  names="$(sed -nE 's#^[[:space:]]*\. "?[^ "]*/([A-Za-z0-9_-]+\.sh)"?([[:space:]].*)?$#\1#p' "$dir/$main" | sort -u)"
  if [ "$main" != entrypoint.sh ]; then
    if grep -qx lib.sh <<< "$names" && grep -q '^\. .*/install-gate\.sh"$' "$dir/lib.sh" && grep -q '^ *gate_limit_start ' "$dir/$main"; then
      pass "$app: $main starts the limit, and its lib.sh takes the gate"
    else
      fail "$app: $main starts the limit, and its lib.sh takes the gate"
    fi
  elif grep -qx install-gate.sh <<< "$names" && grep -qx standin.sh <<< "$names"; then
    pass "$app: finds the files its entrypoint sources ($(tr '\n' ' ' <<< "$names" | sed 's/ $//'))"
  else
    fail "$app: finds the files its entrypoint sources ($(tr '\n' ' ' <<< "$names" | sed 's/ $//'))"
  fi
  got=""
  for n in "$main" $names; do
    [ "$n" != install-gate.sh ] || continue
    f="$dir/$n"
    [ "$n" != standin.sh ] || f="$REPO/apps/$app/image/standin/$n"
    if [ ! -f "$f" ]; then got="$got $n isn't there;"; continue; fi
    # Their lib.sh has its own _gate_limit_over, which clears the trap once the stop is made, as the shared one does
    if [ "$main" != entrypoint.sh ] && [ "$n" = lib.sh ]; then
      sed '/^_gate_limit_over() {/,/^}/d' "$f" > "$planted"; f="$planted"
    fi
    s="$(trap_state "$f")"
    [ "$s" = ok ] || got="$got $n $s;"
  done
  if [ -z "$got" ]; then pass "$app: none in its ${main%.sh} once the limit runs, none in what it sources"; else
    fail "$app: none in its ${main%.sh} once the limit runs, none in what it sources:$got"; fi
done
rm -f -- "$planted"
echo "the signal file, installer/clouve-signal.sh (D503-570)"
for app in moodle gibbon owncloud limesurvey suitecrm wordpress nextcloud; do
  if cmp -s "$SIG" "$REPO/apps/$app/image/installer/clouve-signal.sh"; then
    pass "apps/$app's clouve-signal.sh is apps/odoo's, byte for byte"
  else
    fail "apps/$app's clouve-signal.sh is apps/odoo's, byte for byte"
  fi
done
for app in moodle gibbon limesurvey suitecrm wordpress nextcloud; do
  if grep -qE '^COPY installer (\./|/clouve/)'"$app"'/installer$' "$REPO/apps/$app/image/Dockerfile"; then
    pass "$app's Dockerfile copies the whole installer folder, so the image has it next to its entrypoint"
  else
    fail "$app's Dockerfile copies the whole installer folder, so the image has it next to its entrypoint"
  fi
done
if grep -qx 'COPY installer/clouve-signal.sh /clouve/app/installer/clouve-signal.sh' "$REPO/apps/owncloud/image/Dockerfile"
then pass "ownCloud's Dockerfile copies it next to the entrypoint and install-gate.sh"; else
  fail "ownCloud's Dockerfile copies it next to the entrypoint and install-gate.sh"; fi
if grep -qx 'COPY installer/clouve-signal.sh /clouve/odoo/installer/' "$REPO/apps/odoo/image/Dockerfile"; then
  pass "Odoo's Dockerfile copies it next to the entrypoint and install-gate.sh"; else
  fail "Odoo's Dockerfile copies it next to the entrypoint and install-gate.sh"; fi
# shellcheck disable=SC2016  # the line as written in the library
if grep -qxF '. "${GATE_LIB%/*}/clouve-signal.sh"' "$LIB"; then pass "install-gate.sh sources it from its own folder"
else fail "install-gate.sh sources it from its own folder"; fi
# Read where no program can be found, it says nothing and has signal_line: a program it started would get the passwords,
# which some starts still hold in their environment then (D506-126)
# shellcheck disable=SC2016  # the script is for the inner bash
assert_eq "reading install-gate.sh starts no program" "0 " \
  "$(out="$(env -i PATH=/nonexistent "$BASH" -c '. "$1" && declare -F signal_line > /dev/null' _ "$LIB" 2>&1)"; echo "$? $out")"
assert_eq "install-gate.sh writes its STOPPED lines with one signal_line, in _gate_stop_log, which its three stops call (the password check, gate_stop, the limit), and no line that isn't a comment writes one another way" \
  "1 0 3" "$(grep -cE '^[[:space:]]*signal_line "\[clouve-start\] STOPPED ' "$LIB") $(grep -vE '^[[:space:]]*#' "$LIB" |
    grep -F STOPPED | grep -vcE '^[[:space:]]*signal_line ') $(grep -cE '^[[:space:]]+_gate_stop_log ' "$LIB")"
# The label (D503-666): each Dockerfile whose image ships clouve-signal.sh carries io.clouve.signal=1, once, so thermo's
# first-party rule finds the marker on every image whose STOPPED lines page; and no other app's Dockerfile carries it
for d in "$REPO"/apps/*/image; do
  app="${d#"$REPO"/apps/}"; app="${app%/image}"
  [[ -f "$d/Dockerfile" ]] || continue
  n="$(grep -cx 'LABEL io.clouve.signal=1' "$d/Dockerfile")"
  if [[ -f "$d/installer/clouve-signal.sh" ]]; then
    assert_eq "$app ships clouve-signal.sh, and its Dockerfile has LABEL io.clouve.signal=1 once, in its last stage" "1 yes" \
      "$n $(awk '/^FROM / { f = NR } /^LABEL io\.clouve\.signal=1$/ { l = NR } END { print (l > f) ? "yes" : "no" }' "$d/Dockerfile")"
  else
    assert_eq "$app ships no clouve-signal.sh, and its Dockerfile has no io.clouve.signal label" "0" \
      "$(grep -c 'io\.clouve\.signal' "$d/Dockerfile")"
  fi
done
assert_eq "... eight images ship clouve-signal.sh" "8" "$(find "$REPO"/apps/*/image/installer -maxdepth 1 -name clouve-signal.sh | wc -l)"

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "This test needs Docker." >&2
  exit 2
fi
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "No image $IMAGE on this machine." >&2; exit 2; }

echo "the library, as root in $IMAGE"
# shellcheck disable=SC2016  # runs in the container
# No signal_start here: with no writer, signal_line writes to the caller's stdout, so the STOPPED lines land in /t/out
# with every other line, as in an entrypoint before the writer.
out="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -v "$LIB:/gate.sh:ro" \
  -v "$SIG:/clouve-signal.sh:ro" \
  --entrypoint bash "$IMAGE" -c '
  set -u
  . /gate.sh
  GATE_APP=sample; GATE_TITLE=Sample; GATE_TOP=/t/top; GATE_VOLUMES=(/t/top /t/data)
  GATE_GONE="the sample marker is gone"
  S=/t/top/.clouve-state
  fresh() { rm -rf /t; mkdir -p /t/top /t/data /t/outside; chmod 700 /t/outside; }
  # snap: every entry of both volumes with its inode, owner, mode and size (S'"'"'s files too), so a check can say
  # nothing changed
  snap() { find /t/top /t/data -printf "%p %i %U %m %s\n" | sort; }
  has() { gate_has "$1" && echo 0 || echo 1; }
  aside() { find /t/top -maxdepth 1 -name ".clouve-state.aside-*" | wc -l; }
  isnow() { _gate_is_time "$(cat "$1" 2>/dev/null)" && echo time || echo "not-a-time"; }

  # the folder checks
  fresh; gate_vet > /t/out; echo "vet-absent $? $(ls -A /t/top | wc -l) $(wc -l < /t/out)"
  fresh; mkdir -m 700 $S; gate_vet > /t/out; echo "vet-root700 $? $(stat -c %u:%a $S) $(wc -l < /t/out)"
  fresh; mkdir -m 700 /t/outside/s; date -u +%Y-%m-%dT%H:%M:%SZ > /t/outside/s/installed; ln -s /t/outside/s $S
  gate_vet > /t/out; r=$?; echo "vet-link $r $(has installed) $([ -e $S ] || [ -L $S ] && echo there || echo gone) $(find /t/top -maxdepth 1 -name ".clouve-state.aside-*" -type l | wc -l) $(ls /t/outside/s) $(grep -c "moved aside to .clouve-state.aside-" /t/out)"
  fresh; mkdir -m 700 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installed; chown -R www-data:www-data $S
  gate_vet > /t/out; r=$?; echo "vet-wwwdata $r $(has installed) $([ -e $S ] && echo there || echo gone) $(aside)"
  fresh; mkdir -m 755 $S; date -u +%Y-%m-%dT%H:%M:%SZ > $S/installed
  gate_vet > /t/out; r=$?; echo "vet-mode755 $r $(has installed) $([ -e $S ] && echo there || echo gone) $(aside)"
  fresh; echo x > $S; gate_vet > /t/out; echo "vet-file $? $([ -e $S ] && echo there || echo gone) $(aside)"

  # the record
  fresh; echo "has-none $(has installing)"
  gate_set installing; echo "set $? $(stat -c %u:%a $S) $(stat -c %u:%a $S/installing) $(isnow $S/installing)"
  echo "has-set $(has installing)"
  t="$(gate_time installing)"; [ "$t" = "$(cat $S/installing)" ] && echo "time-same yes" || echo "time-same no"
  gate_set installed; echo "set-installed $? $(ls -A $S | tr "\n" " ")$(stat -c %u:%a $S/installed)"
  fresh; mkdir -m 700 $S; ln -s /t/outside/x $S/installed; date -u +%Y-%m-%dT%H:%M:%SZ > /t/outside/x
  echo "has-link $(has installed)"
  fresh; mkdir -m 700 $S; echo "rm -rf /" > $S/installing; echo "time-junk [$(gate_time installing)]"
  fresh; mkdir -m 700 $S; ln -s /t/outside/y $S/last-good; gate_set last-good
  echo "set-over-link $? $([ -L $S/last-good ] && echo link || echo file) $([ -e /t/outside/y ] && echo written || echo untouched)"

  # what counts as new
  fresh; gate_volumes_new; echo "new-bare $?"
  fresh; mkdir -m 700 /t/top/lost+found /t/data/lost+found $S; gate_volumes_new; echo "new-lf-s $?"
  fresh; mkdir -m 700 /t/data/.clouve-state; gate_volumes_new; echo "new-s-elsewhere $?"
  fresh; : > /t/top/.hidden; gate_volumes_new; echo "new-hidden $?"
  fresh; : > /t/data/x; gate_volumes_new; echo "new-data $?"
  fresh; mkdir /t/top/lost+found; chown www-data /t/top/lost+found; gate_volumes_new; echo "new-lf-wwwdata $?"
  fresh; ln -s /t/outside /t/top/lost+found; gate_volumes_new; echo "new-lf-link $?"
  fresh; rm -rf /t/data; ln -s /t/outside /t/data; gate_volumes_new; echo "new-volume-link $?"

  # gate_decide with stand-ins: INST and DB are the statuses the image'"'"'s test and database check give; /t/asked
  # says whether the database check was asked
  gate_app_installed() { return "$INST"; }
  gate_db_empty() { echo asked >> /t/asked; return "$DB"; }
  decide() {
    local before after r
    before="$(snap)"; : > /t/asked
    gate_decide > /t/out 2> /t/err; r=$?
    after="$(snap)"
    printf "%s %s %s %s\n" "$r" "${GATE_DECISION:-none}" "$([ "$before" = "$after" ] && echo same || echo changed)" \
      "$(wc -l < /t/asked)"
  }
  rec() { mkdir -m 700 $S; local f; for f in "$@"; do date -u +%Y-%m-%dT%H:%M:%SZ > $S/$f; chmod 600 $S/$f; done; }
  fresh; rec installed; INST=0; DB=1; echo "d-installed-ok $(decide) $(ls $S | tr "\n" " ")$(isnow $S/last-good)"
  fresh; rec installed last-good; INST=0; DB=1; echo "d-installed-ok-again $(decide) $(wc -l < /t/out)"
  fresh; rec installed; INST=1; DB=0; echo "d-installed-not $(decide)"
  fresh; rec installed; INST=2; DB=0; echo "d-installed-unread $(decide) $(grep -c "database can.t be read" /t/err)"
  fresh; rec installing; INST=1; DB=1; echo "d-redo $(decide)"
  fresh; rec installing; INST=0; DB=1; echo "d-redo-own-test-yes $(decide)"
  fresh; rec installing; INST=2; DB=2; echo "d-redo-unread $(decide)"
  fresh; : > /t/top/config; INST=0; DB=1; echo "d-legacy $(decide) $(ls $S | tr "\n" " ")$(grep -c "^\[clouve-start\] Recorded that Sample is installed on this volume (/t/top/.clouve-state/installed)$" /t/out)"
  fresh; INST=1; DB=0; echo "d-new $(decide) $([ -e $S ] && echo s || echo no-s)"
  fresh; mkdir -m 700 /t/top/lost+found /t/data/lost+found; INST=1; DB=0; echo "d-new-lf $(decide)"
  fresh; INST=1; DB=1; echo "d-new-tables $(decide)"
  fresh; INST=1; DB=2; echo "d-new-unread $(decide) $(grep -c "database can.t be read" /t/err)"
  fresh; : > /t/top/config; INST=1; DB=0; echo "d-content $(decide)"
  fresh; : > /t/data/file; INST=1; DB=0; echo "d-content-data $(decide)"
  fresh; INST=2; DB=0; echo "d-unread $(decide)"
  # www-data renames root'"'"'s S away and makes its own with installing: moved aside, and the two folders are content
  fresh; rec installed; mv $S /t/top/renamed; chown www-data /t/top; mkdir $S; : > $S/installing; chown -R www-data $S
  INST=1; DB=0; r="$(decide)"; echo "d-forged $r $(aside)"
  fresh; mkdir $S; : > $S/installing; chown -R www-data $S; INST=1; DB=0; r="$(decide)"; echo "d-forged-new $r $(aside)"
  # both record files: a start cut between gate_set installed'"'"'s write and its removal of installing (m2)
  fresh; rec installed installing; INST=0; DB=1; echo "d-both-yes $(decide) $(ls $S | tr "\n" " ")"
  fresh; rec installed installing; INST=1; DB=0; echo "d-both-no $(decide) $(ls $S | tr "\n" " ")"
  # a dangling link at S'"'"'s name (m2): moved aside with the warning, then decided as no record
  fresh; ln -s /t/outside/none $S; gate_vet > /t/out; r=$?
  echo "vet-dangling $r $([ -e $S ] || [ -L $S ] && echo there || echo gone) $(aside) $(grep -c "^\[clouve-start\] WARNING: " /t/out)"
  fresh; ln -s /t/outside/none $S; INST=0; DB=1; r="$(decide)"
  echo "d-dangling $r $(stat -c %F:%u:%a $S 2>/dev/null) $(aside) $(grep -c ERROR /t/err)"
  # S renamed by www-data on a site that is still installed (d6 m2): a new S, one warning that names the old one
  fresh; rec installed last-good; mv $S /t/top/old-state; INST=0; DB=1; r="$(decide)"
  echo "d-renamed $r $(ls $S | tr "\n" " ")$(ls /t/top/old-state | tr "\n" " ")$(wc -l < /t/out)"
  echo "d-renamed-line $(grep "looks like" /t/out)"
  fresh; rec installed; mv $S "/t/top/a$(printf "\nb")"; INST=0; DB=1; r="$(decide)"
  echo "d-renamed-odd $r $(wc -l < /t/out) $(grep -c "^\[clouve-start\] /t/top/\$.a\\\\nb. looks like" /t/out)"
  fresh; rec installed; mv $S /t/top/old-state; INST=1; DB=0; echo "d-renamed-gone $(decide) $(grep -c "looks like" /t/out)"
  fresh; mkdir -m 700 /t/top/lost+found; mkdir -m 755 /t/top/clouve; : > /t/top/config; INST=0; DB=1
  echo "d-legacy-quiet $(decide) $(grep -c "looks like" /t/out)"

  # GATE_BEFORE_RECORD (D503-920): the image'"'"'s check runs on a site with no record, after S'"'"'s check and right
  # before S/installed, and only its status 0 records. hookfn logs, in /t/hook, what S was when it ran.
  hookfn() { printf "%s|%s\n" "$(stat -c %U:%a $S 2>/dev/null || echo no-s)" "$(ls $S 2>/dev/null | tr "\n" " ")" >> /t/hook
    [ "$HOOK" != stop ] && return "$HOOK"
    _gate_stop_log "a check stopped it" "$(_gate_stop_since)" "" "2.0" ""; return 3; }
  hk() { local r; : > /t/hook; GATE_BEFORE_RECORD=hookfn; r="$(decide)"; GATE_BEFORE_RECORD=
    echo "$r $(wc -l < /t/hook) $(ls -A $S 2>/dev/null | tr "\n" " ")| $(head -n 1 /t/hook)"; }
  fresh; : > /t/top/config; INST=0; DB=1; HOOK=0; echo "h-ok $(hk)"
  fresh; : > /t/top/config; INST=0; DB=1; HOOK=1; echo "h-fail $(hk) $(wc -l < /t/out) $(wc -l < /t/err)"
  fresh; : > /t/top/config; INST=0; DB=1; HOOK=2; echo "h-other $(hk)"
  fresh; : > /t/top/config; INST=0; DB=1; HOOK=3; echo "h-three $(hk)"
  fresh; : > /t/top/config; mkdir $S; : > $S/installing; chown -R www-data $S; INST=0; DB=1; HOOK=0
  echo "h-forged $(hk) $(aside)"
  fresh; : > /t/top/config; mkdir $S; : > $S/installing; chown -R www-data $S; INST=0; DB=1; HOOK=stop
  echo "h-forged-stop $(hk) $(aside) $(stat -c %U:%a $S $S/needs-attention | tr "\n" " ")$(grep -c "^\[clouve-start\] STOPPED sample: a check stopped it$" /t/out)"
  fresh; rec installed; INST=0; DB=1; HOOK=1; echo "h-recorded $(hk)"
  fresh; rec installed; INST=1; DB=0; HOOK=1; echo "h-recorded-stop $(hk)"
  fresh; rec installing; INST=1; DB=1; HOOK=1; echo "h-redo $(hk)"
  fresh; INST=1; DB=0; HOOK=1; echo "h-install $(hk)"
  fresh; : > /t/top/config; INST=1; DB=0; HOOK=1; echo "h-stop $(hk)"
  fresh; : > /t/top/config; INST=0; DB=1; GATE_BEFORE_RECORD=no_such_check; r="$(decide)"; GATE_BEFORE_RECORD=
  echo "h-missing $r $(ls -A $S 2>/dev/null | wc -l) $(grep -c "^\[clouve-start\] ERROR: the check that runs before Sample is recorded as installed (no_such_check) isn.t in this image, so the start ends here. Nothing was changed.$" /t/err)"
  echo "h-env $(GATE_BEFORE_RECORD=hookfn bash -c ". /gate.sh; printf \"[%s]\" \"\$GATE_BEFORE_RECORD\"")"

  # the password check
  # (D503-665: with no password, a stop with its line and its note; S and the note are the only things written)
  fresh; unset SAMPLE_PASSWORD; gate_password_check SAMPLE_PASSWORD "" 2.0 > /t/out; r=$?
  echo "pw-unset $r $(ls -A /t/top | tr "\n" " ")$(ls -A $S | tr "\n" " ")$(stat -c %u:%a $S $S/needs-attention | tr "\n" " ")$(ls -A /t/data | wc -l)"
  echo "pw-line $(cat /t/out)"
  echo "pw-note $(cut -d= -f1 $S/needs-attention | tr "\n" " ")| $(grep -E "^(from|to|kind|last_good)=" $S/needs-attention | tr "\n" " ")$(sed -n "s/^since=//p" $S/needs-attention | grep -cE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")"
  echo "pw-reason $(sed -n "s/^reason=//p" $S/needs-attention)"
  printf "reason=x\nsince=2026-01-02T03:04:05Z\nfrom=\nto=\nkind=repair\nlast_good=\n" > $S/needs-attention
  SAMPLE_PASSWORD=""; gate_password_check SAMPLE_PASSWORD "" 2.0 > /t/out; r=$?
  echo "pw-empty $r $(wc -l < /t/out) $(grep -c "^since=2026-01-02T03:04:05Z$" $S/needs-attention)"
  fresh; mkdir -p /t/top/.clouve-state; chmod 700 $S; printf 2026-01-01T00:00:00Z > $S/last-good; : > $S/installing
  gate_password_check SAMPLE_PASSWORD "" 2.0 > /t/out; echo "pw-redo $? $(grep -E "^last_good=" $S/needs-attention) $(ls -A $S | tr "\n" " ")"
  fresh; SAMPLE_PASSWORD=x; gate_password_check SAMPLE_PASSWORD "" 2.0 > /t/out; echo "pw-set $? $(wc -l < /t/out) $(ls -A /t/top | wc -l)"

  # the redo line
  fresh; rec installing; echo "redo-line $(gate_redo_line)" | sed -E "s/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} UTC/<t>/"
  fresh; echo "redo-line-no-time $(gate_redo_line)"
  echo "redo-waiting $(gate_redo_waiting 3 180)"
  r="$(gate_redo_failed "the sample tables couldn'"'"'t all be removed" 2>&1 >/dev/null)"; echo "redo-failed $r"
  echo "redo-failed-stdout $(gate_redo_failed x 2>/dev/null | wc -c)"

  # the stop: the line and the note
  fresh; gate_stop 1.0 2.0 > /t/out; r=$?
  echo "stop $r $(stat -c %u:%a $S) $(stat -c %u:%a $S/needs-attention) $(cut -d= -f1 $S/needs-attention | tr "\n" " ")"
  sed -E "s/[0-9]{4}-[0-9]{2}-[0-9]{2}/<d>/g" /t/out > /t/stop-line
  echo "stop-line $(cat /t/stop-line)"
  echo "stop-reason $(grep "^reason=" $S/needs-attention | sed -E "s/[0-9]{4}-[0-9]{2}-[0-9]{2}/<d>/g")"
  echo "stop-lines $(wc -l < /t/out)"
  echo "stop-note $(grep -E "^(from|to|kind|last_good)=" $S/needs-attention | tr "\n" " ")$(sed -n "s/^since=//p" $S/needs-attention | grep -cE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")"
  printf "reason=x\nsince=2026-01-02T03:04:05Z\nfrom=\nto=\nkind=repair\nlast_good=\n" > $S/needs-attention
  printf 2026-01-01T00:00:00Z > $S/last-good
  gate_stop "" 2.0 > /t/out
  echo "stop-again $(grep -E "^(since|last_good)=" $S/needs-attention | tr "\n" " ")$(grep -c "from before 2026-01-02, or, if the site stops the same way on that one, from before 2026-01-01\. What changed on the site after that backup is lost\.$" /t/out)"
  fresh; GATE_REPAIR=yes gate_stop 1.0 2.0 > /t/out; echo "stop-repair-line $(cat /t/out)"
  echo "stop-repair-reason $(grep "^reason=" $S/needs-attention)"
  fresh; GATE_REPAIR=first gate_stop 1.0 2.0 > /t/out; echo "stop-first-line $(cat /t/out)"
  echo "stop-first-reason $(grep "^reason=" $S/needs-attention)"
  fresh; mkdir -m 700 $S; chown www-data $S; gate_stop "" "" > /t/out 2>&1; echo "stop-bad-s $(ls -A $S | wc -l) $(grep -c "couldn.t be written" /t/out)"
  fresh; mkdir -m 700 $S; ln -s /t/outside/n $S/needs-attention; gate_stop "" "" > /dev/null 2>&1
  echo "stop-link $([ -L $S/needs-attention ] && echo link || echo file) $([ -e /t/outside/n ] && echo written || echo untouched)"
  # clearing the note
  fresh; gate_stop "" "" > /dev/null; gate_clear_note; echo "clear $? $(ls -A $S | wc -l)"
  fresh; gate_clear_note; echo "clear-none $? $([ -e $S ] && echo s || echo no-s)"

  # the wait
  # gone PID: ended once PID is gone, still-waiting when it is there after 60 s. That is no bound on how soon (load
  # moves that, F-19 and F-20): a trap that waited for gate_wait'"'"'s sleep would come only after an hour
  gone() { local i; for i in $(seq 120); do kill -0 "$1" 2>/dev/null || { echo ended; return; }; sleep 0.5; done; echo still-waiting; }
  fresh; ( gate_wait sh -c "sleep 1; echo ran > /t/ran; sleep 300" ) & w=$!
  sleep 3; kill -TERM $w; e="$(gone $w)"
  if [ "$e" = ended ]; then wait $w; r=$?; else kill -KILL $w; wait $w; r=killed; fi
  echo "wait $r $e $(cat /t/ran 2>/dev/null) $(cat /t/standin 2>/dev/null || echo no-standin)"
  # SIGWINCH, the Moodle and Gibbon images'"'"' stop signal (php'"'"'s Apache image), ends it as SIGTERM does
  # (a gate_wait that ignores it would wait for good: after 60 s it gets SIGKILL, and the line says still-waiting; not
  # SIGTERM, which a gate_wait that sleeps in the foreground would take only after its hour)
  fresh; ( gate_wait ) & w=$!
  sleep 2; kill -WINCH $w; e="$(gone $w)"
  if [ "$e" = ended ]; then wait $w; r=$?; else kill -KILL $w; wait $w; r=still-waiting; fi
  echo "wait-winch $r $e"
  # with the stand-in sourced, gate_wait starts its stopped page first
  standin_start() { echo "standin $1 $(cat /t/ran 2>/dev/null || echo before-cmd)" > /t/standin; }
  # (as above: still-waiting after 60 s gets SIGKILL, so a gate_wait that holds TERM can'"'"'t hang the test)
  fresh; ( gate_wait sh -c "sleep 1; echo ran > /t/ran; sleep 300" ) & w=$!
  sleep 3; kill -TERM $w; e="$(gone $w)"
  if [ "$e" = ended ]; then wait $w; r=$?; else kill -KILL $w; wait $w; r=still-waiting; fi
  echo "wait-standin $r $(cat /t/standin 2>/dev/null)"
  unset -f standin_start
' 2>&1)"
line() { grep -m1 "^$1 " <<< "$out" | cut -d' ' -f2-; }
if ! grep -q '^wait ' <<< "$out"; then
  fail "the library's cases ran to the end"; printf '%s\n' "$out" | tail -n 20 | sed 's/^/    | /'
fi
assert_eq "no S: nothing to check, nothing made, nothing logged" "0 0 0" "$(line vet-absent)"
assert_eq "S root's, mode 700: kept, nothing logged" "0 0:700 0" "$(line vet-root700)"
assert_eq "S a link: moved aside (the link itself), never read, its target untouched, one warning" \
  "0 1 gone 1 installed 1" "$(line vet-link)"
assert_eq "S www-data's: moved aside, never read" "0 1 gone 1" "$(line vet-wwwdata)"
assert_eq "S root's with mode 755: moved aside, never read" "0 1 gone 1" "$(line vet-mode755)"
assert_eq "a file at S's name: moved aside" "0 gone 1" "$(line vet-file)"
assert_eq "no record on a new volume" "1" "$(line has-none)"
assert_eq "gate_set makes S root's (700) and writes root's file (600) with a UTC time" "0 0:700 0:600 time" "$(line set)"
assert_eq "... gate_has finds it" "0" "$(line has-set)"
assert_eq "... gate_time reads it back" "yes" "$(line time-same)"
assert_eq "writing installed removes installing" "0 installed 0:600" "$(line set-installed)"
assert_eq "a link in S never counts" "1" "$(line has-link)"
assert_eq "gate_time gives nothing but a time" "[]" "$(line time-junk)"
assert_eq "gate_set replaces a link in S, never writes through it" "0 file untouched" "$(line set-over-link)"
assert_eq "new: bare volumes" "0" "$(line new-bare)"
assert_eq "new: lost+found of root's on each, and S on the main one" "0" "$(line new-lf-s)"
assert_eq "not new: S's name on another volume" "1" "$(line new-s-elsewhere)"
assert_eq "not new: a hidden entry" "1" "$(line new-hidden)"
assert_eq "not new: a file on another volume" "1" "$(line new-data)"
assert_eq "not new: a lost+found of www-data's" "1" "$(line new-lf-wwwdata)"
assert_eq "not new: a lost+found that is a link" "1" "$(line new-lf-link)"
assert_eq "not new: a volume path that is a link" "1" "$(line new-volume-link)"
# decide's lines: status, decision, whether the volumes changed, how often the database check was asked
assert_eq "14.2 row 1, installed and found installed: installed; writes only last-good" \
  "0 installed changed 0 installed last-good time" "$(line d-installed-ok)"
assert_eq "... a later start logs nothing" "0 installed changed 0 0" "$(line d-installed-ok-again)"
assert_eq "row 1, installed but the own test finds none: stop, nothing written" "0 stop same 0" "$(line d-installed-not)"
assert_eq "row 1 with a database that can't be read: the start ends with one line, nothing written" \
  "1 none same 0 1" "$(line d-installed-unread)"
assert_eq "row 2, installing and no installed: redo, nothing written yet" "0 redo same 0" "$(line d-redo)"
assert_eq "... whatever the own test says" "0 redo same 0" "$(line d-redo-own-test-yes)"
assert_eq "... and when the database can't be read" "0 redo same 0" "$(line d-redo-unread)"
assert_eq "row 3, no record and the own test finds the site installed (a site from before 5.0.3): installed, and \
recorded with one line" "0 installed changed 0 installed last-good 1" "$(line d-legacy)"
assert_eq "row 3, new volumes and no tables: install, and nothing written (not even S)" "0 install same 1 no-s" \
  "$(line d-new)"
assert_eq "... lost+found of root's counts as new" "0 install same 1" "$(line d-new-lf)"
assert_eq "row 3, new volumes but the site's tables: stop" "0 stop same 1" "$(line d-new-tables)"
assert_eq "row 3, new volumes and a database that can't be read: the start ends with one line" "1 none same 1 1" \
  "$(line d-new-unread)"
assert_eq "row 3, something on the main volume: stop, the database not asked" "0 stop same 0" "$(line d-content)"
assert_eq "row 3, something on another volume: stop" "0 stop same 0" "$(line d-content-data)"
assert_eq "row 3, own test can't read the database: the start ends" "1 none same 0" "$(line d-unread)"
assert_eq "a forged S of www-data's with installing, root's renamed away: moved aside, and the renamed folders are \
content (15.3): stop" "0 stop changed 0 1" "$(line d-forged)"
assert_eq "a forged S on otherwise new volumes: moved aside, and the moved folder is content: stop" \
  "0 stop changed 0 1" "$(line d-forged-new)"
assert_eq "both installed and installing, own test finds the site: installed, installing removed, last-good written" \
  "0 installed changed 0 installed last-good " "$(line d-both-yes)"
assert_eq "both installed and installing, own test finds none: stop, never a redo, nothing written" \
  "0 stop same 0 installed installing " "$(line d-both-no)"
assert_eq "a dangling link at S's name: moved aside, with one warning" "0 gone 1 1" "$(line vet-dangling)"
assert_eq "... then decided as no record: installed, with a new S of root's (700)" \
  "0 installed changed 0 directory:0:700 1 0" "$(line d-dangling)"
assert_eq "no password (unset): status 1, and the only thing written is S (root's, 700) with the note (root's, 600) (D503-665)" \
  "1 .clouve-state needs-attention 0:700 0:600 0" "$(line pw-unset)"
PW_WORDS="SAMPLE_PASSWORD is empty, so Sample isn't installed. The first install sets the admin's password from it, and \
there is no default. Nothing was changed."
assert_eq "... its line" "[clouve-start] STOPPED sample: $PW_WORDS" "$(line pw-line)"
assert_eq "... the note: six keys in order; from empty, to the image's, kind=password (D503-910), no last_good, since a UTC time" \
  "reason since from to kind last_good | from= to=2.0 kind=password last_good= 1" "$(line pw-note)"
assert_eq "... the note's reason is the line's" "$PW_WORDS" "$(line pw-reason)"
assert_eq "an empty password: status 1, one line, since kept from an earlier note" "1 1 1" "$(line pw-empty)"
assert_eq "a redo with no password: the note has the record's last-good, and installing stays" \
  "1 last_good=2026-01-01T00:00:00Z installing last-good needs-attention " "$(line pw-redo)"
assert_eq "a password: status 0, nothing logged, nothing written" "0 0 0" "$(line pw-set)"
assert_eq "the redo's first line (WORDS 36), with the time the cut install began" "[clouve-start] Sample's first \
install on this volume was cut off on <t>, so it is done again from the start: the cut install's tables and files are \
removed first." "$(line redo-line)"
assert_eq "... without a time when installing holds none" "[clouve-start] Sample's first install on this volume was \
cut off, so it is done again from the start: the cut install's tables and files are removed first." \
  "$(line redo-line-no-time)"
assert_eq "the redo's wait line (WORDS 36)" "[clouve-start] waiting up to 180 s for the cut install's database \
statements to end (3 still running)" "$(line redo-waiting)"
assert_eq "the redo's failure line (WORDS 36), on standard error" "[clouve-start] Sample's first install can't be done \
again yet: the sample tables couldn't all be removed. Nothing else was changed, and the next start tries again." \
  "$(line redo-failed)"
assert_eq "... and nothing on standard output" "0" "$(line redo-failed-stdout)"
assert_eq "S renamed on a site still installed (d6 m2): installed, a new S, the old one untouched, two lines" \
  "0 installed changed 0 installed last-good installed last-good 2" "$(line d-renamed)"
assert_eq "... the warning names the renamed folder (WORDS 37)" "[clouve-start] /t/top/old-state looks like Sample's \
state folder under another name. It isn't read; a new one was made at /t/top/.clouve-state. Support can remove the \
old one." "$(line d-renamed-line)"
assert_eq "... a name with a line break stays on one line, quoted" "0 installed changed 0 2 1" "$(line d-renamed-odd)"
assert_eq "S renamed and the fact gone: stop, no warning" "0 stop same 0 0" "$(line d-renamed-gone)"
assert_eq "a site from before 5.0.3 with lost+found and a folder of root's that isn't 700: no warning" \
  "0 installed changed 0 0" "$(line d-legacy-quiet)"
echo "GATE_BEFORE_RECORD, the image's check before a site with no record is recorded (D503-920)"
assert_eq "a check that returns 0: run once, after S's check (no S yet), then the site is recorded" \
  "0 installed changed 0 1 installed last-good | no-s|" "$(line h-ok)"
assert_eq "a check that returns 1: status 1, no decision, nothing written, no record (its own ERROR line is the only line)" \
  "1 none same 0 1 | no-s| 0 0" "$(line h-fail)"
assert_eq "... any status but 0 and 3 is the same: status 1, no record" "1 none same 0 1 | no-s|" "$(line h-other)"
assert_eq "a check that stopped the start (3): status 3 for the caller to wait, no record" "3 none same 0 1 | no-s|" \
  "$(line h-three)"
assert_eq "a forged S (www-data's, with installing) is moved aside before the check runs, then the site is recorded" \
  "0 installed changed 0 1 installed last-good | no-s| 1" "$(line h-forged)"
assert_eq "... a check that stops there writes its STOPPED line and note in a new S of root's, 700 and 600 (D503-923)" \
  "3 none changed 0 1 needs-attention | no-s| 1 root:700 root:600 1" "$(line h-forged-stop)"
assert_eq "the check doesn't run on a recorded site, a redo, a first install or a stop" \
  "0 installed changed 0 0 installed last-good | |0 stop same 0 0 installed | |0 redo same 0 0 installing | |0 install same 1 0 | |0 stop same 0 0 | " \
  "$(line h-recorded)|$(line h-recorded-stop)|$(line h-redo)|$(line h-install)|$(line h-stop)"
assert_eq "a name that isn't a function: status 1, no record, one ERROR line" "1 none same 0 0 1" "$(line h-missing)"
assert_eq "the container's environment can't set it: sourcing the library clears it" "[]" "$(line h-env)"
assert_eq "the stop's note: S root's (700), the note root's (600), six keys in order" \
  "0 0:700 0:600 reason since from to kind last_good " "$(line stop)"
assert_eq "... from, to, kind=repair, no last_good yet, since a UTC time" "from=1.0 to=2.0 kind=repair last_good= 1" \
  "$(line stop-note)"
STOP_WORDS="the sample marker is gone, but this volume already holds a site, so it isn't installed again. An install \
would run the site's own files with the owner's password. Nothing was changed. Clouve support restores the deployment \
from its newest backup from before <d>, or an older one if the site stops the same way on that one. What changed on \
the site after that backup is lost."
assert_eq "the stop's one line: WORDS 25 with the backup sentence, no last-good" "[clouve-start] STOPPED sample: \
$STOP_WORDS" "$(line stop-line)"
assert_eq "... the only line" "1" "$(line stop-lines)"
assert_eq "... and the note's reason is the same words" "reason=$STOP_WORDS" "$(line stop-reason)"
assert_eq "an earlier note's since is kept, and last-good names the older backup" \
  "since=2026-01-02T03:04:05Z last_good=2026-01-01T00:00:00Z 1" "$(line stop-again)"
REPAIR_WORDS="the sample marker is gone, but this volume already holds a site, so it isn't installed again. An install \
would run the site's own files with the owner's password. Nothing was changed. Clouve support puts the missing piece \
back from the image, which keeps everything on the site."
assert_eq "GATE_REPAIR=yes: the stop's line ends with the repair (d6 m4, WORDS 25)" "[clouve-start] STOPPED sample: \
$REPAIR_WORDS" "$(line stop-repair-line)"
assert_eq "... and so does the note's reason" "reason=$REPAIR_WORDS" "$(line stop-repair-reason)"
FIRST_WORDS="the sample marker is gone, but this volume already holds a site, so it isn't installed again. An install \
would run the site's own files with the owner's password. Nothing was changed. There's no record that this site's first \
install finished, so it may have been cut off before 5.0.3. If the site never served, Clouve support installs it again, \
and nothing is lost (the README's steps for a first install that was stopped part way). If it did serve, Clouve support \
restores it from a backup."
assert_eq "GATE_REPAIR=first: the stop's line ends with the README's steps for a first install cut before 5.0.3, not \
the repair (RV-MKT1 r8 m3, WORDS 25)" "[clouve-start] STOPPED sample: $FIRST_WORDS" "$(line stop-first-line)"
assert_eq "... and so does the note's reason" "reason=$FIRST_WORDS" "$(line stop-first-reason)"
assert_eq "S not root's: the note isn't written, and the start says so" "0 1" "$(line stop-bad-s)"
assert_eq "a link at the note's name: replaced, never written through" "file untouched" "$(line stop-link)"
assert_eq "gate_clear_note removes the note" "0 0" "$(line clear)"
assert_eq "... and makes nothing when there is none" "0 no-s" "$(line clear-none)"
assert_eq "gate_wait starts its command detached and ends on TERM, status 0; no stand-in without standin.sh" \
  "0 ended ran no-standin" "$(line wait)"
assert_eq "... and on SIGWINCH, the Moodle and Gibbon images' stop signal (php's Apache image), as on SIGTERM" "0 ended" \
  "$(line wait-winch)"
assert_eq "with standin.sh sourced, gate_wait starts the stopped page before its command (d6 m3), and ends on TERM" \
  "0 standin stopped before-cmd" "$(line wait-standin)"

# ---------------------------------------------------------------------------------------------------------------------
# Which stream each line takes once the entrypoint has started the signal writer (D503-570): a container whose PID 1
# is a bash that sources the library and runs signal_start first, as the entrypoints do, then a stop on a forged
# record folder (a dangling link at S: the warning), a site recorded as installed (the record's line), the password
# check, the redo's line, a stop (gate_stop) and a plain echo.
echo "which stream each line takes, with the signal writer (D503-570), as root in $IMAGE"
STREAM_RUN="apps-gate-limit-$$-streams"
trap 'docker rm -f "$STREAM_RUN" > /dev/null 2>&1' EXIT
# shellcheck disable=SC2016  # runs in the container
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$STREAM_RUN" --network none -v "$LIB:/gate.sh:ro" \
  -v "$SIG:/clouve-signal.sh:ro" --entrypoint bash "$IMAGE" -c '
  set -u
  . /gate.sh
  signal_start
  GATE_APP=sample; GATE_TITLE=Sample; GATE_TOP=/t/top; GATE_VOLUMES=(/t/top)
  GATE_GONE="the sample marker is gone"
  gate_app_installed() { return 0; }
  gate_db_empty() { return 1; }
  mkdir -p /t/top; : > /t/top/config; ln -s /t/nowhere /t/top/.clouve-state
  gate_decide || true
  unset SAMPLE_PASSWORD; gate_password_check SAMPLE_PASSWORD || true
  gate_redo_line
  gate_stop "" "" || true
  echo "a plain echo"
  echo done-streams
  exec sleep 300' > /dev/null
for _ in $(seq 1 30); do
  # docker logs: read again until the line is there
  log="$(docker logs "$STREAM_RUN" 2>&1)"
  if grep -qx done-streams <<< "$log"; then break; fi
  sleep 1
done
if docker_log_caught_up "$STREAM_RUN" "" 30; then pass "the container's log caught up, its stdout mark through the writer"
else fail "the container's log caught up, its stdout mark through the writer"; fi
# docker logs: each stream alone, after docker_log_caught_up's read
sout="$(docker logs "$STREAM_RUN" 2> /dev/null | docker_log_unmark)"
# docker logs: the same for stderr
serr="$(docker logs "$STREAM_RUN" 2>&1 > /dev/null | docker_log_unmark)"
assert_eq "stdout holds the two STOPPED lines, the password check's and the stop's, and nothing else" \
  "[clouve-start] STOPPED sample: SAMPLE_PASSWORD is empty|[clouve-start] STOPPED sample: the sample marker is gone" \
  "$(sed -E 's/^(\[clouve-start\] STOPPED sample: (SAMPLE_PASSWORD is empty|the sample marker is gone)).*/\1/' <<< "$sout" |
    tr '\n' '|' | sed 's/|$//')"
assert_eq "stderr holds every other line: the warning, the record's line, the redo's line and a plain echo, and no STOPPED line" \
  "1 1 1 1 0" "$(grep -c '^\[clouve-start\] WARNING: ' <<< "$serr") $(grep -c '^\[clouve-start\] Recorded that Sample is installed' <<< "$serr") $(grep -c "^\[clouve-start\] Sample's first install on this volume was cut off" <<< "$serr") $(grep -cx 'a plain echo' <<< "$serr") $(grep -c 'STOPPED' <<< "$serr")"
if r="$(stdout_check "$STREAM_RUN")"; then pass "only the signal writer holds the container's stdout (stdout-check)"
else fail "only the signal writer holds the container's stdout (stdout-check)"; printf '%s\n' "$r"; fi
docker rm -f "$STREAM_RUN" > /dev/null 2>&1

# ---------------------------------------------------------------------------------------------------------------------
# The set-up's limit (D503-381): each case is its own container whose PID 1 is a bash that sources the library, as an
# entrypoint is (Moodle's, Gibbon's and ownCloud's are PID 1; a PID 1 gets a signal only through a trap it set), and
# starts the signal writer first, as the entrypoints do (D503-570), but over-plain, which runs as an entrypoint before
# the writer. The limit is 2 s; the case's set-up then hangs: a child with a child of its own (it first writes half a
# line with no newline, as a step cut mid-line would; with no writer the STOPPED line must still start a line of its
# own, D503-573), a loop in the entrypoint itself, a child that ignores SIGTERM, or a hang after an exec into another
# shell, which sets the traps again (gate_limit_arm) or doesn't. Two cases force the orders in which the USR1 trap
# can't make the stop (D503-940): lost, where SIGUSR1 never arrives, so the step's end is all the shell sees; and
# swept, where the trap starts at once (the shell is in `wait`, as Gibbon's and ownCloud's in_bg is) and any program it
# starts while the watchdog lives is slow enough to be ended with the rest. late-end: the limit passes as the set-up
# ends. own-exit: a step fails by itself, with an earlier start's mark in the container's files. The set-up page and the
# stopped page are stand-ins that write down their calls.
echo "the set-up's limit (D503-381), as root in $IMAGE, each case its own PID 1"
LIMIT_DIR="$(mktemp -d)"
LIMIT_RUN="apps-gate-limit-$$"
trap 'docker rm -f $(docker ps -aq --filter "name=$LIMIT_RUN-") > /dev/null 2>&1; rm -rf -- "$LIMIT_DIR"' EXIT
cat > "$LIMIT_DIR/main.sh" <<'CASE'
#!/bin/bash
# The case's entrypoint: main.sh MODE
set -e
. /gate.sh
. /c/standin.sh
# The signal writer first, as the entrypoints start it (D503-570); over-plain runs as an entrypoint before the writer
if [ "$1" != over-plain ]; then signal_start; fi
case "$1" in
  lost) kill() { if [ "$1" = -USR1 ]; then return 0; fi; builtin kill "$@"; } ;;
  swept) rm() { if [ -n "${GATE_LIMIT_PID:-}" ] && [ -e "/proc/$GATE_LIMIT_PID" ]; then command sleep 3 || return; fi; command rm "$@"; } ;;
esac
GATE_APP=sample; GATE_TITLE=Sample; GATE_TOP=/t/top; GATE_VOLUMES=(/t/top)
STANDIN_APP=sample; STANDIN_TITLE=Sample; STANDIN_PORT=8080
mkdir -p /t/top
case "$1" in
  over | over-installed | over-plain | loop | stubborn | lost | swept)
    gate_set installing
    if [ "$1" = over-installed ]; then gate_set installed; fi
    gate_limit_start 2 2.0 sh -c 'echo ran > /t/cmd'
    echo "watchdog $GATE_LIMIT_PID"
    case "$1" in
      loop) while :; do sleep 1; done ;;
      swept) sleep 300 & wait $! ;;
      stubborn) bash -c 'trap "" TERM; while :; do sleep 1; done' ;;
      *) bash -c 'printf "half a line"; sleep 300 & sleep 300' ;;  # a step cut mid-line (D503-573)
    esac
    echo went-on
    ;;
  exec | exec-noarm)
    gate_set installing
    gate_limit_start 2 2.0
    echo "watchdog $GATE_LIMIT_PID"
    exec bash /c/stage2.sh "$1"
    ;;
  late-end)
    # The limit passes and the set-up ends at the same moment: the watchdog's mark is there, its SIGUSR1 isn't yet
    gate_set installing
    kill() { if [ "$1" = -USR1 ]; then return 0; fi; builtin kill "$@"; }
    gate_limit_start 2 2.0
    echo "watchdog $GATE_LIMIT_PID"
    until [ -e /run/clouve-gate/over ] || [ "$SECONDS" -ge 4 ]; do :; done
    gate_limit_end
    echo went-on
    ;;
  own-exit)
    gate_set installing
    mkdir -m 700 /run/clouve-gate
    : > /run/clouve-gate/over
    gate_limit_start 30 2.0
    echo "own-exit $([ -e /run/clouve-gate/over ] && echo mark || echo none)"
    sh -c 'exit 7'
    echo went-on
    ;;
  end)
    gate_set installing
    gate_limit_start 3 2.0
    w=$GATE_LIMIT_PID
    f="$([ -f /run/clouve-gate/limit ] && echo file || echo none) $(stat -c %u:%a /run/clouve-gate)"
    sleep 1
    gate_limit_end
    echo "end $f $([ -e "/proc/$w" ] && echo watchdog || echo gone) $([ -e /run/clouve-gate/limit ] && echo file || echo none) [$(trap -p USR1 EXIT)]"
    sleep 5
    echo went-on
    ;;
  misc)
    for v in "" 45 86400 abc 10 86401 0045 " 45"; do
      r="$(CLOUVE_INSTALL_LIMIT_SECONDS="$v" _gate_limit_seconds 3600 2> /t/w)"
      echo "seconds[$v] $r $(wc -l < /t/w)"
    done
    echo "warning $(CLOUVE_INSTALL_LIMIT_SECONDS=abc _gate_limit_seconds 3600 2>&1 > /dev/null)"
    echo "durations $(_gate_duration 3600) / $(_gate_duration 60) / $(_gate_duration 45) / $(_gate_duration 90)"
    gate_limit_end; echo "end-none $? [$(trap -p USR1 EXIT)]"
    mkdir -m 700 /run/clouve-gate
    printf 'declare -g -- GATE_LIMIT_PID="1"\ndeclare -g -- GATE_APP="forged"\n' > /run/clouve-gate/limit
    gate_limit_arm; echo "arm-stale $? [$(trap -p USR1 EXIT)] $GATE_APP"
    sleep 30 & printf 'declare -g -- GATE_LIMIT_PID="%s"\ndeclare -g -- GATE_APP="forged"\n' "$!" > /run/clouve-gate/limit
    chmod 755 /run/clouve-gate
    gate_limit_arm; echo "arm-dir-755 $? [$(trap -p USR1 EXIT)] $GATE_APP"
    ;;
esac
CASE
cat > "$LIMIT_DIR/stage2.sh" <<'CASE'
#!/bin/bash
# What main.sh execs into: an app's own start (set -eo pipefail, as ownCloud's), which sets the trap again (exec) or
# doesn't (exec-noarm), then hangs in a child.
set -eo pipefail
. /gate.sh
. /c/standin.sh
if [ "$1" = exec ]; then gate_limit_arm; fi
echo "stage2 [$(trap -p USR1)$(trap -p EXIT)] ${GATE_APP:-none} ${GATE_LIMIT:-none} ${STANDIN_TITLE:-none}"
sleep 300
echo went-on
CASE
cat > "$LIMIT_DIR/standin.sh" <<'CASE'
# The stand-in's stand-in: writes down its calls, and the stopped page's settings (the wait's new shell gets them)
STANDIN_HOME=/c
standin_start() { echo "start $1 ${STANDIN_TITLE:-none}" >> /t/standin; }
standin_stop() { echo "stop" >> /t/standin; }
CASE
limit_case() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$LIMIT_RUN-$1" --network none \
    -v "$LIB:/gate.sh:ro" -v "$SIG:/clouve-signal.sh:ro" -v "$LIMIT_DIR:/c:ro" --entrypoint bash "$IMAGE" /c/main.sh "$1" \
    > /dev/null
}
# limit_wait CASE SECONDS: until the case's log has a STOPPED line or the container ends; prints stopped <s>,
# exited <code> <s> (seconds since the container started) or timeout.
limit_wait() {
  local s=$SECONDS t0 at
  t0="$(date -d "$(docker inspect -f '{{.State.StartedAt}}' "$LIMIT_RUN-$1")" +%s)"
  while ((SECONDS - s < $2)); do
    # docker logs: read again until the line is there
    at="$(docker logs --timestamps "$LIMIT_RUN-$1" 2>&1 | grep -m1 -E '^[^ ]+ \[clouve-start\] STOPPED ' | cut -d' ' -f1)"
    if [ -n "$at" ]; then sleep 2; echo "stopped $(($(date -d "$at" +%s) - t0))"; return; fi
    if [ "$(docker inspect -f '{{.State.Running}}' "$LIMIT_RUN-$1" 2> /dev/null)" != true ]; then
      at="$(docker inspect -f '{{.State.FinishedAt}}' "$LIMIT_RUN-$1")"
      echo "exited $(docker inspect -f '{{.State.ExitCode}}' "$LIMIT_RUN-$1") $(($(date -d "$at" +%s) - t0))"; return
    fi
    sleep 1
  done
  echo timeout
}
# limit_state CASE: what is left in the stopped container: sleep 300s, the watchdog, the settings file, the stand-in's
# calls, the stop's command, S's files and the note's keys
limit_state() {
  local w
  # docker logs: the watchdog's line, printed when the set-up began
  w="$(docker logs "$LIMIT_RUN-$1" 2>&1 | sed -n 's/^watchdog //p')"
  # shellcheck disable=SC2016  # runs in the container
  docker exec "$LIMIT_RUN-$1" bash -c '
    n=0; for f in /proc/[0-9]*/cmdline; do [ "$(tr "\0" " " < "$f" 2> /dev/null)" = "sleep 300 " ] && n=$((n + 1)); done
    echo "sleeps $n"
    echo "watchdog $([ -n "$1" ] && [ -e "/proc/$1" ] && echo alive || echo gone)"
    echo "settings $([ -e /run/clouve-gate/limit ] || [ -e /run/clouve-gate/over ] && echo there || echo gone)"
    echo "writers $(. /clouve-signal.sh; signal_writer_pids | wc -l)"
    echo "standin $(tr "\n" " " < /t/standin 2> /dev/null)"
    echo "cmd $(cat /t/cmd 2> /dev/null)"
    echo "s $(ls /t/top/.clouve-state | tr "\n" " ")"
    echo "note $(sed "s/=.*//" /t/top/.clouve-state/needs-attention | tr "\n" " ")$(stat -c %u:%a /t/top/.clouve-state/needs-attention)"
    grep -E "^(reason|from|to|kind)=" /t/top/.clouve-state/needs-attention' _ "$w" 2>&1
}
for c in over over-installed over-plain loop stubborn lost swept late-end exec exec-noarm own-exit end misc; do limit_case "$c"; done
OVER_WORDS="Sample's first install didn't finish within 2 seconds, so it was stopped and nothing more was changed. The \
site hasn't served yet, so nothing is lost: Clouve support starts the container again, and the next start installs \
Sample again from the start."
INSTALLED_WORDS="Sample's first install finished, but the start didn't reach Sample within 2 seconds, so it was stopped \
and nothing more was changed. Clouve support starts the container again, and the next start goes on with the installed \
site."
for c in over over-installed over-plain loop stubborn lost swept late-end exec; do
  w="$(limit_wait "$c" 40)"
  t="${w#stopped }"
  # 2 s, then the hung step's end and the stop's line. A child that ignores SIGTERM takes no longer: it gets SIGKILL
  max="${LIMIT_MAX:-14}"
  if [[ "$w" == stopped* ]] && ((t <= max)); then
    pass "$c: the set-up stops at its limit ($w s after the start, at most $max s)"
  else
    fail "$c: the set-up stops at its limit"; echo "       got: $w"; docker logs --tail 5 "$LIMIT_RUN-$c" 2>&1 | sed 's/^/    | /'
    continue
  fi
  whole_log "$LIMIT_RUN-$c"; log="$DOCKER_LOG"
  words="$OVER_WORDS"; [ "$c" != over-installed ] || words="$INSTALLED_WORDS"
  assert_eq "$c: ... with one STOPPED line (WORDS 38), the form D503-361's alert matches" \
    "[clouve-start] STOPPED sample: $words" "$(grep '^\[clouve-start\] STOPPED ' <<< "$log")"
  assert_eq "$c: ... and the start goes no further" "0" "$(grep -c '^went-on$' <<< "$log")"
  # docker logs: its stdout alone, after whole_log's read
  sout="$(docker logs "$LIMIT_RUN-$c" 2> /dev/null)"
  if [ "$c" = over-plain ]; then
    assert_eq "$c: ... with no writer started, the STOPPED line goes to the start's own stdout, as before the writer" \
      "1" "$(grep -c '^\[clouve-start\] STOPPED ' <<< "$sout")"
  else
    # docker logs: after whole_log's read
    assert_eq "$c: ... the STOPPED line reaches stdout through the writer, and no other line does (D503-570)" "1 1 0" \
      "$(grep -c '^\[clouve-start\] STOPPED ' <<< "$sout") $(docker_log_unmark <<< "$sout" | grep -c '') $(docker logs "$LIMIT_RUN-$c" 2>&1 > /dev/null | grep -c STOPPED)"
  fi
  if [ "$c" = over ] || [ "$c" = over-installed ]; then
    # With the writer, the STOPPED line is whole on stdout whatever the step left on stderr, where its half line runs
    # on into the next text there (bash's "Terminated")
    # docker logs: after whole_log's read
    assert_eq "$c: ... the step's half line stays on stderr, and none of it reaches stdout" "1 0" \
      "$(docker logs "$LIMIT_RUN-$c" 2>&1 > /dev/null | grep -c 'half a line') $(grep -c 'half a line' <<< "$sout")"
  fi
  if [ "$c" = over-plain ]; then
    assert_eq "$c: ... the STOPPED line starts a line of its own after the step's half line (D503-573)" "1 0" \
      "$(grep -cx 'half a line' <<< "$log") $(grep -c '.\[clouve-start\] STOPPED ' <<< "$log")"
  fi
  st="$(limit_state "$c")"
  if [ "$c" != over-plain ]; then
    assert_eq "$c: ... the limit's kill left the signal writer alone: one writer" "writers 1" "$(grep '^writers ' <<< "$st")"
    if r="$(stdout_check "$LIMIT_RUN-$c")"; then pass "$c: ... and only it holds the container's stdout (stdout-check)"
    else fail "$c: ... and only it holds the container's stdout (stdout-check)"; printf '%s\n' "$r"; fi
  fi
  assert_eq "$c: ... nothing the set-up ran is left, nor the watchdog, its settings or its mark" "sleeps 0|watchdog gone|settings gone" \
    "$(grep -E '^(sleeps|watchdog|settings) ' <<< "$st" | tr '\n' '|' | sed 's/|$//')"
  assert_eq "$c: ... the set-up page stops and the stopped page starts, with the stand-in's settings" \
    "standin stop start stopped Sample " "$(grep '^standin ' <<< "$st")"
  if [ "$c" = over ] || [ "$c" = loop ]; then
    assert_eq "$c: ... then the stop's command, detached" "cmd ran" "$(grep '^cmd' <<< "$st")"
  fi
  if [ "$c" = over-installed ]; then
    assert_eq "$c: ... S keeps the record" "s installed needs-attention " "$(grep '^s ' <<< "$st")"
  else
    assert_eq "$c: ... S keeps installing, so the next start redoes the install" "s installing needs-attention " \
      "$(grep '^s ' <<< "$st")"
  fi
  assert_eq "$c: ... and the note: its six keys, root's, mode 600; the line's reason, from empty, to the image's" \
    "note reason since from to kind last_good 0:600|reason=$words|from=|to=2.0|kind=repair" \
    "$(grep -E '^(note|reason|from|to|kind)' <<< "$st" | tr '\n' '|' | sed 's/|$//')"
  if [ "$c" = exec ]; then
    assert_eq "$c: ... after the exec, gate_limit_arm set the traps again with the settings gate_limit_start left" \
      "stage2 [trap -- '_gate_limit_over' SIGUSR1trap -- '_gate_limit_exit' EXIT] sample 2 Sample" "$(grep '^stage2 ' <<< "$log")"
  fi
  # docker stop sends php's Apache image's stop signal, SIGWINCH, as a stop of the Moodle or Gibbon image does. A wait
  # that ignored it would end only at docker's kill, 10 s later, with status 137, so the status tells the two apart.
  # How long docker stop takes says nothing here: at a load of 45 to 55 it took 5 to 10 s with status 0 (F-19)
  docker stop -t 10 "$LIMIT_RUN-$c" > /dev/null 2>&1
  assert_eq "$c: ... and it waits until it is asked to stop (SIGWINCH), then ends on it with status 0, not at docker's kill" \
    "0" "$(docker inspect -f '{{.State.ExitCode}}' "$LIMIT_RUN-$c")"
done
w="$(limit_wait own-exit 40)"
whole_log "$LIMIT_RUN-own-exit"; log="$DOCKER_LOG"
assert_eq "own-exit: a step that fails inside the limit ends the start with its own status, with no stop, whatever mark an earlier start left (D503-940)" \
  "exited 7|own-exit none|0" "${w% *}|$(grep '^own-exit' <<< "$log")|$(grep -cE 'STOPPED|went-on' <<< "$log")"
w="$(limit_wait exec-noarm 40)"
whole_log "$LIMIT_RUN-exec-noarm"; log="$DOCKER_LOG"
# the exec came (its line, with no trap and no settings), and at the limit the hung sleep's SIGKILL ended the start
# under set -e with the sleep's status, 137
if [[ "$w" =~ ^exited\ ([0-9]+)\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" = 137 ] && ((BASH_REMATCH[2] >= 2)) &&
  ((BASH_REMATCH[2] <= ${LIMIT_MAX:-14})) && grep -qx 'stage2 \[\] none none none' <<< "$log"; then
  pass "exec-noarm: with no trap after an exec, the hung step is ended and the start ends with it, as a failed install's does ($w)"
else
  fail "exec-noarm: with no trap after an exec, the hung step is ended and the start ends with it"; echo "       got: $w"
fi
assert_eq "exec-noarm: ... with no STOPPED line, and the start goes no further" "0 0" \
  "$(grep -c '^\[clouve-start\] STOPPED ' <<< "$log") $(grep -c '^went-on$' <<< "$log")"
w="$(limit_wait end 40)"
whole_log "$LIMIT_RUN-end"; log="$DOCKER_LOG"
assert_eq "end: gate_limit_end before the limit: the watchdog ends, its settings (root's folder, 700) go, the trap goes" \
  "end file 0:700 gone none []" "$(grep '^end ' <<< "$log")"
assert_eq "end: ... and the start goes on past the limit, with no STOPPED line" "exited 0 1 0" \
  "${w% *} $(grep -c '^went-on$' <<< "$log") $(grep -c '^\[clouve-start\] STOPPED ' <<< "$log")"
w="$(limit_wait misc 40)"
whole_log "$LIMIT_RUN-misc"; log="$DOCKER_LOG"
assert_eq "CLOUVE_INSTALL_LIMIT_SECONDS: a whole number from 30 to 86400 sets the limit; anything else keeps the \
image's, with one warning when it is set" \
  "seconds[] 3600 0|seconds[45] 45 0|seconds[86400] 86400 0|seconds[abc] 3600 1|seconds[10] 3600 1|seconds[86401] 3600 1|seconds[0045] 3600 1|seconds[ 45] 3600 1" \
  "$(grep '^seconds\[' <<< "$log" | tr '\n' '|' | sed 's/|$//')"
assert_eq "... the warning (WORDS 38)" "warning [clouve-start] WARNING: CLOUVE_INSTALL_LIMIT_SECONDS isn't a whole number \
of seconds from 30 to 86400, so the set-up's limit is 60 minutes" "$(grep '^warning ' <<< "$log")"
assert_eq "the limit in the line's words" "durations 60 minutes / 1 minute / 45 seconds / 90 seconds" \
  "$(grep '^durations ' <<< "$log")"
assert_eq "gate_limit_end with no limit running does nothing" "end-none 0 []" "$(grep '^end-none ' <<< "$log")"
assert_eq "gate_limit_arm: settings that name a process that isn't this one's watchdog set no trap" \
  "arm-stale 0 [] forged" "$(grep '^arm-stale ' <<< "$log")"
assert_eq "... nor settings in a folder that isn't root's with mode 700, which aren't read" \
  "arm-dir-755 0 [] forged" "$(grep '^arm-dir-755 ' <<< "$log")"

echo
if [ "$FAILED" -eq 0 ]; then
  printf "${GREEN}All checks passed.${NC}\n"
else
  printf "${RED}Some checks failed.${NC}\n"
  exit 1
fi
