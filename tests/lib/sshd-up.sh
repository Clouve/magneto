#!/bin/bash
# sshd_up CONTAINER [SECONDS]: 0 once the clouve-ops sshd listens on port 22 in CONTAINER; 1 when SECONDS (default 60)
# run out first, or the container isn't there. An app's start sets sshd going just before its web server, and sshd makes
# its host keys first, so on a busy machine the app can answer before sshd does (release 5.0.4). A test waits for this
# before its first SSH session.
sshd_up() {
  local end=$((SECONDS + ${2:-60}))
  until docker exec "$1" bash -c '</dev/tcp/127.0.0.1/22' >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
}
