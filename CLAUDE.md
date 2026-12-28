# CLAUDE.md

Guidance for AI agents working in this repository. Run every command from the repo root unless it says otherwise.

## Project Overview

**Magneto** packages containerized applications for Clouve's Kubernetes marketplace with Docker Compose. `apps/` has one
folder per app: WordPress, Moodle, Gibbon, LimeSurvey, Odoo, ownCloud, Nextcloud, SuiteCRM and AI Studio. `bundles/` combines
apps that run as they are: `education-kit` (Gibbon + Moodle: sign-in, enrollment sync) and `crm-kit`, the Customer Kit
(LimeSurvey + SuiteCRM: survey responses become leads and cases).

Each app folder has:
- `clv-docker-compose.yml`: the marketplace manifest, with Clouve's `x-clouve-*` metadata and no host volume mounts. One per
  app; its AI-disabled twin `clv-docker-compose-basic.yml` was retired on 2026-10-18.
- `docker-compose.yml`: local development and testing. `TEST_DOMAIN` and `TEST_PORT` set the address (Gibbon's port
  is `GIBBON_PORT`, and AI Studio's are `TEST_PAGE_PORT` and the others in its file).
- `image/`: `Dockerfile`, `build.config` (image names), `installer/` (`entrypoint.sh` and the start's scripts), `context/<app>/CONTEXT.md.tpl`
  (the AI Assistant's persona for the app) and, for most, a database image in `mysql/`, `mariadb/` or `postgres/`.
- `README.md` (all but AI Studio): the image's design, support's runbooks and what each start does.

## What to read for which task

The big files are references: list the headings with `grep -n '^##' <file>` and read the section, not the file. A test's
header (its first comment block) and a script's header say what it does; read them instead of running it to find out.

| Working on | Read |
|---|---|
| One app's image, scripts or persona | the app's `README.md` section, and `docs/testing/<app>.md` (`moodle`, `gibbon`, `owncloud`, `odoo`, `wordpress`, `nextcloud`, `limesurvey`, `suitecrm`, `ai-studio`) |
| The Customer Kit | `bundles/crm-kit/README.md`, `docs/testing/customer-kit.md` |
| The Education Kit | `bundles/education-kit/README.md`, `docs/testing/moodle.md` and `gibbon.md` |
| A manifest field, or a new app or bundle | `README.md` (the packaging spec), by section; then `./check-manifests.sh` |
| Listing text, personas | `docs/testing/manifests-and-personas.md` |
| Whether a start installs, a stop, the stand-in, `repair.sh` | `docs/testing/install-gate.md` |
| What a container logs, `clouve-signal.sh` | `docs/testing/signal-writer.md` |
| The clouve-ops sshd, passwords, database images | `README.md`, "The clouve-ops SSH channel"; `docs/testing/passwords-and-ssh.md` |
| Volumes, a first start on a cluster, the push gate | `README.md`, "Volumes on a cluster"; `docs/testing/new-cluster-disks.md` |
| `build.sh`, `start.sh`, `test.sh` and the other scripts | the script's header, `DEVELOPER_GUIDE.md`, `docs/testing/repo-scripts.md` |
| Writing or fixing a test | `docs/testing/writing-tests.md` |
| Registry logins, a push that fails with 401 or `blob ... not found` | `DEVELOPER_GUIDE.md`, "Registry logins" and "Push failures on a rig's Harbor" |
| A blank AI Assistant terminal on a local cluster | `docs/websocket-tls.md` |
| The AI Assistant container, its skills | the sibling repos magneto-agent and magneto-skills |

## Common Commands

```bash
./build.sh wordpress                 # build an app's images (amd64 + arm64); a path works too, --all builds every app
./start.sh wordpress                 # start it; --cleanup starts fresh: it deletes the app's local data without asking
./logs.sh wordpress [service] -f     # -n 50 for the last lines
./status.sh wordpress
./stop.sh wordpress                  # --cleanup also deletes the data, without asking
./test.sh apps/wordpress             # change the app's address and check that it follows
./check-manifests.sh                 # every marketplace manifest against the publish wizard's rules
bash tests/new-disk-start.test.sh wordpress    # start it the way a cluster starts a new install
bash tests/<name>.test.sh            # one test; docs/testing/ says which cover what you changed
```

For the local AI Assistant, export `MAGNETO_AGENT_LLM_BASE_URL` and `MAGNETO_AGENT_LLM_KEY`, or `ANTHROPIC_API_KEY`, before
`./start.sh`. Clouve deployments use a managed key and never read these.

## Pushing images

```bash
./build-e2e.sh wordpress                               # this machine's rig's Harbor, <RIG_REGISTRY_HOST>/e2eorg (devenv/rig --env)
./build.sh wordpress --push --tag 2026.11.11           # the same, that one dated tag. Without --tag it pushes :<DATE> and moves :latest
./build-dev.sh wordpress --push --tag 2026.11.11
./build-uat.sh wordpress --push --tag 2026.11.11
./build-prod.sh wordpress --push --tag 2026.11.11
./build.sh wordpress --push --prune                    # rebuild from scratch and upload every layer
```

- **Dated tags, never over an old one.** A push to dev's, UAT's or prod's registry, or to any other but this machine's own
  rig's, needs `--tag <YYYY.MM.DD>` (a suffix such as `2026.11.11-2` is fine) that none of the app's images has there yet.
  `build.sh` refuses anything else before it builds. Images reach an environment only as new dated tags, through a listing's
  new version, never over a dated tag or as `:latest`: every running deployment on that tag would pull the new image at its
  next restart.
- **UAT and prod pushes need a new-disk pass.** `build-uat.sh` and `build-prod.sh` refuse an app until
  `bash tests/new-disk-start.test.sh <app>` has passed on its current source, on this machine. Any change to a file under the
  app's folder, its README included, makes the pass stale. `--skip-new-disk-check` pushes anyway, for emergencies only.
- **An app with a ready-made database (`image/installer/<app>-ready.json`) needs an up-to-date one too.** When the app's version,
  its MySQL or the source it was made from changed, the push stops and names the `apps/<app>/ready-db/make.sh` to run
  (`lib/ready-db-record.sh`). Any other push only warns.
- **Push with these scripts, never `docker push`.** The app images' Dockerfiles set `io.clouve.signal=1`, which marks Clouve's
  own images. A push to a project that isn't Clouve's own (`HOUSE_PROJECTS` in `build.sh`), e2eorg included, sets it to 0, and
  thermo refuses a listing with a `1` image unless its organization is a house organization.
- **openssh-server images wait for the AI Assistant.** A rebuilt image with openssh-server goes to an environment only after
  that environment's AI Assistant image is magneto-agent 4.5.3 or later and its AI Assistants have restarted onto it. Where
  such an image runs, the AI Assistant image never goes back below 4.5.3 (`README.md`, "The clouve-ops SSH channel").
- **An ownCloud listing version needs the pin gate first.** Neither ownCloud nor MariaDB runs older code on data a newer one
  wrote, so before the version goes to an environment, list the images that environment's deployments run
  (`tests/owncloud-images.sh`) and run `tests/owncloud-pin-check.sh` on them. Publish only when both pins print `ok`. The
  steps are in `docs/testing/owncloud.md`, "Before an ownCloud listing version goes to an environment".
- The rig's own Harbor needs neither a dated nor a new tag (`PUSH_NEEDS_DATED_TAG=1` turns both rules on there), so the E2E
  suite can re-push its fixture tag. With no `REGISTRY`, `--push` pushes nothing on a machine that isn't a rig. A local build
  tags `r0.clv.zone/e2eorg/<image>` on every machine, the names the compose files run.
- Log out before you log in as another registry user (`./logout.sh`): Docker Desktop's credential helper ignores overwrites,
  and pushes keep using the old robot.

## Testing on new cluster disks

After every change to an app's image, entrypoint or compose files, run `bash tests/new-disk-start.test.sh <app>` on the machine
that will push. After a fix to an app that already has installs, also run it with `--upgrade-from <previous dated tag>`: the
previous build installs, the fix restarts on the same volumes, and each volume's top folder must keep its owner and mode.
Build and push from a git work tree at the release's commit, never from a `git archive` copy: the pass is a hash of the files
git lists. How to start from the images an environment's tenants run (pulled by digest and tagged `envpin`), what counts as a
pass, and the tests of the runner itself are in `docs/testing/new-cluster-disks.md`.

## Rules for images

- **A new volume on a cluster is an empty disk**: a top folder of root's (mode 755), `lost+found`, and none of the files the
  image keeps at that path. Docker's named volumes copy the image's folder in instead, which is how Nextcloud's first GKE
  install broke while every local test passed. So the entrypoint starts as root, makes each volume's top folder usable for the
  app's user before anything runs as that user, keeps the files it needs outside volume paths and copies them in when they are
  missing, and treats `lost+found` as empty. A fix for an app with installs changes only what a working install never has.
- **Root never trusts the volume.** Site code runs as www-data (or odoo) and can put a link, a pipe or a forged file anywhere
  on it. Root never runs the site's code, and reads, writes, renames and removes there only from inside a checked folder,
  never through a link. Whether a start installs is decided by root's own record (the install gate), never by a marker file
  or `config.php`.
- **Passwords leave the environment first.** tini is PID 1 and keeps the container's environment for the AI Assistant. The
  start unsets `CLOUVE_OPS_PASSWORD`, the owner's password and its other secrets before its first step (Odoo: before it starts
  Odoo; a database image: before it execs the server), and never puts one on a command line or in a
  log.
- **No SSH host keys in an image**: `rm -f /etc/ssh/ssh_host_*` in the `RUN` that installs openssh-server. Each container makes
  its own at start. The clouve-ops sshd starts only when the platform injects `CLOUVE_OPS_PASSWORD`, so an image also runs
  without the AI Assistant.
- **stdout is for Clouve's signal lines**, which alerts count. An entrypoint's first command is `signal_start`, and only
  `signal_line` writes one. The app's own output goes to stderr.
- **A start that must not go on waits, healthy, for a person.** It logs one `[clouve-start] STOPPED <app>:` line (or
  `[clouve-upgrade] FAILED`), leaves a root-owned note `needs-attention` that the AI Assistant can read, and serves the
  stand-in's page with sshd up. The stand-in answers the health check with the header `X-Clouve-Standin` also while an app
  installs or upgrades, so anything that waits for an app checks for that header.
- **Files that are the same bytes in several images** (`install-gate.sh` and `clouve-signal.sh` in eight, `standin/` in six,
  `root-paths.sh` in three): change every copy together. Tests compare them.
- **Dockerfiles**: every `FROM` and `COPY --from` names a tag other than `:latest`, because builds pull the base. `COPY` keeps
  the build folder's modes, so `build.sh` refuses an `image/` folder with files others can't read (a copy made under
  `umask 077`) and prints the `chmod` that puts it right.
- LimeSurvey and SuiteCRM keep the app's code outside the volume and upgrade an older site in place at start, with a backup
  first and the old version put back when the upgrade fails. The upgrade tests run the README runbooks' code blocks as they
  are written, so a changed block needs its test.

## Rules for manifests

`README.md` is the spec; `./check-manifests.sh` checks what a file can show. What bites most often:

- `appTitle` is the app's own name ("Moodle", never "Moodle with AI Assistant"): the deployment page shows it whether or not
  the customer added the AI Assistant. All apps but ownCloud, and both bundles, carry `x-clouve-agent: enabled: true`.
- No `{{` or `}}` in any value, and no placeholder: Clouve writes its own expressions after the check. Single braces such as
  `{user.userEmail}` are fine. ("Values Clouve refuses")
- Leave out `appIcon` (the wizard's upload writes it), `quota` (retired) and any API key or model setting (Clouve manages model
  access).
- A new version keeps every volume's name, every container that has a volume, the main app and the AI Assistant. ("New versions
  and running deployments")
- `x-clouve-database-password` only where every container that reads the password reads it from its environment at start or at
  each request. ("Database password rotation")
- Host aliases are siblings (`studio-acme-12.clouve.app`), never nested. ("Host aliases")
- Text about the AI Assistant's price and usage has to be true for a paid plan and for a free trial or free services
  (`tests/listing-ai-copy.test.sh`).

## Rules for shell scripts and tests

- Under `pipefail`, never pipe into a grep that stops early (`-q`, `-m`, `-l`, `-L`): it fails at random on a busy machine. Use
  `grep -q x < <(cmd)` or `grep -q x <<< "$out"`. A Dockerfile's `RUN` lines keep the same rule.
- A script reads its arguments before it does anything: `-h` or `--help` alone prints the help, and an argument it doesn't take
  is refused with status 2 and nothing done.
- Read a container's log with the helpers in `tests/lib/docker-log-wait.sh`: a plain `docker logs` can miss the last lines.

## AI Studio

`apps/ai-studio/` is an Ubuntu 26.04 LTS workspace pre-seeded with a running MERN starter: Node.js 22, MongoDB 7.0, an Express
API on `:4000`, a Vite React frontend on `:5173` and mongo-express on `:8081`, all under `supervisord` (there is no systemd). It
is not a UI host. It is a sibling workspace that the Magneto Agent operates: the customer talks to the agent in the chat, and
the agent signs in as `clouve-ops` (passwordless sudo) and works on `/home/clouve-ops/projects/starter/`.

- On a cluster the dev servers are reached through clv-proxy at `https://<port>-<workspace-id>.<base>/`, which signs the user in
  first. The deployment's own address goes to port 80, where the `page` program (busybox httpd as nobody) serves a fixed page
  that points to the AI Assistant at `ai-<AI_STUDIO_APP_HOST>`. Never let it show the Vite dev server.
- Four volumes (`/home`, `/usr`, `/opt`, `/var`) persist, so installed packages, user files and Mongo data survive a restart.
- The agent's behavior is the `ai-studio` skill in magneto-skills (`plugins/ai-studio/`), the persona is
  `apps/ai-studio/image/context/ai-studio/CONTEXT.md.tpl`, and the seed's source is `apps/ai-studio/image/seed/`.
- Locally: `./build.sh ai-studio && ./start.sh ai-studio`, then http://localhost:5173 (API `:4000`, mongo-express `:8082`), or
  `ssh -p 2222 clouve-ops@localhost` with the password set in `apps/ai-studio/docker-compose.yml`.
