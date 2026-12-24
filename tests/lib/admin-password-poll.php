<?php
// tests/admin-password.test.sh's poller, run as root inside the app container (php, through docker exec).
//
//   php admin-password-poll.php poll OUT   reads "kind=value" lines from stdin (the passwords to look for), then
//                                          every 50 ms reads the environment and the command line of every process
//                                          in the container's own tree until /tmp/kit-apw.stop exists, and appends
//                                          one line to OUT per new finding: "env|cmd KIND PID COMM ARG0 ARG1
//                                          CHAIN" (ARG0 and ARG1 as base names; CHAIN the names of the process and
//                                          of each one above it but PID 1, joined by commas, a space in a name as
//                                          "_", "?" for one that has ended; its own as "timeout>mariadb" when
//                                          it only starts another program; the last field). It never writes a value.
//   php admin-password-poll.php names      prints "PID COMM NAME" for every variable whose name holds PASSWORD,
//                                          SECRET or TOKEN in the environment of a process of the container's own
//                                          tree other than PID 1.
//
// The container's own tree is PID 1 and what descends from it. Processes that docker exec started (the test's own
// probes, this poller) have parent 0 inside the container and are left out: docker exec gives them the container's
// configured environment, passwords included.
//
// poll also leaves out the design's one exception to I2 (release 5.0.3, design-kit.md, "m3, I2 and the exec-time
// environment"): when PID 1 is tini, tini's child, the entrypoint, until it execs Apache, and the subshells it forks
// before they exec anything. /proc/PID/environ shows what a program was started with, so the entrypoint shows the
// passwords it was started with after it has unset them, and so does a fork of it. They are the processes whose name
// is the entrypoint's (the base name of the script tini runs) all the way up to tini. Anything they exec starts from
// the unset environment, with another name, and is looked at. names leaves out nothing: it runs once Apache serves,
// when no such process may be left.
//
// The design's named exception for Nextcloud's first install (section 1, step 3): its first-install step, upstream's
// entrypoint run as `/entrypoint.sh true`, and the helpers it starts hold the admin's and the database's passwords in
// their environment until it ends. The root entrypoint starts it with CLV_NC_FIRST_INSTALL_STEP=1, which its helpers
// keep (su -p), so a finding in the environment of a process started with that variable is written as "step" instead
// of "env", and the test lists them apart. A command line is looked at as for any other process.

function parents() {
    $ppid = [];
    foreach (glob('/proc/[0-9]*', GLOB_ONLYDIR) ?: [] as $d) {
        $st = @file_get_contents("$d/stat");
        if ($st === false || ($r = strrpos($st, ')')) === false) continue;
        $f = explode(' ', substr($st, $r + 2));
        $ppid[(int) basename($d)] = (int) ($f[1] ?? -1);
    }
    return $ppid;
}

// The processes of the container's own tree, PID 1 left out.
function tree($ppid) {
    $out = [];
    foreach ($ppid as $p => $unused) {
        if ($p === 1) continue;
        $q = $p;
        for ($i = 0; $i < 128 && isset($ppid[$q]); $i++) {
            $par = $ppid[$q];
            if ($par === 1) { $out[] = $p; break; }
            if ($par <= 0) break;
            $q = $par;
        }
    }
    return $out;
}

// The entrypoint's process name when PID 1 is tini ("tini -- SCRIPT ..."), else null.
function tini_child_comm() {
    if (trim((string) @file_get_contents('/proc/1/comm')) !== 'tini') return null;
    $a = explode("\0", rtrim((string) @file_get_contents('/proc/1/cmdline'), "\0"));
    $i = array_search('--', $a, true);
    $script = $i === false ? ($a[1] ?? '') : ($a[$i + 1] ?? '');
    return $script === '' ? null : substr(basename($script), 0, 15);
}

// Whether P is tini's child or a fork of it that hasn't exec'd: its name and every ancestor's up to PID 1 is $comm.
function start_fork($p, $ppid, $comm) {
    if ($comm === null) return false;
    for ($i = 0, $q = $p; $i < 128 && $q !== 1; $i++) {
        if (!isset($ppid[$q]) || trim((string) @file_get_contents("/proc/$q/comm")) !== $comm) return false;
        $q = $ppid[$q];
    }
    return $q === 1;
}

// The names of P and of each process above it, PID 1 left out: "mysql,update-config.s,entrypoint.sh". A name holds at
// most 15 characters (the kernel's limit), and "?" stands for a process that has ended. timeout and setpriv hold what the
// program they start gets, so P is then named with it: "timeout>mariadb".
function chain($p, $ppid, $cmd) {
    $names = [];
    for ($i = 0, $q = $p; $i < 128 && $q > 1; $i++) {
        $c = trim((string) @file_get_contents("/proc/$q/comm"));
        $names[] = $c === '' ? '?' : strtr($c, ' ,', '__');
        $q = $ppid[$q] ?? 0;
    }
    if (in_array($names[0], ['timeout', 'setpriv'], true)) {
        $started = '?';
        foreach (array_slice(explode("\0", rtrim((string) $cmd, "\0")), 1) as $a) {
            if ($a === '' || $a[0] === '-' || preg_match('/^[0-9.]+[smhd]?$/', $a)) continue;
            $started = strtr(substr(basename($a), 0, 15), ' ,', '__');
            break;
        }
        $names[0] = $started === '?' ? '?' : "$names[0]>$started";
    }
    return implode(',', $names);
}

function argbase($cmd, $i) {
    $a = $cmd === false ? [] : explode("\0", rtrim($cmd, "\0"));
    return isset($a[$i]) && $a[$i] !== '' ? basename($a[$i]) : '-';
}

$mode = $argv[1] ?? '';
if ($mode === 'names') {
    foreach (tree(parents()) as $p) {
        $env = @file_get_contents("/proc/$p/environ");
        if ($env === false || $env === '') continue;
        $comm = trim((string) @file_get_contents("/proc/$p/comm"));
        foreach (explode("\0", $env) as $kv) {
            $name = strstr($kv, '=', true);
            if ($name !== false && preg_match('/PASSWORD|SECRET|TOKEN/i', $name)) echo "$p $comm $name\n";
        }
    }
    exit(0);
}
if ($mode !== 'poll' || !isset($argv[2])) {
    fwrite(STDERR, "usage: admin-password-poll.php poll OUT | names\n");
    exit(2);
}
$want = [];
while (($l = fgets(STDIN)) !== false) {
    $l = rtrim($l, "\n");
    if ($l === '' || strpos($l, '=') === false) continue;
    [$k, $v] = explode('=', $l, 2);
    if ($v !== '') $want[$k] = $v;
}
$out = fopen($argv[2], 'a');
$seen = [];
$entry = tini_child_comm();
while (!file_exists('/tmp/kit-apw.stop')) {
    $ppid = parents();
    foreach (tree($ppid) as $p) {
        if (start_fork($p, $ppid, $entry)) continue;
        $env = @file_get_contents("/proc/$p/environ");
        $cmd = @file_get_contents("/proc/$p/cmdline");
        $step = $env !== false && in_array('CLV_NC_FIRST_INSTALL_STEP=1', explode("\0", $env), true);
        foreach ($want as $k => $v) {
            foreach (['env' => $env, 'cmd' => $cmd] as $where => $text) {
                if ($text === false || $text === '' || strpos($text, $v) === false) continue;
                if ($where === 'env' && $step) $where = 'step';
                $comm = trim((string) @file_get_contents("/proc/$p/comm"));
                $line = "$where $k $p $comm " . argbase($cmd, 0) . ' ' . argbase($cmd, 1)
                    . ' ' . chain($p, $ppid, $cmd);
                if (!isset($seen[$line])) { $seen[$line] = 1; fwrite($out, "$line\n"); fflush($out); }
            }
        }
    }
    usleep(50000);
}
