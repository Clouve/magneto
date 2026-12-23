#!/usr/bin/env bash
# Two staff texts that 5.0.3's changes made wrong (FR6's m1 and n1, D503-1356 and D503-1359).
#
# bundles/crm-kit/README.md said that a mapping changed in LimeSurvey's question editor doesn't update the plugin's
# table lime_survey_crm_mappings. From 5.0.3 the plugin updates the table at each question save, so staff who found the
# table and a question apart read a held lock or a failed copy as normal. The text now gives the plugin's own rule
# (apps/limesurvey/image/installer/SuiteCRMIntegration/README.md): a save updates the table; when another request holds
# it for 10 seconds the save is still stored and the plugin's log says so, and the next question save, or Check Status,
# rebuilds it.
#
# apps/nextcloud/README.md's SSH channel section said that both entrypoints remove CLOUVE_OPS_PASSWORD right after
# they start the SSH kit, which was forked with it, and that Valkey starts before that point. That was 5.0.2's nextcloud
# entrypoint. From 5.0.3 its script takes the password out of its environment in step 2, before Valkey, and the kit
# reads it on its stdin (step 6). Only the database container's entrypoint still works as the text said, and
# mariadb/entrypoint.sh still unsets the variable after it starts the kit, which this test also checks.
#
# Fails when either text is back, or when either README doesn't say what replaced it. No Docker.
#
# Run: bash tests/readme-text.test.sh   (-h or --help alone prints this header)

set -uo pipefail
case "$#:${1-}" in
  0:) ;;
  1:-h | 1:--help) sed -n '/^#!/d; /^#/!q; s/^# \{0,1\}//; p' "$0"; exit 0 ;;
  *) echo "readme-text: it takes no arguments (-h or --help alone prints its header)" >&2; exit 2 ;;
esac
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
FAILED=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILED=1; }

kit="$ROOT/bundles/crm-kit/README.md"
plugin="$ROOT/apps/limesurvey/image/installer/SuiteCRMIntegration/README.md"
nc="$ROOT/apps/nextcloud/README.md"
db="$ROOT/apps/nextcloud/image/mariadb/entrypoint.sh"

# The Customer Kit's README: item 3 of "How the link works", from "3. " to the next item.
item3="$(awk '/^3\. Each question says which CRM fields it fills/ { on = 1 } on && /^4\. / { exit } on' "$kit")"
item3="$(tr '\n' ' ' <<< "$item3" | tr -s ' ')"
if [ -z "$item3" ]; then
  fail "bundles/crm-kit/README.md has its item 3 about the mappings"
else
  if grep -qiE "(doesn't|does not|don't|do not) update the copy" <<< "$item3"; then
    fail "bundles/crm-kit/README.md doesn't say that a change in the editor leaves the plugin's table as it was"
  else
    pass "bundles/crm-kit/README.md doesn't say that a change in the editor leaves the plugin's table as it was"
  fi
  missing=""
  for want in "question is saved" "10 seconds" "plugin's log says so" "Check Status" "rebuilds the whole table"; do
    grep -qF "$want" <<< "$item3" || missing="$missing \"$want\""
  done
  if [ -z "$missing" ]; then
    pass "bundles/crm-kit/README.md gives the plugin's rule: a save updates the table, a held one the next save"
  else
    fail "bundles/crm-kit/README.md gives the plugin's rule (missing:$missing)"
  fi
fi
# The rule the kit's text repeats is the plugin README's own.
rule="$(tr '\n' ' ' < "$plugin" | tr -s ' ')"
if grep -qF "busy for 10 seconds" <<< "$rule" \
  && grep -qF "or Check Status, then rebuilds the whole table" <<< "$rule"; then
  pass "the plugin's README still gives that rule"
else
  fail "the plugin's README still gives that rule (bring bundles/crm-kit/README.md level with it)"
fi

# Nextcloud's README: the SSH channel section, from its heading to the next "## ".
ssh="$(awk '/^## The AI Assistant.s SSH channel/ { on = 1; next } on && /^## / { exit } on' "$nc")"
if [ -z "$ssh" ]; then
  fail "apps/nextcloud/README.md has its SSH channel section"
else
  if grep -qiE "both entrypoints remove|Valkey starts before that point" <<< "$ssh"; then
    fail "apps/nextcloud/README.md's SSH channel section doesn't give 5.0.2's order for the nextcloud container"
  else
    pass "apps/nextcloud/README.md's SSH channel section doesn't give 5.0.2's order for the nextcloud container"
  fi
  bullet="$(grep -F 'CLOUVE_OPS_PASSWORD` from its own environment' <<< "$ssh")"
  if grep -qF "database container" <<< "$bullet" && grep -qF "step 2" <<< "$bullet" \
    && grep -qF "step 6" <<< "$bullet"; then
    pass "its bullet on removing the password is the database container's, and sends the nextcloud one to steps 2 and 6"
  else
    fail "its bullet on removing the password is the database container's, and sends the nextcloud one to steps 2 and 6"
  fi
fi
# What the bullet says of the database container is still so: the kit starts, then the variable goes.
kit_at="$(grep -n 'start-clouve-ops-sshd.sh &' "$db" | head -1 | cut -d: -f1)"
unset_at="$(grep -n '^unset CLOUVE_OPS_PASSWORD$' "$db" | head -1 | cut -d: -f1)"
if [ -n "$kit_at" ] && [ -n "$unset_at" ] && [ "$unset_at" -gt "$kit_at" ]; then
  pass "mariadb/entrypoint.sh unsets CLOUVE_OPS_PASSWORD after it starts the SSH kit"
else
  fail "mariadb/entrypoint.sh unsets CLOUVE_OPS_PASSWORD after it starts the SSH kit"
fi

# The check for pipes into a grep that stops early, on this test's own lines.
# shellcheck source=lib/early-grep.sh
. "$ROOT/tests/lib/early-grep.sh"
early_grep_check pass fail "$ROOT/tests/readme-text.test.sh" || fail "tests/lib/early-grep.sh is there and runs"

echo
if [ "$FAILED" -eq 0 ]; then echo "All README text checks passed."; else exit 1; fi
