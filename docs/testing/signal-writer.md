# The signal writer: stdout is for Clouve's signal lines

Clouve's alerts count lines of an app container's stdout, so only Clouve's own signal lines may reach that stream: never
the app's output, and never a visitor's text that the app logs. `installer/clouve-signal.sh` keeps it so in the eight app
images with an install gate (all but AI Studio's). Odoo's copy is the master and the others are the same bytes. Its header
explains the mechanism; read it before you change it.

## Rules

- An entrypoint's first command is `signal_start`, before anything that can fork. It starts one writer of root's that alone
  holds the container's stdout, and moves the entrypoint's own stdout, and so every process it starts, to stderr.
- `signal_line` is the only way to write a signal line. The writer passes only lines that start with a lower-case tag,
  `[name] `, and drops any other with a note on stderr. A line is cut to 1000 bytes and its control characters are removed.
  It never blocks: a writer that is gone gives `[clouve-signal] LOST <line>` on stderr. `signal_line` waits up to 2 s until
  the writer has taken the line, so a start that ends right after it doesn't take the line along.
- With no `/run/clouve-signal` (an entrypoint that hasn't called `signal_start`), `signal_line` prints to its own stdout.
  When the folder is there but can't be reached (a process of www-data's), the line is LOST, never plain output.
- The start runs these functions before it unsets the container's passwords, so every program they start gets `PATH` alone:
  `_signal_bare` runs it from a subshell as `exec -c env PATH="$PATH" PROGRAM`. Never `env -i`, which itself starts with the
  whole environment, and never an unset of each exported name, which misses an entry whose name isn't a shell name.
- Whether a writer runs is the FIFO's answer (a reader there), never a pid file, so a docker restart starts exactly one.
- An image that ships the file carries `LABEL io.clouve.signal=1` once, in its last stage, and no other image has it.
  `build.sh` sets it to 0 on a push to a project that isn't Clouve's own (`CLAUDE.md`, "Pushing images").

## Tests

```bash
bash tests/clouve-signal.test.sh [--base <ref>]... [--image <app>=<ref>]... [bases|apps]...   # About 4 minutes. Needs Docker
```

`bases` runs the file in the bases the images build on; `apps` runs it in each of the eight app images (default
`r0.clv.zone/e2eorg/<app>:latest`). The image tests check the same rule on real starts, with two shared helpers:

- `tests/lib/stdout-check.sh`: `stdout_check CONTAINER` says whether only the writer holds stdout (tini as PID 1 is
  allowed). `stdout_streams CONTAINER ERE` counts the pattern on each stream, and stdout's other lines.
- `tests/lib/signal-stream.sh`: the LimeSurvey and SuiteCRM tests call it before they remove a container. Stdout holds only
  signal lines and the tests' own marks, and stderr none of the lines Clouve's alerts count. A container that an old image
  made is left out.

How to read a container's log in a test without missing lines is in `writing-tests.md`.
