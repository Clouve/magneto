#!/bin/bash

# ============================================================================
# The Education Kit gives Moodle usernames and course numbers that it can use, and keeps grades (D505-56, release 5.0.5)
# ============================================================================
# Moodle refuses to make an account for a username with a capital letter, and its user sync goes on without a word and
# exits 0. The kit's views handed Gibbon's usernames on as they were typed, so a person added as Rig.Student never got
# a Moodle account. And nobody was enrolled: a UNION drops a ZEROFILL column's zeros, so moodleEnrolment said course 1
# where moodleCourse says 00000001, which Moodle compares as text. This test runs the kit's own GIBBON_INTEGRATION_SQL_1 to _3, from both compose files, in the MySQL
# that gibbon-mysql is built on, on the columns they read (types, charset and unique key as in Gibbon 30's gibbon.sql).
# It checks that:
#   - moodleUser and moodleEnrolment give rig.student for Rig.Student, so accounts and enrolments match, and leave a
#     lower-case name, a digit, a dot and a missing username as they are;
#   - an enrolment's course is spelled as in moodleCourse, zeros and all;
#   - who is in them hasn't changed: students and staff with the status Full, and never a parent;
#   - Moodle's look-up at sign-in finds the person by either spelling;
#   - Gibbon can't hold two usernames that differ only in case, so no two people become one in Moodle;
#   - the views replace the ones an older kit made, and running them again changes nothing;
#   - Moodle's half of the SQL sets unenrolaction to 3 over Moodle's own 0, which deletes the grades of a person who
#     leaves a class in Gibbon (D505-60), and the Moodle README's example does too;
#   - a course's short name for Moodle has its school year in it, and Moodle's half of the SQL names that column: Gibbon
#     gives next year's course the same short name, and Moodle silently makes no second course with a name it has;
#   - Moodle's half switches on the two scheduled tasks that Moodle installs switched off, and marks them as set by the
#     site, because Moodle's upgrade puts every other task back to its default. It leaves the other tasks alone;
#   - the local compose file, the marketplace's and the two README examples say the same, and the README's command for
#     a kit that already runs takes the views out of the marketplace's file.
# The container has no network. Needs Docker, and python3 with PyYAML.
#
# Usage: bash tests/education-kit-views.test.sh       MYSQL_IMAGE names another image. About 20 seconds.
# ============================================================================

set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KIT="$REPO/bundles/education-kit"
# gibbon-mysql's own base, from the mirror
BASE="$(sed -n 's/^FROM \(mysql:[^ ]*\).*/\1/p' "$REPO/apps/gibbon/image/mysql/Dockerfile")"
IMAGE="${MYSQL_IMAGE:-mirror.gcr.io/library/$BASE}"
DB="education-kit-views-$$"

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
FAILED=0
pass() { printf '  %bPASS%b %s\n' "$GREEN" "$NC" "$1"; }
fail() { printf '  %bFAIL%b %s\n' "$RED" "$NC" "$1"; FAILED=1; }
assert_eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else
  fail "$1"; printf '       expected: %q\n       actual:   %q\n' "$2" "$3"; fi; }

command -v docker > /dev/null || { echo "This test needs Docker." >&2; exit 2; }
python3 -I -c 'import yaml' 2> /dev/null || { echo "This test needs python3 with PyYAML." >&2; exit 2; }
docker image inspect "$IMAGE" > /dev/null 2>&1 || docker pull -q "$IMAGE" > /dev/null ||
  { echo "Can't get $IMAGE" >&2; exit 2; }
trap 'docker rm -f "$DB" > /dev/null 2>&1' EXIT

# kit_sql FILE: the three parts as the start script joins them
kit_sql() {
  python3 -I -c 'import sys, yaml
env = yaml.safe_load(open(sys.argv[1]))["services"]["gibbon"]["environment"]
print("\n".join(env["GIBBON_INTEGRATION_SQL_%d" % n] for n in (1, 2, 3)))' "$1"
}
sql() { docker exec -i "$DB" mysql --default-character-set=utf8mb4 -N gibbon 2>&1 <<< "$1" | tr '\t\n' ' |'; }

docker run -d --name "$DB" --network none -e MYSQL_ALLOW_EMPTY_PASSWORD=1 -e MYSQL_DATABASE=gibbon "$IMAGE" > /dev/null ||
  { echo "Can't start $IMAGE" >&2; exit 2; }
# The image starts a first server without TCP to set itself up, so only an answer over TCP is the real one.
for _ in $(seq 120); do
  docker exec "$DB" mysql -h 127.0.0.1 -N -e 'SELECT 1' gibbon > /dev/null 2>&1 && break
  sleep 0.5
done
[[ "$(sql 'SELECT 1')" == "1|" ]] || { echo "MySQL didn't start" >&2; exit 2; }

# The columns that the views read. gibbonPerson.username is Gibbon's: varchar(40), NULL allowed, unique, utf8mb3.
made="$(sql "
CREATE TABLE gibbonRole (gibbonRoleID int(3) UNSIGNED ZEROFILL PRIMARY KEY, category enum('Staff','Student','Parent','Other')) DEFAULT CHARSET=utf8mb3;
CREATE TABLE gibbonPerson (gibbonPersonID int(10) UNSIGNED ZEROFILL PRIMARY KEY, preferredName varchar(60), surname varchar(60),
  email varchar(75), website varchar(255), username varchar(40) DEFAULT NULL, gibbonRoleIDPrimary int(3) UNSIGNED ZEROFILL,
  status enum('Full','Expected','Left','Pending Approval'), UNIQUE KEY username (username)) DEFAULT CHARSET=utf8mb3;
CREATE TABLE gibbonSchoolYear (gibbonSchoolYearID int(3) UNSIGNED ZEROFILL PRIMARY KEY, name varchar(9), status enum('Past','Current','Upcoming')) DEFAULT CHARSET=utf8mb3;
CREATE TABLE gibbonCourse (gibbonCourseID int(8) UNSIGNED ZEROFILL PRIMARY KEY, gibbonSchoolYearID int(3) UNSIGNED ZEROFILL, name varchar(60), nameShort varchar(12)) DEFAULT CHARSET=utf8mb3;
CREATE TABLE gibbonCourseClass (gibbonCourseClassID int(8) UNSIGNED ZEROFILL PRIMARY KEY, gibbonCourseID int(8) UNSIGNED ZEROFILL) DEFAULT CHARSET=utf8mb3;
CREATE TABLE gibbonCourseClassPerson (gibbonCourseClassID int(8) UNSIGNED ZEROFILL, gibbonPersonID int(10) UNSIGNED ZEROFILL,
  role enum('Student','Teacher','Assistant','Technician','Parent','Student - Left','Teacher - Left')) DEFAULT CHARSET=utf8mb3;
INSERT INTO gibbonRole VALUES (1,'Staff'),(2,'Staff'),(3,'Student'),(4,'Parent');
INSERT INTO gibbonPerson VALUES (1,'Ada','Admin','a@example.com','','Ada_Admin',1,'Full'), (2,'Tom','Teacher','t@example.com','','T.Teacher2',2,'Full'),
  (3,'Rig','Student','r@example.com','','Rig.Student',3,'Full'), (4,'Lee','Lower','l@example.com','','lee.lower',3,'Full'),
  (5,'Pat','Parent','p@example.com','','Pat.Parent',4,'Full'), (6,'Eve','Expected','e@example.com','','Eve.Expected',3,'Expected'),
  (7,'No','Name','n@example.com','',NULL,3,'Full');
INSERT INTO gibbonSchoolYear VALUES (25,'2025-2026','Past'),(26,'2026-2027','Current');
INSERT INTO gibbonCourse VALUES (1,26,'Maths','MA'),(2,25,'Old maths','MA');
INSERT INTO gibbonCourseClass VALUES (1,1);
INSERT INTO gibbonCourseClassPerson VALUES (1,2,'Teacher'),(1,3,'Student'),(1,4,'Student'),(1,6,'Student');")"
assert_eq "the school is there" "" "$made"

USERS='SELECT IFNULL(username, "NULL") COLLATE utf8mb3_bin AS u FROM moodleUser ORDER BY u;'
ENROLMENTS='SELECT gibbonCourseID, username COLLATE utf8mb3_bin AS u, role FROM moodleEnrolment ORDER BY u;'
WANT_USERS='NULL|ada_admin|lee.lower|rig.student|t.teacher2|'
WANT_ENROLMENTS='00000001 lee.lower student|00000001 rig.student student|00000001 t.teacher2 editingteacher|'

for file in clv-docker-compose.yml docker-compose.yml; do
  echo "$file"
  # An older kit's views first, as a site that already runs has them
  sql "CREATE OR REPLACE VIEW moodleUser AS SELECT username, preferredName, surname, email, website FROM gibbonPerson;
    CREATE OR REPLACE VIEW moodleEnrolment AS SELECT 1 AS gibbonCourseID, username, 'student' AS role FROM gibbonPerson;" > /dev/null
  text="$(kit_sql "$KIT/$file")"
  [ -n "$text" ] || { fail "it has the three SQL parts"; continue; }
  assert_eq "its views replace an older kit's" "" "$(sql "$text")"
  assert_eq "moodleUser has the students and staff, in lower case" "$WANT_USERS" "$(sql "$USERS")"
  assert_eq "moodleEnrolment has the same names, and the course as moodleCourse spells it" "$WANT_ENROLMENTS" "$(sql "$ENROLMENTS")"
  assert_eq "moodleUser's other columns are as they were" "Rig Student r@example.com |" \
    "$(sql "SELECT preferredName, surname, email, website FROM moodleUser WHERE username = 'rig.student';")"
  assert_eq "moodleCourse has this year's course" "00000001 Maths|" "$(sql 'SELECT gibbonCourseID, name FROM moodleCourse;')"
  assert_eq "its short name for Moodle has the school year, and Gibbon's own is as it was" "MA 2026-2027 MA|" "$(sql 'SELECT moodleShortName, nameShort FROM moodleCourse;')"
  assert_eq "next year's course with the same short name gets another one in Moodle" "MA 2027-2028|" "$(sql "START TRANSACTION;
    INSERT INTO gibbonSchoolYear VALUES (27,'2027-2028','Current'); UPDATE gibbonSchoolYear SET status = 'Past' WHERE gibbonSchoolYearID = 26;
    INSERT INTO gibbonCourse VALUES (3,27,'Maths','MA'); SELECT moodleShortName FROM moodleCourse; ROLLBACK;")"
  assert_eq "the sign-in's look-up finds the person by either spelling" "rig.student|rig.student|" \
    "$(sql "SELECT username FROM moodleUser WHERE username = 'rig.student'; SELECT username FROM moodleUser WHERE username = 'Rig.Student';")"
  assert_eq "the views can run again" "$WANT_USERS" "$(sql "$text")$(sql "$USERS")"
done

echo "Moodle's settings"
# The tables as Moodle's installer leaves them: with its own defaults for unenrolaction and newcourseshortname
moodle_sql() {
  python3 -I -c 'import sys, yaml
env = yaml.safe_load(open(sys.argv[1]))["services"]["moodle"]["environment"]
print("\n".join(env["MOODLE_INTEGRATION_SQL_%d" % n] for n in (1, 2, 3)))' "$1"
}
TASKS="SELECT component, disabled, customised FROM mdl_task_scheduled ORDER BY component;"
SHORT="SELECT value FROM mdl_config_plugins WHERE plugin = 'enrol_database' AND name = 'newcourseshortname';"
UNENROL="SELECT value FROM mdl_config_plugins WHERE plugin = 'enrol_database' AND name = 'unenrolaction';"
for file in clv-docker-compose.yml docker-compose.yml; do
  sql "DROP TABLE IF EXISTS mdl_config, mdl_config_plugins, mdl_task_scheduled;
    CREATE TABLE mdl_task_scheduled (id bigint AUTO_INCREMENT PRIMARY KEY, component varchar(255) NOT NULL, classname varchar(255) NOT NULL, customised tinyint NOT NULL DEFAULT 0, disabled tinyint(1) NOT NULL DEFAULT 0);
    INSERT INTO mdl_task_scheduled (component, classname, disabled) VALUES ('auth_db', 'sync_users', 1), ('auth_ldap', 'sync_task', 1), ('enrol_database', 'sync_enrolments', 1), ('moodle', 'backup', 0);
    CREATE TABLE mdl_config (id bigint AUTO_INCREMENT PRIMARY KEY, name varchar(255) NOT NULL UNIQUE, value longtext NOT NULL);
    CREATE TABLE mdl_config_plugins (id bigint AUTO_INCREMENT PRIMARY KEY, plugin varchar(100) NOT NULL, name varchar(100) NOT NULL, value longtext NOT NULL, UNIQUE KEY (plugin, name));
    INSERT INTO mdl_config_plugins (plugin, name, value) VALUES ('enrol_database', 'unenrolaction', '0'), ('enrol_database', 'newcourseshortname', 'shortname');" > /dev/null
  assert_eq "$file: a person who leaves a class keeps their grades" "3|" "$(sql "$(moodle_sql "$KIT/$file")")$(sql "$UNENROL")"
  column="$(sql "$SHORT")"
  assert_eq "$file: Moodle reads the short name with the year, from a column that the view has" "moodleShortName| MA 2026-2027|" "$column $(sql "SELECT ${column%|} FROM moodleCourse;")"
  assert_eq "$file: both syncs are on and stay on at a Moodle upgrade, and other tasks are as they were" \
    "auth_db 0 1|auth_ldap 1 0|enrol_database 0 1|moodle 0 0|" "$(sql "$TASKS")"
  assert_eq "$file: the same two settings where Moodle has no row for them yet" "3|moodleShortName|" \
    "$(sql "DELETE FROM mdl_config_plugins WHERE plugin = 'enrol_database'; $(moodle_sql "$KIT/$file")")$(sql "$UNENROL")$(sql "$SHORT")"
done
# Docker Compose wants $$ for a $ that isn't its own
assert_eq "both compose files have the same settings for Moodle" "$(moodle_sql "$KIT/clv-docker-compose.yml" | md5sum)" "$(moodle_sql "$KIT/docker-compose.yml" | sed 's/\$\$/$/g' | md5sum)"
for line in "('enrol_database', 'newcourseshortname', 'moodleShortName') ON DUPLICATE KEY UPDATE value = 'moodleShortName';" \
  "UPDATE mdl_task_scheduled SET disabled = 0, customised = 1 WHERE component IN ('auth_db', 'enrol_database');"; do
  assert_eq "apps/moodle/README.md: its example has ${line:0:50}..." 1 "$(grep -cF "$line" "$REPO/apps/moodle/README.md")"
done
assert_eq "apps/moodle/README.md: its example sets it too" 1 \
  "$(grep -cF "('enrol_database', 'unenrolaction', '3') ON DUPLICATE KEY UPDATE value = '3';" "$REPO/apps/moodle/README.md")"

echo "Gibbon"
twin="$(sql "INSERT INTO gibbonPerson VALUES (8,'Rig','Twin','w@example.com','','RIG.student',3,'Full');")"
if [[ "$twin" == *"Duplicate entry"* ]]; then pass "refuses a second username that differs only in case"; else
  fail "refuses a second username that differs only in case"; printf '       actual: %q\n' "$twin"; fi

echo "The texts"
assert_eq "both compose files have the same views" "$(kit_sql "$KIT/clv-docker-compose.yml")" "$(kit_sql "$KIT/docker-compose.yml")"
for readme in bundles/education-kit/README.md apps/gibbon/README.md; do
  # The example's views: every username that a SELECT hands on is in lower case
  views="$(awk '/CREATE OR REPLACE VIEW moodle(User|Enrolment) AS/ { inview = 1 } inview { print } inview && /;[[:space:]]*$/ { inview = 0 }' "$REPO/$readme")"
  assert_eq "$readme: its example's three SELECTs give the username in lower case" "3 0" \
    "$(grep -oE 'LOWER\((gibbonPerson\.)?username\) AS username' <<< "$views" | wc -l | tr -d ' ') $(sed -E 's/LOWER\((gibbonPerson\.)?username\) AS username//g' <<< "$views" | grep -c 'username')"
  assert_eq "$readme: its example's two enrolment SELECTs give the course number as text" "2 2" \
    "$(grep -c 'CAST(gibbonCourseClass.gibbonCourseID AS CHAR) AS gibbonCourseID' <<< "$views") $(grep -c 'gibbonCourseClass\.gibbonCourseID' <<< "$views")"
  assert_eq "$readme: its example's course view gives the short name with the year" 1 \
    "$(tr -s ' \n' ' ' < "$REPO/$readme" | grep -cF "CONCAT(gibbonCourse.nameShort, ' ', gibbonSchoolYear.name) AS moodleShortName")"
done
take="$(sed -n "/^python3 -I -c 'import sys, yaml/,/> views\.sql$/p" "$KIT/README.md")"
assert_eq "the README's command for a running kit takes the three views" "$(kit_sql "$KIT/clv-docker-compose.yml")" \
  "$(cd "$KIT" && eval "${take/> views.sql/}")"

echo
if [ "$FAILED" -eq 0 ]; then echo "All Education Kit view checks passed."; else exit 1; fi
