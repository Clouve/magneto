<?php

/**
 * Data Transformer for SuiteCRM Integration
 *
 * Transforms LimeSurvey response data to SuiteCRM-compatible format.
 * Handles field type compatibility, validation, one-to-many field mappings,
 * and auto-generation of values for required fields.
 *
 * @author Clouve
 * @version 2.3.0
 */
class SuiteCRMDataTransformer
{
    /**
     * Available transformation rules for one-to-many mappings
     * These allow a single question value to be transformed differently for each target field
     */
    public const TRANSFORM_RULES = [
        'none' => 'No transformation (use value as-is)',
        'split_first' => 'Split by space/comma, take first part (e.g., "John Doe" → "John")',
        'split_last' => 'Split by space/comma, take last part (e.g., "John Doe" → "Doe")',
        'split_middle' => 'Split by space, take middle parts (e.g., "John A. Doe" → "A.")',
        'uppercase' => 'Convert to uppercase',
        'lowercase' => 'Convert to lowercase',
        'trim' => 'Trim whitespace',
        'email_domain' => 'Extract domain from email (e.g., "user@example.com" → "example.com")',
        'email_local' => 'Extract local part from email (e.g., "user@example.com" → "user")',
        // Auto-generation rules - generate values at CRM record creation time
        'auto_uuid' => '⚡ Auto-generate: Unique ID (UUID format)',
        'auto_number' => '⚡ Auto-generate: Sequential number (timestamp-based)',
        'auto_date' => '⚡ Auto-generate: Current date',
        'auto_datetime' => '⚡ Auto-generate: Current date and time',
        'auto_timestamp' => '⚡ Auto-generate: Unix timestamp',
        'auto_survey_ref' => '⚡ Auto-generate: Survey reference (SurveyID-ResponseID)',
    ];

    /**
     * The SuiteCRM field types that get an answer as readable text (a list's option, "Yes", a rating's number). Every
     * other type (enum, bool, int, date, email, multienum, ...) gets the stored code, as LimeSurvey keeps it.
     */
    public const TEXT_FIELD_TYPES = ['varchar', 'name', 'phone', 'url', 'char', 'text', 'longtext'];

    /** Of those, the types that hold several lines. */
    public const LONG_TEXT_FIELD_TYPES = ['text', 'longtext'];

    /**
     * Each LimeSurvey question type by what readableAnswers() gives for it: typed text, a list's code and option, a
     * yes/no, a gender, a 5-point choice, a date, a number, a language, a file upload, a multiple choice's ticked
     * options, an array's rows (no one stored code), a ranking, or nothing (a text display). rawSamples() makes each
     * family's stored values, and the plan (SuiteCRMIntegration::surveyPlan()) runs them through the sync itself.
     */
    private const ANSWER_FAMILIES = [
        'S' => 'typed', 'T' => 'typed', 'U' => 'typed', '*' => 'typed',
        'L' => 'list', '!' => 'list', 'O' => 'list',
        'Y' => 'yesno', 'G' => 'gender', '5' => 'scale', 'D' => 'date', 'N' => 'number', 'I' => 'language',
        '|' => 'file', 'M' => 'choices', 'P' => 'choices', 'R' => 'ranking', 'X' => 'none',
        'A' => 'rows', 'B' => 'rows', 'C' => 'rows', 'E' => 'rows', 'F' => 'rows', 'H' => 'rows', '1' => 'rows',
        ':' => 'rows', ';' => 'rows', 'Q' => 'rows', 'K' => 'rows',
    ];

    /**
     * Rules that generate values regardless of input (auto-generation rules)
     */
    private const AUTO_GENERATE_RULES = [
        'auto_uuid',
        'auto_number',
        'auto_date',
        'auto_datetime',
        'auto_timestamp',
        'auto_survey_ref',
    ];

    /**
     * What each auto rule's value depends on besides the rule: the inputs generateAutoValue() reads from $context (the
     * clock is 'now'). The plan runs the sync in every combination of PLAN_SWEEP's values (planContexts()), so it says
     * 'always' or 'never' only about inputs it tried (tests/lib/limesurvey-plan-inputs.php lists every input of the
     * sync's field path, and fails on one that isn't swept).
     */
    private const AUTO_INPUTS = [
        'auto_uuid' => ['uuidBytes'],
        'auto_number' => ['now', 'autoSuffix'],
        'auto_date' => ['now'],
        'auto_datetime' => ['now'],
        'auto_timestamp' => ['now'],
        'auto_survey_ref' => ['surveyId', 'responseId'],
    ];

    /**
     * The values the plan tries for each input of an auto rule: values on both sides of every cast that reads them,
     * fixed, so the plan is the same whenever it is asked (tests/lib/limesurvey-plan-inputs.php checks each rule and
     * SuiteCRM type against a dense sweep of the input, in two time zones).
     *   'now'         a Unix time, one inside the 67.5-hour windows (about every 11.6 days) in which strtotime() reads a
     *                 Unix time written as text as a date (1800400000), and one outside them (1800000000). No auto value
     *                 is cast from such text since D503-919 (a date field reads auto_timestamp's int as that instant), so
     *                 the instant decides no cast now, and the dense sweep checks that it stays so.
     *   'autoSuffix'  auto_number's random part: 0000 makes the number read as a date and time, 9999 doesn't.
     *   'uuidBytes'   auto_uuid's 16 random bytes: a UUID of digits only, the likeliest to read as a number or a date,
     *                 and one with letters.
     *   'surveyId', 'responseId': LimeSurvey's smallest and largest survey ids (the dense sweep's; the plan runs with
     *                 the survey's own id); the first response and a large one.
     */
    private const PLAN_SWEEP = [
        'now' => [1800000000, 1800400000],
        'autoSuffix' => [0, 9999],
        'uuidBytes' => ["\x12\x34\x56\x78\x12\x34\x45\x67\x89\x01\x23\x45\x67\x89\x01\x23",
                        "\xab\xcd\xef\xab\xcd\xef\xab\xcd\xef\xab\xcd\xef\xab\xcd\xef\xab"],
        'surveyId' => [100000, 999999],
        'responseId' => [1, 2147483647],
    ];

    /** The question types whose Other option LimeSurvey stores in a field of its own: a list's, and a multiple choice's. */
    private const OTHER_TYPES = ['L', '!', 'M', 'P'];

    /**
     * Transform a LimeSurvey response value to SuiteCRM format
     * 
     * @param mixed $value Raw response value
     * @param string $questionType LimeSurvey question type
     * @param array $crmFieldDef SuiteCRM field definition
     * @return mixed Transformed value
     */
    public function transformValue($value, string $questionType, array $crmFieldDef)
    {
        $crmType = $crmFieldDef['type'] ?? 'varchar';
        
        // Handle empty values
        if ($value === null || $value === '') {
            return $crmFieldDef['default'] ?? null;
        }
        
        // Type-specific transformations
        switch ($crmType) {
            case 'bool':
                return $this->transformToBoolean($value);

            case 'int':
            case 'integer':
                return $this->transformToInteger($value);

            case 'float':
            case 'decimal':
            case 'currency':
                return $this->transformToFloat($value);

            case 'date':
                return $this->transformToDate($value);

            case 'datetime':
                return $this->transformToDateTime($value);

            case 'multienum':
                return $this->transformToMultienum($value);

            case 'email':
                return $this->transformToEmail($value);

            case 'varchar':
            case 'text':
            default:
                return $this->transformToString($value, $crmFieldDef);
        }
    }

    /**
     * Transform value to boolean
     */
    private function transformToBoolean($value): bool
    {
        if (is_bool($value)) {
            return $value;
        }

        $trueValues = ['Y', 'Yes', 'yes', '1', 'true', 'TRUE', 'on'];
        return in_array($value, $trueValues, true);
    }

    /**
     * Transform value to integer
     */
    private function transformToInteger($value): ?int
    {
        if (is_numeric($value)) {
            return (int)$value;
        }
        return null;
    }

    /**
     * Transform value to float
     */
    private function transformToFloat($value): ?float
    {
        if (is_numeric($value)) {
            return (float)$value;
        }
        return null;
    }

    /**
     * Transform value to date format (Y-m-d). An int is a Unix time, the value auto_timestamp makes: that instant's date
     * (D503-919; strtotime() read one as a time of day in year 0000, or not at all). Text, digits included, is read by
     * strtotime() as before.
     */
    private function transformToDate($value): ?string
    {
        if (empty($value)) {
            return null;
        }
        if (is_int($value)) {
            return date('Y-m-d', $value);
        }

        $timestamp = strtotime($value);
        if ($timestamp === false) {
            return null;
        }

        return date('Y-m-d', $timestamp);
    }

    /**
     * Transform value to datetime format (Y-m-d H:i:s). An int is a Unix time, as for a date (transformToDate()).
     */
    private function transformToDateTime($value): ?string
    {
        if (empty($value)) {
            return null;
        }
        if (is_int($value)) {
            return date('Y-m-d H:i:s', $value);
        }

        $timestamp = strtotime($value);
        if ($timestamp === false) {
            return null;
        }

        return date('Y-m-d H:i:s', $timestamp);
    }

    /**
     * Transform value to multienum format (comma-separated)
     */
    private function transformToMultienum($value): string
    {
        if (is_array($value)) {
            return '^' . implode('^,^', $value) . '^';
        }

        // Handle LimeSurvey multiple choice format
        if (is_string($value) && strpos($value, '|') !== false) {
            $parts = explode('|', $value);
            return '^' . implode('^,^', $parts) . '^';
        }

        return '^' . $value . '^';
    }

    /**
     * Transform value to email format
     */
    private function transformToEmail($value): ?string
    {
        $value = trim($value);

        if (filter_var($value, FILTER_VALIDATE_EMAIL)) {
            return $value;
        }

        return null;
    }

    /**
     * Transform value to string with length validation
     */
    private function transformToString($value, array $fieldDef): string
    {
        $value = (string)$value;

        // Trim to max length if specified. SuiteCRM counts characters, and a cut inside a character would leave text
        // that is not UTF-8, which no JSON request can carry.
        $maxLength = $fieldDef['maxLength'] ?? $fieldDef['len'] ?? null;
        if ($maxLength && mb_strlen($value, 'UTF-8') > $maxLength) {
            $value = mb_substr($value, 0, (int) $maxLength, 'UTF-8');
        }

        return $value;
    }

    /**
     * Validate a value against CRM field constraints
     *
     * @param mixed $value Value to validate
     * @param array $crmFieldDef Field definition
     * @return array Validation result with 'valid' and 'errors' keys
     */
    public function validateValue($value, array $crmFieldDef): array
    {
        $errors = [];

        // Check required
        if (($crmFieldDef['required'] ?? false) && ($value === null || $value === '')) {
            $errors[] = "Field '{$crmFieldDef['label']}' is required";
        }

        // Check max length
        $maxLength = $crmFieldDef['maxLength'] ?? $crmFieldDef['len'] ?? null;
        if ($maxLength && is_string($value) && mb_strlen($value, 'UTF-8') > $maxLength) {
            $errors[] = "Field '{$crmFieldDef['label']}' exceeds maximum length of {$maxLength}";
        }

        // Check email format
        if (($crmFieldDef['type'] ?? '') === 'email' && !empty($value)) {
            if (!filter_var($value, FILTER_VALIDATE_EMAIL)) {
                $errors[] = "Field '{$crmFieldDef['label']}' must be a valid email address";
            }
        }

        return [
            'valid' => empty($errors),
            'errors' => $errors
        ];
    }

    /**
     * Apply a transformation rule to a value
     *
     * @param mixed $value The original value
     * @param string $rule The transformation rule to apply
     * @param array $context Optional context (surveyId, responseId) for auto-generation
     * @return mixed The transformed value
     */
    public function applyTransformRule($value, string $rule, array $context = [])
    {
        // Handle auto-generation rules first (they generate values regardless of input)
        if ($this->isAutoGenerateRule($rule)) {
            return $this->generateAutoValue($rule, $context);
        }

        // A multiple choice's ticked codes, for a multienum field: the rules are for text.
        if (is_array($value)) {
            return $value;
        }

        // For regular rules, return early if no value or rule
        if (empty($rule) || $rule === 'none' || $value === null || $value === '') {
            return $value;
        }

        $value = (string)$value;

        switch ($rule) {
            case 'split_first':
                // Split by space or comma, return first part
                $parts = preg_split('/[\s,]+/', trim($value), -1, PREG_SPLIT_NO_EMPTY);
                return !empty($parts) ? $parts[0] : $value;

            case 'split_last':
                // Split by space or comma, return last part
                $parts = preg_split('/[\s,]+/', trim($value), -1, PREG_SPLIT_NO_EMPTY);
                return !empty($parts) ? end($parts) : $value;

            case 'split_middle':
                // Split by space, return middle parts (everything except first and last)
                $parts = preg_split('/\s+/', trim($value), -1, PREG_SPLIT_NO_EMPTY);
                if (count($parts) <= 2) {
                    return '';
                }
                array_shift($parts); // Remove first
                array_pop($parts);   // Remove last
                return implode(' ', $parts);

            case 'uppercase':
                return mb_strtoupper($value, 'UTF-8');

            case 'lowercase':
                return mb_strtolower($value, 'UTF-8');

            case 'trim':
                return trim($value);

            case 'email_domain':
                // Extract domain from email
                if (strpos($value, '@') !== false) {
                    $parts = explode('@', $value);
                    return end($parts);
                }
                return $value;

            case 'email_local':
                // Extract local part from email
                if (strpos($value, '@') !== false) {
                    $parts = explode('@', $value);
                    return $parts[0];
                }
                return $value;

            default:
                return $value;
        }
    }

    /**
     * Check if a rule is an auto-generation rule
     *
     * @param string $rule The rule to check
     * @return bool True if it's an auto-generation rule
     */
    public function isAutoGenerateRule(string $rule): bool
    {
        return in_array($rule, self::AUTO_GENERATE_RULES, true);
    }

    /**
     * Generate an auto-value based on the rule type. Each input it reads from outside the response is in $context, so
     * that the plan can make the value with the inputs that decide a field's cast (AUTO_INPUTS, PLAN_SWEEP): 'now' (a
     * Unix time; the clock when it is missing, as at every sync), 'autoSuffix' (auto_number's random part), 'uuidBytes'
     * (auto_uuid's 16 random bytes), 'surveyId' and 'responseId'.
     *
     * @param string $rule The auto-generation rule
     * @param array $context Context (surveyId, responseId; the plan also gives now, autoSuffix and uuidBytes)
     * @return mixed The generated value
     */
    private function generateAutoValue(string $rule, array $context = [])
    {
        $now = isset($context['now']) ? (int) $context['now'] : time();
        switch ($rule) {
            case 'auto_uuid':
                return $this->generateUuid(isset($context['uuidBytes']) ? (string) $context['uuidBytes'] : null);

            case 'auto_number':
                return $this->generateSequentialNumber(isset($context['autoSuffix']) ? (int) $context['autoSuffix'] : null, $now);

            case 'auto_date':
                return date('Y-m-d', $now);

            case 'auto_datetime':
                return date('Y-m-d H:i:s', $now);

            case 'auto_timestamp':
                return $now;

            case 'auto_survey_ref':
                return $this->generateSurveyReference($context, $now);

            default:
                return null;
        }
    }

    /**
     * Generate a UUID v4
     *
     * @param string|null $bytes Its 16 bytes, fixed (the plan's contexts); random when null, as at every sync
     * @return string UUID string
     */
    private function generateUuid(?string $bytes = null): string
    {
        if ($bytes !== null && strlen($bytes) === 16) {
            $data = $bytes;
        } elseif (function_exists('random_bytes')) {
            $data = random_bytes(16);
        } else {
            $data = openssl_random_pseudo_bytes(16);
        }

        // Set version (4) and variant bits
        $data[6] = chr(ord($data[6]) & 0x0f | 0x40); // version 4
        $data[8] = chr(ord($data[8]) & 0x3f | 0x80); // variant

        return vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split(bin2hex($data), 4));
    }

    /**
     * Generate a sequential number based on timestamp and random suffix
     * Format: YYYYMMDD-HHMMSS-XXXX (e.g., 20240115-143052-7829)
     *
     * @param int|null $suffix The random part, fixed (the plan's contexts: some suffixes make the number read as a
     *                         date and time, others don't); a random one when null, as at every sync
     * @param int|null $now The time it is made at (a Unix time); the clock when null
     * @return string Sequential number
     */
    private function generateSequentialNumber(?int $suffix = null, ?int $now = null): string
    {
        $datePart = date('Ymd-His', $now ?? time());
        $randomPart = str_pad((string) ($suffix ?? mt_rand(0, 9999)), 4, '0', STR_PAD_LEFT);
        return $datePart . '-' . $randomPart;
    }

    /**
     * Generate a survey reference combining survey and response IDs
     *
     * @param array $context Context with surveyId and responseId
     * @param int|null $now The time to stand in for a missing responseId (the sync always gives one); the clock when null
     * @return string Survey reference
     */
    private function generateSurveyReference(array $context, ?int $now = null): string
    {
        $surveyId = $context['surveyId'] ?? 'S';
        $responseId = $context['responseId'] ?? ($now ?? time());
        return "LS-{$surveyId}-{$responseId}";
    }

    /**
     * Get available transformation rules
     *
     * @return array Associative array of rule_key => description
     */
    public function getTransformRules(): array
    {
        return self::TRANSFORM_RULES;
    }

    /**
     * Transform complete survey response to CRM payload (one-to-many mappings)
     *
     * Each question can map to multiple CRM fields with optional transformation rules.
     * Example: A "Full Name" question can populate both first_name (with split_first)
     * and last_name (with split_last) fields in SuiteCRM.
     *
     * Auto-generation rules (auto_uuid, auto_number, etc.) will generate values
     * regardless of whether a question response exists, making them suitable for
     * required CRM fields that don't need user input.
     *
     * What a field gets (fieldOutcome()); with $trace, also what each field's rows gave, for the plan (planOfRuns()):
     *   - a text field (TEXT_FIELD_TYPES) gets the answer as readable text when $answers has it: a list's option, a
     *     yes/no's Yes or No, a multiple choice's ticked options, an array's "row: answer" parts. Several questions
     *     mapped to one text field each arrive as "question: answer", in the survey's order, one per line on a long
     *     text field (LONG_TEXT_FIELD_TYPES) and separated by "; " on a one-line one. One answered question arrives
     *     alone, as its answer.
     *   - any other field gets the stored code of the first answered question in the survey's order whose code fits
     *     it: a multiple choice's ticked codes fit a multienum field only, a question that keeps its answers per row
     *     (an array, a multiple short text) has no one code, and a number, date or email field takes only a code its
     *     type reads (transformValue()).
     *   - a field with an auto-generate rule gets that rule's value alone, when the value fits the field's type.
     * Without $answers (or for a question it lacks) the stored code from $response is used for every field, as
     * before.
     *
     * A module gets a record when one of its questions was answered and one of its fields has a value; an auto value
     * counts only then. A module that was answered and gets no record is one where no answer arrived: the field's
     * type took nothing of it, or its rule left nothing, or an auto value didn't fit. Those modules are in 'empty',
     * with each [question id, field, step, rule, field type] (fieldOutcome()'s steps), for the sync log.
     *
     * @param array $response LimeSurvey response data (question_code => value)
     * @param array $mappings Field mappings: question_id => [array of mapping_info]
     *                        Each mapping_info contains: crm_module, crm_field_name, transform_rule
     * @param array $questions Questions info (question_id => question_info with type)
     * @param array $crmFields CRM field definitions by module
     * @param array $context Optional context (surveyId, responseId) for auto-generation
     * @param array $answers Optional readable answers: question_id => ['raw' => the stored code (a list of ticked
     *                       codes for a multiple choice), 'lines' => the readable parts, 'inline' => whether the parts
     *                       read as one line joined by ", ", 'question' => the question's text, 'order' => its place
     *                       in the survey]
     * @return array Transformed data grouped by module with 'data', 'errors', 'valid' and 'empty' keys
     */
    public function transformResponse(
        array $response,
        array $mappings,
        array $questions,
        array $crmFields,
        array $context = [],
        array $answers = [],
        ?array &$trace = null
    ): array {
        $result = [];
        $errors = [];
        // The modules one of whose questions was answered.
        $answered = [];
        // Per module, what didn't arrive: [question id, field, step, rule, field type].
        $emptied = [];

        // Every field's mappings, with the question each comes from, in the survey's order.
        $byField = [];
        foreach ($mappings as $questionId => $mappingsList) {
            // mappingsList is always an array of mappings (one-to-many)
            if (!is_array($mappingsList) || empty($mappingsList)) {
                continue;
            }
            foreach (array_values($mappingsList) as $row => $mapping) {
                if (!is_array($mapping) || !isset($mapping['crm_module']) || !isset($mapping['crm_field_name'])) {
                    continue;
                }
                // Every row the question stores, with its place in the question's stored list (the loader's 'row'):
                // the plan names rows by it.
                $byField[$mapping['crm_module']][$mapping['crm_field_name']][] = [(int) $questionId, $mapping,
                    (int) ($mapping['row'] ?? $row)];
            }
        }

        foreach ($byField as $module => $fields) {
            foreach ($fields as $fieldName => $entries) {
                $entries = $this->surveyOrdered($entries, $answers, $questions);
                $fieldDef = $crmFields[$module][$fieldName] ?? ['type' => 'varchar'];
                $outcome = $this->fieldOutcome(array_map(static function ($entry) {
                    return [$entry[0], (string) ($entry[1]['transform_rule'] ?? '')];
                }, $entries), $fieldDef, $response, $questions, $answers, $context);
                // The plan (surveyPlan()) runs this same call on the answers it sweeps, and reads what came of each
                // mapping here: [question id, rule, the row's place in its question's list] in the order fieldOutcome()
                // took them, and its outcome. The sync passes no $trace.
                if ($trace !== null) {
                    $trace[$module][$fieldName] = [
                        'type' => (string) ($fieldDef['type'] ?? 'varchar'),
                        'entries' => array_map(static function ($entry) {
                            return [$entry[0], (string) ($entry[1]['transform_rule'] ?? ''), $entry[2]];
                        }, $entries),
                        'outcome' => $outcome,
                    ];
                }
                // A module gets a record when one of its questions was answered, as in 5.0.2, whatever then becomes of
                // the answer: an auto rule's value stands in for it, and its field's type or its rule may take nothing
                // of it.
                if ($outcome['answered'] !== []) {
                    $answered[$module] = true;
                }
                foreach ($outcome['emptied'] as [$questionId, $step, $rule, $type]) {
                    $emptied[$module][] = [$questionId, $fieldName, $step, $rule, $type];
                }
                if (!$outcome['has']) {
                    continue;
                }

                // Validate
                $validation = $this->validateValue($outcome['value'], $fieldDef);
                if (!$validation['valid']) {
                    $errors = array_merge($errors, $validation['errors']);
                }

                // Group by module
                if (!isset($result[$module])) {
                    $result[$module] = [];
                }
                $result[$module][$fieldName] = $outcome['value'];
            }
        }

        // An auto-generated value is made whether or not its question was shown. Alone it must not make a record:
        // a survey that asks for a lead or a case, depending on an answer, would otherwise get an empty record of
        // the other kind for every response. A module gets a record only when one of its questions was answered.
        foreach (array_keys($result) as $module) {
            if (empty($answered[$module])) {
                unset($result[$module]);
            }
        }
        // An answered module with no record: no answer of it arrived in a field.
        $empty = [];
        foreach (array_keys($answered) as $module) {
            if (!isset($result[$module]) && !empty($emptied[$module])) {
                $empty[$module] = $emptied[$module];
            }
        }

        return [
            'data' => $result,
            'errors' => $errors,
            'valid' => empty($errors),
            'empty' => $empty
        ];
    }

    /**
     * The contexts the plan runs the sync in (SuiteCRMIntegration::surveyPlan(), D503-934): every combination of
     * PLAN_SWEEP's values, with the survey's own id.
     */
    public static function planContexts(int $surveyId): array
    {
        $contexts = [['surveyId' => $surveyId]];
        foreach (['now', 'autoSuffix', 'uuidBytes', 'responseId'] as $input) {
            $next = [];
            foreach ($contexts as $context) {
                foreach (self::PLAN_SWEEP[$input] as $value) {
                    $next[] = $context + [$input => $value];
                }
            }
            $contexts = $next;
        }
        return $contexts;
    }

    /**
     * The shape of a field's mappings, before any answer: 'mode' and 'join' as planOfRuns() gives them, and 'auto', the
     * question of the first mapping in the survey's order whose rule is an auto rule, and 'autoAt', that mapping's place
     * in $entries (a question can map one field twice, and only the row with the auto rule makes the value: D503-934).
     * $entries: [question id, rule].
     */
    private function fieldShape(array $entries, string $crmType): array
    {
        $auto = null;
        $autoAt = null;
        foreach (array_values($entries) as $at => $entry) {
            if ($this->isAutoGenerateRule((string) $entry[1])) {
                $auto = (int) $entry[0];
                $autoAt = $at;
                break;
            }
        }
        $isText = in_array($crmType, self::TEXT_FIELD_TYPES, true);
        $join = null;
        if ($auto === null && $isText) {
            $join = in_array($crmType, self::LONG_TEXT_FIELD_TYPES, true) ? "\n" : '; ';
        }
        return ['mode' => $auto !== null ? 'auto' : ($isText ? 'all' : 'one'), 'auto' => $auto, 'autoAt' => $autoAt,
            'join' => $join];
    }

    /**
     * What one field gets from the questions mapped to it, by the sync's steps, in this order: whether each question
     * was answered (hasAnswer()); its answer for this field (answerFor(): readable text for a text field, the stored
     * code for any other, nothing when the code can't go there); its rule (applyTransformRule()); then the field's
     * type (transformValue()). A value that comes out null, '' or an empty list at any step is no value. Both
     * transformResponse() runs it for each answer set, at every sync and in the plan's dry runs, so the two can't
     * disagree. $entries: [question id, rule] in the survey's order. Returns:
     *   'has'      whether the field gets a value, and 'value' that value;
     *   'used'     the places in $entries of the mappings whose answer (or auto value) is in that value;
     *   'answered' the questions that were answered;
     *   'emptied'  for each answered question whose answer didn't arrive, and for an auto value that doesn't fit:
     *              [question id, step, rule, field type, place in $entries]. The step is 'type' (the field's type took nothing of the
     *              answer, in answerFor() or transformValue()), 'rule' (the rule left nothing) or 'value' (the auto
     *              rule's value doesn't fit the field's type).
     */
    private function fieldOutcome(array $entries, array $fieldDef, array $response, array $questions, array $answers, array $context): array
    {
        $crmType = (string) ($fieldDef['type'] ?? 'varchar');
        $entries = array_values($entries);
        $shape = $this->fieldShape($entries, $crmType);
        $answered = [];
        foreach ($entries as [$questionId]) {
            if ($this->hasAnswer((int) $questionId, $response, $questions, $answers)) {
                $answered[] = (int) $questionId;
            }
        }
        $emptied = [];

        if ($shape['mode'] === 'auto') {
            // An auto-generated value stands alone in its field, whether or not its question was shown. It comes from
            // the mapping with the auto rule, never from another mapping of the same question to this field (D503-934).
            $at = $shape['autoAt'];
            [$questionId, $rule] = $entries[$at];
            $value = $this->transformValue($this->applyTransformRule(null, (string) $rule, $context),
                (string) ($questions[$questionId]['type'] ?? 'S'), $fieldDef);
            if (self::isNoValue($value)) {
                $emptied[] = [(int) $questionId, 'value', (string) $rule, $crmType, $at];
                return ['has' => false, 'value' => null, 'used' => [], 'answered' => $answered, 'emptied' => $emptied];
            }
            return ['has' => true, 'value' => $value, 'used' => [$at], 'answered' => $answered, 'emptied' => $emptied];
        }

        $parts = [];
        foreach ($entries as $at => [$questionId, $rule]) {
            $questionId = (int) $questionId;
            $rule = (string) $rule;
            if (!in_array($questionId, $answered, true)) {
                continue;
            }
            $value = $this->answerFor($questionId, $response, $questions, $answers, $crmType);
            if (self::isNoValue($value)) {
                $emptied[] = [$questionId, 'type', $rule, $crmType, $at];
                continue;
            }
            $value = $this->applyTransformRule($value, $rule, $context);
            if (self::isNoValue($value)) {
                $emptied[] = [$questionId, 'rule', $rule, $crmType, $at];
                continue;
            }
            $questionType = (string) ($questions[$questionId]['type'] ?? 'S');
            if ($shape['mode'] === 'one') {
                // A field that isn't text takes one answer: the first in the survey's order that its type reads.
                $value = $this->transformValue($value, $questionType, $fieldDef);
                if (self::isNoValue($value)) {
                    $emptied[] = [$questionId, 'type', $rule, $crmType, $at];
                    continue;
                }
                return ['has' => true, 'value' => $value, 'used' => [$at], 'answered' => $answered, 'emptied' => $emptied];
            }
            $parts[] = [$questionId, $value, $questionType, $rule, $at];
        }
        if ($parts === []) {
            return ['has' => false, 'value' => null, 'used' => [], 'answered' => $answered, 'emptied' => $emptied];
        }

        if (count($parts) === 1) {
            $value = $parts[0][1];
        } else {
            $labelled = [];
            foreach ($parts as [$questionId, $part]) {
                $label = $this->questionLabel($questionId, $answers, $questions);
                $labelled[] = $label === '' ? (string) $part : $label . ': ' . $part;
            }
            $value = implode((string) $shape['join'], $labelled);
        }
        $value = $this->transformValue($value, $parts[0][2], $fieldDef);
        if (self::isNoValue($value)) {
            foreach ($parts as [$questionId, , , $rule, $at]) {
                $emptied[] = [$questionId, 'type', $rule, $crmType, $at];
            }
            return ['has' => false, 'value' => null, 'used' => [], 'answered' => $answered, 'emptied' => $emptied];
        }
        return ['has' => true, 'value' => $value, 'used' => array_column($parts, 4), 'answered' => $answered,
            'emptied' => $emptied];
    }

    /** No value for a field: null, '' or an empty list. false is a value (a yes/no field's No). */
    private static function isNoValue($value): bool
    {
        return $value === null || $value === '' || $value === [];
    }

    /**
     * Whether the person answered a question, whatever field it goes to: a stored code (a ticked option for a multiple
     * choice) or a readable part, or, without a readable answer, a stored value under the question's code.
     */
    private function hasAnswer(int $questionId, array $response, array $questions, array $answers): bool
    {
        if (isset($answers[$questionId])) {
            $raw = $answers[$questionId]['raw'] ?? null;
            if (is_array($raw) ? $raw !== [] : ($raw !== null && (string) $raw !== '')) {
                return true;
            }
            foreach ($answers[$questionId]['lines'] ?? [] as $line) {
                if ((string) $line !== '') {
                    return true;
                }
            }
            return false;
        }
        $questionCode = $this->findQuestionCode($questionId, $questions);
        return $questionCode !== null && isset($response[$questionCode]) && !self::isNoValue($response[$questionCode]);
    }

    /**
     * The plan of every field, from what the sync itself did on each answer set the plan ran (surveyPlan()): $traces is
     * a list of transformResponse()'s $trace, one per run (D503-934). A mapping (a row: "question id:its place in the
     * question's list") is judged on the runs in which its question was answered. It arrives in a run when its answer
     * is in the field's value; it fails when the sync's steps left nothing of it (fieldOutcome()'s 'type', 'rule' or
     * 'value'); a run in which an earlier question's answer took a field that takes one answer doesn't count for it.
     * An auto rule's row is judged on every run, by whether its value fits. Returns, by module and field:
     *   'type'      the field's SuiteCRM type, as the sync read it;
     *   'mode', 'join' as fieldShape() gives them for the field's rows;
     *   'auto'      the row whose auto rule takes the field, or null;
     *   'rows'      every row, in the sync's order: [question id, place, rule];
     *   'never'     the rows that never arrive; 'can_empty' those that arrive in some runs and not in others;
     *   'why'       for each of those, what kept it out, sorted: 'auto' (the field's auto row takes it), 'none' (no
     *               run answered its question), or the sync's steps 'rule', 'type', 'value';
     *   'fills'     'always', 'never' or 'some': whether the field got a value in each run that answered one of its
     *               questions (an auto row's field: in every run).
     */
    public function planOfRuns(array $traces): array
    {
        $plan = [];
        $seen = [];
        foreach ($traces as $trace) {
            foreach ($trace as $module => $fields) {
                foreach ($fields as $field => $one) {
                    $entries = $one['entries'];
                    $outcome = $one['outcome'];
                    if (!isset($plan[$module][$field])) {
                        $shape = $this->fieldShape(array_map(static function ($entry) {
                            return [$entry[0], $entry[1]];
                        }, $entries), (string) ($one['type'] ?? 'varchar'));
                        $plan[$module][$field] = [
                            'type' => (string) ($one['type'] ?? 'varchar'),
                            'mode' => $shape['mode'],
                            'join' => $shape['join'],
                            'auto' => $shape['autoAt'] === null ? null
                                : $entries[$shape['autoAt']][0] . ':' . $entries[$shape['autoAt']][2],
                            'rows' => array_map(static function ($entry) {
                                return [(int) $entry[0], (int) $entry[2], (string) $entry[1]];
                            }, $entries),
                        ];
                        $seen[$module][$field] = ['ok' => [], 'out' => [], 'filled' => 0, 'runs' => 0];
                    }
                    $tally = &$seen[$module][$field];
                    $auto = $plan[$module][$field]['auto'];
                    if ($auto !== null || $outcome['answered'] !== []) {
                        $tally['runs']++;
                        if ($outcome['has']) {
                            $tally['filled']++;
                        }
                    }
                    $used = array_flip($outcome['used'] ?? []);
                    $failed = [];
                    foreach ($outcome['emptied'] as $emptied) {
                        $failed[$emptied[4] ?? -1] = (string) $emptied[1];
                    }
                    foreach ($entries as $at => $entry) {
                        $key = $entry[0] . ':' . $entry[2];
                        if ($auto !== null) {
                            if ($key !== $auto) {
                                $tally['out'][$key]['auto'] = true;
                            } elseif (isset($used[$at])) {
                                $tally['ok'][$key] = true;
                            } else {
                                $tally['out'][$key][$failed[$at] ?? 'value'] = true;
                            }
                            continue;
                        }
                        if (!in_array((int) $entry[0], $outcome['answered'], true)) {
                            continue;
                        }
                        if (isset($used[$at])) {
                            $tally['ok'][$key] = true;
                        } elseif (isset($failed[$at])) {
                            $tally['out'][$key][$failed[$at]] = true;
                        }
                    }
                    unset($tally);
                }
            }
        }
        foreach ($plan as $module => $fields) {
            foreach ($fields as $field => $entry) {
                $tally = $seen[$module][$field];
                $never = [];
                $canEmpty = [];
                $why = [];
                foreach ($entry['rows'] as [$questionId, $place]) {
                    $key = $questionId . ':' . $place;
                    $ok = isset($tally['ok'][$key]);
                    $out = array_keys($tally['out'][$key] ?? []);
                    if ($ok && $out === []) {
                        continue;
                    }
                    if (!$ok && $out === []) {
                        $out = ['none'];
                    }
                    sort($out);
                    $why[$key] = $out;
                    if ($ok) {
                        $canEmpty[] = $key;
                    } else {
                        $never[] = $key;
                    }
                }
                $fills = $tally['runs'] === 0 || $tally['filled'] === 0 ? 'never'
                    : ($tally['filled'] === $tally['runs'] ? 'always' : 'some');
                $plan[$module][$field] += ['never' => $never, 'can_empty' => $canEmpty, 'why' => $why, 'fills' => $fills];
            }
        }
        return $plan;
    }

    /**
     * A response row by question codes, as LimeSurvey's own PluginManager API maps it (LimesurveyApi::getResponse(),
     * LimeSurvey 7): a column of the field map becomes its question's code, with "_" and the subquestion's code when it
     * has one; a code already taken, or an empty one, leaves the column's own name. The sync reads a response through
     * this, and the plan reads the rows it sweeps through it (D503-934); limesurvey-plugin.test.sh checks it against
     * LimeSurvey's getResponse() on real responses.
     *
     * @param array $fieldmap LimeSurvey's createFieldMap(..., 'full', ...) of the survey
     * @param array $values The row's columns => values
     * @return array
     */
    public static function responseByCodes(array $fieldmap, array $values): array
    {
        $output = [];
        foreach ($values as $key => $value) {
            $newKey = $key;
            if (array_key_exists($key, $fieldmap) && array_key_exists('title', $fieldmap[$key])) {
                $code = $fieldmap[$key]['title'];
                if (array_key_exists('aid', $fieldmap[$key]) && isset($fieldmap[$key]['aid']) && $fieldmap[$key]['aid'] != '') {
                    $code .= '_' . $fieldmap[$key]['aid'];
                }
                if (!empty($code) && !array_key_exists($code, $output)) {
                    $newKey = $code;
                }
            }
            $output[$newKey] = $value;
        }
        return $output;
    }

    /** What a respondent can type: words, a number, a date, addresses whole and cut, spaces only, and words with one of those in them. */
    public const TYPED_SAMPLES = ['Ann', 'Ann Lee', 'Ann Lee Smith', '12', '2024-05-01', 'ann@example.com', 'ann@', '@example.com',
        ' ', 'Ann 12 Smith', 'Ann 2024-05-01 Smith', 'Ann ann@example.com Smith', 'ann@12', 'ann@2024-05-01', '12@example.com',
        '2024-05-01@example.com'];

    /**
     * The most rows the plan runs for one question. rawSamples() gives one more when the question has more, so the plan
     * knows it didn't try them all and says so (surveyPlan(): the field's rows get 'capped', never 'always' or 'never').
     */
    public const RAW_SAMPLES_CAP = 256;

    /** The most answer sets the plan runs for one field; past it, it says no row of the field always or never arrives. */
    public const PLAN_RUNS_CAP = 1024;

    /**
     * The stored values one question's columns can hold, as response rows for the plan to run through the sync's own
     * reading of a response (answersOfRow()) and its own transformResponse() (D503-934). Only stored values: what the
     * respondent sees and what reaches SuiteCRM come from LimeSurvey's own code in answersOfRow(), so a date shows in
     * the question's own format (D503-935) and an option as the survey's own text. A list's, an array's, a ranking's
     * and a multiple choice's values are the survey's own codes; what a respondent types is TYPED_SAMPLES.
     *
     * @param string $questionType LimeSurvey's type letter
     * @param array  $columns The question's columns in the response table, as its field map gives them, in order:
     *                        [column name, aid ('' for the question's own column), scale]
     * @param array  $options The question's answer codes by scale (lists, arrays, rankings); a multiple choice's
     *                        options are its columns
     * @return array A list of distinct rows, each [column name => stored value]; a column a row doesn't name is empty.
     *               At most RAW_SAMPLES_CAP + 1: one more than the cap when the question has more
     */
    public static function rawSamples(string $questionType, array $columns, array $options = []): array
    {
        $main = null;
        $other = null;
        $ticked = null;
        $rows = [];
        foreach ($columns as [$name, $aid, $scale]) {
            $aid = (string) $aid;
            if ($aid === '') {
                $main = $name;
            } elseif ($aid === 'other') {
                $other = $name;
            } elseif ($aid === 'otherchecked') {
                $ticked = $name;
            } elseif (substr($aid, -7) === 'comment') {
                continue;
            } else {
                $rows[] = [$name, $aid, (int) $scale];
            }
        }
        $codes = array_values(array_map('strval', $options[0] ?? []));
        $out = [];
        $add = static function (array $row) use (&$out): void {
            if (count($out) <= self::RAW_SAMPLES_CAP && !in_array($row, $out, true)) {
                $out[] = $row;
            }
        };
        $family = self::ANSWER_FAMILIES[$questionType] ?? 'typed';
        $single = [
            'yesno' => ['Y', 'N'], 'gender' => ['M', 'F'], 'scale' => ['1', '5'],
            'date' => ['2024-05-01 00:00:00', '2024-05-01 09:30:00'],
            'number' => ['12.0000000000', '-3.5000000000'], 'language' => ['en', 'pt-BR'],
            'file' => ['[{"name":"cv.pdf","size":"12.3","title":"","comment":""}]'],
        ];
        switch ($family) {
            case 'none':
                break;
            case 'typed':
            case 'list':
            case 'yesno':
            case 'gender':
            case 'scale':
            case 'date':
            case 'number':
            case 'language':
            case 'file':
                if ($main === null) {
                    break;
                }
                $values = $family === 'typed' ? self::TYPED_SAMPLES : ($family === 'list' ? $codes : $single[$family]);
                foreach ($values as $value) {
                    $add([$main => $value]);
                }
                if ($family === 'list' && $other !== null) {
                    foreach (array_merge(self::TYPED_SAMPLES, ['']) as $text) {
                        $add([$main => '-oth-', $other => $text]);
                    }
                }
                break;
            case 'choices':
                // Each option alone, the first two, all of them; Other typed, or ticked alone (LimeSurvey 7).
                $names = array_column($rows, 0);
                foreach ($names as $name) {
                    $add([$name => 'Y']);
                }
                if (count($names) > 1) {
                    $add(array_fill_keys(array_slice($names, 0, 2), 'Y'));
                    $add(array_fill_keys($names, 'Y'));
                }
                if ($other !== null) {
                    foreach (self::TYPED_SAMPLES as $text) {
                        $add([$other => $text] + ($ticked !== null ? [$ticked => 'Y'] : []));
                    }
                }
                if ($ticked !== null) {
                    $add([$ticked => 'Y']);
                }
                break;
            case 'rows':
                // Each row alone with each value its scale takes, then every row at once.
                $fixed = ['A' => ['1', '5'], 'B' => ['1', '10'], 'C' => ['Y', 'N', 'U'], 'E' => ['I', 'S', 'D'],
                    'K' => ['12', '-3.5'], ':' => ['12', '-3.5']];
                $per = static function (int $scale) use ($questionType, $fixed, $options): array {
                    if (isset($fixed[$questionType])) {
                        return $fixed[$questionType];
                    }
                    if ($questionType === 'Q' || $questionType === ';') {
                        return self::TYPED_SAMPLES;
                    }
                    return array_values(array_map('strval', $options[$scale] ?? []));
                };
                foreach ($rows as [$name, , $scale]) {
                    foreach ($per($scale) as $value) {
                        $add([$name => $value]);
                    }
                }
                $all = [];
                foreach ($rows as [$name, , $scale]) {
                    $first = $per($scale)[0] ?? null;
                    if ($first !== null) {
                        $all[$name] = $first;
                    }
                }
                if (count($all) > 1) {
                    $add($all);
                }
                break;
            case 'ranking':
                // LimeSurvey 7: one column, a JSON list of the items' codes; LimeSurvey 6: a column per place.
                if ($main !== null && $codes !== []) {
                    $add([$main => json_encode([$codes[0]])]);
                    $add([$main => json_encode($codes)]);
                } elseif ($rows !== [] && $codes !== []) {
                    $add([$rows[0][0] => $codes[0]]);
                    $place = [];
                    foreach ($rows as $at => [$name]) {
                        if (isset($codes[$at])) {
                            $place[$name] = $codes[$at];
                        }
                    }
                    $add($place);
                }
                break;
        }
        return $out;
    }

    /**
     * One question's answer for one field: readable text for a text field, the stored code for any other. Null when
     * the question was not answered, or when its code can't go to this field: a multiple choice's ticked codes suit a
     * multienum field only, and a question that keeps its answers per row has no one code. An answered question never
     * gives nothing to a text field (D503-600): when its readable answer came out empty it gets the stored answer when
     * that is one value, as 5.0.2 sent it.
     *
     * @return mixed
     */
    private function answerFor(int $questionId, array $response, array $questions, array $answers, string $crmType)
    {
        $isLong = in_array($crmType, self::LONG_TEXT_FIELD_TYPES, true);
        if (isset($answers[$questionId])) {
            $answer = $answers[$questionId];
            if (!in_array($crmType, self::TEXT_FIELD_TYPES, true)) {
                $raw = $answer['raw'] ?? null;
                // A multiple choice's ticked codes suit a multienum field only.
                if (is_array($raw) && $crmType !== 'multienum') {
                    return null;
                }
                return $raw;
            }
            $lines = array_values(array_filter(array_map('strval', $answer['lines'] ?? []), 'strlen'));
            if (empty($lines)) {
                $raw = $answer['raw'] ?? null;
                return (is_scalar($raw) && (string) $raw !== '') ? (string) $raw : null;
            }
            if (!empty($answer['inline'])) {
                return implode(', ', $lines);
            }
            return implode($isLong ? "\n" : '; ', $lines);
        }
        // Without a readable answer: the stored code, keyed by the question's code, as before.
        $questionCode = $this->findQuestionCode($questionId, $questions);
        if ($questionCode && isset($response[$questionCode])) {
            return $response[$questionCode];
        }
        return null;
    }

    /**
     * The sync log's words for an answered module that gets no record (a 'partial' row): each answer that didn't
     * arrive, by its question's text (questionLabel()), with the field and what kept it out. No answer is in them.
     * $emptied: transformResponse()'s 'empty' entries for the module, [question id, field, step, rule, field type].
     */
    public function emptiedMessage(string $module, array $emptied, array $questions, array $answers): string
    {
        $parts = [];
        foreach ($emptied as [$questionId, $field, $step, $rule, $type]) {
            $question = $this->questionLabel((int) $questionId, $answers, $questions);
            if ($step === 'value') {
                $parts[] = sprintf('the rule %s of "%s" made a value that doesn\'t fit %s: %s (SuiteCRM type %s)',
                    $rule, $question, $module, $field, $type);
            } elseif ($step === 'type' && $rule === '') {
                $parts[] = sprintf('"%s" was answered, but its answer doesn\'t fit %s: %s (SuiteCRM type %s)',
                    $question, $module, $field, $type);
            } elseif ($step === 'type') {
                $parts[] = sprintf('"%s" was answered, but after its rule %s its answer doesn\'t fit %s: %s (SuiteCRM type %s)',
                    $question, $rule, $module, $field, $type);
            } else {
                $parts[] = sprintf('"%s" was answered, but its rule %s left %s: %s empty', $question, $rule, $module, $field);
            }
        }
        return sprintf('No %s record: %s. No other field of %s had a value.', $module, implode('; ', $parts), $module);
    }

    /** A question's place in the survey, for ordering the questions mapped to one field. */
    private function surveyOrder(int $questionId, array $answers, array $questions): int
    {
        if (isset($answers[$questionId]['order'])) {
            return (int) $answers[$questionId]['order'];
        }
        return (int) ($questions[$questionId]['order'] ?? PHP_INT_MAX);
    }

    /**
     * $entries ([question id, ...]) in the order the sync takes them: by surveyOrder(), then by question id, on places
     * that answersOfRow() takes from the survey's own tables (questionPlaces(), D503-912, D503-987). The plan runs transformResponse() itself, so it takes the same order.
     */
    private function surveyOrdered(array $entries, array $answers, array $questions): array
    {
        usort($entries, function ($a, $b) use ($answers, $questions) {
            return [$this->surveyOrder((int) $a[0], $answers, $questions), (int) $a[0]]
                <=> [$this->surveyOrder((int) $b[0], $answers, $questions), (int) $b[0]];
        });
        return $entries;
    }

    /**
     * One question's answer as readableAnswers() gives it, from the question's fields in a response: 'raw', 'lines' and
     * 'inline' (transformResponse()'s $answers). $part: 'main' ([field name, value] of its one field, or null), 'other'
     * (what was typed for Other, or null), 'otherTicked' (LimeSurvey 7's "Other (selected)" ticked) and 'rows' ([field
     * name, value, answer code, the row's or option's text, scale] of each other field that has a value). $coded(type,
     * question id, code, scale) gives a code's text or null, $extended(field name, value) a value as LimeSurvey shows it,
     * $ranking(question id, value) a ranking's lines or null, and $word(text) LimeSurvey's word. readableAnswers() and
     * answersOfRow() give them from LimeSurvey's database, for the sync and for the plan's dry runs alike.
     */
    public static function answerShape(string $type, int $qid, array $part, callable $coded, callable $extended, callable $ranking, callable $word): array
    {
        $raw = null;
        $lines = [];
        $inline = false;
        if ($type === 'M' || $type === 'P') {
            // The ticked options' texts, and what was typed for Other.
            $raw = [];
            $inline = true;
            foreach ($part['rows'] as [$fieldName, $value, $aid, $row]) {
                if ($value === 'Y') {
                    $raw[] = $aid;
                    $lines[] = $row;
                }
            }
            if ($part['other'] !== null) {
                $lines[] = $word('Other') . ': ' . $part['other'];
            } elseif ($part['otherTicked']) {
                $lines[] = $word('Other');
            }
        } elseif ($part['main'] !== null) {
            [$fieldName, $value] = $part['main'];
            $raw = $value;
            if ($value === '-oth-' && in_array($type, ['L', '!'], true)) {
                $lines[] = $part['other'] ?? $word('Other');
            } elseif ($type === 'R' && ($ranked = $ranking($qid, $value)) !== null) {
                $lines = $ranked;
            } else {
                $text = $coded($type, $qid, $value, 0);
                $lines[] = $text ?? $extended($fieldName, $value);
            }
        } else {
            // An array or a ranking: "row: answer" for each answered row.
            foreach ($part['rows'] as [$fieldName, $value, $aid, $row, $scale]) {
                $text = $coded($type, $qid, $value, $scale);
                $text = $text ?? $extended($fieldName, $value);
                $lines[] = $row === '' ? $text : $row . ': ' . $text;
            }
        }
        return ['raw' => $raw, 'lines' => $lines, 'inline' => $inline];
    }

    /**
     * A question's text as the label of its answer, and as the sync log names it: no markup, and no trailing colon or
     * required-field star; the question's code when nothing is left.
     */
    public function questionLabel(int $questionId, array $answers, array $questions): string
    {
        $text = (string) ($answers[$questionId]['question'] ?? $questions[$questionId]['question'] ?? '');
        $text = html_entity_decode(strip_tags($text), ENT_QUOTES | ENT_HTML5, 'UTF-8');
        $text = trim((string) preg_replace('/\s+/u', ' ', $text));
        $text = rtrim($text, " \t:*");
        if ($text === '') {
            $text = (string) ($questions[$questionId]['title'] ?? '');
        }
        return $text;
    }

    /**
     * Find question code by question ID
     */
    private function findQuestionCode(int $questionId, array $questions): ?string
    {
        foreach ($questions as $qid => $question) {
            if ((int)$qid === $questionId || (int)($question['qid'] ?? 0) === $questionId) {
                return $question['title'] ?? $question['code'] ?? null;
            }
        }
        return null;
    }
}

