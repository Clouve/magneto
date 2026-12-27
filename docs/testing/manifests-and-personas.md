# Testing manifests, listing copy and AI Assistant personas

Run from the repo root. None of these needs Docker but `suitecrm-standin-page`. Each test's header lists its cases.

## Manifests

```bash
./check-manifests.sh                      # every clv-docker-compose.yml; its header lists the rules. python3 with PyYAML
bash tests/check-manifests.test.sh        # the checks themselves, on manifests written for each case
bash tests/moodle-memory.test.sh          # Moodle and its database keep prod's memory. PyYAML
bash tests/nextcloud-manifest.test.sh     # Nextcloud's two compose files against the platform's rules. PyYAML
bash tests/readme-text.test.sh            # two staff texts that must stay right (Customer Kit mappings, Nextcloud's sshd)
```

`check-manifests.sh` holds every apps/ and bundles/ manifest to the publish wizard's limits, the container name rule, the
host alias rules and the database password rotation rules (README.md, "Host aliases" and "Database password rotation").

Moodle and its database have `memoryBase: 2` in `apps/moodle` and the Education Kit (2 GiB at X-Small, 4, 8 and 16
above), the value prod's listings were published with.

## Listing copy

```bash
bash tests/listing-ai-copy.test.sh                                    # the AI Assistant's copy in every manifest. PyYAML
bash tests/listing-ai-copy.test.sh --text "$(cat description.txt)"    # one text, such as a listing's description from the wizard
bash tests/listing-ai-copy-rules.test.sh                              # the rules themselves
bash tests/gibbon-listing-text.test.sh                                # Gibbon's and the Education Kit's text. PyYAML
```

- Each agent-enabled container's title is the app's own name.
- A sentence that offers more usage, names an allowance, says what the price includes or says no API key is needed says it
  of a paid plan. A description that mentions any of these also says that a free trial or free services use the
  customer's own Claude subscription.
- No description uses Clouve's internal words: Magneto Agent, AI agent, DevOps agent, AI operator, tenant, MUC.
- `--text` checks a text no manifest holds, such as the SEO page's About text. Save it in a file first, so that quotes and
  `$` in it reach the test unchanged. The test prints which rules pass, never the text.
- Gibbon's text says what the AI Assistant does when someone is added: it checks the details and points to Gibbon's own
  form (it doesn't add people itself), and in the kit it then runs Moodle's sync when the admin says so.

## Personas

A persona is `apps/<app>/image/context/<app>/CONTEXT.md.tpl`. It becomes part of the AI Assistant's context, so its
commands run as written.

```bash
bash tests/persona-hosts.test.sh           # every persona rendered with envsubst, as the Magneto Agent does. Needs envsubst
bash tests/persona-ssh-commands.test.sh    # the commands in the personas. Needs ssh and python3
bash tests/persona-stop-note.test.sh       # what a persona says of a site stopped at the install gate. Needs envsubst
bash tests/odoo-persona-commands.test.sh   # Odoo's commands
bash tests/suitecrm-standin-page.test.sh   # SuiteCRM's stopped page names the AI Assistant only where there is one. Needs Docker
```

Rules a persona keeps:

- It gives the SSH command for `${<APP>_HOST}` and leaves no `{user.*}` or `{org.*}` placeholder. AI Studio's says that the
  user's work is on the workspace.
- It never writes a password (clouve-ops, database or Odoo master) into the text. It names the variable and fetches it with
  `${NAME:-$(clv-secret NAME)}`, which works on an agent with `clv-secret` and on one without, never with a bare
  `${THE_VARIABLE}` or `printenv`.
- Every ssh command passes `StrictHostKeyChecking=accept-new` and `UserKnownHostsFile=/dev/null`, and `SSHPASS` is set on each
  command.
- No tail of Apache's error log, and no password rotation through the environment: Gibbon's and Moodle's name the "Rotate
  database password" action where it is shown, and Clouve support otherwise. WordPress's runs `wp` through the skill's
  `wp.sh`.
- For an app with an install gate, the numbered operating rules name the needs-attention note and the `sudo cat` that reads
  it, say that the site is stopped, not starting, and to tell the owner the note's reason, say never to remove the note or
  the installed record or to empty a volume, and name the stand-in's `X-Clouve-Standin` header, both its titles and the
  skill's `verify-health.sh`. A new `install-gate.sh` needs a row in `tests/persona-stop-note.test.sh` here and in
  `tests/standin-table.test.sh` in magneto-skills.
- Odoo's: the config on every `odoo` command, `backup.sh` piped into the Odoo container, restarts by SIGHUP to PID 1, and
  nothing that prints `odoo.conf`'s passwords.
