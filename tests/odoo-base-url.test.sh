#!/bin/bash
# Odoo's own address behind the site's proxy (D504-24). Odoo keeps the address it puts in its emails and links in
# web.base.url. The start sets it from ODOO_URL (https:// on the platform), and until 5.0.4 the next sign-in by an admin
# set it again to the address Odoo itself was asked at: http://<host>, since TLS ends at the proxy and odoo.conf had no
# proxy_mode, or http://odoo:8069 when a container of the deployment signed in. And with no proxy_mode every visitor
# had the proxy's address, so ten wrong passwords from one person locked everybody out of the sign-in for a minute.
# The image now writes proxy_mode = True, and update-config.sh sets web.base.url.freeze with web.base.url.
#
# One site, on new volumes, with ODOO_URL=https://erp.example.test, and Odoo asked directly with the headers Traefik
# sends (it drops a client's own X-Forwarded-* and writes X-Forwarded-Host, -Proto, -For and -Port):
#   - an admin's sign-in through the proxy leaves web.base.url https; so does one from inside the deployment, with no
#     such header, and one through another address of the site's;
#   - Odoo takes the visitor's address from the proxy: ten wrong passwords from one address stop that address, and an
#     admin at another still signs in; the addresses are the ones in Odoo's log;
#   - a request with no X-Forwarded-Host (the health check, the AI Assistant) is answered as before, and an
#     X-Forwarded-For it brings along is not taken;
#   - a start with a new ODOO_URL gives web.base.url the new address, and a start with none leaves it as it is. There
#     web.base.url.freeze is taken out first, so an admin's sign-in sets the address, and with proxy_mode it sets https.
# With --image odoo-old=REF, the site is first made by that image and signed in to: web.base.url is http there, and
# this image's first start puts it right.
# Usage: bash tests/odoo-base-url.test.sh [--image odoo=REF] [--image odoo-postgres=REF] [--image odoo-old=REF]
# Exit: 0 every check passes, 1 one fails, 2 it can't run. Containers, networks and volumes are odoo-url-<pid>-*.
set -uo pipefail
# shellcheck source=lib/docker-log-wait.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/docker-log-wait.sh"

IMG_ODOO=r0.clv.zone/e2eorg/odoo:latest IMG_PG=r0.clv.zone/e2eorg/odoo-postgres:latest IMG_OLD=""
usage() { sed -n 's/^# \(Usage:.*\)/\1/p' "${BASH_SOURCE[0]}" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1 ${2:-}" in
    "--image odoo="?*) IMG_ODOO="${2#*=}" ;;
    "--image odoo-postgres="?*) IMG_PG="${2#*=}" ;;
    "--image odoo-old="?*) IMG_OLD="${2#*=}" ;;
    *) usage ;;
  esac
  shift 2
done
for img in "$IMG_ODOO" "$IMG_PG" ${IMG_OLD:+"$IMG_OLD"}; do
  docker image inspect "$img" >/dev/null 2>&1 || { echo "$img isn't here: ./build.sh odoo first" >&2; exit 2; }
done

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       expected: %s\n       actual:   %s\n' "$2" "$3"; fi; }

P="odoo-url-$$" APP="odoo-url-$$-app" DB="odoo-url-$$-db"
cleanup() {
  docker rm -f "$APP" "$DB" >/dev/null 2>&1
  docker network rm "$P-net" >/dev/null 2>&1
  docker volume rm -f "$P-data" "$P-addons" "$P-pg" >/dev/null 2>&1
  return 0
}
trap cleanup EXIT
rand() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }
DB_PASS="$(rand)" ADMIN_PASS="T-$(rand)" MASTER_PASS="$(rand)"
export DB_PASS ADMIN_PASS MASTER_PASS

docker network create --internal "$P-net" >/dev/null || exit 2
# shellcheck disable=SC2086  # HOG_CPUSET's option is one word or none
docker run -d --pull=never --name "$DB" --network "$P-net" ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -e POSTGRES_DB=postgres \
  -e POSTGRES_USER=odoo -e POSTGRES_PASSWORD="$DB_PASS" -v "$P-pg:/var/lib/postgresql" "$IMG_PG" >/dev/null || exit 2

# start IMAGE URL: a new container on the site's volumes with ODOO_URL=URL ("" leaves it out), and waits until Odoo
# answers (not the stand-in, which answers /web/login with 503).
start() {
  local url=() end
  [ -z "$2" ] || url=(-e "ODOO_URL=$2")
  docker rm -f "$APP" >/dev/null 2>&1
  # shellcheck disable=SC2086
  docker run -d --pull=never --name "$APP" --network "$P-net" ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -e ODOO_DB_HOST="$DB" \
    -e ODOO_DB_USER=odoo -e ODOO_DB_PASSWORD="$DB_PASS" -e ODOO_MASTER_PASSWORD="$MASTER_PASS" -e ODOO_DB_NAME=odoo \
    -e ODOO_ADMIN_EMAIL=admin@example.com -e ODOO_ADMIN_PASSWORD="$ADMIN_PASS" ${url[@]+"${url[@]}"} \
    -v "$P-data:/var/lib/odoo" -v "$P-addons:/mnt/extra-addons" "$1" >/dev/null || return 1
  end=$((SECONDS + 300))
  while (( SECONDS < end )); do
    [ "$(docker exec "$APP" curl -s -o /dev/null -m 10 -w '%{http_code}' http://localhost:8069/web/login 2>/dev/null)" = 200 ] && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$APP" 2>/dev/null)" = true ] || return 1
    sleep 1
  done
  return 1
}
param() { docker exec "$DB" psql -U odoo -d odoo -Atc "SELECT value FROM ir_config_parameter WHERE key = '$1'" 2>&1; }
# via CLIENT HOST: curl's options for the headers Traefik sends for a visitor at CLIENT who asked for https://HOST.
via() { VIA=(-H "Host: $2" -H "X-Forwarded-Host: $2" -H "X-Forwarded-Proto: https" -H "X-Forwarded-Port: 443" -H "X-Forwarded-For: $1" -H "X-Real-Ip: $1"); }
# sign_in PASSWORD [CURL OPTION...]: "uid <n>", or "refused". The password goes in on stdin.
sign_in() {
  local pw="$1" out; shift
  out="$(printf '{"jsonrpc":"2.0","params":{"db":"odoo","login":"admin@example.com","password":"%s"}}' "$pw" |
    docker exec -i "$APP" curl -s -m 60 -H 'Content-Type: application/json' "$@" --data-binary @- http://localhost:8069/web/session/authenticate)"
  python3 -I -c 'import json, sys
try: r = json.load(sys.stdin).get("result") or {}
except ValueError: r = {}
print("uid %s" % r["uid"] if r.get("uid") else "refused")' <<< "$out"
}

if [ -n "$IMG_OLD" ]; then
  echo "A site that $IMG_OLD made"
  if start "$IMG_OLD" https://erp.example.test; then pass "it serves"; else fail "it serves"; docker logs --tail 20 "$APP" 2>&1; exit 1; fi
  via 203.0.113.9 erp.example.test
  check "an admin signs in through the proxy" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
  check "... which leaves its address http (the fault)" http://erp.example.test "$(param web.base.url)"
fi

echo "An https site on $IMG_ODOO"
if start "$IMG_ODOO" https://erp.example.test; then pass "it serves"; else fail "it serves"; docker logs --tail 20 "$APP" 2>&1; exit 1; fi
check "the start sets web.base.url from ODOO_URL" https://erp.example.test "$(param web.base.url)"

via 203.0.113.9 erp.example.test
check "an admin signs in through the proxy" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
check "... and web.base.url is still https" https://erp.example.test "$(param web.base.url)"
check "an admin signs in from inside the deployment, at http://odoo:8069" "uid 2" "$(sign_in "$ADMIN_PASS" -H 'Host: odoo:8069')"
check "... and web.base.url is still the site's" https://erp.example.test "$(param web.base.url)"
via 203.0.113.9 old-name.example.test
check "an admin signs in at another address of the site's" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
check "... and web.base.url is still the site's" https://erp.example.test "$(param web.base.url)"

echo "Whose address Odoo sees"
via 198.51.100.7 erp.example.test
for _ in 1 2 3 4 5 6 7 8 9 10; do sign_in wrong-one "${VIA[@]}" >/dev/null; done
check "after ten wrong passwords from one address, that address is refused with the right one too" refused "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
via 203.0.113.9 erp.example.test
check "... and an admin at another address signs in" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
check "with no X-Forwarded-Host, an X-Forwarded-For isn't taken: another visitor's address is no way out of the wait" "refused" \
  "$(for _ in 1 2 3 4 5 6 7 8 9 10; do sign_in wrong-one -H 'X-Forwarded-For: 192.0.2.44' >/dev/null; done; sign_in "$ADMIN_PASS" -H 'X-Forwarded-For: 192.0.2.45')"
whole_log "$APP"
# Each sign-in so far: three through the proxy for 203.0.113.9, eleven for 198.51.100.7, and the ones with no proxy.
check "Odoo's log has each visitor's own address, and no other" "127.0.0.1 198.51.100.7 203.0.113.9" \
  "$(sed -n 's/.*Login [a-z]* for login:admin@example\.com from \([0-9a-f.:]*\).*/\1/p' <<< "$DOCKER_LOG" | sort -u | tr '\n' ' ' | sed 's/ $//')"

echo "A changed address, and none"
if start "$IMG_ODOO" https://new-name.example.test; then pass "a start with a new ODOO_URL serves"; else fail "a start with a new ODOO_URL serves"; fi
check "web.base.url is the new address" https://new-name.example.test "$(param web.base.url)"
check "... and web.base.url.freeze is still True" True "$(param web.base.url.freeze)"
via 203.0.113.9 new-name.example.test
check "an admin signs in there" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
check "... and it stays" https://new-name.example.test "$(param web.base.url)"
docker exec "$DB" psql -U odoo -d odoo -qc "DELETE FROM ir_config_parameter WHERE key = 'web.base.url.freeze'" >/dev/null
if start "$IMG_ODOO" ""; then pass "a start with no ODOO_URL serves"; else fail "a start with no ODOO_URL serves"; fi
check "... and leaves the address as it was, with nothing frozen" "https://new-name.example.test " "$(param web.base.url) $(param web.base.url.freeze)"
via 203.0.113.9 erp.example.test
check "an admin signs in through the proxy at another address" "uid 2" "$(sign_in "$ADMIN_PASS" "${VIA[@]}")"
check "... and Odoo sets that address, with https" https://erp.example.test "$(param web.base.url)"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
