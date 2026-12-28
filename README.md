# Marketplace Application Packaging Guide

How to package an application, or a bundle of applications, for Clouve's Kubernetes marketplace: the folder structure, the
Dockerfiles, the manifest and its rules, and what a container may count on when a cluster starts it.

This is a reference. Read the section you need, not the whole file (`grep -n '^##' README.md` lists them with their lines).
How to run the scripts is in [DEVELOPER_GUIDE.md](DEVELOPER_GUIDE.md), the push rules are in [CLAUDE.md](CLAUDE.md), and the
tests are described in `docs/testing/`.

| Section | What is in it |
|---|---|
| [Directory Structure](#directory-structure) | the files of an app and of a bundle, container names |
| [Dockerfile Best Practices](#dockerfile-best-practices) | base images, [The clouve-ops SSH channel](#the-clouve-ops-ssh-channel) |
| [Docker Compose Configuration](#docker-compose-configuration) | the local `docker-compose.yml` |
| [Marketplace Manifest Configuration](#marketplace-manifest-configuration) | every `x-clouve-*` field: [AI Assistant](#ai-assistant-x-clouve-agent), [metadata](#container-metadata-x-clouve-metadata), [Host aliases](#host-aliases-x-clouve-host-aliases), [New versions and running deployments](#new-versions-and-running-deployments), [Values Clouve refuses](#values-clouve-refuses), [Environment Variable Types](#environment-variable-types-x-clouve-environment-types), [Template Variables](#template-variables), [Database password rotation](#database-password-rotation-x-clouve-database-password) |
| [Health Checks and Readiness](#health-checks-and-readiness) | `x-clouve-healthcheck`, the stand-in |
| [Initialization and Entrypoint Scripts](#initialization-and-entrypoint-scripts) | what an entrypoint does, in order |
| [Volume Management](#volume-management) | `x-clouve-volumes`, [Volumes on a cluster](#volumes-on-a-cluster) |
| [Build Configuration](#build-configuration) | `build.config` |
| [Testing Your Application](#testing-your-application) | the new-disk test, the checklist |

---

## Directory Structure

### Single Application Structure

```
apps/
└── my-application/
    ├── README.md                    # Application documentation
    ├── logo.png                     # Application logo (recommended: 256x256)
    ├── docker-compose.yml           # Development/testing configuration
    ├── clv-docker-compose.yml       # Marketplace manifest with metadata
    └── image/                       # Custom Docker image build files
        ├── Dockerfile               # Main application Dockerfile
        ├── build.config             # Build configuration variables
        ├── installer/               # Initialization scripts
        │   ├── entrypoint.sh        # Custom entrypoint wrapper
        │   ├── install.sh           # Installation logic (optional)
        │   └── ...                  # Additional helper scripts
        └── <database>/              # Database container (mariadb/, mysql/, postgres/)
            └── Dockerfile           # Database Dockerfile
```

### Application Bundle Structure

```
bundles/
└── my-bundle/
    ├── README.md                    # Bundle documentation
    ├── description.txt              # Short bundle description
    ├── logo.png                     # Bundle logo
    ├── app1.png                     # Logo for included app 1
    ├── app2.png                     # Logo for included app 2
    ├── docker-compose.yml           # Development configuration
    └── clv-docker-compose.yml       # Marketplace manifest
```

A bundle runs the images of its apps as they are, so it has no `image/` directory. Its containers share one network, each main
application has its own port and address, and environment variables of type `containerReference` connect the apps.

### Container Naming Conventions

- **Main container:** Use the application name (e.g., `wordpress`, `moodle`)
- **Supporting containers:** Prefix with main app name (e.g., `wordpress-mariadb`, `moodle-mysql`)
- Containers reach each other by these names, so an app's `DB_HOST` is its database container's name

---

## Dockerfile Best Practices

Take a house image as the example: `apps/wordpress/image/Dockerfile` extends an official image, and
`apps/moodle/image/Dockerfile` builds an app on `php:8.3-apache`.

- Name every base with a tag other than `:latest`, in each `FROM` and `COPY --from`. Builds pull the base, so an untagged one
  would move to a new major version by itself, and `build.sh` refuses to push it.
- When you extend an official image, leave its entrypoint as it is, put your scripts at a path of their own (such as
  `/clouve/<app>/installer/`), and call the original entrypoint from your wrapper.
- `COPY` keeps the build folder's file modes. `build.sh` refuses an `image/` folder with a file or folder others can't read.
- A `RUN` line never pipes into a grep that stops early (`docs/testing/writing-tests.md` says why).
- Repackage a database image too, even with nothing to add: it avoids Docker Hub's rate limits and keeps one source for
  every image. An app with an AI Assistant needs its own, with the sshd below.

### The clouve-ops SSH channel

An image the AI Assistant works in runs an sshd for the `clouve-ops` account,
which its entrypoint starts in the background (`start-clouve-ops-sshd.sh`).
Five rules come with it:

- **No SSH host keys in the image.** Installing openssh-server makes host keys.
  Delete them in the same `RUN` (`rm -f /etc/ssh/ssh_host_*`): kept, they ship
  to every deployment, and every tenant has the same host key. Each container
  then makes its own when its sshd starts (`ssh-keygen -A`), so the keys change
  at every container start. Every image with the sshd does this since 4.5.5
  (`tests/ssh-host-keys.test.sh` checks them, `tests/moodle-ssh-host-keys.test.sh`
  Moodle's); the MySQL images (Oracle Linux) never made any.
- **Push a rebuilt image only where the AI Assistant keeps no host keys.** An
  AI Assistant older than magneto-agent 4.5.3 saves each sibling's host key,
  and refuses the sibling once that key changes. A rebuilt image's key does
  change: at every start when the image ships none, and at the rebuild itself
  when it still ships one. So push a rebuilt image with openssh-server to an
  environment only after that environment's AI Assistant image is
  magneto-agent 4.5.3 or later, which saves no sibling keys, and its running
  AI Assistants have restarted onto it. Until then, the app's skill has to
  pass `-o UserKnownHostsFile=/dev/null` itself, as the Nextcloud and AI Studio
  skills do. Where such an image runs, the AI Assistant image stays at 4.5.3
  or later: to roll it back below that, put the earlier app images back first.
- **A PID 1 that reaps.** An SSH session can leave processes whose parent has
  gone, and PID 1 inherits them. Make tini PID 1 when the image's own server
  doesn't reap them (Odoo, MySQL and MariaDB don't), or when it takes such a
  process for one of its own (PostgreSQL does: when one ends with an error or
  a signal, PostgreSQL ends every connection and restarts). Install the `tini`
  package and set `ENTRYPOINT ["/usr/bin/tini", "--", "<your entrypoint>"]`.
  tini passes signals on to its child, so `docker stop` and a `kill -HUP 1`
  restart still reach the server. In a database image, also start the sshd
  detached, `( start-clouve-ops-sshd.sh & )`: the subshell exits at once, so
  sshd's parent is tini, not the database server that the entrypoint's `exec`
  turns the shell into. Both Odoo images and the six MySQL and MariaDB images
  do this (`tests/odoo-init.test.sh`, `tests/db-image-zombies.test.sh`). Oracle
  Linux, the MySQL images' base, has no tini package, so they copy Debian's
  static build from a build stage. Add a new database image to
  `tests/db-image-zombies.test.sh`'s lists.
- **The password stays with sshd.** `CLOUVE_OPS_PASSWORD` signs in as clouve-ops, who has sudo, so nothing that a tenant's
  code can read may hold it. An app image copies it and its other secrets into shell variables that it never exports,
  unsets them before its first step, and gives sshd the password on its stdin (PHP's getenv() reads Apache's
  environment). Odoo's takes every secret out of the environment right before it starts Odoo. A database image unsets it
  after it starts sshd and before it execs the database server, whose environment anything that runs as the database's
  user can read. tini, PID 1, keeps the password in an environment only root can read, and the AI Assistant never copies
  it. `tests/admin-password.test.sh`, `tests/app-ops-password.test.sh` and `tests/db-image-zombies.test.sh` check it.
- **Root reads `/etc/shadow` by its mode.** Oracle Linux, the MySQL images'
  base, ships that file with mode 000, which root reads only with a capability.
  On a host with Ubuntu's AppArmor profile for `unix_chkpwd`, PAM's password
  helper, an unconfined container (kind's pods) then refuses every password.
  Those images' `start-clouve-ops-sshd.sh` makes the file 0400 at every start:
  only root reads it, as before. `tests/db-image-ssh-sign-in.test.sh` checks
  that clouve-ops signs in to every database image and that nobody else does.
  Add a new database image to its lists.

---

## Docker Compose Configuration

`docker-compose.yml` is the local version of the app: the same containers with test values, named volumes, a shared network, a
`healthcheck`, and `depends_on` with `condition: service_healthy` for the database. `apps/wordpress/docker-compose.yml` is an
example. Containers reach each other by service name, not by `container_name`.

### Environment Variable Substitution

The address and the port come from the environment, so that `./test.sh` can change them without editing a file:

```yaml
    ports:
      - "${TEST_PORT:-8080}:80"
    environment:
      # Default: http://t1.test.clv:8080. Override with TEST_DOMAIN and TEST_PORT
      APP_URL: http://${TEST_DOMAIN:-t1.test.clv}:${TEST_PORT:-8080}
```

---

## Marketplace Manifest Configuration

The marketplace manifest (`clv-docker-compose.yml`) extends standard Docker Compose with metadata extensions.
`apps/wordpress/clv-docker-compose.yml` is a complete example with an app, a database and the AI Assistant.
`./check-manifests.sh` checks every manifest here against the rules a file can show.

### One manifest per app

Each app has one marketplace manifest. The AI-disabled twin
(`clv-docker-compose-basic.yml`) was retired on 2026-10-18, and no app has one.
An agent-capable app publishes a single listing: its manifest carries an
`x-clouve-agent: enabled: true` block, and the customer chooses the AI Assistant
at install. Its `appTitle` is the app's own name, such as "Moodle", never
"Moodle with AI Assistant", because the deployment page shows the title whether
or not the customer added the AI Assistant. The images also run without it,
because the `clouve-ops` sshd in them starts only when the platform injects
`CLOUVE_OPS_PASSWORD`.

The agent-capable apps here are WordPress, Moodle, Gibbon, Odoo, Nextcloud,
LimeSurvey, SuiteCRM and AI Studio, and both bundles: the Education Kit
(Gibbon and Moodle) and the Customer Kit (LimeSurvey and SuiteCRM). ownCloud
has no AI Assistant.

### AI Assistant (`x-clouve-agent`)

An agent-capable manifest adds a top-level `x-clouve-agent` block. The
platform reads it at upload and adds the `magneto-agent` container to the
deployment itself, so the manifest never declares that service.

```yaml
x-clouve-agent:
  enabled: true
  skills:
    url: https://github.com/Clouve/magneto-skills.git?plugins=moodle
    git:
      token: ''
      username: ''
  advanced:
    sidecarPullTimeout: 600
```

| Field | Meaning |
| --- | --- |
| `enabled` | `true` offers the AI Assistant on this listing. A manifest without the block has no AI Assistant. |
| `skills.url` | Optional. The skills marketplace repo, with a non-empty `?plugins=` filter and an optional `#branch`. Left out, the agent starts with its base context and no skills plugins. |
| `skills.git.token` / `skills.git.username` | Optional credentials for a private skills repo. |
| `advanced.sidecarPullTimeout` | Optional, in seconds (at most 1800). How long the agent waits at init to pull each sibling's persona and env over `clouve-ops` SSH. Raise it for siblings with a slow first install, as Moodle, Gibbon, Odoo, Nextcloud, LimeSurvey and SuiteCRM do here. |
| `advanced.passthroughEnv` | Optional map of extra env vars. thermo keeps it with the listing but doesn't pass it to the agent's container (nothing in `thermo/src/utils/manifests` reads it). `apps/ai-studio` sets `CLV_SIDECAR_NAMESPACES` here, and thermo gives the agent that value anyway. |

On a paid plan, the AI Assistant's monthly price is Clouve's platform fee for
the tier plus the publisher's own AI Assistant fee ($0 to $500 a month), which
the publisher sets on the publish wizard's pricing step and earns. Clouve sets
the monthly usage allowance that comes with it and sells extra usage at cost.
Customers see one price on the listing and at checkout, never the allowance in
dollars or the split, and they can buy more usage for the current month when it
runs out. A free trial, or an organization with free services, gets the AI
Assistant at no charge, with no AI usage and no Buy more: the customer uses it
with their own Claude subscription. A listing's text has to be true for both,
which `tests/listing-ai-copy.test.sh` checks. The AI Assistant is optional at
install, and the customer can turn it on or off later.

`quota` is retired: Clouve sets the allowance now, so an upload ignores a
leftover `quota` field instead of rejecting it.

The AI Assistant has one built-in client, so there is no `advanced.client`
field. An upload ignores a leftover `client: null` or `client: claude-code` and
rejects any other value. Manifests carry no API key and no model settings:
Clouve manages model access, with one key per paid deployment.

For local runs, an app's `docker-compose.yml` passes model access through from
the developer's shell (`MAGNETO_AGENT_LLM_BASE_URL` + `MAGNETO_AGENT_LLM_KEY`, or
`ANTHROPIC_API_KEY`). The full schema and the upload/download round trip are in
thermo's `docs/OPTIONAL_MAGNETO_AGENT.md`.

### Container Metadata (`x-clouve-metadata`)

```yaml
x-clouve-metadata:
  containerName: myapp           # Unique container name: 1 to 63 lower-case letters, digits and hyphens
  purpose: Frontend              # Frontend, Backend, Database, Cache, etc.
  protocol: TCP                  # TCP or UDP
  isPublic: true                 # Whether to expose via ingress
  memoryBase: 1                  # Base memory units (GB)
  cpuBase: 1                     # Base CPU units (cores)
```

### Application Metadata (`x-clouve-bundle-metadata`)

```yaml
x-clouve-bundle-metadata:
  appVersion: "1.0.0"            # Application version
  appTitle: "My Application"     # The app's own name, shown with its version (the listing has a name of its own)
  appDescription: |              # Detailed description
    My Application is a powerful platform that enables...
  appIcon: /thermo/assets/Company/acme/attachments/myapp-icon.png  # Optional: an icon your organization uploaded
  adminPath: /admin              # Optional: the admin page; the app's admin link is its URL plus this path
```

An app's icon is a PNG you upload in the publish wizard, so leave `appIcon`
out of a manifest you write. A manifest you download from the wizard holds the
path the upload wrote, `/thermo/assets/Company/<your organization's folder>/attachments/<file>`.
Clouve accepts no other path (release 4.5.3). A path that points anywhere else,
such as another organization's upload, is refused when the listing is saved or
published: "Container 1: upload the icon again. A listing can only use images
your organization uploaded."

### Host aliases (`x-clouve-host-aliases`)

Each public container gets one host. The first public container gets the deployment's own host, such as
`acme-12.clouve.app`. Every other public container gets `<container>-acme-12.clouve.app`, and the AI Assistant gets
`ai-acme-12.clouve.app`.

A public container can also answer on up to three more hosts, its host aliases. An alias named `studio` on that
deployment answers at `studio-acme-12.clouve.app`. The alias host sits beside the deployment's other hosts, under the
same certificate, and never below them: there is no `studio.acme-12.clouve.app`. The ingress sends it to the same
container and port, so the app gets the requests for all of its hosts on one port and tells them apart by the `Host`
header. Open edX needs this: one container runs its learner site and its Studio, each on a host of its own. An alias
adds no container, so it doesn't change the price.

The customer sees each alias as an app of its own on the deployment page, with its title, icon, URL, admin link and
status, and the sign-in of the container it runs in. Each alias also has its own custom-domain field, so a customer
can use `studio.learn.school.org` beside `learn.school.org`. When the customer saves a domain for an alias, Clouve
writes it into the owning container's environment in place of the alias's host, as it does for a container's own
domain.

```yaml
services:
  openedx:
    environment:
      OPENEDX_URL: http://localhost:8080
      OPENEDX_STUDIO_URL: studio
    x-clouve-environment-types:
      OPENEDX_URL: applicationUrl              # https://acme-12.clouve.app
      OPENEDX_STUDIO_URL: applicationAliasUrl  # https://studio-acme-12.clouve.app
    x-clouve-metadata:
      containerName: openedx
      purpose: Frontend
      isPublic: true
    x-clouve-bundle-metadata:
      appTitle: "Learning Site"
    x-clouve-host-aliases:
      - name: studio
        appTitle: Course Studio
        appDescription: Build and edit your courses.
        adminPath: /home
```

Each entry has a name and the text fields of `x-clouve-bundle-metadata`:

| Field | Meaning |
| --- | --- |
| `name` | Required. The first part of the alias's host: 2 to 15 lower-case letters and digits, starting with a letter, with no hyphen. |
| `appTitle` | The alias's name on the deployment page and in the marketplace, 2 to 100 characters, with no `{{` or `}}`. The publish wizard asks for it on every alias, and for the owning container's own `appTitle`, even when that container is the listing's only public one. A listing saved without it shows the alias's name with a capital first letter. |
| `appDescription` | Optional. 10 to 1000 characters, with no `{{` or `}}`. Left empty, it is the alias's title followed by "application", such as "Course Studio application". |
| `appVersion` | Optional, in the format of a container's `appVersion` (`"1.0.0"`, `"2.1"`, `"3.0.0-beta"`). Left empty, it is the owning container's version. |
| `adminPath` | Optional, with the rules of a container's `adminPath`: it starts with `/`, uses only letters, digits, `-`, `_`, `.`, `~`, `%` and `/`, has no `//`, and is at most 256 characters long. The alias's admin link is its URL plus this path. The owning container's own `adminPath` has to keep these rules too. |

The container that has the aliases can't have `{{` or `}}` in its own `appTitle`, `appDescription` or `appVersion`
either: Clouve writes these texts into templates that read those marks as their own.

The manifest has no icon field for an alias. Upload each alias's icon, a PNG, in the publish wizard next to its other
fields; the wizard asks for one, and for the owning container's icon. A manifest you download from the wizard leaves
the alias icons out as well, so after you upload it again, upload each alias's icon again.

Two environment types give a container the addresses of its own aliases: `applicationAliasUrl` and
`applicationAliasHost`. The variable's value is the alias's name, and it has to be an alias of the same container.
They work like `applicationUrl` and `applicationHost`: in the example, `OPENEDX_STUDIO_URL` becomes
`https://studio-acme-12.clouve.app`, and changes to the alias's custom domain when the customer sets one.

Clouve checks these rules, and the limits in the table, when you upload the manifest, whenever the listing is saved
and again when it is published:

- A container has at most 3 aliases.
- Only a public container whose `purpose` is `Frontend` or `Backend` takes aliases. The AI Assistant takes none.
- No alias is named `default`, `ai`, `icon`, `gcp`, `aws`, `azure`, `clv`, `magneto-agent` or `oauth2-proxy`. Clouve
  already uses these names: for the deployment's own host, the listing's icon, the AI Assistant, the deployment's
  single sign-on proxy (`oauth2-proxy`) and its clusters' hosts.
- No alias has the name of a container in the listing (in any case, public or not), and no two aliases share a name,
  even on different containers. The same goes the other way round: a container can't be named like an alias.

A later version may add, remove, rename or move aliases (since release 4.5.6). A running deployment takes the change
only when it is upgraded: until then it keeps the aliases it runs with. A renamed alias is a new host to a deployment
that upgrades: its old address stops answering, and a custom domain set on it has to be entered again under the new
name. See "New versions and running deployments".

One more limit applies when a deployment is installed or copied: each of its hosts has to fit in 63 characters, and
Clouve refuses the install or the copy when one would be longer. A long alias name leaves less room for the
organization's part of the host.

In this repo, `./check-manifests.sh` checks every manifest against all of this section's rules except the one only
Clouve can check: the 63 characters at install. It also needs a container
with aliases to state `isPublic` and `purpose` in its `x-clouve-metadata`, which an upload would otherwise guess.

### New versions and running deployments

When a listing publishes a new version, its running deployments keep the version they run until someone presses
Upgrade (agents, and clients of free services). Upgrade renders the deployment again from the newest version and keeps
its data and settings. The rules, as they reach a manifest:

- Keep each volume's name, and keep every container that has a volume. Upgrade refuses a version that would leave a
  disk with data unmounted, because a renamed volume is a new, empty disk and the old one would be left behind.
- Keep the main app (the first public container). Upgrade refuses a version that serves another container at a
  deployment's main address.
- Keep the AI Assistant (`x-clouve-agent`) once a version has it. Upgrade refuses a version without it for a
  deployment that uses it.
- Secrets: a key the deployment already has keeps its value. A new `secret` or `applicationPassword` variable gets a
  new random value, so an app must take a value it hasn't seen before on its first start after an upgrade.
- Sizes: each running container keeps its CPU, memory and disk sizes, whatever `memoryBase`, `cpuBase` or a volume's
  `size` say in the new version. A new container or a new volume gets the new version's size for the deployment's
  plan.
- `static` values, images, ports and health checks are the new version's. `userConfigurable` values keep what the
  customer set at install.
- The image upgrades its own data at its first start on the new version, as LimeSurvey, SuiteCRM, Moodle and Nextcloud
  do (each app's README). Test that with `tests/new-disk-start.test.sh <app> --upgrade-from <previous build>`.

### Values Clouve refuses

Clouve writes much of a listing into the templates it deploys from, and those templates read `{{` and `}}` as
expressions of their own. So Clouve checks every listing against the rules below (release 4.5.3) when you upload a
manifest, whenever the listing is saved, when a reviewer downloads its manifests and when it is published. A listing
that breaks one can't be saved or published until you fix it, and deployments that already run don't change. A refusal
names the container and the field by position, counted from 1 as the publish wizard lists them, and the rule, never the
text it found. Refusals about a container's settings start with "Check the container settings: ".

- No `{{` or `}}` in these fields: a variable's name or value, whatever its type; `image`; the `path` of
  `x-clouve-healthcheck`; a volume's name and mount path; a Helm chart's name, version and repository; a global
  secret's name; and the AI Assistant's `skills.url` and `skills.git.username`. A backslash in front doesn't help, and
  no placeholder is allowed: the only expressions in a deployment's templates are the ones Clouve writes after this
  check, such as `tkt-{{ticket.id}}-<name>` for a container reference. Single braces are fine, so the template
  variables below, such as `{user.userEmail}`, keep working.
- A variable's name uses only letters, digits, `.`, `-` and `_`, doesn't start with a digit, isn't `.` and doesn't
  start with `..`: Kubernetes' rule for environment variable names. A global secret's name keeps the same rule. In a
  manifest with `x-clouve-environment-types`, that name is the value of a `secret` or `applicationPassword` variable,
  such as `myapp-mysql-password`.
- No line breaks or other control characters in `image`, the health check's `path`, a volume's name and mount path, a
  Helm chart's name, version and repository, or the AI Assistant's `skills.url` and `skills.git.username`. Clouve
  writes each of them into the deployment's manifests on a line of its own. A variable's value may hold line feeds and
  tabs, but no carriage return or other control character.
- A `userConfigurable` or `applicationUsername` variable's value can't contain a double quote or a backslash, and a
  mount path can't contain a quote of either kind or a backslash: Clouve writes these inside quoted strings.
- A container's Kubernetes labels and annotations, host prefix, service type, headless setting and extra ports are
  Clouve's own, so a listing can't set them. An upload doesn't read a manifest's compose `labels`.
- Every container's `adminPath`, with host aliases or without, keeps the rule in the host alias table above: it starts
  with `/`, uses only letters, digits, `-`, `_`, `.`, `~`, `%` and `/`, has no `//`, and is at most 256 characters
  long.
- A container's name (`x-clouve-metadata.containerName`) is a DNS-1123 label, as Kubernetes needs: 1 to 63 lower-case
  letters, digits and hyphens, starting and ending with a letter or a digit.
- Icons come only from your organization's uploads: a container's `appIcon`, each host alias's icon and the listing's
  logo (see [Application Metadata](#application-metadata-x-clouve-bundle-metadata)).

Of these rules, `./check-manifests.sh` checks every container's admin path and the container name rule.

### Environment Variable Types (`x-clouve-environment-types`)

Define how each environment variable should be handled:

```yaml
environment:
  DB_HOST: myapp-mysql
  DB_PASSWORD: myapp-mysql-password
  APP_URL: http://localhost
  ADMIN_EMAIL: '{user.userEmail}'
  ADMIN_PASSWORD: app-password

x-clouve-environment-types:
  DB_HOST: containerReference      # Reference to another container
  DB_PASSWORD: secret              # Auto-generated secret
  APP_URL: applicationUrl          # Replaced with actual deployment URL
  ADMIN_EMAIL: applicationUsername # User-provided value
  ADMIN_PASSWORD: applicationPassword  # User-configurable password
```

**Environment Type Reference:**

| Type | Description |
|------|-------------|
| `static` | Fixed value, not modified during deployment |
| `secret` | Auto-generated secure password/token |
| `containerReference` | Reference to another container name |
| `applicationUrl` | Replaced with the container's own URL, such as `https://acme-12.clouve.app` |
| `applicationHost` | Replaced with the container's own host, such as `acme-12.clouve.app` |
| `applicationAliasUrl` | Replaced with the URL of one of the container's host aliases; the value is the alias's name (see "Host aliases") |
| `applicationAliasHost` | Replaced with the host of one of the container's host aliases; the value is the alias's name |
| `applicationUsername` | Primary user identifier |
| `applicationPassword` | Primary user password |
| `userConfigurable` | User can modify during deployment |

### Template Variables

Use template variables for user context:

```yaml
environment:
  ADMIN_EMAIL: '{user.userEmail}'
  ADMIN_USER: '{user.firstName}_{user.lastName}'
  ORG_NAME: '{org.name}'
```

**Available Template Variables:**

| Variable | Description |
|----------|-------------|
| `{user.userEmail}` | User's email address |
| `{user.firstName}` | User's first name |
| `{user.lastName}` | User's last name |
| `{org.name}` | Organization name |
| `{browser.timeZone}` | The time zone of the browser that opens the launch form, such as `Europe/London`. Only for a `userConfigurable` variable. The app must accept old names and anything a person types |

### Database password rotation (`x-clouve-database-password`)

A listing can let its customers give the app's database user a new password from the deployment's page in Clouve
(release 4.5.6). The database's own service opts in:

```yaml
services:
  shop-db:
    environment:
      MYSQL_USER: shop
      MYSQL_PASSWORD: shop-db-password
    x-clouve-environment-types:
      MYSQL_USER: static
      MYSQL_PASSWORD: secret
    x-clouve-metadata:
      containerName: shop-db
      purpose: Database
    x-clouve-database-password:
      engine: mariadb          # mysql, mariadb or postgres
```

Clouve takes the rest from what the service already says. The password is the value of its password variable
(`MYSQL_PASSWORD` or `MARIADB_PASSWORD`, or `POSTGRES_PASSWORD`), the user is the value of its user variable
(`MYSQL_USER` or `MARIADB_USER`, or `POSTGRES_USER`, which a PostgreSQL service may leave out for `postgres`), and the
containers that read the password are the ones whose `secret` variables name the same value.

When an admin of the organization (or Clouve support) presses **Rotate database password** on the deployment's
Settings tab, Clouve:

1. makes a new password of 32 letters and digits, which nobody sees;
2. signs in to the database as the user, with the current password, and changes that user's own password (MariaDB
   and PostgreSQL get only its hash);
3. checks that the new password signs in and the old one is refused, then puts the new one in the deployment's
   settings;
4. restarts every container that reads it, then the AI Assistant. The database itself keeps running.

The app is unavailable for a minute or two while it restarts. A rotation that stops part way finishes the next time
someone presses Rotate.

What a listing has to keep, for this to work:

- **Every container that reads the password reads it from its environment, at start or at each request.** An image
  that copies it into a file at install, and never again, keeps the old password after a rotation. The house images
  write their config files from the environment at every start (Gibbon, Moodle, Odoo, Nextcloud, LimeSurvey and
  SuiteCRM), or read the environment on every request (WordPress, ownCloud). The Education Kit's Moodle also keeps
  Gibbon's password in two of its own settings, which `gibbon-integration-password.sh` brings in step at every start.
- **The database user has one account, which the app signs in to over the network** (`'user'@'%'` in MySQL and
  MariaDB, as the official images make it). Clouve changes the account the user signs in to over the network. If the
  old password still signs in over the network afterwards (a MySQL retained second password, say), the rotation
  fails with a message for staff. An account the user has only on the database's own host (`'user'@'localhost'`)
  can't be seen from the network, so Clouve neither changes it nor notices it; the app never uses it.
- **The database image has its client** (`mysql` or `mariadb`, or `psql`) and `/bin/sh`: Clouve runs the change in a
  short-lived pod made from the database's own image.

The rules, which `./check-manifests.sh`, Clouve's upload and save, and Clouve's manifest renderer all check:

- only on a service whose `x-clouve-metadata.purpose` is `Database`, and never on the AI Assistant;
- a mapping with one key, `engine`: `mysql`, `mariadb` or `postgres`;
- exactly one of the engine's password variables, typed `secret`;
- the engine's user variable, typed `static` and not `root` (a PostgreSQL service may leave it out);
- no other password variable of the service has the same secret (the root password's, say).

A deployment gets the action only when it runs a listing version that declares the field: a new install, or an
existing one after it is upgraded to that version. A listing without the field shows no action, and nothing changes
for it.

---

## Health Checks and Readiness

`healthcheck` is Docker Compose's own check, for local runs. The platform reads `x-clouve-healthcheck` and makes three probes
from it. The startup probe checks every 3 seconds until the first pass, for at least `initialDelay` plus `interval` times
`failureThreshold` seconds. After that the readiness probe checks at the interval, and so does the liveness probe once
`initialDelay` has passed too. A listing's version keeps the probes it was published with.

### Marketplace Health Check Extension (`x-clouve-healthcheck`)

```yaml
x-clouve-healthcheck:
  enabled: true              # Enable/disable health checking
  type: HTTP                 # HTTP, TCP, or Command
  path: /                    # HTTP endpoint path
  port: 80                   # Port to check
  initialDelay: 30           # Seconds added to the time it may take to start
  interval: 15               # Seconds between checks after the first pass
  timeout: 10                # Seconds to wait for response
  failureThreshold: 5        # Failures before marking unhealthy
  successThreshold: 1        # Successes before marking healthy
```

### Health Check Types

- `HTTP`: `path` and `port`.
- `TCP`: `port` alone.
- `Command`: `path` holds the command, such as `mysqladmin ping -h localhost`.

Set `enabled: false` for a supporting container, such as a database, that needs no check from outside.

### A stand-in for a long install or upgrade

The platform restarts a container that refuses its probe from the start: WordPress after about 4 minutes, LimeSurvey,
SuiteCRM and ownCloud after about 5, AI Studio after about 6, and Moodle, Gibbon, Nextcloud and Odoo after about 10. One
that takes the connection and never answers waits longer (`thermo/docs/CONTAINER_SPECIFICATIONS.md` has the rule). In a
version published before 5.0.6, LimeSurvey and SuiteCRM have about 105 seconds. A first install on a network disk, or an
upgrade of an existing site, can take longer. So all the app images but AI Studio's answer the probe through a stand-in
until the app is ready:

- WordPress, Nextcloud, Moodle, Gibbon, ownCloud and Odoo have `image/standin/` (a static busybox that serves one page).
  LimeSurvey and SuiteCRM have PHP's built-in server with one router file (`image/installer/standin-router.php`). Neither
  serves any code of the app. It is not a second Apache: stopping one signals every process in the container, the sshd
  included.
- `GET /` and `HEAD /` get 200 and a short page. Everything else gets 503 with `Retry-After`, so a program that calls the app,
  such as an API client, never takes the page for the app's answer. (The probe's own path gets 200 too.)
- Every answer has the header `X-Clouve-Standin` with the app's name. A tool that waits for the app itself looks for it, as
  `./test.sh` and `tests/new-disk-start.test.sh` do.
- Right before the app's server starts, the entrypoint stops the stand-in and waits until the port is free.

A stand-in keeps the probe passing whatever happens behind it. So an image that has one says in its log when a start can't
finish: one line that starts with `[clouve-upgrade] FAILED`, or with `[clouve-start] STOPPED` when the install gate stops the
start. Those lines are what an alert looks for. Each app's README says when its image waits and when it ends the container,
and `docs/testing/install-gate.md` has the rules the images share.

---

## Initialization and Entrypoint Scripts

What a house entrypoint does, in order. `apps/wordpress/image/installer/entrypoint.sh` is a short example.

1. Runs under tini, and calls `signal_start` before anything that can fork, so that only Clouve's own lines reach stdout
   (`docs/testing/signal-writer.md`).
2. Copies the container's passwords into shell variables it doesn't export, and unsets them. The clouve-ops sshd gets its
   password on stdin, here or right before the server starts.
3. Makes each volume's top folder usable for the app's user, as root ([Volumes on a cluster](#volumes-on-a-cluster)).
4. Waits for the database with a limit on each try and on the whole wait, so a start never hangs on a database that takes
   the connection and says nothing.
5. Decides whether to install, from a record only root can write (`installer/install-gate.sh`), never from a marker file the
   site's code could make or remove (`docs/testing/install-gate.md`).
6. On an installed site, brings the settings in step with the environment at every start: the address, the database host and
   the database password. It logs its own line when the address has changed.
7. Runs the site's own code only as the app's user, and touches files on the volume as root only from inside a checked
   folder, never through a link.
8. Execs the original entrypoint or the server.

### File Bundling for Kubernetes Volumes

A new disk mounted over a path hides what the image keeps there. So the image keeps the app's files somewhere else, such as
`/usr/src/<app>` or `/clouve/<app>/package`, and the entrypoint copies them in when they're missing (rule 2 below).

---

## Volume Management

### Volume Configuration

```yaml
volumes:
  - app_data:/var/www/html          # Application files
  - upload_data:/var/www/html/upload # User uploads
  - db_data:/var/lib/mysql          # Database files

x-clouve-volumes:
  - name: app-data
    size: 10                        # Size in GB
    description: "Volume for application files"
  - name: upload-data
    size: 20
    description: "Volume for user uploads"
  - name: db-data
    size: 10
    description: "Volume for database files"
```

One volume per purpose (application files, uploads, database), each with a name and a description that say what it holds.

### Volumes on a cluster

On a cluster, every volume of a new install is a new disk. Tropo writes a plain PersistentVolumeClaim for each volume,
with the cluster's default storage class (on GKE a pd-balanced persistent disk, formatted ext4), no init container and
no `securityContext`. So when a container starts for the first time, each of its volumes is an empty filesystem:

- the top folder belongs to root, with mode 755;
- `lost+found` (root's, mode 700) is in it;
- none of the files the image keeps at that path are there.

Docker works differently. The first time a container mounts a new named volume, Docker copies the image's folder at
that path into it, owner and mode included. An image that has only ever run under Docker can therefore depend on that
copy without anyone noticing. Nextcloud's first install on GKE did, and crash-looped on 2026-10-26: www-data could not
write to its volume's root-owned top folder.

`./start.sh` and `./test.sh` make every new volume in the cluster's shape before Compose creates the containers
(`lib/new-disk-volumes.sh`), so a local start shows what a cluster does. Volumes that already exist stay as they are.
`--docker-volumes` gives Docker's copy back, for comparing the two while debugging; a cluster never does that. A plain
`docker-compose up` still gets Docker's copy.

An image follows these rules:

1. The entrypoint starts as root, and before anything runs as the app's user it makes each volume's top folder usable
   for that user. It acts when the folder is root's, which a working install never leaves it, and it doesn't change
   ownership through a whole volume at every start. Nextcloud's `nc_claim_new_volume`
   (`apps/nextcloud/image/installer/lib.sh`) is an example.
2. Files the app needs at a volume path aren't shipped at that path. They live elsewhere in the image (for example
   `/usr/src/<app>`) and the entrypoint copies them in when they're missing, as WordPress and Nextcloud do. Or the
   entrypoint seeds the volume from a snapshot in the image and writes a sentinel file, as the Magneto Agent and AI
   Studio do.
3. `lost+found` counts as empty. A first-start check ignores it, and an engine that refuses a data folder that isn't
   empty keeps its data in a subfolder (PostgreSQL's `PGDATA=/var/lib/postgresql/data`).
4. When the upstream image runs as a user other than root, the image starts as root and switches to that user once the
   ownership is right. It never relies on the owner the image gives the folder.
5. A nested volume, like LimeSurvey's `/var/www/html/upload` inside `/var/www/html`, is a disk of its own and follows
   the same rules.
6. A fix for an app that already has installs changes only what a working install never has, and proves it with
   `tests/new-disk-start.test.sh <app> --upgrade-from <previous build>` (see "Testing on new cluster disks").
7. `tests/new-disk-start.test.sh <app>` passes before every push to UAT or prod. `build-uat.sh` and `build-prod.sh`
   check for that pass and refuse to push an app whose current source doesn't have one.
8. A push to dev, UAT or prod names a new dated tag, `--tag <YYYY.MM.DD>`, and never one that is there already: every running
   deployment on that tag would pull the new image at its next restart. A rebuilt image reaches tenants only through a
   listing's new version. `build.sh` enforces both rules; its header and CLAUDE.md, "Pushing images", have the details.

---

## Build Configuration

`build.sh` reads the image names from `image/build.config`: `APP_IMAGE` for `image/Dockerfile`, and for each subfolder of `image/`
with a Dockerfile of its own a pair named after the folder.

```bash
APP_IMAGE="myapp"
MARIADB_IMAGE="myapp-mariadb"     # image/mariadb/Dockerfile. Both or neither: a folder with neither is skipped, with a warning
MARIADB_NAME="MariaDB"
# MARIADB_CONTEXT="image"         # optional: another build context, relative to the app's folder
```

Every build is for `linux/amd64` and `linux/arm64`, with Docker Buildx.

---

## Testing Your Application

### Testing on new cluster disks

Every app and bundle has to start the way a cluster starts a new install. The new-disk test does that locally, and
`build-uat.sh` and `build-prod.sh` push an app only when it passed on its current source, on the machine that pushes:

```bash
bash tests/new-disk-start.test.sh wordpress
bash tests/new-disk-start.test.sh education-kit      # a bundle runs the images of its apps as they are
bash tests/new-disk-start.test.sh wordpress --upgrade-from 2026.10.22    # after a fix to an app that already has installs
```

`docs/testing/new-cluster-disks.md` says how a container is judged and what counts as a pass.

### Validation Checklist

Before you submit an application to the marketplace:

- [ ] `./check-manifests.sh` passes, and every variable has the right type (secrets, addresses, references)
- [ ] `bash tests/new-disk-start.test.sh <app>` passes: it starts on empty disks and its own health check passes in time
- [ ] The app answers at its configured address, and can read and write its data
- [ ] Data survives `./stop.sh <app>` and `./start.sh <app>`
- [ ] `./test.sh apps/<app>` passes: the app follows a changed address (add its log line to `url_change_line` in `test.sh`)
- [ ] The logs show no errors (`./logs.sh <app>`)
- [ ] The texts about the AI Assistant pass `bash tests/listing-ai-copy.test.sh`
- [ ] A new image with an sshd, a database or an install gate is in the lists of the shared tests (`docs/testing/`)
