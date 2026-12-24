#!/usr/bin/env bash
# The programs LimeSurvey's and SuiteCRM's starts run get none of the start's passwords (I2, release 5.0.3,
# design-kit.md "m3, I2 and the exec-time environment"). Each start runs again in tini's child with the container's
# whole environment, and until it unsets the passwords any program it starts would hold them. The poller in
# admin-password.test.sh catches such a program only when it runs long enough; this test catches it every time.
#
# A stand-in for each program in PROGS, first on the images' PATH (/usr/local/sbin, which both images leave empty),
# writes down which of the start's password variables it was started with, by name only, and then runs the real
# program. The start runs with no network and made-up passwords until it waits for its database. The signal writer's
# steps (installer/clouve-signal.sh) count like any other: since D503-771 each starts with PATH alone.
# A control: the stand-ins saw the start's own rm (LimeSurvey's flags, SuiteCRM's /run/clouve-www), so the probe
# works. Needs Docker. About 30 seconds.
#
#   bash tests/start-exec-env.test.sh [--image limesurvey=<ref>] [--image suitecrm=<ref>] [limesurvey|suitecrm]...

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

usage() {
  echo "usage: bash tests/start-exec-env.test.sh [--image limesurvey=<ref>] [--image suitecrm=<ref>] [limesurvey|suitecrm]..." >&2
  exit 2
}

declare -A IMAGE=([limesurvey]=r0.clv.zone/e2eorg/limesurvey:latest [suitecrm]=r0.clv.zone/e2eorg/suitecrm:latest)
APPS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --image)
      [[ "${2:-}" == limesurvey=?* || "${2:-}" == suitecrm=?* ]] || usage
      IMAGE[${2%%=*}]=${2#*=}
      shift ;;
    limesurvey | suitecrm) APPS+=("$1") ;;
    *) usage ;;
  esac
  shift
done
[ "${#APPS[@]}" -gt 0 ] || APPS=(limesurvey suitecrm)

PROGS=(rm cat php mkdir chmod chown mv cp ln touch stat find mktemp dd setsid env timeout sleep id)
# The start's secrets in either image, by name.
SECRETS=(ADMIN_PASSWORD DB_PASSWORD CLOUVE_OPS_PASSWORD SUITECRM_LINK_CLIENT_SECRET SUITECRM_ADMIN_PASSWORD
  SUITECRM_DB_PASSWORD DATABASE_PASSWORD CLV_CRM_LINK_SECRET)
PREFIX="${START_EXEC_ENV_PREFIX:-seenv-$$}"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS $1"; }
fail() {
  FAIL=$((FAIL + 1))
  echo "  FAIL $1"
  shift
  local l
  for l in "$@"; do echo "       $l"; done
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/start-exec-env.XXXXXX")" || exit 1
CONTAINERS=()
cleanup() {
  local c
  for c in "${CONTAINERS[@]}"; do docker rm -f "$c" > /dev/null 2>&1; done
  rm -rf -- "$WORK"
}
trap cleanup EXIT

# The stand-in: shell builtins only (it stands in for programs it might otherwise call), names never values.
mkdir -m 755 "$WORK/sbin"
cat > "$WORK/sbin/probe" << EOF
#!/bin/sh
p=\${0##*/}
held=""
for v in ${SECRETS[*]}; do
  eval "[ -n \"\\\${\$v+x}\" ]" && held="\$held \$v"
done
printf '%s %s%s :: %s\n' "\$p" "\$PPID" "\${held:- -}" "\$*" > "/tmp/.seenv.\$p.\$\$" 2> /dev/null
for d in /usr/local/bin /usr/sbin /usr/bin /sbin /bin; do
  [ -x "\$d/\$p" ] && exec "\$d/\$p" "\$@"
done
echo "start-exec-env stand-in: no \$p on the path" >&2
exit 127
EOF
chmod 755 "$WORK/sbin/probe"
for p in "${PROGS[@]}"; do ln -s probe "$WORK/sbin/$p"; done

# run_start APP ENV...: starts APP's image with the stand-ins and ENV, waits until a record of the control's rm is
# there (at most 60 s), and leaves every record in $WORK/APP.records.
run_start() {
  local app=$1 c="$PREFIX-$1" control i
  shift
  case "$app" in
    limesurvey) control=/run/clouve-limesurvey-restoring ;;
    suitecrm) control=/run/clouve-www ;;
  esac
  CONTAINERS+=("$c")
  docker rm -f "$c" > /dev/null 2>&1
  # A hog run (bin/run-hog) names its CPU slot in HOG_CPUSET, and the container runs there too.
  if ! docker run -d --name "$c" ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --network none -v "$WORK/sbin:/usr/local/sbin:ro" \
      "$@" "${IMAGE[$app]}" > /dev/null; then
    fail "$app: the image starts (${IMAGE[$app]})"
    return 1
  fi
  : > "$WORK/$app.records"
  for ((i = 0; i < 60; i++)); do
    # Each record's first line, read by the shell itself (a cat would be a stand-in and add records of its own): a
    # program's arguments can span lines (the signal writer's script since D503-771), and the names it held are on the
    # first.
    # shellcheck disable=SC2016  # for the container's sh
    docker exec "$c" sh -c 'for f in /tmp/.seenv.*; do [ -f "$f" ] && { IFS= read -r l < "$f" || [ -n "$l" ]; } && printf "%s\n" "$l"; done' \
      > "$WORK/$app.records" 2> /dev/null
    grep -F -e " :: " "$WORK/$app.records" | grep -F -e "$control" > /dev/null && break
    sleep 1
  done
  docker rm -f "$c" > /dev/null 2>&1
  return 0
}

check_app() {
  local app=$1 control held
  case "$app" in
    limesurvey) control=/run/clouve-limesurvey-restoring ;;
    suitecrm) control=/run/clouve-www ;;
  esac
  if grep -E "^rm [0-9]+ .* :: .*$control" "$WORK/$app.records" > /dev/null; then
    pass "$app: the stand-ins saw the start's own rm of $control (the probe works)"
  else
    fail "$app: the stand-ins saw the start's own rm of $control (the probe works)" \
      "records: $(wc -l < "$WORK/$app.records")"
  fi
  # A record is "PROG PPID - :: ARGS" when it held none, else "PROG PPID NAME... :: ARGS".
  held="$(grep -v -E '^[a-z]+ [0-9]+ - :: ' "$WORK/$app.records" | cut -c1-200)"
  if [ -z "$held" ]; then
    pass "$app: no program the start ran was given a password ($(wc -l < "$WORK/$app.records") runs; the signal writer's included)"
  else
    local lines=()
    mapfile -t lines <<< "$held"
    fail "$app: no program the start ran was given a password" "${lines[@]}"
  fi
}

for app in "${APPS[@]}"; do
  echo "$app (${IMAGE[$app]})"
  case "$app" in
    limesurvey)
      run_start limesurvey -e DB_HOST=seenv-nowhere -e DB_PASSWORD=probe-db -e ADMIN_PASSWORD=probe-admin \
        -e CLOUVE_OPS_PASSWORD=probe-ops -e SUITECRM_LINK_CLIENT_SECRET=probe-link -e PUBLIC_URL=http://localhost:8080 &&
        check_app limesurvey ;;
    suitecrm)
      run_start suitecrm -e DATABASE_HOST=seenv-nowhere -e DATABASE_NAME=suitecrm -e DATABASE_USER=suitecrm \
        -e DATABASE_PASSWORD=probe-db -e SUITECRM_ADMIN_PASSWORD=probe-admin -e CLOUVE_OPS_PASSWORD=probe-ops \
        -e CLV_CRM_LINK_SECRET=probe-link -e SUITECRM_URL=http://localhost:8080 &&
        check_app suitecrm ;;
  esac
done

echo
echo "start-exec-env: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
