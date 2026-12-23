# shellcheck shell=bash
# Apache's keep-alive timeout, seen from inside an app container (design-kit.md, section 8). Sourced by the LimeSurvey
# and SuiteCRM tests.

# apache_keepalive_after CONTAINER PORT PATH SECONDS: "open" or "closed", for an HTTP/1.1 connection to Apache on
# 127.0.0.1:PORT after one answered GET of PATH and SECONDS of quiet. "closed-at-once" when Apache's answer already
# closed it, "no-connection" when nothing answered. PHP in the container makes the connection, so the test needs no
# image of its own. The answer is read to its end, by Content-Length or by chunks, so that nothing is left to read.
apache_keepalive_after() {
  # shellcheck disable=SC2016  # PHP code
  docker exec -e "T_PORT=$2" -e "T_PATH=$3" -e "T_WAIT=$4" "$1" php -r '
    $s = @fsockopen("127.0.0.1", (int) getenv("T_PORT"), $no, $err, 5);
    if ($s === false) { echo "no-connection"; exit; }
    stream_set_timeout($s, 10);
    fwrite($s, "GET " . getenv("T_PATH") . " HTTP/1.1\r\nHost: localhost\r\nUser-Agent: keepalive-test\r\n\r\n");
    $h = "";
    while (($l = fgets($s)) !== false && $l !== "\r\n") { $h .= $l; }
    if (preg_match("/^Content-Length: *([0-9]+)/mi", $h, $m)) {
      $left = (int) $m[1];
      while ($left > 0 && !feof($s)) { $left -= strlen((string) fread($s, $left)); }
    } elseif (preg_match("/^Transfer-Encoding: *chunked/mi", $h)) {
      while (($l = fgets($s)) !== false) {
        $n = hexdec(trim($l));
        if ($n === 0) { fgets($s); break; }
        $left = $n + 2;
        while ($left > 0 && !feof($s)) { $left -= strlen((string) fread($s, $left)); }
      }
    }
    if (preg_match("/^Connection: *close/mi", $h)) { echo "closed-at-once"; exit; }
    usleep((int) ((float) getenv("T_WAIT") * 1000000));
    stream_set_blocking($s, false);
    $c = fread($s, 1);
    echo ($c === "" && feof($s)) ? "closed" : "open";' 2>&1
}
