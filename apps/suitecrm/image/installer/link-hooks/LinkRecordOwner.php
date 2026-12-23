<?php

/**
 * Clouve: SuiteCRM's side of the Customer Kit's link to LimeSurvey (design-kit sections 3 and 4, and 15.1).
 *
 * The file is root's, in the image (/clouve/suitecrm/installer/link-hooks/), so neither LimeSurvey nor SuiteCRM's own
 * www-data can change it. link-setup.php registers its methods, by this absolute path, as logic hooks:
 * before_acl_check in the hook file for every module (custom/modules/logic_hooks.php, which SuiteCRM runs for every
 * module's checks, a module installed after the start included), before_save on Leads and Cases, and after_delete on
 * OAuth2Tokens. Each acts only for the link, and does nothing for any other user or client.
 *
 * - beforeAclCheck: the link's user may only create a lead or a case (edit on a Leads or Cases bean that has no id
 *   yet: V8's createRecord checks save on the empty bean). Every other right in every module is refused, whoever owns
 *   the record and whatever the role or a security group gives: view, list, edit of a saved record, delete, export and
 *   import. A record keeps the assignee 5.0.2 gave it (none for a lead, AOP's choice for a case), and the link reaches
 *   none of them through ownership.
 * - beforeSave: a new record from the link's user says it was created and last changed by that user, now, whatever
 *   the request said (V8 keeps created_by, modified_user_id and date_entered from a request).
 * - afterTokenDelete: SuiteCRM's /Api/V8/logout marks the token's row deleted; for the link's client the row then goes
 *   (the DELETE's own condition says whose row it is).
 */
class ClouveLinkRecordOwner
{
    /** The user the link's client signs in as (link-setup.php makes it with this id). */
    public const LINK_USER_ID = 'b4f0377e-0396-41c7-85ad-83a6a9ce37a8';

    /** The link's OAuth2 client: the same constant in LimeSurvey's image. */
    public const LINK_CLIENT_ID = '789aa2c1-b3d0-4e01-8c99-ddac7afa01c9';

    /** The modules the link may create a record in. */
    private const LINK_MODULES = ['Leads', 'Cases'];

    private static function isLinkUser(): bool
    {
        global $current_user;

        return isset($current_user->id) && $current_user->id === self::LINK_USER_ID;
    }

    /**
     * @param SugarBean $bean
     * @param string $event
     * @param stdClass $arguments SugarBean::ACLAccess's view, is_owner, in_group, access and override_acl_check
     */
    public function beforeAclCheck($bean, $event, $arguments): void
    {
        if (!self::isLinkUser() || !is_object($arguments)) {
            return;
        }
        $arguments->override_acl_check = true;
        $arguments->access = isset($arguments->view) && $arguments->view === 'edit' && empty($bean->id)
            && in_array($bean->module_dir ?? '', self::LINK_MODULES, true);
    }

    /**
     * @param SugarBean $bean
     * @param string $event
     * @param array $arguments
     */
    public function beforeSave($bean, $event, $arguments): void
    {
        if (!self::isLinkUser() || !empty($bean->fetched_row)) {
            return;
        }
        $bean->created_by = self::LINK_USER_ID;
        $bean->modified_user_id = self::LINK_USER_ID;
        $bean->date_entered = TimeDate::getInstance()->nowDb();
    }

    /**
     * @param SugarBean $bean an OAuth2Tokens bean that mark_deleted has just marked deleted
     * @param string $event
     * @param array $arguments
     */
    public function afterTokenDelete($bean, $event, $arguments): void
    {
        // The client is checked in the table, not on the bean: mark_deleted ends the token's relationships before
        // after_delete runs, and One2MBeanRelationship::remove sets the bean's client to '' on the way.
        if (empty($bean->id)) {
            return;
        }
        $db = DBManagerFactory::getInstance();
        $db->query(
            'DELETE FROM oauth2tokens WHERE id = ' . $db->quoted($bean->id)
            . ' AND client = ' . $db->quoted(self::LINK_CLIENT_ID) . ' AND deleted = 1'
        );
    }
}
