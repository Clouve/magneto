#!/bin/bash

# ============================================================================
# Persona stop-note test (D503-350, design kit 15.6; every app: D503-1346)
# ============================================================================
# When an app's image stops at its install gate, the app never starts. The
# start leaves the note .clouve-state/needs-attention (reason, since, from,
# to, kind, last_good), and a stand-in answers on the app's port with the
# header X-Clouve-Standin: <app>. Without a rule for it, the AI Assistant
# would take the site for one that is still starting and tell the owner to
# wait, or remove what stops it.
#
# STOPS below has a row for each app with an install-gate.sh, so a new gate
# can't land without its persona's rule. LimeSurvey's and SuiteCRM's images
# keep their own state folder and their personas say it in their own words;
# their rows hold those. ownCloud's listing has no AI Assistant.
#
# This test checks that each other persona's "Default Operating Posture" list:
#   - names the note, with the sudo cat that reads it in the app's container;
#   - says the site is stopped, not starting, and to tell the owner the
#     note's reason (WORDS 32 and 33);
#   - says never to remove the note or the installed record, and never to
#     empty a volume;
#   - names the stand-in's header and both its titles, and the skill's
#     verify-health.sh, which tells the two apart;
#   - keeps its rules numbered 1, 2, 3, ... with the new rule in the list;
#   - and that rendering it the way the agent does (envsubst) leaves the
#     rule as written.
#
# Needs envsubst (gettext-base). Nothing is built and no container runs.
#
# Usage: bash tests/persona-stop-note.test.sh
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPS_DIR="$SCRIPT_DIR/../apps"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

FAILED=0
PASSED=0
pass() { printf "  ${GREEN}PASS${NC} %s\n" "$1"; PASSED=$((PASSED + 1)); }
fail() { printf "  ${RED}FAIL${NC} %s\n" "$1"; FAILED=$((FAILED + 1)); }

# has LABEL TEXT NEEDLE: the persona's text, with each run of white space made one space, holds NEEDLE
has() {
  if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1"; echo "       not found: $3"; fi
}

# posture FILE: the "Default Operating Posture" section, up to the next heading
posture() { awk '/^### Default Operating Posture/ { on = 1; next } on && /^### / { exit } on' "$1"; }

# app | name | folder of the gate's state | the stand-in's port ("own": see below; "none": no persona)
STOPS=(
  "moodle|Moodle|/var/www/html/.clouve-state|80"
  "gibbon|Gibbon|/var/www/html/.clouve-state|80"
  "odoo|Odoo|/var/lib/odoo/.clouve-state|8069"
  "wordpress|WordPress|/var/www/html/.clouve-state|80"
  "nextcloud|Nextcloud|/var/www/html/_oc_upgrade|80"
  "limesurvey|LimeSurvey||own"
  "suitecrm|SuiteCRM||own"
  "owncloud|ownCloud||none"
)
rows=" "
for spec in "${STOPS[@]}"; do IFS='|' read -r app _ <<< "$spec"; rows+="$app "; done
for g in "$APPS_DIR"/*/image/installer/install-gate.sh; do
  app="${g#"$APPS_DIR/"}"; app="${app%%/*}"
  if [[ "$rows" == *" $app "* ]]; then pass "$app: its install gate has a row in STOPS"
  else fail "$app: it has an install gate and no row in STOPS: give its persona the rule, and its skill (magneto-skills' tests/standin-table.test.sh)"; fi
done
for app in $rows; do
  if [ -f "$APPS_DIR/$app/image/installer/install-gate.sh" ]; then pass "$app: its row has an install gate"; else fail "$app: its row has an install gate"; fi
done

for spec in "${STOPS[@]}"; do
  IFS='|' read -r app App S port <<< "$spec"
  if [ "$port" = none ]; then
    if [ ! -e "$APPS_DIR/$app/image/context" ] && ! grep -q 'x-clouve-agent' "$APPS_DIR/$app/clv-docker-compose.yml"; then
      pass "$app: no AI Assistant, so no persona"
    else fail "$app: it has an AI Assistant now: give it a full row"; fi
    continue
  fi
  f="$APPS_DIR/$app/image/context/$app/CONTEXT.md.tpl"
  echo "$app: $f"
  if [ ! -f "$f" ]; then fail "$app: the persona is there"; continue; fi
  section="$(posture "$f")"
  flat="$(tr -s ' \n' '  ' <<< "$section")"
  if [ "$port" = own ]; then
    flat="$(tr -s ' \n' '  ' < "$f")"
    case "$app" in
      limesurvey) own=("In a few states the image can't go on by itself and waits for a repair:"
        "It keeps the stand-in page and SSH up, serves no LimeSurvey," "\`upgrade-state.sh\` and \`verify-health.sh\` always run, name the state"
        "don't change anything in \`/var/www/html/clouve/\` by hand") ;;
      suitecrm) own=("When it finds a site that it must not start as it is, or the marker of a restore that was cut off, it starts no Apache and waits."
        "\"SuiteCRM needs attention\"" "and while the container waits, the skill's scripts refuse to run and say why (exit 75)"
        "\`verify-health.sh\` and \`upgrade-state.sh\` work then" "never make, edit or remove a file in it by hand") ;;
    esac
    for text in "${own[@]}"; do has "$app: its persona says \"$text\"" "$flat" "$text"; done
    continue
  fi
  has "$app: the posture names the note and how to read it in the $app container" "$flat" \
    "\`sudo cat $S/needs-attention\` (in the $app container, over \`clouve-ops\`) shows a note"
  has "$app: ... calls the site stopped, not starting" "$flat" "the site is stopped, not starting."
  has "$app: ... tells the owner the note's reason (WORDS 32 and 33)" "$flat" "Tell the owner the note's reason."
  has "$app: ... never removes the note or the installed record" "$flat" \
    "Never remove the note or \`$S/installed\`"
  has "$app: ... never empties a volume, since support repairs or restores the site" "$flat" \
    "and never empty a volume: Clouve support repairs the site, or restores it from a backup when the repair can't."
  has "$app: ... names the stand-in's header" "$flat" "\`X-Clouve-Standin: $app\`"
  has "$app: ... and its port" "$flat" "answers on port $port"
  has "$app: ... and both its titles" "$flat" "titled \"$App needs Clouve support\" or \"$App is being set up\""
  has "$app: ... and the check that tells them apart" "$flat" "\`~/.claude/skills/$app/scripts/verify-health.sh\` says which."

  nums="$(grep -oE '^[0-9]+\. ' <<< "$section" | tr -d '. ' | tr '\n' ' ')"
  want="$(seq -s ' ' 1 "$(wc -w <<< "$nums")") "
  if [ "$nums" = "$want" ]; then pass "$app: the posture's rules are numbered in order ($nums)"
  else fail "$app: the posture's rules are numbered in order"; echo "       got: $nums"; fi
  rule="$(awk '/^[0-9]+\. \*\*A stopped site leaves a note/ { on = 1 } on && /^$/ { exit } on' <<< "$section")"
  if [ -n "$rule" ]; then pass "$app: the rule is one item of that list"; else fail "$app: the rule is one item of that list"; fi

  if command -v envsubst > /dev/null; then
    rendered="$(GIBBON_HOST=tkt-1-gibbon MOODLE_HOST=tkt-1-moodle ODOO_HOST=tkt-1-odoo WORDPRESS_HOST=tkt-1-wordpress \
      NEXTCLOUD_HOST=tkt-1-nextcloud envsubst < "$f")"
    if [ -n "$rule" ] && [[ "$rendered" == *"$rule"* ]]; then pass "$app: rendering it as the agent does leaves the rule as written"
    else fail "$app: rendering it as the agent does leaves the rule as written"; fi
  else
    fail "$app: envsubst is installed (gettext-base)"
  fi
done

# From 5.0.3 the install gate does a cut-off first install again, so no persona may call one stuck (D503-899).
hits="$(grep -nE "(can(no|')t|cannot) be resumed" "$APPS_DIR"/*/image/context/*/CONTEXT.md.tpl)"
if [ -z "$hits" ]; then pass "no persona says that a cut-off first install can't be resumed"
else fail "no persona says that a cut-off first install can't be resumed"; echo "$hits" | cut -c1-240; fi
flat="$(tr -s ' \n' '  ' < "$APPS_DIR/nextcloud/image/context/nextcloud/CONTEXT.md.tpl")"
has "nextcloud: where the note is on an image from before 5.0.6 (D506-120)" "$flat" \
  "If \`/var/www/html/.clouve-state\` is there, an image from before 5.0.6 runs, and the note is in that folder."
has "nextcloud: a cut-off first install is done again" "$flat" "cut off halfway is done again from the beginning"
has "nextcloud: ... and never over a site" "$flat" "It never installs over a volume that already holds a site."

echo
echo "persona-stop-note: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
