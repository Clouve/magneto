<?php

// link-setup.php ROOT HOOK_FILE: the Customer Kit's link in SuiteCRM (design-kit sections 3 and 4, and 15.1). The
// start runs it as www-data, with no environment, after an install or upgrade and before Apache, at every start of a
// kit's SuiteCRM (CLV_CRM_LINK_SECRET set). The link's secret comes on stdin, one line. It makes, or puts right:
// - the link's user, limesurvey-link ("LimeSurvey link"): not an admin, portal-only (so it is in no Assigned to list
//   and can't sign in to SuiteCRM's pages) and with a password hash no password matches;
// - the role "LimeSurvey link", that user's only role: Leads and Cases enabled with edit at Owner and every other right
//   None, every other module disabled; and the user in no security group (a group's role adds rights);
// - the link's OAuth2 client: client_credentials, the secret's sha256, the link's user;
// - the hooks in HOOK_FILE (root's, in the image), registered by that absolute path: before_acl_check in the hook file
//   for every module (custom/modules/logic_hooks.php: SuiteCRM runs it for every module's checks, so a module the role
//   has no rights for, one installed after this start, is closed to the link too), before_save on Leads and Cases,
//   and after_delete on OAuth2Tokens;
// and removes the link client's own tokens that ended (signed out) or expired. The user is saved Inactive and made
// Active last, once all of that is checked; a failure at any step turns it off again. Without its hooks the role
// would let the link change the records it made (15.1), so no sign-in of the link works until a start has set them
// up, and a failure also ends the link client's tokens. It prints one line: "ok <tokens removed>". Any failure is one line on stderr, by its class or its reason,
// never a value, and exit 1.

if (PHP_SAPI !== 'cli' || !function_exists('posix_geteuid') || posix_geteuid() === 0) {
    fwrite(STDERR, "[suitecrm] ERROR: link-setup.php loads SuiteCRM's code, so it runs as www-data, never as root\n");
    exit(1);
}

const CLOUVE_LINK_USER_ID = 'b4f0377e-0396-41c7-85ad-83a6a9ce37a8';
const CLOUVE_LINK_CLIENT_ID = '789aa2c1-b3d0-4e01-8c99-ddac7afa01c9';
const CLOUVE_LINK_ROLE_ID = '54c225cb-7805-44d7-80b5-11298327e9bf';
const CLOUVE_LINK_USER_NAME = 'limesurvey-link';
const CLOUVE_LINK_HOOK_LABEL = 'Clouve: the Customer Kit link';

function clouve_link_fail(string $why): void
{
    // The link's user goes off, so that no sign-in of the link works with what this start could not set up, and the
    // link client's tokens go: SuiteCRM checks the user only when it gives a token (AccessTokenRepository.php:83-87),
    // and a token works while its row is there (isAccessTokenRevoked, :125-134).
    $off = false;
    try {
        $db = $GLOBALS['db'] ?? null;
        if (is_object($db)) {
            $db->query("UPDATE users SET status = 'Inactive' WHERE id = " . $db->quoted(CLOUVE_LINK_USER_ID));
            $db->query('DELETE FROM oauth2tokens WHERE client = ' . $db->quoted(CLOUVE_LINK_CLIENT_ID));
            $off = $db->getOne('SELECT COUNT(*) FROM users WHERE status = \'Active\' AND id = '
                . $db->quoted(CLOUVE_LINK_USER_ID)) === '0'
                && $db->getOne('SELECT COUNT(*) FROM oauth2tokens WHERE client = '
                . $db->quoted(CLOUVE_LINK_CLIENT_ID)) === '0';
        }
    } catch (Throwable $e) {
        $off = false;
    }
    while (ob_get_level() > 0) {
        ob_end_clean();
    }
    fwrite(STDERR, "[suitecrm] WARNING: the Customer Kit's link was not set up: $why. "
        . ($off ? "Its SuiteCRM user is off, and its sign-ins ended, until a start sets the link up\n"
            : "Its SuiteCRM user and its sign-ins could not be turned off\n"));
    exit(1);
}

$root = rtrim($argv[1] ?? '/var/www/html', '/');
$hookFile = $argv[2] ?? '/clouve/suitecrm/installer/link-hooks/LinkRecordOwner.php';
$secret = (string) stream_get_contents(STDIN);
if (substr($secret, -1) === "\n") {
    $secret = substr($secret, 0, -1);
}
if ($secret === '') {
    clouve_link_fail('no secret came on stdin');
}
if (!@chdir($root . '/public/legacy')) {
    clouve_link_fail("no SuiteCRM in $root");
}

ob_start(static fn (string $buffer): string => '');
try {
    if (!defined('sugarEntry')) {
        define('sugarEntry', true);
    }
    require_once 'include/entryPoint.php';
    require_once 'include/utils/logic_utils.php';
    require_once 'modules/ACLActions/actiondefs.php';

    global $current_user, $db;
    $current_user = BeanFactory::newBean('Users');
    $current_user->getSystemUser();
    $db = DBManagerFactory::getInstance();
    $GLOBALS['db'] = $db;

    // SuiteCRM loads a hook by the path it was registered with, and skips one it can't read (LogicHook.php:234-238),
    // so the hooks work only when www-data, which runs SuiteCRM, reads this file.
    if (!is_file($hookFile) || !is_readable($hookFile)) {
        clouve_link_fail("www-data can't read the hook file $hookFile");
    }

    // one row of TABLE with ID, deleted or not: its deleted flag, or null when there is none
    $deletedFlag = static function (string $table, string $id) use ($db): ?int {
        $row = $db->fetchByAssoc($db->query("SELECT deleted FROM $table WHERE id = " . $db->quoted($id)));
        return $row ? (int) $row['deleted'] : null;
    };
    // a bean of MODULE with ID: the row, brought back when it was deleted, or a new bean that keeps the id
    $beanWithId = static function (string $module, string $table, string $id) use ($db, $deletedFlag): SugarBean {
        $flag = $deletedFlag($table, $id);
        if ($flag === 1) {
            $db->query("UPDATE $table SET deleted = 0 WHERE id = " . $db->quoted($id));
        }
        $bean = BeanFactory::newBean($module);
        if ($flag === null) {
            $bean->id = $id;
            $bean->new_with_id = true;
        } elseif (!$bean->retrieve($id)) {
            clouve_link_fail("SuiteCRM can't read its $table row");
        }
        return $bean;
    };

    // The user. A user_name another user has would stop User::save with a redirect, so it is checked here first.
    $clash = $db->getOne(
        'SELECT id FROM users WHERE deleted = 0 AND user_name = ' . $db->quoted(CLOUVE_LINK_USER_NAME)
        . ' AND id <> ' . $db->quoted(CLOUVE_LINK_USER_ID)
    );
    if ($clash) {
        clouve_link_fail('another SuiteCRM user is named ' . CLOUVE_LINK_USER_NAME . ', so the link has no user of its own');
    }
    // Off first, by SQL, so that the bean's save below changes no status: SuiteCRM 8.10's User::save() ends every token
    // of a user it turns from Active to Inactive (beforeDisable, User.php:703-708), and the link's live token stays (its
    // ended and expired ones go further down). A failure from here on ends them all (clouve_link_fail).
    $db->query("UPDATE users SET status = 'Inactive' WHERE id = " . $db->quoted(CLOUVE_LINK_USER_ID));
    $user = $beanWithId('Users', 'users', CLOUVE_LINK_USER_ID);
    $user->user_name = CLOUVE_LINK_USER_NAME;
    $user->first_name = '';
    $user->last_name = 'LimeSurvey link';
    $user->status = 'Inactive';
    $user->employee_status = 'Active';
    $user->is_admin = 0;
    $user->is_group = 0;
    $user->portal_only = 1;
    $user->show_on_employees = 0;
    $user->reports_to_id = '';
    $user->save(false);
    // No password matches '!': it is neither an MD5 nor a password_hash() value. Written after the save, which keeps
    // the bean's own copy of the hash.
    $db->query("UPDATE users SET user_hash = '!', deleted = 0 WHERE id = " . $db->quoted(CLOUVE_LINK_USER_ID));
    if ($deletedFlag('users', CLOUVE_LINK_USER_ID) !== 0) {
        clouve_link_fail("SuiteCRM didn't save the link's user");
    }

    // The role, and no other role for the link's user.
    $role = $beanWithId('ACLRoles', 'acl_roles', CLOUVE_LINK_ROLE_ID);
    $role->name = 'LimeSurvey link';
    $role->description = "Clouve: the Customer Kit's LimeSurvey link. It may only create leads and cases.";
    $role->save();
    $actions = $db->query("SELECT id, name, category FROM acl_actions WHERE acltype = 'module' AND deleted = 0");
    while ($action = $db->fetchByAssoc($actions)) {
        if (in_array($action['category'], ['Leads', 'Cases'], true)) {
            $level = ['access' => ACL_ALLOW_ENABLED, 'edit' => ACL_ALLOW_OWNER][$action['name']] ?? ACL_ALLOW_NONE;
        } else {
            $level = $action['name'] === 'access' ? ACL_ALLOW_DISABLED : ACL_ALLOW_NONE;
        }
        $role->setAction(CLOUVE_LINK_ROLE_ID, $action['id'], $level);
    }
    $db->query(
        'UPDATE acl_roles_users SET deleted = 1 WHERE user_id = ' . $db->quoted(CLOUVE_LINK_USER_ID)
        . ' AND role_id <> ' . $db->quoted(CLOUVE_LINK_ROLE_ID)
    );
    $role->load_relationship('users');
    $role->users->add(CLOUVE_LINK_USER_ID);
    // No security group: SuiteCRM adds a group's role to the user's own.
    $inGroups = 'securitygroups_users WHERE deleted = 0 AND user_id = ' . $db->quoted(CLOUVE_LINK_USER_ID);
    $db->query('UPDATE securitygroups_users SET deleted = 1 WHERE deleted = 0 AND user_id = ' . $db->quoted(CLOUVE_LINK_USER_ID));
    if ((int) $db->getOne("SELECT COUNT(*) FROM $inGroups") !== 0) {
        clouve_link_fail("SuiteCRM kept the link's user in a security group");
    }

    // The client.
    $client = $beanWithId('OAuth2Clients', 'oauth2clients', CLOUVE_LINK_CLIENT_ID);
    $client->name = 'LimeSurvey Integration (Clouve)';
    $client->allowed_grant_type = 'client_credentials';
    $client->is_confidential = 1;
    $client->secret = hash('sha256', $secret);
    $client->assigned_user_id = CLOUVE_LINK_USER_ID;
    // No duration: OAuth2Clients::save sets one minute when no form sent one (setDurationValue), and V8 gives every
    // client_credentials token an hour whatever the client says (Api/V8/Config/services/middlewares.php).
    $client->save();
    $saved = $db->getOne(
        'SELECT secret FROM oauth2clients WHERE deleted = 0 AND id = ' . $db->quoted(CLOUVE_LINK_CLIENT_ID)
    );
    if ($saved !== hash('sha256', $secret)) {
        clouve_link_fail("SuiteCRM didn't save the link's client");
    }
    unset($secret, $saved);

    // The hooks: one entry of each, by its label, pointing at the image's file ('' is the hook file for every module).
    // SuiteCRM writes each entry's strings in single quotes as they are, so the label and the path hold none. Every
    // entry with the link's label goes first, in every event of these four files, so an entry an earlier start wrote
    // with another path, or for an event the link no longer uses there, doesn't stay (check_logic_hook_file matches a
    // hook by its label alone).
    $wanted = [
        ['', 'before_acl_check', 'beforeAclCheck'],
        ['Leads', 'before_save', 'beforeSave'],
        ['Cases', 'before_save', 'beforeSave'],
        ['OAuth2Tokens', 'after_delete', 'afterTokenDelete'],
    ];
    $byModule = [];
    foreach ($wanted as [$module, $event, $method]) {
        $byModule[$module][$event] = [1, CLOUVE_LINK_HOOK_LABEL, $hookFile, 'ClouveLinkRecordOwner', $method];
    }
    $isLinks = static fn ($hook): bool => is_array($hook) && ($hook[1] ?? '') === CLOUVE_LINK_HOOK_LABEL;
    foreach ($byModule as $module => $events) {
        $where = $module === '' ? 'every module' : $module;
        $hooks = get_hook_array($module);
        $hooks = is_array($hooks) ? $hooks : [];
        $before = $hooks;
        foreach ($hooks as $event => $list) {
            if (is_array($list)) {
                $hooks[$event] = array_values(array_filter($list, static fn ($hook): bool => !$isLinks($hook)));
                if ($hooks[$event] === []) {
                    unset($hooks[$event]);
                }
            }
        }
        foreach ($events as $event => $entry) {
            $hooks[$event] = array_merge($hooks[$event] ?? [], [$entry]);
        }
        if ($hooks != $before && !write_logic_file($module, replace_or_add_logic_type($hooks))) {
            clouve_link_fail("SuiteCRM's hook file for $where could not be written");
        }
        $check = get_hook_array($module);
        $check = is_array($check) ? $check : [];
        foreach ($events as $event => $entry) {
            if (!in_array($entry, is_array($check[$event] ?? null) ? $check[$event] : [])) {
                clouve_link_fail("the $event hook for $where is not in SuiteCRM's hook file");
            }
        }
        $links = 0;
        foreach ($check as $list) {
            $links += is_array($list) ? count(array_filter($list, $isLinks)) : 0;
        }
        if ($links !== count($events)) {
            clouve_link_fail("SuiteCRM's hook file for $where has another entry of the link's");
        }
    }

    // The link client's tokens that ended or expired.
    $now = $db->quoted(TimeDate::getInstance()->nowDb());
    $where = 'client = ' . $db->quoted(CLOUVE_LINK_CLIENT_ID) . " AND (deleted = 1 OR access_token_expires < $now)";
    $removed = (int) $db->getOne("SELECT COUNT(*) FROM oauth2tokens WHERE $where");
    $db->query("DELETE FROM oauth2tokens WHERE $where");

    // Last, the user goes on.
    $db->query("UPDATE users SET status = 'Active' WHERE id = " . $db->quoted(CLOUVE_LINK_USER_ID));
    $on = $db->fetchByAssoc($db->query(
        'SELECT status, employee_status, is_admin, portal_only, user_hash FROM users WHERE deleted = 0 AND id = '
        . $db->quoted(CLOUVE_LINK_USER_ID)
    ));
    if (!$on || $on['status'] !== 'Active' || $on['employee_status'] !== 'Active' || (int) $on['is_admin'] !== 0
        || (int) $on['portal_only'] !== 1 || $on['user_hash'] !== '!') {
        clouve_link_fail("SuiteCRM didn't keep the link's user as it was set up");
    }
} catch (Throwable $e) {
    clouve_link_fail(get_class($e));
}
while (ob_get_level() > 0) {
    ob_end_clean();
}
echo "ok $removed\n";
exit(0);
