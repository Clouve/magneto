# Testing on new cluster disks, and the push gate

Every app and bundle must start the way a cluster starts a new install: each volume a new disk, each container judged by
its own `x-clouve-healthcheck` probe within the deadline below, then a 90-second settle period in which nothing may exit,
restart or fail its probe for longer than the platform allows. README.md, "Volumes on a cluster", says what a new disk
looks like and the rules an image follows because of it. Run everything from the repo root. Needs Docker and python3 with
PyYAML.

```bash
bash tests/new-disk-start.test.sh <app-or-bundle>      # or --all. Builds the app first; a bundle runs its apps' images as they are
bash tests/new-disk-start.test.sh <app> --upgrade-from <previous dated tag>
```

`tests/new-disk-start.test.sh`'s header has every option, what is judged and the exit codes. Each run uses its own Compose
project with no published ports and no fixed container names, so it never collides with a local stack. It gives each
container the CPU and memory of the smallest plan (`cpuBase`, `memoryBase`), with no swap beyond that. The deadline is
`initialDelay + failureThreshold × interval` seconds, at most 600 (the time the platform's launch job waits). That is the
time Kubernetes gives a version published before 5.0.6; since then it gives longer, so the test is stricter. An HTTP probe
asks the container's IP, follows redirects to the same host and judges the last answer, as the kubelet does.

## What counts as a pass

- Run it after every change to an app's image, entrypoint or compose files, on the machine that will push.
  `build-uat.sh` and `build-prod.sh` push an app only when it passed on its current source there.
- The record is per app and holds a hash of every file under `apps/<app>/` that git tracks or would track, READMEs
  included (`lib/new-disk-passes.sh`). Any change to one makes it stale. It lives in `magneto/new-disk-passes/` under the
  test cache folder: `$CLOUVE_LOCAL/cache`, else `devenv/.local/cache` beside this clone, else the per-user cache folder.
  `MAGNETO_NEW_DISK_PASS_DIR` overrides it.
- A pass counts only from a full run that built the app itself, with the full settle. A shorter `--settle`, `--no-build`,
  `--upgrade-from` and a bundle's run don't count.
- The hash comes from `git ls-files`, so a UAT or prod build runs from a git work tree at the release's commit, never from
  a `git archive` copy, and never with `--skip-new-disk-check`:

  ```bash
  git worktree add --detach <folder> <tag or commit> && cd <folder>   # then the plain run and the --upgrade-from run
  ```

- `--skip-new-disk-check` pushes anyway and says so, for emergencies only. It doesn't lift the dated-tag rule.

## After a fix to an app that already has installs

Run the test with `--upgrade-from <previous dated tag>` as well: the previous build installs, the fix restarts on the same
volumes, and each volume's top folder must keep its owner and mode. A push still needs the plain run too.

### Starting from what an environment's tenants run (envpin)

Pull each container's image the listing pins, by digest. For a listing that pins `:latest`, read the digest `:latest` has
now, before any push. Tag every one of them with one name of its own, then check that the log names that tag for every
service:

```bash
docker pull <registry>/<org>/<repo>@sha256:<digest>
docker tag <registry>/<org>/<repo>@sha256:<digest> r0.clv.zone/e2eorg/<repo>:envpin
bash tests/new-disk-start.test.sh --no-build --upgrade-from envpin <app>
```

The runner refuses `--upgrade-from latest`, and a tag that only some of the target's images have.

## The stand-in

A stand-in that answers an image's health check during an install or an upgrade is not the app. The runner tells it by the
header `X-Clouve-Standin` and waits for the app itself, up to 600 seconds, since the stand-in keeps the probe passing in the
meantime.

## The tests of the helper, the runner and the gate

```bash
bash tests/new-disk-volumes.test.sh          # the volume helper, start.sh, the runner and the push gate, on fake apps. About 10 minutes
bash tests/new-disk-volumes-bash32.test.sh   # the helper's bash 3.2 checks (macOS ships 3.2). About 7 minutes
bash tests/new-disk-upgrade-tags.test.sh     # --upgrade-from's image lookup, on a fake docker
bash tests/new-disk-standin.test.sh          # the runner against a stand-in, with made-up answers. No Docker
bash tests/new-disk-passes-dir.test.sh       # where the records, caches and locks go (nd_cache_base, nd_lock_dir). No Docker
```

The bash 3.2 checks run in `mirror.gcr.io/library/bash:3.2`, pulled when it is missing. When it can't be pulled, the test
fails those checks as "not checked" instead of passing them. Two runs of `new-disk-volumes` on one machine take turns, on a
lock in the machine-local locks folder: `$CLOUVE_LOCAL/locks`, else `devenv/.local/locks` beside this clone, else
`$XDG_RUNTIME_DIR` or `/tmp`.
