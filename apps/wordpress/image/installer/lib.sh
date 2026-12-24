# shellcheck shell=bash
# The WordPress image's start helpers (entrypoint.sh sources this file; tests/admin-password.test.sh sources it alone).
# Sourcing it changes nothing and prints nothing.

# The WORDPRESS_* settings that wp-config.php reads with getenv_docker() at every request: the database's, the table
# prefix, WORDPRESS_DEBUG, WORDPRESS_CONFIG_EXTRA and the eight keys and salts (the AI Assistant's wp.sh passes the
# same list, magneto-skills plugins/wordpress/.../lib/wp-remote.sh). The database password is one of them: WordPress
# reads it there, so it stays in Apache's environment too (release 5.0.3, the design's section 1, "Kept").
WP_WWW_NAMES=(WORDPRESS_DB_HOST WORDPRESS_DB_USER WORDPRESS_DB_PASSWORD WORDPRESS_DB_NAME WORDPRESS_DB_CHARSET
    WORDPRESS_DB_COLLATE WORDPRESS_TABLE_PREFIX WORDPRESS_DEBUG WORDPRESS_CONFIG_EXTRA WORDPRESS_AUTH_KEY
    WORDPRESS_SECURE_AUTH_KEY WORDPRESS_LOGGED_IN_KEY WORDPRESS_NONCE_KEY WORDPRESS_AUTH_SALT WORDPRESS_SECURE_AUTH_SALT
    WORDPRESS_LOGGED_IN_SALT WORDPRESS_NONCE_SALT)

# wp_www COMMAND...: COMMAND as www-data, the owner of the site's files, in the caller's working folder. A subshell
# takes every exported variable but PATH, LANG and WP_WWW_NAMES out of COMMAND's environment and sets HOME to /tmp
# (wp-cli keeps its cache there), then execs setpriv, which becomes COMMAND, so the exit status and any signal are
# COMMAND's own. No other password reaches a www-data step through its environment (the owner's password and
# CLOUVE_OPS_PASSWORD among them), whoever runs the script, and no value goes on a command line, which every process
# can read. A step that needs the owner's password reads it on its stdin. Root never runs wp-cli: wp-cli loads the
# site's own code (wp-config.php, plugins, themes), which a site admin can change (release 5.0.3, the design's
# sections 1 and 14.1).
wp_www() (
    _wp_keep=" PATH LANG ${WP_WWW_NAMES[*]} "
    while IFS= read -r _wp_name; do
        case "$_wp_keep" in *" $_wp_name "*) ;; *) unset "$_wp_name" 2> /dev/null ;; esac
    done < <(compgen -e)
    export HOME=/tmp
    exec setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"
)
