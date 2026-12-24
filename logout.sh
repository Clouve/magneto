#!/bin/bash

# Docker Registry Logout Script
# Removes the credential currently stored for a registry so that a subsequent
# `docker login` actually takes effect.
#
# Why this exists: Docker keeps exactly ONE credential per registry, and some
# credential helpers (notably Docker Desktop's "desktop" helper) silently
# refuse to overwrite an existing entry — `docker login` as a new user prints
# "Login Succeeded" but the OLD user keeps being served for pushes, which then
# fail with "unauthorized" because Harbor robot accounts are project-scoped.
# Run this script before logging in as a different user on the same registry.
#
# Usage:
#   ./logout.sh              # Remove stored credential for this machine's rig's Harbor image host
#   ./logout.sh <registry>   # Remove stored credential for another registry
#   ./logout.sh -h | --help  # Print this
# It takes at most one argument, a registry's host (a host name, with a port when it has one). More, or one of
# another shape, is refused with status 2 before devenv or docker is asked (D503-1304).
#
# With no registry named, it clears this machine's own rig's Harbor image host: the RIG_REGISTRY_HOST that
# devenv/rig --env prints in the devenv checkout next to magneto (r0.clv.zone on rig 0, r1.clv.zone on rig 1; docs
# architecture/multi-rig.md), the host build.sh --push uses with no REGISTRY. On a machine that isn't a rig, with no
# devenv beside magneto, or with a rig definition that names no host or a production one, it clears nothing and says
# why. tests/logout.test.sh checks this.
#
# Typical flow when switching robot accounts:
#   ./logout.sh
#   docker login <RIG_REGISTRY_HOST> -u 'robot$<project>+<name>' -p '<secret>'
#   ./build.sh apps/ai-studio --push

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEVENV_RIG="$(cd "$SCRIPT_DIR/.." && pwd)/devenv/rig"
# The domains no rig's Harbor is ever under: production's, as in build.sh.
PRODUCTION_REGISTRY_DOMAINS="clouve.com cr0.io"

# no_default WHY: with no registry named and no rig image host to clear, say why and how to name one, and stop.
no_default() {
    echo "✗ With no registry named, logout.sh clears this machine's rig's Harbor image host, and $1. On a rig's" \
        "own machine, run $DEVENV_RIG --set <rig>; anywhere else, name the registry: ./logout.sh <registry>" >&2
    exit 1
}

refuse_argument() {
    echo "✗ logout.sh takes at most one argument, a registry's host such as r0.clv.zone (or -h or --help, alone);" \
        "$1. Nothing was changed." >&2
    exit 2
}
case "$#:${1:-}" in
    0:) ;;
    1:-h | 1:--help)
        awk 'NR > 1 && /^#/ { s = 1; sub(/^# ?/, ""); print; next } s { exit }' "${BASH_SOURCE[0]}"
        exit 0
        ;;
    1:*)
        if ! [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$ ]]; then
            refuse_argument "the one given isn't a host name"
        fi
        ;;
    *) refuse_argument "it was given $#" ;;
esac

if [ -n "${1:-}" ]; then
    REGISTRY="$1"
else
    if [ ! -x "$DEVENV_RIG" ]; then
        no_default "there is no $DEVENV_RIG"
    fi
    if ! RIG_ENV="$("$DEVENV_RIG" --env 2>/dev/null)"; then
        no_default "devenv/rig --env failed ($("$DEVENV_RIG" --env 2>&1 >/dev/null | head -n 1 | cut -c1-240 || true))"
    fi
    REGISTRY="$(sed -n 's/^RIG_REGISTRY_HOST=//p' <<< "$RIG_ENV" | head -n 1 | tr '[:upper:]' '[:lower:]')"
    if ! [[ "$REGISTRY" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$ ]]; then
        no_default "devenv/rig --env names no RIG_REGISTRY_HOST that is a host name"
    fi
    for domain in $PRODUCTION_REGISTRY_DOMAINS; do
        if [ "${REGISTRY%%:*}" = "$domain" ] || [[ "${REGISTRY%%:*}" == *".$domain" ]]; then
            no_default "devenv/rig --env names $REGISTRY, a production registry, as this rig's RIG_REGISTRY_HOST"
        fi
    done
fi
CONFIG_FILE="${DOCKER_CONFIG:-$HOME/.docker}/config.json"

if ! command -v docker &> /dev/null; then
    echo "✗ Error: docker is not installed or not in PATH"
    exit 1
fi

# ============================================================================
# Resolve the credential helper for this registry
# ============================================================================
# Per-registry credHelpers take precedence over the global credsStore.
CREDS_HELPER=""
if [ -f "$CONFIG_FILE" ]; then
    CREDS_HELPER=$(python3 -c '
import sys, json
try:
    cfg = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
print(cfg.get("credHelpers", {}).get(sys.argv[2]) or cfg.get("credsStore") or "")
' "$CONFIG_FILE" "$REGISTRY" 2>/dev/null || true)
fi

# ============================================================================
# Look up the currently stored username for the registry
# ============================================================================
stored_username() {
    if [ -n "$CREDS_HELPER" ] && command -v "docker-credential-$CREDS_HELPER" &> /dev/null; then
        echo "$REGISTRY" | "docker-credential-$CREDS_HELPER" get 2>/dev/null \
            | python3 -c 'import sys, json; print(json.load(sys.stdin).get("Username", ""))' 2>/dev/null \
            || true
    elif [ -f "$CONFIG_FILE" ]; then
        # No helper: credentials live base64-encoded in config.json itself.
        python3 -c '
import sys, json, base64
try:
    auths = json.load(open(sys.argv[1])).get("auths", {})
except Exception:
    sys.exit(0)
for key in (sys.argv[2], "https://" + sys.argv[2], "http://" + sys.argv[2]):
    auth = auths.get(key, {}).get("auth")
    if auth:
        print(base64.b64decode(auth).decode().split(":", 1)[0])
        break
' "$CONFIG_FILE" "$REGISTRY" 2>/dev/null || true
    fi
}

CURRENT_USER=$(stored_username)

if [ -z "$CURRENT_USER" ]; then
    docker logout "$REGISTRY" > /dev/null 2>&1 || true
    echo "⊘ No credential stored for $REGISTRY — nothing to remove"
    exit 0
fi

echo "Currently stored credential for $REGISTRY: $CURRENT_USER"

# ============================================================================
# Remove the credential and verify it is actually gone
# ============================================================================
docker logout "$REGISTRY"

REMAINING_USER=$(stored_username)

# Some helpers fail to erase just like they fail to overwrite — fall back to
# erasing directly through the helper binary.
if [ -n "$REMAINING_USER" ] && [ -n "$CREDS_HELPER" ]; then
    echo "⚠ docker logout left the credential in place; erasing via docker-credential-$CREDS_HELPER..."
    echo "$REGISTRY" | "docker-credential-$CREDS_HELPER" erase 2>/dev/null || true
    REMAINING_USER=$(stored_username)
fi

if [ -n "$REMAINING_USER" ]; then
    echo "✗ Error: credential for $REGISTRY is still stored as '$REMAINING_USER'"
    echo "  Try restarting Docker Desktop and re-running this script."
    exit 1
fi

echo "✓ Removed credential for '$CURRENT_USER' from $REGISTRY"
echo ""
echo "You can now log in as a different user:"
echo "  docker login $REGISTRY -u '<username>' -p '<secret>'"
