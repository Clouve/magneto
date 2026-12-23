#!/bin/bash

# ============================================================================
# LimeSurvey plugin test: Clouve's SuiteCRM plugin on LimeSurvey 7
# ============================================================================
# Starts the LimeSurvey image with ENABLE_SUITECRM_INTEGRATION=true and the
# demo survey, its database image, and a stand-in for SuiteCRM: a small HTTP
# server that takes the sign-in of the link's client (grant type
# client_credentials) and nothing else, gives each sign-in a token of its
# own, and records every request, every token it gave, every token signed
# out at its /Api/V8/logout and each record it is sent. No SuiteCRM runs
# here; the Customer Kit's test covers the real pair.
#
#   - The plugin's files: config.xml lists LimeSurvey 7.0 beside 6.0, and
#     every PHP file passes php -l on the image's PHP with all warnings on.
#   - The start: the plugin is registered and switched on; its settings come
#     from the environment: SuiteCRM's address, the link's fixed client ID and
#     its secret, stored encrypted, and debug mode off; no password or secret
#     is on a command line or in the log; the demo
#     survey has exactly one survey_enabled setting, and it says on; the
#     plugin's own table of mappings holds the demo survey's mappings, the
#     same ones its questions carry.
#   - LimeSurvey 7's plugin manager accepts the plugin: switched off, an
#     admin can switch it on again in the browser.
#   - A start never changes whether the plugin is on: switched off, it stays
#     off through a restart, while its settings still follow the environment
#     (a new link secret).
#   - An older image's SuiteCRM settings go: after a start with an older kit
#     manifest's variables (SuiteCRM's admin and its password, and the
#     database's settings and password) and an older image's rows planted
#     (encrypted and in clear text), no plugin_settings row holds either
#     password in any form (as stored, base64-decoded or decrypted), the
#     seven rows are gone, the log names them without a value, and 5.0.2's
#     own OAuth2 client settings are as they were.
#   - The question editor's script, run with LimeSurvey's jQuery in a page
#     like the classic editor's: a value from a stored mapping or from
#     SuiteCRM is shown as text and adds no attribute and no element. With
#     the survey's link off the section is hidden and stays in the form. A
#     respondent's survey page doesn't load the script (its calls would only
#     get 401); a signed-in admin's page does.
#   - Each of the ten AJAX endpoints answers 401 to a caller who is not
#     signed in, 403 to an admin account with no rights, and the main admin
#     gets through. An account that may read one survey's settings can read
#     that survey's mappings and the editor's lists, and nothing else.
#   - An account without the global "settings: update" right never makes the
#     plugin call SuiteCRM: it gets the field lists from the cache.
#   - The three endpoints that change something, and the status check (it
#     signs in to SuiteCRM), take POST with LimeSurvey's CSRF token and refuse
#     a GET; a refused call makes no sign-in.
#   - A response submitted over HTTP, as a browser submits it, becomes a lead:
#     the stand-in gets a client_credentials token request with the link's
#     client ID and secret, and no SuiteCRM user name or password, and a
#     Leads record with the mapped answers.
#   - Every token is signed out: after a Check Status (ok and refused), a
#     Test Connection, a Refresh Cache, the editor's field lists, a mapping
#     save, a sync and a console script that calls signOutOfSuiteCRM() (as
#     the AI Assistant's ls-crm.php does), every token the stand-in gave has
#     been signed out at its /Api/V8/logout, and no request used a password.
#   - No answer reaches a log file: not the container's log, not /tmp, not
#     /var/log, not LimeSurvey's runtime folder, with debug mode off and with
#     it on. /tmp/suitecrm_integration.log is never made.
#   - The sync log keeps what was sent only for a sync that failed, and a
#     write to it removes the rows older than 90 days.
#   - The plugin writes only to Leads and Cases. A mapping that names another
#     module, or a field SuiteCRM does not list for the module, is refused
#     when it is saved (LimeSurvey's own question save)
#     and again when a response is sent: the stand-in gets no request for it.
#     Saving a mapping needs the right to change the survey's content.
#   - A question saved in LimeSurvey's editor with two mappings, one with a
#     rule, is saved and keeps them as they were sent. Once the save is done,
#     the plugin's table of mappings (a copy) holds what the question holds.
#     Forty saves at once, each in its own session, are all kept, and the
#     copy then matches every question. With the copy's lock held past 10 s
#     by another session, a save leaves a flag and the next save or Check
#     Status rebuilds the copy (Check Status with the lock still held leaves
#     it for the next try); a save that waits out the lock while another
#     request rebuilds the copy is taken by the next rebuild; a rebuild takes
#     a question's newest row of its mappings and drops the rows of questions
#     that are gone, and so does a save's copy for a question deleted while
#     the copy waited for the lock. A copy that fails for another reason
#     (the table renamed away for one save) is logged by its error's class,
#     never reaches the editor, and leaves the flag for the next save; when
#     the database refuses the flag too, the line says only what happened.
#     Check Status with the flag clear doesn't wait for the lock; once it has
#     the lock it looks at the flag again, and rebuilds nothing when another
#     holder cleared it meanwhile; a rebuild that fails leaves the flag set.
#   - Readable answers: a list answer reaches a text field of SuiteCRM as its
#     option's text, "Other" as what the respondent typed, yes/no as Yes or
#     No (in Hausa "Na'am", its apostrophe as written, not as HTML), a
#     rating as its number, a multiple choice as the ticked options (and
#     "Other" when it is ticked with nothing typed) and an array as one
#     "row: answer" per row. A field that is not text (an
#     enum, a yes/no field) gets the stored code as before. Several questions
#     on one text field arrive as "question: answer", one per line on a long
#     text field and separated by "; " on a one-line field; on any other
#     field the first answered question in the survey's order counts (the
#     survey's order, also after a question is moved, not the ids'). A
#     short-text answer arrives as typed, and a field's length is cut by
#     characters, never inside one. An option, a row or a ranking item that
#     is only a picture arrives as the picture's alt text, cleaned like any
#     text, else as its code: never as nothing and never as markup.
#   - Records: a module gets one when one of its questions was answered and
#     one of its fields has a value; an auto rule's value stands alone in its
#     field (the plan, surveyPlan(), which the skill's crm-link.sh asks). A module
#     whose answered questions' rules (split_middle, email_domain and the
#     like) all left nothing gets no record, and the sync log a "partial"
#     row that names the question, the field and the rule, and no answer.
#   - Saving a question while the survey's link is off keeps its mapping.
#   - A redirect from SuiteCRM's address is not followed.
#   - Check Status's rows: the plugin is on, SuiteCRM's address answers, the
#     sign-in with the link's client (made as a sync makes it), Leads' and
#     Cases' field lists, and the encrypted questions. It reads ready when
#     the first four pass, and not ready when one fails, with the HTTP code
#     and what to do. The stand-in answers as SuiteCRM 8.10 does: 401 to a
#     client ID or secret that doesn't match, and 500 with "Not Authorized"
#     when the client's user is not active; the row's text for each is the
#     one WORDS.md and the skills quote. Neither the stand-in's answer, nor a
#     password, nor the client secret, nor a token reaches the status's JSON
#     or a log. A stand-in that doesn't answer the sign-in doesn't hold up
#     the status for more than its timeout. The sign-in is skipped, and no
#     token is asked for, when SuiteCRM's address doesn't answer, and not
#     tried when the client ID or secret is not set; the field lists are
#     skipped when the sign-in failed.
#   - Encrypted questions (D503-151): a sync skips a question set to Encrypted
#     that was mapped before, sends nothing of its answer and logs
#     its id; Check Status lists it; isQuestionEncrypted() says so.
#   - The settings page says that field mapping is done in the classic
#     question editor and how to switch to it. It has SuiteCRM's address and
#     the link's client ID and secret, and no field for SuiteCRM's admin or
#     database. It never holds the stored client secret, an empty secret
#     field keeps what is stored, and the page needs the global "settings:
#     update" right. Its status panel shows the five rows as text, posts with
#     the CSRF token and has no "Initialize OAuth2" button.
#
# Every container, volume and network is named ls-pl-t-<pid>-* (LS_TEST_PREFIX
# changes that) and is removed at the end, with the images the test built.
# The script checks run in a small Node image with jsdom that the test builds
# (it needs the npm registry once). LS_PLUGIN_JS_IMAGE names one that is
# already built.
#
# Usage: bash tests/limesurvey-plugin.test.sh [--image limesurvey=REF] [--image limesurvey-mariadb=REF] [--keep]
# Exit status: 0 when every check passes, 1 when one fails, 2 without Docker.
# ============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PREFIX="${LS_TEST_PREFIX:-ls-pl-t-$$-}"
# shellcheck source=lib/limesurvey-test-lib.sh
. "$SCRIPT_DIR/lib/limesurvey-test-lib.sh"

# The check for pipes into a grep that stops early (D501-415, D501-431): tests/lib/early-grep.sh says why.
# shellcheck source=lib/early-grep.sh
. "$SCRIPT_DIR/lib/early-grep.sh"
early_grep_check pass fail "$SCRIPT_DIR/limesurvey-plugin.test.sh" "$SCRIPT_DIR/lib/limesurvey-test-lib.sh" || fail "tests/lib/early-grep.sh is there and runs"

PLUGIN_DIR="$LS_APP_DIR/image/installer/SuiteCRMIntegration"
# SuiteCRM's admin password and database password, which an older Customer Kit manifest gives LimeSurvey and an
# image before 5.0.3 stored in the plugin's settings. This image stores neither.
CRM_PW="crm-pw-5d81e0c7"
CRM_DB_PW="crmdb-pw-a94f2b16"
# The link's client: SuiteCRM's start makes it with this fixed ID (apps/suitecrm/image/installer/link-setup.php), and
# both containers get the secret.
LINK_ID="789aa2c1-b3d0-4e01-8c99-ddac7afa01c9"
LINK_SECRET="link-secret-4be1d07c92a6"
USER_PW="User-pw-33e1c8a0!"
LS_EXTRA_SECRETS=("$CRM_PW" "$CRM_DB_PW" "$LINK_SECRET")
ENDPOINTS=(actionGetModules actionGetFields actionGetAllFields actionTestConnection actionRefreshCache actionGetSyncLogs
  actionGetMappings actionGetTransformRules actionCheckStatus)

ls_parse_args "$@"
[ "${#LS_ARGS[@]}" -eq 0 ] || { sed -n 's/^# \{0,1\}//; /^Usage:/,/^Exit status/p' "${BASH_SOURCE[0]}" >&2; exit 2; }
ls_need_docker
WORK="$(mktemp -d)"
chmod 755 "$WORK"
trap ls_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
ls_remove_all

echo "The plugin's files"
assert_eq "config.xml lists LimeSurvey 7.0 and 6.0" "2" "$(grep -cE '<version>(7\.0|6\.0)</version>' "$PLUGIN_DIR/config.xml")"
# The plugin signs in with the link's client only, and never connects to SuiteCRM's database (design-kit section 3).
assert_eq "no file of the plugin connects to a database of its own or names SuiteCRM's OAuth2 tables" "0" \
  "$(cat "$PLUGIN_DIR"/*.php "$PLUGIN_DIR"/classes/*.php | grep -c -i -e 'new PDO' -e 'oauth2clients' -e 'oauth2tokens')"
assert_eq "and none has the OAuth2 setup, a password grant or the admin's settings" "0" \
  "$(cat "$PLUGIN_DIR"/*.php "$PLUGIN_DIR"/classes/*.php "$PLUGIN_DIR"/assets/*.js | grep -c -e 'InitializeOAuth2' -e "'password' =>" -e 'grant_type.*password' -e 'suitecrm_admin_user' -e 'suitecrm_db_host')"
assert_eq "the link's client ID is the one SuiteCRM's start makes, in the API client and in SuiteCRM's link setup" "1 1" \
  "$(grep -c "LINK_CLIENT_ID = '$LINK_ID'" "$PLUGIN_DIR/classes/SuiteCRMApiClient.php") $(grep -c "'$LINK_ID'" "$REPO_DIR/apps/suitecrm/image/installer/link-setup.php")"
# A write to the plugin's table of mappings while LimeSurvey saves a question ran inside LimeSurvey's own transaction,
# and question saves were lost when several ran at once. The plugin runs nothing on a question save.
assert_eq "the plugin subscribes to no question save (afterQuestionSave)" "0" \
  "$(grep -c "subscribe('afterQuestionSave'" "$PLUGIN_DIR/SuiteCRMIntegration.php")"
if ! ls_image limesurvey-mariadb || ! ls_image limesurvey; then
  fail "the images build or are on this machine"
  echo; printf '%sLimeSurvey plugin checks failed.%s\n' "$RED" "$RESET"; exit 1
fi
IMAGE="${LS_IMAGE[limesurvey]}"
lint="$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh "$IMAGE" -c 'cd /clouve/limesurvey/package/plugins/SuiteCRMIntegration &&
  for f in *.php classes/*.php /clouve/limesurvey/installer/commands/*.php; do php -d error_reporting=-1 -l "$f" 2>&1 | grep -v "^No syntax errors"; done' 2>&1)"
assert_eq "every PHP file of the plugin passes php -l on the image's PHP" "" "$lint"
assert_eq "the image's copy of the plugin is this checkout's" \
  "$(cd "$PLUGIN_DIR" && find . -type f | LC_ALL=C sort | xargs sha256sum)" \
  "$(docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint sh "$IMAGE" -c 'cd /clouve/limesurvey/package/plugins/SuiteCRMIntegration && find . -type f | LC_ALL=C sort | xargs sha256sum')"

# The transformer on its own, for answers a real response can't be made to give. A module gets a record when one of
# its questions was answered (D503-532): the raw answer counts as in 5.0.2, even when the readable answer a text field
# would get came out empty; an auto value alone makes none. transform ANSWERS [TYPE]: question 1 goes to Leads:
# last_name, a field of SuiteCRM type TYPE (varchar unless given), and question 2 to Leads: description with
# auto_survey_ref; prints the records' data as JSON.
transform() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint php "$IMAGE" -r '
require "/clouve/limesurvey/package/plugins/SuiteCRMIntegration/classes/DataTransformer.php";
$t = new SuiteCRMDataTransformer();
$questions = [1 => ["qid" => 1, "title" => "name", "type" => "S", "question" => "Name"],
              2 => ["qid" => 2, "title" => "ref", "type" => "S", "question" => "Ref"]];
$crm = ["Leads" => ["last_name" => ["type" => $argv[2], "len" => 100], "description" => ["type" => "text"]]];
$mappings = [1 => [["crm_module" => "Leads", "crm_field_name" => "last_name", "transform_rule" => ""]],
             2 => [["crm_module" => "Leads", "crm_field_name" => "description", "transform_rule" => "auto_survey_ref"]]];
$answers = json_decode($argv[1], true);
$r = $t->transformResponse([], $mappings, $questions, $crm, ["surveyId" => 5, "responseId" => 9], $answers);
echo json_encode($r["data"]), "\n";' -- "$1" "${2:-varchar}" 2>&1
}
assert_eq "an answer whose readable text came out empty gets its stored code, as in 5.0.2, beside the auto value (D503-600)" \
  '{"Leads":{"last_name":"x","description":"LS-5-9"}}' "$(transform '{"1":{"raw":"x","lines":[],"inline":false,"question":"Name","order":1}}')"
assert_eq "with no question answered, the auto value alone makes no record" \
  '[]' "$(transform '{"1":{"raw":"","lines":[],"inline":false,"question":"Name","order":1}}')"
assert_eq "and an answered question gives its field its answer beside the auto value" \
  '{"Leads":{"last_name":"Ann","description":"LS-5-9"}}' "$(transform '{"1":{"raw":"Ann","lines":["Ann"],"inline":false,"question":"Name","order":1}}')"
# A multiple choice whose ticked options a field can't take (D503-868): the question was answered, so its module counts
# as answered and gets its record with the auto value, as in 5.0.2; the options never arrive in the field (the plan says
# so, and the skill's map refuses that mapping). Without an auto value the module gets the partial row instead
# (tests/limesurvey-plugin-plan.test.sh).
assert_eq "a multiple choice's ticked options never arrive in a field that can't take them; its answered module gets the auto value" \
  '{"Leads":{"description":"LS-5-9"}}' "$(transform '{"1":{"raw":["A1"],"lines":["Analytics"],"inline":true,"question":"Name","order":1}}' enum)"
# Answers that don't arrive (bundle 1 r4, D503-603; r5, D503-868): a module none of whose answers arrived, because its
# rules left nothing or its fields' types took nothing, gets no record, and the transformer names it, with each
# question, field, step ("rule", "type", or "value" for an auto value), rule and field type, for the sync log's
# "partial" row. xform MAPPINGS CRM ANSWERS: the records and those modules, as {"data", "empty"}, for
# questions 1 to 3 (codes q1 to q3).
xform() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint php "$IMAGE" -r '
require "/clouve/limesurvey/package/plugins/SuiteCRMIntegration/classes/DataTransformer.php";
$t = new SuiteCRMDataTransformer();
$questions = [];
foreach ([1, 2, 3] as $q) {
    $questions[$q] = ["qid" => $q, "title" => "q$q", "type" => "S", "question" => "Question $q", "order" => $q];
}
$r = $t->transformResponse([], json_decode($argv[1], true), $questions, json_decode($argv[2], true),
    ["surveyId" => 5, "responseId" => 9], json_decode($argv[3], true));
echo json_encode(["data" => $r["data"], "empty" => $r["empty"] ?? "none"]), "\n";' -- "$1" "$2" "$3" 2>&1
}
# answer TEXT [ORDER]: one typed answer as readableAnswers() gives it.
answer() { printf '{"raw":"%s","lines":["%s"],"inline":false,"question":"Question %s","order":%s}' "$1" "$1" "${2:-1}" "${2:-1}"; }
CASES='{"Cases":{"name":{"type":"name"},"description":{"type":"text"}}}'
assert_eq "split_middle that leaves nothing of a module's only answer: no record, and the module is named with its question, field and rule" \
  '{"data":[],"empty":{"Cases":[[1,"name","rule","split_middle","name"]]}}' \
  "$(xform '{"1":[{"crm_module":"Cases","crm_field_name":"name","transform_rule":"split_middle"}]}' "$CASES" "{\"1\":$(answer 'John Doe')}")"
assert_eq "email_domain of an address with nothing after the @: the same" \
  '{"data":[],"empty":{"Cases":[[1,"name","rule","email_domain","name"]]}}' \
  "$(xform '{"1":[{"crm_module":"Cases","crm_field_name":"name","transform_rule":"email_domain"}]}' "$CASES" "{\"1\":$(answer 'x@')}")"
assert_eq "split_middle of three words gives the middle one, and names no module" \
  '{"data":{"Cases":{"name":"Lee"}},"empty":[]}' \
  "$(xform '{"1":[{"crm_module":"Cases","crm_field_name":"name","transform_rule":"split_middle"}]}' "$CASES" "{\"1\":$(answer 'Ann Lee Smith')}")"
assert_eq "a module with another field that has a value gets its record, and is not named" \
  '{"data":{"Cases":{"description":"help"}},"empty":[]}' \
  "$(xform '{"1":[{"crm_module":"Cases","crm_field_name":"name","transform_rule":"split_middle"}],"2":[{"crm_module":"Cases","crm_field_name":"description","transform_rule":""}]}' \
    "$CASES" "{\"1\":$(answer 'John Doe'),\"2\":$(answer help 2)}")"
assert_eq "and one whose auto value stands gets its record too" \
  '{"data":{"Cases":{"description":"LS-5-9"}},"empty":[]}' \
  "$(xform '{"1":[{"crm_module":"Cases","crm_field_name":"name","transform_rule":"split_middle"}],"2":[{"crm_module":"Cases","crm_field_name":"description","transform_rule":"auto_survey_ref"}]}' \
    "$CASES" "{\"1\":$(answer 'John Doe')}")"
# empty_words ENTRIES: the sync log's words for a module whose answers didn't arrive, for questions 1 to 4.
empty_words() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint php "$IMAGE" -r '
require "/clouve/limesurvey/package/plugins/SuiteCRMIntegration/classes/DataTransformer.php";
$q = [];
foreach ([1 => "Your <b>name</b>", 2 => "Pick one", 3 => "How many?", 4 => "Ref"] as $id => $text) {
    $q[$id] = ["qid" => $id, "title" => "q$id", "question" => $text];
}
echo (new SuiteCRMDataTransformer())->emptiedMessage("Cases", json_decode($argv[1], true), $q, []), "\n";' -- "$1" 2>&1
}
assert_eq "the sync log names a rule that left nothing" \
  'No Cases record: "Your name" was answered, but its rule split_middle left Cases: name empty. No other field of Cases had a value.' \
  "$(empty_words '[[1,"name","rule","split_middle","name"]]')"
assert_eq "an answer the field's type took nothing of, with the field's type" \
  'No Cases record: "Pick one" was answered, but its answer doesn'"'"'t fit Cases: priority (SuiteCRM type enum). No other field of Cases had a value.' \
  "$(empty_words '[[2,"priority","type","","enum"]]')"
assert_eq "the same after a rule, with the rule" \
  'No Cases record: "How many?" was answered, but after its rule trim its answer doesn'"'"'t fit Cases: priority (SuiteCRM type int). No other field of Cases had a value.' \
  "$(empty_words '[[3,"priority","type","trim","int"]]')"
assert_eq "and an auto value that doesn't fit, several entries joined by \"; \"" \
  'No Cases record: the rule auto_uuid of "Ref" made a value that doesn'"'"'t fit Cases: date_entered (SuiteCRM type date); "Your name" was answered, but its rule split_middle left Cases: name empty. No other field of Cases had a value.' \
  "$(empty_words '[[4,"date_entered","value","auto_uuid","date"],[1,"name","rule","split_middle","name"]]')"
assert_eq "and the transformer follows the plan: the auto value alone, though the other question was answered" \
  '{"data":{"Leads":{"last_name":"LS-5-9"}},"empty":[]}' \
  "$(xform '{"1":[{"crm_module":"Leads","crm_field_name":"last_name","transform_rule":"auto_survey_ref"}],"2":[{"crm_module":"Leads","crm_field_name":"last_name","transform_rule":""}]}' \
    '{"Leads":{"last_name":{"type":"varchar"}}}' "{\"2\":$(answer Ann 2)}")"

# --- the plugin's scripts, run in a page -------------------------------------------------------------------------
echo
echo "The question editor's script"
JS_IMAGE="${LS_PLUGIN_JS_IMAGE:-}"
mkdir -p "$WORK/js"
chmod 755 "$WORK/js"
if [ -z "$JS_IMAGE" ]; then
  JS_IMAGE="${PREFIX}jsdom:test"
  printf 'FROM mirror.gcr.io/library/node:22-alpine\nWORKDIR /t\nRUN npm install --no-audit --no-fund jsdom@26.1.0\n' > "$WORK/js/Dockerfile"
  if docker build -t "$JS_IMAGE" "$WORK/js" >/dev/null 2>&1; then LS_BUILT+=("$JS_IMAGE"); fi
fi
# run_js SCRIPT FILE...: runs a script of $WORK/js in the Node image, with no network, and prints its lines.
run_js() {
  local script="$1"
  shift
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --name "${PREFIX}js" --network none --memory 512m -e NODE_PATH=/t/node_modules \
    -v "$WORK/js:/js:ro" -v "$PLUGIN_DIR/assets:/assets:ro" "$JS_IMAGE" node "/js/$script" "$@" 2>&1
}
# report_js OUTPUT COUNT: one PASS or FAIL per "ok" or "not ok" line, and a check that COUNT of them passed.
report_js() {
  local line
  while IFS= read -r line; do
    case "$line" in
      "ok "*) pass "${line#ok }" ;;
      "not ok "*) fail "${line#not ok }" ;;
      *) [ -z "$line" ] || printf '       %s\n' "$line" ;;
    esac
  done <<< "$1"
  assert_eq "all $2 of these checks ran and passed" "$2" "$(grep -c '^ok ' <<< "$1")"
}
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none --entrypoint cat "$IMAGE" /clouve/limesurvey/package/node_modules/jquery/dist/jquery.min.js > "$WORK/js/jquery.js"
cat > "$WORK/js/editor-test.js" <<'JS'
// Runs the plugin's question-editor.js in a page like the classic question editor's, with LimeSurvey's own jQuery,
// and prints one line per check: "ok <what>" or "not ok <what>". node editor-test.js <jquery.js> <question-editor.js>
const fs = require('fs');
const { JSDOM } = require('jsdom');
const jquery = fs.readFileSync(process.argv[2], 'utf8');
const editor = fs.readFileSync(process.argv[3], 'utf8');
const HOSTILE_MODULE = 'Leads" style="animation-name:spinner-border" onanimationstart="window.__clv=1" data-x="';
const HOSTILE_TEXT = '</option></select><img src=x onerror="window.__clv=1">';

// page(options): the editor page after the script has loaded its two lists and built its controls.
function page(o) {
  const dom = new JSDOM('<!doctype html><html><head><meta name="baseUrl" content=""></head><body><form>' +
    '<input type="hidden" name="sid" value="123456">' +
    '<div id="advanced-options-container">' +
    '<div class="accordion-item panel-advancedquestionsettings" id="crm-section"><div class="accordion-body"><div class="mb-3">' +
    '<input type="text" name="advancedSettings[SuiteCRM Integration][suitecrm_mappings_json]"></div></div></div>' +
    '<div class="accordion-item panel-advancedquestionsettings" id="other-section"><div class="accordion-body"><div class="mb-3">' +
    '<input type="text" name="advancedSettings[Display][cssclass]"></div></div></div>' +
    '</div></form></body></html>',
    { runScripts: 'outside-only', url: 'http://localhost/index.php/questionAdministration/edit/questionId/7' });
  const w = dom.window;
  w.console.error = function () {};
  w.console.warn = function () {};
  const field = w.document.querySelector('input[name*="suitecrm_mappings_json"]');
  field.value = o.stored;
  w.eval(jquery);
  const calls = [];
  w.jQuery.ajax = function (s) {
    calls.push(s);
    const answer = s.data.function === 'actionGetAllFields' ? o.fields : { rules: o.rules };
    w.setTimeout(function () { s.success(answer); }, 0);
  };
  w.eval(editor);
  return new Promise(function (resolve) {
    w.setTimeout(function () { resolve({ w: w, calls: calls, field: field }); }, 100);
  });
}
// planted(w): how many things a value planted in the page: an event handler, a style, or an element of its own.
function planted(w) {
  let n = w.document.querySelectorAll('img, script, iframe').length;
  w.document.querySelectorAll('#crm-section *').forEach(function (el) {
    for (const a of el.attributes) {
      if (/^on/i.test(a.name) || a.name === 'data-x' || (a.name === 'style' && /animation/.test(a.value))) { n++; }
    }
  });
  return n + ('__clv' in w ? 1 : 0);
}
function say(ok, what) { console.log((ok ? 'ok ' : 'not ok ') + what); }
const plainFields = { fields: { Leads: { first_name: { label: 'First Name' } } }, modules: ['Leads'], surveyEnabled: true };
const plainRules = { none: 'No transformation', uppercase: 'UPPERCASE' };

(async function () {
  let p = await page({ stored: JSON.stringify([{ module: HOSTILE_MODULE, field: 'first_name' }]), fields: plainFields, rules: plainRules });
  const group = p.w.document.querySelector('.suitecrm-module-group');
  say(planted(p.w) === 0, 'a stored module name adds no attribute and no element to the page');
  say(group !== null && group.getAttribute('data-module') === HOSTILE_MODULE && group.textContent.indexOf(HOSTILE_MODULE) !== -1,
    'it is shown as text');

  const hostileFields = { fields: {}, modules: [HOSTILE_TEXT, 'Leads'], surveyEnabled: true };
  hostileFields.fields[HOSTILE_TEXT] = { first_name: { label: 'First Name' } };
  hostileFields.fields.Leads = { first_name: { label: HOSTILE_TEXT } };
  hostileFields.fields.Leads['x" onfocus="window.__clv=1'] = { label: 'Second' };
  const hostileRules = { none: 'No transformation' };
  hostileRules['u" onfocus="window.__clv=1'] = HOSTILE_TEXT;
  p = await page({ stored: JSON.stringify([{ module: 'Leads', field: 'first_name' }]), fields: hostileFields, rules: hostileRules });
  say(planted(p.w) === 0, 'module names, field names, field labels and rule labels from the server add no attribute and no element');
  const labels = Array.prototype.map.call(p.w.document.querySelectorAll('.suitecrm-field-select option'), function (el) { return el.textContent; });
  say(labels.some(function (t) { return t.indexOf(HOSTILE_TEXT) !== -1; }), 'a field label is shown as text');
  say(p.w.jQuery('.suitecrm-field-select').val() === JSON.stringify({ module: 'Leads', field: 'first_name' }), 'and the stored field is still selected');

  const stored = JSON.stringify([{ module: 'Leads', field: 'first_name' }]);
  p = await page({ stored: stored, fields: { fields: plainFields.fields, modules: ['Leads'], surveyEnabled: false }, rules: plainRules });
  const section = p.w.document.getElementById('crm-section');
  say(section.style.display === 'none' && p.w.document.getElementById('other-section').style.display !== 'none',
    'with the survey\'s link off the section is hidden, and only that section');
  say(p.field.form !== null && p.field.value === stored, 'the hidden section still carries the stored mapping in the form');
  say(p.calls.length > 0 && p.calls.every(function (s) { return String(s.data.surveyId) === '123456'; }),
    'the lists are asked for with the survey id of the form when the address has none');

  p = await page({ stored: stored, fields: plainFields, rules: plainRules });
  say(p.w.document.getElementById('crm-section').style.display !== 'none', 'with the link on the section shows');
})().catch(function (e) { console.log('not ok the script runs: ' + e.message); });
JS
cat > "$WORK/js/admin-test.js" <<'JS'
// Runs the plugin's admin.js with LimeSurvey's jQuery, presses its three buttons with hostile answers from the server,
// and prints "ok <what>" or "not ok <what>". node admin-test.js <jquery.js> <admin.js>
const fs = require('fs');
const { JSDOM } = require('jsdom');
const HOSTILE = '<img src=x onerror="window.__clv=1">';
const dom = new JSDOM('<!doctype html><html><head><meta name="baseUrl" content=""></head><body>' +
  '<div><button class="suitecrm-test-connection">Test Connection</button><span class="connection-result"></span></div>' +
  '<div><button class="suitecrm-refresh-cache">Refresh Field Cache</button><span class="cache-result"></span></div>' +
  '<div><button class="suitecrm-view-logs" data-survey-id="123456">View Sync Logs</button><div class="sync-logs-container"></div></div>' +
  '</body></html>', { runScripts: 'outside-only', url: 'http://localhost/index.php/admin/pluginmanager' });
const w = dom.window;
w.LS = { data: { csrfTokenName: 'YII_CSRF_TOKEN', csrfToken: 'token-of-the-page' } };
w.eval(fs.readFileSync(process.argv[2], 'utf8'));
const calls = [];
const status = {};
status[HOSTILE] = { success: false, error: HOSTILE };
const answers = {
  actionTestConnection: { success: false, message: HOSTILE },
  actionRefreshCache: { success: true, status: status },
  actionGetSyncLogs: { stats: {}, logs: [{ synced_at: HOSTILE, crm_module: HOSTILE, sync_status: 'failed', crm_record_id: HOSTILE, error_message: HOSTILE }] }
};
w.jQuery.ajax = function (s) { calls.push(s); s.success(answers[s.data.function]); };
w.eval(fs.readFileSync(process.argv[3], 'utf8'));
function say(ok, what) { console.log((ok ? 'ok ' : 'not ok ') + what); }
w.setTimeout(function () {
  w.jQuery('.suitecrm-test-connection, .suitecrm-refresh-cache, .suitecrm-view-logs').trigger('click');
  say(calls.length === 3 && w.document.querySelectorAll('img').length === 0 && !('__clv' in w),
    'admin.js shows what the server answers as text: no element is added');
  say(w.document.body.textContent.indexOf(HOSTILE) !== -1, 'and the text is on the page');
  const changing = calls.filter(function (s) { return s.data.function !== 'actionGetSyncLogs'; });
  say(changing.length === 2 && changing.every(function (s) {
    return String(s.type || s.method).toUpperCase() === 'POST' && s.data.YII_CSRF_TOKEN === 'token-of-the-page';
  }), 'it posts the test and the cache refresh with the page\'s CSRF token');
}, 50);
JS
cat > "$WORK/js/page-test.js" <<'JS'
// Runs the status panel's script of the plugin's settings page, as the server sent it, with LimeSurvey's jQuery.
// node page-test.js <jquery.js> <page.html>
const fs = require('fs');
const { JSDOM } = require('jsdom');
const HOSTILE = '<img src=x onerror="window.__clv=1">';
const html = fs.readFileSync(process.argv[3], 'utf8');
function say(ok, what) { console.log((ok ? 'ok ' : 'not ok ') + what); }
const script = /<script>\s*(var SuiteCRMStatus[\s\S]*?)<\/script>/.exec(html);
if (!script) { say(false, 'the settings page has the status panel\'s script'); process.exit(0); }
const dom = new JSDOM(html, { runScripts: 'outside-only', url: 'http://localhost/index.php/admin/pluginmanager/sa/configure/id/1' });
const w = dom.window;
w.eval(fs.readFileSync(process.argv[2], 'utf8'));
w.$ = w.jQuery;
const calls = [];
const row = { status: 'error', message: HOSTILE };
const ROWS = ['plugin_on', 'suitecrm_http', 'suitecrm_signin', 'field_lists', 'encrypted_questions'];
const IDS = ['status-plugin', 'status-http', 'status-signin', 'status-fields', 'status-encrypted'];
w.jQuery.ajax = function (s) {
  calls.push(s);
  if (/actionCheckStatus$/.test(s.url)) {
    const answer = { overall: 'error' };
    ROWS.forEach(function (r) { answer[r] = row; });
    s.success(answer);
  } else {
    s.success({ success: false, error: HOSTILE, message: HOSTILE });
  }
};
w.eval(script[1] + '\nwindow.SuiteCRMStatus = SuiteCRMStatus;');
const before = w.document.querySelectorAll('img').length;
w.SuiteCRMStatus.checkStatus();
w.SuiteCRMStatus.testConnection();
say(calls.length === 2 && w.document.querySelectorAll('img').length === before && !('__clv' in w) && !('initializeOAuth2' in w.SuiteCRMStatus),
  'the status panel shows what the server answers as text: no element is added (and it has no OAuth2 setup)');
say(IDS.every(function (id) { const el = w.document.getElementById(id); return el !== null && el.textContent.indexOf(HOSTILE) !== -1; }),
  'and the text is in each of its five rows');
const signin = w.document.getElementById('status-signin');
say(signin !== null && signin.textContent.indexOf(HOSTILE) !== -1 && signin.textContent.indexOf('ERROR') !== -1,
  'the panel has a row for the sign-in to SuiteCRM, which shows its status and its message');
const token = /name="YII_CSRF_TOKEN"[^>]*value="([^"]+)"|value="([^"]+)"[^>]*name="YII_CSRF_TOKEN"/.exec(html);
const tokenValue = token ? (token[1] || token[2]).replace(/&amp;/g, '&') : null;
say(tokenValue !== null && calls.length === 2 && calls.every(function (s) {
  return String(s.method || s.type).toUpperCase() === 'POST' && s.data && s.data.YII_CSRF_TOKEN === tokenValue;
}), 'the panel posts the status check and the connection test with the page\'s CSRF token');
JS
chmod 644 "$WORK/js/"*
if docker image inspect "$JS_IMAGE" >/dev/null 2>&1; then
  report_js "$(run_js editor-test.js /js/jquery.js /assets/question-editor.js)" 9
  report_js "$(run_js admin-test.js /js/jquery.js /assets/admin.js)" 3
else
  fail "the Node image for the script checks builds, or LS_PLUGIN_JS_IMAGE names one"
fi

# --- the stand-in for SuiteCRM ------------------------------------------------------------------------------------
cat > "$WORK/router.php" <<'PHP'
<?php
// A stand-in for SuiteCRM's API. It records each request as one JSON line and answers as SuiteCRM 8 does.
$path = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
$method = $_SERVER['REQUEST_METHOD'];
$body = file_get_contents('php://input');
$entry = ['method' => $method, 'path' => $path];
header('Content-Type: application/json');
// An address under /slow/ is SuiteCRM's own, with a sign-in that takes 15 seconds to answer.
$slow = strpos($path, '/slow/') === 0;
if ($slow) {
    $path = substr($path, 5);
    $entry['slow'] = true;
}
// live_token(): whether the request's bearer token is one the stand-in gave and that is not signed out.
function live_token(): bool
{
    $auth = (string) ($_SERVER['HTTP_AUTHORIZATION'] ?? '');
    if (strpos($auth, 'Bearer ') !== 0) {
        return false;
    }
    $token = substr($auth, 7);
    $given = @file('/tmp/stub-tokens-given', FILE_IGNORE_NEW_LINES) ?: [];
    $out = @file('/tmp/stub-tokens-out', FILE_IGNORE_NEW_LINES) ?: [];
    return in_array($token, $given, true) && !in_array($token, $out, true);
}
if ($method === 'POST' && $path === '/Api/access_token') {
    parse_str($body, $form);
    // What the sign-in was sent, without a value: the grant type, whether the client's ID and secret are the link's,
    // and whether a user name or a password came along.
    $entry += ['grant_type' => $form['grant_type'] ?? null,
        // A second client the stand-in takes, written to /tmp/stub-other-client: one that SuiteCRM's admin made by hand.
        'client_id_ok' => in_array((string) ($form['client_id'] ?? ''), array_filter([(string) getenv('STUB_CLIENT_ID'),
            trim((string) @file_get_contents('/tmp/stub-other-client'))]), true),
        'secret_ok' => hash_equals((string) getenv('STUB_CLIENT_SECRET'), (string) ($form['client_secret'] ?? '')),
        'has_password' => isset($form['username']) || isset($form['password'])];
    if ($slow) {
        sleep(15);
    }
    // A refusal also carries what the stand-in was sent, which the plugin must never pass on: the status check names
    // the HTTP code alone.
    $sent = 'sent: ' . ($form['password'] ?? '') . ' ' . ($form['client_secret'] ?? '');
    // SuiteCRM 8.10 checks the client first (ClientRepository::validateClient): the grant type must be the client's
    // own, client_credentials, and the secret's SHA-256 the one stored with the client. Anything else gets
    // league/oauth2-server's invalid_client, 401. Then the client's user: one that is not active, or gone, gets an
    // InvalidArgumentException('Not Authorized') (AccessTokenRepository), which SuiteCRM answers with 500. A file
    // /tmp/stub-mode with "user-off" makes the stand-in answer that way, and "error" gives a 500 of another kind.
    // A client it doesn't have gets BeanManager's "is not found", also a 500, before the secret is read ("client-gone").
    $mode = trim((string) @file_get_contents('/tmp/stub-mode'));
    if ($slow) {
        http_response_code(503);
        $answer = ['message' => 'STANDIN-REFUSAL-6c1f too late'];
    } elseif ($mode === 'client-gone') {
        http_response_code(500);
        $answer = ['message' => 'Slim Application Error', 'exception' => [['type' => 'InvalidArgumentException', 'message' => 'OAuth2Clients module with id 789aa2c1-b3d0-4e01-8c99-ddac7afa01c9 is not found', 'hint' => 'STANDIN-REFUSAL-6c1f ' . $sent]]];
    } elseif ($entry['grant_type'] !== 'client_credentials' || !$entry['client_id_ok'] || !$entry['secret_ok']) {
        http_response_code(401);
        $answer = ['error' => 'invalid_client', 'error_description' => 'STANDIN-REFUSAL-6c1f client authentication failed', 'hint' => $sent];
    } elseif ($mode === 'user-off') {
        http_response_code(500);
        $answer = ['errors' => ['status' => 500, 'title' => 'Not Authorized', 'detail' => 'STANDIN-REFUSAL-6c1f Not Authorized', 'hint' => $sent]];
    } elseif ($mode === 'error') {
        http_response_code(500);
        $answer = ['errors' => ['status' => 500, 'detail' => 'STANDIN-REFUSAL-6c1f something broke', 'hint' => $sent]];
    } else {
        $token = 'stub-token-' . bin2hex(random_bytes(8));
        file_put_contents('/tmp/stub-tokens-given', $token . "\n", FILE_APPEND | LOCK_EX);
        $answer = ['token_type' => 'Bearer', 'expires_in' => 3600, 'access_token' => $token];
    }
} elseif ($method === 'POST' && $path === '/Api/V8/logout') {
    // SuiteCRM's LogoutController ends the token it was called with.
    $entry['bearer'] = live_token();
    if ($entry['bearer']) {
        file_put_contents('/tmp/stub-tokens-out', substr((string) $_SERVER['HTTP_AUTHORIZATION'], 7) . "\n", FILE_APPEND | LOCK_EX);
        $answer = ['meta' => ['message' => 'You have been successfully logged out']];
    } else {
        http_response_code(401);
        $answer = ['errors' => [['detail' => 'not signed in']]];
    }
} elseif ($method === 'GET' && preg_match('#^/Api/V8/meta/fields/(Leads|Cases|Users)$#', $path, $m) && !live_token()) {
    $entry['bearer'] = false;
    http_response_code(401);
    $answer = ['errors' => [['detail' => 'not signed in']]];
} elseif ($method === 'GET' && preg_match('#^/Api/V8/meta/fields/(Leads|Cases|Users)$#', $path, $m) && trim((string) @file_get_contents('/tmp/stub-mode')) === 'fields-error') {
    http_response_code(500);
    $answer = ['errors' => [['detail' => 'STANDIN-REFUSAL-6c1f no field list']]];
} elseif ($method === 'GET' && preg_match('#^/Api/V8/meta/fields/(Leads|Cases|Users)$#', $path, $m)) {
    // SuiteCRM lists the fields of every module, Users among them, to whoever holds a token.
    $names = [
        'Leads' => ['first_name', 'last_name', 'email1', 'phone_work', 'account_name', 'title', 'lead_source_description', 'description',
            'status', 'do_not_call', 'birthdate', 'primary_address_postalcode', 'lead_source'],
        'Cases' => ['name', 'type', 'priority', 'description', 'case_number', 'account_name'],
        'Users' => ['user_name', 'status', 'is_admin'],
    ][$m[1]];
    // The types SuiteCRM 8 gives these fields: a description is long text, a status an enum, do_not_call a yes/no. A
    // radio button list (radioenum) holds codes as an enum does; lead_source stands in for one.
    $types = ['birthdate' => ['date', null], 'description' => ['text', null], 'status' => ['enum', 100], 'do_not_call' => ['bool', null], 'lead_source' => ['radioenum', 100],
        'primary_address_postalcode' => ['varchar', 20], 'type' => ['enum', 255], 'priority' => ['enum', 100]];
    $fields = [];
    foreach ($names as $n) {
        [$type, $len] = $types[$n] ?? ['varchar', 255];
        $fields[$n] = ['type' => $type, 'dbType' => $type, 'len' => $len, 'required' => false];
    }
    $answer = ['data' => ['type' => 'fields', 'id' => $m[1], 'attributes' => $fields]];
} elseif ($method === 'POST' && $path === '/Api/V8/module') {
    $entry['bearer'] = live_token();
    $entry['body'] = json_decode($body, true);
    if (strpos($body, 'FAILME') !== false) {
        // A record SuiteCRM does not take.
        http_response_code(500);
        $answer = ['errors' => [['detail' => 'the stand-in refuses this record']]];
    } else {
        http_response_code(201);
        $answer = ['data' => ['type' => $entry['body']['data']['type'] ?? '', 'id' => 'stub-record-' . mt_rand(1000, 9999), 'attributes' => new stdClass()]];
    }
} elseif (strpos($path, '/redir/') === 0) {
    // An address that sends every request on to another one: the same path without /redir.
    header('Location: http://' . $_SERVER['HTTP_HOST'] . substr($path, 6), true, 307);
    $answer = new stdClass();
} elseif ($path === '/') {
    $answer = ['stub' => 'SuiteCRM'];
} else {
    http_response_code(404);
    $answer = ['errors' => [['detail' => 'not found']]];
}
file_put_contents('/tmp/stub-requests.jsonl', json_encode($entry) . "\n", FILE_APPEND | LOCK_EX);
echo json_encode($answer);
PHP
chmod 644 "$WORK/router.php"

DB="${PREFIX}db"
CRM="${PREFIX}crm"
A="${PREFIX}app"
ls_new_disk "${PREFIX}db-data" "${PREFIX}html" "${PREFIX}upload"
ls_start_db "$DB" "${PREFIX}db-data"
# Four workers, so that a slow sign-in (/slow/) doesn't hold up the requests after it.
docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} -d --name "$CRM" --network "${PREFIX}net" --memory 512m --user www-data \
  -e "STUB_CLIENT_ID=$LINK_ID" -e "STUB_CLIENT_SECRET=$LINK_SECRET" -e PHP_CLI_SERVER_WORKERS=4 -v "$WORK/router.php:/stub/router.php:ro" \
  --entrypoint php "$IMAGE" -S 0.0.0.0:8080 /stub/router.php >/dev/null
ls_wait_db "$DB" 120 || fail "the database starts"

# start_app [docker run options...]: LimeSurvey with the Customer Kit's variables for the plugin (a later -e of the
# same name wins).
start_app() {
  docker rm -f -v "$A" >/dev/null 2>&1
  ls_start_app "$A" "$DB" "${PREFIX}html" "${PREFIX}upload" "$IMAGE" -e INSTALL_DEMO_DATA=true \
    -e ENABLE_SUITECRM_INTEGRATION=true -e "SUITECRM_URL=http://$CRM:8080" -e "SUITECRM_LINK_CLIENT_SECRET=$LINK_SECRET" "$@"
}
# OLD_KIT: the variables an older Customer Kit manifest gives LimeSurvey besides those: SuiteCRM's admin and its
# password, and SuiteCRM's database settings and password.
OLD_KIT=(-e SUITECRM_ADMIN_USER=crm_admin -e "SUITECRM_ADMIN_PASSWORD=$CRM_PW" -e "SUITECRM_DB_HOST=$DB" -e SUITECRM_DB_PORT=3306
  -e SUITECRM_DB_NAME=suitecrm -e SUITECRM_DB_USER=suitecrm -e "SUITECRM_DB_PASSWORD=$CRM_DB_PW")
# setting KEY: the stored value of one of the plugin's own settings.
setting() { ls_sql "$DB" "SELECT value FROM lime_plugin_settings WHERE \`key\` = '$1' AND model IS NULL AND plugin_id = (SELECT id FROM lime_plugins WHERE name = 'SuiteCRMIntegration')"; }
plugin_active() { ls_sql "$DB" "SELECT active FROM lime_plugins WHERE name = 'SuiteCRMIntegration'"; }
stub_log() { docker exec "$CRM" cat /tmp/stub-requests.jsonl 2>/dev/null; }
# stub_count [TEXT]: how many requests the stand-in recorded, or how many of them hold TEXT.
stub_count() { stub_log | grep -cF -- "${1:-\"method\"}"; }
# tokens_given, tokens_open: how many tokens the stand-in gave, and how many of them are not signed out. A token is
# signed out when the request that got it ends, after its answer is written, so tokens_open waits up to 10 s for 0.
tokens_given() { docker exec "$CRM" sh -c 'cat /tmp/stub-tokens-given 2>/dev/null | grep -c .'; }
tokens_open() {
  local n i
  for i in $(seq 1 20); do
    n="$(docker exec "$CRM" php -r '$g = @file("/tmp/stub-tokens-given", FILE_IGNORE_NEW_LINES) ?: [];
      $o = @file("/tmp/stub-tokens-out", FILE_IGNORE_NEW_LINES) ?: []; echo count(array_diff($g, $o)), "\n";' 2>&1)"
    [ "$n" = 0 ] && break
    sleep 0.5
  done
  echo "$n"
}
# stub_mode MODE: how the stand-in answers a sign-in from now on (user-off, error, fields-error; nothing for normal).
stub_mode() { docker exec "$CRM" sh -c "printf '%s' '$1' > /tmp/stub-mode"; }

echo
echo "The start"
start_app
ls_watch_ps "$A" "$WORK/ps-start" &
rc=0; ls_wait_apache "$A" 300 || rc=$?
touch "$WORK/ps-start.stop"; wait
if [ "$rc" -ne 0 ]; then
  fail "LimeSurvey starts with the plugin"
  docker logs --tail 25 "$A" 2>&1 | sed 's/^/       | /'
  echo; printf '%sLimeSurvey plugin checks failed.%s\n' "$RED" "$RESET"; exit 1
fi
pass "LimeSurvey starts with the plugin"
whole_log "$A"; log="$DOCKER_LOG"
assert_eq "the plugin is registered, switched on, at config.xml's version" \
  "1 $(sed -n 's:.*<version>\([0-9][0-9.]*\)</version>.*:\1:p' "$PLUGIN_DIR/config.xml" | head -n 1)" \
  "$(ls_sql "$DB" "SELECT CONCAT(active, ' ', version) FROM lime_plugins WHERE name = 'SuiteCRMIntegration'")"
assert_contains "its address is SUITECRM_URL" "$(setting suitecrm_url)" "$CRM:8080"
assert_eq "its link client ID is the fixed one of the client SuiteCRM's start makes" "\"$LINK_ID\"" "$(setting oauth_cc_client_id)"
stored="$(setting oauth_cc_client_secret)"
if [ "${#stored}" -gt 40 ]; then pass "the link's client secret is stored"; else fail "the link's client secret is stored"; fi
assert_eq "and not in clear text" "0" "$(ls_secrets_in "$stored")"
assert_eq "no SuiteCRM admin or database setting is stored" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_plugin_settings WHERE plugin_id = (SELECT id FROM lime_plugins WHERE name = 'SuiteCRMIntegration') AND (\`key\` LIKE 'suitecrm\\_admin\\_%' OR \`key\` LIKE 'suitecrm\\_db\\_%')")"
assert_eq "debug mode is off" '"0"' "$(setting debug_mode)"
assert_eq "no command line held a password during the start" "0" "$(ls_secrets_in "$(cat "$WORK/ps-start")")"
assert_eq "the log holds no password" "0" "$(ls_secrets_in "$log")"
SID="$(ls_sql "$DB" "SELECT sid FROM lime_surveys LIMIT 1")"
assert_eq "the demo survey has one survey_enabled setting, and it says on" '"1"' \
  "$(ls_sql "$DB" "SELECT value FROM lime_plugin_settings WHERE \`key\` = 'survey_enabled' AND model = 'Survey' AND model_id = '$SID'")"
assert_eq "the start made no call to SuiteCRM (LimeSurvey starts whether or not SuiteCRM is up)" "0" "$(stub_log | grep -c .)"
# mapping_rows attributes|table [SURVEY]: the demo survey's mappings (or SURVEY's), one "<question id> <module>.<field>
# <rule or ->" per line, as its questions carry them (the attribute suitecrm_mappings_json, where a sync reads them) or
# as the plugin's own table holds them.
mapping_rows() {
  local sid="${2:-$SID}"
  if [ "$1" = attributes ]; then
    ls_sql "$DB" "SELECT qa.qid, CONCAT(jt.module, '.', jt.field), IFNULL(NULLIF(jt.rule, ''), '-')
      FROM lime_question_attributes qa JOIN lime_questions q ON q.qid = qa.qid,
        JSON_TABLE(qa.value, '\$[*]' COLUMNS (module VARCHAR(100) PATH '\$.module', field VARCHAR(100) PATH '\$.field',
          rule VARCHAR(100) PATH '\$.transformRule')) jt
      WHERE q.sid = $sid AND q.parent_qid = 0 AND qa.attribute = 'suitecrm_mappings_json' ORDER BY 1, 2"
  else
    ls_sql "$DB" "SELECT question_id, CONCAT(crm_module, '.', crm_field_name), IFNULL(NULLIF(transform_rule, ''), '-')
      FROM lime_survey_crm_mappings WHERE survey_id = $sid ORDER BY 1, 2"
  fi | tr '\t' ' '
}
demo_rows="$(mapping_rows table)"
if [ -n "$demo_rows" ] && [ "$demo_rows" = "$(mapping_rows attributes)" ]; then
  pass "the plugin's own table holds the demo survey's $(grep -c . <<< "$demo_rows") mappings, the same ones its questions carry"
else
  fail "the plugin's own table holds the demo survey's mappings, the same ones its questions carry"
  printf '       table:      %s\n       attributes: %s\n' "$(xargs <<< "$demo_rows")" "$(mapping_rows attributes | xargs)"
fi
assert_eq "the table holds no other rows" "$(grep -c . <<< "$demo_rows")" "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_mappings")"

# --- signing in over HTTP -----------------------------------------------------------------------------------------
cat > "$WORK/clv-web.sh" <<'SH'
#!/bin/bash
# clv-web.sh login USER JAR   signs in to LimeSurvey's admin (the password is in T_PASS)
# clv-web.sh get JAR PATH     GET with the session; prints the HTTP status, the body goes to /tmp/clv-web.body
# clv-web.sh post JAR PATH k=v...  POST with the session and its CSRF token; prints the HTTP status
# clv-web.sh postnotoken JAR PATH k=v...  the same POST without the token
B=http://127.0.0.1:8080
H=(-H 'Host: localhost')
case "$1" in
  login)
    curl -s "${H[@]}" -c "$3" -b "$3" -o /tmp/clv-web.body "$B/index.php/admin/authentication/sa/login"
    tok="$(grep -o '<input[^>]*name="YII_CSRF_TOKEN"[^>]*>' /tmp/clv-web.body | head -n 1 | sed -E 's/.*value="([^"]*)".*/\1/')"
    curl -s "${H[@]}" -c "$3" -b "$3" -o /dev/null --data-urlencode "YII_CSRF_TOKEN=$tok" --data-urlencode authMethod=Authdb \
      --data-urlencode "user=$2" --data-urlencode "password=$T_PASS" --data-urlencode loginlang=default \
      --data-urlencode action=login --data-urlencode login_submit=login "$B/index.php/admin/authentication/sa/login"
    ;;
  get) curl -s "${H[@]}" -c "$2" -b "$2" -o /tmp/clv-web.body -w '%{http_code}' "$B$3" ;;
  post)
    jar="$2"; path="$3"; shift 3
    # The token is kept in the session and printed into every admin page as a hidden field.
    curl -s "${H[@]}" -c "$jar" -b "$jar" -o /tmp/clv-web.body "$B/index.php/admin/pluginmanager/sa/index"
    tok="$(grep -o '<input[^>]*name="YII_CSRF_TOKEN"[^>]*>' /tmp/clv-web.body | head -n 1 | sed -E 's/.*value="([^"]*)".*/\1/')"
    if [ -z "$tok" ]; then
      # An account that may not open the plugin manager finds the token on its dashboard.
      curl -s "${H[@]}" -c "$jar" -b "$jar" -o /tmp/clv-web.body "$B/index.php/dashboard/view"
      tok="$(grep -o '<input[^>]*name="YII_CSRF_TOKEN"[^>]*>' /tmp/clv-web.body | head -n 1 | sed -E 's/.*value="([^"]*)".*/\1/')"
    fi
    args=(--data-urlencode "YII_CSRF_TOKEN=$tok")
    for kv in "$@"; do args+=(--data-urlencode "$kv"); done
    curl -s "${H[@]}" -c "$jar" -b "$jar" -o /tmp/clv-web.body -w '%{http_code}' "${args[@]}" "$B$path"
    ;;
  postnotoken)
    jar="$2"; path="$3"; shift 3
    args=(--data-urlencode "clv=1")
    for kv in "$@"; do args+=(--data-urlencode "$kv"); done
    curl -s "${H[@]}" -c "$jar" -b "$jar" -o /tmp/clv-web.body -w '%{http_code}' "${args[@]}" "$B$path"
    ;;
esac
SH
chmod 755 "$WORK/clv-web.sh"
# The helper goes into the LimeSurvey container, again after each new container.
install_web() { docker cp "$WORK/clv-web.sh" "$A:/tmp/clv-web.sh" >/dev/null; }
install_web
web() { docker exec -e "T_PASS=${T_PASS:-}" "$A" /tmp/clv-web.sh "$@"; }
body() { docker exec "$A" cat /tmp/clv-web.body 2>/dev/null; }
direct() { printf '/index.php/plugins/direct?plugin=SuiteCRMIntegration&function=%s&surveyId=%s&questionId=%s&module=Leads' "$1" "$2" "$3"; }
QID="$(ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SID AND title = 'firstName' AND parent_qid = 0")"
PLUGIN_ID="$(ls_sql "$DB" "SELECT id FROM lime_plugins WHERE name = 'SuiteCRMIntegration'")"
T_PASS="$LS_ADMIN_PW" web login "$LS_ADMIN_USER" /tmp/admin.jar

echo
echo "LimeSurvey 7's plugin manager accepts the plugin"
ls_sql "$DB" "UPDATE lime_plugins SET active = 0 WHERE name = 'SuiteCRMIntegration'" >/dev/null
web post /tmp/admin.jar /index.php/admin/pluginmanager/sa/activate "pluginId=$PLUGIN_ID" >/dev/null
assert_eq "an admin can switch it on in the browser" "1" "$(plugin_active)"

echo
echo "A start never changes whether the plugin is on"
ls_sql "$DB" "UPDATE lime_plugins SET active = 0 WHERE name = 'SuiteCRMIntegration'" >/dev/null
LINK_SECRET_2="link-secret-2-9c0a51e7d3"
LS_EXTRA_SECRETS+=("$LINK_SECRET_2")
secret_before="$(setting oauth_cc_client_secret)"
start_app -e "SUITECRM_LINK_CLIENT_SECRET=$LINK_SECRET_2"
rc=0; ls_wait_apache "$A" 300 || rc=$?
assert_eq "LimeSurvey starts again" "0" "$rc"
assert_eq "the plugin an admin switched off is still off" "0" "$(plugin_active)"
whole_log "$A"
assert_contains "the log says it stays off" "$DOCKER_LOG" "It stays off"
secret_2="$(setting oauth_cc_client_secret)"
if [ -n "$secret_2" ] && [ "$secret_2" != "$secret_before" ] && [ "$(ls_secrets_in "$secret_2")" = 0 ]; then
  pass "while its settings follow the environment (a new link secret, stored encrypted)"
else fail "while its settings follow the environment (a new link secret, stored encrypted)"; fi
assert_eq "the demo survey was not imported a second time" "1" "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_surveys")"
ls_sql "$DB" "UPDATE lime_plugins SET active = 1 WHERE name = 'SuiteCRMIntegration'" >/dev/null
start_app
rc=0; ls_wait_apache "$A" 300 || rc=$?
secret_3="$(setting oauth_cc_client_secret)"
if [ "$rc" = 0 ] && [ -n "$secret_3" ] && [ "$secret_3" != "$secret_2" ]; then pass "and with the first secret back, LimeSurvey starts and stores it"; else
  fail "and with the first secret back, LimeSurvey starts and stores it"; fi
install_web
T_PASS="$LS_ADMIN_PW" web login "$LS_ADMIN_USER" /tmp/admin.jar

# The test's own console commands, in the LimeSurvey container (again after each new container).
cat > "$WORK/ClvtestCommand.php" <<'PHP'
<?php
class ClvtestCommand extends CConsoleCommand
{
    public function actionUser($name)
    {
        $uid = User::insertUser($name, getenv('T_PASS'), $name, 1, $name . '@example.invalid');
        if (!is_numeric($uid)) { echo "could not make $name\n"; return 1; }
        Permission::model()->setGlobalPermission($uid, 'auth_db', ['read_p']);
        echo $uid, "\n";
        return 0;
    }

    private function plugin()
    {
        $row = Plugin::model()->findByAttributes(['name' => 'SuiteCRMIntegration']);
        return App()->getPluginManager()->loadPlugin('SuiteCRMIntegration', $row->id);
    }

    // Whether the plugin reads back the value in T_EXPECT for one of its settings. The value is never printed.
    public function actionReads($key)
    {
        echo $this->plugin()->getSetting($key) === getenv('T_EXPECT') ? "same\n" : "different\n";
        return 0;
    }

    // Whether the page that clv-web.sh fetched last holds the link's client secret. It is never printed.
    public function actionSecretinpage()
    {
        $secret = (string) $this->plugin()->getSetting('oauth_cc_client_secret');
        $page = (string) file_get_contents('/tmp/clv-web.body');
        echo $secret === '' ? "no secret stored\n" : (strpos($page, $secret) !== false ? "in the page\n" : "not in the page\n");
        return 0;
    }

    // Whether the text on stdin holds the link's client secret. Nothing of either is printed.
    public function actionSecretin()
    {
        $secret = (string) $this->plugin()->getSetting('oauth_cc_client_secret');
        $text = (string) stream_get_contents(STDIN);
        echo $secret === '' ? "no secret stored\n" : (strpos($text, $secret) !== false ? "in the text\n" : "not in the text\n");
        return 0;
    }

    // The API client's own checks, with the stand-in as SuiteCRM (T_URL): a module that is not on the plugin's list,
    // a module with a path in it, and an attribute that is not a field name.
    public function actionClient()
    {
        $this->plugin();
        $client = new SuiteCRMApiClient(['baseUrl' => getenv('T_URL'), 'clientId' => 'x', 'clientSecret' => 'x']);
        $tries = [['fields', 'Users', []], ['record', 'Users', ['user_name' => 'x']],
            ['record', 'Leads/../Users', ['last_name' => 'x']], ['record', 'Leads', ['last_name) x' => 'x']]];
        $out = [];
        foreach ($tries as [$what, $module, $attributes]) {
            try {
                $what === 'fields' ? $client->getModuleFields($module) : $client->createRecord($module, $attributes);
                $out[] = 'sent';
            } catch (Exception $e) {
                $out[] = 'refused';
            }
        }
        echo implode(' ', $out), "\n";
        return 0;
    }

    // A value that is not UTF-8, sent with the plugin's own client and settings: the record fails with the
    // encoder's reason, and no request goes with an empty body.
    public function actionClientUtf8()
    {
        $plugin = $this->plugin();
        $make = new ReflectionMethod($plugin, 'getApiClient');
        $make->setAccessible(true);
        try {
            $make->invoke($plugin)->createRecord('Leads', ['last_name' => "Ab\xC3\x28"]);
            echo "sent\n";
        } catch (Exception $e) {
            echo strpos($e->getMessage(), 'The record could not be sent to SuiteCRM: ') === 0 ? "the encoder's reason\n" : "another reason\n";
        }
        return 0;
    }

    // The plugin's plan of survey SID (surveyPlan(), D503-934) as JSON on one line; with T_QID and T_ROWS, those rows
    // (JSON, as crm-link.sh map would store them) in place of that question's.
    public function actionPlan($sid)
    {
        try {
            $qid = (int) getenv('T_QID');
            $proposed = $qid > 0 ? [$qid => (string) getenv('T_ROWS')] : [];
            echo json_encode($this->plugin()->surveyPlan((int) $sid, $proposed), JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES), "\n";
        } catch (Throwable $e) {
            echo get_class($e), ': ', str_replace("\n", ' ', $e->getMessage()), ' at ', basename($e->getFile()), ':', $e->getLine(), "\n";
        }
        return 0;
    }

    // The lines the sync reads of one stored value of a question, in a response started in T_LANG.
    public function actionReadas($sid)
    {
        try {
            $survey = Survey::model()->findByPk((int) $sid);
            $row = [(string) getenv('T_COLUMN') => (string) getenv('T_CODE'), 'startlanguage' => (string) getenv('T_LANG')];
            $answers = $this->plugin()->answersOfRow((int) $sid, $survey, $row);
            echo json_encode(array_column($answers, 'lines')) === '[]' ? 'read: nothing' : 'read: ' . implode('; ', array_merge(...array_column($answers, 'lines'))), "\n";
        } catch (Throwable $e) {
            echo get_class($e), ': ', str_replace("\n", ' ', $e->getMessage()), ' at ', basename($e->getFile()), ':', $e->getLine(), "\n";
        }
        return 0;
    }

    // Two checks on a stored response, as the plan reads rows: "union" compares answersOfRow() on the whole row with the
    // union of it on each question's own columns, the rest empty (how surveyPlan() makes its answer sets); "codes"
    // compares responseByCodes() of the row with LimeSurvey's getResponse() by codes, which the sync read before.
    public function actionRowchecks($sid, $rid)
    {
        try {
            $plugin = $this->plugin();
            $survey = Survey::model()->findByPk((int) $sid);
            $values = SurveyDynamic::model((int) $sid)->findByPk((int) $rid)->attributes;
            Yii::app()->loadHelper('common');
            $fieldmap = createFieldMap($survey, 'full', null, false, $values['startlanguage']);
            $whole = $plugin->answersOfRow((int) $sid, $survey, $values);
            $empty = array_fill_keys(array_keys($fieldmap), null);
            $empty['startlanguage'] = $values['startlanguage'];
            $byQuestion = [];
            foreach ($fieldmap as $name => $field) {
                if (!empty($field['qid'])) {
                    $byQuestion[(int) $field['qid']][$name] = $values[$name] ?? null;
                }
            }
            $union = [];
            foreach ($byQuestion as $qid => $columns) {
                $one = $plugin->answersOfRow((int) $sid, $survey, $columns + $empty);
                if (isset($one[$qid])) {
                    $union[$qid] = $one[$qid];
                }
            }
            ksort($whole);
            ksort($union);
            $api = Closure::bind(function () { return $this->pluginManager->getAPI(); }, $plugin, get_class($plugin))();
            $coded = $api->getResponse((int) $sid, (int) $rid);
            $mine = SuiteCRMDataTransformer::responseByCodes($fieldmap, $values);
            echo 'union ', json_encode($whole) === json_encode($union) ? 'same' : 'different', ' (', count($whole), ' answers), codes ',
                json_encode($coded) === json_encode($mine) ? 'same' : 'different', "\n";
        } catch (Throwable $e) {
            echo get_class($e), ': ', str_replace("\n", ' ', $e->getMessage()), ' at ', basename($e->getFile()), ':', $e->getLine(), "\n";
        }
        return 0;
    }

    // What the sync reads of each question's swept rows (rawSamples() through answersOfRow()), as kinds, by question
    // code: main (one value), ticked (a multiple choice's options), rows (an array's), ranked ("Rank n: item"), typed
    // (a line with a typed sample), spaces (a line of spaces only), empty (an answer with nothing), none (no answer).
    public function actionShapes($sid)
    {
        try {
            $plugin = $this->plugin();
            $survey = Survey::model()->findByPk((int) $sid);
            Yii::app()->loadHelper('common');
            $language = (string) $survey->language;
            $fieldmap = createFieldMap($survey, 'full', null, false, $language);
            $codes = [];
            foreach ($fieldmap as $f) {
                if ((int) ($f['qid'] ?? 0) > 0) {
                    $codes[(int) $f['qid']] = (string) $f['title'];
                }
            }
            $out = [];
            foreach ($codes as $qid => $code) {
                $kinds = [];
                foreach ($plugin->sweptAnswers((int) $sid, $survey, $fieldmap, $qid, $language) as [$row, $answers]) {
                    $answer = $answers[$qid] ?? null;
                    if ($answer === null) {
                        $kinds['none'] = 1;
                        continue;
                    }
                    $raw = $answer['raw'];
                    if (is_array($raw)) {
                        $kinds['ticked'] = 1;
                    } elseif ($raw !== null && $raw !== '') {
                        $kinds['main'] = 1;
                    } elseif ($answer['lines'] !== []) {
                        $kinds['rows'] = 1;
                    } else {
                        $kinds['empty'] = 1;
                    }
                    foreach ($answer['lines'] as $line) {
                        if (strpos($line, 'Rank ') === 0) {
                            $kinds['ranked'] = 1;
                        }
                        if (preg_match('/(^|: )Ann Lee$/', $line)) {
                            $kinds['typed'] = 1;
                        }
                        if ($line !== '' && trim(preg_replace('/^.*: /', '', $line)) === '') {
                            $kinds['spaces'] = 1;
                        }
                    }
                }
                ksort($kinds);
                $out[] = $code . ': ' . implode(' ', array_keys($kinds));
            }
            echo implode('; ', $out), "\n";
        } catch (Throwable $e) {
            echo get_class($e), ': ', str_replace("\n", ' ', $e->getMessage()), ' at ', basename($e->getFile()), ':', $e->getLine(), "\n";
        }
        return 0;
    }

    // What an image before 5.0.3 left in the plugin's settings: SuiteCRM's admin and its password, and SuiteCRM's
    // database settings and password, the passwords through the plugin (encrypted, as 5.0.2's start stored them) and
    // the database password once more in clear text, as the image before that wrote it; and 5.0.2's own OAuth2
    // client. The values come from T_ADMIN_PW and T_DB_PW.
    public function actionPlantold()
    {
        $plugin = $this->plugin();
        $row = Plugin::model()->findByAttributes(['name' => 'SuiteCRMIntegration']);
        foreach (['suitecrm_admin_user' => 'crm_admin', 'suitecrm_admin_password' => getenv('T_ADMIN_PW'),
            'suitecrm_db_host' => 'suitecrm-mariadb', 'suitecrm_db_port' => '3306', 'suitecrm_db_name' => 'suitecrm',
            'suitecrm_db_user' => 'suitecrm', 'oauth_client_id' => 'c0ffee00-0000-4000-8000-000000000502',
            'oauth_client_secret' => 'old-client-secret-502', 'oauth_initialized' => '1'] as $key => $value) {
            $plugin->setSetting($key, $value);
        }
        $setting = new PluginSetting();
        $setting->plugin_id = $row->id;
        $setting->key = 'suitecrm_db_password';
        $setting->value = json_encode((string) getenv('T_DB_PW'));
        $setting->save();
        echo "planted\n";
        return 0;
    }

    // How many of the plugin's own settings rows hold one of the lines of T_SECRETS in any form: as stored, decoded
    // from base64, decrypted with security.php's keys, or decrypted after a JSON decode. Nothing is printed but the
    // count and the rows' keys.
    public function actionNoold()
    {
        $secrets = array_filter(explode("\n", (string) getenv('T_SECRETS')));
        $row = Plugin::model()->findByAttributes(['name' => 'SuiteCRMIntegration']);
        $found = [];
        foreach (PluginSetting::model()->findAllByAttributes(['plugin_id' => $row->id]) as $setting) {
            $value = (string) $setting->value;
            $forms = [$value, (string) base64_decode($value, false)];
            foreach ([$value, json_decode($value, true)] as $cipher) {
                if (is_string($cipher) && $cipher !== '') {
                    try {
                        $forms[] = (string) LSActiveRecord::decryptSingle($cipher);
                    } catch (Throwable $e) {
                    }
                }
            }
            $decoded = [];
            foreach ($forms as $form) {
                $decoded[] = (string) base64_decode($form, false);
            }
            foreach (array_merge($forms, $decoded) as $form) {
                foreach ($secrets as $secret) {
                    if (strpos($form, $secret) !== false) {
                        $found[$setting->key] = true;
                    }
                }
            }
        }
        echo count($found), $found ? ' ' . implode(' ', array_keys($found)) : '', "\n";
        return 0;
    }

    // The plugin's own rule for encrypted questions (D503-151), for question --qid: "yes" or "no", then whether the
    // refusal line is the plugin's constant, with the question code for %s.
    public function actionEncrypted($qid)
    {
        $this->plugin();
        $line = defined('SuiteCRMIntegration::ENCRYPTED_QUESTION_REFUSAL')
            ? sprintf(SuiteCRMIntegration::ENCRYPTED_QUESTION_REFUSAL, 'email') : 'no constant';
        $answer = method_exists('SuiteCRMIntegration', 'isQuestionEncrypted')
            ? (SuiteCRMIntegration::isQuestionEncrypted((int) $qid) ? 'yes' : 'no') : 'no method';
        echo $answer, ' | ', $line, "\n";
        return 0;
    }

    // What the AI Assistant's ls-crm.php does: the plugin's own client reads a field list from SuiteCRM, then the
    // script calls signOutOfSuiteCRM() at its end. The handler the plugin attached to the request's end is taken off
    // first, so only the script's own call can sign the token out.
    public function actionSignout()
    {
        $plugin = $this->plugin();
        $make = new ReflectionMethod($plugin, 'getApiClient');
        $make->setAccessible(true);
        $fields = count($make->invoke($plugin)->getModuleFields('Leads'));
        Yii::app()->detachEventHandler('onEndRequest', [$plugin, 'signOutOfSuiteCRM']);
        if (method_exists($plugin, 'signOutOfSuiteCRM')) {
            $plugin->signOutOfSuiteCRM();
        }
        echo $fields > 0 ? "read the field list\n" : "no field list\n";
        return 0;
    }
}
PHP
chmod 644 "$WORK/ClvtestCommand.php"
install_clvtest() { docker exec "$A" mkdir -p /tmp/clv-cmd && docker cp "$WORK/ClvtestCommand.php" "$A:/tmp/clv-cmd/ClvtestCommand.php" >/dev/null; }
install_clvtest
# clvtest ACTION [docker exec options...]: one of the test's own console commands, as www-data.
clvtest() {
  local action="$1"
  shift
  docker exec -u www-data -e YII_CONSOLE_COMMANDS=/tmp/clv-cmd "$@" "$A" sh -c "cd /var/www/html && php application/commands/console.php clvtest $action" 2>&1 | tail -n 1
}
# clvfirst ACTION [docker exec options...]: as clvtest, but the first line that is a result or an error, not the last.
clvfirst() {
  local action="$1"
  shift
  docker exec -u www-data -e YII_CONSOLE_COMMANDS=/tmp/clv-cmd "$@" "$A" sh -c "cd /var/www/html && php application/commands/console.php clvtest $action" 2>&1 \
    | awk '/^(\{|union |[a-z]+: |[A-Za-z]*(Exception|Error)|PHP |exception )/ && !n { print; n = 1 } END { if (!n) print "no result line" }'
}
echo
echo "An older image's SuiteCRM settings go at the start"
# An image before 5.0.3 stored SuiteCRM's admin and its password, and SuiteCRM's database settings and password, in
# the plugin's settings, and an older Customer Kit manifest still gives LimeSurvey those variables. One start of this
# image removes the rows and stores none of them again (design-kit section 3).
assert_eq "an older image's rows are planted" "planted" "$(clvtest plantold -e "T_ADMIN_PW=$CRM_PW" -e "T_DB_PW=$CRM_DB_PW")"
old_client="$(ls_sql "$DB" "SELECT CONCAT(\`key\`, '=', value) FROM lime_plugin_settings WHERE plugin_id = $PLUGIN_ID AND model IS NULL AND \`key\` IN ('oauth_client_id', 'oauth_client_secret', 'oauth_initialized') ORDER BY \`key\`" | xargs)"
assert_eq "and the check below finds both passwords in them" "2" \
  "$(clvtest noold -e "T_SECRETS=$CRM_PW"$'\n'"$CRM_DB_PW" | cut -d' ' -f1)"
start_app "${OLD_KIT[@]}"
ls_watch_ps "$A" "$WORK/ps-old" &
rc=0; ls_wait_apache "$A" 300 || rc=$?
touch "$WORK/ps-old.stop"; wait
assert_eq "LimeSurvey starts with an older kit manifest's variables" "0" "$rc"
install_web
install_clvtest
assert_eq "after the start no row of the plugin's settings holds the admin's or the database's password, as stored, decoded from base64 or decrypted" \
  "0" "$(clvtest noold -e "T_SECRETS=$CRM_PW"$'\n'"$CRM_DB_PW")"
assert_eq "the seven settings of SuiteCRM's admin and database are gone" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_plugin_settings WHERE plugin_id = $PLUGIN_ID AND \`key\` IN ('suitecrm_admin_user', 'suitecrm_admin_password', 'suitecrm_db_host', 'suitecrm_db_port', 'suitecrm_db_name', 'suitecrm_db_user', 'suitecrm_db_password')")"
assert_eq "and no table of LimeSurvey's holds either password in clear text" "0" \
  "$(docker exec -e "MYSQL_PWD=$LS_DB_ROOT_PW" "$DB" mariadb-dump -u root --skip-extended-insert limesurvey 2>&1 | grep -c -F -e "$CRM_PW" -e "$CRM_DB_PW")"
assert_eq "5.0.2's own OAuth2 client settings are as they were, for the way back" "$old_client" \
  "$(ls_sql "$DB" "SELECT CONCAT(\`key\`, '=', value) FROM lime_plugin_settings WHERE plugin_id = $PLUGIN_ID AND model IS NULL AND \`key\` IN ('oauth_client_id', 'oauth_client_secret', 'oauth_initialized') ORDER BY \`key\`" | xargs)"
whole_log "$A"; old_log="$DOCKER_LOG"
assert_contains "the start's log names the settings it removed" "$old_log" \
  "settings removed: suitecrm_admin_user suitecrm_admin_password suitecrm_db_host suitecrm_db_port suitecrm_db_name suitecrm_db_user suitecrm_db_password"
assert_eq "and holds no password, and no command line held one during the start" "0 0" \
  "$(ls_secrets_in "$old_log") $(ls_secrets_in "$(cat "$WORK/ps-old")")"
assert_eq "the link's client is still the one SuiteCRM's start makes, and the plugin reads its secret back" "\"$LINK_ID\" same" \
  "$(setting oauth_cc_client_id) $(clvtest 'reads --key=oauth_cc_client_secret' -e "T_EXPECT=$LINK_SECRET")"
start_app
rc=0; ls_wait_apache "$A" 300 || rc=$?
whole_log "$A"
assert_eq "the next start, with the new manifest's variables, removes nothing more" "0 0" \
  "$rc $(grep -c 'settings removed' <<< "$DOCKER_LOG")"
install_web
install_clvtest
T_PASS="$LS_ADMIN_PW" web login "$LS_ADMIN_USER" /tmp/admin.jar

echo
echo "Who the AJAX endpoints answer"
# Five more accounts: one with no rights at all, one that may read the demo survey's settings, one that may change
# its content, one that may change its settings and not its content, and one that may read the global settings.
mkuser() { docker exec -u www-data -e "T_PASS=$USER_PW" -e YII_CONSOLE_COMMANDS=/tmp/clv-cmd "$A" sh -c "cd /var/www/html && php application/commands/console.php clvtest user --name=$1" 2>&1 | tail -n 1; }
NOBODY_UID="$(mkuser clv_nobody)"
READER_UID="$(mkuser clv_reader)"
EDITOR_UID="$(mkuser clv_editor)"
SETTER_UID="$(mkuser clv_setter)"
SETTINGS_UID="$(mkuser clv_settings)"
# grant ENTITY ENTITY_ID UID PERMISSION [UPDATE]: the right to read, and with UPDATE=1 to change.
grant() {
  ls_sql "$DB" "INSERT INTO lime_permissions (entity, entity_id, uid, permission, create_p, read_p, update_p, delete_p, import_p, export_p)
    VALUES ('$1', $2, ${3:-0}, '$4', 0, 1, ${5:-0}, 0, 0, 0)" >/dev/null
}
grant survey "$SID" "$READER_UID" surveysettings
grant survey "$SID" "$EDITOR_UID" surveycontent 1
grant survey "$SID" "$SETTER_UID" surveysettings 1
grant global 0 "$SETTINGS_UID" settings
T_PASS="$USER_PW" web login clv_nobody /tmp/nobody.jar
T_PASS="$USER_PW" web login clv_reader /tmp/reader.jar
T_PASS="$USER_PW" web login clv_editor /tmp/editor.jar
T_PASS="$USER_PW" web login clv_setter /tmp/setter.jar
T_PASS="$USER_PW" web login clv_settings /tmp/settings.jar

# Until here nobody with the global "settings: update" right has called the plugin: it has not signed in to SuiteCRM,
# and the field cache is empty.
code="$(web get /tmp/reader.jar "$(direct actionGetAllFields "$SID" "$QID")")"
assert_eq "an account with rights on one survey gets an answer for the editor's field lists" "200" "$code"
assert_eq "and that call sends nothing to SuiteCRM" "0" "$(stub_count)"
assert_eq "and changes none of the settings of an older image's OAuth2 setup (planted above)" "$old_client" \
  "$(ls_sql "$DB" "SELECT CONCAT(\`key\`, '=', value) FROM lime_plugin_settings WHERE plugin_id = $PLUGIN_ID AND model IS NULL AND \`key\` IN ('oauth_client_id', 'oauth_client_secret', 'oauth_initialized') ORDER BY \`key\`" | xargs)"
# The two endpoints that change something and the status check take POST only, so the main admin posts those.
post_only() { case "$1" in actionRefreshCache | actionTestConnection | actionCheckStatus) return 0 ;; esac; return 1; }
anon_bad=""; nobody_bad=""; admin_bad=""
for f in "${ENDPOINTS[@]}"; do
  code="$(ls_http "$A" "$(direct "$f" "$SID" "$QID")" -H 'Host: localhost')"
  [ "$code" = 401 ] || anon_bad="$anon_bad $f=$code"
  code="$(web get /tmp/nobody.jar "$(direct "$f" "$SID" "$QID")")"
  [ "$code" = 403 ] || nobody_bad="$nobody_bad $f=$code"
  if post_only "$f"; then
    code="$(web post /tmp/admin.jar "$(direct "$f" "$SID" "$QID")")"
  else
    code="$(web get /tmp/admin.jar "$(direct "$f" "$SID" "$QID")")"
  fi
  case "$code" in 401 | 403 | 405 | 000) admin_bad="$admin_bad $f=$code" ;; esac
done
assert_eq "each of the ${#ENDPOINTS[@]} endpoints answers 401 to a caller who is not signed in" "" "$anon_bad"
assert_contains "and says why, as JSON" "$(docker exec "$A" curl -s -H 'Host: localhost' "http://127.0.0.1:8080$(direct actionGetSyncLogs "$SID" "$QID")")" '{"error":"Sign in'
assert_eq "each answers 403 to a signed-in account with no rights" "" "$nobody_bad"
assert_eq "the main admin gets through to each" "" "$admin_bad"
assert_eq "the main admin reads the sync log and the status" "200 200" \
  "$(web get /tmp/admin.jar "$(direct actionGetSyncLogs "$SID" "$QID")") $(web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")")"
got=""
for f in actionGetMappings actionGetAllFields actionGetTransformRules actionGetSyncLogs actionCheckStatus actionRefreshCache actionTestConnection; do
  got="$got $f=$(web get /tmp/reader.jar "$(direct "$f" "$SID" "$QID")")"
done
assert_eq "an account that may read the survey's settings reads its mappings and the editor's lists, and nothing else" \
  " actionGetMappings=200 actionGetAllFields=200 actionGetTransformRules=200 actionGetSyncLogs=403 actionCheckStatus=403 actionRefreshCache=403 actionTestConnection=403" "$got"
assert_eq "the same account gets 403 for a question of a survey it has no rights on" "403" \
  "$(web get /tmp/reader.jar "$(direct actionGetMappings 0 999999)")"
assert_eq "a function that is not an endpoint is refused" "400" "$(web get /tmp/admin.jar "$(direct getSetting "$SID" "$QID")")"
# linkStatus() and signOutOfSuiteCRM() are public for the AI Assistant's skill, which runs in the container, and are no
# address: only $allowedPublicMethods are.
assert_eq "and so are linkStatus and signOutOfSuiteCRM, public as they are" "400 400" \
  "$(web get /tmp/admin.jar "$(direct linkStatus "$SID" "$QID")") $(web get /tmp/admin.jar "$(direct signOutOfSuiteCRM "$SID" "$QID")")"
assert_eq "the status of the connection needs the global \"settings: update\" right: an account that may read the global settings gets 403" \
  "403" "$(web post /tmp/settings.jar "$(direct actionCheckStatus "$SID" "$QID")")"
# The main admin's calls above signed in and filled the field cache. The cache is then made to look a year old: a
# caller with the "settings: update" right would have the plugin read the lists again.
ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '{\"Leads\":{\"cached_at\":1},\"Cases\":{\"cached_at\":1}}' WHERE plugin_id = $PLUGIN_ID AND \`key\` = 'scf_meta'" >/dev/null
before="$(stub_count)"
code="$(web get /tmp/reader.jar "$(direct actionGetAllFields "$SID" "$QID")")"
assert_contains "the account with rights on one survey now gets the field lists, from the cache" "$code $(body)" '200 {"fields":{"Leads":{"first_name"'
assert_eq "however old the cache is, that account's call sends nothing to SuiteCRM" "$before" "$(stub_count)"

echo
echo "The endpoints that change something, and the status check, take POST with the token only"
got=""; got_notoken=""; got_post=""
signins="$(stub_count '"path":"\/Api\/access_token"')"
for f in actionRefreshCache actionTestConnection actionCheckStatus; do
  got="$got $f=$(web get /tmp/admin.jar "$(direct "$f" "$SID" "$QID")")"
  got_notoken="$got_notoken $f=$(web postnotoken /tmp/admin.jar "$(direct "$f" "$SID" "$QID")")"
done
assert_eq "a GET with the main admin's session is refused" \
  " actionRefreshCache=405 actionTestConnection=405 actionCheckStatus=405" "$got"
assert_eq "a POST without the CSRF token is refused, as another site's page would send it" \
  " actionRefreshCache=400 actionTestConnection=400 actionCheckStatus=400" "$got_notoken"
assert_eq "and none of those refused calls made a sign-in to SuiteCRM" "$signins" "$(stub_count '"path":"\/Api\/access_token"')"
for f in actionRefreshCache actionTestConnection actionCheckStatus; do
  got_post="$got_post $f=$(web post /tmp/admin.jar "$(direct "$f" "$SID" "$QID")")"
done
assert_eq "a POST with the token goes through" \
  " actionRefreshCache=200 actionTestConnection=200 actionCheckStatus=200" "$got_post"

echo
echo "A response becomes a lead"
docker exec -i "$A" sh -c 'cat > /tmp/clv-submit.php' <<'PHP'
<?php
// Submits one all-in-one LimeSurvey page over HTTP as a browser would: php clv-submit.php <sid> key=value ...
// T_LANG is the language the respondent starts in (default en), T_DONE the end page's words (default "Thank you").
$sid = $argv[1];
$lang = getenv('T_LANG') ?: 'en';
$done = getenv('T_DONE') ?: 'Thank you';
$base = 'http://127.0.0.1:8080';
$answers = [];
foreach (array_slice($argv, 2) as $kv) { [$k, $v] = explode('=', $kv, 2); $answers[$k] = $v; }
$jar = tempnam('/tmp', 'clvj');
function req($url, $jar, $post = null) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_COOKIEJAR => $jar, CURLOPT_COOKIEFILE => $jar,
        CURLOPT_FOLLOWLOCATION => true, CURLOPT_TIMEOUT => 120, CURLOPT_HTTPHEADER => ['Host: localhost']]);
    if ($post !== null) { curl_setopt($ch, CURLOPT_POST, true); curl_setopt($ch, CURLOPT_POSTFIELDS, $post); }
    return (string) curl_exec($ch);
}
$html = req("$base/index.php/$sid?lang=" . urlencode($lang) . "&newtest=Y", $jar);
preg_match_all('#<input\b[^>]*type=["\']hidden["\'][^>]*>#', $html, $m);
$pairs = [];
foreach ($m[0] as $tag) {
    if (!preg_match('#name=["\']([^"\']*)["\']#', $tag, $n) || array_key_exists($n[1], $answers)) { continue; }
    $v = preg_match('#value=["\']([^"\']*)["\']#', $tag, $vv) ? html_entity_decode($vv[1]) : '';
    // The browser's script marks which questions are shown. Without a script every question counts as shown, and
    // LimeSurvey works out for itself which ones apply.
    if (strpos($n[1], 'relevance') === 0) { $v = '1'; }
    $pairs[] = urlencode($n[1]) . '=' . urlencode($v);
}
foreach ($answers as $k => $v) { $pairs[] = urlencode($k) . '=' . urlencode($v); }
$pairs[] = 'move=movesubmit';
$out = req("$base/index.php/$sid", $jar, implode('&', $pairs));
unlink($jar);
echo stripos(strip_tags($out), $done) !== false ? "submitted\n" : "not submitted\n";
PHP
docker exec -i "$A" sh -c 'cat > /tmp/clv-rpc.php' <<'PHP'
<?php
// php clv-rpc.php <method> <sid>: a RemoteControl call as the admin (LS_USER, LS_PASS).
$url = 'http://127.0.0.1:8080/index.php/admin/remotecontrol';
function call($url, $method, $params) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_POST => true, CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 120,
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Host: localhost'],
        CURLOPT_POSTFIELDS => json_encode(['method' => $method, 'params' => $params, 'id' => 1])]);
    $j = json_decode((string) curl_exec($ch), true);
    return $j['result'] ?? null;
}
$key = call($url, 'get_session_key', [getenv('LS_USER'), getenv('LS_PASS')]);
echo json_encode(call($url, $argv[1], [$key, (int) $argv[2]])), "\n";
call($url, 'release_session_key', [$key]);
PHP
ls_sql "$DB" "INSERT INTO lime_settings_global (stg_name, stg_value) VALUES ('RPCInterface', 'json') ON DUPLICATE KEY UPDATE stg_value = 'json';
  UPDATE lime_surveys SET format = 'A' WHERE sid = $SID" >/dev/null
docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-rpc.php activate_survey "$SID" >/dev/null
qid() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SID AND title = '$1' AND parent_qid = 0"; }
# submit MARKER: a sales inquiry whose answers all carry MARKER.
submit() {
  docker exec "$A" php /tmp/clv-submit.php "$SID" "Q$(qid requestType)=SALES" "Q$(qid firstName)=Zebulon-$1" \
    "Q$(qid lastName)=Quillfeather-$1" "Q$(qid email)=zeb-$1@example.invalid" "Q$(qid productInterest)=CRM" 2>&1
}
# in_logs MARKER: how many log files and log lines of the LimeSurvey container hold MARKER. Session files hold the
# answers of a response in progress and are not logs. 999 when the container's log couldn't be read whole.
in_logs() {
  local n
  docker_log_whole "$A" || { echo 999; return; }
  n="$(grep -c -- "$1" <<< "$DOCKER_LOG")"
  n=$((n + $(docker exec -u root "$A" sh -c "grep -rl -- '$1' /tmp /var/log /var/www/html/tmp/runtime /var/www/html/upload 2>/dev/null | grep -v -e '/sess_' -e '/tmp/clv-' | wc -l")))
  echo "$n"
}
# The question editor's script is for signed-in people only. newQuestionAttributes also runs on a public survey page,
# and the script calls the plugin's endpoints, which answer 401 to anyone not signed in: on the rig on 2026-11-12, two
# respondents' visits sent 14 refused calls. A respondent's page doesn't load it; a signed-in admin's still does.
web get /tmp/respondent.jar "/index.php/$SID?lang=en&newtest=Y" >/dev/null
page="$(body)"
assert_contains "a respondent gets the survey's page" "$page" "$SID"
editor_js() { if grep -q 'question-editor\.js' <<< "$1"; then echo loaded; else echo "not loaded"; fi; }
assert_eq "a respondent's survey page doesn't load the question editor's script" "not loaded" "$(editor_js "$page")"
web get /tmp/admin.jar "/index.php/$SID?lang=en&newtest=Y" >/dev/null
assert_eq "a signed-in admin's page still loads it" "loaded" "$(editor_js "$(body)")"
M1="m1x7731"
assert_eq "a response submitted over HTTP is completed" "submitted" "$(submit "$M1")"
for _ in $(seq 1 20); do grep -q "Zebulon-$M1" < <(stub_log) && break; sleep 1; done
requests="$(stub_log)"
token="$(grep '"path":"\\/Api\\/access_token"' <<< "$requests" | tail -n 1)"
assert_contains "the stand-in got a token request of the grant type client_credentials, with the link's client ID" "$token" '"grant_type":"client_credentials","client_id_ok":true'
assert_contains "and the link's secret, which the plugin read back from its encrypted setting, and no SuiteCRM user name or password" "$token" '"secret_ok":true,"has_password":false'
lead="$(grep '"type":"Leads"' <<< "$requests" | tail -n 1)"
assert_contains "the stand-in got a Leads record with the token it gave" "$lead" '"method":"POST","path":"\/Api\/V8\/module","bearer":true'
assert_contains "with the mapped answers" "$lead" "\"first_name\":\"Zebulon-$M1\",\"last_name\":\"Quillfeather-$M1\",\"email1\":\"zeb-$M1@example.invalid\""
assert_eq "the sync's token is signed out once its request has ended" "0" "$(tokens_open)"
assert_eq "the survey's sync log has the lead, for an admin to read" "success" \
  "$(ls_sql "$DB" "SELECT sync_status FROM lime_survey_crm_sync_log WHERE crm_module = 'Leads' ORDER BY id DESC LIMIT 1")"
assert_eq "no log file and no log line holds an answer" "0" "$(in_logs "$M1")"
assert_eq "the plugin made no log file" "0" \
  "$(docker exec "$A" sh -c 'ls /tmp/suitecrm_integration.log /tmp/suitecrm_api.log /var/www/html/tmp/runtime/suitecrm_integration.log 2>/dev/null | wc -l')"

echo
echo "With debug mode on"
ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '\"1\"' WHERE \`key\` = 'debug_mode' AND model IS NULL AND plugin_id = $PLUGIN_ID" >/dev/null
M2="m2x9054"
assert_eq "a second response is completed" "submitted" "$(submit "$M2")"
for _ in $(seq 1 20); do grep -q "Zebulon-$M2" < <(stub_log) && break; sleep 1; done
assert_contains "and becomes a lead too" "$(stub_log)" "\"first_name\":\"Zebulon-$M2\""
debug_lines="$(docker exec "$A" sh -c 'wc -l < /var/www/html/tmp/runtime/suitecrm_integration.log 2>/dev/null || echo 0')"
if [ "$debug_lines" -ge 5 ]; then pass "the debug log is written, in LimeSurvey's runtime folder ($debug_lines lines)"; else
  fail "the debug log is written, in LimeSurvey's runtime folder ($debug_lines lines)"; fi
assert_eq "it holds no answer, and neither does any other log" "0" "$(in_logs "$M2")"
assert_eq "it holds no password" "0" "$(ls_secrets_in "$(docker exec "$A" cat /var/www/html/tmp/runtime/suitecrm_integration.log 2>/dev/null)")"
assert_eq "the web server does not serve it" "403" "$(ls_http "$A" /tmp/runtime/suitecrm_integration.log -H 'Host: localhost')"
assert_eq "nothing was written to /tmp" "0" "$(docker exec "$A" sh -c 'ls /tmp/suitecrm_integration.log /tmp/suitecrm_api.log 2>/dev/null | wc -l')"
whole_log "$A"
assert_eq "the container's log holds no password" "0" "$(ls_secrets_in "$DOCKER_LOG")"

echo
echo "The sync log"
log_sql() { ls_sql "$DB" "SELECT $1 FROM lime_survey_crm_sync_log WHERE $2" | tr '\t' ' '; }
assert_eq "it has the two leads, each with the id of the record SuiteCRM made" "2" \
  "$(log_sql 'COUNT(*)' "sync_status = 'success' AND crm_module = 'Leads' AND crm_record_id LIKE 'stub-record-%'")"
assert_eq "a sync that worked leaves nothing of the response in it: not what was sent, not the answer, not the mappings" "0" \
  "$(log_sql 'COUNT(*)' "sync_status = 'success' AND (request_payload IS NOT NULL OR response_data IS NOT NULL OR field_mappings_used IS NOT NULL)")"
ls_sql "$DB" "INSERT INTO lime_survey_crm_sync_log (response_id, survey_id, crm_module, sync_status, synced_at)
  VALUES (9001, $SID, 'Leads', 'success', NOW() - INTERVAL 91 DAY), (9002, $SID, 'Leads', 'success', NOW() - INTERVAL 89 DAY)" >/dev/null
# The stand-in answers 500 to a record that holds FAILME.
M5="m5xFAILME31"
assert_eq "a response whose lead SuiteCRM does not take is still completed" "submitted" "$(submit "$M5")"
assert_eq "the failed sync keeps what was sent and what SuiteCRM said, for an admin to see why" "1" \
  "$(log_sql 'COUNT(*)' "sync_status = 'failed' AND crm_module = 'Leads' AND request_payload LIKE '%Zebulon-$M5%' AND error_message LIKE '%the stand-in refuses this record%'")"
assert_eq "writing to the log removed the row older than 90 days and kept the newer one" "0 1" \
  "$(log_sql 'COALESCE(SUM(response_id = 9001), 0), COALESCE(SUM(response_id = 9002), 0)' "response_id IN (9001, 9002)")"
assert_eq "no log file and no log line holds an answer of the failed sync" "0" "$(in_logs "$M5")"

# mapping QID: a question's stored mapping. plant QID JSON: writes one straight into the database, which is how a
# survey import or an earlier version of the plugin leaves it.
mapping() { ls_sql "$DB" "SELECT value FROM lime_question_attributes WHERE qid = $1 AND attribute = 'suitecrm_mappings_json'"; }
plant() { ls_sql "$DB" "UPDATE lime_question_attributes SET value = '$2' WHERE qid = $1 AND attribute = 'suitecrm_mappings_json'" >/dev/null; }
# save_question JAR QID JSON: LimeSurvey's own question save, as the classic editor posts it.
save_question() {
  web post "$1" /index.php/questionAdministration/saveQuestionData "sid=$SID" bFullPOST=1 ajax=1 "question[qid]=$2" \
    "advancedSettings[suitecrm integration][suitecrm_mappings_json]=$3"
}

echo
echo "Every sign-in is signed out"
# The plugin signs out every token it got when the request that got it ends (design-kit section 4). signed_out WHAT
# CMD...: runs CMD, then checks that the stand-in gave at least one token since and that none is left open.
signed_out() {
  local what="$1" before
  shift
  before="$(tokens_given)"
  "$@" >/dev/null
  assert_eq "$what: it signed in, and every token it got is signed out" "yes 0" \
    "$([ "$(tokens_given)" -gt "$before" ] && echo yes || echo no) $(tokens_open)"
}
stale_cache() { ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '{\"Leads\":{\"cached_at\":1},\"Cases\":{\"cached_at\":1}}' WHERE plugin_id = $PLUGIN_ID AND \`key\` = 'scf_meta'" >/dev/null; }
signed_out "Check Status" web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")"
signed_out "Test Connection" web post /tmp/admin.jar "$(direct actionTestConnection "$SID" "$QID")"
signed_out "Refresh Cache" web post /tmp/admin.jar "$(direct actionRefreshCache "$SID" "$QID")"
stale_cache
signed_out "the editor's field lists, read again from SuiteCRM" web get /tmp/admin.jar "$(direct actionGetAllFields "$SID" "$QID")"
assert_eq "a mapping saved with its question (checked against the cached field lists) leaves no token open" "200 0" \
  "$(save_question /tmp/admin.jar "$QID" "$(mapping "$QID")") $(tokens_open)"
stale_cache
signed_out "a sync" submit m6x2093
signed_out "a script that calls signOutOfSuiteCRM() at its end, as the AI Assistant's ls-crm.php does" clvtest signout
stub_mode user-off
before="$(tokens_given)"
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_eq "a Check Status whose sign-in SuiteCRM refuses gets no token and leaves none open" "$before 0" "$(tokens_given) $(tokens_open)"
stub_mode ''
assert_eq "no request to the stand-in ever carried a user name or a password, or asked for another grant type" "0 0" \
  "$(stub_count '"has_password":true') $(stub_log | grep '"path":"\\/Api\\/access_token"' | grep -vc '"grant_type":"client_credentials"')"
assert_eq "and every sign-out came with a token the stand-in had given and not signed out" "0" "$(stub_log | grep '"path":"\\/Api\\/V8\\/logout"' | grep -c '"bearer":false')"

echo
echo "The plugin writes only to Leads and Cases"
LAST_QID="$(qid lastName)"
last_mapping="$(mapping "$LAST_QID")"
first_mapping="$(mapping "$QID")"

# When a response is sent.
plant "$LAST_QID" '[{"module":"Leads","field":"last_name"},{"module":"Users","field":"user_name"},{"module":"Users","field":"is_admin"}]'
M3="m3x4410"
assert_eq "with a mapping to Users planted in the database, a response is completed" "submitted" "$(submit "$M3")"
requests="$(stub_log)"
assert_eq "the stand-in got no request that names Users: not for its fields, not for a record" "0" "$(grep -c 'Users' <<< "$requests")"
assert_contains "the lead still arrives, from the mappings to Leads" "$(grep "Zebulon-$M3" <<< "$requests")" "\"last_name\":\"Quillfeather-$M3\""
assert_eq "the survey's sync log says that mappings of that question were refused, and holds nothing of the response" "1" \
  "$(log_sql 'COUNT(*)' "response_id = (SELECT MAX(response_id) FROM lime_survey_crm_sync_log WHERE response_id < 9000) AND sync_status = 'failed' AND crm_module = 'Refused' AND error_message LIKE '%question $LAST_QID%' AND request_payload IS NULL AND response_data IS NULL AND field_mappings_used IS NULL")"
plant "$LAST_QID" '[{"module":"Leads","field":"last_name"},{"module":"Leads/../../x","field":"y"},{"module":"leads","field":"title"},{"module":"Leads","field":"no_such_field"},{"module":"Leads","field":"id"},{"module":"Leads","field":"descr iption"}]'
M4="m4x8262"
assert_eq "with a module that is a path, and fields SuiteCRM does not list for Leads, a response is completed" "submitted" "$(submit "$M4")"
requests="$(stub_log)"
lead="$(grep "Zebulon-$M4" <<< "$requests")"
assert_contains "the lead arrives" "$lead" "\"last_name\":\"Quillfeather-$M4\""
assert_eq "without the refused fields" "0" "$(grep -c -e 'no_such_field' -e '"id"' -e 'descr iption' -e '"y"' <<< "$lead")"
assert_eq "every address the stand-in was ever asked for is one of SuiteCRM's API: no mapping reached a URL" "" \
  "$(sed -n 's/.*"path":"\([^"]*\)".*/\1/p' <<< "$requests" | sort -u | grep -vxF -e '\/Api\/access_token' -e '\/Api\/V8\/meta\/fields\/Leads' -e '\/Api\/V8\/meta\/fields\/Cases' -e '\/Api\/V8\/meta\/modules' -e '\/Api\/V8\/module' -e '\/Api\/V8\/logout' -e '\/' | tr '\n' ' ')"
ls_wait_log "$A" " field mapping" 15    # a line can come after the page's answer; the check below says if it didn't
whole_log "$A"
assert_eq "the refusals are in the container's log, without a mapping's own text and without an answer" "1 0 0" \
  "$(grep -c 'Refused .* field mapping' <<< "$DOCKER_LOG" | sed 's/^[1-9][0-9]*$/1/') $(grep -c -e 'no_such_field' -e 'Leads/\.\.' <<< "$DOCKER_LOG") $(($(in_logs "$M3") + $(in_logs "$M4")))"
plant "$LAST_QID" "$last_mapping"
before="$(stub_count)"
assert_eq "the plugin's API client itself refuses a module that is not on the list and an attribute that is not a field name" \
  "refused refused refused refused $before" "$(clvtest client -e "T_URL=http://$CRM:8080") $(stub_count)"
assert_eq "a value that is not UTF-8 fails the record with the encoder's reason, and goes with no empty body" \
  "the encoder's reason" "$(clvtest clientUtf8)"

# When a mapping is saved in LimeSurvey's question editor.
code="$(save_question /tmp/editor.jar "$QID" '[{"module":"Leads","field":"first_name"},{"module":"Users","field":"user_name"},{"module":"Zzmod9917","field":"x"},{"module":"Leads","field":"first name"},{"module":"Leads","field":"no_such_field"}]')"
assert_eq "an account that may change the survey's content saves a question in LimeSurvey's editor" "200" "$code"
assert_eq "of the mappings it sent, only the one to a field of Leads is stored" '[{"module":"Leads","field":"first_name"}]' "$(mapping "$QID")"
ls_wait_log "$A" "Refused 4 field mappings of question $QID" 15
whole_log "$A"
assert_eq "the refusal is in the container's log, without the module's name" "1 0" \
  "$(grep -c "Refused 4 field mappings of question $QID" <<< "$DOCKER_LOG" | sed 's/^[1-9][0-9]*$/1/') $(grep -c 'Zzmod9917' <<< "$DOCKER_LOG")"
# The question keeps its mappings, and a sync reads them there. The plugin's table of mappings is a copy: once
# LimeSurvey has saved the question (after its transaction, at the end of the request), the plugin writes there what
# the question holds. Nothing it does may fail the save or lose what was sent.
# copy_rows QID: one question's rows in the plugin's table, as mapping_rows prints them.
copy_rows() { mapping_rows table | sed -n "/^$1 /p"; }
assert_eq "once the save is done, the plugin's table of mappings holds what was stored, and nothing else for the question" \
  "$QID Leads.first_name -" "$(copy_rows "$QID")"
save_question /tmp/editor.jar "$QID" 'not a list of mappings' >/dev/null
assert_eq "a value that is not a list of mappings is stored as no mapping" '[]' "$(mapping "$QID")"
assert_eq "and the table has no row for the question then" "" "$(copy_rows "$QID")"
save_question /tmp/setter.jar "$QID" '[{"module":"Cases","field":"name"}]' >/dev/null
assert_eq "an account without the right to change the survey's content changes no mapping there" '[]' "$(mapping "$QID")"
assert_eq "and no row of the table" "" "$(copy_rows "$QID")"
two='[{"module":"Leads","field":"first_name"},{"module":"Leads","field":"title","transformRule":"trim"}]'
code="$(save_question /tmp/editor.jar "$QID" "$two")"
assert_eq "a question saved in the editor with two mappings, one with a rule, is saved and keeps both as they were sent" \
  "200 $two" "$code $(mapping "$QID")"
assert_eq "the table holds both, the rule with its field" "$QID Leads.first_name -
$QID Leads.title trim" "$(copy_rows "$QID")"
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
assert_eq "a mapping to Leads is saved as it is" "200 $first_mapping" "$code $(mapping "$QID")"
assert_eq "and the table follows" "$QID Leads.first_name -" "$(copy_rows "$QID")"
assert_eq "the whole table holds what the survey's questions carry" "$(mapping_rows attributes)" "$(mapping_rows table)"

# When another request holds the table's lock for longer than a save waits for it (10 seconds), the save is still
# LimeSurvey's: the plugin leaves a flag and a log line, and the next save of any question, or a Check Status, rebuilds
# the whole table from the questions' mappings (design-kit.md section 5, m5).
COPY_LOCK=clv_suitecrm_mappings_copy
# lock_holder: the database connection that holds the table's lock, or nothing.
lock_holder() { ls_sql "$DB" "SELECT IS_USED_LOCK('$COPY_LOCK')" | sed -n '/^[0-9][0-9]*$/p'; }
# hold_lock: a database session of its own takes the lock and keeps it until release_lock ends the session.
hold_lock() {
  local deadline=$((SECONDS + 20))
  docker exec -d -e "MYSQL_PWD=$LS_DB_PW" "$DB" mariadb -h 127.0.0.1 -u limesurvey limesurvey -N -B \
    -e "SELECT GET_LOCK('$COPY_LOCK', 0); SELECT SLEEP(600)"
  until [ -n "$(lock_holder)" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.2
  done
}
release_lock() {
  local holder deadline=$((SECONDS + 20))
  holder="$(lock_holder)"
  [ -z "$holder" ] || ls_sql "$DB" "KILL $holder" >/dev/null
  until [ -z "$(lock_holder)" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.2
  done
}
stale_flag() { setting mappings_copy_stale; }
# log_line_count TEXT [AT_LEAST]: how many lines of the container's log hold TEXT, once AT_LEAST of them do (default 1),
# or after 15 seconds. Docker's log reader may still be behind the container's output when the request has ended.
log_line_count() {
  local n deadline=$((SECONDS + 15))
  while :; do
    # docker logs: read again until the lines are there
    n="$(docker logs "$A" 2>&1 | grep -cF -- "$1")"
    [ "$n" -ge "${2:-1}" ] || [ "$SECONDS" -ge "$deadline" ] || { sleep 0.2; continue; }
    printf '%s' "$n"
    return
  done
}
STALE_LINE="The plugin's table of mappings is out of date after a question save: another request held its lock for 10 seconds. The next question save or Check Status brings it up to date."
REBUILT_LINE="The plugin's table of mappings was out of date and has been rebuilt from the questions' mappings."
two_first='[{"module":"Leads","field":"first_name"},{"module":"Leads","field":"title"}]'
if hold_lock; then pass "another database session holds the table's lock"; else fail "another database session holds the table's lock"; fi
started=$SECONDS
code="$(save_question /tmp/editor.jar "$QID" "$two_first")"
waited=$((SECONDS - started))
assert_eq "with the lock held, a question saved in the editor is saved, after the plugin waited 10 seconds for the lock" \
  "200 $two_first yes" "$code $(mapping "$QID") $([ "$waited" -ge 10 ] && echo yes || echo "no ($waited s)")"
assert_eq "the table still holds the question's old rows" "$QID Leads.first_name -" "$(copy_rows "$QID")"
assert_eq "the plugin left its flag that the table is out of date" "1" "$(stale_flag)"
assert_eq "and the log line that says so, once" "1" "$(log_line_count "$STALE_LINE")"
if release_lock; then pass "the other session ends and frees the lock"; else fail "the other session ends and frees the lock"; fi
code="$(save_question /tmp/editor.jar "$LAST_QID" "$last_mapping")"
assert_eq "the next save, of another question and with its mapping unchanged, is saved" "200 $last_mapping" "$code $(mapping "$LAST_QID")"
assert_eq "and it rebuilt the table: the question saved while the lock was held now has its two rows" "$QID Leads.first_name -
$QID Leads.title -" "$(copy_rows "$QID")"
assert_eq "the whole table holds what the questions carry again" "$(mapping_rows attributes)" "$(mapping_rows table)"
assert_eq "the flag is cleared" "0" "$(stale_flag)"
assert_eq "and the log says the table was rebuilt, once" "1" "$(log_line_count "$REBUILT_LINE")"
# The same, put right by Check Status, and for a save that takes a question's mappings off.
hold_lock || fail "another database session holds the table's lock again"
code="$(save_question /tmp/editor.jar "$QID" '[]')"
assert_eq "with the lock held again, a save that takes the question's mappings off is saved" "200 []" "$code $(mapping "$QID")"
assert_eq "the table keeps the question's two rows, and the flag is set" "2 1" "$(copy_rows "$QID" | grep -c .) $(stale_flag)"
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_eq "Check Status with the lock still held leaves the table, the flag and the log for the next try" "2 1 1" \
  "$(copy_rows "$QID" | grep -c .) $(stale_flag) $(log_line_count "$REBUILT_LINE")"
release_lock || fail "the other session frees the lock again"
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_eq "Check Status rebuilt the table: the question has no row now" "" "$(copy_rows "$QID")"
assert_eq "the whole table holds what the questions carry, and the flag is cleared" "$(mapping_rows attributes) 0" "$(mapping_rows table) $(stale_flag)"
assert_eq "the log says the table was rebuilt a second time" "2" "$(log_line_count "$REBUILT_LINE" 2)"
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
assert_eq "the question gets its first mapping back" "200 $QID Leads.first_name -" "$code $(copy_rows "$QID")"
# A save whose copy waits out the lock while another request rebuilds the table: the rebuild clears the flag before it
# reads the questions, so that save sets it again and the next rebuild takes its mapping (design-kit.md section 5). A
# database session that holds the table itself stalls the rebuild after its read. The two saves use sessions of their
# own: PHP holds one session's requests in turn.
proc_ids() { ls_sql "$DB" "SELECT ID FROM information_schema.PROCESSLIST WHERE $1"; }
TABLE_HOLD="SELECT SLEEP(601)"
hold_lock || fail "another database session holds the table's lock a third time"
save_question /tmp/editor.jar "$QID" "$two_first" >/dev/null
release_lock || fail "the other session frees the lock a third time"
assert_eq "a save with the lock held leaves the flag set again" "1 $two_first" "$(stale_flag) $(mapping "$QID")"
docker exec -d -e "MYSQL_PWD=$LS_DB_PW" "$DB" mariadb -h 127.0.0.1 -u limesurvey limesurvey -N -B \
  -e "LOCK TABLES lime_survey_crm_mappings WRITE; $TABLE_HOLD"
deadline=$((SECONDS + 20))
until [ -n "$(proc_ids "INFO = '$TABLE_HOLD'")" ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
save_question /tmp/admin.jar "$LAST_QID" "$last_mapping" > "$WORK/rebuild-save" &
rebuild_save=$!
deadline=$((SECONDS + 30))
until [ -n "$(proc_ids "STATE LIKE 'Waiting for table metadata lock%' AND INFO LIKE '%survey_crm_mappings%'")" ] || [ "$SECONDS" -ge "$deadline" ]; do
  sleep 0.2
done
if [ -n "$(proc_ids "STATE LIKE 'Waiting for table metadata lock%' AND INFO LIKE '%survey_crm_mappings%'")" ]; then
  pass "the next save's rebuild has read the questions and waits for the table, which another session holds"
else
  fail "the next save's rebuild has read the questions and waits for the table, which another session holds"
fi
started=$SECONDS
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
waited=$((SECONDS - started))
assert_eq "meanwhile a save of the first question, in another session, is saved after the plugin waited 10 seconds for its lock" \
  "200 $first_mapping yes" "$code $(mapping "$QID") $([ "$waited" -ge 10 ] && echo yes || echo "no ($waited s)")"
for id in $(proc_ids "INFO = '$TABLE_HOLD'"); do ls_sql "$DB" "KILL $id" >/dev/null; done
wait "$rebuild_save"
assert_eq "with the table free, the stalled save ends, saved" "200 $last_mapping" "$(cat "$WORK/rebuild-save") $(mapping "$LAST_QID")"
assert_eq "its rebuild wrote what it had read: the first question's two rows from before the other save" "$QID Leads.first_name -
$QID Leads.title -" "$(copy_rows "$QID")"
assert_eq "and the flag that the other save set is still there" "1" "$(stale_flag)"
# A row of a question that is gone (a question deleted in LimeSurvey leaves its rows: nothing tells the plugin).
ls_sql "$DB" "INSERT INTO lime_survey_crm_mappings (survey_id, question_id, crm_module, crm_field_name) VALUES ($SID, 999999, 'Leads', 'description')" >/dev/null
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_eq "Check Status rebuilt the table: the first question has the mapping its last save sent" "$QID Leads.first_name -" "$(copy_rows "$QID")"
assert_eq "and the row of a question that is gone is removed" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_mappings WHERE question_id = 999999")"
# Two rows of the attribute for one question (an import can leave them; LimeSurvey's save writes every row, and its read
# takes the newest): a rebuild takes the newest as well.
ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) SELECT qid, attribute, '$two_first', language
  FROM lime_question_attributes WHERE qid = $QID AND attribute = 'suitecrm_mappings_json'" >/dev/null
ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '1' WHERE \`key\` = 'mappings_copy_stale' AND model IS NULL
  AND plugin_id = (SELECT id FROM lime_plugins WHERE name = 'SuiteCRMIntegration')" >/dev/null
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_eq "with two rows of the question's mappings, a rebuild takes the newest" "$QID Leads.first_name -
$QID Leads.title -" "$(copy_rows "$QID")"
ls_sql "$DB" "DELETE FROM lime_question_attributes WHERE qid = $QID AND attribute = 'suitecrm_mappings_json'
  AND qaid < (SELECT m FROM (SELECT MAX(qaid) m FROM lime_question_attributes WHERE qid = $QID AND attribute = 'suitecrm_mappings_json') x)" >/dev/null
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
assert_eq "one row again, the question gets its first mapping back" "200 $first_mapping $QID Leads.first_name -" "$code $(mapping "$QID") $(copy_rows "$QID")"
assert_eq "the whole table holds what the questions carry, and the flag is cleared" "$(mapping_rows attributes) 0" "$(mapping_rows table) $(stale_flag)"

# No address of the plugin saves a mapping (D503-1334): the one it had wrote the table alone, which no sync reads.
before="$(mapping "$QID") $(copy_rows "$QID")"
code="$(web post /tmp/admin.jar "$(direct actionSaveMappings "$SID" "$QID")" 'mappings=[{"module":"Leads","field":"title"}]')"
assert_eq "the old address that said a mapping was saved is no endpoint, from the main admin too, and changes nothing" \
  "400 {\"error\":\"Invalid function\"} $before" "$code $(body) $(mapping "$QID") $(copy_rows "$QID")"

echo
echo "A save while the survey's link is off keeps the mapping"
EMAIL_QID="$(qid email)"
email_mapping="$(mapping "$EMAIL_QID")"
survey_link() { ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '\"$1\"' WHERE \`key\` = 'survey_enabled' AND model = 'Survey' AND model_id = '$SID'" >/dev/null; }
survey_link 0
web get /tmp/editor.jar "$(direct actionGetAllFields "$SID" "$EMAIL_QID")" >/dev/null
assert_contains "the editor's script is told that the link is off, so it hides the section" "$(body)" '"surveyEnabled":false'
code="$(save_question /tmp/editor.jar "$EMAIL_QID" "$email_mapping")"
assert_eq "the question is saved" "200" "$code"
assert_eq "and its mapping is still stored, as it was" "1 $email_mapping" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_question_attributes WHERE qid = $EMAIL_QID AND attribute = 'suitecrm_mappings_json'") $(mapping "$EMAIL_QID")"
assert_eq "and the plugin's table holds it too" "$EMAIL_QID Leads.email1 -" "$(copy_rows "$EMAIL_QID")"
survey_link 1
web get /tmp/editor.jar "$(direct actionGetAllFields "$SID" "$EMAIL_QID")" >/dev/null
assert_contains "with the link on again the script is told so" "$(body)" '"surveyEnabled":true'
# LimeSurvey serves a copy of the script that it publishes under tmp/assets, in a folder named after the date of the
# plugin's assets folder. A copy from an earlier image can be there under the same name.
EDIT_PAGE="/index.php/questionAdministration/edit/questionId/$EMAIL_QID"
web get /tmp/admin.jar "$EDIT_PAGE" >/dev/null
script="$(body | grep -o 'src="[^"]*question-editor\.js[^"]*"' | head -n 1 | sed 's/^src="//; s/"$//; s/?.*//')"
assert_contains "the classic editor's page loads the plugin's script from LimeSurvey's published assets" "$script" "/assets/"
docker exec -u www-data "$A" sh -c "echo '// a copy from an earlier image' >> '/var/www/html$script'"
web get /tmp/admin.jar "$EDIT_PAGE" >/dev/null
assert_eq "a published copy that differs from the plugin's script is replaced when the page is next opened" \
  "$(sha256sum < "$PLUGIN_DIR/assets/question-editor.js")" "$(docker exec "$A" sha256sum "/var/www/html$script" 2>/dev/null | sed 's/ .*/  -/')"

echo
echo "Forty question saves at once"
# LimeSurvey's own question save, forty at a time, each in a session of its own (PHP holds one session's requests in
# turn) and each to a question of its own, in a survey of forty questions, with one mapping of its own, so what each
# question must end up with is known. LimeSurvey fails some of forty saves at once by itself: the control run below,
# with the plugin off and one of LimeSurvey's own settings, shows how many, and the error LimeSurvey gave. So the
# checks are on the saves LimeSurvey answered with 200: none of them is lost, and the plugin's table follows them.
docker exec -i "$A" sh -c 'cat > /tmp/clv-import.php' <<'PHP'
<?php
// php clv-import.php <file>: imports a survey's tab-separated text through RemoteControl as the admin (LS_USER,
// LS_PASS), activates it, and prints its id.
$url = 'http://127.0.0.1:8080/index.php/admin/remotecontrol';
function call($url, $method, $params) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_POST => true, CURLOPT_RETURNTRANSFER => true, CURLOPT_TIMEOUT => 120,
        CURLOPT_HTTPHEADER => ['Content-Type: application/json', 'Host: localhost'],
        CURLOPT_POSTFIELDS => json_encode(['method' => $method, 'params' => $params, 'id' => 1])]);
    $j = json_decode((string) curl_exec($ch), true);
    return $j['result'] ?? null;
}
$key = call($url, 'get_session_key', [getenv('LS_USER'), getenv('LS_PASS')]);
$sid = call($url, 'import_survey', [$key, base64_encode(file_get_contents($argv[1])), 'txt']);
$active = is_int($sid) ? call($url, 'activate_survey', [$key, $sid]) : null;
echo is_int($sid) && ($active['status'] ?? '') === 'OK' ? $sid : 'not imported: ' . json_encode([$sid, $active]), "\n";
call($url, 'release_session_key', [$key]);
PHP
{
  printf '%s\n' $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
    $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
    $'\t\tSL\t\tsurveyls_title\t\tForty questions\t\ten\t\t\t\t\t' $'1\t\tG\t1\tForty\t1\t\t\ten\t\t\t\t\t'
  for i in $(seq 1 40); do printf '%s\t\tQ\tS\tq%s\t1\tQuestion %s\t\ten\t\tN\tN\t\t0\n' "$i" "$i" "$i"; done
} > "$WORK/forty.txt"
docker cp "$WORK/forty.txt" "$A:/tmp/clv-forty.txt" >/dev/null
S40="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-forty.txt)"
assert_eq "a survey of forty questions is imported" "ok" "$(case "$S40" in '' | *[!0-9]*) echo "$S40" ;; *) echo ok ;; esac)"
grant survey "$S40" "$EDITOR_UID" surveycontent 1
mapfile -t QIDS < <(ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $S40 AND parent_qid = 0 ORDER BY qid")
assert_eq "it has forty questions" "40" "${#QIDS[@]}"
FIELDS=(first_name last_name email1 phone_work account_name title lead_source_description description)
for i in $(seq 0 39); do T_PASS="$USER_PW" web login clv_editor "/tmp/many-$i.jar" >/dev/null; done
docker exec -i "$A" sh -c 'cat > /tmp/clv-many.sh && chmod 755 /tmp/clv-many.sh' <<'SH'
#!/bin/bash
# clv-many.sh SID "QID..." "FIELD..." [hidden]: forty question saves at once, the i-th in the session /tmp/many-<i>.jar,
# each with its question's mapping, or with "hidden", LimeSurvey's own setting "hidden" switched on. Each session's
# CSRF token is read first; then all forty saves start together. Prints "<i> <HTTP status>" per save, and on stderr
# the error LimeSurvey showed for each save that didn't answer 200.
B=http://127.0.0.1:8080
read -ra Q <<< "$2"
read -ra F <<< "$3"
declare -a TOK
for i in $(seq 0 39); do
  curl -s -H 'Host: localhost' -c "/tmp/many-$i.jar" -b "/tmp/many-$i.jar" -o "/tmp/many-$i.html" "$B/index.php/dashboard/view"
  TOK[i]="$(grep -o '<input[^>]*name="YII_CSRF_TOKEN"[^>]*>' "/tmp/many-$i.html" | head -n 1 | sed -E 's/.*value="([^"]*)".*/\1/')"
done
for i in $(seq 0 39); do
  j=$((i % ${#Q[@]}))
  curl -s -H 'Host: localhost' -c "/tmp/many-$i.jar" -b "/tmp/many-$i.jar" -o /dev/null -w '%{http_code}\n' \
    -D "/tmp/many-$i.hdr" --data-urlencode "YII_CSRF_TOKEN=${TOK[i]}" --data-urlencode "sid=$1" --data-urlencode bFullPOST=1 --data-urlencode ajax=1 \
    --data-urlencode "question[qid]=${Q[j]}" \
    --data-urlencode "$(if [ "${4:-}" = hidden ]; then echo 'advancedSettings[display][hidden]=1'
      else echo "advancedSettings[suitecrm integration][suitecrm_mappings_json]=[{\"module\":\"Leads\",\"field\":\"${F[j % ${#F[@]}]}\"}]"; fi)" \
    "$B/index.php/questionAdministration/saveQuestionData" > "/tmp/many-$i.code" &
done
wait
for i in $(seq 0 39); do echo "$i $(cat "/tmp/many-$i.code")"; done
# For each save that didn't answer 200: the error LimeSurvey put on the page its redirect leads to, for the log.
for i in $(seq 0 39); do
  [ "$(cat "/tmp/many-$i.code")" = 200 ] && continue
  loc="$(sed -n 's/^[Ll]ocation: *//p' "/tmp/many-$i.hdr" | tr -d '\r' | head -n 1)"
  case "$loc" in http*://*/*) path="/${loc#*://*/}" ;; /*) path="$loc" ;; *) continue ;; esac
  # Each redirect after it keeps the port and the session: the message shows on the page the last one leads to.
  for _ in 1 2 3 4 5; do
    curl -s -H 'Host: localhost' -c "/tmp/many-$i.jar" -b "/tmp/many-$i.jar" -o "/tmp/many-$i.err" -D "/tmp/many-$i.hdr2" "$B$path"
    next="$(sed -n 's/^[Ll]ocation: *//p' "/tmp/many-$i.hdr2" | tr -d '\r' | head -n 1)"
    case "$next" in http*://*/*) path="/${next#*://*/}" ;; /*) path="$next" ;; *) break ;; esac
  done
  err="$(tr -d '\n' < "/tmp/many-$i.err" | grep -oE 'alert-danger[^>]*>.{0,600}' | head -n 1 | sed -E 's/^alert-danger[^>]*>//; s/<[^>]*>/ /g; s/ +/ /g' | cut -c1-240)"
  echo "error ${err:-(no error on the page $path)}" >&2
done
SH
# The control: LimeSurvey alone, the plugin off, forty saves at once of LimeSurvey's own setting "hidden".
ls_sql "$DB" "UPDATE lime_plugins SET active = 0 WHERE name = 'SuiteCRMIntegration'" >/dev/null
docker exec "$A" /tmp/clv-many.sh "$S40" "${QIDS[*]}" "${FIELDS[*]}" hidden > "$WORK/alone.codes" 2> "$WORK/alone.err"
ls_sql "$DB" "UPDATE lime_plugins SET active = 1 WHERE name = 'SuiteCRMIntegration'" >/dev/null
echo "       LimeSurvey alone, with the plugin off: $(awk '{print $2}' "$WORK/alone.codes" | sort | uniq -c | xargs)"
[ -s "$WORK/alone.err" ] && sed 's/^error /       LimeSurvey said: /' "$WORK/alone.err" | sort | uniq -c
lost=""
while read -r j code; do
  [ "$code" = 200 ] || continue
  [ "$(ls_sql "$DB" "SELECT value FROM lime_question_attributes WHERE qid = ${QIDS[j]} AND attribute = 'hidden'")" = 1 ] || lost="$lost ${QIDS[j]}"
done < "$WORK/alone.codes"
assert_eq "with the plugin off, every save LimeSurvey answered with 200 holds its setting" "" "$lost"

# The plugin on: each question's mapping, forty at once.
docker exec "$A" /tmp/clv-many.sh "$S40" "${QIDS[*]}" "${FIELDS[*]}" > "$WORK/many.codes" 2> "$WORK/many.err"
codes="$(awk '{print $2}' "$WORK/many.codes" | sort | uniq -c | xargs)"
echo "       with the plugin on: $codes"
[ -s "$WORK/many.err" ] && sed 's/^error /       LimeSurvey said: /' "$WORK/many.err" | sort | uniq -c
ok200="$(awk '$2 == 200' "$WORK/many.codes" | wc -l)"
assert_eq "every save answered 200 or LimeSurvey's error page (302)" "" "$(awk '$2 != 200 && $2 != 302' "$WORK/many.codes")"
assert_eq "at least ten of the forty saves answered 200, so the checks below mean something" "yes" \
  "$([ "$ok200" -ge 10 ] && echo yes || echo "no: $ok200")"
lost=""
while read -r j code; do
  [ "$code" = 200 ] || continue
  want="[{\"module\":\"Leads\",\"field\":\"${FIELDS[j % ${#FIELDS[@]}]}\"}]"
  [ "$(mapping "${QIDS[j]}")" = "$want" ] || lost="$lost ${QIDS[j]}"
done < "$WORK/many.codes"
assert_eq "every save LimeSurvey answered with 200 holds the mapping it sent: the plugin lost none" "" "$lost"
assert_eq "and the plugin's table holds what every question holds" "$(mapping_rows attributes "$S40")" "$(mapping_rows table "$S40")"
assert_eq "one row for each question that holds a mapping" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_question_attributes qa JOIN lime_questions q ON q.qid = qa.qid WHERE q.sid = $S40 AND qa.attribute = 'suitecrm_mappings_json' AND qa.value NOT IN ('', '[]')")" \
  "$(mapping_rows table "$S40" | grep -c .)"
# Cleared again through the editor, one question after another: the table follows.
for q in "${QIDS[@]}"; do
  web post /tmp/editor.jar /index.php/questionAdministration/saveQuestionData "sid=$S40" bFullPOST=1 ajax=1 "question[qid]=$q" \
    "advancedSettings[suitecrm integration][suitecrm_mappings_json]=[]" >/dev/null
done
assert_eq "cleared in the editor, the questions carry no mapping and the table holds none" " " \
  "$(mapping_rows attributes "$S40" | xargs) $(mapping_rows table "$S40" | xargs)"
# A question deleted after its save and before the save's copy runs: the copy finds no question and removes its rows.
GONE="${QIDS[0]}"
save_question_in() { web post "$1" /index.php/questionAdministration/saveQuestionData "sid=$S40" bFullPOST=1 ajax=1 "question[qid]=$2" \
  "advancedSettings[suitecrm integration][suitecrm_mappings_json]=$3"; }
save_question_in /tmp/editor.jar "$GONE" '[{"module":"Leads","field":"title"}]' >/dev/null
assert_eq "a question of that survey gets a mapping, and the table its row" "1" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_mappings WHERE question_id = $GONE")"
hold_lock || fail "another database session holds the table's lock for the deleted question"
save_question_in /tmp/editor.jar "$GONE" '[{"module":"Leads","field":"description"}]' > "$WORK/gone-save" &
gone_save=$!
deadline=$((SECONDS + 8))
until [ -n "$(ls_sql "$DB" "SELECT ID FROM information_schema.PROCESSLIST WHERE STATE = 'User lock' AND INFO LIKE 'SELECT GET_LOCK%'")" ] || [ "$SECONDS" -ge "$deadline" ]; do
  sleep 0.2
done
waiting="$([ -n "$(ls_sql "$DB" "SELECT ID FROM information_schema.PROCESSLIST WHERE STATE = 'User lock' AND INFO LIKE 'SELECT GET_LOCK%'")" ] && echo yes || echo no)"
ls_sql "$DB" "DELETE FROM lime_question_attributes WHERE qid = $GONE; DELETE FROM lime_question_l10ns WHERE qid = $GONE; DELETE FROM lime_questions WHERE qid = $GONE" >/dev/null
release_lock || fail "the other session frees the lock for the deleted question"
wait "$gone_save"
assert_eq "the save was waiting for the lock when the question was deleted, and ended saved" "200 yes" \
  "$(cat "$WORK/gone-save") $waiting"
assert_eq "its copy found no question and removed the question's row" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_mappings WHERE question_id = $GONE")"
# A copy that fails for another reason (here the plugin's table is renamed away for one save) is logged by its error's
# class, never reaches the editor, and leaves the flag, so the next save rebuilds the table.
assert_eq "before a copy that fails, the question has its first mapping and the flag is clear" "$first_mapping 0" \
  "$(mapping "$QID") $(stale_flag)"
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings TO lime_survey_crm_mappings_away" >/dev/null
code="$(save_question /tmp/editor.jar "$QID" "$two_first")"
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings_away TO lime_survey_crm_mappings" >/dev/null
assert_eq "with the plugin's table away, a question saved in the editor is saved" "200 $two_first" "$code $(mapping "$QID")"
FAILED_LINE="The plugin's table of mappings was not updated after a question save ("
failed_lines="$(log_line_count "$FAILED_LINE")"; whole_log "$A"
assert_eq "the log says so once, with the error's class and what brings the table back" "1 1" \
  "$failed_lines $(grep -F -- "$FAILED_LINE" <<< "$DOCKER_LOG" \
    | grep -cE 'save \([A-Za-z0-9_\\]+\)\. The next question save or Check Status brings it up to date\.$')"
assert_eq "the table still holds the question's old row, and the plugin left its flag" "$QID Leads.first_name - 1" \
  "$(copy_rows "$QID") $(stale_flag)"
code="$(save_question /tmp/editor.jar "$LAST_QID" "$last_mapping")"
assert_eq "the next save, of another question, rebuilds the table: the question has its two rows, and the flag is clear" \
  "200 $QID Leads.first_name -
$QID Leads.title - 0" "$code $(copy_rows "$QID") $(stale_flag)"
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
assert_eq "a save gives the question its first mapping back, and the whole table holds what the questions carry" \
  "200 $first_mapping yes" "$code $(mapping "$QID") $([ "$(mapping_rows attributes)" = "$(mapping_rows table)" ] && echo yes || echo no)"
# When the database refuses the flag too (triggers that refuse only the flag's row), the save is still saved and the
# line says only what happened.
# Through the client's standard input: with -e it would cut the trigger's body at its first ";".
for event in INSERT UPDATE; do
  printf '%s\n' 'DELIMITER //' "CREATE TRIGGER clv_refuse_flag_$event BEFORE $event ON lime_plugin_settings FOR EACH ROW
    IF NEW.\`key\` = 'mappings_copy_stale' AND NEW.value = '1' THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'refused'; END IF//" \
    | docker exec -i -e "MYSQL_PWD=$LS_DB_PW" "$DB" mariadb -h 127.0.0.1 -u limesurvey limesurvey 2>&1
done
assert_eq "the database has the two triggers that refuse the flag" "2" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_NAME LIKE 'clv_refuse_flag_%'")"
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings TO lime_survey_crm_mappings_away" >/dev/null
code="$(save_question /tmp/editor.jar "$QID" "$two_first")"
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings_away TO lime_survey_crm_mappings" >/dev/null
ls_sql "$DB" "DROP TRIGGER clv_refuse_flag_INSERT; DROP TRIGGER clv_refuse_flag_UPDATE" >/dev/null
assert_eq "and the triggers are gone again" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_NAME LIKE 'clv_refuse_flag_%'")"
assert_eq "with the table away and the flag refused, a question saved in the editor is saved" "200 $two_first" \
  "$code $(mapping "$QID")"
failed_lines="$(log_line_count "$FAILED_LINE" 2)"; whole_log "$A"
assert_eq "the log has a second line, with the error's class and no word of what brings the table back" "2 1" \
  "$failed_lines $(grep -F -- "$FAILED_LINE" <<< "$DOCKER_LOG" | grep -cE 'save \([A-Za-z0-9_\\]+\)$')"
assert_eq "the flag is still clear, and the table still holds the question's old row" "0 $QID Leads.first_name -" \
  "$(stale_flag) $(copy_rows "$QID")"
code="$(save_question /tmp/editor.jar "$QID" "$first_mapping")"
assert_eq "a save of the question puts its first mapping back, in the question and in the table" \
  "200 $first_mapping $QID Leads.first_name - yes" \
  "$code $(mapping "$QID") $(copy_rows "$QID") $([ "$(mapping_rows attributes)" = "$(mapping_rows table)" ] && echo yes || echo no)"

# Check Status's own rebuild. set_flag VALUE: the flag, as the plugin writes it.
set_flag() { ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '$1' WHERE \`key\` = 'mappings_copy_stale' AND model IS NULL" >/dev/null; }
# lock_waiter: the database connection of a request that waits for the table's lock, or nothing.
lock_waiter() { ls_sql "$DB" "SELECT ID FROM information_schema.PROCESSLIST WHERE STATE = 'User lock' AND INFO LIKE 'SELECT GET_LOCK%'"; }
status_in_background() { web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" > "$WORK/status-code" & }
# With the flag clear, Check Status doesn't take the lock: another session that holds it doesn't hold Check Status up.
hold_lock || fail "another database session holds the table's lock for Check Status's cases"
status_in_background
status_pid=$!
waited=no
while kill -0 "$status_pid" 2>/dev/null; do
  [ -n "$(lock_waiter)" ] && waited=yes
  sleep 0.2
done
wait "$status_pid"
assert_eq "with the flag clear and the lock held, Check Status answers without waiting for the lock" "200 0 no" \
  "$(cat "$WORK/status-code") $(stale_flag) $waited"
# Once it has the lock, Check Status looks at the flag again: another holder may have rebuilt the table meanwhile
# (here the flag is cleared while Check Status waits), and then it rebuilds nothing.
rebuilt="$(log_line_count "$REBUILT_LINE")"
set_flag 1
status_in_background
status_pid=$!
deadline=$((SECONDS + 8))
until [ -n "$(lock_waiter)" ] || [ "$SECONDS" -ge "$deadline" ]; do sleep 0.2; done
waiting="$([ -n "$(lock_waiter)" ] && echo yes || echo no)"
set_flag 0
release_lock || fail "the other session frees the lock for Check Status"
wait "$status_pid"
assert_eq "with the flag set, Check Status waited for the lock and ended answered" "200 yes" "$(cat "$WORK/status-code") $waiting"
assert_eq "the flag was cleared while it waited, so it rebuilt nothing: no new line says the table was rebuilt" "$rebuilt 0" \
  "$(log_line_count "$REBUILT_LINE" $((rebuilt + 1))) $(stale_flag)"
# A rebuild that fails (the table renamed away) puts the flag back for the next try; Check Status still answers. The
# row of a question that doesn't exist shows whether the next try rebuilds.
ls_sql "$DB" "INSERT INTO lime_survey_crm_mappings (survey_id, question_id, crm_module, crm_field_name) VALUES ($SID, 999999, 'Leads', 'description')" >/dev/null
set_flag 1
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings TO lime_survey_crm_mappings_away" >/dev/null
code="$(web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")")"
ls_sql "$DB" "RENAME TABLE lime_survey_crm_mappings_away TO lime_survey_crm_mappings" >/dev/null
assert_eq "with the table away, Check Status still answers, and its failed rebuild leaves the flag set for the next try" \
  "200 1" "$code $(stale_flag)"
ls_wait_log "$A" "The plugin's table of mappings could not be rebuilt (" 15
whole_log "$A"
assert_eq "the log says the table could not be rebuilt, with the error's class" "1" \
  "$(grep -cE "^.*The plugin's table of mappings could not be rebuilt \([A-Za-z0-9_\\\\]+\)$" <<< "$DOCKER_LOG")"
code="$(web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")")"
assert_eq "the next Check Status rebuilds the table: the flag is clear, and the table holds what the questions carry, the row of the question that doesn't exist gone" \
  "200 0 yes" "$code $(stale_flag) $([ "$(mapping_rows attributes)" = "$(mapping_rows table)" ] && echo yes || echo no)"

echo
echo "Readable answers, and several questions on one field"
# A survey of its own, imported as LimeSurvey's tab-separated text, with a short text, a list with "Other", a yes/no,
# a 5-point rating, a multiple choice with "Other", an array, a ranking and a long text.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tReadable answers\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tAbout you\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tS\tname\t1\tYour name *\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tL\tproduct\t1\tWhich product?\t\ten\t\tN\tY\t\t0' \
  $'2\t\tA\t0\tA1\t\t<b>Analytics</b> &amp; Reports\t\ten\t\t\t\t\t' \
  $'2\t\tA\t0\tA2\t\tBilling\t\ten\t\t\t\t\t' \
  $'3\t\tQ\tY\tnewsletter\t1\tMay we email you?\t\ten\t\tN\tN\t\t0' \
  $'4\t\tQ\t5\trating\t1\tHow likely are you to recommend us?\t\ten\t\tN\tN\t\t0' \
  $'5\t\tQ\tM\tchannels\t1\tHow did you hear about us?\t\ten\t\tN\tY\t\t0' \
  $'501\t\tSQ\t\tSQ001\t1\tSearch engine\t\ten\t\t\t\t\t' \
  $'502\t\tSQ\t\tSQ002\t1\tA friend\t\ten\t\t\t\t\t' \
  $'503\t\tSQ\t\tSQ003\t1\tTrade show\t\ten\t\t\t\t\t' \
  $'6\t\tQ\tF\taspects\t1\tRate each part\t\ten\t\tN\tN\t\t0' \
  $'601\t\tSQ\t\tSQ001\t1\tPrice\t\ten\t\t\t\t\t' \
  $'602\t\tSQ\t\tSQ002\t1\tSpeed\t\ten\t\t\t\t\t' \
  $'6\t\tA\t0\tA1\t\tGood\t\ten\t\t\t\t\t' \
  $'6\t\tA\t0\tA2\t\tPoor\t\ten\t\t\t\t\t' \
  $'8\t\tQ\tR\tranking\t1\tPut these in order\t\ten\t\tN\tN\t\t0' \
  $'801\t\tSQ\t\tSQ001\t1\tPrice\t\ten\t\t\t\t\t' \
  $'802\t\tSQ\t\tSQ002\t1\t<i>Speed</i>\t\ten\t\t\t\t\t' \
  $'7\t\tQ\tT\tnotes\t1\tAnything else?\t\ten\t\tN\tN\t\t0' > "$WORK/readable.txt"
docker cp "$WORK/readable.txt" "$A:/tmp/clv-readable.txt" >/dev/null
S2="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-readable.txt)"
assert_eq "the survey is imported and active" "ok" "$(case "$S2" in '' | *[!0-9]*) echo "$S2" ;; *) echo ok ;; esac)"
q2() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $S2 AND title = '$1' AND parent_qid = 0"; }
sq2() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE parent_qid = $(q2 "$1") AND title = '$2'"; }
# plant2 CODE JSON: a question's mappings, written into the database as a survey import leaves them.
plant2() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(q2 "$1"), 'suitecrm_mappings_json', '$2', NULL)" >/dev/null; }
plant2 name '[{"module":"Leads","field":"last_name"},{"module":"Leads","field":"primary_address_postalcode"}]'
plant2 product '[{"module":"Leads","field":"title"},{"module":"Leads","field":"status"},{"module":"Leads","field":"lead_source_description"},{"module":"Leads","field":"lead_source"}]'
plant2 newsletter '[{"module":"Leads","field":"do_not_call"},{"module":"Leads","field":"status"},{"module":"Leads","field":"lead_source_description"}]'
plant2 rating '[{"module":"Leads","field":"description"}]'
plant2 channels '[{"module":"Leads","field":"description"}]'
plant2 aspects '[{"module":"Leads","field":"account_name"}]'
plant2 ranking '[{"module":"Leads","field":"first_name"}]'
plant2 notes '[{"module":"Leads","field":"description"}]'
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$S2', 'survey_enabled', '\"1\"')" >/dev/null
# lead_of MARKER: the attributes of the Leads record whose last name ends with MARKER, as JSON with its keys sorted.
lead_of() {
  stub_log | python3 -I -c '
import json, sys
found = None
for line in sys.stdin:
    try:
        e = json.loads(line)
    except ValueError:
        continue
    a = ((e.get("body") or {}).get("data") or {}).get("attributes") or {}
    if ((e.get("body") or {}).get("data") or {}).get("type") == "Leads" and str(a.get("last_name", "")).endswith(sys.argv[1]):
        found = a
print(json.dumps(found, sort_keys=True, ensure_ascii=False))' "$1"
}
attr() { python3 -I -c 'import json, sys; a = json.loads(sys.argv[1]) or {}; v = a.get(sys.argv[2], "(none)"); print(json.dumps(v, ensure_ascii=False) if not isinstance(v, str) else v)' "$1" "$2"; }
R1="r1x5530"
NAME1="Zoë O'Brien & Ünterbergér-Ålström $R1"
got="$(docker exec "$A" php /tmp/clv-submit.php "$S2" "Q$(q2 name)=$NAME1" "Q$(q2 product)=A1" "Q$(q2 newsletter)=Y" \
  "Q$(q2 rating)=4" "Q$(q2 channels)_S$(sq2 channels SQ001)=Y" "Q$(q2 channels)_S$(sq2 channels SQ003)=Y" \
  "Q$(q2 channels)_Cother=a podcast" "Q$(q2 aspects)_S$(sq2 aspects SQ001)=A1" "Q$(q2 aspects)_S$(sq2 aspects SQ002)=A2" \
  "Q$(q2 ranking)_S$(sq2 ranking SQ001)=SQ002" "Q$(q2 ranking)_S$(sq2 ranking SQ002)=SQ001" "Q$(q2 notes)=Call after 5pm" 2>&1)"
assert_eq "a response with every kind of answer is completed" "submitted" "$got"
for _ in $(seq 1 20); do [ "$(lead_of "$R1")" != null ] && break; sleep 1; done
lead="$(lead_of "$R1")"
assert_eq "a short-text answer arrives as it was typed" "$NAME1" "$(attr "$lead" last_name)"
assert_eq "and a field's length is cut by characters, never inside one (20 for primary_address_postalcode)" \
  "$(python3 -I -c 'import sys; print(sys.argv[1][:20])' "$NAME1")" "$(attr "$lead" primary_address_postalcode)"
assert_eq "a list answer reaches a text field as its option's text, without the option's HTML" "Analytics & Reports" "$(attr "$lead" title)"
assert_eq "an enum field gets the list's code, from the first answered question in the survey's order" "A1" "$(attr "$lead" status)"
assert_eq "and so does a radio button list (radioenum)" "A1" "$(attr "$lead" lead_source)"
assert_eq "a yes/no field gets the yes/no answer as a yes or a no" "true" "$(attr "$lead" do_not_call)"
assert_eq "two questions on a one-line text field arrive as \"question: answer\", separated by \"; \"" \
  "Which product?: Analytics & Reports; May we email you?: Yes" "$(attr "$lead" lead_source_description)"
assert_eq "an array reaches a text field as one \"row: answer\" per row" "Price: Good; Speed: Poor" "$(attr "$lead" account_name)"
assert_eq "a ranking reaches a one-line text field as \"Rank n: item\" per place, separated by \"; \", without the items' HTML" \
  "Rank 1: Speed; Rank 2: Price" "$(attr "$lead" first_name)"
assert_eq "three questions on a long text field arrive as \"question: answer\" lines, in the survey's order: a rating as its number, a multiple choice as the ticked options and what was typed for Other" \
  "How likely are you to recommend us?: 4
How did you hear about us?: Search engine, Trade show, Other: a podcast
Anything else?: Call after 5pm" "$(attr "$lead" description)"
R2="r2x7714"
got="$(docker exec "$A" php /tmp/clv-submit.php "$S2" "Q$(q2 name)=Ann $R2" "Q$(q2 product)=-oth-" "Q$(q2 product)_Cother=Custom build" \
  "Q$(q2 newsletter)=N" "Q$(q2 notes)=Just this" 2>&1)"
assert_eq "a second response, with Other typed in the list and fewer answers, is completed" "submitted" "$got"
for _ in $(seq 1 20); do [ "$(lead_of "$R2")" != null ] && break; sleep 1; done
lead="$(lead_of "$R2")"
assert_eq "the list's Other reaches the text field as what the respondent typed" "Custom build" "$(attr "$lead" title)"
assert_eq "and the enum field as the stored code" "-oth-" "$(attr "$lead" status)"
assert_eq "and the radioenum field too" "-oth-" "$(attr "$lead" lead_source)"
assert_eq "a no reaches the yes/no field as no" "false" "$(attr "$lead" do_not_call)"
assert_eq "one answered question of three on a field arrives as its answer alone" "Just this" "$(attr "$lead" description)"
assert_eq "an unanswered array sends nothing" "(none)" "$(attr "$lead" account_name)"
assert_eq "the two questions on the one-line field" "Which product?: Custom build; May we email you?: No" "$(attr "$lead" lead_source_description)"
R5="r5x3307"
# A browser sends Other's checkbox as <field>cbox next to the empty text; LimeSurvey stores the tick in Q<qid>_Cotherchecked.
got="$(docker exec "$A" php /tmp/clv-submit.php "$S2" "Q$(q2 name)=Bo $R5" "Q$(q2 channels)_S$(sq2 channels SQ001)=Y" \
  "Q$(q2 channels)_Cother=" "Q$(q2 channels)_Cothercbox=Y" 2>&1)"
assert_eq "a third response, with Other ticked in the multiple choice and nothing typed for it, is completed" "submitted" "$got"
for _ in $(seq 1 20); do [ "$(lead_of "$R5")" != null ] && break; sleep 1; done
lead="$(lead_of "$R5")"
assert_eq "its multiple choice arrives as the ticked option and Other, on its own in the long text field" "Search engine, Other" \
  "$(attr "$lead" description)"
# The rating moved to the end of its group: the survey's order is no longer the order of the questions' ids.
ls_sql "$DB" "UPDATE lime_questions SET question_order = (SELECT m FROM (SELECT MAX(question_order) + 1 AS m FROM lime_questions WHERE sid = $S2 AND parent_qid = 0) AS t) WHERE qid = $(q2 rating)" >/dev/null
R7="r7x1862"
got="$(docker exec "$A" php /tmp/clv-submit.php "$S2" "Q$(q2 name)=Cy $R7" "Q$(q2 rating)=3" "Q$(q2 notes)=Late note" 2>&1)"
assert_eq "a fourth response, after the rating was moved to the end of the survey, is completed" "submitted" "$got"
for _ in $(seq 1 20); do [ "$(lead_of "$R7")" != null ] && break; sleep 1; done
assert_eq "its questions on the long text field arrive in the survey's new order, not in the order of their ids" \
  "Anything else?: Late note
How likely are you to recommend us?: 3" "$(attr "$(lead_of "$R7")" description)"
# The plan (surveyPlan(), D503-934) on LimeSurvey: the sync's own dry run. It reads each answer set's answers with
# answersOfRow() one question at a time, which is the sync's reading of a whole row only when each question's answer
# comes from its own columns; it maps a row to codes with responseByCodes(), which must be LimeSurvey's getResponse().
# (Only the ids: ls_sql passes on the client's own warnings.)
RIDS="$(ls_sql "$DB" "SELECT id FROM lime_responses_$S2 ORDER BY id LIMIT 3" | awk '/^[0-9]+$/' | tr '\n' ' ')"
checks=""
for rid in $RIDS; do checks="$checks$(clvfirst "rowchecks --sid=$S2 --rid=$rid"); "; done
assert_eq "three responses with every kind of answer: answersOfRow() on the whole row is the union of it on each question's own columns, and responseByCodes() gives what getResponse() gives" \
  "union same (8 answers), codes same; union same (8 answers), codes same; union same (8 answers), codes same; " "$checks"
# The answers the plan sweeps are readableAnswers()'s branches (tests/lib/limesurvey-plan-inputs.php lists them): each
# question's rows from rawSamples(), read by answersOfRow(), give each kind of answer its type can.
assert_eq "each question's swept rows give every kind of answer its type can: typed text, a list's option and its Other typed (spaces only too), a yes/no, a rating, a multiple choice's options and Other, an array's rows, a ranking's places" \
  "name: main spaces typed; product: main spaces typed; newsletter: main; channels: spaces ticked typed; aspects: rows; ranking: main ranked; notes: main spaces typed; rating: main" "$(clvfirst "shapes --sid=$S2")"
plan2="$(clvfirst "plan --sid=$S2")"
assert_eq "the plan of that survey: no field the sync filled for the first response is one the plan says is never filled" "ok" \
  "$(python3 -I -c '
import json, sys
plan = json.loads(sys.argv[1]).get("plan", {}).get("Leads", {})
lead = json.loads(sys.argv[2]) or {}
bad = [f for f, v in lead.items() if f in plan and v not in (None, "") and plan[f]["fills"] == "never"]
print("ok" if plan and not bad else "plan %s, never filled: %s" % (sorted(plan), bad))' "$plan2" "$(lead_of "$R1")")"
# RV-BILL2's M1 (D503-934): one question that maps a field twice, a row with no rule and one with auto_uuid. And m1
# (D503-935): a date question's answer reads in the question's own date format, which the plan takes from LimeSurvey.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tTwo rows\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tYou\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tT\tnotes\t1\tNotes\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tS\tname\t1\tYour name\t\ten\t\tN\tN\t\t0' \
  $'3\t\tQ\tD\tday1\t1\tA day\t\ten\t\tN\tN\t\t0' \
  $'4\t\tQ\tD\tday2\t1\tA day and time\t\ten\t\tN\tN\t\t0' > "$WORK/tworows.txt"
docker cp "$WORK/tworows.txt" "$A:/tmp/clv-tworows.txt" >/dev/null
SD="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-tworows.txt)"
assert_eq "the two-rows survey is imported and active" "ok" "$(case "$SD" in '' | *[!0-9]*) echo "$SD" ;; *) echo ok ;; esac)"
qd() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SD AND title = '$1' AND parent_qid = 0"; }
plantd() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(qd "$1"), '$2', '$3', NULL)" >/dev/null; }
plantd notes suitecrm_mappings_json '[{"module":"Leads","field":"description"},{"module":"Leads","field":"description","transformRule":"auto_uuid"}]'
plantd name suitecrm_mappings_json '[{"module":"Leads","field":"last_name"}]'
plantd day1 suitecrm_mappings_json '[{"module":"Leads","field":"title","transformRule":"split_middle"}]'
plantd day2 suitecrm_mappings_json '[{"module":"Leads","field":"first_name","transformRule":"split_middle"}]'
plantd day1 date_format 'dd mm yyyy'
plantd day2 date_format 'dd.mm.yyyy hh:MM a'
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$SD', 'survey_enabled', '\"1\"')" >/dev/null
# planned FIELD...: each field's plan, as "field: auto <row> never <rows> can_empty <rows> fills <how>", rows by code.
planned() {
  python3 -I -c '
import json, sys
try:
    res = json.loads(sys.argv[1])
except ValueError:
    print("not a plan: " + sys.argv[1][:300])
    sys.exit(0)
codes = json.loads(sys.argv[2])
def row(r):
    q, place = r.split(":")
    return codes.get(q, q) + ":" + place
out = []
for f in sys.argv[3:]:
    p = res.get("plan", {}).get("Leads", {}).get(f)
    if p is None:
        out.append(f + ": none")
        continue
    out.append("%s: auto %s never %s can_empty %s fills %s" % (f, row(p["auto"]) if p["auto"] else "-",
        ",".join(row(r) for r in p["never"]) or "-", ",".join(row(r) for r in p["can_empty"]) or "-", p["fills"]))
print("; ".join(out))' "$1" "$(printf '{"%s":"notes","%s":"name","%s":"day1","%s":"day2"}' "$(qd notes)" "$(qd name)" "$(qd day1)" "$(qd day2)")" "${@:2}"
}
assert_eq "a field a question maps twice, with no rule and with auto_uuid: the plan names the auto row, says the other never arrives, and that the field is always filled; a date's split_middle in either of the question's formats always leaves something (D503-935)" \
  "description: auto notes:1 never notes:0 can_empty - fills always; title: auto - never - can_empty - fills always; first_name: auto - never - can_empty - fills always" \
  "$(planned "$(clvfirst "plan --sid=$SD")" description title first_name)"
assert_eq "and with the rows the other way round, as crm-link.sh map proposes them: the auto row is the first" \
  "description: auto notes:0 never notes:1 can_empty - fills always" \
  "$(planned "$(clvfirst "plan --sid=$SD" -e "T_QID=$(qd notes)" -e 'T_ROWS=[{"module":"Leads","field":"description","transformRule":"auto_uuid"},{"module":"Leads","field":"description"}]')" description)"
RD="r9x4410"
got="$(docker exec "$A" php /tmp/clv-submit.php "$SD" "Q$(qd notes)=Call me" "Q$(qd name)=Dee $RD" 2>&1)"
assert_eq "a response to the two-rows survey is completed" "submitted" "$got"
for _ in $(seq 1 20); do [ "$(lead_of "$RD")" != null ] && break; sleep 1; done
sent="$(attr "$(lead_of "$RD")" description)"
[[ "$sent" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$ ]] && sent="a UUID"
assert_eq "and the sync sends the UUID to the field, as the plan says, whichever row comes first (5.0.2 took the row with no rule)" "a UUID" "$sent"
# RV-SEC1's M1 (D503-945): the sync reads a response's coded answers in the language it was started in, so the plan reads
# its samples in every language of the survey. split_middle leaves nothing of a text of one or two words: "The
# Premium plan" keeps "Premium" and "Premiumtarif" nothing, "No thanks" nothing and "Nein danke schön" keeps "danke". Only
# the second option of each list differs, so the plan has to try every option in every language.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tadditional_languages\t\tde\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tTwo languages\t\ten\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tZwei Sprachen\t\tde\t\t\t\t\t' \
  $'1\t\tG\t1\tYou\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tSie\t1\t\t\tde\t\t\t\t\t' \
  $'1\t\tQ\tS\tname\t1\tYour name\t\ten\t\tN\tN\t\t0' \
  $'1\t\tQ\tS\tname\t1\tIhr Name\t\tde\t\tN\tN\t\t0' \
  $'2\t\tQ\tL\tplan\t1\tWhich plan?\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tL\tplan\t1\tWelcher Tarif?\t\tde\t\tN\tN\t\t0' \
  $'2\t\tA\t0\tA1\t\tThe Basic plan\t\ten\t\t\t\t\t' \
  $'2\t\tA\t0\tA2\t\tThe Premium plan\t\ten\t\t\t\t\t' \
  $'2\t\tA\t0\tA1\t\tDer Basis Tarif\t\tde\t\t\t\t\t' \
  $'2\t\tA\t0\tA2\t\tPremiumtarif\t\tde\t\t\t\t\t' \
  $'3\t\tQ\tL\tcall\t1\tMay we call?\t\ten\t\tN\tN\t\t0' \
  $'3\t\tQ\tL\tcall\t1\tAnrufen?\t\tde\t\tN\tN\t\t0' \
  $'3\t\tA\t0\tB1\t\tPlease do\t\ten\t\t\t\t\t' \
  $'3\t\tA\t0\tB2\t\tNo thanks\t\ten\t\t\t\t\t' \
  $'3\t\tA\t0\tB1\t\tJa gern\t\tde\t\t\t\t\t' \
  $'3\t\tA\t0\tB2\t\tNein danke schön\t\tde\t\t\t\t\t' > "$WORK/lang.txt"
# And seven text questions on one field: their answers read the same in both languages, so a set of them runs once and
# counts once (each language counted alone would pass PLAN_RUNS_CAP, and the plan would say it can't promise anything).
for i in $(seq 11 17); do
  printf '%s\t\tQ\tT\tt%s\t1\t%s\t\t%s\t\tN\tN\t\t0\n' "$i" "$i" "Text $i" en "$i" "$i" "Text $i" de
done >> "$WORK/lang.txt"
docker cp "$WORK/lang.txt" "$A:/tmp/clv-lang.txt" >/dev/null
SL="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-lang.txt)"
assert_eq "the two-language survey is imported and active" "ok" "$(case "$SL" in '' | *[!0-9]*) echo "$SL" ;; *) echo ok ;; esac)"
ql() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SL AND title = '$1' AND parent_qid = 0"; }
plantl() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(ql "$1"), 'suitecrm_mappings_json', '$2', NULL)" >/dev/null; }
plantl name '[{"module":"Leads","field":"last_name"}]'
plantl plan '[{"module":"Leads","field":"title","transformRule":"split_middle"},{"module":"Cases","field":"name","transformRule":"split_middle"}]'
plantl call '[{"module":"Leads","field":"first_name","transformRule":"split_middle"}]'
for i in $(seq 11 17); do plantl "t$i" '[{"module":"Leads","field":"description"}]'; done
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$SL', 'survey_enabled', '\"1\"')" >/dev/null
assert_eq "a survey in English and German: a field whose rule leaves something of the options' texts in one language alone is filled only some of the time, whichever language is the survey's own (D503-945)" \
  "Leads.last_name always; Leads.description always; Leads.title some, call:- plan:rule; Leads.first_name some, call:rule plan:-; Cases.name some, call:- plan:rule; capped []" \
  "$(python3 -I -c '
import json, sys
try:
    res = json.loads(sys.argv[1])
except ValueError:
    print("not a plan: " + sys.argv[1][:300])
    sys.exit(0)
plan, call = sys.argv[2], sys.argv[3]
out = []
for m, f in (("Leads", "last_name"), ("Leads", "description"), ("Leads", "title"), ("Leads", "first_name"), ("Cases", "name")):
    p = res.get("plan", {}).get(m, {}).get(f, {})
    why = {k.split(":")[0]: ",".join(v) for k, v in (p.get("why") or {}).items() if k in p.get("can_empty", [])}
    out.append("%s.%s %s" % (m, f, p.get("fills")) + ("" if f in ("last_name", "description") else ", call:%s plan:%s" % (why.get(call, "-"), why.get(plan, "-"))))
print("; ".join(out) + "; capped " + json.dumps(res.get("capped")))' "$(clvfirst "plan --sid=$SL")" "$(ql plan)" "$(ql call)")"
assert_eq "an option reads in the response's language, and in the survey's own when that language is no longer one of the survey's, so the plan covers every language a response is read in" \
  "read: Premiumtarif, read: The Premium plan" \
  "$(clvfirst "readas --sid=$SL" -e "T_COLUMN=Q$(ql plan)" -e T_CODE=A2 -e T_LANG=de), $(clvfirst "readas --sid=$SL" -e "T_COLUMN=Q$(ql plan)" -e T_CODE=A2 -e T_LANG=fr)"
for spec in "en|Thank you|r9x4511|Premium|null" "de|Vielen Dank|r9x4512|null|danke"; do
  IFS='|' read -r lang done_words mark title first <<< "$spec"
  got="$(docker exec -e "T_LANG=$lang" -e "T_DONE=$done_words" "$A" php /tmp/clv-submit.php "$SL" "Q$(ql name)=Eva $mark" "Q$(ql plan)=A2" "Q$(ql call)=B2" 2>&1)"
  for _ in $(seq 1 20); do [ "$(lead_of "$mark")" != null ] && break; sleep 1; done
  sent="$(python3 -I -c 'import json, sys; l = json.loads(sys.argv[1]) or {}; print(l.get("title") or "null", l.get("first_name") or "null")' "$(lead_of "$mark")")"
  assert_eq "a response started in $lang sends what the rule leaves of the options' $lang texts, as the plan allows" "submitted $title $first" "$got $sent"
done
# RV-AUTH2's M1 (D503-987): a randomization group shows the respondent its questions in an order of their own, which
# LimeSurvey keeps in the session's field map. The sync takes a field's questions in the survey's order all the same, as
# the plan does: question a's date and reference fill the fields that question b's UUID wants too. In ten responses, a
# sync that took the order shown would send a UUID at least once but for one run in a thousand.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tOrder\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tYou\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tS\tqb\t1\tQuestion b\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tS\tqa\t1\tQuestion a\t\ten\t\tN\tN\t\t0' \
  $'3\t\tQ\tS\tname\t1\tYour name\t\ten\t\tN\tN\t\t0' > "$WORK/order.txt"
docker cp "$WORK/order.txt" "$A:/tmp/clv-order.txt" >/dev/null
SO="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-order.txt)"
assert_eq "the survey with a randomization group is imported and active" "ok" "$(case "$SO" in '' | *[!0-9]*) echo "$SO" ;; *) echo ok ;; esac)"
qo() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SO AND title = '$1' AND parent_qid = 0"; }
planto() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(qo "$1"), '$2', '$3', NULL)" >/dev/null; }
planto qa suitecrm_mappings_json '[{"module":"Leads","field":"birthdate","transformRule":"auto_date"},{"module":"Leads","field":"title"},{"module":"Leads","field":"description","transformRule":"auto_survey_ref"}]'
planto qb suitecrm_mappings_json '[{"module":"Leads","field":"birthdate","transformRule":"auto_uuid"},{"module":"Leads","field":"title"},{"module":"Leads","field":"description","transformRule":"auto_uuid"}]'
planto name suitecrm_mappings_json '[{"module":"Leads","field":"last_name"}]'
# Question b has the lower id, and question a the earlier place.
ls_sql "$DB" "UPDATE lime_questions SET question_order = CASE title WHEN 'qa' THEN 1 WHEN 'qb' THEN 2 ELSE 3 END WHERE sid = $SO AND parent_qid = 0" >/dev/null
planto qa random_group r1
planto qb random_group r1
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$SO', 'survey_enabled', '\"1\"')" >/dev/null
assert_eq "the plan of a survey with a randomization group fills both fields by question a's rules, the first in the survey's order" \
  "birthdate always by a, never b; description always by a, never b" \
  "$(python3 -I -c '
import json, sys
try:
    plan = json.loads(sys.argv[1])["plan"]["Leads"]
except (ValueError, KeyError):
    print("not a plan: " + sys.argv[1][:300])
    sys.exit(0)
names = {sys.argv[2]: "a", sys.argv[3]: "b"}
who = lambda key: names.get(str(key).split(":")[0], key)
print("; ".join("%s %s by %s, never %s" % (f, plan[f]["fills"], who(plan[f]["auto"]), ",".join(who(k) for k in plan[f]["never"])) for f in ("birthdate", "description")))' \
    "$(clvfirst "plan --sid=$SO")" "$(qo qa)" "$(qo qb)")"
sent=""
for i in $(seq 1 10); do
  got="$(docker exec "$A" php /tmp/clv-submit.php "$SO" "Q$(qo qa)=AAA" "Q$(qo qb)=BBB" "Q$(qo name)=Eva r9x46$i-" 2>&1)"
  for _ in $(seq 1 20); do [ "$(lead_of "r9x46$i-")" != null ] && break; sleep 1; done
  sent+="$got $(python3 -I -c '
import json, re, sys
l = json.loads(sys.argv[1]) or {}
print("date" if re.fullmatch(r"\d{4}-\d\d-\d\d", l.get("birthdate") or "") else l.get("birthdate"),
      "reference" if re.fullmatch(r"LS-%s-\d+" % sys.argv[2], l.get("description") or "") else l.get("description"), l.get("title"))' \
    "$(lead_of "r9x46$i-")" "$SO")"$'\n'
done
assert_eq "ten responses, whatever order each respondent saw: question a's date and reference every time, and both answers in the survey's order (D503-987)" \
  "     10 submitted date reference Question a: AAA; Question b: BBB" "$(sort <<< "${sent%$'\n'}" | uniq -c)"
# Auto rules and rules that leave nothing (RV-TOKEN1's M1 on bundle 1 r2, D503-532). A module gets its record when one
# of its questions was answered, whatever the mapping's rule then makes of the answer, as in 5.0.2: an auto rule's
# value stands in for the answer, and split_middle leaves nothing of two words. A module none of whose questions was
# answered gets none, auto rule or not. A survey of its own: "issue" goes to Cases: name with auto_survey_ref, the
# only way to Cases but "full"; "who" goes to Leads: last_name, which "issue" also fills with auto_survey_ref (an auto
# value stands alone in its field); "full" goes to Cases: description with split_middle.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tAuto rules\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tYour case\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tS\tissue\t1\tWhat went wrong?\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tS\twho\t1\tYour name\t\ten\t\tN\tN\t\t0' \
  $'3\t\tQ\tS\tfull\t1\tYour full name\t\ten\t\tN\tN\t\t0' > "$WORK/auto.txt"
docker cp "$WORK/auto.txt" "$A:/tmp/clv-auto.txt" >/dev/null
SA="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-auto.txt)"
assert_eq "the auto rules' survey is imported and active" "ok" "$(case "$SA" in '' | *[!0-9]*) echo "$SA" ;; *) echo ok ;; esac)"
qa() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $SA AND title = '$1' AND parent_qid = 0"; }
planta() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(qa "$1"), 'suitecrm_mappings_json', '$2', NULL)" >/dev/null; }
planta issue '[{"module":"Cases","field":"name","transformRule":"auto_survey_ref"},{"module":"Leads","field":"last_name","transformRule":"auto_survey_ref"}]'
planta who '[{"module":"Leads","field":"last_name"}]'
planta full '[{"module":"Cases","field":"description","transformRule":"split_middle"}]'
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$SA', 'survey_enabled', '\"1\"')" >/dev/null
# made TYPE REF: how many TYPE records the stand-in was asked to make with REF in a field.
made() {
  stub_log | python3 -I -c '
import json, sys
n = 0
for line in sys.stdin:
    try:
        e = json.loads(line)
    except ValueError:
        continue
    d = (e.get("body") or {}).get("data") or {}
    if e.get("method") == "POST" and d.get("type") == sys.argv[1] and sys.argv[2] in (d.get("attributes") or {}).values():
        n += 1
print(n)' "$1" "$2"
}
# submit_auto ANSWER...: one response to survey 3; prints its survey reference, LS-<survey>-<response>.
submit_auto() {
  local got rid
  got="$(docker exec "$A" php /tmp/clv-submit.php "$SA" "$@" 2>&1)"
  [ "$got" = submitted ] || { echo "not submitted: $got"; return 1; }
  rid="$(ls_sql "$DB" "SELECT MAX(id) FROM lime_responses_$SA")"
  echo "LS-$SA-$rid"
}
# wait_made TYPE REF: waits up to 20 s for a TYPE record with REF.
wait_made() { for _ in $(seq 1 20); do [ "$(made "$1" "$2")" -ge 1 ] && return 0; sleep 1; done; return 1; }
REF_A="$(submit_auto "Q$(qa issue)=printer broken" "Q$(qa who)=Smith")"
wait_made Leads "$REF_A"
wait_made Cases "$REF_A"
assert_eq "a module reached only through an auto rule on an answered question gets its record, with the auto value (RV-TOKEN1's (A))" \
  "1" "$(made Cases "$REF_A")"
assert_eq "a field with an auto entry and an answered ordinary one makes its module's record, with the auto value alone (RV-TOKEN1's (B))" \
  "1" "$(made Leads "$REF_A")"
REF_N="$(submit_auto "Q$(qa who)=Jones")"
REF_S="$(submit_auto "Q$(qa full)=John Doe")"
# The plugin sends a response's records in the request that completes it (afterSurveyComplete), so REF_N's sending
# had ended before REF_S was submitted.
wait_made Cases "$REF_S"
assert_eq "a module whose questions were all left unanswered gets no record, though its auto rule makes a value" \
  "0" "$(made Cases "$REF_N")"
assert_eq "and the other module of that response, whose question was answered, gets its record" "1" "$(made Leads "$REF_N")"
assert_eq "a module whose one answered question's rule leaves nothing (split_middle of two words) gets its record, as in 5.0.2" \
  "1" "$(made Cases "$REF_S")"
assert_eq "and a module with no answered question in that response gets none" "0" "$(made Leads "$REF_S")"
# Answer kinds (bundle 1 r4, D503-600, D503-603). Every answer option, row and ranking item gets LimeSurvey's HTML
# editor, so its text can be only a picture. A text field then gets the picture's alt text, cleaned like any text,
# else the option's code, as 5.0.2 sent it: never nothing and never markup. A module whose answered questions' rules all
# left nothing gets no record, and the sync log gets a "partial" row that names the question, the field and the rule.
# Survey "Kinds A" fills Cases: name alone, from a list with picture options, a multiple choice with a picture option,
# a name with split_middle and an address with email_domain, one question per response, and a multiple choice fills
# Cases: priority, a list field (enum) that takes none of its answers (r5, D503-868). "Kinds B" puts a list, a
# multiple choice and a ranking, each with a picture, beside a lead's last name.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tKinds A\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tKinds\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tL\tpic\t1\tWhich picture?\t\ten\t\tN\tN\t\t0' \
  $'1\t\tA\t0\tA1\t\tBlue\t\ten\t\t\t\t\t' \
  $'1\t\tA\t0\tA2\t\t<p><img src=\'/upload/a.png\'></p>\t\ten\t\t\t\t\t' \
  $'1\t\tA\t0\tA3\t\t<p><img src=\'/upload/b.png\' alt=\'Red car\'></p>\t\ten\t\t\t\t\t' \
  $'1\t\tA\t0\tA4\t\t<img src=\'/upload/c.png\' alt=\'&lt;b&gt;Big&lt;/b&gt; &quot;red&quot;   car\'>\t\ten\t\t\t\t\t' \
  $'2\t\tQ\tM\tmulti\t1\tWhich sizes?\t\ten\t\tN\tN\t\t0' \
  $'201\t\tSQ\t\tSQ001\t1\tSmall\t\ten\t\t\t\t\t' \
  $'202\t\tSQ\t\tSQ002\t1\t<img src=\'/upload/s.png\'>\t\ten\t\t\t\t\t' \
  $'3\t\tQ\tS\tfull\t1\tYour <b>full</b> name:\t\ten\t\tN\tN\t\t0' \
  $'4\t\tQ\tS\tmail\t1\tYour email\t\ten\t\tN\tN\t\t0' \
  $'5\t\tQ\tM\tprio\t1\tHow urgent?\t\ten\t\tN\tN\t\t0' \
  $'501\t\tSQ\t\tSQ001\t1\tVery\t\ten\t\t\t\t\t' > "$WORK/kinds-a.txt"
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\ten\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tKinds B\t\ten\t\t\t\t\t' \
  $'1\t\tG\t1\tKinds\t1\t\t\ten\t\t\t\t\t' \
  $'1\t\tQ\tS\twho\t1\tYour name\t\ten\t\tN\tN\t\t0' \
  $'2\t\tQ\tL\tpic\t1\tWhich picture?\t\ten\t\tN\tN\t\t0' \
  $'2\t\tA\t0\tA1\t\tBlue\t\ten\t\t\t\t\t' \
  $'2\t\tA\t0\tA2\t\t<p><img src=\'/upload/a.png\'></p>\t\ten\t\t\t\t\t' \
  $'3\t\tQ\tM\tmulti\t1\tWhich sizes?\t\ten\t\tN\tN\t\t0' \
  $'301\t\tSQ\t\tSQ001\t1\tSmall\t\ten\t\t\t\t\t' \
  $'302\t\tSQ\t\tSQ002\t1\t<img src=\'/upload/s.png\'>\t\ten\t\t\t\t\t' \
  $'4\t\tQ\tR\trank\t1\tRank these\t\ten\t\tN\tN\t\t0' \
  $'401\t\tSQ\t\tSQ001\t1\tTea\t\ten\t\t\t\t\t' \
  $'402\t\tSQ\t\tSQ002\t1\t<img src=\'/upload/r.png\'>\t\ten\t\t\t\t\t' > "$WORK/kinds-b.txt"
docker cp "$WORK/kinds-a.txt" "$A:/tmp/clv-kinds-a.txt" >/dev/null
docker cp "$WORK/kinds-b.txt" "$A:/tmp/clv-kinds-b.txt" >/dev/null
SKA="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-kinds-a.txt)"
SKB="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-kinds-b.txt)"
assert_eq "the two answer-kind surveys are imported and active" "ok ok" \
  "$(for s in "$SKA" "$SKB"; do case "$s" in '' | *[!0-9]*) echo "$s" ;; *) echo ok ;; esac; done | paste -sd ' ' -)"
# qk SURVEY CODE and sqk SURVEY CODE SUBCODE: the ids of a question and of one of its subquestions.
qk() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $1 AND title = '$2' AND parent_qid = 0"; }
sqk() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE parent_qid = $(qk "$1" "$2") AND title = '$3'"; }
plantk() { ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(qk "$1" "$2"), 'suitecrm_mappings_json', '$3', NULL)" >/dev/null; }
plantk "$SKA" pic '[{"module":"Cases","field":"name"}]'
plantk "$SKA" multi '[{"module":"Cases","field":"name"}]'
plantk "$SKA" full '[{"module":"Cases","field":"name","transformRule":"split_middle"}]'
plantk "$SKA" mail '[{"module":"Cases","field":"name","transformRule":"email_domain"}]'
plantk "$SKA" prio '[{"module":"Cases","field":"priority"}]'
plantk "$SKB" who '[{"module":"Leads","field":"last_name"}]'
plantk "$SKB" pic '[{"module":"Leads","field":"description"}]'
plantk "$SKB" multi '[{"module":"Leads","field":"account_name"}]'
plantk "$SKB" rank '[{"module":"Leads","field":"title"}]'
for s in "$SKA" "$SKB"; do
  ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$s', 'survey_enabled', '\"1\"')" >/dev/null
done
# case_names FROM: the names of the Cases records the stand-in was asked to make, from its FROM-th request on, one a line.
case_names() {
  stub_log | tail -n +"$1" | python3 -I -c '
import json, sys
for line in sys.stdin:
    try:
        e = json.loads(line)
    except ValueError:
        continue
    d = (e.get("body") or {}).get("data") or {}
    if e.get("method") == "POST" and d.get("type") == "Cases":
        print((d.get("attributes") or {}).get("name"))'
}
# submit_k SURVEY ANSWER...: one response; prints its id.
submit_k() {
  local got
  got="$(docker exec "$A" php /tmp/clv-submit.php "$1" "${@:2}" 2>&1)"
  [ "$got" = submitted ] || { echo "not submitted: $got"; return 1; }
  ls_sql "$DB" "SELECT MAX(id) FROM lime_responses_$1"
}
FROM_K=$(($(stub_log | wc -l) + 1))
KA_PIC="Q$(qk "$SKA" pic)"
K1="$(submit_k "$SKA" "$KA_PIC=A3")"
K2="$(submit_k "$SKA" "$KA_PIC=A2")"
K3="$(submit_k "$SKA" "$KA_PIC=A4")"
K4="$(submit_k "$SKA" "Q$(qk "$SKA" multi)_S$(sqk "$SKA" multi SQ002)=Y")"
K5="$(submit_k "$SKA" "Q$(qk "$SKA" full)=John Doe")"
K6="$(submit_k "$SKA" "Q$(qk "$SKA" mail)=x@")"
K7="$(submit_k "$SKA" "Q$(qk "$SKA" full)=Ann Lee Smith")"
K8="$(submit_k "$SKA" "Q$(qk "$SKA" prio)_S$(sqk "$SKA" prio SQ001)=Y")"
assert_eq "eight responses to Kinds A are completed" "8" \
  "$(for r in "$K1" "$K2" "$K3" "$K4" "$K5" "$K6" "$K7" "$K8"; do case "$r" in '' | *[!0-9]*) ;; *) echo "$r" ;; esac; done | wc -l)"
names="$(case_names "$FROM_K")"
assert_eq "a picture option with an alt text makes a case named by the alt text" "1" "$(grep -cxF 'Red car' <<< "$names")"
assert_eq "a picture option without one makes a case named by the option's code, as 5.0.2 sent it" "1" "$(grep -cxF 'A2' <<< "$names")"
assert_eq "an alt text with markup and quotes is cleaned like any text" "1" "$(grep -cxF 'Big "red" car' <<< "$names")"
assert_eq "a multiple choice whose one ticked option is a picture makes a case named by the option's code" "1" \
  "$(grep -cxF 'SQ002' <<< "$names")"
assert_eq "split_middle of three words makes a case named by the middle one" "1" "$(grep -cxF 'Lee' <<< "$names")"
assert_eq "and those are the only cases: none for the answers that rules left empty or that a field's type took nothing of" \
  "5" "$(grep -c . <<< "$names")"
# partial RESPONSE: the error message of the response's partial rows in Kinds A, one a line.
partial() { ls_sql "$DB" "SELECT error_message FROM lime_survey_crm_sync_log WHERE survey_id = $SKA AND response_id = $1 AND sync_status = 'partial' AND crm_module = 'Cases'"; }
p5="$(partial "$K5")"
assert_eq "the response whose name split_middle left empty gets one partial row for Cases" "1" "$(grep -c . <<< "$p5")"
assert_contains "it names the question by its text, cleaned" "$p5" '"Your full name"'
assert_contains "and the field and the rule" "$p5" "split_middle left Cases: name empty"
assert_lacks "but not the answer" "$p5" "John"
assert_contains "the address that email_domain left empty gets one too" "$(partial "$K6")" "email_domain left Cases: name empty"
p8="$(partial "$K8")"
assert_eq "the multiple choice on a list field gets one partial row, and no case with a null in it (D503-868)" "1" "$(grep -c . <<< "$p8")"
assert_contains "it names the question, the field and the field's type" "$p8" \
  '"How urgent?" was answered, but its answer doesn'"'"'t fit Cases: priority (SuiteCRM type enum)'
assert_eq "no other response of Kinds A has a partial row" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_sync_log WHERE survey_id = $SKA AND sync_status = 'partial' AND response_id NOT IN ($K5, $K6, $K8)")"
assert_eq "a partial row keeps no answer: no payload, no SuiteCRM answer, no mappings" "0" \
  "$(ls_sql "$DB" "SELECT COUNT(*) FROM lime_survey_crm_sync_log WHERE sync_status = 'partial' AND (request_payload IS NOT NULL OR response_data IS NOT NULL OR field_mappings_used IS NOT NULL)")"
kb() { docker exec "$A" php /tmp/clv-submit.php "$SKB" "Q$(qk "$SKB" who)=Kim $1" "${@:2}" 2>&1; }
KBM="Q$(qk "$SKB" multi)"
KBR="Q$(qk "$SKB" rank)"
assert_eq "three responses to Kinds B are completed" "submitted submitted submitted" \
  "$(kb kb1x "Q$(qk "$SKB" pic)=A2") $(kb kb2x "${KBM}_S$(sqk "$SKB" multi SQ001)=Y" "${KBM}_S$(sqk "$SKB" multi SQ002)=Y") $(kb kb3x \
    "${KBR}_S$(sqk "$SKB" rank SQ001)=SQ001" "${KBR}_S$(sqk "$SKB" rank SQ002)=SQ002")"
assert_eq "a picture option without an alt text reaches a lead's text field as its code" "A2" "$(attr "$(lead_of kb1x)" description)"
assert_eq "a multiple choice's picture option arrives as its code beside the text option" "Small, SQ002" "$(attr "$(lead_of kb2x)" account_name)"
assert_eq "a ranking's picture item arrives as its code in its place" "Rank 1: Tea; Rank 2: SQ002" "$(attr "$(lead_of kb3x)" title)"
assert_eq "no value the plugin sent for these surveys holds markup" "0" "$(stub_log | tail -n +"$FROM_K" | grep -c '<')"
# A survey in German with Dutch added. LimeSurvey's own words reach SuiteCRM in the language the response was started
# in: German translates "Rank" ("Rang") but not "Rank %s", Dutch translates "Rank %s" as "Rang %s" and "Rank" as
# "Volgorde", so the two responses show which of LimeSurvey's words the ranking's label comes from (design-kit.md
# section 7).
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\tde\t\t\t\t\t\t\t' \
  $'\t\tS\t\tadditional_languages\t\tnl\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tLesbare Antworten\t\tde\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tLeesbare antwoorden\t\tnl\t\t\t\t\t' \
  $'1\t\tG\t1\tÜber Sie\t1\t\t\tde\t\t\t\t\t' \
  $'1\t\tG\t1\tOver u\t1\t\t\tnl\t\t\t\t\t' \
  $'1\t\tQ\tS\tname\t1\tIhr Name\t\tde\t\tN\tN\t\t0' \
  $'1\t\tQ\tS\tname\t1\tUw naam\t\tnl\t\tN\tN\t\t0' \
  $'2\t\tQ\tY\tnewsletter\t1\tDürfen wir Ihnen schreiben?\t\tde\t\tN\tN\t\t0' \
  $'2\t\tQ\tY\tnewsletter\t1\tMogen we u mailen?\t\tnl\t\tN\tN\t\t0' \
  $'3\t\tQ\tM\tchannels\t1\tWie haben Sie von uns gehört?\t\tde\t\tN\tY\t\t0' \
  $'3\t\tQ\tM\tchannels\t1\tHoe hoorde u van ons?\t\tnl\t\tN\tY\t\t0' \
  $'301\t\tSQ\t\tSQ001\t1\tSuchmaschine\t\tde\t\t\t\t\t' \
  $'301\t\tSQ\t\tSQ001\t1\tZoekmachine\t\tnl\t\t\t\t\t' \
  $'4\t\tQ\tR\tranking\t1\tBitte ordnen Sie\t\tde\t\tN\tN\t\t0' \
  $'4\t\tQ\tR\tranking\t1\tZet in volgorde\t\tnl\t\tN\tN\t\t0' \
  $'401\t\tSQ\t\tSQ001\t1\tPreis\t\tde\t\t\t\t\t' \
  $'401\t\tSQ\t\tSQ001\t1\tPrijs\t\tnl\t\t\t\t\t' \
  $'402\t\tSQ\t\tSQ002\t1\tTempo\t\tde\t\t\t\t\t' \
  $'402\t\tSQ\t\tSQ002\t1\tSnelheid\t\tnl\t\t\t\t\t' > "$WORK/readable-de.txt"
docker cp "$WORK/readable-de.txt" "$A:/tmp/clv-readable-de.txt" >/dev/null
S3="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-readable-de.txt)"
assert_eq "a survey in German with Dutch added is imported and active" "ok" "$(case "$S3" in '' | *[!0-9]*) echo "$S3" ;; *) echo ok ;; esac)"
q3() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $S3 AND title = '$1' AND parent_qid = 0"; }
sq3() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE parent_qid = $(q3 "$1") AND title = '$2'"; }
for spec in "name:last_name" "newsletter:title" "channels:description" "ranking:account_name"; do
  ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(q3 "${spec%%:*}"), 'suitecrm_mappings_json', '[{\"module\":\"Leads\",\"field\":\"${spec#*:}\"}]', NULL)" >/dev/null
done
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$S3', 'survey_enabled', '\"1\"')" >/dev/null
# submit3 LANGUAGE END_WORDS MARKER OTHER: a response started in LANGUAGE: a yes, "Suchmaschine" ticked and OTHER typed
# for Other, and the second item ranked first.
submit3() {
  docker exec -e "T_LANG=$1" -e "T_DONE=$2" "$A" php /tmp/clv-submit.php "$S3" "Q$(q3 name)=Lena $3" "Q$(q3 newsletter)=Y" \
    "Q$(q3 channels)_S$(sq3 channels SQ001)=Y" "Q$(q3 channels)_Cother=$4" \
    "Q$(q3 ranking)_S$(sq3 ranking SQ001)=SQ002" "Q$(q3 ranking)_S$(sq3 ranking SQ002)=SQ001" 2>&1
}
R3="r3x2291"
assert_eq "a response started in German is completed" "submitted" "$(submit3 de 'Vielen Dank' "$R3" 'ein Podcast')"
for _ in $(seq 1 20); do [ "$(lead_of "$R3")" != null ] && break; sleep 1; done
lead="$(lead_of "$R3")"
assert_eq "its yes arrives in German" "Ja" "$(attr "$lead" title)"
assert_eq "its multiple choice too: the ticked option's text and \"Sonstiges\" before what was typed" \
  "Suchmaschine, Sonstiges: ein Podcast" "$(attr "$lead" description)"
assert_eq "its ranking's label is LimeSurvey's German word for Rank, with the place after it" "Rang 1: Tempo; Rang 2: Preis" \
  "$(attr "$lead" account_name)"
R4="r4x6048"
assert_eq "a response started in Dutch is completed" "submitted" "$(submit3 nl 'Dank u' "$R4" 'een podcast')"
for _ in $(seq 1 20); do [ "$(lead_of "$R4")" != null ] && break; sleep 1; done
lead="$(lead_of "$R4")"
assert_eq "its words arrive in Dutch, with the items' Dutch texts" "Ja | Zoekmachine, Overige: een podcast" \
  "$(attr "$lead" title) | $(attr "$lead" description)"
assert_eq "and its ranking's label is LimeSurvey's Dutch \"Rank %s\" (\"Rang %s\"), not its word for Rank (\"Volgorde\")" \
  "Rang 1: Snelheid; Rang 2: Prijs" "$(attr "$lead" account_name)"
# A survey in Hausa, whose words for yes and no have an apostrophe ("Na'am", "A'a"). LimeSurvey's getExtendedAnswer()
# gives them HTML-escaped ("Na&#039;am"), so the plugin uses its own words, unescaped.
printf '%s\n' \
  $'id\trelated_id\tclass\ttype/scale\tname\trelevance\ttext\thelp\tlanguage\tvalidation\tmandatory\tother\tdefault\tsame_default' \
  $'\t\tS\t\tlanguage\t\tha\t\t\t\t\t\t\t' \
  $'\t\tS\t\tformat\t\tA\t\t\t\t\t\t\t' \
  $'\t\tSL\t\tsurveyls_title\t\tAmsoshi\t\tha\t\t\t\t\t' \
  $'1\t\tG\t1\tGame da ku\t1\t\t\tha\t\t\t\t\t' \
  $'1\t\tQ\tS\tname\t1\tSunanka\t\tha\t\tN\tN\t\t0' \
  $'2\t\tQ\tY\tnewsletter\t1\tZa mu iya aiko muku da imel?\t\tha\t\tN\tN\t\t0' > "$WORK/readable-ha.txt"
docker cp "$WORK/readable-ha.txt" "$A:/tmp/clv-readable-ha.txt" >/dev/null
S4="$(docker exec -e "LS_USER=$LS_ADMIN_USER" -e "LS_PASS=$LS_ADMIN_PW" "$A" php /tmp/clv-import.php /tmp/clv-readable-ha.txt)"
assert_eq "a survey in Hausa is imported and active" "ok" "$(case "$S4" in '' | *[!0-9]*) echo "$S4" ;; *) echo ok ;; esac)"
q4() { ls_sql "$DB" "SELECT qid FROM lime_questions WHERE sid = $S4 AND title = '$1' AND parent_qid = 0"; }
for spec in "name:last_name" "newsletter:title"; do
  ls_sql "$DB" "INSERT INTO lime_question_attributes (qid, attribute, value, language) VALUES ($(q4 "${spec%%:*}"), 'suitecrm_mappings_json', '[{\"module\":\"Leads\",\"field\":\"${spec#*:}\"}]', NULL)" >/dev/null
done
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, 'Survey', '$S4', 'survey_enabled', '\"1\"')" >/dev/null
R6="r6x4417"
assert_eq "a response started in Hausa is completed" "submitted" \
  "$(docker exec -e T_LANG=ha "$A" php /tmp/clv-submit.php "$S4" "Q$(q4 name)=Musa $R6" "Q$(q4 newsletter)=Y" 2>&1)"
for _ in $(seq 1 20); do [ "$(lead_of "$R6")" != null ] && break; sleep 1; done
assert_eq "its yes arrives as Hausa's word, with its apostrophe as written, not as HTML" "Na'am" "$(attr "$(lead_of "$R6")" title)"
assert_eq "no log file and no log line holds an answer of these" "0" \
  "$(($(in_logs "$R1") + $(in_logs "$R2") + $(in_logs "$R3") + $(in_logs "$R4") + $(in_logs "$R6") + $(in_logs "$R7")))"

echo
echo "A redirect from SuiteCRM's address is not followed"
set_url() { ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '\"$1\"' WHERE \`key\` = 'suitecrm_url' AND model IS NULL AND plugin_id = $PLUGIN_ID" >/dev/null; }
set_url "http://$CRM:8080/redir"
tokens="$(stub_count '"path":"\/Api\/access_token"')"
heads="$(stub_count '"method":"HEAD","path":"\/"')"
web post /tmp/admin.jar "$(direct actionTestConnection "$SID" "$QID")" >/dev/null
web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null
assert_contains "the status check says that SuiteCRM answered its sign-in with a redirect, which the plugin does not follow" \
  "$(body)" '"suitecrm_signin":{"status":"error","message":"SuiteCRM answered the sign-in with a redirect (HTTP 307)'
assert_eq "the plugin asked the address it was given: for a token from the connection test and from the status check, and once to see that it answers" "2 1" \
  "$(stub_count '"path":"\/redir\/Api\/access_token"') $(stub_count '"method":"HEAD","path":"\/redir\/"')"
assert_eq "it followed neither redirect, so the link's client secret went to no other address" "$tokens $heads" \
  "$(stub_count '"path":"\/Api\/access_token"') $(stub_count '"method":"HEAD","path":"\/"')"
set_url "http://$CRM:8080"

echo
echo "Check Status's rows"
status_of() { web post /tmp/admin.jar "$(direct actionCheckStatus "$SID" "$QID")" >/dev/null; body; }
tokens() { stub_count '"path":"\/Api\/access_token"'; }
# row NAME STATUS JSON: 1 when the status's row NAME has the status STATUS.
row() { grep -c "\"$1\":{\"status\":\"$2\"" <<< "$3"; }
before="$(tokens)"
status="$(status_of)"
assert_eq "with everything in place, its five rows are ok and the link is ready" "1 1 1 1 1 1" \
  "$(row plugin_on ok "$status") $(row suitecrm_http ok "$status") $(row suitecrm_signin ok "$status") $(row field_lists ok "$status") $(row encrypted_questions ok "$status") $(grep -c '"overall":"ready"' <<< "$status")"
assert_eq "it signs in once for the sign-in row and once for the field lists, and signs both tokens out" "$((before + 2)) 0" \
  "$(tokens) $(tokens_open)"
assert_contains "it signs in as a sync does: the link's client, with no user name or password" \
  "$(stub_log | grep '"path":"\\/Api\\/access_token"' | tail -n 1)" '"grant_type":"client_credentials","client_id_ok":true,"secret_ok":true,"has_password":false'
assert_contains "the field lists' row names both modules" "$status" '"field_lists":{"status":"ok","message":"SuiteCRM gave the field lists of Leads (13 fields) and Cases (6 fields)."}'
assert_eq "the status holds no token" "0" "$(grep -c 'stub-token' <<< "$status")"
assert_eq "and none of the old rows (SuiteCRM's database, the OAuth2 table and client)" "0" \
  "$(grep -c -e '"suitecrm_database"' -e '"oauth2_table"' -e '"oauth2_client"' <<< "$status")"
ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '\"0\"' WHERE \`key\` = 'enabled' AND model IS NULL AND plugin_id = $PLUGIN_ID" >/dev/null
status="$(status_of)"
assert_eq "with the plugin's link disabled in its settings, the plugin row is an error, and the link is not ready" "1 1" \
  "$(row plugin_on error "$status") $(grep -c '"overall":"error"' <<< "$status")"
assert_contains "and the row says what to do" "$status" \
  '"plugin_on":{"status":"error","message":"The plugin'"'"'s link to SuiteCRM is disabled, so no survey sends anything. Set Enable SuiteCRM Integration below to Enabled and save."}'
ls_sql "$DB" "UPDATE lime_plugin_settings SET value = '\"1\"' WHERE \`key\` = 'enabled' AND model IS NULL AND plugin_id = $PLUGIN_ID" >/dev/null
stub_mode fields-error
status="$(status_of)"
assert_eq "when SuiteCRM gives no field list, the sign-in is ok, the field lists' row is an error, and the link is not ready" "1 1 0" \
  "$(row suitecrm_signin ok "$status") $(row field_lists error "$status") $(grep -c '"overall":"ready"' <<< "$status")"
assert_contains "the row names each module with SuiteCRM's HTTP code, and says what to do" "$status" \
  '"field_lists":{"status":"error","message":"SuiteCRM did not give these field lists: Leads (HTTP 500), Cases (HTTP 500). Mappings to them can'"'"'t be checked, and their records may fail. Check again in a few minutes. If it stays like this, look at SuiteCRM'"'"'s log."}'
assert_eq "it holds nothing of the stand-in's answer, and leaves no token open" "0 0" "$(grep -c 'STANDIN-REFUSAL' <<< "$status") $(tokens_open)"
stub_mode ''

echo
echo "Encrypted questions (D503-151)"
# A question its survey's owner set to Encrypted keeps its answers in LimeSurvey. The demo survey's email question is
# mapped to Leads: email1; it is made encrypted, as the question editor's "Encrypted" switch does.
EMAIL_QID="$(qid email)"
email_mapping="$(mapping "$EMAIL_QID")"
assert_eq "the plugin's rule says the email question is not encrypted, and has the refusal line" \
  "no | email is an encrypted question, so its answers stay in LimeSurvey and can't be sent to SuiteCRM. Nothing was stored." \
  "$(clvtest "encrypted --qid=$EMAIL_QID")"
ls_sql "$DB" "UPDATE lime_questions SET encrypted = 'Y' WHERE qid = $EMAIL_QID" >/dev/null
assert_eq "once the question is encrypted, the rule says so" "yes" "$(clvtest "encrypted --qid=$EMAIL_QID" | cut -d' ' -f1)"
assert_eq "the plan of the sync leaves its mapping out, and names the question" "[$EMAIL_QID] no" \
  "$(clvfirst "plan --sid=$SID" | python3 -I -c '
import json, sys
p = json.loads(sys.stdin.readline())
rows = [r[0] for m in p["plan"].values() for f in m.values() for r in f["rows"]]
print(json.dumps(p["encrypted"]), "yes" if p["encrypted"][0] in rows else "no")' 2>&1 | tail -n 1)"
M7="m7x6650"
assert_eq "a response is completed while the question, mapped before, is encrypted" "submitted" "$(submit "$M7")"
for _ in $(seq 1 20); do grep -q "Zebulon-$M7" < <(stub_log) && break; sleep 1; done
lead="$(grep "Zebulon-$M7" <<< "$(stub_log)")"
assert_contains "the lead still arrives, with the other answers" "$lead" "\"last_name\":\"Quillfeather-$M7\""
assert_eq "without the encrypted question's field: nothing of its answer, in clear or as LimeSurvey's ciphertext, reaches SuiteCRM" "0 0" \
  "$(grep -c 'email1' <<< "$lead") $(stub_log | grep -c "zeb-$M7")"
ls_wait_log "$A" "Question $EMAIL_QID is encrypted" 15
whole_log "$A"
assert_contains "the container's log names the question and says its answer was not sent" "$DOCKER_LOG" \
  "Question $EMAIL_QID is encrypted, so its answer was not sent to SuiteCRM."
assert_eq "and holds nothing of the answer" "0" "$(in_logs "zeb-$M7")"
status="$(status_of)"
assert_eq "Check Status lists the question, and the link is still ready" "1 1" \
  "$(row encrypted_questions warning "$status") $(grep -c '"overall":"ready"' <<< "$status")"
assert_contains "by its id, its code and its survey, and says what to do" "$status" \
  "\"encrypted_questions\":{\"status\":\"warning\",\"message\":\"These questions are encrypted, so their mapped answers are not sent: $EMAIL_QID (email, survey $SID). Their answers stay in LimeSurvey. Remove these mappings in the question editor.\",\"question_ids\":[$EMAIL_QID]}"
ls_sql "$DB" "UPDATE lime_questions SET encrypted = 'N' WHERE qid = $EMAIL_QID" >/dev/null
assert_eq "with the question no longer encrypted, Check Status lists none" "1" "$(status_of | grep -c '"encrypted_questions":{"status":"ok"')"

echo
echo "The settings page"
code="$(web get /tmp/admin.jar "/index.php/admin/pluginmanager/sa/configure/id/$PLUGIN_ID")"
page="$(body | sed 's/<[^>]*>//g')"
assert_eq "the main admin opens the plugin's settings" "200" "$code"
assert_contains "it says field mapping is done in the classic question editor" "$page" "Field mapping is done in the classic question editor"
assert_contains "and how to switch to it" "$page" 'open the menu under your name at the top right, choose the entry for the new editor, pick "Classic" and save'
assert_contains "with a link that opens LimeSurvey's own editor switch" "$(body)" 'data-bs-target="#activate_editor"'
assert_contains "which this page has" "$(body)" 'activate_editor'
assert_eq "the settings page of the plugin is closed to a caller who is not signed in" "0" \
  "$(docker exec "$A" curl -s -L -H 'Host: localhost' "http://127.0.0.1:8080/index.php/admin/pluginmanager/sa/configure/id/$PLUGIN_ID" | grep -c 'suitecrm-field-mapping-help')"
CONFIGURE="/index.php/admin/pluginmanager/sa/configure/id/$PLUGIN_ID"
web get /tmp/admin.jar "$CONFIGURE" >/dev/null
assert_contains "the page the main admin gets has the settings form" "$(body)" 'name="suitecrm_url"'
assert_eq "it holds no stored password" "0" "$(ls_secrets_in "$(body)")"
assert_eq "it has a field for the link's client ID" "1" "$(body | grep -c '<input[^>]*name="oauth_cc_client_id"')"
assert_eq "its client secret field is empty, and the browser is told not to fill in a password it has saved" "1" \
  "$(body | grep -o '<input[^>]*name="oauth_cc_client_secret"[^>]*>' | grep 'type="password"' | grep 'value=""' | grep -c 'autocomplete="new-password"')"
assert_eq "it has no field for SuiteCRM's admin or database, or for an older image's OAuth2 client" "0" \
  "$(body | grep -c -e 'name="suitecrm_admin_' -e 'name="suitecrm_db_' -e 'name="oauth_client_')"
assert_eq "and not the link's client secret" "not in the page" "$(clvtest secretinpage)"
assert_eq "its status panel has no Initialize OAuth2 button" "0" "$(body | grep -c -i -e 'initializeOAuth2' -e 'Initialize OAuth2' -e 'btn-init-oauth')"
body > "$WORK/js/settings-page.html"
chmod 644 "$WORK/js/settings-page.html"
if docker image inspect "$JS_IMAGE" >/dev/null 2>&1; then
  report_js "$(run_js page-test.js /js/jquery.js /js/settings-page.html)" 4
fi

code="$(web get /tmp/settings.jar "$CONFIGURE")"
assert_eq "an account that may read the global settings and not change them opens the page" "200" "$code"
assert_eq "the page it gets holds no stored password" "0" "$(ls_secrets_in "$(body)")"
assert_eq "and none of the plugin's settings and no status panel, only a note that the right is missing" "0 0 1" \
  "$(body | grep -c 'name="suitecrm_url"') $(body | grep -c 'id="suitecrm-status-panel"') $(body | grep -c 'id="suitecrm-settings-no-access"')"

docker exec -i "$A" sh -c 'cat > /tmp/clv-settings-save.php' <<'PHP'
<?php
// php clv-settings-save.php <jar> <plugin id>: opens the plugin's settings page with the session in <jar> and saves its
// form as a browser does. Every field goes back as the page gave it, except the ones in T_SET (a query string).
$jar = $argv[1];
$url = 'http://127.0.0.1:8080/index.php/admin/pluginmanager/sa/configure/id/' . (int) $argv[2];
parse_str((string) getenv('T_SET'), $set);
function req($url, $jar, $post = null) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER => true, CURLOPT_COOKIEJAR => $jar, CURLOPT_COOKIEFILE => $jar,
        CURLOPT_TIMEOUT => 120, CURLOPT_HTTPHEADER => ['Host: localhost']]);
    if ($post !== null) { curl_setopt($ch, CURLOPT_POST, true); curl_setopt($ch, CURLOPT_POSTFIELDS, $post); }
    $body = (string) curl_exec($ch);
    return [curl_getinfo($ch, CURLINFO_HTTP_CODE), $body];
}
[, $html] = req($url, $jar);
$doc = new DOMDocument();
@$doc->loadHTML($html);
$form = $doc->getElementById('pluginsettings-SuiteCRMIntegration');
if ($form === null) { echo "no form\n"; exit(1); }
$fields = [];
foreach ($form->getElementsByTagName('input') as $input) {
    $type = strtolower($input->getAttribute('type'));
    if ($input->getAttribute('name') === '' || in_array($type, ['submit', 'button', 'file'], true)) { continue; }
    if (in_array($type, ['checkbox', 'radio'], true) && !$input->hasAttribute('checked')) { continue; }
    $fields[$input->getAttribute('name')] = $input->getAttribute('value');
}
foreach ($form->getElementsByTagName('select') as $select) {
    $value = null;
    foreach ($select->getElementsByTagName('option') as $i => $option) {
        if ($i === 0 || $option->hasAttribute('selected')) { $value = $option->getAttribute('value'); }
    }
    $fields[$select->getAttribute('name')] = (string) $value;
}
foreach ($form->getElementsByTagName('textarea') as $area) { $fields[$area->getAttribute('name')] = $area->textContent; }
[$code] = req($url, $jar, http_build_query(array_merge($fields, $set)));
echo $code, "\n";
PHP
# save_settings QUERY: the main admin saves the settings form, with the fields in QUERY changed.
save_settings() { docker exec -e "T_SET=$1" "$A" php /tmp/clv-settings-save.php /tmp/admin.jar "$PLUGIN_ID" 2>&1 | tail -n 1; }
stored_secret() { setting oauth_cc_client_secret | sha256sum | cut -c1-16; }
stored_before="$(stored_secret)"
assert_eq "the main admin saves the form with the secret's field empty" "200" "$(save_settings 'oauth_cc_client_secret=')"
assert_eq "an empty field means keep: the stored secret is as it was" "$stored_before" "$(stored_secret)"
assert_eq "and the plugin still reads it back" "same" "$(clvtest 'reads --key=oauth_cc_client_secret' -e "T_EXPECT=$LINK_SECRET")"
assert_eq "the other settings went back as the page gave them" "\"1\" \"1\" \"$LINK_ID\"" "$(setting enabled) $(setting debug_mode) $(setting oauth_cc_client_id)"
NEW_SECRET="link-secret-new-71c0e4b2"
LS_EXTRA_SECRETS+=("$NEW_SECRET")
assert_eq "a new secret typed into the field is saved" "200" "$(save_settings "oauth_cc_client_secret=$NEW_SECRET")"
assert_eq "the plugin reads the new one back, and it is stored encrypted" "same 0" \
  "$(clvtest 'reads --key=oauth_cc_client_secret' -e "T_EXPECT=$NEW_SECRET") $(ls_secrets_in "$(setting oauth_cc_client_secret)")"
assert_eq "the old secret goes back the same way" "200 same" \
  "$(save_settings "oauth_cc_client_secret=$LINK_SECRET") $(clvtest 'reads --key=oauth_cc_client_secret' -e "T_EXPECT=$LINK_SECRET")"
assert_eq "the image's own command, which writes these settings at every start, finds them in step (no secret on its stdin keeps the stored one)" \
  "settings already in step" \
  "$(docker exec -u www-data "$A" sh -c 'cd /var/www/html && YII_CONSOLE_COMMANDS=/clouve/limesurvey/installer/commands php application/commands/console.php clouve suitecrm' 2>&1 | tail -n 1)"
assert_eq "and the setup script run by hand finds the secret in its environment and reads nothing" "[suitecrm-plugin] settings already in step" \
  "$(docker exec -u www-data "$A" bash /clouve/limesurvey/installer/configure-suitecrm-plugin.sh 2>&1 | tail -n 1)"
whole_log "$A"
assert_eq "the container's log still holds no password" "0" "$(ls_secrets_in "$DOCKER_LOG")"

echo
echo "The status check signs in to SuiteCRM"
# secret_in TEXT: whether TEXT holds the plugin's OAuth2 client secret ("in the text" or "not in the text").
secret_in() {
  docker exec -i -u www-data -e YII_CONSOLE_COMMANDS=/tmp/clv-cmd "$A" sh -c "cd /var/www/html && php application/commands/console.php clvtest secretin" \
    <<< "$1" 2>&1 | tail -n 1
}
# all_logs: the container's log and the plugin's debug log (debug mode is still on).
# Run whole_log first: this prints what that read.
all_logs() { printf '%s\n' "$DOCKER_LOG"; docker exec "$A" cat /var/www/html/tmp/runtime/suitecrm_integration.log 2>/dev/null; }
# The plugin holds a secret that SuiteCRM doesn't take: the client's secret was changed in SuiteCRM, or a wrong one
# was typed into the plugin's settings. SuiteCRM answers it with 401 (league/oauth2-server's invalid_client), and so
# does the stand-in.
assert_eq "the main admin saves a link secret that the stand-in refuses" "200" "$(save_settings "oauth_cc_client_secret=$NEW_SECRET")"
before="$(tokens)"
status="$(status_of)"
assert_eq "the status check tries the sign-in once, its row is an error, the field lists are skipped, and the link is not ready" \
  "$((before + 1)) 1 1 0 1" \
  "$(tokens) $(row suitecrm_signin error "$status") $(row field_lists skipped "$status") $(grep -c '"overall":"ready"' <<< "$status") $(grep -c '"overall":"error"' <<< "$status")"
assert_contains "the row names HTTP 401 and says what to do" "$status" \
  '"suitecrm_signin":{"status":"error","message":"SuiteCRM refused the link'"'"'s client ID or secret (HTTP 401), so every sync fails. Enter the ID and secret of the client SuiteCRM keeps for this link below and save. In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey: their starts set the client and its secret again."}'
assert_eq "the status holds no password and nothing of the stand-in's answer" "0 0" \
  "$(ls_secrets_in "$status") $(grep -c 'STANDIN-REFUSAL' <<< "$status")"
assert_eq "and not the link's client secret, which the stand-in's answer carried" "not in the text" "$(secret_in "$status")"
whole_log "$A"
logs="$(all_logs)"
assert_eq "the container's log and the debug log hold no password, nothing of the stand-in's answer and no token" "0 0 0" \
  "$(ls_secrets_in "$logs") $(grep -c 'STANDIN-REFUSAL' <<< "$logs") $(grep -c 'stub-token' <<< "$logs")"
assert_eq "and not the link's client secret" "not in the text" "$(secret_in "$logs")"
assert_eq "with the right secret back, the status is ready again" "200 1 1" \
  "$(save_settings "oauth_cc_client_secret=$LINK_SECRET") $(status_of | grep -c '"suitecrm_signin":{"status":"ok"') $(body | grep -c '"overall":"ready"')"
# A client ID that SuiteCRM doesn't have gets the same 401.
assert_eq "the main admin saves a client ID that SuiteCRM doesn't have" "200" "$(save_settings 'oauth_cc_client_id=00000000-0000-4000-8000-000000000000')"
assert_eq "the sign-in's row is the same 401 error" "1" "$(status_of | grep -c '"suitecrm_signin":{"status":"error","message":"SuiteCRM refused the link'"'"'s client ID or secret (HTTP 401)')"
assert_eq "with the link's client ID back, the status is ready again" "200 1" \
  "$(save_settings "oauth_cc_client_id=$LINK_ID") $(status_of | grep -c '"overall":"ready"')"
# The client's user is not active in SuiteCRM (an admin set it to Inactive): SuiteCRM 8.10 refuses its token with an
# InvalidArgumentException('Not Authorized') of its own (Api/V8/OAuth2/Repository/AccessTokenRepository.php), and so
# with HTTP 500. The stand-in does the same.
stub_mode user-off
before="$(tokens)"
status="$(status_of)"
assert_eq "with the link's user off, the sign-in is tried once, its row is an error, and the link is not ready" "$((before + 1)) 1 0" \
  "$(tokens) $(row suitecrm_signin error "$status") $(grep -c '"overall":"ready"' <<< "$status")"
# SuiteCRM's start turns the link's user off when it could not set the link up, so the row says to ask Clouve support to
# restart SuiteCRM and where its log says why, and never to turn the user on by hand (that would give the link a live user without
# the hooks that hold it to creating records).
assert_contains "the row says the link's user is off, to restart SuiteCRM, and which line of its log gives the reason" "$status" \
  '"suitecrm_signin":{"status":"error","message":"SuiteCRM says the link'"'"'s user is off (HTTP 500), so every sync fails. SuiteCRM'"'"'s start turns that user off when it could not set the link up, and turns it on again once a start sets the link up. Ask Clouve support to restart SuiteCRM, then press Check Status again. If the user stays off, support finds the reason in SuiteCRM'"'"'s log, in the line that starts with \"[suitecrm] WARNING: the Customer Kit'"'"'s link was not set up:\"."}'
assert_eq "and it never says to set the user to Active by hand" "0 0" \
  "$(grep -c 'set the user' <<< "$status") $(grep -c 'to Active' <<< "$status")"
# A client that SuiteCRM's admin made by hand, for a LimeSurvey linked to a SuiteCRM outside a Customer Kit: no start
# of SuiteCRM looks after its user, so the row says that SuiteCRM's admin makes the user active again.
OTHER_ID=5c1f0d2a-7e4b-4c3a-9b8e-2d6f1a0e9c47
docker exec "$CRM" sh -c "printf '%s' '$OTHER_ID' > /tmp/stub-other-client"
assert_eq "the main admin saves the ID of a client SuiteCRM's admin made by hand" "200" "$(save_settings "oauth_cc_client_id=$OTHER_ID")"
status="$(status_of)"
assert_contains "for that client the row says its user is off, and that SuiteCRM's admin makes it active again" "$status" \
  '"suitecrm_signin":{"status":"error","message":"SuiteCRM says the user of the link'"'"'s client is off (HTTP 500), so every sync fails. SuiteCRM'"'"'s admin makes that user active again: in SuiteCRM, Admin, then User Management. Then press Check Status again."}'
assert_eq "and says nothing of SuiteCRM's start or the Customer Kit" "0 0" \
  "$(grep -c "start turns" <<< "$status") $(grep -c 'Customer Kit' <<< "$status")"
assert_eq "with the link's client ID back, the main admin's save works" "200" "$(save_settings "oauth_cc_client_id=$LINK_ID")"
docker exec "$CRM" rm -f /tmp/stub-other-client
assert_eq "it holds nothing of the stand-in's answer and not the secret" "0 0 not in the text" \
  "$(ls_secrets_in "$status") $(grep -c 'STANDIN-REFUSAL' <<< "$status") $(secret_in "$status")"
# SuiteCRM doesn't have the client (someone deleted it): a 500 too, with BeanManager's own words.
stub_mode client-gone
status="$(status_of)"
assert_contains "with the client gone, the row says SuiteCRM doesn't have it, and what to do" "$status" \
  '"suitecrm_signin":{"status":"error","message":"SuiteCRM doesn'"'"'t have the link'"'"'s client (HTTP 500), so every sync fails. Enter the ID and secret of a client that SuiteCRM has below and save. In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey: their starts set the client and its secret again."}'
assert_eq "and it holds nothing of SuiteCRM's answer" "0 0" "$(grep -c 'STANDIN-REFUSAL' <<< "$status") $(grep -c 'OAuth2Clients module' <<< "$status")"
# Another error of SuiteCRM's own, which says neither.
stub_mode error
status="$(status_of)"
assert_contains "a 500 that is not about the user says SuiteCRM failed on its own, and what to do" "$status" \
  '"suitecrm_signin":{"status":"error","message":"SuiteCRM'"'"'s sign-in failed with an error of its own (HTTP 500), so syncs fail now. Check again in a few minutes. If it stays like this, look at SuiteCRM'"'"'s log."}'
stub_mode ''
assert_eq "with SuiteCRM's answers back to normal, the status is ready again, and no token is left open" "1 0" \
  "$(status_of | grep -c '"overall":"ready"') $(tokens_open)"

# A SuiteCRM that doesn't answer the sign-in. The stand-in answers it after 15 seconds.
set_url "http://$CRM:8080/slow"
begun=$SECONDS
status="$(status_of)"
took=$((SECONDS - begun))
if [ "$took" -le 13 ]; then pass "a sign-in that SuiteCRM doesn't answer holds up the status for at most its timeout (it answered after $took s)"; else
  fail "a sign-in that SuiteCRM doesn't answer holds up the status for at most its timeout (it answered after $took s)"; fi
assert_contains "the row is an error that says SuiteCRM did not answer in time" "$status" '"suitecrm_signin":{"status":"error","message":"SuiteCRM did not answer the sign-in within 10 seconds'
assert_eq "and the link is not ready" "0" "$(grep -c '"overall":"ready"' <<< "$status")"

# The sign-in is tried only when the checks before it passed.
set_url "http://${PREFIX}nowhere:8080"
before="$(tokens)"
status="$(status_of)"
assert_eq "with SuiteCRM's address answering nothing, the HTTP check fails, the sign-in and the field lists are skipped, with no token request" \
  "1 1 1 $before" \
  "$(grep -c '"suitecrm_http":{"status":"error"' <<< "$status") $(grep -c '"suitecrm_signin":{"status":"skipped"' <<< "$status") $(row field_lists skipped "$status") $(tokens)"
set_url "http://$CRM:8080"
# No client secret stored: the sign-in is not tried, and the row says what to do.
saved_secret="$(ls_sql "$DB" "SELECT value FROM lime_plugin_settings WHERE \`key\` = 'oauth_cc_client_secret' AND model IS NULL AND plugin_id = $PLUGIN_ID")"
ls_sql "$DB" "DELETE FROM lime_plugin_settings WHERE \`key\` = 'oauth_cc_client_secret' AND model IS NULL AND plugin_id = $PLUGIN_ID" >/dev/null
before="$(tokens)"
status="$(status_of)"
assert_eq "with no client secret stored, the sign-in's row is an error, with no token request, and the link is not ready" "1 $before 0" \
  "$(row suitecrm_signin error "$status") $(tokens) $(grep -c '"overall":"ready"' <<< "$status")"
assert_contains "the row says to enter the ID and the secret" "$status" \
  '"suitecrm_signin":{"status":"error","message":"The link'"'"'s client ID or secret is not set, so every sync fails. Enter both below and save. In a Customer Kit, ask Clouve support to restart LimeSurvey: its start sets both."}'
ls_sql "$DB" "INSERT INTO lime_plugin_settings (plugin_id, model, model_id, \`key\`, value) VALUES ($PLUGIN_ID, NULL, NULL, 'oauth_cc_client_secret', '$saved_secret')" >/dev/null
assert_eq "with the secret back, the status is ready again" "1" "$(status_of | grep -c '"overall":"ready"')"
assert_eq "no token the stand-in gave is left open at the end" "0" "$(tokens_open)"
whole_log "$A"
assert_eq "the container's log holds no password at the end" "0" "$(ls_secrets_in "$DOCKER_LOG")"

echo
if [ "$FAILED" -eq 0 ]; then
  printf '%sLimeSurvey plugin checks passed.%s\n' "$GREEN" "$RESET"
  exit 0
fi
printf '%sLimeSurvey plugin checks failed.%s\n' "$RED" "$RESET"
exit 1
