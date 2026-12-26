# Management scripts

How to use magneto's shared scripts: `start.sh`, `stop.sh`, `logs.sh`, `status.sh` and `test.sh`, how all of them and
`build.sh` find an app, and registry logins and push failures. Packaging is in [README.md](README.md), the push rules are in
[CLAUDE.md](CLAUDE.md), and each script's own header lists its options (`-h` or `--help`, alone, prints it for `build.sh`,
`start.sh`, `stop.sh`, `status.sh` and `test.sh`).

## Naming an app or a bundle

Every script takes one of three forms:

1. A simple name, such as `wordpress` or `education-kit`: searched in `apps/` and `bundles/` only.
2. A path with a `/` in it. It is resolved as an absolute path, then relative to the current directory (when the folder is
   there and has the expected entry: `image/` for `build.sh`, `docker-compose.yml` for the others), then relative to the
   magneto folder. So the scripts run from anywhere, and on a sibling repo too.
3. Nothing, from inside an app's or a bundle's folder: `cd apps/gibbon && ../../start.sh`.

```bash
./start.sh wordpress                       # from the repo root
./magneto/build.sh ./magneto-agent         # from the workspace root, on a sibling repo
./magneto/build.sh apps/wordpress          # falls back to magneto/apps/wordpress
```

## The scripts

```bash
./start.sh <app> [--cleanup] [--docker-volumes]
./stop.sh <app> [--cleanup | -v]
./logs.sh <app> [service] [-f | --follow] [-n N | --lines N]      # the last 100 lines by default
./status.sh <app>                                                 # containers, health and resource usage
./test.sh <app-path> [domain1] [domain2] [port] [--docker-volumes]
```

- `--cleanup` removes the volumes and all data, the local folders that `docker-compose.yml` mounts included (one with a
  `.keep` or `.gitkeep` file keeps that file). It doesn't ask first.
- New volumes start the way a cluster gives them to a new install: an empty disk with a top folder of root's and
  `lost+found` in it, and none of the image's files (README.md, "Volumes on a cluster"). Volumes that already exist stay as
  they are. `--docker-volumes` gives new ones Docker's copy of the image's folder instead, for comparing the two while
  debugging; a cluster never does this.
- Needs Docker Engine 20.10 or later. The scripts run the `docker compose` plugin, or `docker-compose` (1.29 or later) where Docker has no plugin, and stop with one message
  when the machine has neither.
- An agent-enabled app takes model access for the local AI Assistant from your shell. Local runs only: Clouve deployments use
  a managed key and never read these.

  ```bash
  export MAGNETO_AGENT_LLM_BASE_URL=https://llm.example.com MAGNETO_AGENT_LLM_KEY=<litellm-key>
  # ...or: export ANTHROPIC_API_KEY=<your-anthropic-key>
  ```

A local app answers at http://localhost:8080 unless its `docker-compose.yml` says otherwise. The Education Kit has Moodle on
8080, Gibbon on 8081 and the AI Assistant on 8082.

### test.sh: a new address

`test.sh` checks that an app follows a changed address without any file edited. It starts the app at the first domain, waits
until the app itself answers (a stand-in with the header `X-Clouve-Standin` doesn't count), stops it, starts it at the second
domain, looks in the log for the image's own line for the change, does the same back to the first domain, and cleans up.
Defaults: `t1.test.clv`, `t2.test.clv`, port 8080.

It works by environment variable substitution in the app's `docker-compose.yml`:

```yaml
environment:
  PUBLIC_URL: http://${TEST_DOMAIN:-t1.test.clv}:${TEST_PORT:-8080}
```

| App | Variable |
|---|---|
| WordPress | `WORDPRESS_SITE_URL` |
| Moodle | `MOODLE_URL` |
| Gibbon | `GIBBON_URL` |
| LimeSurvey | `PUBLIC_URL` |
| SuiteCRM | `SUITECRM_URL` |
| Nextcloud | `NEXTCLOUD_URL` |
| Odoo | `ODOO_URL` |
| ownCloud | `OWNCLOUD_DOMAIN` |

AI Studio and the bundles take no `TEST_DOMAIN`: `test.sh` tests only that they start and answer. How it judges a change, and
what a new app needs, is in [docs/testing/repo-scripts.md](docs/testing/repo-scripts.md).

## Registry logins

Docker stores one credential per registry, and Docker Desktop's credential helper silently ignores overwrites:
`docker login` as a new user "succeeds", but pushes keep using the old (project-scoped) robot. Always log out first:

```bash
./logout.sh                  # this machine's rig's Harbor image host, where a plain --push goes; nothing on a machine that isn't a rig
./logout.sh r0.clv.zone      # a named registry: rig 0's Harbor, another rig's, or any other
docker login <registry> -u 'robot$<project>+<name>' -p '<secret>'
```

## Push failures on a rig's Harbor

- **`unexpected status from HEAD request ... 401 Unauthorized`**: the robot belongs to another Harbor project, or to the
  other rig's Harbor. Robots are project-scoped and belong to one Harbor. `build-e2e.sh` and a plain `build.sh --push` push to
  `e2eorg` on this machine's rig, so log in to that rig's Harbor with its own `robot$e2eorg+...`:
  - rig 0 (clouve-jobs): `r0.clv.zone`, a robot issued on rig 0, rig0.clouve.dev, to ca@clouve.com;
  - rig 1 (clouve-dev): `r1.clv.zone`, a robot issued on rig 1, rig1.clouve.dev, the same way. Rig 0's robot gets the same
    401 there.
- **`unknown: blob sha256:... not found`**, with only never-pushed images succeeding: Harbor's database was recreated but its
  storage kept older repositories. BuildKit remembers which repositories already hold each layer and asks Harbor to mount it
  from there instead of uploading, and the new database has never seen the layer. Add `--prune` (a full rebuild, then every
  layer is uploaded). strato's `setup-harbor` gives each new kind cluster its own storage folder, so this shouldn't recur
  there.
