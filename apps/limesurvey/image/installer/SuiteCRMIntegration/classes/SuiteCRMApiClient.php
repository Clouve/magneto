<?php

/**
 * SuiteCRM REST API v8 Client
 *
 * Signs in to SuiteCRM's V8 API with an OAuth2 client of the grant type client_credentials (the link's own client,
 * which SuiteCRM keeps for one user of its own), and talks to that API. It never holds a SuiteCRM password.
 *
 * @author Clouve
 * @version 3.0.0
 */
class SuiteCRMApiClient
{
    /**
     * The id of the Customer Kit link's OAuth2 client. SuiteCRM's image makes the client with this id
     * (apps/suitecrm/image/installer/link-setup.php), and LimeSurvey's start stores it as the plugin's
     * oauth_cc_client_id (installer/commands/ClouveCommand.php).
     */
    public const LINK_CLIENT_ID = '789aa2c1-b3d0-4e01-8c99-ddac7afa01c9';

    /** Seconds the sign-out of one token may take. */
    private const SIGN_OUT_TIMEOUT = 3;

    /** @var string SuiteCRM base URL */
    private $baseUrl;

    /** @var string OAuth2 client ID */
    private $clientId;

    /** @var string OAuth2 client secret */
    private $clientSecret;

    /** @var string|null Cached access token */
    private $accessToken = null;

    /** @var int Token expiration timestamp */
    private $tokenExpires = 0;

    /** @var string[] Every token SuiteCRM gave this client and signOut() has not signed out yet */
    private $issuedTokens = [];

    /** @var bool Debug mode */
    private $debugMode = false;

    /** @var string Log file path */
    private $logFile = null;

    /** @var int Seconds a request to SuiteCRM may take */
    private $timeout = 30;

    /** @var int The HTTP code of SuiteCRM's last answer, 0 when it did not answer */
    private $lastHttpCode = 0;

    /** @var int curl's error number for the last request, 0 when there was none */
    private $lastCurlErrno = 0;

    /** @var bool Whether SuiteCRM's last refusal said "Not Authorized": the client's user is not active, or gone */
    private $lastNotAuthorized = false;

    /** @var bool Whether SuiteCRM's last answer said it has no client with the ID it was sent */
    private $lastClientMissing = false;

    /**
     * The SuiteCRM modules this plugin reads field lists of and creates records in. The list is the code's own:
     * no setting and no mapping adds to it. A mapping is written by whoever may edit a survey, so a module that is not
     * here is never asked for and never written to, whatever the client's user may do in SuiteCRM.
     */
    public const ALLOWED_MODULES = ['Leads', 'Cases'];

    /**
     * Whether a module is one the plugin writes to.
     *
     * @param mixed $moduleName
     * @return bool
     */
    public static function isAllowedModule($moduleName): bool
    {
        return is_string($moduleName) && in_array($moduleName, self::ALLOWED_MODULES, true);
    }

    /**
     * Whether a value has the form of a SuiteCRM field name: letters, digits and underscores.
     *
     * @param mixed $fieldName
     * @return bool
     */
    public static function isFieldName($fieldName): bool
    {
        return is_string($fieldName) && preg_match('/^[A-Za-z0-9_]+$/D', $fieldName) === 1;
    }

    /**
     * Constructor
     *
     * @param array $config Configuration array with keys: baseUrl, clientId, clientSecret, debugMode, logFile
     */
    public function __construct(array $config)
    {
        $this->baseUrl = rtrim($config['baseUrl'] ?? '', '/');
        $this->clientId = (string) ($config['clientId'] ?? '');
        $this->clientSecret = (string) ($config['clientSecret'] ?? '');
        $this->debugMode = $config['debugMode'] ?? false;
        // The plugin names a file in LimeSurvey's runtime folder. Without one, nothing is logged.
        $this->logFile = $config['logFile'] ?? null;
    }

    /**
     * Set debug mode
     * 
     * @param bool $enabled
     * @return self
     */
    public function setDebugMode(bool $enabled): self
    {
        $this->debugMode = $enabled;
        return $this;
    }

    /**
     * Log debug message
     * 
     * @param string $message
     */
    private function log(string $message): void
    {
        // Callers pass URLs, counts and status codes. They never pass a record's fields or SuiteCRM's answer.
        if ($this->debugMode && $this->logFile) {
            $timestamp = date('Y-m-d H:i:s');
            @file_put_contents($this->logFile, "[{$timestamp}] [API] {$message}\n", FILE_APPEND | LOCK_EX);
        }
    }

    /**
     * Get OAuth2 access token: the client_credentials grant with the client's id and secret. SuiteCRM gives the token
     * the client's own user. Every token it gives is kept until signOut() signs it out.
     *
     * @return string Access token
     * @throws Exception If authentication fails
     */
    public function getAccessToken(): string
    {
        // Return cached token if still valid
        if ($this->accessToken && time() < $this->tokenExpires - 60) {
            return $this->accessToken;
        }

        $url = $this->baseUrl . '/Api/access_token';
        $this->log("Requesting access token from: {$url}");

        $data = [
            'grant_type' => 'client_credentials',
            'client_id' => $this->clientId,
            'client_secret' => $this->clientSecret
        ];

        $response = $this->httpRequest($url, 'POST', $data, [
            'Content-Type: application/x-www-form-urlencoded'
        ], false);

        if (!isset($response['access_token']) || !is_string($response['access_token']) || $response['access_token'] === '') {
            $this->log("Authentication failed: " . (is_string($response['error'] ?? null) ? $response['error'] : 'no access token in the answer'));
            throw new Exception("OAuth2 authentication failed: " . ($response['error_description'] ?? 'Unknown error'));
        }

        $this->accessToken = $response['access_token'];
        // Kept for the sign-out before anything else can fail.
        $this->issuedTokens[] = $this->accessToken;
        $expiresIn = (int) ($response['expires_in'] ?? 3600);
        $this->tokenExpires = time() + $expiresIn;

        $this->log("Access token obtained, expires in {$expiresIn} seconds");

        return $this->accessToken;
    }

    /**
     * Signs in to SuiteCRM the way a sync does (getAccessToken()), for the plugin's status check. It always asks for
     * a new token, and the request may take at most $timeout seconds. The token is kept for signOut() and is not used
     * for anything else. The answer holds only the HTTP code, whether the request ran out of time and whether
     * SuiteCRM's refusal said "Not Authorized", never the token or anything else SuiteCRM sent.
     *
     * @param int $timeout Seconds the request may take
     * @return array ['signed_in' => bool, 'http_code' => int (0 when SuiteCRM did not answer), 'timed_out' => bool,
     *               'not_authorized' => bool, 'client_missing' => bool]
     */
    public function trySignIn(int $timeout): array
    {
        $savedTimeout = $this->timeout;
        $this->timeout = $timeout;
        $this->accessToken = null;
        $this->tokenExpires = 0;
        $this->lastHttpCode = 0;
        $this->lastCurlErrno = 0;
        $this->lastNotAuthorized = false;
        $this->lastClientMissing = false;
        try {
            // getAccessToken() keeps the token in $issuedTokens, so signOut() signs it out though it is dropped here.
            $this->getAccessToken();
            $signedIn = true;
        } catch (\Throwable $e) {
            // The message can hold SuiteCRM's own words. The caller gets the HTTP code instead.
            $signedIn = false;
        } finally {
            $this->timeout = $savedTimeout;
            $this->accessToken = null;
            $this->tokenExpires = 0;
        }

        return [
            'signed_in' => $signedIn,
            'http_code' => $this->lastHttpCode,
            'timed_out' => $this->lastCurlErrno === CURLE_OPERATION_TIMEDOUT,
            'not_authorized' => !$signedIn && $this->lastNotAuthorized,
            'client_missing' => !$signedIn && $this->lastClientMissing
        ];
    }

    /**
     * Reads one module's field list from SuiteCRM, for the plugin's status check: each request may take at most
     * $timeout seconds. The answer holds the HTTP code, whether a request ran out of time and how many fields came,
     * never SuiteCRM's own words.
     *
     * @param string $moduleName One of ALLOWED_MODULES
     * @param int $timeout Seconds each request may take
     * @return array ['read' => bool, 'http_code' => int (0 when SuiteCRM did not answer), 'timed_out' => bool,
     *               'fields' => int]
     */
    public function tryModuleFields(string $moduleName, int $timeout): array
    {
        $savedTimeout = $this->timeout;
        $this->timeout = $timeout;
        $this->lastHttpCode = 0;
        $this->lastCurlErrno = 0;
        $fields = 0;
        try {
            $fields = count($this->getModuleFields($moduleName));
            $read = $fields > 0;
        } catch (\Throwable $e) {
            $read = false;
        } finally {
            $this->timeout = $savedTimeout;
        }

        return [
            'read' => $read,
            'http_code' => $this->lastHttpCode,
            'timed_out' => $this->lastCurlErrno === CURLE_OPERATION_TIMEDOUT,
            'fields' => $fields
        ];
    }

    /**
     * Signs out every token this client got and has not signed out yet: one POST to SuiteCRM's /Api/V8/logout per
     * token, with that token, each allowed SIGN_OUT_TIMEOUT seconds. SuiteCRM then ends the token, and its link hook
     * removes the token's row. The tokens are forgotten first, so a second call posts nothing again. It never throws:
     * a sign-out that fails is one line in the debug log, by its HTTP code or the class of what went wrong, never with
     * the token. A token whose sign-out failed ends by itself when it expires.
     *
     * @return int How many tokens SuiteCRM signed out
     */
    public function signOut(): int
    {
        $tokens = $this->issuedTokens;
        $this->issuedTokens = [];
        $this->accessToken = null;
        $this->tokenExpires = 0;

        $signedOut = 0;
        foreach ($tokens as $token) {
            try {
                $ch = curl_init($this->baseUrl . '/Api/V8/logout');
                if ($ch === false) {
                    $this->log('Sign-out from SuiteCRM failed (curl could not start)');
                    continue;
                }
                // Like every request with a token, it follows no redirect.
                curl_setopt_array($ch, [
                    CURLOPT_RETURNTRANSFER => true,
                    CURLOPT_POST => true,
                    CURLOPT_POSTFIELDS => '',
                    CURLOPT_HTTPHEADER => [
                        'Content-Type: application/vnd.api+json',
                        'Accept: application/vnd.api+json',
                        'Authorization: Bearer ' . $token
                    ],
                    CURLOPT_TIMEOUT => self::SIGN_OUT_TIMEOUT,
                    CURLOPT_CONNECTTIMEOUT => self::SIGN_OUT_TIMEOUT,
                    CURLOPT_FOLLOWLOCATION => false
                ]);
                curl_exec($ch);
                $code = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
                $errno = curl_errno($ch);
                curl_close($ch);
                if ($errno === 0 && $code >= 200 && $code < 300) {
                    $signedOut++;
                } elseif ($errno !== 0) {
                    $this->log("Sign-out from SuiteCRM failed (curl error {$errno})");
                } else {
                    $this->log("Sign-out from SuiteCRM failed (HTTP {$code})");
                }
            } catch (\Throwable $e) {
                $this->log('Sign-out from SuiteCRM failed (' . get_class($e) . ')');
            }
        }
        if ($tokens !== []) {
            $this->log("Signed out of SuiteCRM: {$signedOut} of " . count($tokens) . ' tokens');
        }

        return $signedOut;
    }

    /**
     * Test connection to SuiteCRM
     * 
     * @return array Connection status with details
     */
    public function testConnection(): array
    {
        try {
            $token = $this->getAccessToken();
            $modules = $this->getAvailableModules();
            
            return [
                'success' => true,
                'message' => 'Successfully connected to SuiteCRM',
                'modules_count' => count($modules),
                'modules' => $modules
            ];
        } catch (Exception $e) {
            return [
                'success' => false,
                'message' => $e->getMessage()
            ];
        }
    }

    /**
     * Get available modules list
     * 
     * @return array List of module names
     * @throws Exception
     */
    public function getAvailableModules(): array
    {
        $response = $this->apiRequest('GET', '/V8/meta/modules');
        return $response['data']['attributes'] ?? [];
    }

    /**
     * Get field metadata for a module
     *
     * @param string $moduleName Module name (e.g., 'Leads', 'Cases')
     * @return array Field definitions
     * @throws Exception
     */
    public function getModuleFields(string $moduleName): array
    {
        // The module becomes part of the address, so it is checked before anything is sent.
        if (!self::isAllowedModule($moduleName)) {
            throw new InvalidArgumentException('The plugin does not read or write this SuiteCRM module');
        }

        $this->log("Fetching fields for module: {$moduleName}");
        $response = $this->apiRequest('GET', '/V8/meta/fields/' . rawurlencode($moduleName));

        $fields = $response['data']['attributes'] ?? [];
        $this->log("Retrieved " . count($fields) . " fields for {$moduleName}");

        return $this->normalizeFieldMetadata($fields, $moduleName);
    }

    /**
     * Normalize field metadata for consistent format
     *
     * @param array $fields Raw field data from API
     * @param string $moduleName Module name
     * @return array Normalized field metadata
     */
    private function normalizeFieldMetadata(array $fields, string $moduleName): array
    {
        $normalized = [];

        foreach ($fields as $fieldName => $fieldDef) {
            // Skip system/internal fields
            if ($this->isSystemField($fieldName)) {
                continue;
            }

            $normalized[$fieldName] = [
                'name' => $fieldName,
                'module' => $moduleName,
                'type' => $fieldDef['type'] ?? 'varchar',
                'dbType' => $fieldDef['dbType'] ?? $fieldDef['type'] ?? 'varchar',
                'label' => $this->getFieldLabel($fieldDef, $fieldName),
                'required' => $fieldDef['required'] ?? false,
                'maxLength' => $fieldDef['len'] ?? null,
                'options' => $fieldDef['options'] ?? null,
                'default' => $fieldDef['default'] ?? null,
                'comment' => $fieldDef['comment'] ?? ''
            ];
        }

        return $normalized;
    }

    /**
     * Get human-readable field label
     *
     * @param array $fieldDef Field definition
     * @param string $fieldName Field name as fallback
     * @return string
     */
    private function getFieldLabel(array $fieldDef, string $fieldName): string
    {
        if (!empty($fieldDef['vname'])) {
            // vname is typically a language label key like "LBL_FIRST_NAME"
            // Convert to readable format
            $label = str_replace(['LBL_', '_'], ['', ' '], $fieldDef['vname']);
            return ucwords(strtolower($label));
        }

        return ucwords(str_replace('_', ' ', $fieldName));
    }

    /**
     * Check if field is a system field that should be hidden
     *
     * @param string $fieldName
     * @return bool
     */
    private function isSystemField(string $fieldName): bool
    {
        $systemFields = [
            'id', 'deleted', 'date_entered', 'date_modified',
            'modified_user_id', 'created_by', 'assigned_user_id',
            'modified_by_name', 'created_by_name', 'assigned_user_name',
            'team_id', 'team_set_id', 'team_count', 'team_name',
            'acl_team_set_id', 'update_date_entered'
        ];

        return in_array($fieldName, $systemFields);
    }

    /**
     * Create a record in a SuiteCRM module
     *
     * @param string $moduleName Module name (e.g., 'Leads', 'Cases')
     * @param array $attributes Record attributes
     * @return array Created record data with ID
     * @throws Exception
     */
    public function createRecord(string $moduleName, array $attributes): array
    {
        if (!self::isAllowedModule($moduleName)) {
            throw new InvalidArgumentException('The plugin does not read or write this SuiteCRM module');
        }
        foreach (array_keys($attributes) as $fieldName) {
            if (!self::isFieldName($fieldName)) {
                throw new InvalidArgumentException('A record names a field that is not a SuiteCRM field name');
            }
        }

        $this->log("Creating record in {$moduleName} with " . count($attributes) . " fields");

        $payload = [
            'data' => [
                'type' => $moduleName,
                'attributes' => $attributes
            ]
        ];

        $response = $this->apiRequest('POST', '/V8/module', $payload);

        $recordId = $response['data']['id'] ?? null;
        $this->log("Record created in {$moduleName} with ID: {$recordId}");

        return [
            'success' => true,
            'id' => $recordId,
            'type' => $moduleName,
            'attributes' => $response['data']['attributes'] ?? $attributes
        ];
    }

    /**
     * Make an authenticated API request
     *
     * @param string $method HTTP method
     * @param string $endpoint API endpoint
     * @param array|null $data Request body data
     * @return array Response data
     * @throws Exception
     */
    private function apiRequest(string $method, string $endpoint, ?array $data = null): array
    {
        $url = $this->baseUrl . '/Api' . $endpoint;
        $token = $this->getAccessToken();

        $headers = [
            'Content-Type: application/vnd.api+json',
            'Accept: application/vnd.api+json',
            'Authorization: Bearer ' . $token
        ];

        return $this->httpRequest($url, $method, $data, $headers, true);
    }

    /**
     * Make HTTP request
     *
     * @param string $url Request URL
     * @param string $method HTTP method
     * @param array|null $data Request body
     * @param array $headers HTTP headers
     * @param bool $jsonBody Whether to encode body as JSON
     * @return array Response data
     * @throws Exception
     */
    private function httpRequest(string $url, string $method, ?array $data, array $headers, bool $jsonBody): array
    {
        // A value that is not UTF-8 makes json_encode() return false, and the request would go with an empty body.
        // The record fails instead, with the encoder's reason.
        $body = null;
        if ($data !== null && ($method === 'PATCH' || ($method === 'POST' && $jsonBody))) {
            $body = json_encode($data);
            if ($body === false) {
                throw new Exception('The record could not be sent to SuiteCRM: ' . json_last_error_msg());
            }
        } elseif ($data !== null && $method === 'POST') {
            $body = http_build_query($data);
        }

        $ch = curl_init($url);

        // Every request here carries the client's secret or a token, so a redirect is never followed: the address
        // that answers must not be able to send them somewhere else. SuiteCRM's API does not redirect.
        curl_setopt_array($ch, [
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_TIMEOUT => $this->timeout,
            CURLOPT_FOLLOWLOCATION => false
        ]);

        if ($method === 'POST') {
            curl_setopt($ch, CURLOPT_POST, true);
            if ($body !== null) {
                curl_setopt($ch, CURLOPT_POSTFIELDS, $body);
            }
        } elseif ($method === 'PATCH') {
            curl_setopt($ch, CURLOPT_CUSTOMREQUEST, 'PATCH');
            if ($body !== null) {
                curl_setopt($ch, CURLOPT_POSTFIELDS, $body);
            }
        }

        $response = curl_exec($ch);
        $httpCode = curl_getinfo($ch, CURLINFO_HTTP_CODE);
        $error = curl_error($ch);
        $this->lastHttpCode = (int) $httpCode;
        $this->lastCurlErrno = curl_errno($ch);
        // SuiteCRM refuses a token for a client whose user is not active, or gone, with "Not Authorized" (HTTP 500,
        // AccessTokenRepository). Only that fact is kept, never the answer.
        $this->lastNotAuthorized = $httpCode >= 400 && is_string($response) && stripos($response, 'Not Authorized') !== false;
        // For a client it doesn't have, SuiteCRM's own "... module with id <id> is not found" (HTTP 500,
        // ClientRepository's validateClient through BeanManager), not the OAuth2 server's 401. Only that fact is kept.
        $this->lastClientMissing = $httpCode >= 400 && is_string($response) && preg_match('/ module with id [^"<]{1,64} is not found/', $response) === 1;
        curl_close($ch);

        if ($error) {
            $this->log("CURL error: {$error}");
            throw new Exception("API request failed: {$error}");
        }

        $this->log("HTTP {$method} {$url} - Response code: {$httpCode}");

        if ($httpCode >= 300 && $httpCode < 400) {
            throw new Exception("SuiteCRM answered with a redirect (HTTP {$httpCode}), which the plugin does not follow. Set SuiteCRM's own address in the plugin's settings");
        }

        $decoded = json_decode($response, true);

        if ($httpCode >= 400) {
            $errorMsg = $decoded['errors'][0]['detail'] ?? $decoded['error_description'] ?? "HTTP {$httpCode}";
            $this->log("API error: HTTP {$httpCode}");
            throw new Exception("SuiteCRM API error: {$errorMsg}");
        }

        return $decoded ?? [];
    }
}

