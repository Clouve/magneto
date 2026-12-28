# Writing and running magneto's tests

Run from the repo root: `bash tests/<name>.test.sh`. A test's header (its first comment block) lists its cases, options,
time and needs: read it with `sed -n '1,60p' tests/<name>.test.sh`. Most image tests take `--image <name>=<ref>` for an image that
is already built, default to `r0.clv.zone/e2eorg/<app>:latest` or build it, and remove what they made when they end.
`<app>-old` images default to the 5.0.2 tag, `2026.12.09`.

## Pipes into a grep that stops early

Under `set -o pipefail`, a pipe into a grep that can stop before its input ends (`-q`, `--quiet`, `--silent`, `-m`, `-l`, `-L`)
fails at random on a busy machine: grep exits at its first match, and the command writing into it dies of SIGPIPE on its
next write. Give grep its text with `grep -q x < <(cmd)` or `grep -q x <<< "$out"`, and keep the output in a variable first
when the writer's exit status matters (`out="$(cmd)" && grep -q x <<< "$out"`).

- A test sources `tests/lib/early-grep.sh` and calls `early_grep_check pass fail <file>...`, which fails on such a line in the
  files it names. It also catches `|&`, a grep after `timeout 5`, `sudo` or `env`, and a pipe split over several lines.
- A line that only a shell without pipefail runs, such as a script for the `sh` in a container, can end with
  `# no pipefail` and the reason, and the check skips it. For a pipe split over lines, the marker goes at the end of its last
  line.
- A Dockerfile's `RUN` lines keep the same rule whatever their shell, since a base image's `SHELL` can turn pipefail on
  (odoo:19.0's does). `tests/dockerfile-early-grep.test.sh` checks every Dockerfile.
- magneto-skills, strato and tunnel have the same two files (`tests/lib/early-grep.sh`, `tests/early-grep.test.sh`), byte for
  byte, so change all four repos together.

## Reading a container's log

A container's log can lag what it printed: Docker copies each stream into the log on its own, so a read made the moment the
app answers can miss the start's last lines. `tests/lib/docker-log-wait.sh` has the reads to use:

- `docker_log_caught_up CONTAINER SINCE [SECONDS]` writes a mark into the container's stdout and stderr and reads the log
  until both marks are there, the stdout mark on stdout. It returns 1 otherwise, and a test fails when a short log could
  pass its check.
- `whole_log CONTAINER` is the read for a test's main shell: it reads a running or a stopped container's whole log into
  `DOCKER_LOG`, and is a FAIL when it can't. Inside `$( )` use `docker_log_whole` and its status.
- `docker_log_lines` and `docker_log_after` are the line-count slices around a restart. They give no count when the wait
  fails and no slice after no count, so an earlier start's lines never reach a check.
- A check that a line is not in a log must read it so, a password check above all.
- `tests/docker-log-wait.test.sh` fails on a `docker logs` in any test or library with no `# docker logs: <why>` above its
  statement. `docker logs --tail`, for a look after a failure, needs none.

```bash
bash tests/docker-log-wait.test.sh       # those functions, on a fake docker. No daemon
```

## Other shared rules

- "Apache serves" has one rule, `tests/lib/apache-ready.sh`'s `apache_ready CONTAINER [SECONDS]`: PID 1 is apache2 (the images
  up to 5.0.2), or PID 1 is tini and a process of root's whose parent is PID 1 is apache2 (from 5.0.3). It sets `APACHE_PID`,
  so a check of Apache's own environment reads that process, never tini's, which keeps the container's whole environment.
  A loop inside a container runs the same look from `APACHE_READY_LOOK`.
- A test names its containers, volumes, networks and image tags with its run's PID, so two runs at once don't touch each
  other's.
- `tests/called-functions.test.sh` fails when a test calls a function that doesn't exist. bash only prints "command not
  found" for one and goes on, so a case renamed without its call would pass unchecked. It reads names with an
  underscore, so give a case's function one. It doesn't look inside a script that a test writes out or quotes.
- What only the signal writer may print, and the helpers that check it: `signal-writer.md`.
- Test caches and machine-local locks: `lib/new-disk-passes.sh`'s `nd_cache_base` and `nd_lock_dir` (see
  `new-cluster-disks.md`). Never `/tmp` on a machine with a devenv checkout.

```bash
bash tests/apache-ready.test.sh          # Needs Docker
bash tests/called-functions.test.sh      # every function a test calls exists. No Docker
bash tests/test-run-names.test.sh        # app-ops-password and odoo-non-root name what they make with their PID. No Docker
```
