<?php
// tests/admin-password.test.sh's poller, run as root inside the app container (php, through docker exec --privileged:
// without SYS_PTRACE root can't read the environment of another user's process, www-data's for one; D506-124).
//
//   php admin-password-poll.php poll OUT   reads "kind=value" lines from stdin (the passwords to look for), then
//                                          every 50 ms reads the environment and the command line of every process
//                                          in the container's own tree until /tmp/kit-apw.stop exists, and appends
//                                          one line to OUT per new finding: "env|cmd KIND PID COMM ARG0 ARG1
//                                          CHAIN" (ARG0 and ARG1 as base names; CHAIN the names of the process and
//                                          of each one above it but PID 1, joined by commas, a space in a name as
//                                          "_", "?" for one that has ended; its own as "timeout>mariadb" when
//                                          it only starts another program; the last field). It never writes a value.
//                                          A process that lives and whose environment can't be read gets the line
//                                          "unread - PID COMM ARG0 ARG1 CHAIN".
//   php admin-password-poll.php names      prints "PID COMM NAME" for every variable whose name holds PASSWORD,
//                                          SECRET or TOKEN in the environment of a process of the container's own
//                                          tree other than PID 1; "(unread)" as the NAME when it lives and its
//                                          environment can't be read.
//
// The container's own tree is PID 1 and what descends from it. Processes that docker exec started (the test's own
// probes, this poller) have parent 0 inside the container and are left out: docker exec gives them the container's
// configured environment, passwords included.
//
// poll also leaves out the design's one exception to I2 (release 5.0.3, design-kit.md, "m3, I2 and the exec-time
// environment"): the entrypoint, first as PID 1, then as tini's child until it execs Apache, and the copies it forks
// before they exec anything. /proc/PID/environ shows what a program was started with, so the entrypoint shows the
// passwords it was started with after it has unset them, and so does a copy of it. A process is left out only when its
// name, command line and environment are, byte for byte, those of the start or of what PID 1 was before it (D506-123).
// Anything they exec, the entrypoint itself too, starts from the unset environment and is looked at. Once tini's child
// has another command line it is no longer the start, and nothing is left out. names leaves out nothing: it runs once
// Apache serves, when no such process may be left.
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

// What tini was told to start, when PID 1 is tini ("tini -- SCRIPT ARGS"): the script's process name, and the script with
// its arguments as a command line has them. Else null: PID 1 isn't tini yet, or never is.
function told() {
    if (comm(1) !== 'tini') return null;
    $a = explode("\0", rtrim((string) @file_get_contents('/proc/1/cmdline'), "\0"));
    $i = array_search('--', $a, true);
    $a = array_slice($a, $i === false ? 1 : $i + 1);
    return ($a[0] ?? '') === '' ? null : [substr(basename($a[0]), 0, 15), implode("\0", $a) . "\0"];
}

function comm($p) { return trim((string) @file_get_contents("/proc/$p/comm")); }

// P's environment: null when P has ended or is ending, false when P lives and it can't be read. A process that lives has
// memory (VmSize). Its state doesn't say it: one that is ending has no environment left before its state is Z.
function environment($p) {
    for ($i = 0; $i < 2; $i++) {
        $env = @file_get_contents("/proc/$p/environ");
        if ($env !== false) return $env;
        if (!preg_match('/^VmSize:/m', (string) @file_get_contents("/proc/$p/status"))) return null;
    }
    return false;
}

// The start: the PID, command line and environment of tini's child that runs what tini was told to, or null. tini gives it
// its own environment as it is. What PID 1 started before it became tini (clouve-signal.sh's writer) is tini's child too,
// and looks like the start until it execs, but its environment is an older one.
function the_start($ppid, $told) {
    if ($told === null) return null;
    $env = (string) environment(1);
    $children = array_keys($ppid, 1, true);
    sort($children);        // the lowest PID first: a copy the start left behind is younger than the start
    foreach ($children as $p) {
        if (comm($p) !== $told[0]) continue;
        $cmd = (string) @file_get_contents("/proc/$p/cmdline");
        if (substr($cmd, -strlen($told[1])) === $told[1] && $env !== '' && environment($p) === $env) return [$p, $cmd, $env];
    }
    return null;
}

// A process's name, command line and environment as one string.
function same($comm, $cmd, $env) { return "$comm\0\0$cmd\0\0$env"; }

// PID 1 as it is now, when it is the entrypoint (a script under its own name) or tini. Else null.
function before() {
    $comm = comm(1);
    $cmd = (string) @file_get_contents('/proc/1/cmdline');
    $env = (string) environment(1);
    $script = basename(explode("\0", $cmd)[1] ?? '');
    if ($comm === '' || $env === '' || ($comm !== 'tini' && $comm !== substr($script, 0, 15))) return null;
    return same($comm, $cmd, $env);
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
        $env = environment($p);
        $comm = comm($p);
        if ($env === false) echo "$p $comm (unread)\n";
        if (!$env) continue;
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
$told = $start = null;
$spare = [];        // what is left out while the start is the start, or isn't there yet
// Looks for the start, and keeps what PID 1 is until then. Returns whether anything may be left out now.
$look = function () use (&$told, &$start, &$spare) {
    if ($start !== null) return @file_get_contents("/proc/$start[0]/cmdline") === $start[1];
    if (($one = before()) !== null) $spare[$one] = 1;
    $told ??= told();
    $start = the_start(parents(), $told);
    if ($start === null) return $one !== null;
    $spare[same($told[0], $start[1], $start[2])] = 1;
    // What the container was started with, which docker exec gave this poller too: PID 1's first copies have it, and the
    // poller may have come after them.
    $spare[same($told[0], $start[1], (string) @file_get_contents('/proc/self/environ'))] = 1;
    return true;
};
while (!file_exists('/tmp/kit-apw.stop')) {
    $sparing = $look();
    $ppid = parents();
    foreach (tree($ppid) as $p) {
        for ($once = $start === null; ; $once = false) {
            // The environment last: a copy that execs between the reads then shows its new one, never the old one alone.
            $cmd = @file_get_contents("/proc/$p/cmdline");
            $comm = comm($p);
            $env = environment($p);
            if ($sparing && isset($spare[same($comm, $cmd, $env)])) continue 2;
            // The start may have come since this round began: look for it, and once more at this process.
            if (!$once) break;
            $sparing = $look();
        }
        $found = [];
        if ($env === false) $found[] = 'unread -';
        $step = $env && in_array('CLV_NC_FIRST_INSTALL_STEP=1', explode("\0", $env), true);
        foreach ($want as $k => $v) {
            foreach (['env' => $env, 'cmd' => $cmd] as $where => $text) {
                if (!$text || strpos($text, $v) === false) continue;
                $found[] = ($where === 'env' && $step ? 'step' : $where) . " $k";
            }
        }
        foreach ($found as $f) {
            $line = "$f $p $comm " . argbase($cmd, 0) . ' ' . argbase($cmd, 1)
                . ' ' . chain($p, $ppid, $cmd);
            if (!isset($seen[$line])) { $seen[$line] = 1; fwrite($out, "$line\n"); fflush($out); }
        }
    }
    usleep(50000);
}
