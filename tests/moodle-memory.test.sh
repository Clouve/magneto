#!/usr/bin/env bash
# Moodle's memory in magneto's manifests is prod's (D503-3(b), AJ's call for 5.0.3): moodle and moodle-mysql at
# memoryBase 2 in apps/moodle and bundles/education-kit, which a publish turns into 2 GiB at X-Small and 4, 8 and 16 GiB
# on the larger tiers. Prod's Moodle (5.3.0-5) and Education Kit (1.1.12) listings were published with 2; magneto said
# 1, so a listing published from magneto got half the memory and lower Small, Medium and Large prices.
#
# Needs python3 with PyYAML, like check-manifests.sh. Run: bash tests/moodle-memory.test.sh

set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
out="$(python3 -I - "$ROOT" <<'PY'
import sys, yaml
root = sys.argv[1]
for m in ('apps/moodle/clv-docker-compose.yml', 'bundles/education-kit/clv-docker-compose.yml'):
    seen = {}
    for s in (yaml.safe_load(open(f'{root}/{m}')).get('services') or {}).values():
        meta = s.get('x-clouve-metadata') or {}
        if meta.get('containerName') in ('moodle', 'moodle-mysql'):
            seen[meta['containerName']] = meta.get('memoryBase')
    for c in ('moodle', 'moodle-mysql'):
        ok = seen.get(c) == 2
        print(('PASS' if ok else 'FAIL') + f' {m}: {c} has memoryBase 2 (it has {seen.get(c)})')
PY
)"
failed=0
while IFS= read -r line; do
  case "$line" in
    PASS*) printf '  \033[32mPASS\033[0m %s\n' "${line#PASS }" ;;
    *) printf '  \033[31mFAIL\033[0m %s\n' "${line#FAIL }"; failed=1 ;;
  esac
done <<< "$out"
[ "$(grep -c . <<< "$out")" -eq 4 ] || { printf '  \033[31mFAIL\033[0m four containers checked\n'; failed=1; }
echo
if [ "$failed" -eq 0 ]; then echo "All Moodle memory checks passed."; else exit 1; fi
