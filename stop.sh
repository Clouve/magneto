#!/bin/bash

# Generic Docker Compose Stop Script
# This script can stop any Docker Compose application or bundle
#
# Usage Modes:
#   1. From parent directory with name: ./stop.sh <app-or-bundle-name> [--cleanup]
#   2. From parent directory with path: ./stop.sh <relative-path> [--cleanup]
#   3. From app/bundle directory: ../stop.sh [--cleanup]
#   4. From app/bundle directory: ../../stop.sh [--cleanup]
#   -h or --help, alone, prints this. Any other argument it doesn't take, or a second app or bundle, is
#   refused with status 2 before Compose runs (D503-1306).
#
# Options:
#   --cleanup, -v    Also remove volumes (deletes all data)
#
# Examples:
#   ./stop.sh wordpress                  # Stop WordPress (searches apps/ and bundles/)
#   ./stop.sh education-kit -v           # Stop Education Kit and remove volumes
#   ./stop.sh apps/wordpress             # Stop WordPress using relative path
#   ./stop.sh bundles/education-kit -v   # Stop Education Kit using relative path
#   cd apps/wordpress && ../../stop.sh   # Stop from within app directory

set -e

refuse_argument() {
    echo "✗ stop.sh doesn't take $1 there. Nothing was changed." >&2
    echo "Usage: $0 [app-or-bundle-name] [--cleanup|-v] ($0 --help says more)" >&2
    exit 2
}
case "$#:${1:-}" in
    1:-h | 1:--help)
        awk 'NR > 1 && /^#/ { s = 1; sub(/^# ?/, ""); print; next } s { exit }' "${BASH_SOURCE[0]}"
        exit 0
        ;;
esac
arg_at=0
for arg in "$@"; do
    arg_at=$((arg_at + 1))
    case "$arg" in
        --cleanup | -v) ;;
        -*) refuse_argument "$arg" ;;
        *) [ "$arg_at" -eq 1 ] || refuse_argument "$arg" ;;
    esac
done

# ============================================================================
# Determine working directory
# ============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/compose.sh
. "$SCRIPT_DIR/lib/compose.sh"

# Check if we're being called with an app/bundle name or from within a directory
if [ $# -ge 1 ] && [ "${1:0:1}" != "-" ]; then
    # Mode 1: Called with app/bundle name or path from parent directory
    TARGET_ARG="$1"
    shift

    # Check if the argument contains a path separator (path mode)
    if [[ "$TARGET_ARG" == *"/"* ]]; then
        # Path mode: resolve as absolute, then relative to the current
        # working directory, then relative to the script directory. This
        # lets the script be invoked from anywhere with a path like
        # `./magneto/apps/wordpress` or an absolute path.
        if [[ "$TARGET_ARG" == /* ]]; then
            WORK_DIR="$TARGET_ARG"
        elif [ -f "$TARGET_ARG/docker-compose.yml" ]; then
            WORK_DIR="$(cd "$TARGET_ARG" && pwd)"
        else
            WORK_DIR="$SCRIPT_DIR/$TARGET_ARG"
        fi
        DISPLAY_NAME="$(basename "$TARGET_ARG")"

        if [ ! -d "$WORK_DIR" ] || [ ! -f "$WORK_DIR/docker-compose.yml" ]; then
            echo "✗ Error: Directory '$TARGET_ARG' not found or missing docker-compose.yml"
            exit 1
        fi
    else
        # Simple name mode: search in apps/ and bundles/
        TARGET_NAME="$TARGET_ARG"

        # Try to find the target in apps or bundles subdirectories
        if [ -d "$SCRIPT_DIR/apps/$TARGET_NAME" ] && [ -f "$SCRIPT_DIR/apps/$TARGET_NAME/docker-compose.yml" ]; then
            WORK_DIR="$SCRIPT_DIR/apps/$TARGET_NAME"
            DISPLAY_NAME="$TARGET_NAME"
        elif [ -d "$SCRIPT_DIR/bundles/$TARGET_NAME" ] && [ -f "$SCRIPT_DIR/bundles/$TARGET_NAME/docker-compose.yml" ]; then
            WORK_DIR="$SCRIPT_DIR/bundles/$TARGET_NAME"
            DISPLAY_NAME="$TARGET_NAME"
        else
            echo "✗ Error: Application or bundle '$TARGET_NAME' not found"
            echo ""
            echo "Available applications:"
            for dir in "$SCRIPT_DIR/apps"/*/; do
                if [ -f "$dir/docker-compose.yml" ]; then
                    echo "  - $(basename "$dir")"
                fi
            done
            echo ""
            echo "Available bundles:"
            for dir in "$SCRIPT_DIR/bundles"/*/; do
                if [ -f "$dir/docker-compose.yml" ]; then
                    echo "  - $(basename "$dir")"
                fi
            done
            echo ""
            echo "Tip: You can also use relative paths like 'apps/wordpress' or 'bundles/education-kit'"
            exit 1
        fi
    fi
else
    # Mode 2: Called from within an app/bundle directory
    WORK_DIR="$(pwd)"
    DISPLAY_NAME="$(basename "$WORK_DIR")"

    # Verify docker-compose.yml exists in current directory
    if [ ! -f "$WORK_DIR/docker-compose.yml" ]; then
        echo "✗ Error: docker-compose.yml not found in current directory"
        echo ""
        echo "Usage:"
        echo "  From parent directory: $0 <app-or-bundle-name> [--cleanup]"
        echo "  From parent directory: $0 <relative-path> [--cleanup]"
        echo "  From app/bundle directory: $0 [--cleanup]"
        exit 1
    fi
fi

# ============================================================================
# Parse remaining arguments
# ============================================================================
REMOVE_VOLUMES=false
for arg in "$@"; do
    case $arg in
        --cleanup|-v)
            REMOVE_VOLUMES=true
            ;;
        *)
            refuse_argument "$arg"
            ;;
    esac
done

# ============================================================================
# Check prerequisites
# ============================================================================
if ! clv_compose_command >/dev/null; then
    echo "✗ Error: Docker Compose isn't installed: this machine has neither the docker compose plugin nor docker-compose"
    exit 1
fi

# ============================================================================
# Stop the services
# ============================================================================
cd "$WORK_DIR"

if [ "$REMOVE_VOLUMES" = true ]; then
    if clv_compose down -v; then
        # Remove local path bind mounts found in docker-compose.yml.
        # Compose's down -v only removes named volumes, not bind mounts.
        # On macOS Docker Desktop, bind-mount directories can be left with
        # inaccessible permissions after chown inside a container (VirtioFS
        # UID mapping issue), causing failures on the next start.
        while IFS= read -r local_path; do
            [ -z "$local_path" ] && continue
            # Resolve relative paths against WORK_DIR
            if [[ "$local_path" == /* ]]; then
                abs_path="$local_path"
            else
                abs_path="$WORK_DIR/$local_path"
            fi
            if [ -e "$abs_path" ]; then
                chmod -R u+rwX "$abs_path" 2>/dev/null || true
                # Preserve directories that contain a .keep or .gitkeep file
                # (recursively), so tracked empty-directory markers survive cleanup.
                if find "$abs_path" -name ".keep" -o -name ".gitkeep" 2>/dev/null | grep -q .; then
                    find "$abs_path" -not \( -name ".keep" -o -name ".gitkeep" \) \
                         -not -path "$abs_path" -delete 2>/dev/null || true
                    echo "  Preserved (keep file found): $local_path"
                else
                    rm -rf "$abs_path"
                    echo "  Removed: $local_path"
                fi
            fi
        done < <(grep -E '^[[:space:]]*-[[:space:]]+[./]' docker-compose.yml | \
                 sed -E 's/^[[:space:]]*-[[:space:]]+//' | \
                 cut -d: -f1 | \
                 sort -u)
        echo ""
        echo "✓ $DISPLAY_NAME stopped and volumes removed successfully"
    else
        echo "✗ Failed to stop $DISPLAY_NAME"
        exit 1
    fi
else
    echo "Stopping $DISPLAY_NAME (data will be preserved)..."
    if clv_compose down; then
        echo ""
        echo "✓ $DISPLAY_NAME stopped successfully"
        echo ""
        echo "Data is preserved in Docker volumes."
        echo "To remove all data, run with --cleanup flag"
    else
        echo "✗ Failed to stop $DISPLAY_NAME"
        exit 1
    fi
fi

echo ""

