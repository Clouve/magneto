# Customer Kit: LimeSurvey and SuiteCRM

The Customer Kit runs LimeSurvey and SuiteCRM on one deployment, each with its own MariaDB database, and links them:
a completed survey response becomes a lead or a case in SuiteCRM. Clouve's SuiteCRM plugin for LimeSurvey does that.
The kit also offers the AI Assistant, with a skill for each app.

This folder is the bundle. It has no images of its own. It runs the images of `apps/limesurvey` and `apps/suitecrm`,
and each app's README says how its image installs, upgrades and is run by hand.

## What is in it

| Container | What it is | Version | Memory and CPU on the smallest plan | Volumes |
| --- | --- | --- | --- | --- |
| `limesurvey` | LimeSurvey with Clouve's SuiteCRM plugin, public, port 8080 | 7.10.0 | 1 GB, 1 CPU | `/var/www/html` and `/var/www/html/upload`, 10 GB each |
| `limesurvey-mariadb` | LimeSurvey's database | MariaDB 11.8 | 1 GB, 0.5 CPU | `/var/lib/mysql`, 10 GB |
| `suitecrm` | SuiteCRM, public, port 80 | 8.10.2 | 1 GB, 1 CPU | `/var/www/html`, 10 GB |
| `suitecrm-mariadb` | SuiteCRM's database | MariaDB 12.3 | 1 GB, 0.5 CPU | `/var/lib/mysql`, 10 GB |

Customers pay for capacity, so it doesn't change with an app's version. `tests/crm-kit.test.sh` compares the
manifest with the one from before LimeSurvey 7 and fails when a capacity, volume, variable, health check or name
differs.

LimeSurvey is the kit's default app, so it answers on the deployment's own address. SuiteCRM answers on
`suitecrm-<deployment>`.

## How the link works

1. With `ENABLE_SUITECRM_INTEGRATION=true`, LimeSurvey's first start registers the plugin `SuiteCRMIntegration` and
   switches it on. Every start writes the plugin's connection settings again from the environment: SuiteCRM's address,
   and the link's OAuth2 client, its fixed id and its secret, which is stored encrypted and never shown. From 5.0.3
   LimeSurvey holds no SuiteCRM admin name or password and none of SuiteCRM's database settings, and a start removes
   the ones an earlier image stored.
2. The link is switched on for each survey on its own, on the plugin's tab of the survey's settings. The demo
   survey has it on.
3. Each question says which CRM fields it fills, such as `Leads: first_name` or `Cases: description`. The mapping is
   kept on the question. An admin sets it in LimeSurvey's classic question editor, in the question's
   "SuiteCRM Integration" section. LimeSurvey 7 opens its new editor by default, which doesn't show that section. The
   plugin's settings page says how to switch editors. The AI Assistant can set a mapping too. A sync reads the
   mapping on the question. The plugin's table `lime_survey_crm_mappings`, which its `actionGetMappings`
   address reads, is a copy: a new kit's demo import fills it with the demo survey's mappings, the AI
   Assistant's `crm-link.sh map` writes it, and the plugin updates it when a question is saved in the question
   editor, once LimeSurvey has stored the save. When another request keeps the table busy for 10 seconds, the
   save is still stored, the copy isn't updated, and the plugin's log says so. The next question save, or Check
   Status, then rebuilds the whole table from the questions.
4. When someone completes an active survey, the plugin builds one record for each CRM module that has an answered,
   mapped question. It signs in to SuiteCRM's API with the link's client, creates the record, and signs out when the
   request ends, so SuiteCRM keeps no token of it.
5. SuiteCRM's start sets up its side of the link, at every start: the user "LimeSurvey link" (`limesurvey-link`), its
   role, the OAuth2 client "LimeSurvey Integration (Clouve)" with the same secret, and the logic hooks that hold the
   link to its creates (`apps/suitecrm/README.md`, "The Customer Kit's link"). The link may create leads and cases and
   nothing else: it can't read, change or delete any record, the ones it made included. A record it makes shows
   "Created by: LimeSurvey link". A lead has no assignee, and a case goes where AOP's case distribution sends it.
   LimeSurvey starts whether or not SuiteCRM is up.
6. Every attempt goes into the plugin's log table, `lime_survey_crm_sync_log`, as sent or failed. A failed attempt
   is not sent again later. The response itself stays in LimeSurvey either way.

The demo survey is imported inactive. Activate it before you try it. A sales inquiry makes a lead. A support request
makes a case, and a lead with the person's contact details.

## What the link needs from each side

LimeSurvey's side:

| What | Where it comes from |
| --- | --- |
| The plugin is switched on and not marked as faulty | The first start. An upgrade switches it back on when it was on, and every start clears a faulty mark |
| The plugin's own "Enable SuiteCRM Integration" setting is on | The first start |
| The survey's link is on, and the survey is active | The admin, or the AI Assistant after a yes |
| The survey's questions are mapped to CRM fields | The admin in the classic question editor, or the AI Assistant |
| A lead has a last name, and a case has a subject | The survey's questions |
| SuiteCRM's address and the link's secret | The manifest: `SUITECRM_URL` and `SUITECRM_LINK_CLIENT_SECRET` on the `limesurvey` container. The secret is the platform's `crm-link-client-secret` |

SuiteCRM's side:

| What | Where it comes from |
| --- | --- |
| SuiteCRM answers `/Api/access_token` and `/Api/V8/` inside the deployment, at `http://suitecrm` | The `suitecrm` container, once it has installed or upgraded |
| The link's user, role, OAuth2 client and hooks, and the user turned on | SuiteCRM's start, at every start, from `CLV_CRM_LINK_SECRET` on the `suitecrm` container (the same `crm-link-client-secret`). The start logs `[suitecrm] the Customer Kit's link is set up` |
| SuiteCRM's key pair for API tokens, `public/legacy/Api/V8/OAuth2/private.key` and `public.key` | The install. An upgrade keeps it |

## What breaks it

| What happened | What you see | The way back |
| --- | --- | --- |
| SuiteCRM's start couldn't set the link up. It logs `[suitecrm] WARNING: the Customer Kit's link was not set up: <why>`, turns the link's user off and ends its tokens | New responses are logged as failed, and "Check Status" on the plugin's settings page says that the link's user is off | Put right what the WARNING line names, then restart SuiteCRM. The next start sets the link up and turns the user on |
| Someone turned the user "LimeSurvey link" off in SuiteCRM, or changed or deleted it, its role, the client "LimeSurvey Integration (Clouve)" or the link's hooks, or changed the client ID or secret on the plugin's settings page | New responses are logged as failed. "Check Status" says that the link's user is off (HTTP 500), that SuiteCRM doesn't have the link's client (HTTP 500), or that it refused the link's client ID or secret (HTTP 401) | Restart SuiteCRM, then LimeSurvey. Their starts put all of them back |
| A SuiteCRM restore brought back a database from before 5.0.3 | The same, until SuiteCRM's next start | Restart SuiteCRM |
| SuiteCRM's key pair for API tokens is missing, or its two files no longer match | New responses are logged as failed | Put both files back from a backup of the deployment. A restart doesn't repair this |
| Someone changed the main admin's password in SuiteCRM, or deactivated the account | Nothing for the link: it doesn't use the main admin's account (from 5.0.3) | |
| The plugin, its "Enable SuiteCRM Integration" setting or the survey's link was switched off, or the survey isn't active | Nothing is sent, and nothing is logged | Switch it on again |
| SuiteCRM is down, or is still installing or upgrading | The response is saved in LimeSurvey and logged as failed. It is not sent again | Wait for SuiteCRM. While it installs or upgrades, a stand-in answers its health check and answers every API call with 503, so the plugin never takes that for a lead |
| A mapped question was deleted | The record no longer has that field | Map another question to the field |
| One of the two database passwords changed on the platform | Nothing, after the next start of the app that uses it: its start writes the password from the environment into its settings | Restart that app |

"Check Status" on the plugin's settings page runs these checks, each only when the ones before it passed: the plugin
is on, SuiteCRM's address answers, the link's client signs in, SuiteCRM gives the field lists of Leads and Cases, and
no mapped question is encrypted (an encrypted question's answers can't be sent, so it can't be mapped). The sign-in
asks SuiteCRM for a token the way a sync does and waits at most 10 seconds. When it fails, the row names SuiteCRM's
HTTP code: 401 when SuiteCRM doesn't take the link's client id or secret, and 500 with "Not Authorized" when the
link's user is off. The status shows no secret and no token. Like a sync, a field list and `crm-link.sh map`, the
check signs out of SuiteCRM when its request ends, so SuiteCRM keeps no token row of it; SuiteCRM's start removes a
link token that never signed out. The check sends no survey data and makes no lead or case, so a fault that only a
real record meets still shows only in the sync log. A response that becomes a lead is still the test of the whole
link.

## The AI Assistant

The manifest's `x-clouve-agent` block offers the AI Assistant with two skills from
[magneto-skills](https://github.com/Clouve/magneto-skills), `limesurvey` and `suitecrm`. The assistant's container
signs in to all four containers over the `clouve-ops` SSH channel, and each app's image carries its persona.

- The `limesurvey` skill has the survey side of the link: `crm-link.sh` shows the plugin's state, switches the link
  on or off for a survey, and maps questions to CRM fields.
- The `suitecrm` skill has SuiteCRM's side: it reads the link's user, role, client and hooks and never changes them
  (a restart of SuiteCRM puts them right), and it has the key pair and the leads and cases once they are in. It never
  changes the main admin's password to anything but the deployment's.

A deployment made without the AI Assistant has no `CLOUVE_OPS_PASSWORD`, and then no container starts an sshd.

Each container's `appDescription` and the listing's own text in `description.txt` say what the assistant does. Both
have to be true for a paid plan and for a free trial or free services. Each text is at most 1,000 characters, and
the kit's text for an app never promises more than that app's own listing does: LimeSurvey sends invitations and
reminders through the customer's own mail server, and the kit says so too. `tests/crm-kit.test.sh` checks that
sentence and the lengths in `description.txt`, and the first command below checks each `appDescription`:

```bash
bash tests/listing-ai-copy.test.sh
bash tests/listing-ai-copy.test.sh --text "$(cat bundles/crm-kit/description.txt)"
```

## Run it locally

The bundle runs the two apps' images as they are on your machine, so build those first.

```bash
./build.sh limesurvey
./build.sh suitecrm
./start.sh crm-kit            # every volume starts as a new disk, as on a cluster
./status.sh crm-kit
./logs.sh crm-kit limesurvey
./stop.sh crm-kit             # keeps the data
./stop.sh crm-kit --cleanup   # removes the volumes too
```

| App | Address | Sign-in |
| --- | --- | --- |
| LimeSurvey | http://localhost:8080 (admin pages under `/admin`) | `admin` / `Admin@123` |
| SuiteCRM | http://localhost:8081 | `admin` / `Admin@123` |
| AI Assistant | http://localhost:8082 | `admin` / `Admin@123` |

These passwords are for local runs only. For the AI Assistant to answer, export `MAGNETO_AGENT_LLM_BASE_URL` and
`MAGNETO_AGENT_LLM_KEY`, or `ANTHROPIC_API_KEY`, before `./start.sh`.

To see the link work:

1. Sign in to LimeSurvey, open the demo survey and activate it.
2. Open the survey's public address and send in a sales inquiry.
3. Sign in to SuiteCRM and open Leads. The lead is there, and the survey's plugin tab in LimeSurvey counts one sync.

## Upgrading a kit that already runs

A kit installed with LimeSurvey 6.16.1 and SuiteCRM 8.9.1 upgrades in place the first time it starts on these
images. Both apps do their own upgrade, each behind a stand-in that keeps its health check passing, and each keeps a
backup on its volume. `apps/limesurvey/README.md` and `apps/suitecrm/README.md` have the staff runbooks: how to read
an upgrade's state, the way back, and how to remove the kept backup.

On the local kind cluster on 2026-11-12 an old kit with two responses and a lead moved to these images with only
its pods replaced: both apps served their new versions within 42 seconds of their new pods' start, no container
restarted, and the data was all there. The earlier kit's link had never worked on the rig (its demo survey's
first `survey_enabled` row said off), and after the upgrade it did.

For the link, the upgrade does this:

- The plugin is switched on again when it was on. LimeSurvey's own update switches every added plugin off, and any
  other plugin an admin added stays off and is named in the log and in the backup folder.
- The earlier leads, responses and sync log stay as they were. The plugin's settings stay too, but for its link to
  SuiteCRM: the first start stores the link's client and removes SuiteCRM's admin name and password and database
  settings, which the earlier image stored. The plugin's debug mode is switched off once. SuiteCRM's start sets up
  the link's user, role, client and hooks. The earlier plugin's client "LimeSurvey Integration" stays in SuiteCRM,
  unused. On the way back, 5.0.2's images sign in with it again, as the admin, with the settings their manifest
  gives.
- The plugin's table of mappings gets its current shape. The earlier image made it without the column and the key
  that let one question fill several fields, so saving a mapping failed.
- A plugin that LimeSurvey had marked as faulty is loaded again. The earlier image could leave that mark at its
  first start.
- A survey that has several `survey_enabled` settings, as the earlier image's demo import left them, keeps one.
  The survey's link stays on when any of them said on, and the log names the survey and what was kept.
- SuiteCRM's scheduler is held until someone releases it, because scheduled jobs never ran on the earlier image.
  `apps/suitecrm/README.md` says how to look at what is queued and release it.

Two things stay as the earlier kit had them, because they are the customer's data:

- A demo survey that the earlier image imported keeps its mapping of the company question to `Cases: account_name`.
  With it, a sales inquiry that names a company also makes a case with no subject. Clear that one mapping in the
  question's "SuiteCRM Integration" section, or ask the AI Assistant to. A new install's demo survey doesn't have it.
- The plugin's table of mappings keeps the rows it had. The earlier image's demo import wrote none there, so the
  table has none for its demo survey. Syncs don't read the table, so the link works without them. A new install's
  demo import fills the table.

## Tests

```bash
# The bundle's files, then a new kit on new disks: the four probes, the plugin, the demo survey and its mappings in
# the plugin's table, a response that becomes a lead, a support request that becomes a case, the plugin's endpoints,
# the status check's rows with the link working and with its user off or its client changed, no token row left by a
# status check, a sync, a field list or a map, and the clouve-ops channel
bash tests/crm-kit.test.sh

# An old kit first (LimeSurvey 6.16.1 and SuiteCRM 8.9.1 on MariaDB 11.8 and 12.1, with a lead made through the
# plugin), then the new images on copies of its volumes: both apps upgrade in one start, the link still works,
# nothing the customer had is lost, and a response sent in while SuiteCRM upgrades is logged as failed
bash tests/crm-kit.test.sh --upgrade-from

# The bundle as a cluster starts it, judged by each container's own probe. Build both apps first
bash tests/new-disk-start.test.sh crm-kit

./check-manifests.sh
```

The kit test takes `--image NAME=REF` and `--old-image NAME=REF` for images that are already built, and `--keep` to
leave its containers up for a look.

## Files

- `clv-docker-compose.yml` is the marketplace manifest: the four containers, their settings and the
  `x-clouve-agent` block.
- `docker-compose.yml` is for local runs. It adds the `magneto-agent` service, which a deployment gets from the
  manifest's block.
- `description.txt` holds the listing's short and long description, typed into the publish wizard.
- `logo.png`, `limesurvey.png` and `suitecrm.png` are the listing's logo and the two apps' icons.
