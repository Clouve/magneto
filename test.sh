#!/bin/bash

# ============================================================================
# Docker Application URL Update Test Script
# ============================================================================
# This script tests the dynamic URL update functionality for Docker applications.
# It verifies that changing a URL environment variable and restarting the container
# properly updates the application's internal configuration.
#
# This script uses environment variable substitution in docker-compose.yml files
# instead of modifying the files directly, making it cleaner and safer.
#
# Usage: ./test.sh <app-path> [domain1] [domain2] [port] [--docker-volumes]
#
# Arguments:
#   app-path    Required. Relative path to app/bundle directory (e.g., apps/limesurvey)
#   domain1     Optional. First test domain (default: t1.test.clv)
#   domain2     Optional. Second test domain (default: t2.test.clv)
#   port        Optional. Port number to use (default: 8080)
#   --docker-volumes  Optional, anywhere. New volumes get Docker's copy of the
#               image's folder instead of starting like new cluster disks
#               (lib/new-disk-volumes.sh), which a cluster never does.
#   -h, --help  Anywhere: print the usage and stop (status 0). Any other option, more
#               than four arguments, a domain that isn't a host name or a port that
#               isn't a number from 1 to 65535 is refused with status 2 before Compose
#               or docker runs (D503-1301).
#
# Examples:
#   ./test.sh apps/limesurvey
#   ./test.sh apps/wordpress
#   ./test.sh apps/limesurvey test1.example.com test2.example.com
#   ./test.sh apps/limesurvey test1.example.com test2.example.com 9090
# ============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/compose.sh
. "$SCRIPT_DIR/lib/compose.sh"

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Default test configuration
DEFAULT_DOMAIN_1="t1.test.clv"
DEFAULT_DOMAIN_2="t2.test.clv"
DEFAULT_PORT="8080"
# The first start installs the app and must finish before the URL changes: stopped part way, an install leaves a site
# whose next start has nothing to compare (Moodle then says "No previous URL found in database"). So that start may
# take as long as the longest start the platform allows any app (about 603 s for Moodle, Gibbon, Nextcloud and Odoo; in a
# version published before 5.0.6, x-clouve-healthcheck's initialDelay + failureThreshold x interval, 510 s at most), with
# some to spare, and the test stops when it never answers.
FIRST_START_WAIT=660

# Global variables (will be set from arguments or defaults)
TEST_DOMAIN_1=""
TEST_DOMAIN_2=""
TEST_PORT=""

# ============================================================================
# Helper Functions
# ============================================================================

print_header() {
    echo ""
    echo -e "${CYAN}============================================================================${NC}"
    echo -e "${CYAN}$1${NC}"
    echo -e "${CYAN}============================================================================${NC}"
    echo ""
}

print_step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

print_info() {
    echo -e "${YELLOW}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# ============================================================================
# Validation Functions
# ============================================================================

show_usage() {
    echo "Usage: $0 <app-path> [domain1] [domain2] [port] [--docker-volumes]"
    echo ""
    echo "Arguments:"
    echo "  app-path    Required. Relative path to app/bundle directory"
    echo "  domain1     Optional. First test domain (default: $DEFAULT_DOMAIN_1)"
    echo "  domain2     Optional. Second test domain (default: $DEFAULT_DOMAIN_2)"
    echo "  port        Optional. Port number to use (default: $DEFAULT_PORT)"
    echo "  --docker-volumes  Optional. New volumes get Docker's copy of the image instead of"
    echo "              starting like new cluster disks (a cluster never does this)"
    echo ""
    echo "Examples:"
    echo "  $0 apps/limesurvey"
    echo "  $0 apps/wordpress"
    echo "  $0 apps/limesurvey test1.example.com test2.example.com"
    echo "  $0 apps/limesurvey test1.example.com test2.example.com 9090"
    echo ""
}

validate_arguments() {
    if [ $# -lt 1 ] || [ $# -gt 4 ]; then
        print_error "Invalid number of arguments"
        echo ""
        show_usage
        exit 1
    fi
}

parse_arguments() {
    local app_path="$1"
    local domain1="${2:-$DEFAULT_DOMAIN_1}"
    local domain2="${3:-$DEFAULT_DOMAIN_2}"
    local port="${4:-$DEFAULT_PORT}"

    # Set global variables
    TEST_DOMAIN_1="$domain1"
    TEST_DOMAIN_2="$domain2"
    TEST_PORT="$port"

    print_info "Test configuration:"
    print_info "  App path: $app_path"
    print_info "  Domain 1: $TEST_DOMAIN_1"
    print_info "  Domain 2: $TEST_DOMAIN_2"
    print_info "  Port: $TEST_PORT"
    echo ""
}

validate_app_directory() {
    local app_path="$1"

    if [ ! -d "$app_path" ]; then
        print_error "Directory not found: $app_path"
        exit 1
    fi

    if [ ! -f "$app_path/docker-compose.yml" ]; then
        print_error "docker-compose.yml not found in $app_path"
        exit 1
    fi

    print_success "Found docker-compose.yml in $app_path" >&2
}

# Resolve the app path so the script works regardless of the caller's cwd.
# Tries absolute, then relative to the current working directory, then
# relative to the script directory. Returns the original argument when
# nothing matches so validate_app_directory can emit the canonical error.
resolve_app_path() {
    local app_path="$1"

    if [[ "$app_path" == /* ]]; then
        echo "$app_path"
    elif [ -f "$app_path/docker-compose.yml" ]; then
        (cd "$app_path" && pwd)
    elif [ -f "$SCRIPT_DIR/$app_path/docker-compose.yml" ]; then
        echo "$SCRIPT_DIR/$app_path"
    else
        echo "$app_path"
    fi
}

# ============================================================================
# URL Configuration Functions
# ============================================================================

build_test_url() {
    local domain="$1"
    local port="$2"

    echo "http://${domain}:${port}"
}

# ============================================================================
# Docker Operations
# ============================================================================

get_main_container_name() {
    local app_path="$1"
    local compose_file="$app_path/docker-compose.yml"

    # Find the main application container by checking which running containers have port mappings
    # This is a positive selection approach: query Docker directly for containers with exposed ports

    # Step 1: Get all container names from the docker-compose file
    local all_containers=$(grep "container_name:" "$compose_file" | sed 's/.*container_name:[[:space:]]*//; s/[[:space:]]*$//')

    # Step 2: For each container, check if it has port mappings and get the lowest host port
    local containers_with_ports=()

    while IFS= read -r container_name; do
        [ -z "$container_name" ] && continue

        # Check if container exists and get its port mappings
        # Format: "127.0.0.1:8080->80/tcp", "0.0.0.0:8080->80/tcp", ":::8080->80/tcp" or "[::]:8080->80/tcp". A compose
        # file may publish on 127.0.0.1 only: LimeSurvey's, SuiteCRM's and the Customer Kit's do.
        local ports=$(docker ps --filter "name=^${container_name}$" --format "{{.Ports}}" 2>/dev/null)

        if [ -n "$ports" ]; then
            # Every host port the container is published on
            # Port format examples: "0.0.0.0:8080->80/tcp", "0.0.0.0:8080->80/tcp, 0.0.0.0:8443->443/tcp"
            local host_port
            for host_port in $(echo "$ports" | grep -oE '(0\.0\.0\.0|127\.0\.0\.1|::|\[::\]):[0-9]+->' | grep -oE ':[0-9]+->' | grep -oE '[0-9]+' | sort -un); do
                containers_with_ports+=("${host_port}:${container_name}")
            done
        fi
    done <<< "$all_containers"

    # Step 3: If we found containers with ports, select the one published on the test's own port (the URL the test
    # changes), else the one with the lowest port number
    if [ ${#containers_with_ports[@]} -gt 0 ]; then
        local entry
        for entry in "${containers_with_ports[@]}"; do
            if [ -n "${TEST_PORT:-}" ] && [ "${entry%%:*}" = "$TEST_PORT" ]; then
                echo "${entry#*:}"
                return 0
            fi
        done
        # Sort by port number and get the container name with the lowest port
        local selected=$(printf '%s\n' "${containers_with_ports[@]}" | sort -n | head -1 | cut -d: -f2-)
        echo "$selected"
        return 0
    fi

    # Step 4: Fallback to old exclusion-based logic for backward compatibility
    # This handles cases where containers aren't running yet
    print_warning "No running containers with port mappings found, falling back to exclusion-based detection" >&2

    local container_name=$(grep "container_name:" "$compose_file" | grep -v -E "(mariadb|mysql|postgres|_db|redis)" | head -1 | sed 's/.*container_name:[[:space:]]*//; s/[[:space:]]*$//')

    if [ -z "$container_name" ]; then
        # Final fallback: just get the first container_name
        container_name=$(grep "container_name:" "$compose_file" | head -1 | sed 's/.*container_name:[[:space:]]*//; s/[[:space:]]*$//')
    fi

    echo "$container_name"
}

# docker_compose_up and docker_compose_down return 1 when Compose fails, with its own message on the screen. Look at
# their status: run_url_update_test runs in an if, where set -e doesn't stop it (D504-81).
docker_compose_up() {
    local app_path="$1"
    local domain="$2"
    local port="$3"

    print_step "Starting application with $COMPOSE..."
    cd "$app_path"
    # Export environment variables for docker-compose substitution
    export TEST_DOMAIN="$domain"
    export TEST_PORT="$port"
    # New volumes start like new cluster disks, as with start.sh, unless --docker-volumes was given.
    if [ "$DOCKER_VOLUMES" = true ]; then
        print_warning "--docker-volumes: new volumes get Docker's copy of the image's files, owner and mode. A cluster never does this."
    else
        if ! python3 -c 'import json' >/dev/null 2>&1; then
            print_error "test.sh needs python3 to make new volumes like new cluster disks (or run it with --docker-volumes)"
            exit 1
        fi
        # shellcheck source=lib/new-disk-volumes.sh
        . "$SCRIPT_DIR/lib/new-disk-volumes.sh"
        # shellcheck disable=SC2119  # no Compose options: the project in this folder, as docker-compose up sees it
        if ! prepare_new_disk_volumes; then
            print_error "Could not make the new volumes like new cluster disks, so nothing was started. --docker-volumes starts on Docker's copies of the image instead, which a cluster never does."
            exit 1
        fi
    fi
    local rc=0
    clv_compose up -d || rc=$?
    cd - > /dev/null
    if [ "$rc" -ne 0 ]; then
        print_error "Docker Compose couldn't start the application"
        return 1
    fi
    print_success "Application started"
}

docker_compose_down() {
    local app_path="$1"

    print_step "Stopping application..."
    cd "$app_path"
    local rc=0
    clv_compose down || rc=$?
    cd - > /dev/null
    if [ "$rc" -ne 0 ]; then
        print_error "Docker Compose couldn't stop the application"
        return 1
    fi
    print_success "Application stopped"
}

wait_for_container_ready() {
    local container_name="$1"
    local max_wait="${2:-60}"
    local wait_count=0

    print_step "Waiting for container to be ready..."

    while [ $wait_count -lt $max_wait ]; do
        if docker ps --filter "name=${container_name}" --filter "status=running" | grep -q "$container_name"; then
            # Container is running, wait a bit more for initialization
            sleep 5
            print_success "Container is ready"
            return 0
        fi

        wait_count=$((wait_count + 1))
        echo -n "."
        sleep 1
    done

    echo ""
    print_error "Container failed to become ready after ${max_wait} seconds"
    return 1
}

# http_port_of: the host port of the app's web server, from `docker port` output on stdin ("80/tcp -> 0.0.0.0:8080",
# "8069/tcp -> [::]:8080", "8080/tcp -> 127.0.0.1:8080"): the one 80/tcp is published on, else the one the compose file
# publishes on the test's own port, $TEST_PORT (LimeSurvey's and ownCloud's 8080, Odoo's 8069). Status 1, and nothing
# printed, when it has neither. Not the first port listed: for AI Studio that is SSH's (D503-208).
# Use sed and awk instead of grep -P for macOS compatibility.
http_port_of() {
    local mappings host_port
    mappings="$(sed -nE 's#^([0-9]+)/tcp -> .*:([0-9]+)$#\1 \2#p')"
    host_port="$(awk '$1 == 80 { print $2; exit }' <<< "$mappings")"
    [ -n "$host_port" ] || host_port="$(awk -v p="${TEST_PORT:-}" 'p != "" && $2 == p { print $2; exit }' <<< "$mappings")"
    [ -n "$host_port" ] || return 1
    echo "$host_port"
}

# Wait for application to be fully initialized by polling HTTP endpoint
wait_for_app_ready() {
    local container_name="$1"
    local max_wait="${2:-180}"  # Default 3 minutes for apps like Moodle
    local wait_count=0
    local check_interval=5
    local port=""

    print_step "Waiting for application to be fully initialized..."

    while [ $wait_count -lt $max_wait ]; do
        # The app's web port (http_port_of), looked up on every try: a container that restarts has none for a moment.
        port="$(docker port "$container_name" 2>/dev/null | http_port_of)" || port=""
        # Try to make an HTTP request to the application. An image's stand-in, which answers while the app is being
        # set up or upgraded, says so in an X-Clouve-Standin header and doesn't count as the application.
        if [ -n "$port" ] && headers="$(curl -sf -D - -o /dev/null "http://localhost:${port}/" 2>/dev/null)" &&
            ! grep -qi '^x-clouve-standin:' <<< "$headers"; then
            echo ""
            print_success "Application is ready and responding to HTTP requests on port $port"
            return 0
        fi

        wait_count=$((wait_count + check_interval))
        echo -n "."
        sleep $check_interval
    done

    echo ""
    if [ -z "$port" ]; then
        print_error "$container_name publishes neither 80/tcp nor a port on the test's own port ($TEST_PORT), so no web port was asked"
    fi
    print_error "Application failed to become ready after ${max_wait} seconds"
    return 1
}

# ============================================================================
# Log Verification
# ============================================================================

# takes_test_domain APP_PATH: the app's docker-compose.yml uses ${TEST_DOMAIN} outside a comment, so the URL test.sh
# changes reaches the app. AI Studio's and the bundles' don't: they have no URL to change, and only their start is
# tested (D503-208).
takes_test_domain() {
    grep -v '^[[:space:]]*#' "$1/docker-compose.yml" | grep -qF '${TEST_DOMAIN'
}

# url_change_line APP: the whole line APP's image logs when a start finds another URL in its environment than the one
# the site had, as an extended regular expression, matched with the colours taken out. APP is the app's folder name.
# Only the image's own line counts: a line every start prints, such as "Checking if MOODLE_URL has changed...", is
# none (D503-207). Status 1 for an app that isn't here: an app that takes ${TEST_DOMAIN} needs its line here first.
url_change_line() {
    case "$1" in
        gibbon | moodle | odoo) echo '^  ✓ URL has changed!$' ;;        # their installer/update-config.sh
        owncloud) echo '^\[INFO\] URL has changed!$' ;;                   # installer/entrypoint.sh
        wordpress) echo '^\[INFO\] WordPress URL has changed:$' ;;        # installer/entrypoint.sh
        nextcloud) echo '^\[nextcloud\] Nextcloud URL has changed: .+ -> .+$' ;;   # installer/nextcloud-config.sh
        limesurvey) echo '^\[limesurvey\] PUBLIC_URL has changed$' ;;    # installer/site.sh
        suitecrm) echo "^\\[suitecrm\\] the site address in SuiteCRM's settings is now .+$" ;;   # installer/entrypoint.sh
        *) return 1 ;;
    esac
}

check_logs_for_url_change() {
    local container_name="$1"
    local old_url="$2"
    local new_url="$3"
    local change_line="$4"   # url_change_line's line for this app

    print_step "Checking container logs for URL change detection..."

    # Get recent logs (last 100 lines), with the colours taken out
    local logs
    logs=$(docker logs --tail 100 "$container_name" 2>&1 | sed "s/$(printf '\033')\[[0-9;]*m//g")

    # Look for URL change indicators
    local found_change=false

    # Only the image's own line for a change it found counts, matched whole (url_change_line).
    if [ -n "$change_line" ] && grep -qE "$change_line" <<< "$logs"; then
        found_change=true
        print_success "Found URL change detection in logs: $(grep -E "$change_line" <<< "$logs" | tail -n 1)"
    fi

    # Escape special characters in URLs for grep (use -F for fixed string matching)
    if echo "$logs" | grep -qF "$old_url"; then
        print_info "Found old URL in logs: $old_url"
    fi

    if echo "$logs" | grep -qF "$new_url"; then
        print_info "Found new URL in logs: $new_url"
    fi

    # Display relevant log excerpts
    echo ""
    print_info "Relevant log excerpts:"
    echo "----------------------------------------"
    echo "$logs" | grep -E "(URL|url|Checking|Updating|changed|site address)" | tail -20
    echo "----------------------------------------"
    echo ""

    if [ "$found_change" = true ]; then
        return 0
    else
        print_warning "Could not find explicit URL change detection message in logs"
        print_info "This might be normal if the URL didn't actually change"
        return 1
    fi
}

# ============================================================================
# Cleanup
# ============================================================================

cleanup() {
    local app_path="$1"

    print_header "Cleanup"

    # Stop any running containers
    print_step "Stopping application..."
    cd "$app_path"
    local rc=0
    clv_compose down || rc=$?
    cd - > /dev/null

    # Unset environment variables
    unset TEST_DOMAIN
    unset TEST_PORT

    if [ "$rc" -ne 0 ]; then
        print_warning "Docker Compose couldn't stop the application, so some of its containers may still run"
        return 0
    fi
    print_success "Cleanup complete"
}

# compose_failed APP_PATH VERB: the end of a test in which Compose couldn't start or stop the app.
compose_failed() {
    cleanup "$1"
    print_header "Test Summary"
    print_error "✗ TEST FAILED: Docker Compose couldn't $2 $1 (its own message is above)"
}

# ============================================================================
# Main Test Logic
# ============================================================================

run_url_update_test() {
    local app_path="$1"

    print_header "Docker Application URL Update Test"
    print_info "Testing application: $app_path"

    # Step 1: Validate
    print_header "Step 1: Validation"
    validate_app_directory "$app_path"

    # Step 2: Get container name
    print_header "Step 2: Get Container Information"
    local container_name=$(get_main_container_name "$app_path")
    print_info "Main container: $container_name"

    # The line this app's image logs when it finds a new URL, or none when the app takes no URL from test.sh: then
    # only its start is tested (D503-207, D503-208).
    local app_name change_line=""
    app_name="$(basename "$app_path")"
    if takes_test_domain "$app_path"; then
        if ! change_line="$(url_change_line "$app_name")"; then
            print_error "test.sh doesn't know the line $app_name logs when it finds a new URL: add it to url_change_line"
            return 1
        fi
    fi

    # Step 3: Build test URLs
    local url_1=$(build_test_url "$TEST_DOMAIN_1" "$TEST_PORT")
    local url_2=$(build_test_url "$TEST_DOMAIN_2" "$TEST_PORT")
    print_info "Test URL 1 (initial): $url_1"
    print_info "Test URL 2 (changed): $url_2"

    # Step 4: Start application with initial URL
    print_header "Step 3: Start Application (Initial URL)"
    print_info "Starting with URL: $url_1"
    if ! docker_compose_up "$app_path" "$TEST_DOMAIN_1" "$TEST_PORT"; then
        compose_failed "$app_path" start
        return 1
    fi
    local ready=true
    wait_for_container_ready "$container_name" 90 || ready=false
    [ "$ready" = false ] || wait_for_app_ready "$container_name" "$FIRST_START_WAIT" || ready=false

    if [ "$ready" = false ] && [ -n "$change_line" ]; then
        print_error "The first start never answered, so changing the URL now could stop an install part way: the test stops here"
        docker_compose_down "$app_path"
        cleanup "$app_path"
        print_header "Test Summary"
        print_error "✗ TEST FAILED: $app_path didn't answer on its web port at the first URL"
        return 1
    fi

    if [ -z "$change_line" ]; then
        print_header "Steps 4 to 7: skipped"
        print_info "$app_path takes no URL from test.sh (its docker-compose.yml has no \${TEST_DOMAIN}), so there's no URL to change"
        docker_compose_down "$app_path"
        cleanup "$app_path"
        print_header "Test Summary"
        if [ "$ready" = true ]; then
            print_success "✓ TEST PASSED (start only): $app_path started and answered on its web port; it has no URL to change"
            return 0
        fi
        print_error "✗ TEST FAILED: $app_path didn't answer on its web port"
        return 1
    fi

    # Step 5: Stop the application
    print_header "Step 4: Stop Application"
    if ! docker_compose_down "$app_path"; then
        compose_failed "$app_path" stop
        return 1
    fi

    # Step 6: Restart with changed URL
    print_header "Step 5: Restart Application (Changed URL)"
    print_info "Starting with new URL: $url_2"
    if ! docker_compose_up "$app_path" "$TEST_DOMAIN_2" "$TEST_PORT"; then
        compose_failed "$app_path" start
        return 1
    fi
    wait_for_container_ready "$container_name" 90
    wait_for_app_ready "$container_name" 180

    # Step 7: Check logs for URL change detection
    print_header "Step 6: Verify URL Change Detection"
    local test_passed=false
    if check_logs_for_url_change "$container_name" "$url_1" "$url_2" "$change_line"; then
        test_passed=true
    fi

    # Step 8: Test reverse change (optional)
    print_header "Step 7: Test Reverse URL Change (Optional)"
    print_info "Changing URL back to original domain..."

    # Stop the application
    if ! docker_compose_down "$app_path"; then
        compose_failed "$app_path" stop
        return 1
    fi

    # Restart with original URL
    if ! docker_compose_up "$app_path" "$TEST_DOMAIN_1" "$TEST_PORT"; then
        compose_failed "$app_path" start
        return 1
    fi
    wait_for_container_ready "$container_name" 90
    wait_for_app_ready "$container_name" 180

    # Check logs again
    if check_logs_for_url_change "$container_name" "$url_2" "$url_1" "$change_line"; then
        print_success "Reverse URL change also detected successfully"
    fi

    # Step 9: Cleanup
    docker_compose_down "$app_path"
    cleanup "$app_path"

    # Step 10: Print summary
    print_header "Test Summary"
    echo ""
    print_info "Application: $app_path"
    print_info "Test URL 1 (initial): $url_1"
    print_info "Test URL 2 (changed): $url_2"
    echo ""

    if [ "$test_passed" = true ]; then
        print_success "✓ TEST PASSED: URL change detection is working correctly"
        echo ""
        return 0
    else
        print_error "✗ TEST FAILED: URL change detection may not be working"
        print_info "Please check the application logs manually"
        echo ""
        return 1
    fi
}

# ============================================================================
# Main Entry Point
# ============================================================================

main() {
    # Validate arguments
    validate_arguments "$@"

    # Parse arguments and set global configuration
    parse_arguments "$@"

    if ! COMPOSE="$(clv_compose_command)"; then
        print_error "Docker Compose isn't installed: this machine has neither the docker compose plugin nor docker-compose"
        exit 1
    fi

    # Resolve app path: absolute, relative to cwd, or relative to SCRIPT_DIR.
    local app_path
    app_path="$(resolve_app_path "$1")"

    # Run the test
    if run_url_update_test "$app_path"; then
        exit 0
    else
        exit 1
    fi
}

# The arguments, read before anything runs (D503-1301). -h or --help anywhere prints the usage, status 0.
# --docker-volumes may come anywhere; the other arguments keep their positions. Any other word that starts with -,
# more than four other arguments, a domain that isn't a host name or a port that isn't a number from 1 to 65535 is
# refused with status 2, before Compose or docker runs.
refuse_argument() {
    print_error "$1. Nothing was changed." >&2
    show_usage >&2
    exit 2
}
for arg in "$@"; do
    case "$arg" in
        -h | --help)
            show_usage
            exit 0
            ;;
    esac
done
DOCKER_VOLUMES=false
ARGS=()
for arg in "$@"; do
    case "$arg" in
        --docker-volumes) DOCKER_VOLUMES=true ;;
        -*) refuse_argument "test.sh takes no option $arg (only --docker-volumes, and -h or --help)" ;;
        *) ARGS+=("$arg") ;;
    esac
done
if [ ${#ARGS[@]} -gt 4 ]; then
    refuse_argument "test.sh takes at most four arguments besides --docker-volumes; it was given ${#ARGS[@]}"
fi
HOST_NAME_RE='^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$'
for i in 1 2; do
    if [ ${#ARGS[@]} -gt "$i" ] && { [ ${#ARGS[$i]} -gt 253 ] || ! [[ "${ARGS[$i]}" =~ $HOST_NAME_RE ]]; }; then
        refuse_argument "domain$i must be a host name, such as t$i.test.clv"
    fi
done
if [ ${#ARGS[@]} -gt 3 ] && { ! [[ "${ARGS[3]}" =~ ^[1-9][0-9]{0,4}$ ]] || [ "${ARGS[3]}" -gt 65535 ]; }; then
    refuse_argument "port must be a number from 1 to 65535"
fi

# Run main function
main ${ARGS[@]+"${ARGS[@]}"}



