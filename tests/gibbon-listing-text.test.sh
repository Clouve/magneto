#!/usr/bin/env bash
# What the Gibbon listing and the Education Kit's Gibbon text say the AI Assistant does when someone is added
# (D503-3(c)). Since the gibbon skill 0.1.4 (release 4.5.3) the assistant doesn't add a person itself: it checks the
# details and points the admin to Gibbon's own form (Admin, Manage Users, Add), and in the Education Kit it then runs
# Moodle's user sync when the admin says so. Both texts said "adds staff, students and parents" until 5.0.3.
#
# Fails when either text says the assistant adds people, or doesn't say it points to Gibbon's own form; or when the
# kit's text doesn't say it runs Moodle's sync. Needs python3 with PyYAML, like check-manifests.sh.
#
# Run: bash tests/gibbon-listing-text.test.sh

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
FAILED=0
pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAILED=1; }

# gibbon_text MANIFEST: the appDescription of the service whose containerName is gibbon
gibbon_text() {
  python3 -I - "$1" <<'PY'
import sys, yaml
for s in (yaml.safe_load(open(sys.argv[1])).get('services') or {}).values():
    if (s.get('x-clouve-metadata') or {}).get('containerName') == 'gibbon':
        print((s.get('x-clouve-bundle-metadata') or {}).get('appDescription', ''))
PY
}

for m in apps/gibbon/clv-docker-compose.yml bundles/education-kit/clv-docker-compose.yml; do
  text="$(gibbon_text "$ROOT/$m")"
  if [ -z "$text" ]; then fail "$m: has a Gibbon description"; continue; fi
  if grep -qiE '\badds? (staff|students|parents|people|users)' <<< "$text"; then
    fail "$m: doesn't say the AI Assistant adds people itself"
  else
    pass "$m: doesn't say the AI Assistant adds people itself"
  fi
  if grep -qF "points you to Gibbon's own form" <<< "$text"; then
    pass "$m: says it points you to Gibbon's own form"
  else
    fail "$m: says it points you to Gibbon's own form"
  fi
done
kit="$(gibbon_text "$ROOT/bundles/education-kit/clv-docker-compose.yml")"
if grep -qF "runs Moodle's sync" <<< "$kit"; then
  pass "the Education Kit's text says it runs Moodle's sync"
else
  fail "the Education Kit's text says it runs Moodle's sync"
fi

echo
if [ "$FAILED" -eq 0 ]; then echo "All Gibbon listing text checks passed."; else exit 1; fi
