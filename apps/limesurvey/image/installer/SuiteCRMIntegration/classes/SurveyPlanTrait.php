<?php
/**
 * The sync's loaders and its reading of a response, and the plan made from them (D503-934): syncConfig() (the
 * mappings and SuiteCRM's fields), getQuestionInfo(), answersOfRow() and surveyPlan(), the sync's own dry run. The
 * plugin uses this trait, so the sync and the plan run the same code. The LimeSurvey skill's tests run the same file
 * in their stand-in for the plugin, which gives it the methods it needs of the class: getCacheManager(), getDbSchema(),
 * getDataTransformer() and debugLog().
 */
trait SuiteCRMSurveyPlan
{
    /**
     * The sync's config for a survey, from its own loaders: each module's mappings by question (every row the question
     * stores, in its order; a mapping to a module the plugin doesn't write to, or to a field SuiteCRM doesn't list, is
     * left out and its question noted in $refused; an encrypted question's mappings are left out too, before any field
     * list is read, and it is noted in $encrypted, D503-151) and each module's SuiteCRM fields. processWithDynamicMapping() and
     * surveyPlan() both read it here, and nowhere else (D503-934).
     *
     * @param int $surveyId
     * @param array $refused Filled with the questions whose mapping was left out
     * @param array $proposed The plan's only input from outside the loaders: question id => the rows (as JSON) that
     *                        crm-link.sh map would store, in place of that question's stored ones. The sync passes none.
     * @param array $encrypted Filled with the ids of the encrypted questions whose mappings were left out
     * @return array [module => [question id => [mapping, ...]], module => fields]
     */
    protected function syncConfig($surveyId, array &$refused, array $proposed = [], array &$encrypted = []): array
    {
        $schema = $this->getDbSchema();
        $cacheManager = $this->getCacheManager();
        // Get mappings directly from question attributes (source of truth). The plugin's table of mappings is a copy
        // that follows them at a request's end, so a sync never reads it.
        // A mapping to a module the plugin does not write to is left out there, and noted in $refused.
        $mappingsByModule = $schema->getMappingsFromQuestionAttributes($surveyId, $refused, $proposed);

        // An encrypted question's answer stays in LimeSurvey (D503-151). This is a mapping that the question editor's
        // own save kept, or one made before the question was encrypted.
        $encrypted = $this->encryptedQuestionIds(array_merge([], ...array_map('array_keys', array_values($mappingsByModule))));
        foreach ($mappingsByModule as $module => $questionMappings) {
            $mappingsByModule[$module] = array_diff_key($questionMappings, array_flip($encrypted));
        }
        $mappingsByModule = array_filter($mappingsByModule);

        // Get CRM field definitions
        $crmFields = [];
        foreach (array_keys($mappingsByModule) as $module) {
            $crmFields[$module] = $cacheManager->getFields($module);

            // A mapping may only name a field that SuiteCRM lists for the module. A field that is missing from the
            // cached list may be new in SuiteCRM, so the list is read again before the mapping is refused.
            if ($this->unlistedFields($mappingsByModule[$module], $crmFields[$module])) {
                $crmFields[$module] = $cacheManager->getFields($module, true);
                foreach ($this->unlistedFields($mappingsByModule[$module], $crmFields[$module]) as [$questionId, $index]) {
                    $refused[] = $questionId;
                    unset($mappingsByModule[$module][$questionId][$index]);
                }
                $mappingsByModule[$module] = array_filter($mappingsByModule[$module]);
            }
        }
        $mappingsByModule = array_filter($mappingsByModule);
        return [$mappingsByModule, $crmFields];
    }

    /**
     * The encrypted questions among some, by id.
     *
     * @param int[] $questionIds
     * @return int[]
     */
    protected function encryptedQuestionIds(array $questionIds): array
    {
        $questionIds = array_values(array_unique(array_filter(array_map('intval', $questionIds), static function (int $id): bool {
            return $id > 0;
        })));
        if ($questionIds === []) {
            return [];
        }
        $ids = Yii::app()->db->createCommand()
            ->select('qid')
            ->from('{{questions}}')
            ->where(['and', ['in', 'qid', $questionIds], "encrypted = 'Y'"])
            ->queryColumn();
        return array_map('intval', $ids);
    }

    /**
     * The mappings of one module whose field is not on the module's field list.
     *
     * @param array $questionMappings question id => list of mappings
     * @param array $fields The module's field list, by field name
     * @return array A list of [question id, index in that question's list]
     */
    protected function unlistedFields(array $questionMappings, array $fields): array
    {
        $unlisted = [];
        foreach ($questionMappings as $questionId => $mappingsList) {
            foreach ($mappingsList as $index => $mapping) {
                if (!isset($fields[$mapping['crm_field_name']])) {
                    $unlisted[] = [$questionId, $index];
                }
            }
        }
        return $unlisted;
    }

    /**
     * Get question information for a survey
     *
     * @param int $surveyId Survey ID
     * @return array Question info indexed by question ID
     */
    protected function getQuestionInfo($surveyId)
    {
        $questions = [];

        try {
            // Use LimeSurvey's Question model
            $questionModels = Question::model()->findAllByAttributes(['sid' => $surveyId]);

            foreach ($questionModels as $question) {
                // In LimeSurvey 6.x, question text is in a separate l10n table
                // We only need title (code) and type for the transformation
                $questionText = '';
                try {
                    // Try to get localized question text if available
                    if (method_exists($question, 'questionl10ns') && $question->questionl10ns) {
                        $l10n = $question->questionl10ns;
                        if (is_array($l10n) && !empty($l10n)) {
                            $firstL10n = reset($l10n);
                            $questionText = $firstL10n->question ?? '';
                        } elseif (is_object($l10n)) {
                            $questionText = $l10n->question ?? '';
                        }
                    }
                } catch (\Exception $e) {
                    // Ignore l10n errors - question text is optional for transformation
                }

                $questions[$question->qid] = [
                    'qid' => $question->qid,
                    'title' => $question->title,
                    'code' => $question->title,
                    'type' => $question->type,
                    'question' => $questionText
                ];
            }

            $this->debugLog("Retrieved " . count($questions) . " questions for survey {$surveyId}");
        } catch (\Exception $e) {
            $this->debugLog("Error getting question info: " . $e->getMessage());
        }

        return $questions;
    }

    /**
     * Each question's place in the survey, from 0: by its group's place, then its own, as the survey's editor has them.
     * The same for every respondent, and for the sync and the plan (D503-987). Two of the same place go by their ids.
     *
     * @return array question id => place
     */
    protected function questionPlaces(int $surveyId): array
    {
        return array_flip(array_map('intval', Yii::app()->db->createCommand()
            ->select('q.qid')
            ->from('{{questions}} q')
            ->join('{{groups}} g', 'g.gid = q.gid')
            ->where('q.sid = :sid AND q.parent_qid = 0', [':sid' => $surveyId])
            ->order('g.group_order, g.gid, q.question_order, q.qid')
            ->queryColumn()));
    }

    /**
     * readableAnswers() of a response row given as its columns' values: the sync's own reading of a response, which the
     * plan runs on the rows it sweeps (D503-934). Nothing here reads the response table.
     *
     * @param int $surveyId
     * @param Survey $survey
     * @param array $values The row's columns (startlanguage among them) => their stored values
     * @return array
     */
    public function answersOfRow(int $surveyId, $survey, array $values): array
    {
        // The language the response was started in, when it is still one of the survey's: a language taken off the survey
        // takes its options' texts with it, so such a response is read in the survey's own language (D503-945).
        $language = (string) ($values['startlanguage'] ?? '');
        if (!in_array($language, $survey->getAllLanguages(), true)) {
            $language = (string) $survey->language;
        }
        Yii::app()->loadHelper('common');
        // getExtendedAnswer() reads a date question's format with getDateFormatDataForQID(), which a web request has
        // loaded and a console run (crm-link.sh's, the plan's) has not.
        Yii::app()->loadHelper('surveytranslator');
        $fieldmap = createFieldMap($survey, 'full', false, false, $language);

        $clean = static function ($text): string {
            $text = html_entity_decode(strip_tags((string) $text), ENT_QUOTES | ENT_HTML5, 'UTF-8');
            return trim((string) preg_replace('/\s+/u', ' ', $text));
        };
        // LimeSurvey's own text for one coded thing (a list's option, an array's row or scale, a ranking's item, a
        // multiple choice's option): no markup. Its editor lets that text be only a picture; then the pictures' alt
        // texts, read as a browser reads the attribute and cleaned the same way, else the code, as 5.0.2 sent it. So an
        // answered question never comes out as nothing, and never as markup (D503-600).
        $readable = static function ($html, string $code) use ($clean): string {
            $text = $clean($html);
            if ($text !== '') {
                return $text;
            }
            $alts = [];
            if (preg_match_all('/<img\b[^>]*?\salt\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s"\'>]+))/i', (string) $html, $hits, PREG_SET_ORDER)) {
                foreach ($hits as $hit) {
                    $raw = ($hit[1] ?? '') . ($hit[2] ?? '') . ($hit[3] ?? '');
                    $alt = $clean(html_entity_decode($raw, ENT_QUOTES | ENT_HTML5, 'UTF-8'));
                    if ($alt !== '') {
                        $alts[] = $alt;
                    }
                }
            }
            return $alts !== [] ? implode(', ', $alts) : $code;
        };
        $word = static function (string $text) use ($language): string {
            return (string) gT($text, 'unescaped', $language);
        };
        // A ranking's label for a place: LimeSurvey's "Rank %s" where the language translates it, else its word for
        // Rank and the place (German has "Rang" and no "Rank %s"). LimeSurvey's own label takes the language of the
        // request that builds the field map, which for a sync from the admin pages is the admin's.
        $rankLabel = static function (int $place) use ($word): string {
            $format = $word('Rank %s');
            if ($format !== 'Rank %s' && preg_match('/^[^%]*%s[^%]*$/u', $format) === 1) {
                return str_replace('%s', (string) $place, $format);
            }
            return $word('Rank') . ' ' . $place;
        };
        // A ranking, which LimeSurvey 7 stores as a JSON list of its items' codes in order: "Rank n: item" per place,
        // the items' texts in the response's language (else the survey's). Null when the value isn't such a list.
        $ranking = static function (int $qid, string $value) use ($language, $survey, $readable, $rankLabel): ?array {
            $codes = json_decode($value, true);
            if (!is_array($codes)) {
                return null;
            }
            $texts = [];
            foreach (Question::model()->findAll('parent_qid = :qid', [':qid' => $qid]) as $item) {
                $l10n = $item->questionl10ns[$language] ?? ($item->questionl10ns[$survey->language] ?? null);
                if ($l10n !== null) {
                    $texts[(string) $item->title] = $readable($l10n->question, (string) $item->title);
                }
            }
            $lines = [];
            foreach ($codes as $index => $code) {
                if (!is_int($index)) {
                    return null;
                }
                if (is_string($code) && isset($texts[$code])) {
                    $lines[] = $rankLabel($index + 1) . ': ' . $texts[$code];
                }
            }
            return $lines === [] ? null : $lines;
        };
        // A coded answer's text: the option for a list, an array's scale or a ranking, else the fixed word.
        $coded = function (string $type, int $qid, string $code, int $scale) use ($language, $readable, $word): ?string {
            switch ($type) {
                case 'L':
                case '!':
                case 'O':
                case 'F':
                case 'H':
                case '1':
                case 'R':
                    $text = Answer::model()->getAnswerFromCode($qid, $code, $language, $scale);
                    return ($text === null || $text === '') ? null : $readable($text, $code);
                case 'Y':
                case 'C':
                    $words = ['Y' => 'Yes', 'N' => 'No', 'U' => 'Uncertain'];
                    return isset($words[$code]) ? $word($words[$code]) : null;
                case 'G':
                    $words = ['M' => 'Male', 'F' => 'Female'];
                    return isset($words[$code]) ? $word($words[$code]) : null;
                case 'E':
                    $words = ['I' => 'Increase', 'S' => 'Same', 'D' => 'Decrease'];
                    return isset($words[$code]) ? $word($words[$code]) : null;
            }
            return null;
        };

        // Any other value as LimeSurvey shows it (a date formatted, a number's zeros trimmed). Where it would add an
        // option's text, it gives "text [code]"; only the text is kept.
        $extended = static function (string $fieldName, string $value) use ($surveyId, $language): string {
            $text = (string) getExtendedAnswer($surveyId, $fieldName, $value, $language);
            $suffix = ' [' . $value . ']';
            if ($text !== $value && strlen($text) > strlen($suffix) && substr($text, -strlen($suffix)) === $suffix) {
                $text = substr($text, 0, -strlen($suffix));
            }
            return $text;
        };

        // Each question's place in the survey: the order the sync takes a field's questions in. Never the field map's:
        // createFieldMap() gives a respondent's request the session's copy, in the order a randomization group showed
        // them the questions (its groupSeq and questionSeq), which the plan can't know (D503-987).
        $places = $this->questionPlaces($surveyId);
        // Each question's fields first, then its answer, so the order of the field map's entries doesn't matter.
        $parts = [];
        foreach ($fieldmap as $fieldName => $field) {
            $qid = (int) ($field['qid'] ?? 0);
            if ($qid <= 0 || !array_key_exists($fieldName, $values)) {
                continue;
            }
            if (!isset($parts[$qid])) {
                $parts[$qid] = [
                    'type' => (string) ($field['type'] ?? ''),
                    'question' => (string) ($field['question'] ?? ''),
                    'order' => $places[$qid] ?? PHP_INT_MAX,
                    'main' => null,
                    'other' => null,
                    'otherTicked' => false,
                    'rows' => [],
                ];
            }
            $value = $values[$fieldName];
            if ($value === null || $value === '') {
                continue;
            }
            $aid = (string) ($field['aid'] ?? '');
            if ($aid === '') {
                $parts[$qid]['main'] = [$fieldName, (string) $value];
            } elseif ($aid === 'other') {
                $parts[$qid]['other'] = (string) $value;
            } elseif ($aid === 'otherchecked') {
                // LimeSurvey 7's "Other (selected)" column of a multiple choice: Y when Other is ticked.
                $parts[$qid]['otherTicked'] = ($value === 'Y');
            } elseif (substr($aid, -7) === 'comment') {
                continue;
            } else {
                $row = $field['subquestion'] ?? ($field['subquestion1'] ?? '');
                $parts[$qid]['rows'][] = [$fieldName, (string) $value, $aid, $readable($row, $aid), (int) ($field['scale_id'] ?? 0)];
            }
        }

        // Each answer by the transformer's steps (answerShape()), which its plan runs on sample texts too (D503-912).
        $answers = [];
        foreach ($parts as $qid => $part) {
            $answers[$qid] = SuiteCRMDataTransformer::answerShape($part['type'], (int) $qid, $part, $coded, $extended, $ranking, $word) + [
                'question' => $part['question'],
                'order' => $part['order'],
            ];
        }
        return $answers;
    }

    /**
     * The plan of a survey's mappings, as crm-link.sh's mappings and map ask before they promise anything: what the
     * sync would send to each field, found by running the sync itself on answer sets made from the survey's own
     * questions (D503-934, D503-935). The config comes only through the sync's own loaders: syncConfig() (with
     * $proposed, crm-link.sh map's rows for a question as JSON, in place of that question's stored ones),
     * getQuestionInfo() and LimeSurvey's field map. Each answer set is a response row (rawSamples(), from the
     * question's own columns and codes) that runs through the sync's own steps: responseByCodes(), answersOfRow() and
     * transformResponse(), in each of planContexts()'s contexts (the clock at two instants, and the other inputs of
     * the auto rules); planOfRuns() then reads what came of each mapping.
     * The sync reads a response's options, rows and words in the language it was started in (its startlanguage column),
     * and a rule can leave something of a text in one language and nothing in another. So every answer set runs in each
     * language of the survey, one language for the whole set, as a response has (D503-945); a set that reads the same
     * as one that ran already doesn't run again, and doesn't count against the cap.
     * For each field the plan varies only the questions mapped to it: each one's every sample with the others empty,
     * then with each of the others at its first sample; and every context with no answer and with each question at its
     * first sample. answersOfRow() reads each question from its own columns only, so a question's answers are made
     * once per sample and an answer set's are theirs together (limesurvey-plugin.test.sh checks that on a whole row).
     *
     * @return array ['plan' => module => field => planOfRuns()'s entry, 'refused' => question ids whose mapping the
     *               sync leaves out, 'encrypted' => ids of the encrypted questions with a mapping, whose answers a
     *               sync never sends, 'capped' => module => [field, ...] where a cap cut the runs short (PLAN_RUNS_CAP
     *               answer sets, or RAW_SAMPLES_CAP rows of one question): every row of such a field 'can_empty', with
     *               'capped' in its 'why']
     */
    public function surveyPlan(int $surveyId, array $proposed = []): array
    {
        $refused = [];
        $encrypted = [];
        [$mappingsByModule, $crmFields] = $this->syncConfig($surveyId, $refused, $proposed, $encrypted);
        $out = ['plan' => [], 'refused' => array_values(array_unique($refused)), 'encrypted' => $encrypted, 'capped' => []];
        $survey = Survey::model()->findByPk($surveyId);
        if ($survey === null || $mappingsByModule === []) {
            return $out;
        }
        $questions = $this->getQuestionInfo($surveyId);
        $transformer = $this->getDataTransformer();
        Yii::app()->loadHelper('common');
        $languages = array_map('strval', array_values(array_unique($survey->getAllLanguages())));
        $fieldmap = createFieldMap($survey, 'full', null, false, $languages[0]);
        // The sync's reading of a response gives every question with a column its entry and its place, answered or not,
        // and the order of a field's questions reads those places. Each run's answers start from it (an empty row).
        $empty = [];
        $base = [];
        foreach ($languages as $language) {
            $empty[$language] = array_fill_keys(array_keys($fieldmap), null);
            $empty[$language]['startlanguage'] = $language;
            $base[$language] = $this->answersOfRow((int) $surveyId, $survey, $empty[$language]);
        }
        $contexts = SuiteCRMDataTransformer::planContexts((int) $surveyId);

        // Each question's samples in each language, and the sync's answers for each, made once: [row, answers, what the
        // sync's steps take of them (the row and each answer's code and texts, not the question's own text)].
        $samples = [];
        $tooMany = [];
        $answersOf = function (int $qid, string $language) use (&$samples, &$tooMany, $surveyId, $survey, $fieldmap): array {
            if (!isset($samples[$qid][$language])) {
                $capped = false;
                $samples[$qid][$language] = array_map(static function (array $sample): array {
                    return [$sample[0], $sample[1], md5(serialize([$sample[0], array_map(static function (array $answer): array {
                        return [$answer['raw'], $answer['lines'], $answer['inline']];
                    }, $sample[1])]))];
                }, $this->sweptAnswers((int) $surveyId, $survey, $fieldmap, $qid, $language, $capped));
                if ($capped) {
                    $tooMany[$qid] = true;
                }
            }
            return $samples[$qid][$language];
        };

        foreach ($mappingsByModule as $module => $questionMappings) {
            $byField = [];
            foreach ($questionMappings as $qid => $list) {
                foreach ($list as $mapping) {
                    $byField[(string) $mapping['crm_field_name']][(int) $qid] = true;
                }
            }
            foreach ($byField as $field => $qids) {
                $qids = array_keys($qids);
                // Answer sets, by what they read as: [language, [the samples of one question, or of two]].
                $sets = [];
                foreach ($languages as $language) {
                    foreach ($qids as $qid) {
                        foreach ($answersOf($qid, $language) as $sample) {
                            $sets[$sample[2]] = $sets[$sample[2]] ?? [$language, [$sample]];
                            foreach ($qids as $other) {
                                if ($other !== $qid && ($first = $answersOf($other, $language)[0] ?? null) !== null) {
                                    $key = $sample[2] . $first[2];
                                    $sets[$key] = $sets[$key] ?? [$language, [$sample, $first]];
                                }
                            }
                        }
                    }
                }
                $capped = count($sets) > SuiteCRMDataTransformer::PLAN_RUNS_CAP || array_intersect_key($tooMany, array_flip($qids)) !== [];
                $runs = [];
                foreach (array_slice($sets, 0, SuiteCRMDataTransformer::PLAN_RUNS_CAP) as [$language, $set]) {
                    $runs[] = [$language, $set, $contexts[0]];
                }
                $firsts = [];
                foreach ($languages as $language) {
                    foreach ($qids as $qid) {
                        if (($first = $answersOf($qid, $language)[0] ?? null) !== null) {
                            $firsts[$first[2]] = $firsts[$first[2]] ?? [$language, [$first]];
                        }
                    }
                }
                foreach ($contexts as $context) {
                    $runs[] = [$languages[0], [], $context];
                    foreach ($firsts as [$language, $set]) {
                        $runs[] = [$language, $set, $context];
                    }
                }
                $traces = [];
                foreach ($runs as [$language, $set, $context]) {
                    $values = $empty[$language];
                    $answers = $base[$language];
                    foreach ($set as [$row, $answer]) {
                        $values = $row + $values;
                        $answers = $answer + $answers;
                    }
                    $trace = [];
                    $transformer->transformResponse(SuiteCRMDataTransformer::responseByCodes($fieldmap, $values),
                        $questionMappings, $questions, $crmFields, $context, $answers, $trace);
                    if (isset($trace[$module][$field])) {
                        $traces[] = [$module => [$field => $trace[$module][$field]]];
                    }
                }
                $plan = $transformer->planOfRuns($traces)[$module][$field] ?? null;
                if ($plan === null) {
                    continue;
                }
                if ($capped) {
                    // Not every answer set ran: no row of this field is said to always or never arrive.
                    foreach ($plan['rows'] as [$qid, $place]) {
                        $key = $qid . ':' . $place;
                        $plan['why'][$key] = array_values(array_unique(array_merge($plan['why'][$key] ?? [], ['capped'])));
                        sort($plan['why'][$key]);
                    }
                    $plan['can_empty'] = array_map(static function ($row) {
                        return $row[0] . ':' . $row[1];
                    }, $plan['rows']);
                    $plan['never'] = [];
                    $plan['fills'] = 'some';
                    $out['capped'][$module][] = $field;
                }
                $out['plan'][$module][$field] = $plan;
            }
        }
        return $out;
    }

    /**
     * One question's swept rows and what the sync reads of each (D503-934): rawSamples() from the question's own
     * columns in $fieldmap and its codes (a list's or an array's answers; a ranking's items, which LimeSurvey 7 keeps
     * as subquestions), each read by answersOfRow() with every other column empty, as in a response started in
     * $language. A list of [row, [question id =>
     * answer]] (no answer when the sync reads none); $capped is set when the question has more rows than
     * RAW_SAMPLES_CAP, of which this gives the first.
     */
    public function sweptAnswers(int $surveyId, $survey, array $fieldmap, int $qid, string $language, bool &$capped = false): array
    {
        $columns = [];
        $type = '';
        foreach ($fieldmap as $name => $field) {
            if ((int) ($field['qid'] ?? 0) === $qid) {
                $columns[] = [$name, (string) ($field['aid'] ?? ''), (int) ($field['scale_id'] ?? 0)];
                $type = (string) ($field['type'] ?? '');
            }
        }
        $options = [];
        foreach (Answer::model()->findAllByAttributes(['qid' => $qid]) as $answer) {
            $options[(int) $answer->scale_id][] = (string) $answer->code;
        }
        // A ranking's items: LimeSurvey 7 keeps them as subquestions, which answersOfRow() reads them from.
        if ($options === [] && $type === 'R') {
            foreach (Question::model()->findAllByAttributes(['parent_qid' => $qid], ['order' => 'question_order']) as $item) {
                $options[0][] = (string) $item->title;
            }
        }
        $empty = array_fill_keys(array_keys($fieldmap), null);
        $empty['startlanguage'] = $language;
        $rows = SuiteCRMDataTransformer::rawSamples($type, $columns, $options);
        $capped = count($rows) > SuiteCRMDataTransformer::RAW_SAMPLES_CAP;
        $out = [];
        foreach (array_slice($rows, 0, SuiteCRMDataTransformer::RAW_SAMPLES_CAP) as $row) {
            $answers = $this->answersOfRow($surveyId, $survey, $row + $empty);
            $out[] = [$row, isset($answers[$qid]) ? [$qid => $answers[$qid]] : []];
        }
        return $out;
    }
}
