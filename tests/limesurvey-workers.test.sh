#!/bin/bash

# ============================================================================
# LimeSurvey's Apache worker cap (D503-135)
# ============================================================================
# Apache in the LimeSurvey image runs prefork. Without MPM settings it allows
# 150 workers, and in the Customer Kit's 1 GB container far fewer of them can
# serve heavy pages at once: a burst could start more workers than the memory
# holds, and the kernel kills one. The start writes zz-clouve-mpm.conf at every
# start from the container's memory limit, as the SuiteCRM image does
# (design-kit.md, section 9).
#
#   - measure: a worker's largest RSS, PSS and USS (its private memory) after
#     admin pages, the survey list, a survey's response table and 50 survey
#     submits; every other process's RSS; and, with a SuiteCRM that takes
#     connections and never answers, how many workers 40 submits at once
#     start and the anonymous memory they add. It prints the numbers the cap
#     is made of.
#   - cap:     the cap's arithmetic; the conf and the log line at 1 GB and with
#     no limit; 40 submits at once at 1 GB, with SuiteCRM stalled so that each
#     holds its worker: Apache stays within the cap, nothing is killed for
#     memory, and every submit is answered within 60 s (the ingress's read
#     timeout).
#
# The clients run in a container of their own, so their memory never counts
# against the site's. The plugin is on. Outside the stalled bursts its
# SuiteCRM isn't there, so a submit's sync fails at once, as on a kit whose
# SuiteCRM is down.
#
# --image limesurvey=REF and --image limesurvey-mariadb=REF use images that are
# already built. Everything is named ls-wk-t-<pid>-* (LS_TEST_PREFIX changes that)
# and removed at the end unless --keep is given. Needs Docker. About 6 minutes.
#
# Usage: bash tests/limesurvey-workers.test.sh [--image NAME=REF]... [--keep] [measure|cap]...
# Exit status: 0 when every check passes, 1 when one fails, 2 when it can't run.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The lib reads it.
# shellcheck disable=SC2034
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PREFIX="${LS_TEST_PREFIX:-ls-wk-t-$$-}"
# The Customer Kit's limit, whatever the caller set: the cap is made from it. The lib reads it.
# shellcheck disable=SC2034
LS_TEST_MEMORY=1g
# shellcheck source=lib/limesurvey-test-lib.sh
. "$SCRIPT_DIR/lib/limesurvey-test-lib.sh"
# shellcheck source=lib/early-grep.sh
. "$SCRIPT_DIR/lib/early-grep.sh"
early_grep_check pass fail "$SCRIPT_DIR/limesurvey-workers.test.sh" || fail "tests/lib/early-grep.sh is there and runs"

ls_parse_args "$@"
CASES=()
for arg in "${LS_ARGS[@]+"${LS_ARGS[@]}"}"; do
  case "$arg" in
    measure | cap) CASES+=("$arg") ;;
    *) sed -n 's/^# \{0,1\}//; /^Usage:/,/^Exit status/p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
done
[ "${#CASES[@]}" -gt 0 ] || CASES=(measure cap)
wants() { local c; for c in "${CASES[@]}"; do [ "$c" = "$1" ] && return 0; done; return 1; }
ls_need_docker
WORK="$(mktemp -d)"
chmod 755 "$WORK"
trap ls_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! ls_image limesurvey-mariadb || ! ls_image limesurvey; then
  fail "the images build or are on this machine"
  exit 1
fi
IMAGE="${LS_IMAGE[limesurvey]}"
DB="${PREFIX}db"
A="${PREFIX}app"
NOCRM="${PREFIX}no-suitecrm"

# The clients' scripts, run by PHP in a client container on the site's network.
cat > "$WORK/clv-submit.php" <<'PHP'
<?php
// php clv-submit.php <sid> key=value ...: submits one all-in-one survey page over HTTP as a browser would, to
// T_BASE (the site's address). Prints "submitted <seconds>" or "not submitted <seconds> <HTTP status>".
$sid = $argv[1];
$base = getenv('T_BASE');
$answers = [];
foreach (array_slice($argv, 2) as $kv) { [$k, $v] = explode('=', $kv, 2); $answers[$k] = $v; }
$jar = tempnam('/tmp', 'clvj');
$code = 0;
function req($url, $jar, &$code, $post = null) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_COOKIEJAR => $jar, CURLOPT_COOKIEFILE => $jar,
        CURLOPT_FOLLOWLOCATION => true, CURLOPT_TIMEOUT => 120, CURLOPT_HTTPHEADER => ['Host: localhost']]);
    if ($post !== null) { curl_setopt($ch, CURLOPT_POST, true); curl_setopt($ch, CURLOPT_POSTFIELDS, $post); }
    $out = (string) curl_exec($ch);
    $code = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    return $out;
}
$t0 = microtime(true);
$html = req("$base/index.php/$sid?lang=en&newtest=Y", $jar, $code);
preg_match_all('#<input\b[^>]*type=["\']hidden["\'][^>]*>#', $html, $m);
$pairs = [];
foreach ($m[0] as $tag) {
    if (!preg_match('#name=["\']([^"\']*)["\']#', $tag, $n) || array_key_exists($n[1], $answers)) { continue; }
    $v = preg_match('#value=["\']([^"\']*)["\']#', $tag, $vv) ? html_entity_decode($vv[1]) : '';
    if (strpos($n[1], 'relevance') === 0) { $v = '1'; }
    $pairs[] = urlencode($n[1]) . '=' . urlencode($v);
}
foreach ($answers as $k => $v) { $pairs[] = urlencode($k) . '=' . urlencode($v); }
$pairs[] = 'move=movesubmit';
$out = req("$base/index.php/$sid", $jar, $code, implode('&', $pairs));
unlink($jar);
$took = round(microtime(true) - $t0, 1);
echo (stripos(strip_tags($out), 'Thank you') !== false && $code === 200) ? "submitted $took\n" : "not submitted $took $code\n";
PHP
cat > "$WORK/clv-admin.sh" <<'SH'
#!/bin/bash
# clv-admin.sh SID: signs in as the main admin (T_USER, T_PASS) and opens the dashboard, the survey list, the
# survey's summary and its response table, as an admin would. Prints each page's HTTP status.
B="$T_BASE"
H=(-H 'Host: localhost')
J=/tmp/clv-admin.jar
curl -s "${H[@]}" -c "$J" -b "$J" -o /tmp/clv-admin.body "$B/index.php/admin/authentication/sa/login"
tok="$(grep -o '<input[^>]*name="YII_CSRF_TOKEN"[^>]*>' /tmp/clv-admin.body | head -n 1 | sed -E 's/.*value="([^"]*)".*/\1/')"
curl -s "${H[@]}" -c "$J" -b "$J" -o /dev/null --data-urlencode "YII_CSRF_TOKEN=$tok" --data-urlencode authMethod=Authdb \
  --data-urlencode "user=$T_USER" --data-urlencode "password=$T_PASS" --data-urlencode loginlang=default \
  --data-urlencode action=login --data-urlencode login_submit=login "$B/index.php/admin/authentication/sa/login"
for p in /index.php/dashboard/view /index.php/surveyAdministration/listsurveys \
  "/index.php/surveyAdministration/view?iSurveyID=$1" "/index.php/responses/browse?surveyId=$1"; do
  printf '%s ' "$(curl -s "${H[@]}" -c "$J" -b "$J" -o /dev/null -w '%{http_code}' "$B$p")"
done
echo
SH
cat > "$WORK/clv-rpc.php" <<'PHP'
<?php
// php clv-rpc.php <method> <sid>: a RemoteControl call as the admin (T_USER, T_PASS) at T_BASE.
$url = getenv('T_BASE') . '/index.php/admin/remotecontrol';
function call($url, $method, $params) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_POST => true, CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 120,
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Host: localhost'],
        CURLOPT_POSTFIELDS => json_encode(['method' => $method, 'params' => $params, 'id' => 1])]);
    $j = json_decode((string) curl_exec($ch), true);
    return $j['result'] ?? null;
}
$key = call($url, 'get_session_key', [getenv('T_USER'), getenv('T_PASS')]);
echo json_encode(call($url, $argv[1], [$key, (int) $argv[2]])), "\n";
call($url, 'release_session_key', [$key]);
PHP
chmod 644 "$WORK"/*.php
chmod 755 "$WORK/clv-admin.sh"

# client SCRIPT...: runs a bash script in a client container on the site's network, with the scripts in /w.
client() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network "${PREFIX}net" --memory 3g -v "$WORK:/w:ro" -e "T_BASE=http://$A:8080" \
    -e "T_USER=$LS_ADMIN_USER" -e "T_PASS=$LS_ADMIN_PW" --entrypoint bash "$IMAGE" -c "$1" 2>&1
}
# start_site NAME [docker run options...]: a new site, with the demo survey and the plugin on.
start_site() {
  local name="$1"
  shift
  docker rm -f -v "$name" >/dev/null 2>&1
  ls_start_app "$name" "$DB" "${PREFIX}html" "${PREFIX}upload" "$IMAGE" -e INSTALL_DEMO_DATA=true \
    -e ENABLE_SUITECRM_INTEGRATION=true -e "SUITECRM_URL=http://$NOCRM:8080" -e SUITECRM_ADMIN_USER=crm_admin \
    -e SUITECRM_ADMIN_PASSWORD=crm-pw-0b5e3d71 -e "SUITECRM_DB_HOST=$NOCRM" -e SUITECRM_DB_NAME=suitecrm \
    -e SUITECRM_DB_USER=suitecrm -e SUITECRM_DB_PASSWORD=crmdb-pw-7c2a9e14 -e "CLOUVE_OPS_PASSWORD=$LS_OPS_PW" "$@"
}
# workers: the RSS and PSS in kB of each of Apache's workers (www-data's apache2), one "rss pss" per line. Apache's
# workers are not dumpable, so their smaps_rollup needs CAP_SYS_PTRACE, which Docker gives an exec only with
# --privileged (this test's own read; the site runs unprivileged).
workers() {
  docker exec --privileged "$A" sh -c 'for p in $(pgrep -u www-data -x apache2); do
    echo "$(awk "/^VmRSS/ {print \$2}" /proc/$p/status 2>/dev/null) $(awk "/^Pss:/ {print \$2}" /proc/$p/smaps_rollup 2>/dev/null) $(awk "/^Private_(Clean|Dirty):/ {s += \$2} END {print s}" /proc/$p/smaps_rollup 2>/dev/null)"
  done' 2>/dev/null | sed -n '/^[0-9][0-9]* [0-9][0-9]* [0-9][0-9]*$/p'
}
# others: every process but Apache's workers, as "<user> <name> <RSS kB>", summed by user and name.
others() {
  docker exec "$A" sh -c 'for d in /proc/[0-9]*; do
    n="$(cat "$d/comm" 2>/dev/null)"; u="$(stat -c %U "$d" 2>/dev/null)"; r="$(awk "/^VmRSS/ {print \$2}" "$d/status" 2>/dev/null)"
    [ -n "$r" ] && echo "$u $n $r"
  done' 2>/dev/null | awk '!($1 == "www-data" && $2 == "apache2") {s[$1 " " $2] += $3} END {for (k in s) print k, s[k]}' | sort
}
MAX_RSS=0
MAX_PSS=0
MAX_USS=0
# sample: keeps the largest worker RSS, PSS and USS (its private memory) seen so far.
sample() {
  local rss pss uss
  while read -r rss pss uss; do
    [ "$rss" -le "$MAX_RSS" ] || MAX_RSS=$rss
    [ "$pss" -le "$MAX_PSS" ] || MAX_PSS=$pss
    [ "$uss" -le "$MAX_USS" ] || MAX_USS=$uss
  done < <(workers)
}

ls_new_disk "${PREFIX}dbdata" "${PREFIX}html" "${PREFIX}upload" || { fail "the volumes are made"; exit 1; }
ls_start_db "$DB" "${PREFIX}dbdata"
ls_wait_db "$DB" || { fail "the database starts"; exit 1; }
start_site "$A"
rc=0; ls_wait_apache "$A" 300 || rc=$?
assert_eq "the site starts at 1 GB, with the demo survey and the plugin on" "0" "$rc"
assert_eq "its memory limit is 1 GB" "1073741824" "$(docker exec "$A" cat /sys/fs/cgroup/memory.max 2>/dev/null)"
[ "$rc" -eq 0 ] || { docker logs --tail 20 "$A" 2>&1 | sed 's/^/       | /'; exit 1; }
SID="$(ls_sql "$DB" "SELECT sid FROM lime_surveys ORDER BY sid LIMIT 1")"
ls_sql "$DB" "INSERT INTO lime_settings_global (stg_name, stg_value) VALUES ('RPCInterface', 'json') ON DUPLICATE KEY UPDATE stg_value = 'json';
  UPDATE lime_surveys SET format = 'A' WHERE sid = $SID" >/dev/null
client "php /w/clv-rpc.php activate_survey $SID" >/dev/null
assert_eq "the demo survey is active" "Y" "$(ls_sql "$DB" "SELECT active FROM lime_surveys WHERE sid = $SID")"
qid() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SID AND title = '$1' AND parent_qid = 0"; }
ANSWERS="Q$(qid requestType)=SALES Q$(qid firstName)=Zebulon Q$(qid lastName)=Quillfeather Q$(qid email)=zeb@example.invalid Q$(qid productInterest)=CRM"

if wants measure; then
  echo
  echo "measure: what one worker holds"
  assert_eq "the admin's pages answer 200" "200 200 200 200" "$(client "/w/clv-admin.sh $SID" | xargs)"
  sample
  echo "       after the admin's pages: the largest worker RSS $MAX_RSS kB, PSS $MAX_PSS kB, USS $MAX_USS kB"
  # shellcheck disable=SC2016  # the loop is the client's
  got="$(client 'n=0; for i in $(seq 1 50); do php /w/clv-submit.php '"$SID $ANSWERS"' | grep -c "^submitted"; done' | grep -c '^1$')"
  assert_eq "50 submits, one after another, are answered" "50" "$got"
  sample
  assert_eq "the admin's pages answer again, with 50 more responses in the table" "200 200 200 200" "$(client "/w/clv-admin.sh $SID" | xargs)"
  sample
  echo "       after 50 submits and the response table: the largest worker RSS $MAX_RSS kB, PSS $MAX_PSS kB, USS $MAX_USS kB"
  echo "       the rest, by user and name (RSS kB):"
  others | sed 's/^/         /'
  echo "       the container's memory now: $(docker exec "$A" sh -c 'cat /sys/fs/cgroup/memory.current' 2>/dev/null) bytes"

  # What a busy worker costs the container: a SuiteCRM that takes connections and never answers holds each submit's
  # sync for the API client's 30 s, so 40 submits at once keep 40 workers busy (as many as Apache starts).
  # shellcheck disable=SC2016  # PHP code
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$NOCRM" --network "${PREFIX}net" --entrypoint php "$IMAGE" -r '
    $s = stream_socket_server("tcp://0.0.0.0:8080"); $held = [];
    while (($c = @stream_socket_accept($s, -1)) !== false) { $held[] = $c; }' >/dev/null
  # anon: the memory the kernel can't reclaim (no swap). The page cache in memory.current it can.
  anon() { docker exec "$A" awk '$1 == "anon" {print $2}' /sys/fs/cgroup/memory.stat 2>/dev/null; }
  base_anon="$(anon)"
  base_workers="$(docker exec "$A" pgrep -c -u www-data -x apache2 2>/dev/null)"
  peak_file="$WORK/stall-peak"
  echo "0 0" > "$peak_file"
  (
    pw=0; pm=0
    while [ ! -e "$WORK/stall-done" ]; do
      n="$(docker exec "$A" pgrep -c -u www-data -x apache2 2>/dev/null)" || n=0
      m="$(anon)" || m=0
      [ "${n:-0}" -le "$pw" ] || pw=$n
      [ "${m:-0}" -le "$pm" ] || pm=$m
      echo "$pw $pm" > "$peak_file"
      sleep 0.5
    done
  ) &
  sampler=$!
  # shellcheck disable=SC2016  # the loop is the client's
  stall="$(client 'for i in $(seq 1 40); do php /w/clv-submit.php '"$SID $ANSWERS"' & done; wait')"
  touch "$WORK/stall-done"
  wait "$sampler"
  read -r pw pm < "$peak_file"
  echo "       40 submits at once with SuiteCRM stalled: $(grep -c '^submitted ' <<< "$stall") answered, the slowest in $(awk '{if ($2 > m) m = $2} END {print m + 0}' <<< "$stall") s"
  echo "       workers $base_workers before, $pw at the peak; anonymous memory $((base_anon / 1048576)) MB before, $((pm / 1048576)) MB at the peak"
  echo "       so each busy worker added about $(( (pm - base_anon) / (pw - base_workers) / 1024 )) kB"
  echo "       $(docker exec "$A" sh -c 'grep -E "^(oom_kill|max) " /sys/fs/cgroup/memory.events' 2>/dev/null | xargs); memory.peak $(docker exec "$A" cat /sys/fs/cgroup/memory.peak 2>/dev/null)"
  docker rm -f "$NOCRM" >/dev/null 2>&1
fi

if wants cap; then
  echo
  echo "cap: Apache's workers follow the memory limit"
  # The lib's two functions in the image, on made-up cgroup files: 1 GB, 2 GB, 4 GB, 256 MB and cgroup v2's "max";
  # cgroup v1's 1 GB and its "no limit" (a value near 2^63); and values that aren't a size in MB (letters, and a number
  # that would wrap in bash's arithmetic).
  # shellcheck disable=SC2016  # the script is for the bash in the image
  unit="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint bash "$IMAGE" -c '
    . /clouve/limesurvey/installer/lib.sh >/dev/null 2>&1 || { echo "no lib"; exit 0; }
    command -v ls_apache_workers >/dev/null || { echo "no ls_apache_workers"; exit 0; }
    d=$(mktemp -d)
    for v in 1073741824 2147483648 4294967296 268435456 max; do
      echo "$v" > "$d/memory.max"; m=$(LS_CGROUP_ROOT=$d ls_memory_limit_mb)
      printf "%s:%s:%s " "$v" "$m" "$(ls_apache_workers "$m")"
    done
    rm "$d/memory.max"; mkdir "$d/memory"
    for v in 1073741824 9223372036854771712; do
      echo "$v" > "$d/memory/memory.limit_in_bytes"; m=$(LS_CGROUP_ROOT=$d ls_memory_limit_mb)
      printf "v1-%s:%s:%s " "$v" "$m" "$(ls_apache_workers "$m")"
    done
    printf "junk:%s:%s" "$(ls_apache_workers 12ab)" "$(ls_apache_workers 18446744073709551615)"' 2>&1)"
  assert_eq "the cap: 41 at 1 GB, 92 at 2 GB, 150 at 4 GB, 4 at 256 MB, v1's limit too, 150 with none or a bad one" \
    "1073741824:1024:41 2147483648:2048:92 4294967296:4096:150 268435456:256:4 max::150 v1-1073741824:1024:41 v1-9223372036854771712::150 junk:150:150" "$unit"

  conf="$(docker exec "$A" cat /etc/apache2/conf-enabled/zz-clouve-mpm.conf 2>/dev/null)"
  assert_contains "the start wrote the cap for its 1 GB" "$conf" "MaxRequestWorkers 41"
  assert_contains "with ServerLimit the same" "$conf" "ServerLimit 41"
  rc=0; ls_wait_log "$A" "memory limit 1024 MB: Apache MaxRequestWorkers 41" 30 || rc=$?
  assert_eq "and logged it" "0" "$rc"

  # 40 submits at once, from a container of their own, while SuiteCRM takes connections and never answers: each
  # submit's sync then holds its worker for the API client's 30 s, so the cap is reached (today's Apache starts 69).
  # Each prints "submitted <seconds>".
  # shellcheck disable=SC2016  # PHP code
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$NOCRM" --network "${PREFIX}net" --entrypoint php "$IMAGE" -r '
    $s = stream_socket_server("tcp://0.0.0.0:8080"); $held = [];
    while (($c = @stream_socket_accept($s, -1)) !== false) { $held[] = $c; }' >/dev/null
  peak_file="$WORK/peak"
  echo 0 > "$peak_file"
  (
    peak=0
    while [ ! -e "$WORK/burst-done" ]; do
      n="$(docker exec "$A" pgrep -c -u www-data -x apache2 2>/dev/null)" || n=0
      if [ "${n:-0}" -gt "$peak" ]; then peak=$n; echo "$peak" > "$peak_file"; fi
      sleep 0.2
    done
  ) &
  sampler=$!
  # shellcheck disable=SC2016  # the loop is the client's
  burst="$(client 'for i in $(seq 1 40); do php /w/clv-submit.php '"$SID $ANSWERS"' & done; wait')"
  touch "$WORK/burst-done"
  wait "$sampler"
  docker rm -f "$NOCRM" >/dev/null 2>&1
  assert_eq "40 submits at once at 1 GB are all answered" "40" "$(grep -c '^submitted ' <<< "$burst")"
  slow="$(awk '$1 == "submitted" && $2 > 60' <<< "$burst" | wc -l)"
  assert_eq "each within 60 s, the ingress's read timeout" "0" "$slow"
  echo "       the slowest submit took $(awk '$1 == "submitted" {if ($2 > m) m = $2} END {print m + 0}' <<< "$burst") s"
  peak="$(cat "$peak_file")"
  if [ "$peak" -ge 1 ] && [ "$peak" -le 41 ]; then pass "Apache ran at most 41 workers during the burst ($peak)"; else fail "Apache ran at most 41 workers during the burst ($peak)"; fi
  assert_eq "nothing in the container was killed for memory" "oom_kill 0" \
    "$(docker exec "$A" sh -c 'grep "^oom_kill " /sys/fs/cgroup/memory.events' 2>/dev/null)"
  assert_eq "and the site still runs, never restarted" "true 0" "$(docker inspect --format '{{.State.Running}} {{.RestartCount}}' "$A")"

  # The same site with no memory limit (the last --memory wins).
  start_site "$A" --memory 0
  rc=0; ls_wait_apache "$A" 300 || rc=$?
  assert_eq "the site starts again with no memory limit" "0" "$rc"
  assert_contains "and the cap is Apache's own default" "$(docker exec "$A" cat /etc/apache2/conf-enabled/zz-clouve-mpm.conf 2>/dev/null)" "MaxRequestWorkers 150"
  rc=0; ls_wait_log "$A" "no memory limit: Apache MaxRequestWorkers 150" 30 || rc=$?
  assert_eq "and logged it" "0" "$rc"
fi

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sLimeSurvey worker checks passed.%s\n' "$GREEN" "$RESET"
  exit 0
fi
printf '%sLimeSurvey worker checks failed.%s\n' "$RED" "$RESET"
exit 1
