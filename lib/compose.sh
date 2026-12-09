#!/bin/bash
# lib/compose.sh: Docker Compose for the management scripts (start.sh, stop.sh, logs.sh, status.sh and test.sh).
#
# Docker Compose v2 and later come as a plugin of the docker command (`docker compose`). Some machines have only the
# standalone `docker-compose` instead (Compose v1, or a v2 install without the plugin). The scripts run the plugin when
# Docker has it, and docker-compose otherwise, the same choice lib/new-disk-volumes.sh's nd_compose makes.
#
# Source this file. It only defines functions and changes no shell option. It runs on bash 3.2 (the version macOS ships).
#
#   clv_compose_command   prints the command the scripts run, "docker compose" or "docker-compose", for their checks
#                         and hints; status 1, printing nothing, when this machine has neither
#   clv_compose ARGS...   runs Compose with ARGS, and returns its status

clv_compose_command() {
    if docker compose version >/dev/null 2>&1; then
        printf 'docker compose\n'
    elif command -v docker-compose >/dev/null 2>&1; then
        printf 'docker-compose\n'
    else
        return 1
    fi
}

clv_compose() {
    if docker compose version >/dev/null 2>&1; then
        docker compose "$@"
    else
        docker-compose "$@"
    fi
}
