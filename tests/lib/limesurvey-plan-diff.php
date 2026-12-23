<?php
/**
 * The differential test of the SuiteCRM plugin's plan against its sync (D503-868, D503-912, D503-934; bundle 1 rounds 5
 * to 7).
 *
 * The plan (SuiteCRMIntegration::surveyPlan()) is the sync's own dry run: it runs transformResponse() on answer sets,
 * in each of planContexts()'s contexts, and planOfRuns() reads what came of each mapping from the runs' traces: 'never'
 * (none of a row's answers arrive in the field), 'can_empty' (some answered ones leave the field empty), the mode
 * ('auto', 'one' or 'all') and why. On LimeSurvey the answer sets come from the survey's own questions
 * (limesurvey-plugin.test.sh runs that whole); here, without LimeSurvey, they are this file's own, and this file checks
 * that what the plan reads from the traces is what the sync's records and its 'partial' entries say:
 *   for every LimeSurvey question type x every SuiteCRM field type the transformer tells apart x every rule (and no
 *   rule), on a fixed set of answers per type, written here,
 *   - never      <=> no answered answer arrives in the field;
 *   - can_empty  <=> some answered answers arrive and some don't;
 *   - otherwise  <=> every answered answer arrives;
 *   - each answer that doesn't arrive makes no record (the field is the module's only one) and a 'partial' entry
 *     that names the question, the field and the step that left it empty, and those steps are the plan's 'why';
 *   - an answer that arrives makes a record and no entry, and an empty answer makes neither;
 *   - an auto rule fills the field alone, or, when its value doesn't fit, leaves it empty with an entry: the plan runs
 *     in the plugin's own contexts (planContexts()), and its verdict must hold at the values this file writes apart
 *     from them: two instants (one inside the 67.5-hour windows in which strtotime() reads a Unix time as a date, one
 *     outside), two random parts for auto_number, two UUIDs, two survey and response ids, and the clock and random
 *     values of a real sync;
 *   - two answered questions on one field: every one on a text field (the plan's join), the first on any other;
 *   - two auto rules on one field, the first question with no field in the response (it goes last) or with a place
 *     before or after the second's: the plan's auto row is the one the sync takes.
 * One line per failed combination ("FAIL ..."), then "checked <n> combinations, <f> failed". Exit 1 on any failure.
 *
 * Usage: php limesurvey-plan-diff.php <path to the plugin's classes/DataTransformer.php>
 */

require $argv[1];
date_default_timezone_set('UTC');

$t = new SuiteCRMDataTransformer();
$checked = 0;
$failed = 0;
function diff_fail(string $what): void
{
    global $failed;
    $failed++;
    if ($failed <= 60) {
        echo "FAIL $what\n";
    }
}

// The answers, as readableAnswers() gives them: [raw, lines, inline]. Each family takes each step's both ways where its
// type can: a number and a word, a date and not, one, two and three words, an address and a broken one.
$typed = [];
// Typed text can be anything, so it also has words whose rule leaves a number, a date or an address.
foreach (['Bo', 'Bo Yu', 'Mia Rose Lee', '7', '1999-12-31', 'bo@example.org', 'bo@', '@example.org', '  ', 'Bo 7 Yu',
    'Bo 1999-12-31 Yu', 'Bo bo@example.org Yu', 'bo@7', 'bo@1999-12-31', '7@example.org', '1999-12-31@example.org'] as $s) {
    $typed[] = [$s, [$s], false];
}
$families = [
    'typed' => $typed,
    // A list: its code (letters and digits only), and its option's text, which LimeSurvey's editor cleans of markup
    // and spaces at both ends.
    'list' => [['B2', ['Bo'], false], ['3', ['Bo Yu'], false], ['1999', ['Mia Rose Lee'], false],
               ['B2', ['bo@'], false], ['3', ['@example.org'], false], ['B2', ['bo@example.org'], false]],
    // A list with Other: also what the respondent typed for it (anything, spaces only too), or LimeSurvey's word Other.
    'list_other' => [['B2', ['Bo'], false], ['3', ['Bo Yu'], false], ['1999', ['Mia Rose Lee'], false],
               ['B2', ['bo@'], false], ['3', ['@example.org'], false], ['B2', ['bo@example.org'], false],
               ['-oth-', ['  '], false], ['-oth-', ['Bo Yu'], false], ['-oth-', ['7'], false], ['-oth-', ['bo@'], false],
               ['-oth-', ['Other'], false]],
    'yesno' => [['Y', ['Yes'], false], ['N', ['No'], false]],
    'gender' => [['M', ['Male'], false], ['F', ['Female'], false]],
    'scale' => [['2', ['2'], false], ['4', ['4'], false]],
    'date' => [['1999-12-31 00:00:00', ['31.12.1999'], false]],
    'number' => [['7.0000000000', ['7'], false], ['-0.5000000000', ['-0.5'], false]],
    'language' => [['de', ['de'], false], ['de-informal', ['de-informal'], false]],
    'file' => [['[{"name":"a.txt","size":"1","title":"","comment":""}]', ['a.txt (1 KB ) '], false]],
    'choices' => [[['B2'], ['Bo'], true], [['B2', '3'], ['Bo', 'Cy'], true], [['B2', '3', '1999'], ['Bo', 'Cy', 'Di'], true],
                  [[], ['Other: bo@'], true], [['B2'], ['bo@example.org'], true], [[], ['Other:   '], true],
                  [[], ['Other'], true]],
    'rows' => [[null, ['Age: Bo'], false], [null, ['Age: Mia Rose Lee'], false], [null, ['Age: 7', 'City: Bo'], false],
               [null, ['Mail: bo@'], false]],
    'ranking' => [['["B2","3"]', ['Rank 1: Bo', 'Rank 2: Cy'], false], ['["B2"]', ['Rank 1: bo@'], false],
                  [null, ['Rank 1: Bo'], false]],
    'none' => [],
];
// Every question type LimeSurvey has, by its family.
$types = [
    'S' => 'typed', 'T' => 'typed', 'U' => 'typed', '*' => 'typed',
    'L' => 'list_other', '!' => 'list_other', 'O' => 'list',
    'Y' => 'yesno', 'G' => 'gender', '5' => 'scale', 'D' => 'date', 'N' => 'number', 'I' => 'language', '|' => 'file',
    'M' => 'choices', 'P' => 'choices',
    'A' => 'rows', 'B' => 'rows', 'C' => 'rows', 'E' => 'rows', 'F' => 'rows', 'H' => 'rows', '1' => 'rows',
    ':' => 'rows', ';' => 'rows', 'Q' => 'rows', 'K' => 'rows',
    'R' => 'ranking', 'X' => 'none',
];
// The SuiteCRM field types: every one the transformer tells apart, and some it treats as any other.
$fieldTypes = ['varchar', 'name', 'phone', 'url', 'char', 'text', 'longtext', 'enum', 'radioenum', 'dynamicenum',
    'multienum', 'bool', 'int', 'integer', 'float', 'decimal', 'currency', 'date', 'datetime', 'datetimecombo', 'email',
    'relate'];
$rules = array_merge([''], array_keys(SuiteCRMDataTransformer::TRANSFORM_RULES));

function diff_answer(array $a, int $order): array
{
    return ['raw' => $a[0], 'lines' => $a[1], 'inline' => $a[2], 'question' => "Question $order", 'order' => $order];
}

/**
 * One answer set through the sync: question 1 (type $qt) answered with $answer (null: not answered) to Cases: f (type
 * $ft) with $rule, and, when $extra is given, question 2 (type S) answered with it to the same field without a rule.
 * $ctx adds to the sync's context (an auto value's inputs). Returns [the field's value or null, whether Cases has a
 * record, Cases' 'partial' entries].
 */
function diff_sync($t, string $qt, string $ft, string $rule, ?array $answer, ?array $extra = null, array $ctx = []): array
{
    $questions = [1 => ['qid' => 1, 'title' => 'q1', 'type' => $qt, 'question' => 'Question 1', 'order' => 1],
                  2 => ['qid' => 2, 'title' => 'q2', 'type' => 'S', 'question' => 'Question 2', 'order' => 2]];
    $mappings = [1 => [['crm_module' => 'Cases', 'crm_field_name' => 'f', 'transform_rule' => $rule]]];
    $answers = [1 => $answer === null ? ['raw' => null, 'lines' => [], 'inline' => false, 'question' => 'Question 1', 'order' => 1]
                                      : diff_answer($answer, 1)];
    if ($extra !== null) {
        $mappings[2] = [['crm_module' => 'Cases', 'crm_field_name' => 'f', 'transform_rule' => '']];
        $answers[2] = diff_answer($extra, 2);
    }
    $r = $t->transformResponse([], $mappings, $questions, ['Cases' => ['f' => ['type' => $ft, 'len' => 255]]],
        $ctx + ['surveyId' => 5, 'responseId' => 9], $answers);
    $has = isset($r['data']['Cases']);
    return [$has && array_key_exists('f', $r['data']['Cases']) ? $r['data']['Cases']['f'] : null, $has, $r['empty']['Cases'] ?? []];
}

/**
 * The inputs this test gives an auto rule's value, written apart from the plugin's own (its PLAN_SWEEP): two instants for
 * a rule that reads the clock (1801500000 is inside a window in which strtotime() reads a Unix time as a date, 1801000000
 * isn't), with two random parts for auto_number (0130 is read as a time zone, 8888 isn't); two UUIDs (digits only, and
 * letters); two survey and response ids.
 */
function diff_auto_inputs(string $rule): array
{
    $instants = [1801000000, 1801500000];
    switch ($rule) {
        case 'auto_number':
            $out = [];
            foreach ($instants as $now) {
                foreach ([130, 8888] as $suffix) {
                    $out[] = ['now' => $now, 'autoSuffix' => $suffix];
                }
            }
            return $out;
        case 'auto_date':
        case 'auto_datetime':
        case 'auto_timestamp':
            return [['now' => $instants[0]], ['now' => $instants[1]]];
        case 'auto_uuid':
            return [['uuidBytes' => str_repeat("\x98\x76", 8)], ['uuidBytes' => str_repeat("\xfe\xdc", 8)]];
        case 'auto_survey_ref':
            return [['surveyId' => 5, 'responseId' => 9], ['surveyId' => 654321, 'responseId' => 7654321]];
    }
    return [[]];
}

function diff_label(string $qt, string $ft, string $rule): string
{
    return "type $qt on $ft" . ($rule === '' ? '' : " with $rule");
}

/**
 * The plan of Cases: f, as surveyPlan() makes it: transformResponse() with a trace on each answer set (question id =>
 * answer) in each context, then planOfRuns(). $entries: [question id, rule, question type, place or null]; each question
 * maps the field once, so its row is "id:0" and this gives the plan back by question id.
 */
function diff_plan($t, array $entries, string $ft, array $answerSets, ?array $contexts = null): array
{
    $questions = [];
    $mappings = [];
    foreach ($entries as [$qid, $rule, $qt]) {
        // As the sync's getQuestionInfo() gives a question: no 'order' (a question's place is its answer's).
        $questions[$qid] = ['qid' => $qid, 'title' => "q$qid", 'type' => $qt, 'question' => "Question $qid"];
        $mappings[$qid] = [['crm_module' => 'Cases', 'crm_field_name' => 'f', 'transform_rule' => $rule, 'row' => 0]];
    }
    $traces = [];
    foreach ($answerSets as $answers) {
        foreach ($contexts ?? [SuiteCRMDataTransformer::planContexts(5)[0]] as $ctx) {
            $trace = [];
            $t->transformResponse([], $mappings, $questions, ['Cases' => ['f' => ['type' => $ft, 'len' => 255]]], $ctx, $answers, $trace);
            $traces[] = $trace;
        }
    }
    $plan = $t->planOfRuns($traces)['Cases']['f'] ?? null;
    if ($plan === null) {
        return ['mode' => null, 'auto' => null, 'never' => [], 'can_empty' => [], 'why' => [], 'join' => null, 'rows' => []];
    }
    $qid = static function (string $row): int {
        return (int) explode(':', $row)[0];
    };
    $why = [];
    foreach ($plan['why'] as $row => $steps) {
        $why[$qid($row)] = $steps;
    }
    return ['mode' => $plan['mode'], 'auto' => $plan['auto'] === null ? null : $qid($plan['auto']),
        'never' => array_map($qid, $plan['never']), 'can_empty' => array_map($qid, $plan['can_empty']), 'why' => $why,
        'join' => $plan['join'], 'fills' => $plan['fills'], 'rows' => $plan['rows']];
}

/** No answer for question $qid at place $order. */
function diff_none(int $qid, ?int $order = null): array
{
    return ['raw' => null, 'lines' => [], 'inline' => false, 'question' => "Question $qid", 'order' => $order ?? $qid];
}

foreach ($types as $qt => $family) {
    foreach ($fieldTypes as $ft) {
        foreach ($rules as $rule) {
            $label = diff_label($qt, $ft, $rule);
            // The plan's runs: each of the family's answers and no answer; an auto rule's in the plugin's own contexts.
            $sets = [[1 => diff_none(1)]];
            foreach ($families[$family] as $answer) {
                $sets[] = [1 => diff_answer($answer, 1)];
            }
            $auto = $t->isAutoGenerateRule($rule);
            $plan = diff_plan($t, [[1, $rule, $qt, 1]], $ft, $sets, $auto ? SuiteCRMDataTransformer::planContexts(5) : null);
            $never = in_array(1, $plan['never'] ?? [], true);
            $canEmpty = in_array(1, $plan['can_empty'] ?? [], true);
            $why = $plan['why'][1] ?? [];
            sort($why);
            $checked++;
            if ($t->isAutoGenerateRule($rule)) {
                // An auto rule fills the field alone, answered or not; a second question's answer never arrives.
                $plan2 = diff_plan($t, [[1, $rule, $qt, 1], [2, '', 'S', 2]], $ft,
                    [[1 => diff_none(1), 2 => diff_answer($families['typed'][0], 2)]], SuiteCRMDataTransformer::planContexts(5));
                if (($plan2['mode'] ?? '') !== 'auto' || !in_array(2, $plan2['never'] ?? [], true)
                    || ($plan2['why'][2] ?? null) !== ['auto']) {
                    diff_fail("$label: the plan doesn't give the field to the auto rule alone");
                }
                // The value at each of the inputs this test fixes for the rule, then at the clock and random values
                // of a real sync (last): each arrives alone, or leaves an entry that names the rule.
                $outcomes = [];
                foreach (array_merge(diff_auto_inputs($rule), [[]]) as $ctx) {
                    $sync = diff_sync($t, $qt, $ft, $rule, null, $families['typed'][0], $ctx);
                    [$value, $has, $partial] = $sync;
                    if ($has && $value !== null && $value !== '' && $partial === []) {
                        $outcomes[] = 'arrived';
                    } elseif (!$has && $partial === [[1, 'f', 'value', $rule, $ft]]) {
                        $outcomes[] = 'empty';
                    } else {
                        $outcomes[] = 'odd';
                        diff_fail("$label: the auto value neither arrived alone nor left one entry: " . json_encode($sync));
                    }
                }
                $fixed = array_values(array_unique(array_slice($outcomes, 0, -1)));
                sort($fixed);
                $last = $outcomes[count($outcomes) - 1];
                $want = $never ? ['empty'] : ($canEmpty ? ['arrived', 'empty'] : ['arrived']);
                if ($fixed !== $want || (($never || $canEmpty) && $why !== ['value']) || (!$never && !$canEmpty && $why !== [])) {
                    diff_fail("$label: the auto value gave " . json_encode($outcomes) . ', planned as ' . json_encode($plan));
                }
                if (($never && $last !== 'empty') || (!$never && !$canEmpty && $last !== 'arrived')) {
                    diff_fail("$label: a real sync's auto value gave " . json_encode($last) . ', planned as ' . json_encode($plan));
                }
                continue;
            }
            $arrived = 0;
            $empty = 0;
            $steps = [];
            foreach ($families[$family] as $answer) {
                [$value, $has, $partial] = diff_sync($t, $qt, $ft, $rule, $answer);
                $in = $has && $value !== null && $value !== '';
                if ($in && $partial === []) {
                    $arrived++;
                } elseif (!$has && count($partial) === 1 && $partial[0][0] === 1 && $partial[0][1] === 'f'
                    && $partial[0][3] === $rule && $partial[0][4] === $ft && in_array($partial[0][2], ['rule', 'type'], true)) {
                    $empty++;
                    $steps[$partial[0][2]] = true;
                } else {
                    diff_fail("$label: answer " . json_encode($answer[0]) . " neither arrived alone nor left one entry: "
                        . json_encode([$value, $has, $partial]));
                }
            }
            $steps = array_keys($steps);
            sort($steps);
            if ($families[$family] === []) {
                if (!$never || $why !== ['none']) {
                    diff_fail("$label: a question with no answers, planned as " . json_encode($plan));
                }
            } elseif ($arrived === 0) {
                if (!$never || $canEmpty || $why !== $steps) {
                    diff_fail("$label: nothing arrived (left empty by " . json_encode($steps) . "), planned as " . json_encode($plan));
                }
            } elseif ($empty > 0) {
                if ($never || !$canEmpty || $why !== $steps) {
                    diff_fail("$label: $arrived arrived and $empty didn't (" . json_encode($steps) . "), planned as " . json_encode($plan));
                }
            } elseif ($never || $canEmpty) {
                diff_fail("$label: every answer arrived, planned as " . json_encode($plan));
            }
            // An empty answer makes nothing.
            [$value, $has, $partial] = diff_sync($t, $qt, $ft, $rule, null);
            if ($has || $partial !== []) {
                diff_fail("$label: an empty answer gave " . json_encode([$value, $has, $partial]));
            }
        }
    }
}

// The mode: two answered short-text questions on one field, with answers that each arrive there alone.
foreach ($fieldTypes as $ft) {
    $checked++;
    $fits = [];
    foreach ($families['typed'] as $answer) {
        [$value, $has] = diff_sync($t, 'S', $ft, '', $answer);
        if ($has && $value !== null && $value !== '') {
            $fits[] = [$answer, $value];
        }
    }
    if ($fits === []) {
        diff_fail("mode on $ft: no short-text answer arrives there");
        continue;
    }
    [$first, $firstValue] = $fits[0];
    [$second] = $fits[count($fits) > 1 ? 1 : 0];
    $plan = diff_plan($t, [[1, '', 'S', 1], [2, '', 'S', 2]], $ft, [[1 => diff_answer($first, 1), 2 => diff_answer($second, 2)]]);
    [$value] = diff_sync($t, 'S', $ft, '', $first, $second);
    if (($plan['mode'] ?? '') === 'all') {
        $want = 'Question 1: ' . $first[1][0] . $plan['join'] . 'Question 2: ' . $second[1][0];
        if ($value !== $want) {
            diff_fail("mode on $ft: planned 'all', but the sync gave " . json_encode($value));
        }
    } elseif (($plan['mode'] ?? '') === 'one') {
        if ($value !== $firstValue) {
            diff_fail("mode on $ft: planned 'one', but the sync gave " . json_encode($value) . ' for ' . json_encode($firstValue));
        }
    } else {
        diff_fail("mode on $ft: planned " . json_encode($plan));
    }
}

// The clock is the test's: a value made from the time follows the instant the context gives (D503-912's first case), so
// the instants above are the ones the sync used.
foreach ([1801000000, 1801500000] as $now) {
    // On a text field each value as it is made; auto_timestamp on a date or datetime field is that instant (D503-919).
    foreach ([['auto_date', 'varchar', date('Y-m-d', $now)], ['auto_datetime', 'varchar', date('Y-m-d H:i:s', $now)],
              ['auto_timestamp', 'varchar', (string) $now], ['auto_timestamp', 'date', date('Y-m-d', $now)],
              ['auto_timestamp', 'datetime', date('Y-m-d H:i:s', $now)]] as [$rule, $ft, $want]) {
        $checked++;
        [$value] = diff_sync($t, 'S', $ft, $rule, null, $families['typed'][0], ['now' => $now]);
        if ((string) $value !== $want) {
            diff_fail("$rule on $ft at the instant $now: the sync sent " . json_encode($value) . ", not $want");
        }
    }
}

// The order: two auto rules on one field. Question 1 is a text display, which LimeSurvey may give no field in the
// response (no place: the sync takes it last) or a place; question 2 has place 5. The plan gets the same places, as
// crm-link.sh gives them, and its auto rule must be the one whose value the sync sends (a date or a UUID). Question 3,
// answered, makes the record.
foreach ([['auto_date', 'auto_uuid'], ['auto_uuid', 'auto_date']] as [$first, $second]) {
    foreach ([null, 7, 3] as $place) {
        $checked++;
        $answers = [2 => ['raw' => null, 'lines' => [], 'inline' => false, 'question' => 'Question 2', 'order' => 5],
                    3 => diff_answer(['Bo', ['Bo'], false], 9)];
        if ($place !== null) {
            $answers[1] = ['raw' => null, 'lines' => [], 'inline' => false, 'question' => 'Question 1', 'order' => $place];
        }
        $r = $t->transformResponse([], [
                1 => [['crm_module' => 'Cases', 'crm_field_name' => 'f', 'transform_rule' => $first]],
                2 => [['crm_module' => 'Cases', 'crm_field_name' => 'f', 'transform_rule' => $second]],
                3 => [['crm_module' => 'Cases', 'crm_field_name' => 'name', 'transform_rule' => '']]],
            [1 => ['qid' => 1, 'title' => 'q1', 'type' => 'X'], 2 => ['qid' => 2, 'title' => 'q2', 'type' => 'S'],
             3 => ['qid' => 3, 'title' => 'q3', 'type' => 'S']],
            ['Cases' => ['f' => ['type' => 'varchar', 'len' => 255], 'name' => ['type' => 'name']]],
            ['surveyId' => 5, 'responseId' => 9], $answers);
        $value = (string) ($r['data']['Cases']['f'] ?? '');
        $took = preg_match('/^\d{4}-\d{2}-\d{2}$/', $value) ? 'auto_date' : (preg_match('/^[0-9a-f]{8}-/', $value) ? 'auto_uuid' : '?');
        $want = $took === $first ? 1 : ($took === $second ? 2 : null);
        foreach (['varchar', 'date'] as $ft) {
            $sets = [[2 => $answers[2]] + ($place !== null ? [1 => $answers[1]] : [])];
            $plan = diff_plan($t, [[2, $second, 'S', 5], [1, $first, 'X', $place]], $ft, $sets, SuiteCRMDataTransformer::planContexts(5));
            // The other auto rule never runs; the one taken can't fit a date field when it is the UUID's.
            $other = 3 - (int) $want;
            if ($want === null || ($plan['auto'] ?? null) !== $want || !in_array($other, $plan['never'] ?? [], true)
                || ($ft === 'varchar' && in_array($want, $plan['never'] ?? [], true))) {
                diff_fail("order: $first on question 1 (place " . json_encode($place) . "), $second on question 2 (place 5), on $ft: "
                    . "the sync took $took, planned as " . json_encode($plan));
            }
        }
    }
}

echo "checked $checked combinations, $failed failed\n";
exit($failed === 0 ? 0 : 1);
