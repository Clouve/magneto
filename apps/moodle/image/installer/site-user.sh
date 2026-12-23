# shellcheck shell=bash
# The Moodle image's www-data helper (install.sh sources this file; tests/admin-password.test.sh sources it alone).
# Sourcing it changes nothing and prints nothing.

# The settings that the start's www-data steps may read from their environment: the database's (but its password),
# the site's address and names, the admin's login and email, Apache's log level and the two paths.
SITE_USER_NAMES=(DB_HOST DB_NAME DB_USER MOODLE_URL MOODLE_SITE_NAME MOODLE_SHORTNAME MOODLE_FULLNAME MOODLE_EMAIL
  MOODLE_USERNAME MOODLE_LOG_LEVEL MOODLE_INSTALL_PATH MOODLEDATA_PATH)

# as_site_user COMMAND...: COMMAND as www-data, as Apache and cron run Moodle's PHP, in the caller's working folder.
# A subshell takes every exported variable but PATH, HOME, LANG and SITE_USER_NAMES out of COMMAND's environment, then
# execs setpriv, which becomes COMMAND, so the exit status and any signal are COMMAND's own. So no password reaches a
# www-data step through its environment (the owner's, the database's, CLOUVE_OPS_PASSWORD), whoever runs the script,
# and no value goes on a command line, which every process can read; a step that needs a password reads it on its
# stdin. COMMAND loads files that www-data can change (config.php when one is there, the plugins' install code,
# language files in moodledata): as root it would run whatever was put there with root's rights. Without root (the
# tests) it runs as the current user (release 5.0.3, the design's section 1).
as_site_user() (
  _su_keep=" PATH HOME LANG ${SITE_USER_NAMES[*]} "
  while IFS= read -r _su_name; do
    case "$_su_keep" in *" $_su_name "*) ;; *) unset "$_su_name" 2> /dev/null ;; esac
  done < <(compgen -e)
  if [ "$(id -u)" != 0 ]; then
    exec "$@"
  fi
  export HOME=/var/www USER=www-data LOGNAME=www-data
  exec setpriv --reuid=www-data --regid=www-data --init-groups -- "$@"
)
