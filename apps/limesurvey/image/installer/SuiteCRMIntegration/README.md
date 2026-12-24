# SuiteCRM Integration plugin for LimeSurvey

Version 2.2.0. Works with LimeSurvey 6 and 7 and with SuiteCRM 8 (its V8 API, with OAuth2).

When someone completes a survey, the plugin creates a lead or a case in SuiteCRM from the answers. Each question
says which SuiteCRM fields it fills. The plugin keeps a sync log for each survey.

The plugin writes to two SuiteCRM modules, Leads and Cases, and only to fields that SuiteCRM lists for them. The
list is in the plugin's code, and no setting adds to it. See "What a mapping can name" below.

## How the plugin signs in to SuiteCRM

The plugin signs in to SuiteCRM's V8 API with an OAuth2 client of the grant type Client Credentials. SuiteCRM gives
that client's tokens to one SuiteCRM user, and the plugin can do in SuiteCRM what that user may do. The plugin holds
no SuiteCRM password and never connects to SuiteCRM's database. It signs out each token when the request that got it
ends, so no token is left behind.

The plugin's settings page has three settings for the link: SuiteCRM's address, the client's ID ("Link client ID")
and its secret ("Link client secret"). The secret is stored encrypted, with the keys in LimeSurvey's
`application/config/security.php`. The settings page never shows it: its field is empty when the page opens. Type a
new secret to change it. A field you leave empty keeps what is stored.

## In Clouve's Customer Kit

The LimeSurvey image carries the plugin. With `ENABLE_SUITECRM_INTEGRATION=true` the image registers the plugin,
switches it on the first time, and writes the link's settings at every start:

```yaml
limesurvey:
  environment:
    ENABLE_SUITECRM_INTEGRATION: "true"
    SUITECRM_URL: http://suitecrm:80
    SUITECRM_LINK_CLIENT_SECRET: <the same secret SuiteCRM's container gets>
```

SuiteCRM's start makes the link's client, "LimeSurvey Integration (Clouve)", with a fixed ID and that secret, and the
user its tokens get, "LimeSurvey link". That user is not an admin, nobody can sign in to SuiteCRM's pages as it, and
its role gives it Leads and Cases only. LimeSurvey's start stores the fixed ID and the secret. A
start never changes whether the plugin is switched on. If an admin switches it off, it stays off.

An image before 5.0.3 stored SuiteCRM's admin name and password and SuiteCRM's database settings in the plugin's
settings. The first start of this image removes them.

"Check Status" on the settings page tries the sign-in that a sync makes, so a changed secret or a deactivated user
shows there. A restart of SuiteCRM and then of LimeSurvey, which Clouve support can do, sets the client, its secret and
its user right again.

With `INSTALL_DEMO_DATA=true` the image imports a demo survey whose questions are mapped already. A new install also
writes those mappings to the plugin's table of mappings, `lime_survey_crm_mappings`. A sync reads the mappings
on the questions, not the table.

## Linking a LimeSurvey outside a Customer Kit

The plugin links to any SuiteCRM 8 whose admin makes a client for it there:

1. In SuiteCRM, make the user the plugin works as: a user who is not an admin, with a role that lets it create Leads
   and Cases. The user must be Active. Records the plugin makes are this user's.
2. In SuiteCRM, open Admin, then "OAuth2 Clients and Tokens", and choose "New Client Credentials Client". Give it a
   name, type a long random secret, tick "Is confidential", choose that user as "Associated user" and save. Note the
   secret: SuiteCRM doesn't show it again.
3. Open the new client in SuiteCRM's list and copy its ID.
4. In LimeSurvey, open the plugin's settings. Fill in SuiteCRM's address, the ID as "Link client ID" and the secret as
   "Link client secret", and save. Then press "Check Status".

## Installing it by hand

1. Copy the folder to LimeSurvey: `cp -r SuiteCRMIntegration /path/to/limesurvey/plugins/`
2. Give it to the web server's user: `chown -R www-data:www-data /path/to/limesurvey/plugins/SuiteCRMIntegration`
3. In LimeSurvey, open Configuration, then Plugin manager, and activate "SuiteCRM Integration".
4. Open its settings, set "Enable SuiteCRM Integration" to Enabled, and fill in SuiteCRM's address and the link's
   client ID and secret (see "Linking a LimeSurvey outside a Customer Kit" above).

## Switch it on for a survey

Open the survey's settings, then its plugin settings, set "Enable SuiteCRM Integration for this survey" to
Enabled and save.

## Map questions to SuiteCRM fields

Field mapping is done in the classic question editor. LimeSurvey 7 opens its new survey editor by default, and the
new editor has no place for a plugin's fields. To switch, open the menu under your name at the top right, choose
the entry for the new editor, pick "Classic" and save. The plugin's settings page has a link that opens the same
switch. You can switch back the same way at any time.

A question its survey's owner set to Encrypted can't be mapped: LimeSurvey keeps its answers encrypted, and they stay
in LimeSurvey. The plugin refuses such a mapping with "<question code> is an encrypted question, so its answers stay in
LimeSurvey and can't be sent to SuiteCRM. Nothing was stored." The classic question editor's own save can't be
refused, so a mapping saved there, or one made before the question was encrypted, stays on the question. A sync skips
it and sends nothing of that answer, and the web server's error log gets "Question <id> is encrypted, so its answer
was not sent to SuiteCRM." Check Status lists such questions.

For each question that should reach SuiteCRM:

1. Edit the question in the classic editor.
2. Open its "SuiteCRM Integration" section.
3. Choose the SuiteCRM field, for example `Leads: first_name`.
4. Save.

| Question | SuiteCRM field |
|----------|-----------|
| firstName | Leads: first_name |
| lastName | Leads: last_name |
| email | Leads: email1 |
| phone | Leads: phone_work |
| company | Leads: account_name |
| message | Leads: description |

A lead needs `last_name` and a case needs `name`. The plugin sends only the fields that are mapped. It sets no
`lead_source` and no `status` itself.
[FIELD_MAPPING_GUIDE.md](FIELD_MAPPING_GUIDE.md) lists every field.

What a field gets depends on its type in SuiteCRM:

- A text field (varchar, name, phone, url, char, text, longtext) gets the answer as the person saw it: a list's
  option (or what was typed for "Other"), "Yes" or "No", a rating's number, the ticked options of a multiple choice
  joined by ", " (and "Other: " with what was typed), "row: answer" for each answered row of an array, and "Rank 1:
  item" for each place of a ranking. LimeSurvey's own words ("Yes", "Other", "Rank" and the rest) come in the language
  the person started the survey in, as LimeSurvey translates them. LimeSurvey's own texts lose their HTML; what the
  person typed arrives as typed. An option, a row or a ranking item whose text is only a picture arrives as the
  picture's alt text, or as its code when it has none, so an answer never arrives as nothing. The text is cut to the
  field's length in characters.
- Any other field gets the code LimeSurvey stores, when the field's type reads it. A list field (enum, radioenum,
  dynamicenum) takes the code as it is, so a list question's codes must be the ones SuiteCRM's list has. A multienum
  field takes a code, or a multiple choice's ticked codes. A yes/no field (bool) gets yes for Y, Yes, 1, true or on,
  and no for any other code. A number field (int, integer, float, decimal, currency) takes only a number. A date
  field (date, datetime) takes what PHP's strtotime() reads as a date or a time, and that includes some numbers: a
  code such as 2024 arrives as today's date. An email field takes only an address. An answer the field's type doesn't
  read doesn't arrive. A multiple choice's ticked codes suit a multienum field only, and a question that keeps its
  answers per row (an array, a multiple short text, a ranking on LimeSurvey 6) has no one code, so it arrives only in
  a text field.
- Several questions can fill one text field. Each answered question arrives as "question text: answer", in the
  survey's order: one per line on text and longtext, separated by "; " on the others. That is the order of the
  survey's editor, even when a randomization group shows the questions in another. One answered question arrives
  alone, as its answer. A field that isn't text takes the first answered question in the survey's order
  whose code the field's type reads.
- A field with an auto-generate rule gets that rule's value alone, when the field's type reads it: a UUID or a
  survey reference is neither a date nor a number, and auto_timestamp's Unix time arrives in a date field as that
  moment's date, and in a datetime field as its date and time. The answers of the other questions mapped to that
  field never arrive there.
- A lead or a case is made when one of its mapped questions was answered and at least one of its fields has a value.
  An auto-generated value counts only then, so a survey that asks for a lead or a case, depending on an answer, gets
  only the one that was answered for.
- An answered question's answer can still not arrive: the field's type doesn't read it, or one of four rules left
  nothing of it (split_middle of one or two words, email_domain with nothing after the @, email_local with nothing
  before it, and trim of spaces only). When no field of the lead or the case has a value, no record is made, and the
  sync log gets a row with the status `partial` that names each question and field, and the rule or the field's
  SuiteCRM type that kept the answer out. No record is made with an empty field in place of an answer.
- The AI Assistant's `crm-link.sh map` refuses a mapping none of whose answers can arrive, and says when some
  answers may not; `crm-link.sh mappings` marks such mappings. Both ask the plugin's plan (surveyPlan() in
  classes/SurveyPlanTrait.php): a dry run of the sync on its own config, over sample answers of each kind the
  survey's questions can give, read in each of the survey's languages, and fixed clocks.

The question keeps the mapping, and a sync reads it there. The plugin's table of mappings,
`lime_survey_crm_mappings`, is a copy: a new Customer Kit's install fills it with the demo survey's mappings, the
AI Assistant's `crm-link.sh map` writes it, and the plugin updates it when a question is saved in the question
editor, once LimeSurvey has stored the save. When another request keeps the table busy for 10 seconds, the save is
still stored, the table isn't updated, and the plugin's log says so. The next question save, or Check Status, then
rebuilds the whole table from the questions.

The "SuiteCRM Integration" section shows only while the survey's link is switched on. A question keeps its mapping
while the link is off, and saving the question doesn't remove it.

### What a mapping can name

The plugin accepts a mapping when its module is `Leads` or `Cases`, its field name is made of letters, digits and
underscores, and SuiteCRM lists that field for the module. The plugin leaves a few system fields, such as `id` and
`assigned_user_id`, off that list, so a mapping can't name them. It refuses any other mapping, because whoever may
edit a survey can write a mapping. The link's user in SuiteCRM may only create leads and cases in any case.

The plugin checks a mapping twice:

- When someone saves it, in the question editor, through LimeSurvey's API or through the plugin's own address. The
  plugin doesn't store a mapping it refuses. It checks the field against the list it has cached, so a field that
  is new in SuiteCRM passes once the cache has it.
- When it sends a response. A survey import stores mappings without the first check, so the plugin checks each one
  again here, against SuiteCRM's current list. A refused mapping sends nothing, and the rest of the response still
  goes.

Each refusal is one line in the web server's error log, with the question's id and no answer. When the plugin
refuses a mapping while it sends a response, the survey's sync log also gets a failed row with the module `Refused`.

## Who can use the plugin's pages

The plugin's AJAX addresses (`/index.php/plugins/direct?plugin=SuiteCRMIntegration&function=...`) answer only a
signed-in LimeSurvey admin. A caller who isn't signed in gets 401, and an account without the right gets 403.

| What | Right needed |
|------|--------------|
| A survey's sync log | Read that survey's settings and its responses |
| Read a question's mappings | Read its survey's settings |
| Save a question's mappings (LimeSurvey's own question save; the plugin has no address for it) | Change its survey's content |
| The lists the question editor loads (modules, fields, rules) | The global settings right, or read the settings or the content of the survey being edited |
| Connection status, test the connection, refresh the field cache | Change the global settings |
| The plugin's settings page | Change the global settings |

LimeSurvey opens a plugin's settings page to an account that may only read the global settings. For such an account
this plugin's page holds a note and none of the settings.

Three addresses change something or sign in to SuiteCRM: `actionTestConnection`, `actionRefreshCache` and
`actionCheckStatus`. They take POST with LimeSurvey's CSRF token (`YII_CSRF_TOKEN`), so
another site can't make an admin's browser call them. A GET gets 405.

Only an account that may change the global settings makes the plugin talk to SuiteCRM from these pages. For any
other account the field lists come from the plugin's cache, however old it is. The cache fills when a response is
completed, when an account that may change the global settings opens the question editor, or when one calls
`actionRefreshCache`.

## Check Status

"Check Status" on the settings page checks the link, one row each:

- the plugin: whether "Enable SuiteCRM Integration" is Enabled;
- SuiteCRM's address: whether it answers;
- the sign-in with the link's client, made as a sync makes it. HTTP 401 means SuiteCRM has that client with
  another secret. HTTP 500 with "is not found" means it doesn't have the client. HTTP 500 with "Not Authorized" means the client's user is off in SuiteCRM. The row says what to do;
- Leads' and Cases' fields: whether SuiteCRM gives the link their field lists;
- encrypted questions: the mapped questions a sync skips because they are encrypted.

Each request to SuiteCRM may take 10 seconds. A row whose check needs an earlier one that failed says "Not tried".
No token, secret or password is in its answer or a log, and the tokens it gets are signed out when it ends.

## Troubleshooting

The sync log has one row for each record the plugin tried to make. For a sync that failed, the row keeps what was
sent, the mappings that were used and the error message, which has SuiteCRM's own error text when SuiteCRM gave
one. Those rows hold answers, so only an admin with rights on the survey can read the
log. For a sync that worked, the row keeps the id of the record SuiteCRM made and nothing of the response. A
`partial` row is a lead or a case that was not made because none of its answers arrived: a rule left nothing, or a
field's type didn't read the answer. Its message names the questions, the fields, and the rules or the fields'
types, and it keeps no answer. The survey's settings count these rows
as "Not made". The plugin removes rows older than 90 days the next time it writes to the log. To see the latest rows:

```sql
SELECT id, response_id, crm_module, sync_status, error_message, synced_at
FROM lime_survey_crm_sync_log ORDER BY id DESC LIMIT 10;
```

Debug mode is off unless an admin switches it on in the plugin's settings. While it is on, the plugin writes what
it does to `tmp/runtime/suitecrm_integration.log` in LimeSurvey's folder, which the web server never serves. The
log holds counts and ids. It never holds answers or passwords. Switch debug mode off again when you are done.

| Problem | What to check |
|-------|----------|
| Check Status: "SuiteCRM refused the link's client ID or secret (HTTP 401)" | The client's secret in the plugin's settings. In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey |
| Check Status: "SuiteCRM doesn't have the link's client (HTTP 500)" | The client ID in the plugin's settings, and that SuiteCRM has that client. In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey |
| Check Status: "SuiteCRM says the link's user is off (HTTP 500)" | SuiteCRM's start turns the link's user off when it could not set the link up, and turns it on again once a start sets the link up. Ask Clouve support to restart SuiteCRM, then press Check Status again. If the user stays off, support finds the reason in SuiteCRM's log, in the line that starts with "[suitecrm] WARNING: the Customer Kit's link was not set up:" |
| Check Status: "SuiteCRM says the user of the link's client is off (HTTP 500)" | A LimeSurvey linked by hand, with a client that isn't the Customer Kit's: SuiteCRM's admin makes the client's user active again, in Admin, then User Management |
| Check Status: "The link's client ID or secret is not set" | Fill in both in the plugin's settings. In a Customer Kit, ask Clouve support to restart LimeSurvey |
| "OAuth2 authentication failed" | SuiteCRM's address, and the client's ID and secret |
| Check Status: "SuiteCRM did not answer the sign-in within 10 seconds" | SuiteCRM itself. The status waits that long and no longer |
| No record is created | The survey's link is switched on, `last_name` (leads) or `name` (cases) is mapped, and one of the module's mapped questions was answered. A `partial` row in the sync log names the rule, or the field's type, that left each field empty |
| A record has empty fields | The question's mapping, that the question was answered, and that the question is not encrypted |
| A failed row with the module `Refused` | The question it names has a mapping to a module other than Leads or Cases, or to a field SuiteCRM doesn't list |
| "SuiteCRM answered with a redirect" | The plugin doesn't follow redirects. Put SuiteCRM's own address in the settings |

To see the link's client in SuiteCRM, open Admin, then "OAuth2 Clients and Tokens". In a Customer Kit it is
"LimeSurvey Integration (Clouve)".

## License

MIT License
