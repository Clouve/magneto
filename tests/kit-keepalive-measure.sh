#!/bin/bash

# ============================================================================
# Apache's KeepAliveTimeout on the Customer Kit's two apps, measured
# ============================================================================
# Not a test: it prints the numbers that choose the value (design-kit.md,
# section 8). It runs on a kit that `bash tests/crm-kit.test.sh --keep new`
# left up: both apps at the manifest's memory and CPU. In front of them it
# starts Traefik v3.7.18, the image and digest the clusters run (strato's
# manifests/traefik/values.yaml), set up as the clusters have it: a connection
# to the app that has been quiet for 4 s is dropped (strato's
# upstreamKeepaliveTimeout 4, which the ingress-nginx provider makes the
# backend's idleConnTimeout; release 5.0.2, D502-194). Each client stream
# reaches the app by a network alias of its own, on a network the script makes
# and removes, so Traefik keeps a pool of connections for each stream and a
# stream's connection sits quiet for the whole gap, as a quiet site's one
# visitor's does. (With one pool for all streams, Go hands out the connection
# used last, which has been quiet for a fraction of a gap, and the race below
# is hardly ever reached.)
#
# For each app, it first checks that Traefik's 4 s close is in force: with
# Apache's timeout at 10 s for the check, the connection Traefik opened to the
# app for one request is still there 2 s later and gone 6 s later.
# Then, for each timeout (5 s, Debian's default, and 2 s), set with a drop-in
# and a graceful reload:
#   - idle:  a keep-alive connection is still open after (timeout - 1) s and
#            closed after (timeout + 1) s, so the value is in force;
#   - hold:  as many idle keep-alive connections as the app has workers, then
#            how long one more request waits for its answer (and, for
#            comparison, with one connection fewer). The connections are opened
#            at once and kept busy until all are in (Apache starts its workers
#            a few at a time, and one idle longer than the timeout is closed),
#            then each sends one more request at the same moment, so every
#            worker's wait starts together;
#   - race:  STREAMS clients POST through Traefik, each waiting the timeout
#            (give or take 3 ms) between its requests, and, when the timeout is
#            above Traefik's 4 s, every other time 4 s instead, and the answers
#            are counted by status. A POST written onto a connection as Apache
#            closes it comes back as a 502: Go's transport retries only requests
#            it can replay. Traefik's own close doesn't race: it takes the
#            connection out of its pool first. The two values take turns,
#            SLICES slices of MINUTES minutes each, so a change in the
#            machine's load falls on both alike; each slice's line has the load.
# The POSTs go to a one-line PHP page this script puts in the app's document
# root and removes at the end: the race is between Traefik writing onto an
# idle connection and Apache closing it, before the app sees the request, and
# a survey submit needs a page's CSRF token and a SuiteCRM save a signed-in
# session, which add nothing to it. At the end the drop-in goes, Apache
# reloads, and the kit is as it was.
#
# Usage: bash tests/kit-keepalive-measure.sh --prefix PREFIX [--slices N] [--minutes M] [--streams S] [--no-race]
#                                            [limesurvey|suitecrm]...
#   PREFIX     the kept kit's prefix: what crm-kit.test.sh --keep prints at its end (crm-kit-t-<pid>-, or CRM_KIT_TEST_PREFIX)
#   N, M       slices per value (default 5) of M minutes each (default 1); S clients (default 8)
#   --no-race  only the idle and hold measurements
# Exit status: 0 when every measurement ran, 1 when one didn't, 2 when it can't run.
# ============================================================================

set -uo pipefail

PREFIX=""
SLICES=5
MINUTES=1
STREAMS=8
RACE=true
APPS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) PREFIX="${2:?}"; shift ;;
    --slices) SLICES="${2:?}"; shift ;;
    --minutes) MINUTES="${2:?}"; shift ;;
    --streams) STREAMS="${2:?}"; shift ;;
    --no-race) RACE=false ;;
    limesurvey | suitecrm) APPS+=("$1") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Exit status/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$PREFIX" ] || { echo "kit-keepalive-measure: give --prefix, the one crm-kit.test.sh --keep printed" >&2; exit 2; }
[ "${#APPS[@]}" -gt 0 ] || APPS=(limesurvey suitecrm)
case "$SLICES$MINUTES$STREAMS" in *[!0-9.]*) echo "--slices, --minutes and --streams take numbers" >&2; exit 2 ;; esac

NET="${PREFIX}net"
KNET="${PREFIX}kat-net"
TRAEFIK_IDLE=4
TRAEFIK_IMAGE="mirror.gcr.io/library/traefik@sha256:9c437ac4f09ce6f4980a8544902d3475fdf70a1a7c578729581d2535dfa7d635"
PY_IMAGE="mirror.gcr.io/library/python:3.12-alpine"
TRAEFIK="${PREFIX}kat-traefik"
declare -A PORT=([limesurvey]=8080 [suitecrm]=80)
declare -A DOCROOT=([limesurvey]=/var/www/html [suitecrm]=/var/www/html/public)
DROPIN=/etc/apache2/conf-enabled/zz-kat-measure.conf
PAGE=clv-kat-measure.php
STATUS=0

if ! docker network inspect "$NET" >/dev/null 2>&1; then
  echo "No network $NET: start the kit with bash tests/crm-kit.test.sh --keep new first." >&2
  exit 2
fi
for app in "${APPS[@]}"; do
  if [ "$(docker inspect --format '{{.State.Running}}' "$PREFIX$app" 2>/dev/null)" != true ]; then
    echo "$PREFIX$app is not running." >&2
    exit 2
  fi
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit-kat.XXXXXX")"
# shellcheck disable=SC2329  # the EXIT trap calls it
cleanup() {
  local app
  docker rm -f "$TRAEFIK" >/dev/null 2>&1
  for app in "${APPS[@]}"; do
    docker exec "$PREFIX$app" sh -c "rm -f '$DROPIN' '${DOCROOT[$app]}/$PAGE' && apache2ctl -k graceful" >/dev/null 2>&1
    docker network disconnect "$KNET" "$PREFIX$app" >/dev/null 2>&1
  done
  docker network rm "$KNET" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# The client, one file with three modes. It runs in a container of its own on the kit's network.
cat > "$WORK/kat.py" <<'PY'
import http.client, random, socket, sys, threading, time

def idle(host, port, path, seconds):
    c = http.client.HTTPConnection(host, port, timeout=10)
    c.request("GET", path, headers={"Host": "kat.test"})
    r = c.getresponse(); r.read()
    if c.sock is None or r.getheader("Connection", "").lower() == "close":
        print("closed-at-once"); return
    time.sleep(seconds)
    c.sock.setblocking(False)
    try:
        print("closed" if c.sock.recv(1, socket.MSG_PEEK) == b"" else "open")
    except BlockingIOError:
        print("open")

def get(host, port, path, conn=None):
    c = conn or http.client.HTTPConnection(host, port, timeout=70)
    c.request("GET", path, headers={"Host": "kat.test"})
    r = c.getresponse(); r.read()
    return c, r.status

def hold(host, port, path, n, timeout):
    lock, conns = threading.Lock(), []
    all_in, go, finished = threading.Event(), threading.Event(), threading.Semaphore(0)
    def keep():
        c, _ = get(host, port, path)
        with lock:
            conns.append(c)
            if len(conns) == n: all_in.set()
        while not go.wait(timeout / 3):
            get(host, port, path, c)
        get(host, port, path, c)
        finished.release()
    threads = [threading.Thread(target=keep, daemon=True) for _ in range(n)]
    for t in threads: t.start()
    if not all_in.wait(120):
        print("- not-all-connected"); return
    go.set()
    for _ in range(n): finished.acquire()
    t = time.monotonic(); _, status = get(host, port, path)
    print("%.2f %d" % (time.monotonic() - t, status))
    for c in conns: c.close()

def race(host, port, path, hostprefix, timeout, minutes, streams, idle):
    gaps = [timeout] + ([idle] if idle < timeout else [])
    counts, lock = {}, threading.Lock()
    end = time.monotonic() + minutes * 60
    def stream(i):
        c = http.client.HTTPConnection(host, port, timeout=70)
        k, hostname = i, "%s%d.test" % (hostprefix, i)
        while time.monotonic() < end:
            try:
                c.request("POST", path, body="a=1&b=" + "x" * 200,
                          headers={"Host": hostname, "Content-Type": "application/x-www-form-urlencoded"})
                r = c.getresponse(); r.read(); key = str(r.status)
            except Exception as e:
                key = "error-" + type(e).__name__
                c.close(); c = http.client.HTTPConnection(host, port, timeout=70)
            with lock: counts[key] = counts.get(key, 0) + 1
            time.sleep(max(0.0, gaps[k % len(gaps)] + random.uniform(-0.003, 0.003)))
            k += 1
    threads = [threading.Thread(target=stream, args=(i,)) for i in range(streams)]
    for t in threads: t.start()
    for t in threads: t.join()
    print(" ".join("%s=%d" % kv for kv in sorted(counts.items())))

mode = sys.argv[1]
if mode == "idle": idle(sys.argv[2], int(sys.argv[3]), sys.argv[4], float(sys.argv[5]))
elif mode == "hold": hold(sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]), float(sys.argv[6]))
elif mode == "race": race(sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5], float(sys.argv[6]), float(sys.argv[7]), int(sys.argv[8]), float(sys.argv[9]))
PY
client() { docker run --rm --network "$KNET" --memory 512m -v "$WORK/kat.py:/kat.py:ro" "$PY_IMAGE" python3 /kat.py "$@"; }

# The measure's own network: each app joins it with one alias per stream (kat-<app>-a<i>), and Traefik and the clients
# run on it.
docker network rm "$KNET" >/dev/null 2>&1
if ! docker network create "$KNET" >/dev/null; then
  echo "The network $KNET couldn't be made." >&2
  exit 2
fi
for app in "${APPS[@]}"; do
  aliases=()
  for ((i = 0; i < STREAMS; i++)); do aliases+=(--alias "kat-$app-a$i"); done
  if ! docker network connect "${aliases[@]}" "$KNET" "$PREFIX$app"; then
    echo "$PREFIX$app couldn't join $KNET." >&2
    exit 2
  fi
done

# Traefik, routing kat-<app>-<i>.test to the app's own port through stream i's alias, so each stream has its own
# service and its own pool of connections, which Traefik drops after TRAEFIK_IDLE s of quiet, as the clusters' does.
mkdir -p "$WORK/traefik"
{
  echo "http:"
  echo "  routers:"
  for app in "${APPS[@]}"; do
    for ((i = 0; i < STREAMS; i++)); do
      # shellcheck disable=SC2016  # the backquotes are Traefik's rule syntax
      printf '    %s%d:\n      rule: "Host(`kat-%s-%d.test`)"\n      service: %s%d\n      entryPoints: [web]\n' "$app" "$i" "$app" "$i" "$app" "$i"
    done
  done
  echo "  services:"
  for app in "${APPS[@]}"; do
    for ((i = 0; i < STREAMS; i++)); do
      printf '    %s%d:\n      loadBalancer:\n        servers:\n          - url: "http://kat-%s-a%d:%s"\n' "$app" "$i" "$app" "$i" "${PORT[$app]}"
    done
  done
} > "$WORK/traefik/dynamic.yml"
docker rm -f "$TRAEFIK" >/dev/null 2>&1
if ! docker run -d --name "$TRAEFIK" --network "$KNET" --memory 256m -v "$WORK/traefik:/etc/kat:ro" "$TRAEFIK_IMAGE" \
  --entryPoints.web.address=:8000 --entryPoints.web.transport.respondingTimeouts.readTimeout=600s \
  --entryPoints.web.transport.respondingTimeouts.idleTimeout=180s --providers.file.filename=/etc/kat/dynamic.yml \
  --serversTransport.forwardingTimeouts.idleConnTimeout="${TRAEFIK_IDLE}s" --log.level=ERROR >/dev/null; then
  echo "Traefik didn't start." >&2
  exit 2
fi

# conns CONTAINER PORT: how many connections from Traefik to the app's PORT are open (IPv4, or IPv4 mapped in tcp6:
# /proc/net/tcp writes each address in the host's byte order).
conns() {
  docker exec "$1" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | awk -v ip="$TRAEFIK_HEX" -v port="$(printf '%04X' "$2")" '
    $4 == "01" && $2 ~ (":" port "$") && $3 ~ (ip ":[0-9A-F]+$") {n++} END {print n + 0}'
}
# shellcheck disable=SC2046  # the address is split at its dots on purpose
TRAEFIK_HEX="$(IFS=.; set -- $(docker inspect -f "{{(index .NetworkSettings.Networks \"$KNET\").IPAddress}}" "$TRAEFIK"); printf '%02X%02X%02X%02X' "$4" "$3" "$2" "$1")"

# set_timeout CONTAINER APP SECONDS: the drop-in and a graceful reload; prints the idle check and returns 0 once a
# connection idle for SECONDS + 1 is closed and one idle for SECONDS - 1 isn't (within a minute).
set_timeout() {
  local c="$1" app="$2" t="$3" deadline before="" after=""
  docker exec "$c" sh -c "printf 'KeepAliveTimeout %s\n' '$t' > '$DROPIN' && apache2ctl -k graceful" >/dev/null 2>&1
  deadline=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$deadline" ]; do
    before="$(client idle "$c" "${PORT[$app]}" "/$PAGE" "$((t - 1))" 2>&1)"
    after="$(client idle "$c" "${PORT[$app]}" "/$PAGE" "$((t + 1))" 2>&1)"
    [ "$before $after" = "open closed" ] && break
  done
  echo "idle $((t - 1)) s $before, idle $((t + 1)) s $after"
  [ "$before $after" = "open closed" ]
}

echo "Apache's KeepAliveTimeout on the Customer Kit, through Traefik v3.7.18 with the clusters' ${TRAEFIK_IDLE} s idle close and a pool per client ($SLICES slices of $MINUTES min per value, $STREAMS clients)"
for app in "${APPS[@]}"; do
  c="$PREFIX$app"
  # shellcheck disable=SC2016  # PHP code
  docker exec -u www-data "$c" sh -c "printf '%s\n' '<?php header(\"Content-Type: text/plain\"); echo \"ok\\n\";' > '${DOCROOT[$app]}/$PAGE'"
  workers="$(docker exec "$c" awk '$1 == "MaxRequestWorkers" {print $2}' /etc/apache2/conf-enabled/zz-clouve-mpm.conf 2>/dev/null)"
  echo
  echo "$app: MaxRequestWorkers ${workers:-unknown}, memory $(docker inspect --format '{{.HostConfig.Memory}}' "$c") bytes, CPUs $(docker inspect --format '{{.HostConfig.NanoCpus}}' "$c" | awk '{print $1 / 1e9}')"
  # Traefik's own close, as the clusters' is: Apache's timeout goes to 10 s for the check, and Traefik itself (busybox
  # wget in its image) sends one request through stream 0's pool, so the count starts when the request has ended.
  if set_timeout "$c" "$app" 10 >/dev/null; then
    docker exec "$TRAEFIK" wget -q -O /dev/null --header "Host: kat-$app-0.test" "http://127.0.0.1:8000/$PAGE" 2>/dev/null
    sleep 2; n2="$(conns "$c" "${PORT[$app]}")"
    sleep 4; n6="$(conns "$c" "${PORT[$app]}")"
    if [ "$n2" -ge 1 ] && [ "$n6" -eq 0 ]; then
      echo "  Traefik's ${TRAEFIK_IDLE} s close: its connection to the app is open 2 s after a request and gone 6 s after"
    else
      echo "  Traefik's ${TRAEFIK_IDLE} s close: not seen (its connections to the app 2 s after a request: $n2; 6 s after: $n6)"
      STATUS=1
    fi
  else
    echo "  Traefik's ${TRAEFIK_IDLE} s close: not checked (KeepAliveTimeout 10 didn't take)"
    STATUS=1
  fi
  for t in 5 2; do
    if ! idle="$(set_timeout "$c" "$app" "$t")"; then echo "  KeepAliveTimeout $t: $idle"; STATUS=1; continue; fi
    echo "  KeepAliveTimeout $t: $idle"
    if [ -n "$workers" ]; then
      echo "    hold (load $(cut -d' ' -f1 /proc/loadavg)): one more request with $workers idle connections: $(client hold "$c" "${PORT[$app]}" "/$PAGE" "$workers" "$t" 2>&1 | awk '{print $1 " s (" $2 ")"}'); with $((workers - 1)): $(client hold "$c" "${PORT[$app]}" "/$PAGE" "$((workers - 1))" "$t" 2>&1 | awk '{print $1 " s (" $2 ")"}')"
    fi
  done
  [ "$RACE" = true ] || continue
  declare -A total=()
  for slice in $(seq 1 "$SLICES"); do
    for t in 5 2; do
      if ! set_timeout "$c" "$app" "$t" >/dev/null; then echo "    slice $slice, $t s: the value didn't take"; STATUS=1; continue; fi
      load="$(cut -d' ' -f1 /proc/loadavg)"
      out="$(client race "$TRAEFIK" 8000 "/$PAGE" "kat-$app-" "$t" "$MINUTES" "$STREAMS" "$TRAEFIK_IDLE" 2>&1)" || STATUS=1
      echo "    slice $slice, $t s (load $load): $out"
      for kv in $out; do
        case "$kv" in *=*[0-9]) total["$t ${kv%%=*}"]=$(( ${total["$t ${kv%%=*}"]:-0} + ${kv##*=} )) ;; esac
      done
    done
  done
  for t in 5 2; do
    line=""
    for k in $(printf '%s\n' "${!total[@]}" | sed -n "s/^$t //p" | sort); do line="$line $k=${total["$t $k"]}"; done
    echo "  race at $t s, all slices:${line:- none}"
  done
  unset total
done
exit "$STATUS"
