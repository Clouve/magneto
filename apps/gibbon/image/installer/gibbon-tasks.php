<?php
// What gibbon-cron.sh asks Gibbon, in Gibbon's own code, as www-data from /var/www/html/cli. The last line is
// "answer ..."; with no database Gibbon prints an error page instead, and exits 0.
//
//   clock                     the date, the time, the last school day of the week (1 to 7, Monday is 1), the days off
//                             after it and the time zone
//   mail                      on when the school has set its own mail server, else off
//   switched-off              the tasks that do nothing because their switch in Gibbon's settings is off, or none
//   count TASK                numbers: what the task would do today, by the task's own rules
//   starting-line TYPE DAY    before the behaviour letters (Negative or Positive) run: off, kept, or set and a number

use Gibbon\Comms\NotificationEvent;
use Gibbon\Contracts\Database\Connection;
use Gibbon\Domain\Finance\PettyCashGateway;
use Gibbon\Domain\FormGroups\FormGroupGateway;
use Gibbon\Domain\System\NotificationGateway;
use Gibbon\Domain\System\SettingGateway;
use Gibbon\Domain\User\FamilyGateway;

if (PHP_SAPI !== 'cli') {
    exit(1);
}
require getcwd().'/../gibbon.php';

$db = $container->get(Connection::class);
$year = $session->get('gibbonSchoolYearID');
$today = date('Y-m-d');

// Gibbon's own select and insert turn an SQL error into a warning. These run on its connection itself, which throws.
function query($sql, $values = [])
{
    global $db;
    $statement = $db->getConnection()->prepare($sql);
    $statement->execute($values);

    return $statement;
}

// The parents of a family that Gibbon writes to, by address.
function parents($adults)
{
    $people = [];
    foreach ($adults as $adult) {
        if ($adult['status'] == 'Full' && $adult['contactEmail'] == 'Y' && !empty($adult['email'])) {
            $people[$adult['email']] = true;
        }
    }

    return $people;
}

// The three numbers of records at which a letter goes, or nothing while the letters are off.
function levels($type)
{
    global $container;
    $settings = $container->get(SettingGateway::class);
    $levels = [];
    foreach ([1, 2, 3] as $level) {
        $levels[$level] = $settings->getSettingByScope('Behaviour', 'behaviourLetters'.$type.'Letter'.$level.'Count');
    }
    $on = $settings->getSettingByScope('Behaviour', 'enable'.$type.'BehaviourLetters') == 'Y';

    return $on && count(array_filter($levels, 'is_numeric')) == 3 ? $levels : [];
}

function answer(...$words)
{
    echo "\nanswer ".implode(' ', $words)."\n";
    exit(0);
}

switch ($argv[1] ?? '') {
    case 'clock':
        // The last school day of the week is the one before the most days off. Friday when that can't be told.
        $open = [];
        foreach (query('SELECT name, schoolDay FROM gibbonDaysOfWeek')->fetchAll() as $row) {
            $open[(int) date('N', strtotime($row['name']))] = $row['schoolDay'] == 'Y';
        }
        $last = 5;
        $most = 0;
        for ($day = 1; count($open) == 7 && $day <= 7; ++$day) {
            for ($off = 0; $off < 7 && !$open[($day + $off) % 7 + 1]; ++$off);
            if ($open[$day] && $off > $most) {
                $most = $off;
                $last = $day;
            }
        }
        answer(date('Y-m-d H:i'), $last, $most, date_default_timezone_get());

    case 'mail':
        answer($session->get('enableMailerSMTP') == 'Y' ? 'on' : 'off');

    case 'switched-off':
        $off = array_filter(['Negative', 'Positive'], fn ($type) => !levels($type));
        $off = array_map(fn ($type) => 'behaviour_letters'.$type, $off);
        $reminders = ['attendance_dailyIncompleteEmail' => 'ByFormGroup', 'attendance_dailyIncompleteEmail_byClass' => 'ByClass'];
        foreach ($reminders as $task => $name) {
            if ($container->get(SettingGateway::class)->getSettingByScope('Attendance', 'attendanceCLINotify'.$name) != 'Y') {
                $off[] = $task;
            }
        }
        answer(...($off ? array_values($off) : ['none']));

    case 'count':
        switch ($argv[2] ?? '') {
            // cli/userAdmin_statusCheckAndFix.php: first each person by their own dates, then the parents with no child
            // who isn't Left. A person's status after the first step is the one the second step reads.
            case 'userAdmin_statusCheckAndFix':
                $after = "CASE WHEN %1\$s.status='Expected' AND %1\$s.dateStart<=:today%2\$d THEN 'Full'
                    WHEN %1\$s.status='Full' AND %1\$s.dateEnd<:end%2\$d THEN 'Left' ELSE %1\$s.status END";
                $left = query("SELECT gibbonPersonID, category FROM gibbonPerson
                    LEFT JOIN gibbonRole ON (gibbonRole.gibbonRoleID=gibbonPerson.gibbonRoleIDPrimary)
                    WHERE gibbonPerson.status='Full' AND dateEnd<:today", ['today' => $today])->fetchAll();
                $ended = count($left);
                $left = array_merge($left, query("SELECT adult.gibbonPersonID, 'Parent' AS category FROM gibbonPerson AS adult
                        JOIN gibbonFamilyAdult ON (adult.gibbonPersonID=gibbonFamilyAdult.gibbonPersonID)
                        LEFT JOIN gibbonFamilyChild ON (gibbonFamilyChild.gibbonFamilyID=gibbonFamilyAdult.gibbonFamilyID)
                        LEFT JOIN gibbonPerson AS child ON (child.gibbonPersonID=gibbonFamilyChild.gibbonPersonID)
                        WHERE ".sprintf($after, 'adult', 1)."='Full'
                        AND NOT EXISTS (SELECT 1 FROM gibbonRole WHERE FIND_IN_SET(gibbonRole.gibbonRoleID, adult.gibbonRoleIDAll) AND category<>'Parent')
                        GROUP BY adult.gibbonPersonID
                        HAVING COUNT(DISTINCT CASE WHEN NOT ".sprintf($after, 'child', 2)."='Left' THEN child.gibbonPersonID END)=0",
                    ['today1' => $today, 'end1' => $today, 'today2' => $today, 'end2' => $today])->fetchAll());
                $roles = array_count_values(array_map('strval', array_column($left, 'category')));
                $students = $roles['Student'] ?? 0;
                $staff = $roles['Staff'] ?? 0;
                $full = query("SELECT COUNT(*) FROM gibbonPerson WHERE status='Expected' AND dateStart<=:today", ['today' => $today])->fetchColumn();
                $admin = in_array((int) $session->get('organisationAdministrator'), array_map('intval', array_column($left, 'gibbonPersonID')));
                // The Education Kit's Moodle reads this view, which has only people whose status is Full.
                $kit = query("SELECT COUNT(*) FROM information_schema.views WHERE table_schema=DATABASE() AND table_name='moodleUser'")->fetchColumn();
                answer($students, $staff, count($left) - $students - $staff, $full, (int) $admin, $kit, $ended);

            // Domain/System/NotificationGateway.php, deleteStaleNotifications()
            case 'userAdmin_removeStaleNotifications':
                $row = query("SELECT COUNT(*), COALESCE(SUM(status='New'), 0) FROM gibbonNotification
                    WHERE timestamp <= NOW() - INTERVAL 3 MONTH")->fetch(PDO::FETCH_NUM);
                answer($row[0], $row[1]);

            // cli/library_overdueNotification.php
            case 'library_overdueNotification':
                $event = new NotificationEvent('Library', 'Overdue Loan Items');
                if ($event->getEventDetails($container->get(NotificationGateway::class), 'active') != 'Y') {
                    answer(0, 0);
                }
                $row = query("SELECT COUNT(DISTINCT gibbonPerson.gibbonPersonID), COUNT(*) FROM gibbonLibraryItem
                    JOIN gibbonPerson ON (gibbonLibraryItem.gibbonPersonIDStatusResponsible=gibbonPerson.gibbonPersonID)
                    WHERE gibbonLibraryItem.status='On Loan' AND borrowable='Y' AND returnExpected<:today AND gibbonPerson.status='Full'", ['today' => $today])->fetch(PDO::FETCH_NUM);
                answer($row[0], $row[1]);

            // cli/finance_studentPettyCashNotification.php: the first contact of each student's families
            case 'finance_studentPettyCashNotification':
                $parents = [];
                $students = $container->get(PettyCashGateway::class)->selectPettyCashBalanceByStudent($year)->fetchAll();
                foreach ($students as $student) {
                    foreach ($container->get(FamilyGateway::class)->selectContactPriority1AdultsByStudent($student['gibbonPersonID'])->fetchAll() as $adult) {
                        $parents[$adult['email']] = true;
                    }
                }
                answer(count($parents), count($students));

            // cli/finance_staffPettyCashNotification.php
            case 'finance_staffPettyCashNotification':
                answer(count($container->get(PettyCashGateway::class)->selectPettyCashBalanceByStaff($year)->fetchAll()));

            // cli/schoolAdmin_tutorDailyEmailSummary.php: the tutors of each form group with students, and the heads of
            // their year groups
            case 'schoolAdmin_tutorDailyEmailSummary':
                $people = [];
                $groups = query("SELECT DISTINCT e.gibbonFormGroupID, hoy.email FROM gibbonStudentEnrolment AS e
                    JOIN gibbonPerson AS p ON (p.gibbonPersonID=e.gibbonPersonID AND p.status='Full'
                        AND (p.dateStart IS NULL OR p.dateStart<=:today1) AND (p.dateEnd IS NULL OR p.dateEnd>=:today2))
                    JOIN gibbonYearGroup AS y ON (y.gibbonYearGroupID=e.gibbonYearGroupID)
                    LEFT JOIN gibbonPerson AS hoy ON (hoy.gibbonPersonID=y.gibbonPersonIDHOY)
                    WHERE e.gibbonSchoolYearID=:year", ['today1' => $today, 'today2' => $today, 'year' => $year])->fetchAll();
                foreach ($groups as $group) {
                    if (!empty($group['email'])) {
                        $people[$group['email']] = true;
                    }
                    foreach ($container->get(FormGroupGateway::class)->selectTutorsByFormGroup($group['gibbonFormGroupID'])->fetchAll() as $tutor) {
                        if ($tutor['status'] == 'Full' && !empty($tutor['email'])) {
                            $people[$tutor['email']] = true;
                        }
                    }
                }
                answer(count($people));

            // cli/schoolAdmin_parentDailyEmailSummary.php and schoolAdmin_parentWeeklyEmailSummary.php
            case 'schoolAdmin_parentDailyEmailSummary':
            case 'schoolAdmin_parentWeeklyEmailSummary':
                $people = [];
                $written = 0;
                $families = $container->get(FamilyGateway::class);
                foreach (array_keys($families->selectFamiliesWithActiveStudents($year)->fetchGrouped()) as $family) {
                    $adults = parents($families->selectAdultsByFamily($family, true)->fetchAll());
                    $written += count($adults) > 0 ? 1 : 0;
                    $people += $adults;
                }
                answer(count($people), $written);

            // cli/behaviour_letters*.php: who can get a letter with the student's next record
            case 'behaviour_lettersNegative':
            case 'behaviour_lettersPositive':
                $type = substr($argv[2], strlen('behaviour_letters'));
                $levels = levels($type);
                if (empty($levels)) {
                    answer(0, 0, 0);
                }
                $people = [];
                $students = query('SELECT gibbonPersonID FROM gibbonBehaviour WHERE gibbonSchoolYearID=:year AND type=:type
                    GROUP BY gibbonPersonID HAVING COUNT(*)>=:records', ['year' => $year, 'type' => $type, 'records' => $levels[1] - 1])->fetchAll(PDO::FETCH_COLUMN);
                foreach ($students as $student) {
                    foreach ($container->get(FamilyGateway::class)->selectFamilyAdultsByStudent($student)->fetchAll() as $adult) {
                        $people += parents([$adult]);
                    }
                }
                answer(1, count($students), count($people));
        }
        exit(1);

    // cli/behaviour_letters*.php write when a student's records reach a level and have grown since the last letter. When
    // they haven't run for a while, or the levels are lower than they were, records of months are new to them. So unless
    // they ran yesterday with the same levels, every student who has enough records first gets a starting line at
    // today's number, and nobody is written to: the last letter's own number of records, or a Warning row where there
    // is no letter. The mark (the day of the last run and the levels) is in the database, beside the letters, so a
    // restore of an older database brings its own day with it, which isn't yesterday.
    case 'starting-line':
        $type = $argv[2] ?? '';
        $day = $argv[3] ?? '';
        if (!in_array($type, ['Negative', 'Positive']) || !preg_match('/^\d{4}-\d\d-\d\d$/', $day)) {
            exit(1);
        }
        $levels = levels($type);
        if (empty($levels)) {
            answer('off');
        }
        $mark = ['scope' => 'Clouve', 'name' => 'behaviourLetters'.$type];
        $now = $day.' '.implode('/', $levels);
        $was = query('SELECT value FROM gibbonSetting WHERE scope=:scope AND name=:name', $mark)->fetchColumn();
        $yesterday = date('Y-m-d', strtotime($day.' -1 day')).' '.implode('/', $levels);
        if ($was === $now) {
            answer('kept');
        }
        $db->getConnection()->beginTransaction();
        $set = 0;
        $of = ['year' => $year, 'type' => $type];
        $students = $was === $yesterday ? [] : query('SELECT gibbonPersonID, COUNT(*) AS records FROM gibbonBehaviour
            WHERE gibbonSchoolYearID=:year AND type=:type GROUP BY gibbonPersonID', $of)->fetchAll();
        foreach ($students as $student) {
            $last = query('SELECT gibbonBehaviourLetterID, recordCountAtCreation FROM gibbonBehaviourLetter
                WHERE gibbonSchoolYearID=:year AND type=:type AND gibbonPersonID=:person ORDER BY timestamp DESC LIMIT 0, 1',
                $of + ['person' => $student['gibbonPersonID']])->fetch();
            if (!empty($last)) {
                if ($last['recordCountAtCreation'] < $student['records']) {
                    query('UPDATE gibbonBehaviourLetter SET recordCountAtCreation=:records WHERE gibbonBehaviourLetterID=:id',
                        ['records' => $student['records'], 'id' => $last['gibbonBehaviourLetterID']]);
                    ++$set;
                }
            } elseif ($student['records'] >= $levels[1] - 1) {
                $level = $student['records'] >= $levels[3] ? 3 : ($student['records'] >= $levels[2] ? 2 : 1);
                query("INSERT INTO gibbonBehaviourLetter SET gibbonSchoolYearID=:year, type=:type, gibbonPersonID=:person,
                    letterLevel=:level, status='Warning', recordCountAtCreation=:records, body='', recipientList=''",
                    $of + ['person' => $student['gibbonPersonID'], 'level' => (string) $level, 'records' => $student['records']]);
                ++$set;
            }
        }
        query("INSERT INTO gibbonSetting SET scope=:scope, name=:name, nameDisplay=:display, value=:now,
            description='The last day on which behaviour letters ran, and their levels. Clouve sets it.'
            ON DUPLICATE KEY UPDATE value=:again", $mark + ['display' => $mark['name'], 'now' => $now, 'again' => $now]);
        $db->getConnection()->commit();
        if ($was === $yesterday) {
            answer('kept');
        }
        answer('set', $set);
}
exit(1);
