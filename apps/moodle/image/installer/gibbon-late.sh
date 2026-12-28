#!/bin/bash
# gibbon-late.sh: the Education Kit's Moodle gave up waiting for Gibbon and serves without its link. This watches for
# Gibbon beside Apache, and restarts Moodle once when Gibbon answers: that start makes the link. entrypoint.sh starts it,
# with Gibbon's database password on its stdin, and only when the wait ran out. A restart wouldn't help a start that went
# on without the link for another reason (the integration is off, a setting is missing, the link's SQL failed).
# It doesn't make the link itself: that ends with a cache purge and reap_www_data, which would end Apache's processes too.
# Every 10 seconds it asks what the wait asks, with the same limits, and it wants three answers in a row: a Gibbon that
# answers once and is gone again would take Moodle down for a start that waits its 2 minutes and still has no link. It ends
# with the container, when the link is there, or after its one restart (tests/moodle-gibbon-wait.test.sh).

IFS= read -r password || exit 0

answers=0
while sleep 10; do
  [ ! -e "$INSTALLED_VERSIONS_PATH/.gibbon-integration-setup" ] || exit 0
  if MYSQL_PWD="$password" timeout 10 mysql --connect-timeout=5 --skip-ssl -h "$GIBBON_DB_HOST" -u "$GIBBON_DB_USER" \
    "$GIBBON_DB_NAME" -e "SELECT 1 FROM moodleUser LIMIT 1;" > /dev/null 2>&1; then
    answers=$((answers + 1))
  else
    answers=0
  fi
  if [ "$answers" -ge 3 ]; then
    echo "[clouve-start] Gibbon is ready now, so Moodle restarts once to make its link with it."
    # As a pod is stopped: the image's stop signal, with which Apache finishes the pages under way, and an end to that
    # after 30 seconds. PID 1 is tini, which passes both on. The container ends with Apache, and this with the container.
    kill -WINCH 1
    sleep 30
    kill -TERM 1
    exit 0
  fi
done
