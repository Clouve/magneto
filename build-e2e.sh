#!/bin/bash
# Builds and pushes images to the registry of this machine's local rig, in its e2eorg project: RIG_REGISTRY_HOST
# from devenv's `devenv/rig --env` (r0.clv.zone on rig 0, r1.clv.zone on rig 1; docs
# architecture/multi-rig.md). A machine that isn't a rig builds nothing. e2eorg isn't Clouve's own project, so
# build.sh sets the label io.clouve.signal=0 on what it pushes there.
# NOT for local development — use build.sh directly for local builds.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RIG_CMD="$SCRIPT_DIR/../devenv/rig"
if [ ! -x "$RIG_CMD" ]; then
  echo "✗ there is no devenv/rig beside magneto ($RIG_CMD), so this machine's rig is unknown." \
    "build-e2e.sh needs devenv checked out next to magneto." >&2
  exit 1
fi
# devenv/rig prints its own message when the machine has no rig, or another machine's.
RIG_ENV=$("$RIG_CMD" --env) || exit 1
RIG_REGISTRY_HOST=$(sed -n 's/^RIG_REGISTRY_HOST=//p' <<< "$RIG_ENV")
if [ -z "$RIG_REGISTRY_HOST" ]; then
  echo "✗ devenv/rig --env gave no RIG_REGISTRY_HOST" >&2
  exit 1
fi
export REGISTRY="$RIG_REGISTRY_HOST/e2eorg"
"$SCRIPT_DIR"/build.sh "$@"
