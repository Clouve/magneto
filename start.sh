#!/bin/bash

# Generic Docker Compose Start Script
# This script can start any Docker Compose application or bundle
#
# Usage Modes:
#   1. From parent directory with name: ./start.sh <app-or-bundle-name> [--cleanup] [--docker-volumes]
#   2. From parent directory with path: ./start.sh <relative-path> [--cleanup] [--docker-volumes]
#   3. From app/bundle directory: ../start.sh [--cleanup] [--docker-volumes]
#   4. From app/bundle directory: ../../start.sh [--cleanup] [--docker-volumes]
#   -h or --help, alone, prints this. Any other argument it doesn't take, or a second app or bundle, is
#   refused with status 2 before Compose runs (D503-1306).
#
# New volumes start the way a cluster gives them to a new install: an empty
# disk with a top folder of root's and lost+found in it, and none of the
# image's files (lib/new-disk-volumes.sh). Volumes that exist stay as they are.
# --docker-volumes lets Docker copy the image's folder into new volumes instead,
# for comparing the two while debugging; a cluster never does that.
#
# Examples:
#   ./start.sh wordpress                 # Start WordPress (searches apps/ and bundles/)
#   ./start.sh education-kit             # Start Education Kit (searches apps/ and bundles/)
#   ./start.sh apps/wordpress            # Start WordPress using relative path
#   ./start.sh bundles/education-kit     # Start Education Kit using relative path
#   cd apps/wordpress && ../../start.sh  # Start from within app directory
#   cd bundles/education-kit && ../../start.sh --cleanup  # Clean start from bundle

set -e

refuse_argument() {
    echo "✗ start.sh doesn't take $1 there. Nothing was changed." >&2
    echo "Usage: $0 [app-or-bundle-name] [--cleanup] [--docker-volumes] ($0 --help says more)" >&2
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
        --cleanup | --docker-volumes) ;;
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
if [ $# -ge 1 ] && [ "${1:0:2}" != "--" ]; then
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
CLEAN_MODE=false
DOCKER_VOLUMES=false
for arg in "$@"; do
    case $arg in
        --cleanup)
            CLEAN_MODE=true
            ;;
        --docker-volumes)
            DOCKER_VOLUMES=true
            ;;
        *)
            refuse_argument "$arg"
            ;;
    esac
done

# ============================================================================
# Check prerequisites
# ============================================================================
if ! COMPOSE="$(clv_compose_command)"; then
    echo "✗ Error: Docker Compose isn't installed: this machine has neither the docker compose plugin nor docker-compose"
    exit 1
fi

# ============================================================================
# Handle clean mode
# ============================================================================
if [ "$CLEAN_MODE" = true ]; then
    echo ""
    echo "Stopping containers and removing volumes..."
    cd "$WORK_DIR"
    clv_compose down -v 2>/dev/null || true
    # Remove local path bind mounts (Compose's down -v only removes named volumes).
    while IFS= read -r local_path; do
        [ -z "$local_path" ] && continue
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
    echo "✓ Cleanup complete"
    echo ""
fi

# ============================================================================
# Start the services
# ============================================================================
echo "Starting $DISPLAY_NAME..."
echo ""

cd "$WORK_DIR"

# New volumes as new cluster disks (see the header). Making them here, before
# Compose creates the containers, keeps Docker from copying the image into them.
if [ "$DOCKER_VOLUMES" = true ]; then
    echo "⚠ --docker-volumes: new volumes get Docker's copy of the image's files, owner and mode. A cluster never does this."
    echo ""
else
    if ! python3 -c 'import json' >/dev/null 2>&1; then
        echo "✗ start.sh needs python3 to make new volumes like new cluster disks (or start with --docker-volumes)"
        exit 1
    fi
    # shellcheck source=lib/new-disk-volumes.sh
    . "$SCRIPT_DIR/lib/new-disk-volumes.sh"
    # shellcheck disable=SC2119  # no Compose options: the project in this folder, as docker-compose up sees it
    if ! prepare_new_disk_volumes; then
        echo "✗ Could not make the new volumes like new cluster disks, so nothing was started. --docker-volumes starts on Docker's copies of the image instead, which a cluster never does."
        exit 1
    fi
fi

if clv_compose up -d; then
    echo ""
    echo "✓ $DISPLAY_NAME started successfully!"
    echo ""
    echo "Container Status:"
    clv_compose ps
    echo ""
    
    # Try to detect and display access information
    echo "=========================================="
    echo "Access Information"
    echo "=========================================="
    
    # Check for common ports and display URLs. Compose lists a port the app exposes but doesn't publish with
    # "PublishedPort":0, which is no address.
    PORTS=$(clv_compose ps --format json 2>/dev/null | grep -o '"PublishedPort":[0-9]*' | cut -d: -f2 | grep -vx '0' | sort -un)
    
    if [ -n "$PORTS" ]; then
        for port in $PORTS; do
            echo "  http://localhost:$port"
        done
    else
        echo "  Check docker-compose.yml for port mappings"
    fi
    
    echo ""
    echo "For logs: $COMPOSE logs -f"
    echo "To stop: $COMPOSE down"
    echo ""
else
    echo "✗ Failed to start $DISPLAY_NAME"
    echo ""
    echo "Troubleshooting:"
    echo "  - Check logs: $COMPOSE logs"
    echo "  - Check container status: $COMPOSE ps"
    echo "  - Verify Docker is running: docker info"
    exit 1
fi

