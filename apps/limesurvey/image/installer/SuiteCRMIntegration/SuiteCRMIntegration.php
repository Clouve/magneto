<?php

// Load helper classes
require_once __DIR__ . '/classes/SuiteCRMApiClient.php';
require_once __DIR__ . '/classes/FieldCacheManager.php';
require_once __DIR__ . '/classes/DatabaseSchema.php';
require_once __DIR__ . '/classes/DataTransformer.php';
require_once __DIR__ . '/classes/SurveyPlanTrait.php';

/**
 * SuiteCRM Integration Plugin for LimeSurvey
 *
 * This plugin enables LimeSurvey to automatically create leads and cases in SuiteCRM
 * based on survey responses with dynamic field mapping.
 *
 * @author Clouve
 * @version 2.2.0
 */
class SuiteCRMIntegration extends PluginBase
{
    use SuiteCRMSurveyPlan;

    protected $storage = 'DbStorage';
    protected static $description = 'Integrate LimeSurvey with SuiteCRM to automatically create leads and cases from survey responses with dynamic field mapping';
    protected static $name = 'SuiteCRM Integration';

    /** @var array Allowed public methods for AJAX */
    public $allowedPublicMethods = [
        'actionGetModules',
        'actionGetFields',
        'actionGetAllFields',
        'actionTestConnection',
        'actionRefreshCache',
        'actionGetSyncLogs',
        'actionGetMappings',
        'actionGetTransformRules',
        'actionCheckStatus'
    ];

    /** @var SuiteCRMApiClient */
    private $apiClient = null;

    /** @var bool Whether signOutOfSuiteCRM() is attached to the request's end */
    private $signOutAttached = false;

    /** @var FieldCacheManager */
    private $cacheManager = null;

    /** @var SuiteCRMDatabaseSchema */
    private $dbSchema = null;

    /** @var SuiteCRMDataTransformer */
    private $dataTransformer = null;

    /**
     * The SuiteCRM modules the plugin writes to: Leads and Cases. The list is in SuiteCRMApiClient, which checks it
     * again before every call. A mapping that names any other module is refused when it is saved and when a response
     * is sent.
     */
    private const SUPPORTED_MODULES = SuiteCRMApiClient::ALLOWED_MODULES;

    /**
     * Settings that are write-only on the settings page. The page never gets a stored value of these, and a form
     * saved with one of them empty keeps what is stored.
     */
    private const WRITE_ONLY_SETTINGS = ['oauth_cc_client_secret'];

    /**
     * Endpoints that change something, or sign in to SuiteCRM. They take POST only, and LimeSurvey checks a POST for its
     * CSRF token, so another site can't make an admin's browser call them.
     */
    private const POST_ONLY_METHODS = ['actionRefreshCache', 'actionTestConnection', 'actionCheckStatus'];

    /**
     * What the AI Assistant's crm-link.sh map says when a mapping names an encrypted question (D503-151), with the
     * question's code for %s. A question that its survey's owner set to Encrypted keeps its answers in LimeSurvey: the
     * plugin never sends one, nor LimeSurvey's encrypted form of it.
     */
    public const ENCRYPTED_QUESTION_REFUSAL = "%s is an encrypted question, so its answers stay in LimeSurvey and can't be sent to SuiteCRM. Nothing was stored.";

    /** @var array<int, true> Questions whose mappings this request saved: the copy follows at the request's end */
    private $copyQuestionIds = [];

    /** @var bool Whether copyNotedMappings() is attached to the request's end */
    private $copyHandlerAttached = false;

    /** The named lock that keeps two requests from writing the plugin's table of mappings at once. */
    private const COPY_LOCK = 'clv_suitecrm_mappings_copy';
    /** The plugin setting that says a question save left the table of mappings out of date (markMappingsCopyStale()). */
    private const COPY_STALE = 'mappings_copy_stale';

    /** Seconds each of the status check's requests to SuiteCRM may take. A sync waits up to 30. */
    private const SIGN_IN_CHECK_TIMEOUT = 10;

    /**
     * Settings that LimeSurvey stores encrypted (with the keys in application/config/security.php). The plugin reads
     * only oauth_cc_client_secret. The other three are what an image before 5.0.3 stored: LimeSurvey's start removes
     * the two passwords (installer/commands/ClouveCommand.php), and oauth_client_secret stays for 5.0.2's plugin,
     * the way back. Should anything write one of them again, it is stored encrypted too.
     */
    protected $encryptedSettings = array('oauth_cc_client_secret', 'oauth_client_secret', 'suitecrm_admin_password', 'suitecrm_db_password');

    /** @var bool|null Whether debug mode is on (read once per request) */
    private $debugEnabled = null;

    /**
     * Plugin settings
     */
    protected $settings = array(
        'connection_status' => array(
            'type' => 'info',
            'label' => 'SuiteCRM Connection Status',
            'content' => '' // Will be populated dynamically in getPluginSettings()
        ),
        'field_mapping_help' => array(
            'type' => 'info',
            'label' => 'Field mapping',
            'content' => '' // Will be populated dynamically in getPluginSettings()
        ),
        'enabled' => array(
            'type' => 'select',
            'options' => array(
                '0' => 'Disabled',
                '1' => 'Enabled'
            ),
            'default' => '0',
            'label' => 'Enable SuiteCRM Integration',
            'help' => 'Enable or disable the SuiteCRM integration globally'
        ),
        'suitecrm_url' => array(
            'type' => 'string',
            'default' => '',
            'label' => 'SuiteCRM URL',
            'help' => 'The base URL of your SuiteCRM instance (e.g., http://suitecrm:80)'
        ),
        'oauth_cc_client_id' => array(
            'type' => 'string',
            'default' => '',
            'label' => 'Link client ID',
            'help' => "The ID of the OAuth2 client that SuiteCRM keeps for this link, of the grant type Client Credentials. In a Customer Kit, every start sets it."
        ),
        'oauth_cc_client_secret' => array(
            'type' => 'password',
            'default' => '',
            'label' => 'Link client secret',
            'help' => "That client's secret. In a Customer Kit, every start sets it. The stored secret is never shown here. Leave the field empty to keep it."
        ),
        'debug_mode' => array(
            'type' => 'select',
            'options' => array(
                '0' => 'Disabled',
                '1' => 'Enabled'
            ),
            'default' => '0',
            'label' => 'Debug Mode',
            'help' => 'Writes what the plugin does to tmp/runtime/suitecrm_integration.log. The log holds counts and ids, never answers. Leave it off unless you are looking into a problem.'
        ),
        'cache_ttl_hours' => array(
            'type' => 'int',
            'default' => 24,
            'label' => 'Field Cache TTL (hours)',
            'help' => 'How long to cache CRM field metadata (default: 24 hours)'
        )
    );

    /**
     * Initialize plugin and subscribe to events
     */
    public function init()
    {
        // Subscribe to survey completion event
        $this->subscribe('afterSurveyComplete', 'handleSurveyComplete');

        // Subscribe to settings events
        $this->subscribe('beforeSurveySettings');
        $this->subscribe('newSurveySettings');

        // Subscribe to plugin activation
        $this->subscribe('beforeActivate');

        // Subscribe to question attributes for field mapping UI
        $this->subscribe('newQuestionAttributes');

        // The mapping a sync reads is the question's own attribute, which LimeSurvey stores. The plugin's table of
        // mappings is a copy, filled at a new kit's install (storeSurveyMappings()), by the AI Assistant's
        // crm-link.sh map, and after a question saved in the editor. Writing it inside LimeSurvey's question-save
        // transaction lost question saves to deadlocks, so a save only notes the question, and the copy follows once
        // the request ends, after LimeSurvey's commit (copyNotedMappings()).

        // Check a question's mappings before LimeSurvey stores them
        $this->subscribe('beforeQuestionAttributeSave', 'checkMappingsBeforeSave');

        // Subscribe to direct requests for AJAX endpoints
        $this->subscribe('newDirectRequest');
    }

    /**
     * Override getPluginSettings to add dynamic status panel content
     *
     * @param bool $getValues Whether to get current values
     * @return array Plugin settings with dynamic content
     */
    public function getPluginSettings($getValues = true)
    {
        // The page holds the sign-in to SuiteCRM and its status panel talks to SuiteCRM, so it is for accounts that
        // may change the global settings. LimeSurvey opens it to accounts that may only read them: those get a note.
        if (!$this->isConsoleMode() && !$this->mayUseConnection()) {
            return array(
                'no_access' => array(
                    'type' => 'info',
                    'label' => 'SuiteCRM Integration',
                    'content' => '<div class="alert alert-warning" id="suitecrm-settings-no-access">'
                        . 'These settings hold the sign-in to SuiteCRM. '
                        . 'Your account needs the global permission to update settings to see or change them.'
                        . '</div>'
                )
            );
        }

        // Get the base settings
        $settings = parent::getPluginSettings($getValues);

        // A stored password or secret never goes to the browser. What is typed into the field is saved, and an
        // empty field keeps what is stored (saveSettings()).
        foreach (self::WRITE_ONLY_SETTINGS as $name) {
            if (isset($settings[$name]) && array_key_exists('current', $settings[$name])) {
                $settings[$name]['htmlOptions']['placeholder'] = empty($settings[$name]['current'])
                    ? 'Not set'
                    : 'Stored. Leave empty to keep it.';
                // A browser must not fill in a password it has saved for LimeSurvey: it would be stored on Save.
                $settings[$name]['htmlOptions']['autocomplete'] = 'new-password';
                $settings[$name]['current'] = '';
            }
        }

        // Generate the dynamic status panel HTML
        $statusPanelHtml = $this->generateStatusPanelHtml();

        // Update the connection_status setting with the dynamic HTML
        if (isset($settings['connection_status'])) {
            $settings['connection_status']['content'] = $statusPanelHtml;
        }
        if (isset($settings['field_mapping_help'])) {
            $settings['field_mapping_help']['content'] = $this->generateFieldMappingHelpHtml();
        }

        return $settings;
    }

    /**
     * Save the settings form. A password or secret field that comes back empty is left out, so the stored value
     * stays: the page never shows a stored one, so an empty field can't mean "delete it".
     *
     * @param array $settings Setting name => submitted value
     */
    public function saveSettings($settings)
    {
        foreach (self::WRITE_ONLY_SETTINGS as $name) {
            if (array_key_exists($name, $settings) && ($settings[$name] === null || $settings[$name] === '')) {
                unset($settings[$name]);
            }
        }
        parent::saveSettings($settings);
    }

    /**
     * Whether this LimeSurvey has the new survey editor (LimeSurvey 7 and later).
     *
     * @return bool
     */
    protected function hasNewEditor(): bool
    {
        return version_compare((string) Yii::app()->getConfig('versionnumber'), '7.0', '>=');
    }

    /**
     * The note on the settings page that says where field mapping is done.
     *
     * LimeSurvey 7 opens its new survey editor by default, and that editor has no place for a plugin's question
     * fields. The mapping screen is in the classic question editor, so the note says how to switch to it.
     *
     * @return string HTML
     */
    protected function generateFieldMappingHelpHtml(): string
    {
        $html = '<div class="alert alert-info" id="suitecrm-field-mapping-help">'
            . '<p><strong>Field mapping is done in the classic question editor.</strong> '
            . 'Open a question there and use its "SuiteCRM Integration" section to choose the SuiteCRM fields it fills.</p>';
        if ($this->hasNewEditor()) {
            $html .= '<p>LimeSurvey 7 opens its new survey editor by default, and the new editor does not show this section. '
                . 'To switch to the classic editor, open the menu under your name at the top right, choose the entry for the '
                . 'new editor, pick "Classic" and save. '
                . '<a href="#" data-bs-toggle="modal" data-bs-target="#activate_editor">Open the editor switch</a>. '
                . 'You can switch back the same way at any time. The choice is your own and does not change other accounts.</p>';
        }
        return $html . '</div>';
    }

    /**
     * Generate HTML for the SuiteCRM connection status panel
     *
     * This panel shows the current connection status and provides buttons for Check Status and the API test.
     *
     * @return string HTML content for the status panel
     */
    protected function generateStatusPanelHtml(): string
    {
        $suitecrmUrl = $this->get('suitecrm_url');

        // Determine initial status display
        $statusMessage = 'Click "Check Status" to test the link to SuiteCRM.';
        $statusClass = 'alert-info';

        if (empty($suitecrmUrl)) {
            $statusMessage = "SuiteCRM's address is not set. Enter it in SuiteCRM URL below and save.";
            $statusClass = 'alert-secondary';
        } elseif (!$this->linkClientIsSet()) {
            $statusMessage = "The link's client ID or secret is not set. Enter both below and save.";
            $statusClass = 'alert-warning';
        }

        $statusMessage = CHtml::encode($statusMessage);

        // LimeSurvey's CSRF token, for the buttons that change something: those endpoints take POST only.
        $csrf = array();
        $request = Yii::app()->getRequest();
        if ($request && !$this->isConsoleMode()) {
            $csrf[$request->csrfTokenName] = $request->csrfToken;
        }
        $csrfJson = json_encode((object) $csrf, JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT);

        $html = <<<HTML
<div id="suitecrm-status-panel" class="card mb-3">
    <div class="card-header bg-primary text-white">
        <i class="ri-link"></i> SuiteCRM Connection Status
    </div>
    <div class="card-body">
        <div id="suitecrm-status-message" class="alert {$statusClass}">
            <span id="suitecrm-status-text">{$statusMessage}</span>
        </div>

        <div id="suitecrm-status-details" class="mb-3" style="display: none;">
            <table class="table table-sm table-bordered">
                <tbody>
                    <tr>
                        <td><strong>Plugin</strong></td>
                        <td id="status-plugin">-</td>
                    </tr>
                    <tr>
                        <td><strong>SuiteCRM's address</strong></td>
                        <td id="status-http">-</td>
                    </tr>
                    <tr>
                        <td><strong>Sign-in with the link's client</strong></td>
                        <td id="status-signin">-</td>
                    </tr>
                    <tr>
                        <td><strong>Leads' and Cases' fields</strong></td>
                        <td id="status-fields">-</td>
                    </tr>
                    <tr>
                        <td><strong>Encrypted questions</strong></td>
                        <td id="status-encrypted">-</td>
                    </tr>
                </tbody>
            </table>
        </div>

        <div class="btn-group" role="group">
            <button type="button" id="btn-check-status" class="btn btn-primary" onclick="SuiteCRMStatus.checkStatus()">
                <i class="ri-refresh-line"></i> Check Status
            </button>
            <button type="button" id="btn-test-connection" class="btn btn-info" onclick="SuiteCRMStatus.testConnection()">
                <i class="ri-flashlight-line"></i> Test API Connection
            </button>
        </div>

        <div id="suitecrm-status-loading" class="mt-2" style="display: none;">
            <span class="spinner-border spinner-border-sm" role="status" aria-hidden="true"></span>
            <span id="loading-text">Checking...</span>
        </div>
    </div>
</div>

<script>
var SuiteCRMStatus = {
    // Use the correct LimeSurvey plugin direct URL format
    ajaxUrl: (function() {
        // Get base URL from meta tag or use relative path
        var baseUrl = $('meta[name="baseUrl"]').attr('content') || '';
        return baseUrl + '/index.php/plugins/direct?plugin=SuiteCRMIntegration&function=';
    })(),

    // LimeSurvey's CSRF token, posted with every request that changes something
    csrf: {$csrfJson},

    showLoading: function(text) {
        $('#suitecrm-status-loading').show();
        $('#loading-text').text(text || 'Processing...');
        $('.btn-group button').prop('disabled', true);
    },

    hideLoading: function() {
        $('#suitecrm-status-loading').hide();
        $('.btn-group button').prop('disabled', false);
    },

    updateStatus: function(type, message) {
        var alertClass = 'alert-info';
        if (type === 'success' || type === 'ready') alertClass = 'alert-success';
        else if (type === 'error') alertClass = 'alert-danger';
        else if (type === 'warning' || type === 'pending') alertClass = 'alert-warning';

        $('#suitecrm-status-message').removeClass('alert-info alert-success alert-warning alert-danger alert-secondary').addClass(alertClass);
        $('#suitecrm-status-text').text(message);
    },

    updateDetailRow: function(id, row) {
        var status = (row && row.status) || 'unknown';
        var message = (row && row.message) || '';
        var badgeClass = 'badge bg-secondary';
        if (status === 'ok') badgeClass = 'badge bg-success';
        else if (status === 'error') badgeClass = 'badge bg-danger';
        else if (status === 'warning' || status === 'pending') badgeClass = 'badge bg-warning text-dark';

        // The message can hold text from SuiteCRM or from a survey, so it is added as text.
        var badge = $('<span></span>').addClass(badgeClass).text(String(status).toUpperCase());
        $('#' + id).empty().append(badge).append(document.createTextNode(' ' + message));
    },

    checkStatus: function() {
        var self = this;
        this.showLoading('Checking SuiteCRM status...');

        $.ajax({
            url: this.ajaxUrl + 'actionCheckStatus',
            method: 'POST',
            data: this.csrf,
            dataType: 'json',
            success: function(data) {
                self.hideLoading();
                $('#suitecrm-status-details').show();

                self.updateDetailRow('status-plugin', data.plugin_on);
                self.updateDetailRow('status-http', data.suitecrm_http);
                self.updateDetailRow('status-signin', data.suitecrm_signin);
                self.updateDetailRow('status-fields', data.field_lists);
                self.updateDetailRow('status-encrypted', data.encrypted_questions);

                if (data.overall === 'ready') {
                    self.updateStatus('success', 'The link to SuiteCRM works.');
                } else if (data.overall === 'error') {
                    self.updateStatus('error', 'A check failed. The rows below say what to do.');
                } else {
                    self.updateStatus('warning', 'Not every check passed. The rows below say why.');
                }
            },
            error: function(xhr, status, error) {
                self.hideLoading();
                self.updateStatus('error', 'Check Status got no answer (' + (error || status) + '). Reload the page and try again.');
            }
        });
    },

    testConnection: function() {
        var self = this;
        this.showLoading('Testing API connection...');

        $.ajax({
            url: this.ajaxUrl + 'actionTestConnection',
            method: 'POST',
            data: this.csrf,
            dataType: 'json',
            success: function(data) {
                self.hideLoading();
                if (data.success) {
                    self.updateStatus('success', 'API connection successful! Found ' + (data.modules_count || 0) + ' modules.');
                } else {
                    self.updateStatus('error', 'API connection failed: ' + (data.message || 'Unknown error'));
                }
            },
            error: function(xhr, status, error) {
                self.hideLoading();
                var errMsg = 'API connection test failed: ' + error;
                try {
                    var resp = JSON.parse(xhr.responseText);
                    if (resp.error) errMsg = resp.error;
                } catch(e) {}
                self.updateStatus('error', errMsg);
            }
        });
    }
};
</script>
HTML;

        return $html;
    }

    /**
     * Handle plugin activation: the plugin's two tables. Nothing here talks to SuiteCRM, so the plugin can be
     * activated whether or not SuiteCRM is up.
     */
    public function beforeActivate()
    {
        // Install database schema if not already installed
        $schema = $this->getDbSchema();
        if (!$schema->isInstalled()) {
            $result = $schema->install();
            if (!$result['success']) {
                $this->debugLog("Failed to install database schema: " . ($result['error'] ?? 'Unknown error'));
            } else {
                $this->debugLog("Database schema installed successfully");
            }
        }

        $this->debugLog("Plugin activated");
    }

    /**
     * Whether debug mode is on. It is off unless an admin switched it on in the plugin's settings.
     *
     * @return bool
     */
    protected function isDebugEnabled(): bool
    {
        if ($this->debugEnabled === null) {
            $value = $this->get('debug_mode', null, null, '0');
            $this->debugEnabled = ($value === '1' || $value === 1);
        }
        return $this->debugEnabled;
    }

    /**
     * The debug log file. It is in LimeSurvey's runtime folder, which the web server never serves.
     *
     * @return string
     */
    protected function debugLogFile(): string
    {
        return Yii::app()->getRuntimePath() . '/suitecrm_integration.log';
    }

    /**
     * Debug log: one line in the debug log file, and only while debug mode is on.
     * Callers pass counts, ids and setting names. They never pass answers or what SuiteCRM sent back.
     */
    protected function debugLog($message)
    {
        if (!$this->isDebugEnabled()) {
            return;
        }
        $timestamp = date('Y-m-d H:i:s');
        @file_put_contents($this->debugLogFile(), "[{$timestamp}] {$message}\n", FILE_APPEND | LOCK_EX);
    }

    /**
     * Public wrapper for getting plugin settings
     * Needed because helper classes can't access protected get() method
     *
     * @param string $key Setting key
     * @param string|null $lang Language code
     * @param int|null $surveyId Survey ID
     * @param mixed $default Default value
     * @return mixed Setting value
     */
    public function getSetting(string $key, ?string $lang = null, ?int $surveyId = null, $default = null)
    {
        return $this->get($key, $lang, $surveyId, $default);
    }

    /**
     * Public wrapper for setting plugin settings
     * Needed because helper classes can't access protected set() method
     *
     * @param string $key Setting key
     * @param mixed $value Setting value
     * @param int|null $surveyId Survey ID
     */
    public function setSetting(string $key, $value, ?int $surveyId = null): void
    {
        $this->set($key, $value);
    }

    /**
     * The API client, built once a request from SuiteCRM's address and the link's client ID and secret
     * (oauth_cc_client_id, oauth_cc_client_secret). The plugin holds no SuiteCRM password and never connects to
     * SuiteCRM's database. The settings of an image before 5.0.3 (oauth_client_id, oauth_client_secret and the admin's
     * name and password) are not read: 5.0.2's plugin, the way back, still uses its client and secret.
     *
     * The first time a request builds the client, signOutOfSuiteCRM() is attached to the request's end, so every
     * token the request got is signed out when it ends: a sync, Check Status, Test Connection, Refresh Cache and the
     * editor's field lists leave no token behind.
     *
     * @return SuiteCRMApiClient
     */
    protected function getApiClient(): SuiteCRMApiClient
    {
        if ($this->apiClient === null) {
            $this->apiClient = new SuiteCRMApiClient([
                'baseUrl' => (string) $this->get('suitecrm_url'),
                'clientId' => (string) $this->get('oauth_cc_client_id'),
                'clientSecret' => (string) $this->get('oauth_cc_client_secret'),
                'debugMode' => $this->isDebugEnabled(),
                'logFile' => $this->debugLogFile()
            ]);
            if (!$this->signOutAttached) {
                $this->signOutAttached = true;
                try {
                    Yii::app()->attachEventHandler('onEndRequest', [$this, 'signOutOfSuiteCRM']);
                } catch (\Throwable $e) {
                    $this->debugLog("The sign-out could not be attached to the request's end (" . get_class($e) . ")");
                }
            }
        }
        return $this->apiClient;
    }

    /**
     * Signs out of SuiteCRM every token the plugin got in this request (SuiteCRMApiClient::signOut()). It runs at the
     * request's end (getApiClient() attaches it), and a script that loads the plugin outside a web request, such as
     * the AI Assistant's ls-crm.php, calls it at its own end. A second call signs out nothing again. It never throws
     * and never changes what the request did: a sign-out that fails is a line in the debug log, by its class, and the
     * token then ends by itself when it expires.
     *
     * @param mixed $event Yii's event (unused)
     */
    public function signOutOfSuiteCRM($event = null): void
    {
        if ($this->apiClient === null) {
            return;
        }
        try {
            $this->apiClient->signOut();
        } catch (\Throwable $e) {
            $this->debugLog("The sign-out from SuiteCRM failed (" . get_class($e) . ")");
        }
    }

    /**
     * Whether the link's client ID and secret are both set.
     *
     * @return bool
     */
    protected function linkClientIsSet(): bool
    {
        return (string) $this->get('oauth_cc_client_id') !== '' && (string) $this->get('oauth_cc_client_secret') !== '';
    }

    /**
     * Whether a question is encrypted: its survey's owner set it to Encrypted, so LimeSurvey stores its answers
     * encrypted (D503-151). The plugin never sends such an answer: a sync skips a mapping that the question
     * editor saved on one, or that was made before the question was encrypted. The AI Assistant's crm-link.sh map asks
     * the same question, and refuses one with ENCRYPTED_QUESTION_REFUSAL.
     *
     * @param int $questionId The question's id (qid)
     * @return bool False for a question that isn't there
     */
    public static function isQuestionEncrypted(int $questionId): bool
    {
        if ($questionId <= 0) {
            return false;
        }
        $value = Yii::app()->db->createCommand('SELECT encrypted FROM {{questions}} WHERE qid = :qid')
            ->queryScalar([':qid' => $questionId]);
        return $value === 'Y';
    }

    /**
     * Every encrypted question that has a mapping, for Check Status: question id => [its code, its survey's id]. Such a
     * mapping comes from the question editor's own save, or from before the question was encrypted, and a sync skips
     * it.
     *
     * @return array
     */
    protected function encryptedMappedQuestions(): array
    {
        $rows = Yii::app()->db->createCommand(
            "SELECT DISTINCT q.qid, q.title, q.sid FROM {{questions}} q
             JOIN {{question_attributes}} qa ON qa.qid = q.qid AND qa.attribute = 'suitecrm_mappings_json'
             WHERE q.parent_qid = 0 AND q.encrypted = 'Y' AND qa.value IS NOT NULL AND qa.value NOT IN ('', '[]')
             ORDER BY q.qid"
        )->queryAll();
        $questions = [];
        foreach ($rows as $row) {
            $questions[(int) $row['qid']] = [(string) $row['title'], (int) $row['sid']];
        }
        return $questions;
    }

    /**
     * Whether the caller may make the plugin talk to SuiteCRM: the global right to update settings.
     *
     * @return bool
     */
    protected function mayUseConnection(): bool
    {
        return Permission::model()->hasGlobalPermission('settings', 'update');
    }

    /**
     * A module's field list for the caller of an AJAX endpoint. An account that may change the global settings gets
     * it from SuiteCRM when the cache is empty or old. Any other account gets what the cache holds, however old:
     * its call never makes the plugin talk to SuiteCRM.
     *
     * @param string $module Module name
     * @return array Field metadata
     */
    protected function getFieldsForCaller(string $module): array
    {
        if ($this->mayUseConnection()) {
            return $this->getCacheManager()->getFields($module, false);
        }
        return FieldCacheManager::getCachedFields($this, $module);
    }

    /**
     * Check if we're running in console/CLI mode
     *
     * The settings page's status panel and the rights checks differ there: a console command has no signed-in user
     * and no CSRF token.
     *
     * @return bool True if running in console mode
     */
    protected function isConsoleMode(): bool
    {
        return php_sapi_name() === 'cli' || defined('STDIN');
    }

    /**
     * Get cache manager instance
     *
     * @return FieldCacheManager
     */
    protected function getCacheManager(): FieldCacheManager
    {
        if ($this->cacheManager === null) {
            $cacheTtl = (int)$this->get('cache_ttl_hours', null, null, 24);
            $this->cacheManager = new FieldCacheManager(
                $this->getApiClient(),
                $this,
                $cacheTtl
            );
        }
        return $this->cacheManager;
    }

    /**
     * Get database schema manager instance
     *
     * @return SuiteCRMDatabaseSchema
     */
    protected function getDbSchema(): SuiteCRMDatabaseSchema
    {
        if ($this->dbSchema === null) {
            $this->dbSchema = new SuiteCRMDatabaseSchema();
        }
        return $this->dbSchema;
    }

    /**
     * Get data transformer instance
     *
     * @return SuiteCRMDataTransformer
     */
    protected function getDataTransformer(): SuiteCRMDataTransformer
    {
        if ($this->dataTransformer === null) {
            $this->dataTransformer = new SuiteCRMDataTransformer();
        }
        return $this->dataTransformer;
    }

    /**
     * Handle survey completion event
     */
    public function handleSurveyComplete()
    {
        $this->debugLog("handleSurveyComplete() called (v2.0)");

        $event = $this->getEvent();
        $surveyId = $event->get('surveyId');
        $responseId = $event->get('responseId');

        $this->debugLog("Survey ID: {$surveyId}, Response ID: {$responseId}");

        // Check if integration is enabled for this survey
        if (!$this->isEnabledForSurvey($surveyId)) {
            $this->debugLog("Integration not enabled for survey {$surveyId}");
            $this->log("Integration not enabled for survey {$surveyId}", 'debug');
            return;
        }

        $this->debugLog("Integration IS enabled for survey {$surveyId}");

        // A participant has no rights in LimeSurvey. The plugin talks to SuiteCRM on the survey's behalf.
        try {
            // Get survey response data
            $this->debugLog("Getting response data...");
            // The response by question codes, as LimeSurvey's getResponse() maps it, through the plugin's own copy of
            // that mapping (responseByCodes()), which the plan runs on the rows it sweeps too (D503-934).
            $row = $this->pluginManager->getAPI()->getResponse($surveyId, $responseId, false);
            $response = null;
            if ($row !== null) {
                Yii::app()->loadHelper('common');
                $response = SuiteCRMDataTransformer::responseByCodes(createFieldMap(Survey::model()->findByPk($surveyId),
                    'full', null, false, $row->attributes['startlanguage']), $row->attributes);
            }
            // The answers themselves never go to a log.
            $this->debugLog("Response loaded: " . (is_array($response) ? count($response) : 0) . " values");

            // Process with dynamic field mapping (v2.0)
            $this->debugLog("Using dynamic field mapping (v2.0)");
            $this->processWithDynamicMapping($surveyId, $responseId, $response);

        } catch (\Exception $e) {
            // An error message can quote an answer, so the logs get its class only. The sync log, which only an
            // admin with rights on the survey can read, gets the message.
            $this->debugLog("ERROR: " . get_class($e));
            $this->log("Error handling the response {$responseId} of survey {$surveyId} (" . get_class($e) . "). The survey's sync log has the message.", 'error');

            // Log the error to sync log
            try {
                $this->getDbSchema()->logSync(
                    $responseId,
                    $surveyId,
                    'Unknown',
                    'failed',
                    null,
                    null,
                    null,
                    $e->getMessage()
                );
            } catch (\Exception $logError) {
                $this->debugLog("Failed to log sync error: " . get_class($logError));
            }
        } catch (\Throwable $t) {
            $this->debugLog("THROWABLE: " . get_class($t));
            $this->log("Error handling the response {$responseId} of survey {$surveyId} (" . get_class($t) . ")", 'error');
        }
    }

    /**
     * Process survey response with dynamic field mapping (v2.1 - one-to-many support)
     *
     * This method now supports one-to-many mappings where a single question can
     * populate multiple CRM fields with optional transformation rules.
     */
    protected function processWithDynamicMapping($surveyId, $responseId, $response)
    {
        $this->debugLog("processWithDynamicMapping() called (v2.1 - one-to-many)");

        $schema = $this->getDbSchema();
        $transformer = $this->getDataTransformer();
        $apiClient = $this->getApiClient();

        // The sync's config, from its own loaders: the plan reads it through the same function (D503-934).
        $refused = [];
        $encrypted = [];
        [$mappingsByModule, $crmFields] = $this->syncConfig($surveyId, $refused, [], $encrypted);
        foreach ($encrypted as $questionId) {
            $this->log("Question {$questionId} is encrypted, so its answer was not sent to SuiteCRM.", 'error');
        }
        $this->logRefusedMappings($refused, $surveyId, $responseId);

        if (empty($mappingsByModule)) {
            $this->debugLog("No field mappings found in question attributes for survey {$surveyId}");
            return;
        }

        // Get question info for the survey
        $questions = $this->getQuestionInfo($surveyId);

        // The answers as a text field in SuiteCRM gets them. Without them (an error reading them) every field gets the
        // stored code, as before.
        $answers = [];
        try {
            $answers = $this->readableAnswers($surveyId, $responseId);
        } catch (\Throwable $e) {
            $this->debugLog("The answers could not be read as text (" . get_class($e) . "), so every field gets the stored code");
        }

        // Count total mappings for logging
        $totalMappings = 0;
        foreach ($mappingsByModule as $module => $questionMappings) {
            foreach ($questionMappings as $questionId => $mappingsList) {
                $totalMappings += count($mappingsList);
            }
        }
        $this->debugLog("Processing {$totalMappings} total field mappings across " . count($mappingsByModule) . " modules");

        // Process each module
        foreach ($mappingsByModule as $module => $questionMappings) {
            // Count fields for this module
            $moduleFieldCount = 0;
            foreach ($questionMappings as $mappingsList) {
                $moduleFieldCount += count($mappingsList);
            }
            $this->debugLog("Processing module: {$module} with {$moduleFieldCount} field mappings from " . count($questionMappings) . " questions");

            try {
                // Transform response data for this module
                // The transformer now handles one-to-many mappings natively
                // Context is passed for auto-generation rules (auto_uuid, auto_number, etc.)
                $transformResult = $transformer->transformResponse(
                    $response,
                    $questionMappings,  // This is now: question_id => [array of mappings]
                    $questions,
                    $crmFields,
                    ['surveyId' => $surveyId, 'responseId' => $responseId],
                    $answers
                );

                if (!empty($transformResult['errors'])) {
                    $this->debugLog("Transformation errors: " . count($transformResult['errors']));
                }

                $moduleData = $transformResult['data'][$module] ?? [];

                if (empty($moduleData)) {
                    // An answered module none of whose answers arrived (a field's type took nothing of one, or its rule
                    // left nothing, or an auto value didn't fit) gets no record, and a row of the sync log that says
                    // why, with no answer in it.
                    if (!empty($transformResult['empty'][$module])) {
                        $schema->logSync($responseId, $surveyId, $module, 'partial', null, null, null,
                            $this->emptiedMessage($module, $transformResult['empty'][$module], $transformer, $questions, $answers));
                    }
                    $this->debugLog("No data to send for module {$module}");
                    continue;
                }

                $this->debugLog("Creating {$module} record with " . count($moduleData) . " fields");

                // Create record in SuiteCRM
                $result = $apiClient->createRecord($module, $moduleData);

                // Flatten mappings for logging
                $flatMappings = [];
                foreach ($questionMappings as $questionId => $mappingsList) {
                    foreach ($mappingsList as $mapping) {
                        $flatMappings[] = $mapping;
                    }
                }

                // Log success
                $schema->logSync(
                    $responseId,
                    $surveyId,
                    $module,
                    'success',
                    $result['id'] ?? null,
                    $moduleData,
                    $result,
                    null,
                    $flatMappings
                );

                $this->debugLog("{$module} record created with ID: " . ($result['id'] ?? 'unknown'));

            } catch (\Exception $e) {
                $this->debugLog("Error creating {$module} record: " . get_class($e) . ". The survey's sync log has the message.");

                // Flatten mappings for logging
                $flatMappings = [];
                foreach ($questionMappings as $questionId => $mappingsList) {
                    foreach ($mappingsList as $mapping) {
                        $flatMappings[] = $mapping;
                    }
                }

                // Log failure
                $schema->logSync(
                    $responseId,
                    $surveyId,
                    $module,
                    'failed',
                    null,
                    $moduleData ?? null,
                    null,
                    $e->getMessage(),
                    $flatMappings
                );
            }
        }
    }

    /**
     * Sort a question's mappings, as the question editor stores them, into those the plugin accepts and a count of
     * those it refuses. A mapping is accepted when its module is one the plugin writes to, its field has the form
     * of a field name and, when the plugin holds that module's field list, the field is on it. Only the cached list
     * is used: saving a question never waits for SuiteCRM. The list is checked again when a response is sent.
     *
     * @param array $mappings Decoded mappings
     * @return array [accepted mappings, number refused]
     */
    protected function checkMappings(array $mappings): array
    {
        $accepted = [];
        $refused = 0;
        $fieldLists = [];

        foreach ($mappings as $mapping) {
            $module = is_array($mapping) ? ($mapping['module'] ?? $mapping['crm_module'] ?? null) : null;
            $field = is_array($mapping) ? ($mapping['field'] ?? $mapping['crm_field_name'] ?? null) : null;

            if (!SuiteCRMApiClient::isAllowedModule($module) || !SuiteCRMApiClient::isFieldName($field)) {
                $refused++;
                continue;
            }
            if (!isset($fieldLists[$module])) {
                $fieldLists[$module] = FieldCacheManager::getCachedFields($this, $module);
            }
            if (!empty($fieldLists[$module]) && !isset($fieldLists[$module][$field])) {
                $refused++;
                continue;
            }
            $accepted[] = $mapping;
        }

        return [$accepted, $refused];
    }

    /**
     * Record that mappings were refused. The logs get question ids and a count. They never get a mapping's own
     * text or an answer.
     *
     * @param int[] $questionIds The question id of each refused mapping
     * @param int $surveyId Survey ID
     * @param int|null $responseId The response that was being sent, or null when a mapping was being saved
     */
    protected function logRefusedMappings(array $questionIds, $surveyId, $responseId = null): void
    {
        if (empty($questionIds)) {
            return;
        }

        $count = count($questionIds);
        $ids = array_unique(array_map('intval', $questionIds));
        $message = 'Refused ' . ($count === 1 ? '1 field mapping' : "{$count} field mappings")
            . ' of question' . (count($ids) === 1 ? ' ' : 's ') . implode(', ', $ids)
            . '. The plugin writes only to ' . implode(' and ', self::SUPPORTED_MODULES)
            . ', and only to fields that SuiteCRM lists for them.';

        $surveyId = (int) $surveyId;
        if ($responseId === null) {
            $this->log("{$message} Survey {$surveyId}, when the mapping was saved.", 'error');
            return;
        }

        $responseId = (int) $responseId;
        $this->log("{$message} Survey {$surveyId}, response {$responseId}.", 'error');
        try {
            $this->getDbSchema()->logSync($responseId, $surveyId, 'Refused', 'failed', null, null, null, $message);
        } catch (\Exception $e) {
            $this->debugLog("Failed to log refused mappings: " . get_class($e));
        }
    }

    /**
     * The sync log's words for an answered module that gets no record: the transformer's emptiedMessage().
     *
     * @param string $module
     * @param array $emptied the transformer's 'empty' entries for the module
     * @param SuiteCRMDataTransformer $transformer
     * @param array $questions
     * @param array $answers
     * @return string
     */
    protected function emptiedMessage(string $module, array $emptied, $transformer, array $questions, array $answers): string
    {
        return $transformer->emptiedMessage($module, $emptied, $questions, $answers);
    }

    /**
     * A response's answers as SuiteCRM's text fields get them, per question id: 'raw' (the stored code, or the ticked
     * options' codes for a multiple choice), 'lines' (the readable parts), 'inline' (the parts read as one line,
     * joined by ", "), 'question' (the question's text) and 'order' (its place in the survey). The transformer gives
     * a text field the readable parts and any other field the code.
     *
     * LimeSurvey's own texts (an option, a row, Yes and No, a ranking's label) come in the response's language,
     * without their HTML. What the respondent typed is kept as typed. getExtendedAnswer()'s "text [code]" form is never
     * used: a list's option comes from the answer table, and the fixed words from LimeSurvey's translations.
     *
     * @param int $surveyId
     * @param int $responseId
     * @return array
     */
    protected function readableAnswers($surveyId, $responseId): array
    {
        $survey = Survey::model()->findByPk($surveyId);
        $row = $this->pluginManager->getAPI()->getResponse($surveyId, $responseId, false);
        if ($survey === null || $row === null) {
            return [];
        }
        return $this->answersOfRow((int) $surveyId, $survey, $row->attributes);
    }

    /**
     * Provide survey-specific settings
     */
    public function beforeSurveySettings()
    {
        $event = $this->getEvent();
        $surveyId = $event->get('survey');

        // Get sync stats for this survey
        $syncStats = [];
        try {
            $syncStats = $this->getDbSchema()->getSyncStats($surveyId);
        } catch (\Exception $e) {
            // Ignore if table doesn't exist yet
        }

        // Build sync stats info string
        $syncInfo = '';
        if (!empty($syncStats['total'])) {
            $syncInfo = sprintf(
                "Total syncs: %d (Success: %d, Failed: %d, Not made: %d). Last sync: %s",
                $syncStats['total'],
                $syncStats['success'] ?? 0,
                $syncStats['failed'] ?? 0,
                $syncStats['partial'] ?? 0,
                $syncStats['last_sync'] ?? 'Never'
            );
        }

        // Get current value, handling case where duplicate records exist (returns array)
        // Use reset() to get the first value, consistent with how findByAttributes works in setGeneric
        $currentValue = $this->get('survey_enabled', 'Survey', $surveyId);
        if (is_array($currentValue)) {
            $currentValue = reset($currentValue);
        }

        $event->set("surveysettings.{$this->id}", array(
            'name' => get_class($this),
            'settings' => array(
                'survey_enabled' => array(
                    'type' => 'select',
                    'options' => array(
                        '0' => 'Disabled',
                        '1' => 'Enabled'
                    ),
                    'default' => '0',
                    'label' => 'Enable SuiteCRM Integration for this survey',
                    'help' => 'When enabled, survey responses will be synced to SuiteCRM based on field mappings configured in each question\'s settings.',
                    'current' => $currentValue
                ),
                'sync_stats_info' => array(
                    'type' => 'info',
                    'content' => '<div class="alert alert-info">' .
                        '<strong>Sync Statistics:</strong> ' .
                        ($syncInfo ?: 'No sync attempts yet.') .
                        '</div>' .
                        '<div class="alert alert-secondary mt-2">' .
                        '<strong>How to map fields:</strong> Edit each question in the classic question editor and expand its "SuiteCRM Integration" section to select the SuiteCRM fields it fills.' .
                        ($this->hasNewEditor() ? ' LimeSurvey 7 opens its new editor by default, and the new editor does not show that section. To switch, open the menu under your name at the top right, choose the entry for the new editor and pick "Classic".' : '') .
                        '</div>',
                    'label' => ''
                )
            )
        ));
    }

    /**
     * Save survey-specific settings
     */
    public function newSurveySettings()
    {
        $event = $this->getEvent();
        foreach ($event->get('settings') as $name => $value) {
            $this->set($name, $value, 'Survey', $event->get('survey'));
        }
    }

    /**
     * Check if integration is enabled for a survey
     */
    protected function isEnabledForSurvey($surveyId)
    {
        // Check global setting
        // Note: Use string '0' as default to match the settings definition
        $globalEnabled = $this->get('enabled', null, null, '0');
        $this->debugLog("Global enabled setting: " . var_export($globalEnabled, true));

        // String '0' and integer 0 are both falsy when checked with !
        if (!$globalEnabled || $globalEnabled === '0') {
            $this->debugLog("Global setting is disabled");
            return false;
        }

        // Check survey-specific setting
        $surveyEnabled = $this->get('survey_enabled', 'Survey', $surveyId, '0');
        $this->debugLog("Survey {$surveyId} enabled setting: " . var_export($surveyEnabled, true));

        // Handle case where duplicate records exist (returns array)
        // Use reset() to get the first value, consistent with how findByAttributes works in setGeneric
        if (is_array($surveyEnabled)) {
            $surveyEnabled = reset($surveyEnabled);
            $this->debugLog("Multiple values found, using first: " . var_export($surveyEnabled, true));
        }

        // Return true only if explicitly set to '1' (enabled)
        return $surveyEnabled === '1' || $surveyEnabled === 1;
    }

    /**
     * Get OAuth2 access token from SuiteCRM. The API client is the one place that asks SuiteCRM for a token: a sync,
     * the connection test and the status check all go through it.
     */
    protected function getAccessToken()
    {
        return $this->getApiClient()->getAccessToken();
    }

    /**
     * Check Status's first row: whether the plugin's link is switched on ("Enable SuiteCRM Integration"). With it off,
     * no survey sends anything. LimeSurvey answers the plugin's addresses only while the plugin itself is active, so
     * an answer means the plugin is on.
     *
     * @return array The row: 'status' (ok or error) and 'message'
     */
    protected function checkPluginOn(): array
    {
        $enabled = $this->get('enabled', null, null, '0');
        if ($enabled === '1' || $enabled === 1) {
            return ['status' => 'ok', 'message' => 'The plugin is on, and its link to SuiteCRM is enabled.'];
        }
        return [
            'status' => 'error',
            'message' => "The plugin's link to SuiteCRM is disabled, so no survey sends anything. Set Enable SuiteCRM Integration below to Enabled and save."
        ];
    }

    /**
     * Check Status's second row: whether SuiteCRM's address answers. A redirect is not followed: the check is whether
     * this address answers, and the plugin never follows one with the client's secret either. A 301 or 302 still
     * counts as an answer.
     *
     * @return array The row: 'status' (ok, warning or error) and 'message'
     */
    protected function checkSuiteCRMUrl(): array
    {
        $suitecrmUrl = (string) $this->get('suitecrm_url');
        if ($suitecrmUrl === '') {
            return ['status' => 'error', 'message' => "SuiteCRM's address is not set. Enter it in SuiteCRM URL below and save."];
        }
        try {
            $ch = curl_init(rtrim($suitecrmUrl, '/') . '/');
            curl_setopt_array($ch, [
                CURLOPT_RETURNTRANSFER => true,
                CURLOPT_TIMEOUT => self::SIGN_IN_CHECK_TIMEOUT,
                CURLOPT_FOLLOWLOCATION => false,
                CURLOPT_NOBODY => true  // HEAD request
            ]);
            curl_exec($ch);
            $httpCode = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
            $error = curl_error($ch);
            curl_close($ch);
        } catch (\Throwable $e) {
            return ['status' => 'error', 'message' => "SuiteCRM's address could not be tried (" . get_class($e) . "). Check SuiteCRM URL below."];
        }

        if ($error) {
            return [
                'status' => 'error',
                'message' => "SuiteCRM's address does not answer ({$error}). Check SuiteCRM URL below, and that SuiteCRM is running."
            ];
        }
        if ($httpCode >= 200 && $httpCode < 400) {
            return ['status' => 'ok', 'message' => "SuiteCRM's address answers (HTTP {$httpCode})."];
        }
        return [
            'status' => 'warning',
            'message' => "SuiteCRM's address answers with HTTP {$httpCode}. Check SuiteCRM URL below, then check again in a few minutes."
        ];
    }

    /**
     * Check Status's third row: the sign-in with the link's client, a token request made the way a sync makes it
     * (SuiteCRMApiClient), with a short timeout so that the status page doesn't hang. It is tried only when SuiteCRM's
     * address answered and the link's client ID and secret are set: before that it would only fail for a reason an
     * earlier row already gives. The row names SuiteCRM's HTTP code and what to do. The token, the client secret and
     * SuiteCRM's answer never reach it, or a log, and the token is signed out at the request's end.
     *
     * @param array $status The rows of the status check so far
     * @return array The sign-in's row: 'status' (ok, error or skipped) and 'message'
     */
    protected function checkSignIn(array $status): array
    {
        if (($status['suitecrm_http']['status'] ?? '') !== 'ok') {
            return [
                'status' => 'skipped',
                'message' => 'Not tried, because a check above did not pass.'
            ];
        }
        if (!$this->linkClientIsSet()) {
            return [
                'status' => 'error',
                'message' => "The link's client ID or secret is not set, so every sync fails. Enter both below and save. In a Customer Kit, ask Clouve support to restart LimeSurvey: its start sets both."
            ];
        }

        $timeout = self::SIGN_IN_CHECK_TIMEOUT;
        try {
            $result = $this->getApiClient()->trySignIn($timeout);
        } catch (\Throwable $e) {
            return ['status' => 'error', 'message' => 'The sign-in to SuiteCRM could not be tried.'];
        }

        $code = (int) $result['http_code'];
        if ($result['signed_in']) {
            return ['status' => 'ok', 'message' => "SuiteCRM accepted the sign-in that a sync makes (HTTP {$code})"];
        }
        if ($result['timed_out']) {
            $message = "SuiteCRM did not answer the sign-in within {$timeout} seconds, so syncs fail now. Check again in a few minutes. If it stays like this, look at SuiteCRM.";
        } elseif ($code === 0) {
            $message = "SuiteCRM's sign-in address (Api/access_token) could not be reached, so syncs fail now.";
        } elseif ($code >= 300 && $code < 400) {
            $message = "SuiteCRM answered the sign-in with a redirect (HTTP {$code}), which the plugin does not follow. Set SuiteCRM's own address in the settings below.";
        } elseif ($code === 400 || $code === 401) {
            // SuiteCRM answers a secret that isn't the client's, or a grant type that isn't, with league/oauth2-server's
            // invalid_client: 401.
            $message = "SuiteCRM refused the link's client ID or secret (HTTP {$code}), so every sync fails. Enter the ID and secret of the client SuiteCRM keeps for this link below and save. "
                . 'In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey: their starts set the client and its secret again.';
        } elseif ($result['client_missing']) {
            $message = "SuiteCRM doesn't have the link's client (HTTP {$code}), so every sync fails. Enter the ID and secret of a client that SuiteCRM has below and save. "
                . 'In a Customer Kit, ask Clouve support to restart SuiteCRM and then LimeSurvey: their starts set the client and its secret again.';
        } elseif ($code === 500 && $result['not_authorized'] && (string) $this->get('oauth_cc_client_id') !== SuiteCRMApiClient::LINK_CLIENT_ID) {
            // A client SuiteCRM's admin made by hand (a LimeSurvey linked to a SuiteCRM outside a Customer Kit): no
            // start of SuiteCRM looks after its user, so that admin makes the user active again.
            $message = "SuiteCRM says the user of the link's client is off (HTTP 500), so every sync fails. SuiteCRM's admin makes that user active again: "
                . 'in SuiteCRM, Admin, then User Management. Then press Check Status again.';
        } elseif ($code === 500 && $result['not_authorized']) {
            // SuiteCRM 8.10 refuses a token for a client whose user is not active, or is gone, with "Not Authorized"
            // (Api/V8/OAuth2/Repository/AccessTokenRepository.php), and so with 500. SuiteCRM's start turns the link's
            // user off when it could not set the link up (link-setup.php), so the row never says to turn it on by
            // hand: that would give the link a live user without the hooks that hold it to creating records.
            $message = "SuiteCRM says the link's user is off (HTTP 500), so every sync fails. SuiteCRM's start turns that user off when it could not set the link up, "
                . 'and turns it on again once a start sets the link up. Ask Clouve support to restart SuiteCRM, then press Check Status again. If the user stays off, '
                . 'support finds the reason in SuiteCRM\'s log, in the line that starts with "[suitecrm] WARNING: the Customer Kit\'s link was not set up:".';
        } elseif ($code === 500) {
            $message = "SuiteCRM's sign-in failed with an error of its own (HTTP 500), so syncs fail now. Check again in a few minutes. If it stays like this, look at SuiteCRM's log.";
        } elseif ($code === 503) {
            $message = 'SuiteCRM is not taking sign-ins (HTTP 503), so syncs fail now. It answers 503 while it installs or upgrades. Check again in a few minutes.';
        } elseif ($code === 200) {
            $message = 'SuiteCRM answered the sign-in without a token (HTTP 200), so syncs fail.';
        } else {
            $message = "SuiteCRM's sign-in failed (HTTP {$code}), so syncs fail now. Check again in a few minutes. If it stays like this, look at SuiteCRM.";
        }

        return ['status' => 'error', 'message' => $message];
    }

    /**
     * Check Status's fourth row: whether SuiteCRM gives the field lists of Leads and Cases to the link, each read
     * fresh, with the sign-in's timeout per request. The editor's field lists and every sync's check of a mapping
     * need them. Tried only when the sign-in worked.
     *
     * @param array $status The rows of the status check so far
     * @return array The row: 'status' (ok, error or skipped) and 'message'
     */
    protected function checkFieldLists(array $status): array
    {
        if (($status['suitecrm_signin']['status'] ?? '') !== 'ok') {
            return [
                'status' => 'skipped',
                'message' => 'Not tried, because a check above did not pass.'
            ];
        }

        $timeout = self::SIGN_IN_CHECK_TIMEOUT;
        $counts = [];
        $failed = [];
        foreach (self::SUPPORTED_MODULES as $module) {
            try {
                $result = $this->getApiClient()->tryModuleFields($module, $timeout);
            } catch (\Throwable $e) {
                $result = ['read' => false, 'http_code' => 0, 'timed_out' => false, 'fields' => 0];
            }
            if ($result['read']) {
                $counts[] = "{$module} ({$result['fields']} fields)";
            } elseif ($result['timed_out']) {
                $failed[] = "{$module} (no answer within {$timeout} seconds)";
            } else {
                $failed[] = "{$module} (HTTP {$result['http_code']})";
            }
        }

        if ($failed === []) {
            return ['status' => 'ok', 'message' => 'SuiteCRM gave the field lists of ' . implode(' and ', $counts) . '.'];
        }
        return [
            'status' => 'error',
            'message' => 'SuiteCRM did not give these field lists: ' . implode(', ', $failed) . ". Mappings to them can't be checked, "
                . "and their records may fail. Check again in a few minutes. If it stays like this, look at SuiteCRM's log."
        ];
    }

    /**
     * Check Status's last row (D503-151): the encrypted questions that have a mapping, which a sync skips. It never
     * changes whether the link is ready.
     *
     * @return array The row: 'status' (ok or warning), 'message' and 'question_ids'
     */
    protected function checkEncryptedQuestions(): array
    {
        try {
            $questions = $this->encryptedMappedQuestions();
        } catch (\Throwable $e) {
            return [
                'status' => 'warning',
                'message' => 'The encrypted questions could not be listed (' . get_class($e) . ').',
                'question_ids' => []
            ];
        }
        if ($questions === []) {
            return ['status' => 'ok', 'message' => 'No mapped question is encrypted.', 'question_ids' => []];
        }
        $named = [];
        foreach ($questions as $questionId => [$code, $surveyId]) {
            $named[] = "{$questionId} ({$code}, survey {$surveyId})";
        }
        return [
            'status' => 'warning',
            'message' => 'These questions are encrypted, so their mapped answers are not sent: ' . implode(', ', $named)
                . '. Their answers stay in LimeSurvey. Remove these mappings in the question editor.',
            'question_ids' => array_keys($questions)
        ];
    }

    /**
     * Log a message
     *
     * In console mode, logging is done only to debugLog (file) to avoid
     * interfering with console command output (e.g., survey imports).
     */
    public function log($message, $level = 'info')
    {
        // Only log if debug mode is enabled or level is error
        if (!$this->isDebugEnabled() && $level !== 'error') {
            return;
        }

        $prefix = '[SuiteCRM Integration] ';

        // In console mode, only log to file to avoid corrupting console output
        if ($this->isConsoleMode()) {
            $this->debugLog("[$level] $message");
            return;
        }

        if ($level !== 'error' && class_exists('Yii', false)) {
            switch ($level) {
                case 'error':
                    Yii::log($prefix . $message, 'error', 'application.plugins.SuiteCRMIntegration');
                    break;
                case 'warning':
                    Yii::log($prefix . $message, 'warning', 'application.plugins.SuiteCRMIntegration');
                    break;
                case 'debug':
                    Yii::log($prefix . $message, 'trace', 'application.plugins.SuiteCRMIntegration');
                    break;
                default:
                    Yii::log($prefix . $message, 'info', 'application.plugins.SuiteCRMIntegration');
            }
        } else {
            // Errors go to the web server's error log. Callers pass ids and SuiteCRM connection errors, never answers.
            error_log($prefix . "[$level] " . $message);
        }
    }

    /**
     * Add custom question attributes for CRM field mapping
     *
     * This adds a multi-mapping interface where each question can be mapped to
     * multiple SuiteCRM fields (one-to-many mapping support).
     *
     * The attribute is registered whatever the survey's own setting says. LimeSurvey deletes a question's
     * attributes that are not registered when the question is saved, so leaving it out for a survey whose link is
     * off would delete the question's mapping. The editor's script hides the "SuiteCRM Integration" section while
     * the link is off (actionGetAllFields tells it), and the field stays in the form.
     */
    public function newQuestionAttributes()
    {
        $this->debugLog("newQuestionAttributes() called");
        $event = $this->getEvent();

        // Build module options
        $moduleOptions = ['' => '-- Select Module --'];
        foreach (self::SUPPORTED_MODULES as $module) {
            $moduleOptions[$module] = $module;
        }

        // The field lists are loaded by the question editor itself, over AJAX (actionGetAllFields). This method runs
        // on every survey page and for every console command, so it must not call SuiteCRM: with SuiteCRM down, each
        // page would wait for the connection to time out.

        // Build transform rule options
        $transformer = $this->getDataTransformer();
        $transformOptions = ['' => 'None (use value as-is)'];
        foreach ($transformer->getTransformRules() as $ruleKey => $ruleLabel) {
            if ($ruleKey !== 'none') {
                $transformOptions[$ruleKey] = $ruleLabel;
            }
        }

        // All LimeSurvey question type codes - required because the attribute filter
        // checks for specific question types (can't use null for "all types")
        $allQuestionTypes = '15ABCDEFGHIKLMNOPQRSTUXXY!|*:;';

        $questionAttributes = [
            // Hidden JSON storage for all mappings (managed entirely by JavaScript UI)
            'suitecrm_mappings_json' => [
                'types'     => $allQuestionTypes,
                'category'  => 'SuiteCRM Integration',
                'inputtype' => 'text',
                'default'   => '[]',
                'caption'   => 'CRM Field Mappings',
                'help'      => 'Configure which SuiteCRM fields this question should populate. Click the + button to add mappings.',
                'readonly'  => false,
            ],
        ];

        $this->debugLog("newQuestionAttributes() appending " . count($questionAttributes) . " attributes with types: " . $allQuestionTypes);
        $event->append('questionAttributes', $questionAttributes);

        // Register the question editor JavaScript when in the question editor
        $this->registerQuestionEditorAssets();
    }

    /**
     * Register JavaScript and CSS assets for the question editor
     */
    protected function registerQuestionEditorAssets()
    {
        // Only for a signed-in person. newQuestionAttributes also runs on public survey pages and in console commands,
        // and the script calls this plugin's endpoints, which answer 401 to anyone not signed in: a respondent's page
        // would send those calls for nothing.
        $app = Yii::app();
        if (!$app->hasComponent('clientScript') || !$app->hasComponent('user') || $app->user->getIsGuest()) {
            return;
        }

        try {
            $assetsPath = dirname(__FILE__) . '/assets';
            if (!is_dir($assetsPath)) {
                $this->debugLog("Assets directory not found: " . $assetsPath);
                return;
            }

            // LimeSurvey names the published copy after the folder's date and LimeSurvey's version, and keeps a copy
            // that is there. A new image can bring a changed script in a folder of the same date, and browsers would
            // go on getting the old one. So a published script that differs from the plugin's own is copied again.
            $assetManager = Yii::app()->assetManager;
            $published = $assetManager->getPublishedPath($assetsPath);
            $stale = $published !== false && is_file($published . '/question-editor.js')
                && md5_file($published . '/question-editor.js') !== md5_file($assetsPath . '/question-editor.js');
            $assetsUrl = $assetManager->publish($assetsPath, false, -1, $stale ? true : null);

            // Register CSS first
            if (file_exists($assetsPath . '/question-editor.css')) {
                Yii::app()->clientScript->registerCssFile($assetsUrl . '/question-editor.css');
            }

            // Register JavaScript
            if (file_exists($assetsPath . '/question-editor.js')) {
                Yii::app()->clientScript->registerScriptFile(
                    $assetsUrl . '/question-editor.js',
                    CClientScript::POS_END
                );
            }

            $this->debugLog("Question editor assets registered from: " . $assetsUrl);
        } catch (Exception $e) {
            $this->debugLog("Failed to register question editor assets: " . $e->getMessage());
        }
    }

    /**
     * Check a question's mappings before LimeSurvey stores them (beforeQuestionAttributeSave).
     *
     * The question editor, the RemoteControl API and a question copy all store the attribute through this event. A
     * mapping that the plugin refuses (checkMappings()) is taken out of the value, and a value that is not a list
     * of mappings is stored as an empty list. LimeSurvey has checked the right to change the survey's content by
     * then. A survey import writes the attribute without this event, so a mapping is checked again when a response
     * is sent.
     */
    public function checkMappingsBeforeSave()
    {
        $model = $this->getEvent()->get('model');
        if (!is_object($model) || $model->attribute !== 'suitecrm_mappings_json') {
            return;
        }

        // The copy follows once LimeSurvey has committed the save, from what it committed.
        $this->noteMappingsCopy((int) $model->qid);

        $value = (string) $model->value;
        if ($value === '' || $value === '[]') {
            return;
        }

        $mappings = json_decode($value, true);
        [$accepted, $refused] = is_array($mappings) ? $this->checkMappings($mappings) : [[], 1];
        if ($refused === 0) {
            return;
        }

        $model->value = json_encode($accepted);
        $questionId = (int) $model->qid;
        $question = Question::model()->findByPk($questionId);
        $this->logRefusedMappings(array_fill(0, $refused, $questionId), $question ? $question->sid : 0);
    }

    /**
     * Notes a question whose mappings this request saves, and attaches copyNotedMappings() to the request's end once.
     */
    private function noteMappingsCopy(int $questionId): void
    {
        if ($questionId <= 0) {
            return;
        }
        $this->copyQuestionIds[$questionId] = true;
        if (!$this->copyHandlerAttached) {
            $this->copyHandlerAttached = true;
            Yii::app()->attachEventHandler('onEndRequest', [$this, 'copyNotedMappings']);
        }
    }

    /**
     * At the request's end: the plugin's table of mappings follows each noted question's committed attribute. A
     * question save ends through Yii::app()->end() or a redirect, which raise onEndRequest once, after LimeSurvey's
     * commit. With a transaction still open (a save that never committed) nothing is written, so the copy keeps
     * matching what is committed. A named lock keeps two requests from writing the table at once. A request that waits
     * 10 seconds for it writes nothing, sets the flag mappings_copy_stale and logs it; the next request that gets the
     * lock, or Check Status, then rebuilds the whole table (reconcileMappingsCopy()). A failure is logged by its class
     * and never reaches the editor.
     *
     * @param mixed $event Yii's event (unused)
     */
    public function copyNotedMappings($event = null): void
    {
        $questionIds = array_keys($this->copyQuestionIds);
        $this->copyQuestionIds = [];
        if (empty($questionIds)) {
            return;
        }
        try {
            $db = Yii::app()->db;
            if ($db->getCurrentTransaction() !== null) {
                $this->debugLog("A question save ended inside a transaction, so the table of mappings was left as it is");
                return;
            }
            $locked = (int) $db->createCommand('SELECT GET_LOCK(:name, 10)')->queryScalar([':name' => self::COPY_LOCK]);
            if ($locked !== 1) {
                $this->markMappingsCopyStale();
                $this->log("The plugin's table of mappings is out of date after a question save: another request held its lock for 10 seconds. The next question save or Check Status brings it up to date.", 'error');
                return;
            }
            try {
                if ($this->mappingsCopyIsStale()) {
                    // The rebuild reads every question, the noted ones too.
                    $this->reconcileMappingsCopy();
                    return;
                }
                $read = $db->createCommand(
                    "SELECT q.sid, qa.value FROM {{questions}} q
                     LEFT JOIN {{question_attributes}} qa ON qa.qid = q.qid AND qa.attribute = 'suitecrm_mappings_json'
                     WHERE q.qid = :qid
                     ORDER BY qa.qaid DESC"
                );
                foreach ($questionIds as $questionId) {
                    $row = $read->queryRow(true, [':qid' => $questionId]);
                    if ($row === false) {
                        // The question is gone: so are its rows.
                        $this->getDbSchema()->deleteMapping($questionId);
                        continue;
                    }
                    $this->storeQuestionMappings((int) $row['sid'], $questionId, (string) ($row['value'] ?? ''));
                }
            } finally {
                $db->createCommand('SELECT RELEASE_LOCK(:name)')->queryScalar([':name' => self::COPY_LOCK]);
            }
        } catch (\Throwable $e) {
            // The flag makes the next save or Check Status rebuild the table, as after a lock timeout. The line says
            // so only when the flag was stored.
            $line = "The plugin's table of mappings was not updated after a question save (" . get_class($e) . ")";
            try {
                $this->markMappingsCopyStale();
                $line .= ". The next question save or Check Status brings it up to date.";
            } catch (\Throwable $flagError) {
                // The database refused the flag too.
            }
            $this->log($line, 'error');
        }
    }

    /**
     * The flag that a question save found the table of mappings' lock held for 10 seconds and wrote nothing. It is a
     * row of the plugin's settings, written here with SQL of its own: LimeSurvey's set() looks the row up and then
     * inserts it, so two requests that set it at once could make two rows, and get() would then read an array. Every
     * write here sets all its rows, and a read counts any row that isn't 0, so a second row changes nothing.
     */
    private function markMappingsCopyStale(): void
    {
        $db = Yii::app()->db;
        $where = 'plugin_id = :plugin AND model IS NULL AND model_id IS NULL AND `key` = :key';
        $params = [':plugin' => $this->getId(), ':key' => self::COPY_STALE];
        $rows = (int) $db->createCommand("SELECT COUNT(*) FROM {{plugin_settings}} WHERE $where")->queryScalar($params);
        if ($rows > 0) {
            $db->createCommand("UPDATE {{plugin_settings}} SET value = '1' WHERE $where")->execute($params);
            return;
        }
        $db->createCommand()->insert('{{plugin_settings}}', [
            'plugin_id' => $this->getId(),
            'model' => null,
            'model_id' => null,
            'key' => self::COPY_STALE,
            'value' => '1',
        ]);
    }

    private function mappingsCopyIsStale(): bool
    {
        return (int) Yii::app()->db->createCommand(
            "SELECT COUNT(*) FROM {{plugin_settings}} WHERE plugin_id = :plugin AND model IS NULL AND model_id IS NULL
             AND `key` = :key AND value <> '0'"
        )->queryScalar([':plugin' => $this->getId(), ':key' => self::COPY_STALE]) > 0;
    }

    /**
     * Rebuilds the whole table of mappings from every question's committed attribute suitecrm_mappings_json, and
     * removes the rows of questions that have none any more. The caller holds the table's lock. The flag is cleared
     * first, so a request that times out during the rebuild sets it again and the next holder rebuilds once more: a
     * save committed after this read is never left out of the table for good.
     *
     * @throws Exception When the table can't be written
     */
    protected function reconcileMappingsCopy(): void
    {
        $db = Yii::app()->db;
        $db->createCommand(
            "UPDATE {{plugin_settings}} SET value = '0' WHERE plugin_id = :plugin AND model IS NULL AND model_id IS NULL
             AND `key` = :key"
        )->execute([':plugin' => $this->getId(), ':key' => self::COPY_STALE]);

        // From here a failure puts the flag back, so the next save or Check Status tries again.
        try {
            $rows = $db->createCommand(
                "SELECT q.qid, q.sid, qa.value FROM {{questions}} q
                 JOIN {{question_attributes}} qa ON qa.qid = q.qid AND qa.attribute = 'suitecrm_mappings_json'
                 WHERE q.parent_qid = 0
                 ORDER BY q.qid, qa.qaid DESC"
            )->queryAll();
            $seen = [];
            foreach ($rows as $row) {
                $questionId = (int) $row['qid'];
                if (isset($seen[$questionId])) {
                    // The newest attribute row is the one copyNotedMappings() reads too.
                    continue;
                }
                $seen[$questionId] = true;
                $this->storeQuestionMappings((int) $row['sid'], $questionId, (string) ($row['value'] ?? ''));
            }
            $schema = $this->getDbSchema();
            $table = $schema->getTableName('survey_crm_mappings');
            foreach ($db->createCommand("SELECT DISTINCT question_id FROM $table")->queryColumn() as $questionId) {
                if (!isset($seen[(int) $questionId])) {
                    $schema->deleteMapping((int) $questionId);
                }
            }
        } catch (\Throwable $e) {
            $this->markMappingsCopyStale();
            throw $e;
        }
        $this->log("The plugin's table of mappings was out of date and has been rebuilt from the questions' mappings.", 'error');
    }

    /**
     * Check Status's part: when the flag says a question save left the table out of date, it takes the lock (waiting
     * up to 10 seconds, as a save does) and rebuilds the table. Without the lock it leaves the flag for the next try.
     * A failure is logged by its class and never changes what Check Status answers.
     */
    protected function reconcileMappingsCopyIfStale(): void
    {
        try {
            $db = Yii::app()->db;
            if ($db->getCurrentTransaction() !== null || !$this->mappingsCopyIsStale()) {
                return;
            }
            if ((int) $db->createCommand('SELECT GET_LOCK(:name, 10)')->queryScalar([':name' => self::COPY_LOCK]) !== 1) {
                return;
            }
            try {
                if ($this->mappingsCopyIsStale()) {
                    $this->reconcileMappingsCopy();
                }
            } finally {
                $db->createCommand('SELECT RELEASE_LOCK(:name)')->queryScalar([':name' => self::COPY_LOCK]);
            }
        } catch (\Throwable $e) {
            $this->log("The plugin's table of mappings could not be rebuilt (" . get_class($e) . ")", 'error');
        }
    }

    /**
     * Writes one question's mappings, as its attribute suitecrm_mappings_json holds them, to the plugin's table of
     * mappings, in place of the rows the question had there. An empty value clears them. A mapping the plugin refuses
     * (checkMappings()) is left out. A value that is not a list of mappings changes nothing.
     *
     * @param int $surveyId Survey ID
     * @param int $questionId Question ID
     * @param string $mappingsJson The attribute's value
     * @return int|null How many rows the question has in the table now, or null when the value is not a list
     * @throws Exception When the table can't be written
     */
    protected function storeQuestionMappings(int $surveyId, int $questionId, string $mappingsJson): ?int
    {
        $schema = $this->getDbSchema();

        if ($mappingsJson === '' || $mappingsJson === '[]') {
            $schema->deleteMapping($questionId);
            return 0;
        }

        $mappings = json_decode($mappingsJson, true);
        if (json_last_error() !== JSON_ERROR_NONE || !is_array($mappings)) {
            return null;
        }

        // Convert to the format expected by saveMappings
        $mappingsToSave = [];
        foreach ($mappings as $mapping) {
            if (!isset($mapping['module']) || !isset($mapping['field'])) {
                continue;
            }
            $mappingsToSave[] = [
                'module' => $mapping['module'],
                'field' => $mapping['field'],
                'label' => $mapping['label'] ?? '',
                'type' => $mapping['type'] ?? 'varchar',
                'transformRule' => $mapping['transformRule'] ?? ''
            ];
        }

        // The same check as when the attribute is stored. A survey import stores it without that check.
        [$mappingsToSave] = $this->checkMappings($mappingsToSave);

        if (!$schema->saveMappings($surveyId, $questionId, $mappingsToSave)) {
            throw new Exception("The mappings of question {$questionId} could not be saved");
        }
        return count($mappingsToSave);
    }

    /**
     * Fills the plugin's table of mappings for one survey from its questions: each question that has the attribute
     * suitecrm_mappings_json gets the rows storeQuestionMappings() writes for it. A survey import stores the
     * attributes and writes nothing to the table, so the image's demo import runs this for the demo survey it has
     * just imported (installer/commands/ClouveCommand.php, "clouve mappings"). Each question's rows are replaced, so
     * a second run adds no row. No HTTP request reaches this method: it is not in $allowedPublicMethods. Nothing runs
     * it during a question save (see init()).
     *
     * @param int $surveyId Survey ID
     * @return array [the number of questions that have rows now, the number of rows]
     * @throws Exception When the table can't be written
     */
    public function storeSurveyMappings(int $surveyId): array
    {
        $questions = 0;
        $rows = 0;
        foreach (Question::model()->findAllByAttributes(['sid' => $surveyId, 'parent_qid' => 0], ['order' => 'qid']) as $question) {
            $attribute = QuestionAttribute::model()->findByAttributes([
                'qid' => $question->qid,
                'attribute' => 'suitecrm_mappings_json'
            ]);
            if ($attribute === null) {
                continue;
            }
            $saved = $this->storeQuestionMappings($surveyId, (int) $question->qid, (string) $attribute->value);
            if ($saved > 0) {
                $questions++;
                $rows += $saved;
            }
        }
        return [$questions, $rows];
    }

    /**
     * Handle direct AJAX requests
     */
    public function newDirectRequest()
    {
        $event = $this->getEvent();

        if ($event->get('target') !== 'SuiteCRMIntegration') {
            return;
        }

        $request = Yii::app()->request;
        $function = (string) $request->getParam('function', '');

        // Verify the function is allowed
        if (!in_array($function, $this->allowedPublicMethods, true)) {
            $this->sendJsonResponse(['error' => 'Invalid function'], 400);
            return;
        }

        // Verify who is asking. Without this, anyone on the internet could read a survey's sync log (which holds
        // answers), see SuiteCRM's host names or make the plugin sign in to SuiteCRM.
        $denied = $this->denyDirectRequest($function);
        if ($denied !== null) {
            $this->sendJsonResponse(['error' => $denied[1]], $denied[0]);
            return;
        }

        // An endpoint that changes something takes POST only. LimeSurvey refuses a POST without its CSRF token, so
        // a link or a page of another site can't make a signed-in admin's browser call it.
        if (in_array($function, self::POST_ONLY_METHODS, true) && !$request->isPostRequest) {
            header('Allow: POST');
            $this->sendJsonResponse(['error' => 'Use POST, with the CSRF token'], 405);
            return;
        }

        // Call the appropriate method
        $methodName = $function;
        if (method_exists($this, $methodName)) {
            $this->$methodName();
        } else {
            $this->sendJsonResponse(['error' => 'Method not found'], 404);
        }
    }

    /**
     * Who may call an AJAX endpoint.
     *
     * Every endpoint needs a signed-in LimeSurvey admin user. On top of that:
     * - the sync log of a survey needs the right to read that survey's settings and its responses (the log holds
     *   what was sent to SuiteCRM, which is answers);
     * - reading a question's mappings needs the right to read its survey's settings. No endpoint saves them: LimeSurvey's
     *   own question save does;
     * - the lists the question editor loads (modules, fields, transformation rules) need either the global settings
     *   right or the right to read the settings or the content of the survey named in surveyId;
     * - everything about the connection (status, test, cache) needs the global right to update settings, as the
     *   settings page does. A superadmin has every right.
     *
     * @param string $function The endpoint's method name
     * @return array|null null when the caller may go on, or [HTTP status, message]
     */
    protected function denyDirectRequest(string $function): ?array
    {
        $user = Yii::app()->user;
        if ($user === null || $user->isGuest) {
            return [401, 'Sign in to LimeSurvey as an admin to use this'];
        }
        $forbidden = [403, 'Your account may not do this'];
        $request = Yii::app()->request;
        $permission = Permission::model();
        $surveyId = (int) $request->getParam('surveyId', 0);
        $mayReadSurvey = static function (int $sid) use ($permission): bool {
            return $sid > 0 && $permission->hasSurveyPermission($sid, 'surveysettings', 'read');
        };

        switch ($function) {
            case 'actionGetSyncLogs':
                return ($mayReadSurvey($surveyId) && $permission->hasSurveyPermission($surveyId, 'responses', 'read'))
                    ? null : $forbidden;

            case 'actionGetMappings':
                $question = Question::model()->findByPk((int) $request->getParam('questionId', 0));
                return $question !== null && $mayReadSurvey((int) $question->sid) ? null : $forbidden;

            case 'actionGetModules':
            case 'actionGetFields':
            case 'actionGetAllFields':
            case 'actionGetTransformRules':
                if ($permission->hasGlobalPermission('settings', 'read')) {
                    return null;
                }
                return ($mayReadSurvey($surveyId)
                    || ($surveyId > 0 && $permission->hasSurveyPermission($surveyId, 'surveycontent', 'read')))
                    ? null : $forbidden;

            default:
                // actionCheckStatus, actionTestConnection, actionRefreshCache and anything added later
                return $permission->hasGlobalPermission('settings', 'update') ? null : $forbidden;
        }
    }

    /**
     * AJAX: Get available CRM modules
     */
    public function actionGetModules()
    {
        $modules = [];
        foreach (self::SUPPORTED_MODULES as $module) {
            $modules[] = [
                'name' => $module,
                'label' => $module
            ];
        }

        $this->sendJsonResponse(['modules' => $modules]);
    }

    /**
     * AJAX: Get fields for a module
     */
    public function actionGetFields()
    {
        $request = Yii::app()->request;
        $module = $request->getParam('module', '');

        if (empty($module) || !in_array($module, self::SUPPORTED_MODULES)) {
            $this->sendJsonResponse(['error' => 'Invalid module'], 400);
            return;
        }

        try {
            $fields = $this->getFieldsForCaller($module);

            $this->sendJsonResponse([
                'module' => $module,
                'fields' => $fields,
                'count' => count($fields)
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse(['error' => $e->getMessage()], 500);
        }
    }

    /**
     * AJAX: Get all fields for all supported modules (for populating field dropdowns)
     */
    public function actionGetAllFields()
    {
        try {
            $allFields = [];

            foreach (self::SUPPORTED_MODULES as $module) {
                try {
                    $fields = $this->getFieldsForCaller($module);
                    if (!empty($fields)) {
                        $allFields[$module] = $fields;
                    }
                } catch (Exception $e) {
                    $this->debugLog("Error loading fields for {$module}: " . $e->getMessage());
                }
            }

            // The editor's script hides its section while the survey's link is off.
            $surveyId = (int) Yii::app()->request->getParam('surveyId', 0);

            $this->sendJsonResponse([
                'fields' => $allFields,
                'modules' => array_keys($allFields),
                'surveyEnabled' => $surveyId > 0 ? $this->isEnabledForSurvey($surveyId) : null
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse(['error' => $e->getMessage()], 500);
        }
    }

    /**
     * AJAX: Test connection to SuiteCRM
     */
    public function actionTestConnection()
    {
        try {
            $apiClient = $this->getApiClient();
            $result = $apiClient->testConnection();

            $this->sendJsonResponse($result);
        } catch (Exception $e) {
            $this->sendJsonResponse([
                'success' => false,
                'error' => $e->getMessage()
            ], 500);
        }
    }

    /**
     * AJAX: Refresh field cache
     */
    public function actionRefreshCache()
    {
        try {
            $cacheManager = $this->getCacheManager();
            $status = $cacheManager->refreshAllCaches(self::SUPPORTED_MODULES);

            $this->sendJsonResponse([
                'success' => true,
                'status' => $status
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse([
                'success' => false,
                'error' => $e->getMessage()
            ], 500);
        }
    }

    /**
     * AJAX: Get sync logs for a survey
     */
    public function actionGetSyncLogs()
    {
        $request = Yii::app()->request;
        $surveyId = (int)$request->getParam('surveyId', 0);
        $limit = (int)$request->getParam('limit', 50);
        $offset = (int)$request->getParam('offset', 0);
        $status = $request->getParam('status', null);

        if ($surveyId <= 0) {
            $this->sendJsonResponse(['error' => 'Invalid survey ID'], 400);
            return;
        }

        try {
            $schema = $this->getDbSchema();
            $logs = $schema->getSyncLogs($surveyId, $limit, $offset, $status);
            $stats = $schema->getSyncStats($surveyId);

            $this->sendJsonResponse([
                'logs' => $logs,
                'stats' => $stats,
                'pagination' => [
                    'limit' => $limit,
                    'offset' => $offset
                ]
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse(['error' => $e->getMessage()], 500);
        }
    }

    /**
     * AJAX: Get field mappings for a question (supports one-to-many)
     */
    public function actionGetMappings()
    {
        $request = Yii::app()->request;
        $questionId = (int)$request->getParam('questionId', 0);

        if ($questionId <= 0) {
            $this->sendJsonResponse(['error' => 'Invalid question ID'], 400);
            return;
        }

        try {
            $schema = $this->getDbSchema();
            $mappings = $schema->getMappings($questionId);

            $this->sendJsonResponse([
                'questionId' => $questionId,
                'mappings' => $mappings,
                'count' => count($mappings)
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse(['error' => $e->getMessage()], 500);
        }
    }

    /**
     * AJAX: Get available transformation rules
     */
    public function actionGetTransformRules()
    {
        try {
            $transformer = $this->getDataTransformer();
            $rules = $transformer->getTransformRules();

            $this->sendJsonResponse([
                'rules' => $rules
            ]);
        } catch (Exception $e) {
            $this->sendJsonResponse(['error' => $e->getMessage()], 500);
        }
    }

    /**
     * AJAX: Check Status, the link's rows (design-kit section 3):
     * - plugin_on: the plugin's link is enabled (checkPluginOn());
     * - suitecrm_http: SuiteCRM's address answers (checkSuiteCRMUrl());
     * - suitecrm_signin: the sign-in with the link's client works (checkSignIn());
     * - field_lists: SuiteCRM gives Leads' and Cases' field lists (checkFieldLists());
     * - encrypted_questions: the mapped questions that are encrypted, which a sync skips (checkEncryptedQuestions()).
     * The overall answer is "ready" when the first four are ok. Each request to SuiteCRM may take 10 seconds, a row is
     * skipped when one it needs did not pass, and the tokens it gets are signed out at the request's end. No token,
     * secret or password is in the answer. It also brings the plugin's table of mappings up to date when a question
     * save left it out of date.
     */
    public function actionCheckStatus()
    {
        $this->reconcileMappingsCopyIfStale();
        $this->sendJsonResponse($this->linkStatus());
    }

    /**
     * Check Status's rows and its overall answer, as actionCheckStatus() sends them: timestamp, plugin_on,
     * suitecrm_http, suitecrm_signin, field_lists, encrypted_questions (with question_ids) and overall (ready, error or
     * pending). The AI Assistant's limesurvey skill (crm-link.sh status) reads them through this method. The tokens the
     * checks get stay with this plugin's API client: the caller ends with signOutOfSuiteCRM(), which a web request's
     * end runs by itself. No token, secret or password is in the answer.
     *
     * @return array The status
     */
    public function linkStatus(): array
    {
        $status = [
            'timestamp' => date('Y-m-d H:i:s'),
            'plugin_on' => $this->checkPluginOn(),
            'suitecrm_http' => $this->checkSuiteCRMUrl(),
        ];
        $status['suitecrm_signin'] = $this->checkSignIn($status);
        $status['field_lists'] = $this->checkFieldLists($status);
        $status['encrypted_questions'] = $this->checkEncryptedQuestions();

        $hasErrors = false;
        $allOk = true;
        foreach (['plugin_on', 'suitecrm_http', 'suitecrm_signin', 'field_lists'] as $check) {
            if ($status[$check]['status'] === 'error') {
                $hasErrors = true;
                $allOk = false;
            } elseif ($status[$check]['status'] !== 'ok') {
                $allOk = false;
            }
        }
        $status['overall'] = $allOk ? 'ready' : ($hasErrors ? 'error' : 'pending');

        return $status;
    }

    /**
     * Send JSON response and exit
     *
     * @param array $data Response data
     * @param int $statusCode HTTP status code
     */
    private function sendJsonResponse(array $data, int $statusCode = 200)
    {
        header('Content-Type: application/json');
        http_response_code($statusCode);
        echo json_encode($data);
        Yii::app()->end();
    }
}
