#!/bin/bash

# ============================================================================
# The SuiteCRM plugin's plan is the sync's own dry run (D503-868, 912, 934)
# ============================================================================
# The plan (SuiteCRMIntegration::surveyPlan()) says what each SuiteCRM field gets from the LimeSurvey rows mapped to
# it, and the LimeSurvey skill's crm-link.sh asks it before it promises the owner anything. It reads the mappings, the
# questions and SuiteCRM's fields through the sync's own loaders, runs the sync's own transformResponse() on answer
# sets made from the survey's own questions (rawSamples(), read by the sync's own answersOfRow()), at fixed instants
# (planContexts()), and planOfRuns() reads what came of each row from the runs' traces. limesurvey-plugin.test.sh runs
# it whole on LimeSurvey; this test runs its parts with no LimeSurvey:
#   - Three named cases that a separate table of rules got wrong: a multiple choice and an array's rows give a
#     SuiteCRM list field (enum) nothing, so the plan says they never arrive and the sync logs a partial entry; a typed
#     answer that isn't a number leaves a number field empty, so the plan says it can, and the sync makes no record
#     whose only field is null.
#   - Three named cases of inputs a plan made by hand missed (D503-912): an auto value made from the clock to a date
#     and a datetime field at two instants; two auto rules on one field, the first on a question with no field in the
#     response, which the sync takes last, and so does the plan; a list's Other typed as spaces only, which trim leaves
#     empty.
#   - RV-BILL2's cases (D503-934): a question that maps one field twice, a row with no rule and one with auto_uuid, in
#     both orders, with and without a default on the field: the sync sends the UUID, and the plan names the auto row
#     and says the other row never arrives; a question that maps email1 twice, with no rule and with email_domain: the
#     sync sends the address through the first row, and the plan says the second never arrives.
#   - rawSamples() and responseByCodes(), the plan's sweep of a question's stored values and the sync's mapping of a
#     row to codes, on their own.
#   - The date and datetime casts read an int (what auto_timestamp makes) as a Unix time, and a typed answer of digits
#     as before (D503-919).
#   - The differential test (tests/lib/limesurvey-plan-diff.php): every question type x every SuiteCRM field type the
#     transformer tells apart x every rule, on answers written here: what planOfRuns() reads from the traces against
#     what transformResponse()'s records and partial entries say, an auto value in planContexts() against the inputs
#     the test fixes and a real sync's, and the order of two auto rules on one field. Zero disagreements is the bar.
#   - The guard (tests/lib/limesurvey-plan-inputs.php): every input from outside the response that the sync's field
#     path reads is one planContexts() sweeps, config, or one the guard allowlists with its reason; PLAN_SWEEP against
#     a dense sweep in two time zones; surveyPlan() reads its config through the sync's own loaders alone; no
#     allowed call brings in the request's language or the respondent's order of the questions (D503-987, 988); and inputs
#     and loaders planted in copies of the files make it fail.
# The transformer runs on its own, from this checkout, in PHP with no network (--image picks the PHP image: the
# LimeSurvey image's own is the one the plugin runs on, php:8.3-cli the default). No LimeSurvey or SuiteCRM runs.
#
# Usage: bash tests/limesurvey-plugin-plan.test.sh [--image <php image>]
# ============================================================================

# shellcheck disable=SC2016  # PHP code in single quotes, for PHP to read
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN="$SCRIPT_DIR/../apps/limesurvey/image/installer/SuiteCRMIntegration"
CLASSES="$PLUGIN/classes"
IMAGE="${PHP_IMAGE:-php:8.3-cli}"
while [ $# -gt 0 ]; do
  case "$1" in
    --image) IMAGE="${2:?--image needs a PHP image}"; IMAGE="${IMAGE#limesurvey=}"; shift 2 ;;
    *) echo "Usage: bash tests/limesurvey-plugin-plan.test.sh [--image <php image>]" >&2; exit 2 ;;
  esac
done

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
FAILED=0
pass() { printf '  %bPASS%b %s\n' "$GREEN" "$NC" "$1"; }
fail() { printf '  %bFAIL%b %s\n' "$RED" "$NC" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

command -v docker > /dev/null || { echo "This test needs Docker." >&2; exit 2; }
docker image inspect "$IMAGE" > /dev/null 2>&1 || docker pull -q "$IMAGE" > /dev/null || { echo "Can't get $IMAGE" >&2; exit 2; }

# php ARGS...: PHP in $IMAGE, no network, with the plugin's classes at /p, the plugin at /c and tests/lib at /t, all
# read-only.
php() {
  docker run ${HOG_CPUSET:+--cpuset-cpus="$HOG_CPUSET"} --rm --network none -v "$CLASSES:/p:ro" -v "$PLUGIN:/c:ro" \
    -v "$SCRIPT_DIR/lib:/t:ro" \
    --entrypoint php "$IMAGE" "$@"
}

# one QTYPE FTYPE ANSWER...: question 1 (type QTYPE) to Cases: f (type FTYPE); the plan of its runs on each ANSWER
# (readableAnswers()'s JSON) and on no answer, then the sync's data and partial entries for the first ANSWER, as JSON.
one() {
  php -r '
require "/p/DataTransformer.php";
require "/t/limesurvey-plan-run.php";
$t = new SuiteCRMDataTransformer();
$maps = [1 => [["crm_module" => "Cases", "crm_field_name" => "f", "transform_rule" => "", "row" => 0]]];
$qs = [1 => ["qid" => 1, "title" => "q1", "type" => $argv[1], "question" => "Question 1"]];
$fields = ["Cases" => ["f" => ["type" => $argv[2]]]];
$sets = [[1 => plan_answer(null, [], 1)]];
foreach (array_slice($argv, 3) as $json) { $sets[] = [1 => json_decode($json, true) + ["question" => "Question 1", "order" => 1]]; }
$plan = plan_run($t, $maps, $qs, $fields, $sets)["Cases"]["f"] ?? null;
$r = $t->transformResponse([], $maps, $qs, $fields, ["surveyId" => 5, "responseId" => 9], $sets[1]);
echo json_encode(["never" => $plan["never"], "can_empty" => $plan["can_empty"], "why" => $plan["why"]]), " ",
    json_encode(["data" => $r["data"], "empty" => $r["empty"]]), "\n";' -- "$@" 2>&1
}

echo "Three cases a separate table of rules got wrong (RV-ACC1's review of bundle 1 round 4)"
assert_eq "a multiple choice to a list field (enum): never arrives, and the sync logs why, with no record" \
  '{"never":["1:0"],"can_empty":[],"why":{"1:0":["type"]}} {"data":[],"empty":{"Cases":[[1,"f","type","","enum"]]}}' \
  "$(one M enum '{"raw":["A1","A2"],"lines":["Red","Blue"],"inline":true}' '{"raw":["A1"],"lines":["Red"],"inline":true}')"
assert_eq "an array's rows to a list field: the same" \
  '{"never":["1:0"],"can_empty":[],"why":{"1:0":["type"]}} {"data":[],"empty":{"Cases":[[1,"f","type","","enum"]]}}' \
  "$(one F enum '{"raw":null,"lines":["Quality: Good","Price: Fair"],"inline":false}')"
assert_eq "a typed answer that isn't a number, to a number field: the plan says it can leave the field empty, and the sync makes no record with a null in it" \
  '{"never":[],"can_empty":["1:0"],"why":{"1:0":["type"]}} {"data":[],"empty":{"Cases":[[1,"f","type","","int"]]}}' \
  "$(one S int '{"raw":"about ten","lines":["about ten"],"inline":false}' '{"raw":"12","lines":["12"],"inline":false}')"
assert_eq "and a typed number there arrives as a number" \
  '{"never":[],"can_empty":["1:0"],"why":{"1:0":["type"]}} {"data":{"Cases":{"f":12}},"empty":[]}' \
  "$(one S int '{"raw":"12","lines":["12"],"inline":false}' '{"raw":"about ten","lines":["about ten"],"inline":false}')"

# inputs CASE: one of D503-912's cases, on the plan and the sync; prints what each says, in one line.
inputs() {
  php -r '
require "/p/DataTransformer.php";
require "/t/limesurvey-plan-run.php";
$t = new SuiteCRMDataTransformer();
$a = function ($raw, $lines, $order) { return ["raw" => $raw, "lines" => $lines, "inline" => false, "question" => "Q", "order" => $order]; };
$sync = function (array $maps, array $types, array $fields, array $answers, array $ctx = []) use ($t) {
    $questions = [];
    foreach ($types as $q => $type) { $questions[$q] = ["qid" => $q, "title" => "q$q", "type" => $type]; }
    $mappings = [];
    foreach ($maps as $q => [$field, $rule]) { $mappings[$q] = [["crm_module" => "Cases", "crm_field_name" => $field, "transform_rule" => $rule, "row" => 0]]; }
    $defs = [];
    foreach ($fields as $f => $type) { $defs[$f] = ["type" => $type]; }
    return $t->transformResponse([], $mappings, $questions, ["Cases" => $defs], $ctx + ["surveyId" => 5, "responseId" => 9], $answers);
};
// The plan of Cases: FIELD for the same mappings, from runs on $sets in $contexts (planContexts(5) when null: every
// instant and other input it sweeps).
$plan = function (array $maps, array $types, array $fields, array $sets, string $field, ?array $contexts = null) use ($t) {
    $questions = [];
    foreach ($types as $q => $type) { $questions[$q] = ["qid" => $q, "title" => "q$q", "type" => $type]; }
    $mappings = [];
    foreach ($maps as $q => [$f, $rule]) { $mappings[$q] = [["crm_module" => "Cases", "crm_field_name" => $f, "transform_rule" => $rule, "row" => 0]]; }
    $defs = [];
    foreach ($fields as $f => $type) { $defs[$f] = ["type" => $type]; }
    return plan_run($t, $mappings, $questions, ["Cases" => $defs], $sets, $contexts ?? SuiteCRMDataTransformer::planContexts(5))["Cases"][$field] ?? null;
};
$shown = function ($v) { return $v === null ? "none" : (preg_match("/^\d{4}-\d{2}-\d{2}$/", $v) ? "a date" : (preg_match("/^[0-9a-f]{8}-[0-9a-f]{4}-/", $v) ? "a UUID" : "other")); };
switch ($argv[1]) {
    case "clock":
        date_default_timezone_set("UTC");
        foreach (["date", "datetime"] as $type) {
            $p = $plan([1 => ["f", "auto_timestamp"], 2 => ["name", ""]], [1 => "S", 2 => "S"], ["f" => $type, "name" => "name"],
                [[2 => $a("Broken printer", ["Broken printer"], 2)]], "f");
            echo "$type: ", json_encode(["never" => $p["never"], "can_empty" => $p["can_empty"], "why" => $p["why"]]);
            foreach ([1801000000, 1801500000] as $now) {
                $r = $sync([1 => ["f", "auto_timestamp"], 2 => ["name", ""]], [1 => "S", 2 => "S"], ["f" => $type, "name" => "name"],
                    [2 => $a("Broken printer", ["Broken printer"], 2)], ["now" => $now]);
                echo " at $now: ", $r["data"]["Cases"]["f"] ?? "empty";
            }
            echo "; ";
        }
        break;
    case "cast":
        date_default_timezone_set("UTC");
        foreach (["date" => "Y-m-d", "datetime" => "Y-m-d H:i:s"] as $type => $format) {
            echo "$type:";
            foreach ([1801000000, 1801500000] as $now) {
                echo " ", $now, " ", var_export($t->transformValue($now, "S", ["type" => $type]), true), ",";
            }
            foreach (["1801000000", "1801500000"] as $typed) {
                $before = strtotime($typed);
                echo " typed $typed ", $t->transformValue($typed, "S", ["type" => $type]) === ($before === false ? null : date($format, $before))
                    ? "as before" : "changed", ",";
            }
            echo " typed 2024-05-01 ", var_export($t->transformValue("2024-05-01", "S", ["type" => $type]), true), "; ";
        }
        break;
    case "order":
        foreach ([null, 100001] as $place) {
            $answers = [20 => $a(null, [], 100002), 30 => $a("Broken printer", ["Broken printer"], 100003)];
            if ($place !== null) { $answers[10] = $a(null, [], $place); }
            $p = $plan([10 => ["f", "auto_date"], 20 => ["f", "auto_uuid"], 30 => ["name", ""]], [10 => "X", 20 => "S", 30 => "S"],
                ["f" => "varchar", "name" => "name"], [$answers], "f");
            $r = $sync([10 => ["f", "auto_date"], 20 => ["f", "auto_uuid"], 30 => ["name", ""]], [10 => "X", 20 => "S", 30 => "S"],
                ["f" => "varchar", "name" => "name"], $answers);
            echo $place === null ? "no field" : "a field", ": plan ", $p["auto"], " never ", json_encode($p["never"]),
                ", sync ", $shown($r["data"]["Cases"]["f"] ?? null), "; ";
        }
        break;
    case "other":
        // The plan runs the options of a list and its Other typed (rawSamples() has spaces only among them: the guard checks).
        $p = $plan([1 => ["description", "trim"]], [1 => "L"], ["description" => "varchar"],
            [[1 => $a("A1", ["Red"], 1)], [1 => $a("-oth-", ["   "], 1)], [1 => $a("-oth-", ["Ann"], 1)]], "description", [SuiteCRMDataTransformer::planContexts(5)[0]]);
        $r = $sync([1 => ["description", "trim"]], [1 => "L"], ["description" => "varchar"], [1 => $a("-oth-", ["   "], 1)]);
        echo json_encode(["never" => $p["never"], "can_empty" => $p["can_empty"], "why" => $p["why"]]), " ",
            json_encode(["data" => $r["data"], "empty" => $r["empty"]]);
        break;
    case "double":
        // RV-BILL2 (D503-934): question 10 maps Leads: description twice, one row with no rule and one with auto_uuid.
        $q = [10 => ["qid" => 10, "type" => "T", "title" => "Q10"], 11 => ["qid" => 11, "type" => "S", "title" => "Q11"]];
        foreach (["no rule first" => [[], ["transform_rule" => "auto_uuid"]], "auto_uuid first" => [["transform_rule" => "auto_uuid"], []]] as $case => $rows) {
            foreach ([[], ["default" => "Imported"]] as $def) {
                $fields = ["Leads" => ["description" => ["type" => "text"] + $def, "last_name" => ["type" => "varchar"]]];
                $maps = [10 => [], 11 => [["crm_module" => "Leads", "crm_field_name" => "last_name", "row" => 0]]];
                foreach ($rows as $i => $r) { $maps[10][] = ["crm_module" => "Leads", "crm_field_name" => "description", "row" => $i] + $r; }
                $sets = [[10 => $a("note", ["note"], 1), 11 => $a("Lee", ["Lee"], 2)], [11 => $a("Lee", ["Lee"], 2)]];
                $d = $t->transformResponse([], $maps, $q, $fields, ["surveyId" => 5, "responseId" => 9], $sets[0])["data"]["Leads"]["description"] ?? null;
                $p = plan_short(plan_run($t, $maps, $q, $fields, $sets, SuiteCRMDataTransformer::planContexts(5))["Leads"]["description"] ?? null);
                echo $case, $def ? " with a default" : "", ": sync ", $d === null ? "nothing" : (preg_match("/^[0-9a-f]{8}-/", $d) ? "a UUID" : json_encode($d)),
                    ", plan auto ", $p["auto"], " never ", json_encode($p["never"]), " why ", json_encode($p["why"]), " fills ", $p["fills"], "; ";
            }
        }
        break;
    case "email":
        // RV-BILL2, case B: question 10 maps email1 twice, with no rule and with email_domain; the plan runs what can be typed.
        $q = [10 => ["qid" => 10, "type" => "S", "title" => "Q10"]];
        $fields = ["Leads" => ["email1" => ["type" => "email"]]];
        $maps = [10 => [["crm_module" => "Leads", "crm_field_name" => "email1", "row" => 0],
                        ["crm_module" => "Leads", "crm_field_name" => "email1", "transform_rule" => "email_domain", "row" => 1]]];
        $sets = [];
        foreach (SuiteCRMDataTransformer::TYPED_SAMPLES as $text) { $sets[] = [10 => $a($text, [$text], 1)]; }
        $sync = $t->transformResponse([], $maps, $q, $fields, ["surveyId" => 5, "responseId" => 9], [10 => $a("ann@example.com", ["ann@example.com"], 1)]);
        echo "sync ", json_encode($sync["data"]), ", plan ", json_encode(plan_short(plan_run($t, $maps, $q, $fields, $sets)["Leads"]["email1"] ?? null));
        break;
    case "samples":
        // rawSamples(): the stored values of a question, by the columns and codes its field map and answers give.
        $n = function (array $rows) { return count($rows); };
        echo "S ", $n(SuiteCRMDataTransformer::rawSamples("S", [["1X2X3", "", 0]])),
            ", D ", json_encode(SuiteCRMDataTransformer::rawSamples("D", [["1X2X3", "", 0]])),
            ", L ", $n(SuiteCRMDataTransformer::rawSamples("L", [["1X2X3", "", 0], ["1X2X3other", "other", 0]], [0 => ["A1", "A2"]])),
            ", M ", json_encode(SuiteCRMDataTransformer::rawSamples("M", [["1X2X4SQ1", "SQ1", 0], ["1X2X4SQ2", "SQ2", 0]])),
            ", X ", json_encode(SuiteCRMDataTransformer::rawSamples("X", [["1X2X5", "", 0]])),
            ", R7 ", json_encode(SuiteCRMDataTransformer::rawSamples("R", [["1X2X6", "", 0]], [0 => ["I1", "I2"]])),
            ", R6 ", json_encode(SuiteCRMDataTransformer::rawSamples("R", [["1X2X6R1", "1", 0], ["1X2X6R2", "2", 0]], [0 => ["I1", "I2"]]));
        $cols = [];
        for ($i = 1; $i <= 40; $i++) { $cols[] = ["1X2X6SQ$i", "SQ$i", 0]; }
        echo ", an array of 40 rows: ", $n(SuiteCRMDataTransformer::rawSamples("F", $cols, [0 => ["A1", "A2", "A3"]]));
        for ($i = 41; $i <= 100; $i++) { $cols[] = ["1X2X6SQ$i", "SQ$i", 0]; }
        echo ", of 100: ", $n(SuiteCRMDataTransformer::rawSamples("F", $cols, [0 => ["A1", "A2", "A3"]])), " (cap ", SuiteCRMDataTransformer::RAW_SAMPLES_CAP, ")";
        break;
    case "codes":
        // responseByCodes(): a row by the codes of its questions, as getResponse() in LimeSurvey maps it.
        $map = ["id" => ["fieldname" => "id"], "1X2X3" => ["qid" => 3, "title" => "Q1", "aid" => ""],
                "1X2X4SQ1" => ["qid" => 4, "title" => "Q2", "aid" => "SQ1"], "1X2X7" => ["qid" => 7, "title" => "Q2_SQ1", "aid" => ""],
                "1X2X8" => ["qid" => 8, "title" => "", "aid" => ""]];
        echo json_encode(SuiteCRMDataTransformer::responseByCodes($map, ["id" => 9, "1X2X3" => "a", "1X2X4SQ1" => "Y", "1X2X7" => "b", "1X2X8" => "c"]));
        break;
}
echo "\n";' -- "$1" 2>&1
}

echo
echo "Three cases of inputs a plan made by hand missed (RV-KITRB1's review of round 5, D503-912)"
assert_eq "an auto value made from the clock (auto_timestamp), to a date and a datetime field, at an instant outside a window and one inside: the sync sends that instant's date both times, and the plan, which tries both, says it always arrives" \
  'date: {"never":[],"can_empty":[],"why":[]} at 1801000000: 2027-01-26 at 1801500000: 2027-02-01; datetime: {"never":[],"can_empty":[],"why":[]} at 1801000000: 2027-01-26 21:46:40 at 1801500000: 2027-02-01 16:40:00; ' \
  "$(inputs clock)"
assert_eq "two auto rules on one field, the first question with no field in the response: the sync takes it last, and so does the plan; with a field, first on both" \
  'no field: plan 20:0 never ["10:0"], sync a UUID; a field: plan 10:0 never ["20:0"], sync a date; ' "$(inputs order)"
assert_eq "a list's Other typed as spaces only, with trim: the plan says it can leave the field empty, and the sync logs why" \
  '{"never":[],"can_empty":["1:0"],"why":{"1:0":["rule"]}} {"data":[],"empty":{"Cases":[[1,"description","rule","trim","varchar"]]}}' \
  "$(inputs other)"
echo
echo "RV-BILL2's cases (D503-934): one question that maps a field twice"
assert_eq "a row with no rule and one with auto_uuid on one field, in both orders, with and without a default: the sync sends the UUID, and the plan names the auto row, says the other never arrives (why auto) and that the field is always filled" \
  'no rule first: sync a UUID, plan auto 10:1 never ["10:0"] why {"10:0":["auto"]} fills always; no rule first with a default: sync a UUID, plan auto 10:1 never ["10:0"] why {"10:0":["auto"]} fills always; auto_uuid first: sync a UUID, plan auto 10:0 never ["10:1"] why {"10:1":["auto"]} fills always; auto_uuid first with a default: sync a UUID, plan auto 10:0 never ["10:1"] why {"10:1":["auto"]} fills always; ' \
  "$(inputs double)"
assert_eq "email1 with no rule and with email_domain: the sync sends the address through the first row; the plan says the first can leave the field empty (an answer that isn't an address) and the second never arrives" \
  'sync {"Leads":{"email1":"ann@example.com"}}, plan {"mode":"one","auto":null,"never":["10:1"],"can_empty":["10:0"],"why":{"10:0":["type"],"10:1":["rule","type"]},"fills":"some"}' \
  "$(inputs email)"

echo
echo "The plan's sweep of stored values, and the sync's mapping of a row to codes"
assert_eq "rawSamples(): every typed sample, a date's two stored instants, a list's options and its Other (typed, spaces only, empty), a multiple choice's options alone and together (each row once), nothing for a text display, a ranking's first item alone and every item in order (LimeSurvey 7's one column, 6's column per place); an array of 40 rows whole, and one of 100 held to the cap with one row more, so the plan knows" \
  'S 16, D [{"1X2X3":"2024-05-01 00:00:00"},{"1X2X3":"2024-05-01 09:30:00"}], L 19, M [{"1X2X4SQ1":"Y"},{"1X2X4SQ2":"Y"},{"1X2X4SQ1":"Y","1X2X4SQ2":"Y"}], X [], R7 [{"1X2X6":"[\"I1\"]"},{"1X2X6":"[\"I1\",\"I2\"]"}], R6 [{"1X2X6R1":"I1"},{"1X2X6R1":"I1","1X2X6R2":"I2"}], an array of 40 rows: 121, of 100: 257 (cap 256)' \
  "$(inputs samples)"
assert_eq "responseByCodes(): a column becomes its question's code, with _ and the subquestion's; a code already taken, an empty one and a column with no question keep the column's name" \
  '{"id":9,"Q1":"a","Q2_SQ1":"Y","1X2X7":"b","1X2X8":"c"}' "$(inputs codes)"

echo
echo "A Unix time to a date or datetime field (D503-919)"
assert_eq "auto_timestamp's value (an int) is read as that instant, outside a window and inside one; a typed answer of digits keeps the cast it had, and a typed date stays that date" \
  "date: 1801000000 '2027-01-26', 1801500000 '2027-02-01', typed 1801000000 as before, typed 1801500000 as before, typed 2024-05-01 '2024-05-01'; datetime: 1801000000 '2027-01-26 21:46:40', 1801500000 '2027-02-01 16:40:00', typed 1801000000 as before, typed 1801500000 as before, typed 2024-05-01 '2024-05-01 00:00:00'; " \
  "$(inputs cast)"

echo
echo "The differential test: the plan from the traces against the sync, for every question type, field type and rule"
out="$(php /t/limesurvey-plan-diff.php /p/DataTransformer.php 2>&1)"
rc=$?
fails="$(grep -c '^FAIL ' <<< "$out")"
summary="$(grep -E '^checked [0-9]+ combinations' <<< "$out")"
if [ "$rc" -eq 0 ] && [ "$fails" -eq 0 ] && [[ "$summary" =~ ^checked\ ([0-9]+)\ combinations,\ 0\ failed$ ]] && [ "${BASH_REMATCH[1]}" -ge 10000 ]; then
  pass "zero disagreements ($summary)"
else
  fail "the plan and the sync disagree (exit $rc): ${summary:-no summary line}"
  grep -E '^(FAIL |PHP |Fatal|Warning)' <<< "$out" | head -40 | sed 's/^/       /'
fi

echo
echo "The guard: every input the sync's field path reads is swept, config or allowlisted, and the plan reads config through the sync's loaders alone"
out="$(php -d memory_limit=1G /t/limesurvey-plan-inputs.php /p/DataTransformer.php /c/SuiteCRMIntegration.php 2>&1)"
rc=$?
fails="$(grep -c '^FAIL ' <<< "$out")"
summary="$(grep -E '^inputs: [0-9]+ checks' <<< "$out")"
if [ "$rc" -eq 0 ] && [ "$fails" -eq 0 ] && [[ "$summary" =~ ^inputs:\ ([0-9]+)\ checks,\ 0\ failed$ ]] && [ "${BASH_REMATCH[1]}" -ge 150 ]; then
  pass "every input is swept, config or allowlisted, the sweep's values hold, the plan's config comes through the sync's loaders, and planted inputs and loaders fail ($summary)"
else
  fail "the guard found an input the plan doesn't sweep, or config it reads on its own (exit $rc): ${summary:-no summary line}"
  grep -E '^(FAIL |PHP |Fatal|Warning)' <<< "$out" | head -40 | cut -c1-300 | sed 's/^/       /'
fi

echo
if [ "$FAILED" -eq 0 ]; then printf '%bThe plan and the sync agree.%b\n' "$GREEN" "$NC"; exit 0; fi
printf '%bThe plan and the sync disagree.%b\n' "$RED" "$NC"; exit 1
