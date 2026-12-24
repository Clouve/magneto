<?php
/**
 * The guard of the plan's inputs (D503-912, D503-934; bundle 1 round 7).
 *
 * The plan (SuiteCRMIntegration::surveyPlan()) is the sync's own dry run over swept answers and instants: it reads its
 * config through the sync's own loaders, runs the sync's transformResponse() on answer sets made from the survey's own
 * questions, in each of planContexts()'s contexts, and planOfRuns() reads what came of each mapping. It may say a row
 * always or never arrives only where it tried every input the sync reads besides that config. This file lists every
 * input from outside the response that the sync's field path reads (transformResponse()'s per-field steps:
 * surveyOrdered(), fieldOutcome() and every method they call), and fails when one is neither swept nor allowlisted
 * here with the reason it can't change whether a value arrives:
 *   1. the functions the path calls: each one is pure, or an outside input below (the clock, randomness), read where
 *      this file says and nowhere else;
 *   2. the keys it reads of $context (each must be one planContexts() sweeps), and of the answers and the response
 *      (what answersOfRow() and responseByCodes() make of the swept rows). The questions' and the fields' keys are
 *      config, which the plan reads through the sync's own loaders (part 7), so any of them is the sync's own;
 *   3. the answer's shapes: every branch of answerShape(), readableAnswers()'s own steps, is one this file knows
 *      (limesurvey-plugin.test.sh checks on LimeSurvey that rawSamples() reaches each of them), and a list's samples
 *      have an Other typed as spaces only and one with nothing typed;
 *   4. the order: surveyPlan() orders nothing itself: transformResponse() orders each field's questions, as at a sync;
 *   5. PLAN_SWEEP's fixed values against a dense sweep of each auto rule's inputs, for every SuiteCRM type, in two time
 *      zones: the plan's verdict from planOfRuns() on transformResponse()'s runs in planContexts() must match;
 *   6. the guard itself: inputs planted in copies of the file (a new clock read, a new $context key, a new branch, a date()
 *      that reads the clock, an auto input planContexts() doesn't sweep) each make it fail;
 *   7. the config: surveyPlan() reads it only through the sync's own loaders (syncConfig(), getQuestionInfo(), and
 *      answersOfRow() for the answers), which the sync's own entry points call too; every other call it makes is on
 *      this file's list. A second loader planted in a copy (the mappings' attribute read again, the field list read
 *      again, the sync's mapping parser called directly, a plugin setting) makes it fail;
 *   8. the response: answersOfRow() reads a response row by each question's own columns, which rawSamples() sweeps, and
 *      by the columns in ROW_SWEPT alone, each of which surveyPlan() sweeps (the language a response was started in,
 *      D503-945); answerShape() reads only the parts made from those. Every other thing answersOfRow() reads is on
 *      this file's list (ROW_CALLS, ROW_OBJECTS). A planted read of another column, whole or by a name it computes, of
 *      the visitor's session or of another of the survey's settings, and a plan with one language, make it fail;
 *   9. the routes in (D503-988): what an allowed call brings along. Each call that takes a language gets the response's;
 *      createFieldMap() gives a respondent's request the session's copy, in the order shown to them, so answersOfRow()
 *      reads only the keys of a field that no session changes (ROW_FIELD_KEYS) and each question's place comes from
 *      questionPlaces(), a query on the survey's tables (D503-987); readableAnswers() passes on the stored row and
 *      nothing else; the sync changes neither the answers nor the response before transformResponse(); answerShape()
 *      calls only pure functions; and no variable in any of these is named by another ($$). The sync itself
 *      (processWithDynamicMapping()) and the loaders it shares with the plan (syncConfig(), unlistedFields() and
 *      getQuestionInfo()) are held whole, so nothing changes the mappings, the fields, the questions or the context on
 *      their way to transformResponse(), in the first module's turn or a later one; and the class declares no method the
 *      trait has, since PHP would run the class's (D503-1057). What those loaders call in turn (the schema's
 *      getMappingsFromQuestionAttributes(), the field cache's getFields(), LimeSurvey's models) is not held here: the
 *      sync and the plan call the same ones with the same arguments.
 * One line per failure ("FAIL ..."), then "inputs: <n> checks, <f> failed". Exit 1 on any failure.
 *
 * Usage: php limesurvey-plan-inputs.php <the plugin's classes/DataTransformer.php> <the plugin's SuiteCRMIntegration.php>
 */

$file = $argv[1];
$failed = 0;
$checks = 0;
function inputs_check(bool $ok, string $what): void
{
    global $failed, $checks;
    $checks++;
    if (!$ok) {
        $failed++;
        echo "FAIL $what\n";
    }
}

// --- the allowlists ------------------------------------------------------------------------------------------------

// Functions whose result depends on their arguments alone.
const PURE = ['array_column', 'array_filter', 'array_flip', 'array_key_exists', 'array_keys', 'array_map', 'array_merge', 'array_pop',
    'array_shift', 'array_values', 'bin2hex', 'chr', 'count', 'end', 'explode', 'filter_var', 'function_exists',
    'html_entity_decode', 'implode', 'in_array', 'is_array', 'is_bool', 'is_int', 'is_numeric', 'is_scalar', 'is_string',
    'mb_strlen', 'mb_strtolower', 'mb_strtoupper', 'mb_substr', 'ord', 'preg_replace', 'preg_split', 'rtrim', 'sort',
    'sprintf', 'str_pad', 'str_split', 'strip_tags', 'strlen', 'strpos', 'strval', 'trim', 'usort', 'vsprintf'];

// The outside inputs among functions: where each may be read, and why the plan's answer holds.
const OUTSIDE = [
    'time' => [['generateAutoValue', 'generateSequentialNumber', 'generateSurveyReference'],
        "the clock: read only when \$context['now'] is missing (the sync); the plan's contexts sweep 'now'"],
    'random_bytes' => [['generateUuid'], "auto_uuid's bytes when 'uuidBytes' is missing; the plan's contexts sweep 'uuidBytes'"],
    'openssl_random_pseudo_bytes' => [['generateUuid'], "the same, where random_bytes() is missing"],
    'mt_rand' => [['generateSequentialNumber'], "auto_number's random part when 'autoSuffix' is missing; the plan's contexts sweep it"],
    'date' => [null, "formats a time it is given (two arguments always; checked); the zone can't change whether a value fits (part 5)"],
    'strtotime' => [null, "reads the clock and the zone only to place a text it parses: whether it parses depends on the text alone (part 5, two zones)"],
];

// Keys read of the data the path takes, by the variable that holds it.
const DATA = [
    'answers' => ['raw' => "the answer: answersOfRow() on rawSamples()' rows, the sync's own reading (part 3)",
                  'lines' => "the answer: answersOfRow() on rawSamples()' rows, the sync's own reading (part 3)",
                  'inline' => "the answer: answersOfRow() on rawSamples()' rows, the sync's own reading (part 3)",
                  'order' => "the order: the survey's own (questionPlaces()), never the respondent's (part 9, D503-987)",
                  'question' => "a label in a joined text field: it can't change whether a value arrives"],
    'response' => ['*' => "the stored value under a question's code: responseByCodes() on the swept rows, as the sync maps a response"],
];
// The questions' and the fields' definitions: config, which the plan takes from the sync's own loaders (part 7).
const CONFIG_VARS = ['questions', 'fieldDef'];
const DATA_VARS = ['answers' => 'answers', 'answer' => 'answers', 'questions' => 'questions', 'question' => 'questions',
    'fieldDef' => 'fieldDef', 'crmFieldDef' => 'fieldDef', 'response' => 'response'];

// answerShape()'s branches: each condition and the question types that take it.
const SHAPE_BRANCHES = [
    "\$type === 'M' || \$type === 'P'" => ['M', 'P'],
    "\$value === 'Y'" => ['M', 'P'],
    "\$part['other'] !== null" => ['M', 'P'],
    "\$part['otherTicked']" => ['M', 'P'],
    "\$part['main'] !== null" => ['S', 'L', 'Y', 'D', 'N', '|', 'R'],
    "\$value === '-oth-' && in_array(\$type, ['L', '!'], true)" => ['L', '!'],
    "\$type === 'R' && (\$ranked = \$ranking(\$qid, \$value)) !== null" => ['R'],
    'else(main)' => ['S', 'L', 'O', 'Y', 'G', '5', 'D', 'N', 'I', '|'],
    'else(rows)' => ['F', 'A', '1', 'R'],
];

// --- the source, as tokens -----------------------------------------------------------------------------------------

/** Each method's body: name => list of tokens (arrays or one-character strings, whitespace and comments left out). */
function inputs_methods(string $source): array
{
    $tokens = array_values(array_filter(token_get_all($source), static function ($t) {
        return !is_array($t) || !in_array($t[0], [T_WHITESPACE, T_COMMENT, T_DOC_COMMENT], true);
    }));
    $methods = [];
    for ($i = 0; $i < count($tokens); $i++) {
        if (is_array($tokens[$i]) && $tokens[$i][0] === T_FUNCTION && isset($tokens[$i + 1]) && is_array($tokens[$i + 1])
            && $tokens[$i + 1][0] === T_STRING) {
            $name = $tokens[$i + 1][1];
            $j = $i + 2;
            while ($j < count($tokens) && $tokens[$j] !== '{' && $tokens[$j] !== ';') {
                $j++;
            }
            if (($tokens[$j] ?? null) !== '{') {
                continue;
            }
            $depth = 0;
            $body = [];
            for ($k = $j; $k < count($tokens); $k++) {
                $t = $tokens[$k];
                if ($t === '{' || (is_array($t) && in_array($t[0], [T_CURLY_OPEN, T_DOLLAR_OPEN_CURLY_BRACES], true))) {
                    $depth++;
                } elseif ($t === '}') {
                    $depth--;
                }
                $body[] = $t;
                if ($depth === 0) {
                    break;
                }
            }
            $methods[$name] = $body;
            $i = $k;
        }
    }
    return $methods;
}

function inputs_text($t): string
{
    return is_array($t) ? $t[1] : $t;
}

/** What one method reads: [calls of $this/self methods, global function calls [name, args], key reads [var, key]]. */
function inputs_reads(array $body): array
{
    $calls = [];
    $functions = [];
    $keys = [];
    $n = count($body);
    for ($i = 0; $i < $n; $i++) {
        $t = $body[$i];
        $prev = $body[$i - 1] ?? null;
        $next = $body[$i + 1] ?? null;
        if (is_array($t) && in_array($t[0], [T_STRING, T_NAME_FULLY_QUALIFIED], true) && $next === '(') {
            $name = ltrim($t[1], '\\');
            $prevId = is_array($prev) ? $prev[0] : $prev;
            if (in_array($prevId, [T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, T_DOUBLE_COLON], true)) {
                $calls[] = $name;
            } elseif (!in_array($prevId, [T_FUNCTION, T_NEW], true)) {
                // Its arguments: the commas at the call's own depth.
                $depth = 0;
                $args = 1;
                $empty = true;
                for ($k = $i + 1; $k < $n; $k++) {
                    $u = $body[$k];
                    if (in_array($u, ['(', '['], true)) {
                        $depth++;
                    } elseif (in_array($u, [')', ']'], true)) {
                        $depth--;
                        if ($depth === 0) {
                            break;
                        }
                    } elseif ($u === ',' && $depth === 1) {
                        $args++;
                    } elseif ($depth >= 1) {
                        $empty = false;
                    }
                }
                $functions[] = [strtolower($name), $empty ? 0 : $args, inputs_text($prev ?? '')];
            }
        }
        if (is_array($t) && $t[0] === T_VARIABLE) {
            $var = substr($t[1], 1);
            if ($var === 'GLOBALS' || $var[0] === '_') {
                $keys[] = ['global', $var];
            }
            if ($var === 'context' || isset(DATA_VARS[$var])) {
                $k = $i + 1;
                while (($body[$k] ?? null) === '[') {
                    $inner = [];
                    $depth = 1;
                    for ($k = $k + 1; $k < $n; $k++) {
                        if ($body[$k] === '[') {
                            $depth++;
                        } elseif ($body[$k] === ']') {
                            $depth--;
                            if ($depth === 0) {
                                break;
                            }
                        }
                        $inner[] = $body[$k];
                    }
                    if (count($inner) === 1 && is_array($inner[0]) && $inner[0][0] === T_CONSTANT_ENCAPSED_STRING) {
                        $keys[] = [$var, trim($inner[0][1], "'\"")];
                    } elseif ($var === 'response' && $inner !== []) {
                        $keys[] = [$var, '*'];
                    }
                    $k++;
                }
            }
        }
    }
    return [$calls, $functions, $keys];
}

/** Parts 1 and 2 on a source: the list of failures (empty when every input is swept or allowlisted). */
function inputs_static(string $source, array $sweep): array
{
    $problems = [];
    $methods = inputs_methods($source);
    // The sync's field path: from transformResponse()'s per-field steps, every method they reach.
    $path = [];
    $todo = ['surveyOrdered', 'fieldOutcome'];
    while ($todo) {
        $m = array_pop($todo);
        if (isset($path[$m]) || !isset($methods[$m])) {
            continue;
        }
        $path[$m] = true;
        [$calls] = inputs_reads($methods[$m]);
        foreach ($calls as $c) {
            $todo[] = $c;
        }
    }
    foreach (['surveyOrdered', 'fieldOutcome', 'generateAutoValue', 'transformValue', 'answerFor', 'hasAnswer'] as $must) {
        if (!isset($path[$must])) {
            $problems[] = "the field path doesn't reach $must(): the guard's walk is broken";
        }
    }
    foreach (array_keys($path) as $m) {
        [, $functions, $keys] = inputs_reads($methods[$m]);
        foreach ($functions as [$f, $args, $before]) {
            if (in_array($f, PURE, true)) {
                continue;
            }
            if (!isset(OUTSIDE[$f])) {
                $problems[] = "$m() calls $f(), an input of the sync's field path that is neither swept nor allowlisted";
                continue;
            }
            [$where] = OUTSIDE[$f];
            if ($where !== null && !in_array($m, $where, true)) {
                $problems[] = "$m() calls $f(), which only " . implode(', ', $where) . ' may read';
            }
            if ($f === 'time' && !in_array($before, ['??', ':'], true)) {
                $problems[] = "$m() reads the clock (time()) other than when 'now' is missing";
            }
            if ($f === 'date' && $args !== 2) {
                $problems[] = "$m() calls date() with $args argument(s): it reads the clock";
            }
        }
        foreach ($keys as [$var, $key]) {
            if ($var === 'global') {
                $problems[] = "$m() reads \$$key, an input of the sync's field path that is neither swept nor allowlisted";
            } elseif ($var === 'context') {
                if (!isset($sweep[$key])) {
                    $problems[] = "$m() reads \$context['$key'], which planContexts() doesn't sweep";
                }
            } elseif (in_array(DATA_VARS[$var], CONFIG_VARS, true)) {
                continue;
            } elseif (!isset(DATA[DATA_VARS[$var]][$key])) {
                $problems[] = "$m() reads \${$var}['$key'], an input of the sync's field path that is neither swept nor allowlisted";
            }
        }
    }
    // Part 3, statically: every branch of answerShape() is one the guard knows.
    foreach (inputs_shape_branches($methods['answerShape'] ?? []) as $condition) {
        if (!in_array($condition, array_map('inputs_norm', array_keys(SHAPE_BRANCHES)), true)) {
            $problems[] = "answerShape() has a branch the guard doesn't know: $condition";
        }
    }
    return $problems;
}

/** A condition with no whitespace in it, so that the guard's table and the code compare however either is spaced. */
function inputs_norm(string $text): string
{
    return (string) preg_replace('/\s+/', '', $text);
}

/** answerShape()'s branch conditions (inputs_norm()), with 'else(main)' and 'else(rows)' for its two else branches. */
function inputs_shape_branches(array $body): array
{
    $out = [];
    $n = count($body);
    $elses = 0;
    for ($i = 0; $i < $n; $i++) {
        $t = $body[$i];
        if (is_array($t) && in_array($t[0], [T_IF, T_ELSEIF], true)) {
            $depth = 0;
            $text = '';
            for ($k = $i + 1; $k < $n; $k++) {
                $u = $body[$k];
                if ($u === '(') {
                    $depth++;
                    if ($depth === 1) {
                        continue;
                    }
                } elseif ($u === ')') {
                    $depth--;
                    if ($depth === 0) {
                        break;
                    }
                }
                $text .= inputs_text($u);
            }
            $out[] = inputs_norm($text);
        } elseif (is_array($t) && $t[0] === T_ELSE) {
            $out[] = $elses++ === 0 ? 'else(main)' : 'else(rows)';
        }
    }
    return $out;
}

// --- the plan's own calls (part 7) ---------------------------------------------------------------------------------

// What surveyPlan() may call, and why each one reads no config of its own.
const PLAN_CALLS = [
    '$this->syncConfig' => "the sync's own loader of the mappings and SuiteCRM's fields (processWithDynamicMapping() calls it)",
    '$this->getQuestionInfo' => "the sync's own loader of the questions (processWithDynamicMapping() calls it)",
    '$this->getDataTransformer' => "the sync's own transformer",
    '$this->answersOfRow' => "the sync's own reading of a response (readableAnswers() calls it)",
    '$this->sweptAnswers' => "one question's swept rows read by answersOfRow(); this file checks its calls as surveyPlan()'s",
    'SuiteCRMDataTransformer::RAW_SAMPLES_CAP' => 'a constant',
    'Survey::model()->findByPk' => "the survey, which the sync's reading and LimeSurvey's field map take",
    '$survey->getAllLanguages' => "the languages a response can be started in, which the plan sweeps (part 8)",
    'Yii::app()->loadHelper' => "loads LimeSurvey's helper that has createFieldMap()",
    'createFieldMap' => "LimeSurvey's field map: the response's columns, as the sync reads a response",
    'Answer::model()->findAllByAttributes' => "the question's answer codes: the answers the samples cover, not config",
    'Question::model()->findAllByAttributes' => "a ranking's items, which LimeSurvey 7 keeps as subquestions: the answers the samples cover",
    'SuiteCRMDataTransformer::planContexts' => 'the swept contexts (part 5)',
    'SuiteCRMDataTransformer::rawSamples' => 'the swept rows (part 3)',
    'SuiteCRMDataTransformer::responseByCodes' => "the sync's own mapping of a row to its questions' codes",
    '$transformer->transformResponse' => "the sync's own entry point for a response",
    '$transformer->planOfRuns' => "the aggregation of the runs",
];
// Functions whose result depends on their arguments alone, as surveyPlan() uses them. sort() only on a field's 'why'.
const PLAN_PURE = ['array_fill_keys', 'array_flip', 'array_intersect_key', 'array_keys', 'array_map', 'array_merge',
    'array_slice', 'array_unique', 'array_values', 'count', 'md5', 'serialize', 'sort'];

/** Each call in a body: [the call as written, its receivers with it ("Survey::model()->findByPk"), its argument text]. */
function inputs_chains(array $body): array
{
    $out = [];
    $closures = [];
    $n = count($body);
    for ($i = 0; $i < $n; $i++) {
        $t = $body[$i];
        if (is_array($t) && $t[0] === T_VARIABLE && ($body[$i + 1] ?? null) === '='
            && (inputs_id($body[$i + 2] ?? null) === T_FUNCTION
                || (inputs_id($body[$i + 2] ?? null) === T_STATIC && inputs_id($body[$i + 3] ?? null) === T_FUNCTION))) {
            $closures[$t[1]] = true;
        }
    }
    for ($i = 0; $i < $n; $i++) {
        $t = $body[$i];
        if (($body[$i + 1] ?? null) !== '(' || !is_array($t)) {
            continue;
        }
        if ($t[0] === T_VARIABLE) {
            $out[] = [isset($closures[$t[1]]) ? 'closure' : $t[1], ''];
            continue;
        }
        if (!in_array($t[0], [T_STRING, T_NAME_FULLY_QUALIFIED], true)) {
            continue;
        }
        $prevId = inputs_id($body[$i - 1] ?? null);
        if (in_array($prevId, [T_FUNCTION], true)) {
            continue;
        }
        $chain = ltrim($t[1], '\\');
        if ($prevId === T_NEW) {
            $chain = 'new ' . $chain;
        }
        $j = $i - 1;
        while (in_array(inputs_id($body[$j] ?? null), [T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR, T_DOUBLE_COLON], true)) {
            $op = inputs_text($body[$j]);
            $before = $body[$j - 1] ?? null;
            if (is_array($before) && in_array($before[0], [T_VARIABLE, T_STRING, T_NAME_FULLY_QUALIFIED, T_STATIC], true)) {
                $chain = ltrim($before[1], '\\') . $op . $chain;
                $j -= 2;
            } elseif ($before === ')') {
                $depth = 0;
                for ($k = $j - 1; $k >= 0; $k--) {
                    if ($body[$k] === ')') {
                        $depth++;
                    } elseif ($body[$k] === '(') {
                        $depth--;
                        if ($depth === 0) {
                            break;
                        }
                    }
                }
                $name = $body[$k - 1] ?? null;
                if (!is_array($name)) {
                    $chain = '(...)' . $op . $chain;
                    break;
                }
                $chain = ltrim($name[1], '\\') . '()' . $op . $chain;
                $j = $k - 2;
            } else {
                $chain = '?' . $op . $chain;
                break;
            }
        }
        // Its arguments, as text.
        $depth = 0;
        $args = '';
        for ($k = $i + 1; $k < $n; $k++) {
            $u = $body[$k];
            if ($u === '(') {
                $depth++;
                if ($depth === 1) {
                    continue;
                }
            } elseif ($u === ')') {
                $depth--;
                if ($depth === 0) {
                    break;
                }
            }
            $args .= inputs_text($u);
        }
        $out[] = [$chain, $args];
    }
    return $out;
}

function inputs_id($t)
{
    return is_array($t) ? $t[0] : $t;
}

/** Part 7 on the plugin's sources (its class and the trait with the plan): the list of failures. */
function inputs_plan_config(array $sources): array
{
    $problems = [];
    $methods = [];
    foreach ($sources as $source) {
        $methods += inputs_methods($source);
    }
    if (!isset($methods['surveyPlan'])) {
        return ['the plugin has no surveyPlan()'];
    }
    $calls = array_merge(inputs_chains($methods['surveyPlan']), inputs_chains($methods['sweptAnswers'] ?? []));
    $seen = [];
    foreach ($calls as [$chain, $args]) {
        $seen[$chain] = true;
        if ($chain === 'closure' || isset(PLAN_CALLS[$chain])) {
            continue;
        }
        // The first link of an allowed chain ("Survey::model" of "Survey::model()->findByPk").
        $link = false;
        foreach (array_keys(PLAN_CALLS) as $allowed) {
            if (strpos($allowed, $chain . '()->') === 0) {
                $link = true;
            }
        }
        if ($link) {
            continue;
        }
        if (in_array($chain, PLAN_PURE, true)) {
            if ($chain === 'sort' && strpos($args, "\$plan['why']") !== 0) {
                $problems[] = "surveyPlan() sorts $args: it orders nothing itself (part 4)";
            }
            continue;
        }
        $problems[] = "surveyPlan() (or sweptAnswers()) calls $chain(), which isn't one of the sync's loaders nor on the guard's list";
    }
    foreach (['$this->syncConfig', '$this->getQuestionInfo', '$this->sweptAnswers', '$this->answersOfRow', '$transformer->transformResponse', '$transformer->planOfRuns'] as $must) {
        if (!isset($seen[$must])) {
            $problems[] = "surveyPlan() doesn't call $must()";
        }
    }
    // The sync's own entry points call the same loaders.
    $sync = [];
    foreach (inputs_chains($methods['processWithDynamicMapping'] ?? []) as [$chain]) {
        $sync[$chain] = true;
    }
    foreach (['$this->syncConfig', '$this->getQuestionInfo', '$this->readableAnswers', '$transformer->transformResponse'] as $must) {
        if (!isset($sync[$must])) {
            $problems[] = "the sync (processWithDynamicMapping()) doesn't call $must(): the plan's loaders may not be its own";
        }
    }
    $readable = [];
    foreach (inputs_chains($methods['readableAnswers'] ?? []) as [$chain]) {
        $readable[$chain] = true;
    }
    if (!isset($readable['$this->answersOfRow']) || isset($readable['SuiteCRMDataTransformer::answerShape'])) {
        $problems[] = "readableAnswers() doesn't read a response with answersOfRow() alone";
    }
    $ofRow = [];
    foreach (inputs_chains($methods['answersOfRow'] ?? []) as [$chain]) {
        $ofRow[$chain] = true;
    }
    if (!isset($ofRow['SuiteCRMDataTransformer::answerShape']) || !isset($ofRow['$this->questionPlaces'])) {
        $problems[] = "answersOfRow() doesn't build its answers with answerShape() and take its places from questionPlaces()";
    }
    return $problems;
}

// --- the sync's reading of a response row (part 8) ------------------------------------------------------------------

// The columns of a response row, outside a question's own, that answersOfRow() may read: what surveyPlan() must call to
// sweep each, and why that is every value it can have.
const ROW_SWEPT = [
    'startlanguage' => ['$survey->getAllLanguages', 'a response starts in one of the languages of its survey'],
];
// The uses of $values answersOfRow() may make besides, as text: a question's own column, found in the field map.
const ROW_USES = ['array_key_exists($fieldName,$values)', '$values[$fieldName]'];
// The step that makes $fieldName a question's own column.
const ROW_OWN = "\$qid=(int)(\$field['qid']??0);if(\$qid<=0||!array_key_exists(\$fieldName,\$values)){continue;}";
// answerShape()'s parts of a question's answer, all made from its own columns.
const ROW_PARTS = ['main', 'other', 'otherTicked', 'rows'];
// What else answersOfRow() calls, and why it brings no input the plan doesn't sweep.
const ROW_CALLS = [
    'Yii::app()->loadHelper' => "loads LimeSurvey's helpers",
    '$survey->getAllLanguages' => "the languages a response is read in, which the plan sweeps (checked below)",
    'createFieldMap' => "LimeSurvey's field map, in the language it is given. In a respondent's request it is the session's copy, whose order is the respondent's: part 9 keeps that out",
    'gT' => "LimeSurvey's word in the language it is given (the third argument; checked)",
    'Question::model()->findAll' => "a ranking's items and their texts: the survey's own, by language",
    'Answer::model()->getAnswerFromCode' => "an option's text: the survey's own, in the language it is given",
    'getExtendedAnswer' => "a value as LimeSurvey shows it, in the language it is given; a date's format is the question's or the survey's",
    '$this->questionPlaces' => "each question's place in the survey, from its tables (part 9)",
    'SuiteCRMDataTransformer::answerShape' => "the answer's shape (part 3)",
];
const ROW_PURE = ['array_key_exists', 'html_entity_decode', 'implode', 'in_array', 'is_array', 'is_int', 'is_string', 'json_decode',
    'preg_match', 'preg_match_all', 'preg_replace', 'str_replace', 'strip_tags', 'strlen', 'substr', 'trim'];
// What it reads of an object it is given or finds: the survey's own language, and an item's code and texts.
const ROW_OBJECTS = ['$survey->language', '$item->questionl10ns', '$item->title', '$l10n->question'];

/** Part 8 on the trait's and the transformer's sources: the list of failures. */
function inputs_row(string $trait, string $transformer): array
{
    $problems = [];
    $methods = inputs_methods($trait);
    $body = $methods['answersOfRow'] ?? [];
    if ($body === []) {
        return ['the trait has no answersOfRow()'];
    }
    $texts = array_map('inputs_text', $body);
    $n = count($body);
    $swept = [];
    for ($i = 0; $i < $n; $i++) {
        if ($texts[$i] !== '$values' || !is_array($body[$i])) {
            continue;
        }
        if (($texts[$i + 1] ?? '') === '[' && inputs_id($body[$i + 2] ?? null) === T_CONSTANT_ENCAPSED_STRING && ($texts[$i + 3] ?? '') === ']') {
            $column = trim($texts[$i + 2], "'\"");
            if (!isset(ROW_SWEPT[$column])) {
                $problems[] = "answersOfRow() reads the response's column '$column', which is no question's and which surveyPlan() doesn't sweep";
            }
            $swept[$column] = true;
            continue;
        }
        $ok = false;
        foreach (ROW_USES as $use) {
            $at = strpos($use, '$values');
            // The tokens around this one, as text, must be the use as written.
            for ($from = max(0, $i - 5); $from <= $i && !$ok; $from++) {
                $text = implode('', array_slice($texts, $from, $i - $from));
                if (strlen($text) !== $at) {
                    continue;
                }
                $text .= implode('', array_slice($texts, $i, 6));
                $ok = strpos($text, $use) === 0;
            }
        }
        if (!$ok) {
            $problems[] = 'answersOfRow() reads the response row other than by a question\'s own columns: '
                . implode('', array_slice($texts, max(0, $i - 4), 10));
        }
    }
    if (strpos(implode('', array_map(static function ($t) {
        return is_array($t) && in_array($t[0], [T_RETURN], true) ? $t[1] . ' ' : inputs_text($t);
    }, $body)), ROW_OWN) === false) {
        $problems[] = "answersOfRow()'s loop over the field map doesn't skip a column that is no question's first";
    }
    foreach (inputs_chains($body) as [$chain, $args]) {
        if (isset(ROW_CALLS[$chain])) {
            if ($chain === 'gT' && substr($args, -strlen(",\$language")) !== ',$language') {
                $problems[] = "answersOfRow() calls gT($args) without the response's language: it takes the request's";
            }
            continue;
        }
        $link = false;
        foreach (array_keys(ROW_CALLS) as $allowed) {
            $link = $link || strpos($allowed, $chain . '()->') === 0;
        }
        if (!$link && $chain !== 'closure' && !in_array($chain, ROW_PURE, true)) {
            $problems[] = "answersOfRow() calls $chain(), an input of the sync's reading that is neither swept nor allowlisted";
        }
    }
    for ($i = 1; $i < $n; $i++) {
        $id = inputs_id($body[$i]);
        if ($id === T_VARIABLE && ($texts[$i] === '$GLOBALS' || $texts[$i][1] === '_')) {
            $problems[] = "answersOfRow() reads {$texts[$i]}";
        }
        if (!in_array($id, [T_OBJECT_OPERATOR, T_NULLSAFE_OBJECT_OPERATOR], true) || ($texts[$i + 2] ?? '') === '(') {
            continue;
        }
        $read = $texts[$i - 1] . '->' . ($texts[$i + 1] ?? '');
        if (!in_array($read, ROW_OBJECTS, true)) {
            $problems[] = "answersOfRow() reads $read, an input of the sync's reading that is neither swept nor allowlisted";
        }
    }
    $shape = implode('', array_map('inputs_text', inputs_methods($transformer)['answerShape'] ?? []));
    preg_match_all("/\\\$part(?:\\['(\w+)'\\])?/", $shape, $hits);
    foreach ($hits[1] as $key) {
        if (!in_array($key, ROW_PARTS, true)) {
            $problems[] = "answerShape() reads \$part" . ($key === '' ? '' : "['$key']") . ', which is not made from the question\'s own columns alone';
        }
    }
    // A response's language is one the plan sweeps, or the survey's own.
    if (strpos(implode('', $texts), '$language=(string)($values[\'startlanguage\']??\'\');'
        . 'if(!in_array($language,$survey->getAllLanguages(),true)){$language=(string)$survey->language;}') === false) {
        $problems[] = "answersOfRow() can read a response in a language that is not one of the survey's, which surveyPlan() doesn't sweep";
    }
    // Each swept column: surveyPlan() takes its values from the call in ROW_SWEPT, and gives each run's row one.
    $plan = implode('', array_map('inputs_text', $methods['surveyPlan'] ?? []));
    $one = implode('', array_map('inputs_text', $methods['sweptAnswers'] ?? []));
    foreach (ROW_SWEPT as $column => [$call]) {
        if (!isset($swept[$column])) {
            $problems[] = "answersOfRow() no longer reads '$column': take it off ROW_SWEPT";
        }
        if (strpos($plan, $call . '()') === false || strpos($plan, "['$column']=\$language;") === false || strpos($one, "['$column']=\$language;") === false) {
            $problems[] = "surveyPlan() doesn't run its answer sets with each value of '$column' ($call())";
        }
        // One value for a whole set, as a response has: each question's samples and each run's empty row take it.
        if (preg_match_all('/\$answersOf\(\$\w++(?!,\$language\))/', $plan) !== 0 || preg_match_all('/\$(?:empty|base)\[(?!\$language\])/', $plan) !== 0) {
            $problems[] = "surveyPlan() mixes values of '$column' in one answer set";
        }
        if (strpos($plan . $one, "['$column']=(string)\$survey->language") !== false) {
            $problems[] = "surveyPlan() or sweptAnswers() fixes '$column' to the survey's own language";
        }
    }
    return $problems;
}

// --- the routes in (part 9) ------------------------------------------------------------------------------------------

// The calls of answersOfRow() that take a language: their arguments, as text.
const ROW_LANGUAGE = [
    'createFieldMap' => '/^\$survey,\'full\',false,false,\$language$/',
    'gT' => '/,\$language$/',
    'Answer::model()->getAnswerFromCode' => '/^\$qid,\$code,\$language,\$scale$/',
    'getExtendedAnswer' => '/,\$language$/',
];
// The keys of a field of the field map that answersOfRow() may read: the question, its type and texts, and what the
// column holds. A session's copy has the same ones; only groupSeq, questionSeq, random_gid and the map's own order are the
// respondent's (LimeSurvey's randomizationGroup(), randomizationQuestion() and finalizeRandomization()).
const ROW_FIELD_KEYS = ['qid', 'type', 'question', 'aid', 'subquestion', 'subquestion1', 'scale_id'];
// readableAnswers() and questionPlaces(), whole: a change to either is read again against this part, and then goes here.
const ROUTE_BODIES = [
    'readableAnswers' => '{$survey=Survey::model()->findByPk($surveyId);$row=$this->pluginManager->getAPI()->getResponse($surveyId,$responseId,false);'
        . 'if($survey===null||$row===null){return[];}return$this->answersOfRow((int)$surveyId,$survey,$row->attributes);}',
    'questionPlaces' => '{returnarray_flip(array_map(\'intval\',Yii::app()->db->createCommand()->select(\'q.qid\')->from(\'{{questions}} q\')'
        . '->join(\'{{groups}} g\',\'g.gid = q.gid\')->where(\'q.sid = :sid AND q.parent_qid = 0\',[\':sid\'=>$surveyId])'
        . '->order(\'g.group_order, g.gid, q.question_order, q.qid\')->queryColumn()));}',
];
// The sync and the loaders it shares with the plan, whole: the md5 of each body's tokens, without spaces and comments.
// After a change, read the body again for anything that reaches transformResponse() and isn't what the plan gives it (the
// request's language, the session, the clock, a changed argument), and then put its new md5 here.
const ROUTE_HASHES = [
    'processWithDynamicMapping' => '3d6c09dbc7addb0b4624aee5991a5150',
    'syncConfig' => '75e0656d281124a986e57d04f08b1f9f',
    'unlistedFields' => '247ace96ec28cce4f40ff5f1dbd05b78',
    'getQuestionInfo' => 'ce2bd61a81f261672c02e273de438415',
];
// What the sync may do with the answers and the response before transformResponse(): the text around each use.
const ROUTE_USES = [
    'processWithDynamicMapping' => [
        '$answers' => ['$answers=[];', '$answers=$this->readableAnswers($surveyId,$responseId);', '$answers);', '$answers));'],
        '$response' => ['$response,$questionMappings,$questions,$crmFields,'],
    ],
    'handleSurveyComplete' => [
        '$response' => ['$response=null;', "\$response=SuiteCRMDataTransformer::responseByCodes(createFieldMap(Survey::model()->findByPk(\$surveyId),'full',null,false,"
            . "\$row->attributes['startlanguage']),\$row->attributes);", '$response)?count($response):0)', '$response):0)', '$response);'],
    ],
];

/** Part 9 on the plugin's class, its trait and the transformer: the list of failures. */
function inputs_routes(string $plugin, string $trait, string $transformer): array
{
    $problems = [];
    $methods = inputs_methods($trait) + inputs_methods($plugin);
    $shape = inputs_methods($transformer);
    $body = $methods['answersOfRow'] ?? [];
    foreach (inputs_chains($body) as [$chain, $args]) {
        if (isset(ROW_LANGUAGE[$chain]) && !preg_match(ROW_LANGUAGE[$chain], $args)) {
            $problems[] = "answersOfRow() calls $chain($args) without the response's language: LimeSurvey takes another";
        }
    }
    $text = implode('', array_map('inputs_text', $body));
    // The response's language is set where part 8 reads it, and nowhere else.
    if (preg_match_all('/\$language\s*(?:[.+*\/-]|\?\?)?=(?![=>])/', $text) !== 2) {
        $problems[] = "answersOfRow() sets the response's language other than from the row and the survey";
    }
    preg_match_all('/\$field(?![A-Za-z0-9_])(?:\[\'(\w+)\'\])?/', $text, $hits);
    foreach ($hits[1] as $i => $key) {
        if (!in_array($key, ROW_FIELD_KEYS, true) && !($key === '' && strpos($text, 'as$fieldName=>$field){') !== false && $i === array_search('', $hits[1], true))) {
            $problems[] = "answersOfRow() reads \$field" . ($key === '' ? '' : "['$key']") . ", which a respondent's session can change";
        }
    }
    preg_match_all('/\$fieldmap(?![A-Za-z0-9_]).{0,24}/', $text, $hits);
    foreach ($hits[0] as $use) {
        if (strpos($use, '$fieldmap=createFieldMap(') !== 0 && strpos($use, '$fieldmapas$fieldName=>') !== 0) {
            $problems[] = "answersOfRow() uses the field map other than by its fields: $use";
        }
    }
    // One place per question, from the survey's tables, passed on as it is.
    if (preg_match_all('/\$places/', $text) !== 2 || strpos($text, '$places=$this->questionPlaces($surveyId);') === false
        || preg_match_all('/\'order\'/', $text) !== 3 || strpos($text, "'order'=>\$places[\$qid]??PHP_INT_MAX,") === false
        || strpos($text, "'order'=>\$part['order'],") === false) {
        $problems[] = "answersOfRow() doesn't take each question's place from questionPlaces() as it is";
    }
    foreach (ROUTE_BODIES as $name => $known) {
        $now = implode('', array_map('inputs_text', $methods[$name] ?? []));
        if ($now !== $known) {
            $problems[] = "$name() isn't the one this guard was read against: " . substr($now, 0, 400);
        }
    }
    foreach (ROUTE_HASHES as $name => $known) {
        $now = md5(implode(' ', array_map('inputs_text', $methods[$name] ?? [])));
        if ($now !== $known) {
            $problems[] = "$name() isn't the one this guard was read against (md5 $now): read it again, then put that in ROUTE_HASHES";
        }
    }
    // A method of the class runs in place of the trait's; PHP's method names ignore case.
    $own = array_map('strtolower', array_keys(inputs_methods($plugin)));
    foreach (array_keys(inputs_methods($trait)) as $name) {
        if (in_array(strtolower($name), $own, true)) {
            $problems[] = "the class declares $name() itself, so PHP runs it in place of the trait's";
        }
    }
    foreach (ROUTE_USES as $name => $vars) {
        $tokens = $methods[$name] ?? [];
        $texts = array_map('inputs_text', $tokens);
        foreach ($vars as $var => $uses) {
            $seen = 0;
            foreach ($texts as $i => $t) {
                if ($t !== $var || !is_array($tokens[$i])) {
                    continue;
                }
                $seen++;
                $after = implode('', array_slice($texts, $i, 60));
                $ok = false;
                foreach ($uses as $use) {
                    $ok = $ok || strpos($after, $use) === 0;
                }
                if (!$ok) {
                    $problems[] = "$name() uses $var other than as it was read: " . substr($after, 0, 80);
                }
            }
            if ($seen === 0) {
                $problems[] = "$name() no longer has $var";
            }
        }
        // Who gets them: a function that takes one by reference could change it.
        foreach (inputs_chains($tokens) as [$chain, $args]) {
            foreach (array_keys($vars) as $var) {
                if (preg_match('/' . preg_quote($var, '/') . '(?![A-Za-z0-9_])/', $args) && !in_array($chain, ['$transformer->transformResponse', '$this->emptiedMessage',
                    '$schema->logSync', '$this->processWithDynamicMapping', '$this->debugLog', 'is_array', 'count'], true)) {
                    $problems[] = "$name() gives $var to $chain()";
                }
            }
        }
    }
    [$calls, $functions, $keys] = inputs_reads($shape['answerShape'] ?? []);
    foreach ($functions as [$f]) {
        if (!in_array($f, PURE, true)) {
            $problems[] = "answerShape() calls $f(), an input of the sync's reading that is neither swept nor allowlisted";
        }
    }
    foreach ($calls as $c) {
        $problems[] = "answerShape() calls $c()";
    }
    foreach ($keys as [$var, $key]) {
        $problems[] = "answerShape() reads \$$key";
    }
    // $$name and ${...} name a variable this file can't see.
    foreach ($methods + $shape as $name => $tokens) {
        if (in_array('$', $tokens, true)) {
            $problems[] = "$name() names a variable by another (\$\$)";
        }
    }
    return $problems;
}

// --- 1, 2: the file as it is --------------------------------------------------------------------------------------

$source = file_get_contents($file);
require $file;
$class = new ReflectionClass('SuiteCRMDataTransformer');
$sweepValues = $class->getConstant('PLAN_SWEEP');
$autoInputs = $class->getConstant('AUTO_INPUTS');
inputs_check(is_array($sweepValues) && is_array($autoInputs) && method_exists('SuiteCRMDataTransformer', 'planContexts'),
    'the transformer has PLAN_SWEEP, AUTO_INPUTS and planContexts()');
$contexts = SuiteCRMDataTransformer::planContexts(5);
$sweep = $contexts[0] ?? [];
$sizes = 1;
foreach ((array) $sweepValues as $input => $values) {
    if ($input !== 'surveyId') {
        $sizes *= count($values);
    }
}
inputs_check(count($contexts) === $sizes && count(array_unique(array_map('serialize', $contexts))) === $sizes,
    "planContexts() gives every combination of PLAN_SWEEP's values once (" . count($contexts) . " of $sizes)");
inputs_check(array_diff(array_keys((array) $sweepValues), array_keys($sweep)) === [] && ($sweep['surveyId'] ?? null) === 5,
    "planContexts() sweeps every input PLAN_SWEEP has values for, with the survey's own id");
foreach ((array) $autoInputs as $rule => $inputs) {
    $missing = array_values(array_diff($inputs, array_keys($sweep)));
    inputs_check($missing === [], "planContexts() sweeps every input of $rule" . ($missing ? ' (not ' . implode(', ', $missing) . ')' : ''));
}
$problems = inputs_static($source, $sweep);
foreach ($problems as $p) {
    inputs_check(false, $p);
}
inputs_check($problems === [], 'every input of the sync\'s field path is swept by planContexts(), config or allowlisted here');

// --- 3: answerShape()'s branches, and a list's samples ----------------------------------------------------------------

$methods = inputs_methods($source);
$branches = inputs_shape_branches($methods['answerShape'] ?? []);
inputs_check(count($branches) === count(SHAPE_BRANCHES) && array_diff(array_map('inputs_norm', array_keys(SHAPE_BRANCHES)), $branches) === [],
    "answerShape()'s branches are exactly the guard's (" . json_encode($branches) . ')');
// An Other typed as spaces only is among a list's rows (D503-912's third case), and one with nothing typed.
foreach (['L', '!'] as $type) {
    $rows = SuiteCRMDataTransformer::rawSamples($type, [['1X2X3', '', 0], ['1X2X3other', 'other', 0]], [0 => ['A1', 'A2']]);
    inputs_check(in_array(['1X2X3' => '-oth-', '1X2X3other' => ' '], $rows, true) && in_array(['1X2X3' => '-oth-', '1X2X3other' => ''], $rows, true)
        && in_array(['1X2X3' => 'A1'], $rows, true),
        "a list ($type) has each option, an Other typed as spaces only, and one with nothing typed, among its rows");
}

// --- 5: PLAN_SWEEP against dense sweeps ------------------------------------------------------------------------------

$t = new SuiteCRMDataTransformer();
/** The plan's verdict on one auto rule's row on a field of type $ft: planOfRuns() on the sync's runs in $contexts. */
function inputs_auto_verdict($t, string $rule, string $ft, array $contexts): string
{
    $mappings = [1 => [['crm_module' => 'Leads', 'crm_field_name' => 'f', 'transform_rule' => $rule, 'row' => 0]]];
    $questions = [1 => ['qid' => 1, 'title' => 'q1', 'type' => 'S', 'question' => 'Question 1', 'order' => 1]];
    $traces = [];
    foreach ($contexts as $ctx) {
        $trace = [];
        $t->transformResponse([], $mappings, $questions, ['Leads' => ['f' => ['type' => $ft]]], $ctx, [], $trace);
        $traces[] = $trace;
    }
    $plan = $t->planOfRuns($traces)['Leads']['f'] ?? null;
    if ($plan === null) {
        return 'no plan';
    }
    return in_array('1:0', $plan['never'], true) ? 'never' : (in_array('1:0', $plan['can_empty'], true) ? 'some' : 'always');
}
$fieldTypes = ['varchar', 'text', 'enum', 'multienum', 'bool', 'int', 'float', 'currency', 'date', 'datetime', 'email', 'relate'];
mt_srand(912);
$dense = [];
for ($x = 1766000000; $x < 2082000000; $x += 7919) {
    $dense['now'][] = $x;
}
for ($s = 0; $s < 10000; $s += 37) {
    $dense['autoSuffix'][] = $s;
}
for ($i = 0; $i < 3000; $i++) {
    $dense['uuidBytes'][] = random_bytes(16);
    $digits = '';
    for ($j = 0; $j < 16; $j++) {
        $digits .= chr(mt_rand(0, 9) * 16 + mt_rand(0, 9));
    }
    $dense['uuidBytes'][] = $digits;
}
for ($i = 0; $i < 3000; $i++) {
    $dense['responseId'][] = mt_rand(1, 10 ** mt_rand(1, 9));
}
$zones = ['UTC', 'Pacific/Kiritimati'];
foreach ($autoInputs as $rule => $inputs) {
    // The survey ids the plan runs with: its own, so the dense sweep takes the same one; a small and LimeSurvey's
    // smallest and largest.
    foreach ($inputs === ['surveyId', 'responseId'] ? [5, 100000, 999999] : [5] as $sid) {
        // The dense inputs: each one alone over its dense values, the others at fixed ones; auto_number's two together.
        $dc = [];
        if ($inputs === ['now', 'autoSuffix']) {
            foreach (array_slice($dense['now'], 0, 3000, false) as $i => $now) {
                $dc[] = ['now' => $now, 'autoSuffix' => $dense['autoSuffix'][$i % count($dense['autoSuffix'])]];
            }
        } elseif ($inputs === ['surveyId', 'responseId']) {
            foreach ($dense['responseId'] as $rid) {
                $dc[] = ['responseId' => $rid];
            }
        } else {
            foreach ($dense[$inputs[0]] as $value) {
                $dc[] = [$inputs[0] => $value];
            }
        }
        foreach ($zones as $zone) {
            date_default_timezone_set($zone);
            foreach ($fieldTypes as $ft) {
                $verdict = inputs_auto_verdict($t, $rule, $ft, SuiteCRMDataTransformer::planContexts($sid));
                $fit = 0;
                foreach ($dc as $ctx) {
                    $v = $t->transformValue($t->applyTransformRule(null, $rule, $ctx + ['surveyId' => $sid, 'responseId' => 9]), 'S', ['type' => $ft]);
                    if (!($v === null || $v === '' || $v === [])) {
                        $fit++;
                    }
                }
                $seen = $fit === 0 ? 'never' : ($fit === count($dc) ? 'always' : 'some');
                inputs_check($seen === $verdict, "$rule on $ft in $zone (survey $sid): the plan says $verdict, and $fit of " . count($dc)
                    . " dense values fit ($seen)");
            }
        }
    }
}
date_default_timezone_set('UTC');
// A typed answer's date cast parses the same text in both zones (strtotime() reads the zone only to place it).
foreach (['Ann', '12', '2024-05-01', 'Monday', 'tomorrow', '1800400000', '20261221-040512-0000', ' '] as $text) {
    $a = [];
    foreach ($zones as $zone) {
        date_default_timezone_set($zone);
        $a[] = $t->transformValue($text, 'S', ['type' => 'date']) !== null;
    }
    inputs_check($a[0] === $a[1], "a date field reads \"$text\" alike in both zones");
}
date_default_timezone_set('UTC');

// --- 6: planted inputs ---------------------------------------------------------------------------------------------

$plants = [
    'a second clock read' => ["        \$now = isset(\$context['now']) ? (int) \$context['now'] : time();\n",
        "        \$now = isset(\$context['now']) ? (int) \$context['now'] : time();\n        \$now += (int) microtime(true) % 2;\n", 'microtime'],
    'a new $context key' => ["        \$now = isset(\$context['now']) ? (int) \$context['now'] : time();\n",
        "        \$now = isset(\$context['now']) ? (int) \$context['now'] : time();\n        \$now += (int) (\$context['tenant'] ?? 0);\n", "'tenant'"],
    'a date() that reads the clock' => ["                return date('Y-m-d', \$now);\n", "                return date('Y-m-d');\n", 'date() with 1'],
    "a new key of the answer" => ["            \$raw = \$answers[\$questionId]['raw'] ?? null;\n",
        "            \$raw = \$answers[\$questionId]['raw'] ?? \$answers[\$questionId]['comment'] ?? null;\n", "'comment'"],
    'a new branch of answerShape()' => ["            } elseif (\$type === 'R' && (\$ranked = \$ranking(\$qid, \$value)) !== null) {\n",
        "            } elseif (\$type === 'Q' && \$value === '') {\n                \$lines[] = ' ';\n            } elseif (\$type === 'R' && (\$ranked = \$ranking(\$qid, \$value)) !== null) {\n",
        "\$type==='Q'"],
];
foreach ($plants as $what => [$old, $new, $named]) {
    $count = substr_count($source, $old);
    inputs_check($count === 1, "the plant \"$what\" finds its place in the file ($count)");
    $found = inputs_static(str_replace($old, $new, $source), $sweep);
    $hit = array_filter($found, static function ($p) use ($named) {
        return strpos($p, $named) !== false;
    });
    inputs_check($hit !== [], "the guard fails on $what (" . json_encode(array_values($found)) . ')');
}
// An auto rule with an input planContexts() doesn't sweep: the guard fails (part 1's check of AUTO_INPUTS).
$unswept = str_replace("        'auto_date' => ['now'],\n", "        'auto_date' => ['now', 'salt'],\n", $source);
inputs_check($unswept !== $source, 'the plant "an input with no sweep" finds AUTO_INPUTS');
eval(preg_replace('/^<\?php/', '', str_replace('class SuiteCRMDataTransformer', 'class PlanInputsUnswept', $unswept)));
$planted = (new ReflectionClass('PlanInputsUnswept'))->getConstant('AUTO_INPUTS');
inputs_check(array_values(array_diff($planted['auto_date'] ?? [], array_keys(PlanInputsUnswept::planContexts(5)[0]))) === ['salt'],
    "the guard fails on an auto input planContexts() doesn't sweep (auto_date's 'salt')");

// --- 7: the plan's config, through the sync's own loaders alone -------------------------------------------------------

$plugin = isset($argv[2]) ? @file_get_contents($argv[2]) : false;
$trait = isset($argv[2]) ? @file_get_contents(dirname($argv[2]) . '/classes/SurveyPlanTrait.php') : false;
inputs_check($plugin !== false && $trait !== false,
    "the plugin's SuiteCRMIntegration.php (the second argument) and its classes/SurveyPlanTrait.php are readable");
inputs_check($plugin !== false && strpos($plugin, 'use SuiteCRMSurveyPlan;') !== false && strpos($plugin, "require_once __DIR__ . '/classes/SurveyPlanTrait.php';") !== false,
    'the plugin uses the trait with the plan, so the sync and the plan run the same loaders');
if ($plugin !== false && $trait !== false) {
    $problems = inputs_plan_config([$plugin, $trait]);
    foreach ($problems as $p) {
        inputs_check(false, $p);
    }
    inputs_check($problems === [], "surveyPlan() reads its config through the sync's own loaders alone, and orders nothing itself");
    $at = "        [\$mappingsByModule, \$crmFields] = \$this->syncConfig(\$surveyId, \$refused, \$proposed, \$encrypted);\n";
    $loaders = [
        "the mappings read again" => ["        \$again = QuestionAttribute::model()->findAllByAttributes(['attribute' => 'suitecrm_mappings_json']);\n",
            'QuestionAttribute::model()->findAllByAttributes'],
        'the field list read again' => ["        \$again = \$this->getCacheManager()->getFields('Leads', false);\n", '$this->getCacheManager'],
        "the sync's mapping parser called directly" => ["        \$again = SuiteCRMDatabaseSchema::mappingsFromRows([]);\n",
            'SuiteCRMDatabaseSchema::mappingsFromRows'],
        'a plugin setting' => ["        \$again = \$this->get('field_mappings', 'Survey', \$surveyId);\n", '$this->get()'],
        'a second loader object' => ["        \$again = (new SuiteCRMDatabaseSchema())->getMappingsFromQuestionAttributes(\$surveyId);\n",
            'new SuiteCRMDatabaseSchema'],
        'an order of its own' => ["        usort(\$mappingsByModule, static function (\$a, \$b) { return 0; });\n", 'usort'],
    ];
    inputs_check(substr_count($trait, $at) === 1, "the plants of part 7 find surveyPlan()'s syncConfig() line (" . substr_count($trait, $at) . ')');
    foreach ($loaders as $what => [$line, $named]) {
        $found = inputs_plan_config([$plugin, str_replace($at, $at . $line, $trait)]);
        $hit = array_filter($found, static function ($p) use ($named) {
            return strpos($p, $named) !== false;
        });
        inputs_check($hit !== [], "the guard fails on $what in surveyPlan() (" . json_encode(array_values($found)) . ')');
    }
}

// --- 8: the response row: each question's own columns, and the language it was started in ------------------------------

if ($trait !== false) {
    $problems = inputs_row($trait, $source);
    foreach ($problems as $p) {
        inputs_check(false, $p);
    }
    inputs_check($problems === [], "answersOfRow() reads a response by its questions' own columns and by what surveyPlan() sweeps, and nothing else");
    $at = "        Yii::app()->loadHelper('common');\n        // getExtendedAnswer() reads";
    $rows = [
        'another column of the response' => ["        \$seed = (string) (\$values['seed'] ?? '');\n", "column 'seed'"],
        'a column by a name it makes' => ["        \$other = \$values['start' . 'date'] ?? null;\n", 'other than by a question'],
        'the whole row' => ["        \$filled = count(\$values);\n", 'other than by a question'],
        "the visitor's session" => ["        \$seen = Yii::app()->session['survey'];\n", '->session'],
        "another of the survey's settings" => ["        \$anonymous = \$survey->anonymized;\n", '$survey->anonymized'],
        "LimeSurvey's word in the request's language" => ["        \$other = gT('Other');\n", "gT('Other')"],
        'the clock' => ["        \$now = time();\n", 'time()'],
    ];
    inputs_check(substr_count($trait, $at) === 1, "the plants of part 8 find answersOfRow()'s first call (" . substr_count($trait, $at) . ')');
    foreach ($rows as $what => [$line, $named]) {
        $found = inputs_row(str_replace($at, $line . $at, $trait), $source);
        $hit = array_filter($found, static function ($p) use ($named) {
            return strpos($p, $named) !== false;
        });
        inputs_check($hit !== [], "the guard fails on a read of $what in answersOfRow() (" . json_encode(array_values($found)) . ')');
    }
    // A plan that runs one language alone, as round 7's did.
    $one = str_replace('array_unique($survey->getAllLanguages())', '[(string) $survey->language]', $trait, $count);
    inputs_check($count === 1 && inputs_row($one, $source) !== [], "the guard fails on a plan that sweeps no language ($count)");
    // An answersOfRow() that keeps a language the survey no longer has.
    $gone = str_replace('!in_array($language, $survey->getAllLanguages(), true)', "\$language === ''", $trait, $count);
    inputs_check($count === 1 && inputs_row($gone, $source) !== [], "the guard fails on a response read in a language its survey doesn't have ($count)");
    // And one that combines a sample in one language with another question's in the survey's own.
    $mixed = str_replace('$answersOf($other, $language)', '$answersOf($other, $languages[0])', $trait, $count);
    inputs_check($count === 1 && inputs_row($mixed, $source) !== [], "the guard fails on an answer set in two languages ($count)");
}

// --- 9: the routes in -------------------------------------------------------------------------------------------------

if ($plugin !== false && $trait !== false) {
    $problems = inputs_routes($plugin, $trait, $source);
    foreach ($problems as $p) {
        inputs_check(false, $p);
    }
    inputs_check($problems === [], "no allowed call and no step around answersOfRow() brings in an input the plan doesn't sweep");
    // [file, the text to change, its change, a piece of the failure]
    $routes = [
        "the field map in no language" => ['trait', "createFieldMap(\$survey, 'full', false, false, \$language)", "createFieldMap(\$survey, 'full', false, false)", 'createFieldMap'],
        "an option's text in the survey's language" => ['trait', '($qid, $code, $language, $scale)', '($qid, $code, $survey->language, $scale)', 'getAnswerFromCode'],
        "the request's language over the row's" => ['plugin', '$survey, $row->attributes);', "\$survey, ['startlanguage' => App()->language] + \$row->attributes);", 'readableAnswers()'],
        "the order the respondent saw" => ['trait', '$places[$qid] ?? PHP_INT_MAX', "(int) (\$field['questionSeq'] ?? 0)", "'questionSeq'"],
        'a random place' => ['trait', '$places[$qid] ?? PHP_INT_MAX', 'mt_rand(0, 9) + $places[$qid]', "each question's place"],
        "a random order of the survey's tables" => ['trait', "'g.group_order, g.gid, q.question_order, q.qid'", "'RAND()'", 'questionPlaces()'],
        'a variable named by another' => ['trait', "        Yii::app()->loadHelper('common');\n        // getExtendedAnswer() reads",
            "        \$n = 'values';\n        \$seed = \$\$n['seed'] ?? '';\n        Yii::app()->loadHelper('common');\n        // getExtendedAnswer() reads", '$$'],
        'the answers changed by the sync' => ['plugin', "            \$answers = \$this->readableAnswers(\$surveyId, \$responseId);\n",
            "            \$answers = \$this->readableAnswers(\$surveyId, \$responseId);\n            shuffle(\$answers);\n", '$answers'],
        "the request's language added to the answers" => ['plugin', "            \$answers = \$this->readableAnswers(\$surveyId, \$responseId);\n",
            "            \$answers = \$this->readableAnswers(\$surveyId, \$responseId);\n            \$answers += [App()->language];\n", '$answers other than'],
        'the response changed before the sync' => ['plugin', "        \$response = SuiteCRMDataTransformer::responseByCodes(",
            "        \$response['hour'] = 1;\n        \$response = SuiteCRMDataTransformer::responseByCodes(", '$response other than'],
        "a class method over the trait's" => ['plugin', "    use SuiteCRMSurveyPlan;\n", "    use SuiteCRMSurveyPlan;\n    protected function QuestionPlaces(int \$surveyId): array { return array_flip(App()->session['order'] ?? []); }\n",
            'the class declares questionPlaces()'],
        "the questions emptied in the request's language" => ['plugin', "        \$questions = \$this->getQuestionInfo(\$surveyId);\n",
            "        \$questions = \$this->getQuestionInfo(\$surveyId);\n        if (App()->language === 'de') { \$questions = []; }\n", 'processWithDynamicMapping() isn'],
        "a module dropped in the request's language" => ['plugin', "        \$this->logRefusedMappings(\$refused, \$surveyId, \$responseId);\n",
            "        if (App()->language === 'de') { unset(\$mappingsByModule['Cases']); }\n        \$this->logRefusedMappings(\$refused, \$surveyId, \$responseId);\n", 'processWithDynamicMapping() isn'],
        'the questions changed after the first module' => ['plugin', "                \$moduleData = \$transformResult['data'][\$module] ?? [];\n",
            "                \$moduleData = \$transformResult['data'][\$module] ?? [];\n                \$questions = array_reverse(\$questions, true);\n", 'processWithDynamicMapping() isn'],
        "a key of the sync's context" => ['plugin', "['surveyId' => \$surveyId, 'responseId' => \$responseId],\n", "['surveyId' => \$surveyId, 'responseId' => \$responseId, 'now' => \$_SESSION['t'] ?? 0],\n",
            'processWithDynamicMapping() isn'],
        'the session in syncConfig()' => ['trait', '        return [$mappingsByModule, $crmFields];',
            "        if (App()->session['x'] ?? false) { unset(\$mappingsByModule['Cases']); }\n        return [\$mappingsByModule, \$crmFields];", 'syncConfig() isn'],
        'the session in unlistedFields()' => ['trait', '        return $unlisted;', "        return isset(\$_SESSION['x']) ? [] : \$unlisted;", 'unlistedFields() isn'],
        "the request's language in getQuestionInfo()" => ['trait', '                    \'type\' => $question->type,', "                    'type' => App()->language === 'de' ? 'S' : \$question->type,", 'getQuestionInfo() isn'],
        'the clock in answerShape()' => ['transformer', "        return ['raw' => \$raw, 'lines' => \$lines, 'inline' => \$inline];",
            "        \$lines = time() % 2 ? \$lines : [];\n        return ['raw' => \$raw, 'lines' => \$lines, 'inline' => \$inline];", 'time()'],
    ];
    foreach ($routes as $what => [$where, $old, $new, $named]) {
        $files = ['plugin' => $plugin, 'trait' => $trait, 'transformer' => $source];
        $files[$where] = str_replace($old, $new, $files[$where], $count);
        $found = inputs_routes($files['plugin'], $files['trait'], $files['transformer']);
        $hit = array_filter($found, static function ($p) use ($named) {
            return strpos($p, $named) !== false;
        });
        inputs_check($count === 1 && $hit !== [], "the guard fails on $what ($count; " . json_encode(array_values($found)) . ')');
    }
}

echo "inputs: $checks checks, $failed failed\n";
exit($failed === 0 ? 0 : 1);
