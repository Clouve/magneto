<?php
/**
 * Console commands of the Clouve LimeSurvey image.
 *
 * configure-suitecrm-plugin.sh runs them as www-data through LimeSurvey's own console.php, which loads every command
 * class in the folder that YII_CONSOLE_COMMANDS names:
 *
 *   YII_CONSOLE_COMMANDS=/clouve/limesurvey/installer/commands php application/commands/console.php clouve schema
 *   YII_CONSOLE_COMMANDS=/clouve/limesurvey/installer/commands php application/commands/console.php clouve suitecrm
 *
 * import-demo-data.sh runs a third one, for the demo survey it has just imported:
 *
 *   YII_CONSOLE_COMMANDS=/clouve/limesurvey/installer/commands php application/commands/console.php clouve mappings --sid=<id>
 *
 * The file is in the image, outside the web root, and nothing is added to the volume. Values come from the
 * environment or stdin, never from the command line, and none is printed: the output names settings only.
 */
class ClouveCommand extends CConsoleCommand
{
    /**
     * Settings that an image before 5.0.3 stored and this one removes at every start: SuiteCRM's admin and its
     * password, and the SuiteCRM database's host, port, name, user and password. The plugin no longer reads them. One
     * start of this image (an upgrade) removes an older image's copies, and 5.0.2's image, the way back, writes them
     * again at its own start. The settings of 5.0.2's OAuth2 client (oauth_client_id, oauth_client_secret,
     * oauth_initialized, oauth_init_error) stay as they are, for that way back.
     */
    private const REMOVED_SETTINGS = [
        'suitecrm_admin_user',
        'suitecrm_admin_password',
        'suitecrm_db_host',
        'suitecrm_db_port',
        'suitecrm_db_name',
        'suitecrm_db_user',
        'suitecrm_db_password',
    ];

    /**
     * Writes the SuiteCRM plugin's link settings through the plugin's own storage, so the link's client secret is
     * stored encrypted with the keys in security.php: SuiteCRM's address (SUITECRM_URL), and, when the secret comes,
     * the link's client ID (SuiteCRMApiClient::LINK_CLIENT_ID, the client SuiteCRM's start makes) and its secret. It
     * removes REMOVED_SETTINGS. It never changes whether the plugin is switched on, and it leaves the settings an
     * admin chose (the plugin's own "enabled" setting and debug mode) as they are, except once: the settings the
     * earlier image wrote had debug mode on, and that is put right the first time this runs.
     *
     * Status 0 when the settings are in place, 1 when the plugin is not registered or cannot be loaded.
     */
    public function actionSuitecrm()
    {
        $row = Plugin::model()->findByAttributes(['name' => 'SuiteCRMIntegration']);
        if ($row === null) {
            echo "the SuiteCRM plugin is not registered\n";
            return 1;
        }
        // The plugin's own class does the storing, whether or not the plugin is switched on.
        $plugin = App()->getPluginManager()->loadPlugin('SuiteCRMIntegration', $row->id);
        if (!$plugin || !class_exists('SuiteCRMApiClient', false) || !defined('SuiteCRMApiClient::LINK_CLIENT_ID')) {
            echo "the SuiteCRM plugin's code could not be loaded\n";
            return 1;
        }

        // The link's client secret comes on stdin, one line (configure-suitecrm-plugin.sh writes it there; only tini,
        // PID 1, holds SUITECRM_LINK_CLIENT_SECRET in its environment). An empty line keeps what is stored.
        $secret = explode("\n", (string) stream_get_contents(STDIN))[0];
        $values = [];
        $url = getenv('SUITECRM_URL');
        if ($url !== false && $url !== '') {
            $values['suitecrm_url'] = $url;
        }
        if ($secret !== '') {
            $values['oauth_cc_client_id'] = SuiteCRMApiClient::LINK_CLIENT_ID;
            $values['oauth_cc_client_secret'] = $secret;
        }
        unset($secret);

        $changed = [];
        foreach ($values as $key => $value) {
            // getSetting() reads through the plugin, which decrypts. A secret stored in clear text (which the plugin
            // never writes) reads back as itself, so the stored form decides whether it has to be written again.
            if ($plugin->getSetting($key) === $value
                && ($key !== 'oauth_cc_client_secret' || !$this->storedInClear($row->id, $key, $value))) {
                continue;
            }
            $plugin->setSetting($key, $value);
            $changed[] = $key;
        }
        unset($values);

        // An older image's copies of SuiteCRM's admin and database settings, passwords included.
        $removed = [];
        foreach (self::REMOVED_SETTINGS as $key) {
            if (PluginSetting::model()->deleteAllByAttributes(
                ['plugin_id' => $row->id, 'model' => null, 'model_id' => null, 'key' => $key]
            ) > 0) {
                $removed[] = $key;
            }
        }

        // Once: what the earlier image's script wrote.
        if ((int) $plugin->getSetting('clouve_settings_version') < 2) {
            if ($plugin->getSetting('enabled') === null) {
                $plugin->setSetting('enabled', '1');
                $changed[] = 'enabled';
            }
            $plugin->setSetting('debug_mode', '0');
            $plugin->setSetting('clouve_settings_version', 2);
            $changed[] = 'debug_mode';
        }

        $said = [];
        if ($changed) {
            $said[] = 'settings written: ' . implode(' ', $changed);
        }
        if ($removed) {
            $said[] = 'settings removed: ' . implode(' ', $removed);
        }
        echo $said ? implode('; ', $said) . "\n" : "settings already in step\n";
        return 0;
    }

    /**
     * Makes the SuiteCRM plugin's two tables when they are missing, and brings a table of mappings that an earlier
     * image made to the plugin's current shape, with the plugin's own schema code (classes/DatabaseSchema.php).
     * The earlier script had a copy of the table's definition, and the copy fell behind: its table had no
     * transform_rule column and allowed one CRM field per question, so the plugin could not save a mapping.
     * Rows that are there are kept.
     *
     * Status 0 when both tables are in place and current, 1 when not.
     */
    public function actionSchema()
    {
        $file = dirname(Yii::app()->basePath) . '/plugins/SuiteCRMIntegration/classes/DatabaseSchema.php';
        if (!is_file($file)) {
            echo "the SuiteCRM plugin's schema code is not on the volume\n";
            return 1;
        }
        require_once $file;
        $result = (new SuiteCRMDatabaseSchema())->install();
        if (empty($result['success'])) {
            // The first line of the database's message, which names tables and columns and holds no value.
            $error = strtok((string) ($result['error'] ?? 'no reason given'), "\n");
            echo "the plugin's tables could not be made or brought up to date: " . substr($error, 0, 200) . "\n";
            return 1;
        }
        $migration = (string) ($result['details']['migration'] ?? '');
        echo strpos($migration, 'Migrated') === 0
            ? "the plugin's tables are in place. " . $migration . "\n"
            : "the plugin's tables are in place\n";
        return 0;
    }

    /**
     * Fills the SuiteCRM plugin's table of mappings for one survey from its questions' mappings, with the plugin's own
     * code (SuiteCRMIntegration::storeSurveyMappings()). import-demo-data.sh runs it for the demo survey it has just
     * imported: the import stores each question's mappings on the question and writes nothing to the plugin's table.
     * A second run writes the same rows and adds none.
     *
     *   YII_CONSOLE_COMMANDS=/clouve/limesurvey/installer/commands php application/commands/console.php clouve mappings --sid=<id>
     *
     * Status 0 when the rows are written, 1 when not.
     */
    public function actionMappings($sid)
    {
        $sid = (int) $sid;
        if ($sid <= 0) {
            echo "--sid is not a survey id\n";
            return 1;
        }
        $row = Plugin::model()->findByAttributes(['name' => 'SuiteCRMIntegration']);
        if ($row === null) {
            echo "the SuiteCRM plugin is not registered\n";
            return 1;
        }
        $plugin = App()->getPluginManager()->loadPlugin('SuiteCRMIntegration', $row->id);
        if (!$plugin || !method_exists($plugin, 'storeSurveyMappings')) {
            echo "the SuiteCRM plugin's code could not be loaded\n";
            return 1;
        }
        try {
            [$questions, $rows] = $plugin->storeSurveyMappings($sid);
        } catch (Throwable $e) {
            // The first line of the message, which names tables and columns and holds no value.
            echo "the plugin's table of mappings could not be written: " . substr((string) strtok($e->getMessage(), "\n"), 0, 200) . "\n";
            return 1;
        }
        echo "the plugin's table of mappings has survey {$sid}'s {$rows} " . ($rows == 1 ? 'mapping' : 'mappings')
            . ", of {$questions} " . ($questions == 1 ? 'question' : 'questions') . "\n";
        return 0;
    }

    /**
     * Whether a setting's stored value is the clear text itself (as JSON), which is how the earlier image wrote it.
     */
    private function storedInClear(int $pluginId, string $key, string $value): bool
    {
        $setting = PluginSetting::model()->findByAttributes(
            ['plugin_id' => $pluginId, 'model' => null, 'model_id' => null, 'key' => $key]
        );
        return $setting !== null && $setting->value === json_encode($value);
    }
}
