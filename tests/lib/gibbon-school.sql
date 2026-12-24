-- A school with old records, on top of gibbon_demo.sql (tests/gibbon-tasks.test.sh, the site part). Every date is
-- counted back from today, in the school year that is Current.
SET SESSION sql_mode='';
SET @y := (SELECT gibbonSchoolYearID FROM gibbonSchoolYear WHERE status='Current'), @d := CURDATE();
UPDATE gibbonStudentEnrolment SET gibbonSchoolYearID=@y;
UPDATE gibbonFormGroup SET gibbonSchoolYearID=@y;
UPDATE gibbonCourse SET gibbonSchoolYearID=@y;
-- the school is open today, whatever the day
UPDATE gibbonSchoolYear SET firstDay=LEAST(firstDay, @d - INTERVAL 150 DAY), lastDay=GREATEST(lastDay, @d + INTERVAL 30 DAY) WHERE gibbonSchoolYearID=@y;
DELETE FROM gibbonSchoolYearTerm WHERE gibbonSchoolYearID=@y;
INSERT INTO gibbonSchoolYearTerm (gibbonSchoolYearID, sequenceNumber, name, nameShort, firstDay, lastDay) SELECT gibbonSchoolYearID, 900, 'All year', 'All', firstDay, lastDay FROM gibbonSchoolYear WHERE gibbonSchoolYearID=@y;
DELETE FROM gibbonSchoolYearSpecialDay;
UPDATE gibbonDaysOfWeek SET schoolDay='Y', schoolOpen='07:45:00', schoolStart='08:30:00', schoolEnd='15:30:00', schoolClose='17:00:00';
CREATE TEMPORARY TABLE s AS SELECT p.gibbonPersonID id, ROW_NUMBER() OVER (ORDER BY p.gibbonPersonID) n FROM gibbonPerson p JOIN gibbonStudentEnrolment e ON e.gibbonPersonID=p.gibbonPersonID AND e.gibbonSchoolYearID=@y WHERE p.status='Full';
CREATE TEMPORARY TABLE k AS SELECT ROW_NUMBER() OVER () k FROM gibbonPerson LIMIT 11;
-- negative behaviour records from the last four months: 60 students with 1 to 11
INSERT INTO gibbonBehaviour (gibbonSchoolYearID,date,gibbonPersonID,type,descriptor,level,comment,followup,gibbonPersonIDCreator,timestamp)
 SELECT @y, @d - INTERVAL (125 - k.k*9 - n%7) DAY, id,'Negative','Disrespectful','Stage 1','x','',1, NOW() - INTERVAL (125 - k.k*9 - n%7) DAY FROM s JOIN k ON k.k <= 1+n%11 WHERE n<=60;
-- 45 loans to 30 students, due back three months ago
INSERT INTO gibbonLibraryItem (gibbonLibraryTypeID,id,name,producer,fields,vendor,invoiceNumber,imageType,imageLocation,comment,locationDetail,ownershipType,`replacement`,physicalCondition,bookable,borrowable,status,gibbonPersonIDStatusResponsible,returnExpected)
 SELECT 1,CONCAT('B',n,'-',k.k),CONCAT('Book ',n,'-',k.k),'A','{}','','','','','','','School','N','','N','Y','On Loan',id,@d - INTERVAL 90 DAY FROM s JOIN k ON k.k <= 1+n%2 WHERE n<=30;
-- petty cash still to be repaid: 25 students and 5 staff (this table keeps the year as text, 026)
INSERT INTO gibbonFinancePettyCash (gibbonSchoolYearID,gibbonPersonID,amount,reason,timestampCreated,actionRequired,status) SELECT LPAD(@y,3,'0'),id,12.50,'Lunch',NOW() - INTERVAL 80 DAY,'Repay','Pending' FROM s WHERE n<=25;
INSERT INTO gibbonFinancePettyCash (gibbonSchoolYearID,gibbonPersonID,amount,reason,timestampCreated,actionRequired,status) SELECT LPAD(@y,3,'0'),p.gibbonPersonID,20,'Taxi',NOW() - INTERVAL 80 DAY,'Repay','Pending' FROM gibbonPerson p JOIN gibbonRole r ON r.gibbonRoleID=p.gibbonRoleIDPrimary WHERE r.category='Staff' AND p.status='Full' ORDER BY p.gibbonPersonID DESC LIMIT 5;
-- 11 students and 2 staff whose end date has passed, and 3 students whose start date has come
UPDATE gibbonPerson SET dateEnd=@d - INTERVAL 70 DAY WHERE gibbonPersonID IN (SELECT id FROM s WHERE n>380 AND n<=391);
CREATE TEMPORARY TABLE w AS SELECT p.gibbonPersonID id FROM gibbonPerson p JOIN gibbonRole r ON r.gibbonRoleID=p.gibbonRoleIDPrimary WHERE r.category='Staff' AND p.status='Full' AND p.gibbonPersonID>1 ORDER BY p.gibbonPersonID LIMIT 2;
UPDATE gibbonPerson SET dateEnd=@d - INTERVAL 5 DAY WHERE gibbonPersonID IN (SELECT id FROM w);
UPDATE gibbonPerson SET status='Expected', dateStart=@d - INTERVAL 1 DAY WHERE gibbonPersonID IN (SELECT id FROM s WHERE n>370 AND n<=373);
-- a notice for each student from seven months ago, 100 of them read, and one from last week
INSERT INTO gibbonNotification (gibbonPersonID,status,gibbonModuleID,count,text,actionLink,timestamp) SELECT id,IF(n<=100,'Archived','New'),NULL,1,'old','/x',NOW() - INTERVAL 7 MONTH FROM s;
INSERT INTO gibbonNotification (gibbonPersonID,status,gibbonModuleID,count,text,actionLink,timestamp) SELECT id,'New',NULL,1,'new','/x',NOW() - INTERVAL 7 DAY FROM s WHERE n=1;
-- 40 students absent today, and a member of staff who asked for the weekly attendance summary
INSERT INTO gibbonAttendanceLogPerson (gibbonAttendanceCodeID,gibbonPersonID,direction,type,reason,context,comment,date,gibbonPersonIDTaker,timestampTaken)
 SELECT 4,id,'Out','Absent','','Person','',@d,1,NOW() FROM s WHERE n<=40;
INSERT INTO gibbonNotificationListener (gibbonNotificationEventID,gibbonPersonID,scopeType) SELECT gibbonNotificationEventID,(SELECT gibbonPersonID FROM gibbonPerson p JOIN gibbonRole r ON r.gibbonRoleID=p.gibbonRoleIDPrimary WHERE r.category='Staff' AND p.status='Full' AND p.email<>'' AND p.gibbonPersonID>1 AND p.dateEnd IS NULL ORDER BY p.gibbonPersonID DESC LIMIT 1),'All' FROM gibbonNotificationEvent WHERE event='Weekly Attendance Summary';
UPDATE gibbonSetting SET value='Y' WHERE name='enableNegativeBehaviourLetters';
UPDATE gibbonSetting SET value='N' WHERE name='enablePositiveBehaviourLetters';
