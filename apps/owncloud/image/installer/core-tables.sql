-- core-tables.sql: the four ownCloud core tables that a first install cut before 5.0.3 can leave missing (D503-276),
-- as a first install on this image makes them. A cut once oc_users was there made a 5.0.2 start finish the install
-- without making db_structure.xml's tables (MySQL.php makes them only when <prefix>users isn't there); ownCloud's
-- migrations made the others, not these. They never held anything on such a site. repair.sh makes the missing ones,
-- the prefix put in for *dbprefix*, with the mysql client: no PHP. These are a first install's definitions, not
-- db_structure.xml's: two migrations widen vcategory_to_object.objid and file_locks.id to bigint after the XML.
-- tests/owncloud-cut-install.test.sh core-tables checks them against a first install on the image (comment lines
-- left out; OWNCLOUD_CORE_TABLES_PRINT=1 prints a new copy when ownCloud's version changes them).
CREATE TABLE `*dbprefix*vcategory` (
  `id` int(10) unsigned NOT NULL AUTO_INCREMENT,
  `uid` varchar(64) NOT NULL DEFAULT '',
  `type` varchar(64) NOT NULL DEFAULT '',
  `category` varchar(255) NOT NULL DEFAULT '',
  PRIMARY KEY (`id`),
  KEY `uid_index` (`uid`),
  KEY `type_index` (`type`),
  KEY `category_index` (`category`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin
;

CREATE TABLE `*dbprefix*vcategory_to_object` (
  `objid` bigint(20) unsigned NOT NULL DEFAULT 0,
  `categoryid` int(10) unsigned NOT NULL DEFAULT 0,
  `type` varchar(64) NOT NULL DEFAULT '',
  PRIMARY KEY (`categoryid`,`objid`,`type`),
  KEY `vcategory_objectd_index` (`objid`,`type`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin
;

CREATE TABLE `*dbprefix*privatedata` (
  `keyid` int(10) unsigned NOT NULL AUTO_INCREMENT,
  `user` varchar(64) NOT NULL DEFAULT '',
  `app` varchar(255) NOT NULL DEFAULT '',
  `key` varchar(255) NOT NULL DEFAULT '',
  `value` varchar(255) NOT NULL DEFAULT '',
  PRIMARY KEY (`keyid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin
;

CREATE TABLE `*dbprefix*file_locks` (
  `id` bigint(20) unsigned NOT NULL AUTO_INCREMENT,
  `lock` int(11) NOT NULL DEFAULT 0,
  `key` varchar(64) NOT NULL,
  `ttl` int(11) NOT NULL DEFAULT -1,
  PRIMARY KEY (`id`),
  UNIQUE KEY `lock_key_index` (`key`),
  KEY `lock_ttl_index` (`ttl`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_bin
;
