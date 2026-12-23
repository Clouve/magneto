<?php
/**
 * The plan's runs, for tests without LimeSurvey: transformResponse() with a trace on each answer set in each context,
 * then planOfRuns(), as SuiteCRMIntegration::surveyPlan() does with the answer sets it makes on LimeSurvey (D503-934).
 *
 * plan_run($t, $mappings, $questions, $fields, $sets, $contexts): the plans by module and field. $mappings, $questions
 * and $fields as transformResponse() takes them; $sets a list of answer sets (question id => readableAnswers()'s
 * answer), each run in every one of $contexts (planContexts(5)'s first when null).
 * plan_short($plan): one field's plan with only what a test compares: mode, auto, never, can_empty, why, fills.
 */
function plan_run($t, array $mappings, array $questions, array $fields, array $sets, ?array $contexts = null): array
{
    $traces = [];
    foreach ($sets as $answers) {
        foreach ($contexts ?? [SuiteCRMDataTransformer::planContexts(5)[0]] as $ctx) {
            $trace = [];
            $t->transformResponse([], $mappings, $questions, $fields, $ctx, $answers, $trace);
            $traces[] = $trace;
        }
    }
    return $t->planOfRuns($traces);
}

function plan_short(?array $plan): array
{
    if ($plan === null) {
        return ['none'];
    }
    return ['mode' => $plan['mode'], 'auto' => $plan['auto'], 'never' => $plan['never'], 'can_empty' => $plan['can_empty'],
        'why' => $plan['why'], 'fills' => $plan['fills']];
}

/** An answer as readableAnswers() gives a typed one. */
function plan_answer($raw, array $lines, int $order, string $question = 'Q'): array
{
    return ['raw' => $raw, 'lines' => $lines, 'inline' => false, 'question' => $question, 'order' => $order];
}
