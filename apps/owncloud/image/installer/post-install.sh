# shellcheck shell=bash
# /etc/post_install.d/10-clouve-installed.sh: ownCloud's install step sources it as root right after its install or
# migrate: Clouve's installer/30-install.sh in the first install's step (installer/first-install.sh), and upstream's
# 30-install.sh at every start. After a first install that the wrapper let through (CLOUVE_FIRST_INSTALL=1, which only
# the first install's step has; installer/entrypoint.sh) and that ownCloud now reports installed,
# it writes the install gate's S/installed, which removes S/installing: from here on no start installs this site
# again (installer/install-gate.sh). When ownCloud doesn't report itself installed, or the record can't be written, the
# start ends here, before Apache: a site that served unrecorded would be removed by the next start's redo, and one
# that isn't installed would serve ownCloud's setup page to anyone. The exit ends the first install's step with status
# 1, which ends the start (the wrapper runs under set -e) and the container, and the next start runs the install again.
# The work runs in a subshell, so nothing of it stays in the step's shell.
if [[ "${CLOUVE_FIRST_INSTALL:-}" == 1 ]]; then
  if ! (
    # shellcheck source=apps/owncloud/image/installer/install-gate.sh
    . /clouve/app/installer/install-gate.sh
    GATE_TOP=/mnt/data
    if ! /usr/bin/owncloud installed; then
      echo "[clouve-start] ERROR: ownCloud doesn't report itself installed after its install, so the start stops here and nothing serves: the next start installs again" >&2
      exit 1
    fi
    gate_set installed || exit 1
    echo "[clouve-start] ownCloud's first install has finished, and it is recorded in $GATE_TOP/$GATE_STATE_NAME/installed"
  ); then
    exit 1
  fi
fi
