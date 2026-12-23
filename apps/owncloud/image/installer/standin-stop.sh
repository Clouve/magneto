# shellcheck shell=bash
# /etc/pre_server.d/10-clouve-standin-stop.sh: Clouve's server.sh (a copy of upstream's /usr/bin/server, which the
# wrapper, installer/entrypoint.sh, execs as its last step) sources it as root right before "Starting apache
# daemon...". The wrapper has already ended the set-up's limit (D503-381, install-gate.sh) and the stand-in by then,
# so here both calls find nothing to end and return at once. They stay for a start that reaches ownCloud's own server
# step another way, such as `owncloud server` run by hand in the container: the stand-in's page would hold port 8080,
# and Apache couldn't take it. standin_stop ends the stand-in by its pid file and waits until port 8080 is free.
# server.sh runs under set -e: nothing here ends it (both return 0).
STANDIN_PORT=8080
# shellcheck source-path=SCRIPTDIR source=install-gate.sh
. /clouve/app/installer/install-gate.sh
# shellcheck source-path=SCRIPTDIR source=../standin/standin.sh
. /clouve/standin/standin.sh
gate_limit_end
standin_stop
