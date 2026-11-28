/**
 * Tests for TimesheetController.
 *
 * Everything runs as a delivery login whose contact is wired to it, because the
 * controller resolves the resource from UserInfo.getUserId() and there is no
 * other way in. The user is created inside System.runAs to keep the setup clear
 * of a mixed DML error.
 *
 * Timecard_Weekly_Approval is active in this org, so submitWeek is covered end
 * to end. If it is ever deactivated, testSubmitWeekSendsEveryProject and
 * testWorkPlannerSubmitsEveryProject will fail on the approval leg rather than
 * on the status update, and the queued assertions are the ones to relax.
 */
@isTest
private class TimesheetControllerTest {

    private static final String FIRST_PROJECT = 'Managed Rollout';
    private static final String SECOND_PROJECT = 'Second Rollout';

    @testSetup
    static void setup() {
        User admin = new User(Id = UserInfo.getUserId());
        User manager;
        User engineer;
        System.runAs(admin) {
            manager = PSA_TestDataFactory.deliveryUser('mgr', true);
            engineer = PSA_TestDataFactory.deliveryUser('eng', false);
        }

        Account hospital = PSA_TestDataFactory.hospital('CuraNova Test Hospital');
        PSA_TestDataFactory.engineerFor(hospital, 'Sheet', engineer.Id);
        Contact resource = [SELECT Id FROM Contact WHERE LastName = 'Sheet' LIMIT 1];

        Project__c first = PSA_TestDataFactory.projectWithManager(hospital, 100000, manager.Id);
        Project__c second = PSA_TestDataFactory.projectWithManager(hospital, 50000, manager.Id);
        second.Name = SECOND_PROJECT;
        update second;

        // Built here rather than through PSA_TestDataFactory.assignment, which books
        // a full 40 hours a week. Two of those overlapping would commit 80 against a
        // capacity of 40 and the over-allocation validation rule rejects the insert.
        // Half a week each is what a split week actually looks like anyway.
        insert new List<Assignment__c>{
            new Assignment__c(Project__c = first.Id, Contact__c = resource.Id,
                Start_Date__c = first.Start_Date__c, End_Date__c = first.End_Date__c,
                Hours_Per_Week__c = 20, Bill_Rate__c = 90, Cost_Rate__c = 45,
                Status__c = 'Confirmed'),
            new Assignment__c(Project__c = second.Id, Contact__c = resource.Id,
                Start_Date__c = second.Start_Date__c, End_Date__c = second.End_Date__c,
                Hours_Per_Week__c = 20, Bill_Rate__c = 90, Cost_Rate__c = 45,
                Status__c = 'Confirmed')};
    }

    private static User engineer() {
        return [SELECT Id FROM User WHERE LastName = 'eng' LIMIT 1];
    }

    private static User manager() {
        return [SELECT Id FROM User WHERE LastName = 'mgr' LIMIT 1];
    }

    private static Date monday() {
        return PSA_TestDataFactory.mondayOf(Date.today());
    }

    private static Assignment__c assignmentOn(String projectName) {
        return [SELECT Id, Project__c FROM Assignment__c
                WHERE Project__r.Name = :projectName LIMIT 1];
    }

    /** One cell of one row of one project, serialized the way the component sends it. */
    private static Map<String, Object> cell(Date day, Decimal hours) {
        return new Map<String, Object>{
            'dateText' => String.valueOf(day), 'hours' => hours};
    }

    private static Map<String, Object> project(Assignment__c a, Boolean billable,
            List<Object> cells) {
        return new Map<String, Object>{
            'projectId' => a.Project__c,
            'rows' => new List<Object>{
                new Map<String, Object>{
                    'assignmentId' => a.Id,
                    'billable' => billable,
                    'notes' => 'Pump commissioning',
                    'cells' => cells}}};
    }

    private static String payload(List<Object> projects) {
        return JSON.serialize(new Map<String, Object>{'projects' => projects});
    }

    private static TimesheetController.ProjectGroup groupFor(
            TimesheetController.Week week, String projectName) {
        for (TimesheetController.ProjectGroup g : week.projects) {
            if (g.projectName == projectName) return g;
        }
        return null;
    }

    /* ------------------------------------------------------------- */

    @isTest
    static void testNoLinkedResourceIsRefused() {
        String message;
        System.runAs(manager()) {
            Test.startTest();
            try {
                TimesheetController.getMyWeek(String.valueOf(Date.today()));
                System.assert(false, 'A login with no resource contact should be refused.');
            } catch (AuraHandledException e) {
                message = e.getMessage();
            }
            Test.stopTest();
        }
        System.assert(message != null, 'An AuraHandledException was expected.');
        System.assert(message.contains('not linked to a delivery resource'),
            'The message should say the login has no resource: ' + message);
    }

    @isTest
    static void testWeekAlwaysStartsOnMonday() {
        TimesheetController.Week week;
        System.runAs(engineer()) {
            Test.startTest();
            // A Thursday, which Date.toStartOfWeek() would pull back to the Sunday
            // under en_US. The week must still begin on the Monday.
            week = TimesheetController.getMyWeek('2026-11-26');
            Test.stopTest();
        }
        System.assertEquals(Date.newInstance(2026, 11, 23), week.weekStart,
            'The week should be pinned to the Monday.');
        System.assertEquals(7, week.days.size(), 'A week has seven days.');
        System.assertEquals('Mon', week.days[0].weekday, 'The first column is Monday.');
        System.assertEquals('Sun', week.days[6].weekday, 'The last column is Sunday.');
    }

    @isTest
    static void testEmptyWeekHasNoProjects() {
        TimesheetController.Week week;
        System.runAs(engineer()) {
            Test.startTest();
            // Well past the end of every assignment in the setup.
            week = TimesheetController.getMyWeek(String.valueOf(Date.today().addDays(400)));
            Test.stopTest();
        }
        System.assertEquals(0, week.projects.size(),
            'Nothing is booked that far out, so there is nothing to record.');
        System.assertEquals(0, week.grandTotal, 'An empty week totals nothing.');
        System.assertEquals(false, week.anythingSubmittable,
            'There is nothing to submit on an empty week.');
    }

    @isTest
    static void testWeekListsConfirmedAssignments() {
        TimesheetController.Week week;
        System.runAs(engineer()) {
            Test.startTest();
            week = TimesheetController.getMyWeek(String.valueOf(monday()));
            Test.stopTest();
        }
        System.assertEquals(2, week.projects.size(),
            'Both confirmed bookings fall in this week.');
        for (TimesheetController.ProjectGroup g : week.projects) {
            System.assertEquals(true, g.editable, 'A week with no timecard is editable.');
            System.assertEquals('Not started', g.status,
                'No timecard exists yet for ' + g.projectName);
            System.assertEquals(1, g.rows.size(), 'One assignment per project.');
            System.assertEquals(7, g.rows[0].days.size(), 'Seven cells on the row.');
        }
    }

    @isTest
    static void testSaveCreatesDraftAndHoursReadBack() {
        Assignment__c a = assignmentOn(FIRST_PROJECT);
        Date week = monday();
        TimesheetController.Week saved;

        System.runAs(engineer()) {
            Test.startTest();
            saved = TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(a, true, new List<Object>{
                    cell(week, 8), cell(week.addDays(1), 7.5)})}));
            Test.stopTest();
        }

        TimesheetController.ProjectGroup g = groupFor(saved, FIRST_PROJECT);
        System.assertNotEquals(null, g, 'The saved project should come back.');
        System.assertEquals('Draft', g.status, 'A new timecard starts as Draft.');
        System.assertEquals(15.5, g.projectTotal, 'Both days should be counted.');
        System.assertEquals(15.5, saved.grandTotal, 'The grand total follows the project.');
        System.assertEquals(8, g.rows[0].days[0].hours, 'Monday holds 8 hours.');
        System.assertEquals(7.5, g.rows[0].days[1].hours, 'Tuesday holds 7.5 hours.');

        List<Timecard__c> cards = [SELECT Id, Status__c, Week_Start_Date__c
                                   FROM Timecard__c WHERE Project__c = :a.Project__c];
        System.assertEquals(1, cards.size(), 'One timecard per project per week.');
        System.assertEquals(week, cards[0].Week_Start_Date__c, 'Pinned to the Monday.');
        System.assertEquals(2, [SELECT COUNT() FROM Timecard_Entry__c
                                WHERE Timecard__c = :cards[0].Id],
            'Only the two non-zero cells become entries.');
        System.assertEquals(0, [SELECT COUNT() FROM Timecard_Entry__c
                                WHERE Timecard__c = :cards[0].Id AND Hours__c = 0],
            'A blank day should leave no entry behind.');
    }

    @isTest
    static void testSaveUpdatesAnExistingEntry() {
        Assignment__c a = assignmentOn(FIRST_PROJECT);
        Date week = monday();
        TimesheetController.Week second;

        System.runAs(engineer()) {
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(a, true, new List<Object>{cell(week, 8)})}));

            Test.startTest();
            second = TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(a, false, new List<Object>{cell(week, 6)})}));
            Test.stopTest();
        }

        TimesheetController.ProjectGroup g = groupFor(second, FIRST_PROJECT);
        System.assertEquals(6, g.projectTotal, 'The edit should replace the hours.');
        System.assertEquals(false, g.rows[0].billable, 'The billable flag should follow.');

        List<Timecard_Entry__c> entries = [SELECT Hours__c, Billable__c, Notes__c
                                          FROM Timecard_Entry__c
                                          WHERE Assignment__c = :a.Id];
        System.assertEquals(1, entries.size(), 'The entry is updated, not duplicated.');
        System.assertEquals(6, entries[0].Hours__c, 'The hours should be 6 now.');
        System.assertEquals(false, entries[0].Billable__c, 'The flag should be off.');
    }

    @isTest
    static void testClearingHoursDeletesTheEntry() {
        Assignment__c a = assignmentOn(FIRST_PROJECT);
        Date week = monday();

        System.runAs(engineer()) {
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(a, true, new List<Object>{cell(week, 8)})}));
            System.assertEquals(1, [SELECT COUNT() FROM Timecard_Entry__c
                                    WHERE Assignment__c = :a.Id],
                'The first save should create the entry.');

            Test.startTest();
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(a, true, new List<Object>{cell(week, 0)})}));
            Test.stopTest();
        }

        System.assertEquals(0, [SELECT COUNT() FROM Timecard_Entry__c
                                WHERE Assignment__c = :a.Id],
            'A cell cleared to zero should remove the entry, not leave a 0-hour line.');
        System.assertEquals(1, [SELECT COUNT() FROM Timecard__c
                                WHERE Project__c = :a.Project__c],
            'The timecard itself stays, so the week can be edited again.');
    }

    @isTest
    static void testHoursOverADayAreRefused() {
        Assignment__c a = assignmentOn(FIRST_PROJECT);
        Date week = monday();
        String message;

        System.runAs(engineer()) {
            Test.startTest();
            try {
                TimesheetController.saveWeek(String.valueOf(week), payload(
                    new List<Object>{project(a, true, new List<Object>{cell(week, 88)})}));
                System.assert(false, '88 hours in a day should be refused.');
            } catch (AuraHandledException e) {
                message = e.getMessage();
            }
            Test.stopTest();
        }
        System.assert(message != null && message.contains('more than'),
            'The message should name the daily cap: ' + message);
        System.assertEquals(0, [SELECT COUNT() FROM Timecard_Entry__c],
            'A refused save should write no hours at all.');
    }

    @isTest
    static void testSubmittedWeekCannotBeEdited() {
        Assignment__c a = assignmentOn(FIRST_PROJECT);
        Date week = monday();
        Contact resource = [SELECT Id FROM Contact WHERE LastName = 'Sheet' LIMIT 1];

        // Inserted already submitted: beforeUpdate is what stamps the approver, so
        // this sets the locked state up without routing an approval.
        insert new Timecard__c(Project__c = a.Project__c, Contact__c = resource.Id,
            Week_Start_Date__c = week, Status__c = 'Submitted');

        String message;
        System.runAs(engineer()) {
            Test.startTest();
            try {
                TimesheetController.saveWeek(String.valueOf(week), payload(
                    new List<Object>{project(a, true, new List<Object>{cell(week, 8)})}));
                System.assert(false, 'A submitted week should not accept edits.');
            } catch (AuraHandledException e) {
                message = e.getMessage();
            }
            Test.stopTest();
        }

        System.assert(message != null, 'An AuraHandledException was expected.');
        System.assert(message.contains('already submitted'),
            'The refusal should say the week is submitted: ' + message);
        System.assertEquals(0, [SELECT COUNT() FROM Timecard_Entry__c],
            'Nothing should have been written.');
    }

    @isTest
    static void testLockedWeekRendersReadOnly() {
        Date week = monday();
        Contact resource = [SELECT Id FROM Contact WHERE LastName = 'Sheet' LIMIT 1];
        Assignment__c a = assignmentOn(FIRST_PROJECT);

        insert new Timecard__c(Project__c = a.Project__c, Contact__c = resource.Id,
            Week_Start_Date__c = week, Status__c = 'Approved');

        TimesheetController.Week read;
        System.runAs(engineer()) {
            Test.startTest();
            read = TimesheetController.getMyWeek(String.valueOf(week));
            Test.stopTest();
        }

        TimesheetController.ProjectGroup locked = groupFor(read, FIRST_PROJECT);
        System.assertEquals('Approved', locked.status, 'The status should come through.');
        System.assertEquals(false, locked.editable, 'An approved week is read-only.');
        System.assert(locked.lockNote != null && locked.lockNote.contains('approved'),
            'The lock note should explain why: ' + locked.lockNote);

        TimesheetController.ProjectGroup open = groupFor(read, SECOND_PROJECT);
        System.assertEquals(true, open.editable,
            'The other project is untouched and still editable.');
    }

    @isTest
    static void testTwoProjectsInOneWeekBecomeTwoTimecards() {
        Assignment__c first = assignmentOn(FIRST_PROJECT);
        Assignment__c second = assignmentOn(SECOND_PROJECT);
        Date week = monday();
        TimesheetController.Week saved;

        System.runAs(engineer()) {
            Test.startTest();
            saved = TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{
                    project(first, true, new List<Object>{cell(week, 5)}),
                    project(second, true, new List<Object>{cell(week, 3)})}));
            Test.stopTest();
        }

        System.assertEquals(2, saved.projects.size(), 'Both projects come back.');
        System.assertEquals(8, saved.grandTotal, 'The grand total spans both projects.');
        System.assertEquals(5, groupFor(saved, FIRST_PROJECT).projectTotal,
            'The first project keeps its own five hours.');
        System.assertEquals(3, groupFor(saved, SECOND_PROJECT).projectTotal,
            'The second project keeps its own three hours.');

        List<Timecard__c> cards = [SELECT Id, Project__c, Status__c FROM Timecard__c
                                   WHERE Week_Start_Date__c = :week];
        System.assertEquals(2, cards.size(),
            'One timecard per project per week, not one per week.');
        Set<Id> projectIds = new Set<Id>();
        for (Timecard__c t : cards) projectIds.add(t.Project__c);
        System.assertEquals(2, projectIds.size(), 'The two cards point at two projects.');
    }

    @isTest
    static void testSubmitWithNothingSavedIsRefused() {
        String message;
        System.runAs(engineer()) {
            Test.startTest();
            try {
                TimesheetController.submitWeek(String.valueOf(monday()));
                System.assert(false, 'There is no timecard to submit.');
            } catch (AuraHandledException e) {
                message = e.getMessage();
            }
            Test.stopTest();
        }
        System.assert(message != null && message.contains('no timecard'),
            'The refusal should say there is nothing saved: ' + message);
    }

    @isTest
    static void testSubmitWeekSendsEveryProject() {
        Assignment__c first = assignmentOn(FIRST_PROJECT);
        Assignment__c second = assignmentOn(SECOND_PROJECT);
        Date week = monday();
        List<TimesheetController.SubmitResult> results;

        System.runAs(engineer()) {
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{
                    project(first, true, new List<Object>{cell(week, 8)}),
                    project(second, true, new List<Object>{cell(week, 4)})}));

            Test.startTest();
            results = TimesheetController.submitWeek(String.valueOf(week));
            Test.stopTest();
        }

        System.assertEquals(2, results.size(),
            'Both projects should be reported on, not just the first.');
        for (TimesheetController.SubmitResult r : results) {
            System.assertEquals('Submitted', r.status,
                r.projectName + ' should be marked submitted.');
            System.assertEquals(true, r.queued,
                r.projectName + ' should have reached an approver: ' + r.message);
        }

        Id managerId = manager().Id;
        List<Timecard__c> cards = [SELECT Status__c, Approver__c FROM Timecard__c
                                   WHERE Week_Start_Date__c = :week];
        System.assertEquals(2, cards.size(), 'Two timecards for the week.');
        for (Timecard__c t : cards) {
            System.assertEquals('Submitted', t.Status__c,
                'Neither project should be left behind in Draft.');
            System.assertEquals(managerId, t.Approver__c,
                'The trigger should have stamped the delivery manager.');
        }
    }

    @isTest
    static void testSubmitTwiceIsRefused() {
        Assignment__c first = assignmentOn(FIRST_PROJECT);
        Date week = monday();
        String message;

        System.runAs(engineer()) {
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{project(first, true, new List<Object>{cell(week, 8)})}));
            TimesheetController.submitWeek(String.valueOf(week));

            Test.startTest();
            try {
                TimesheetController.submitWeek(String.valueOf(week));
                System.assert(false, 'A submitted week should not go twice.');
            } catch (AuraHandledException e) {
                message = e.getMessage();
            }
            Test.stopTest();
        }
        System.assert(message != null && message.contains('already been submitted'),
            'The refusal should say it is already gone: ' + message);
    }

    /**
     * The bug this build was asked to fix: the Work Planner used to query the week
     * with LIMIT 1 and submit whichever timecard came back first.
     */
    @isTest
    static void testWorkPlannerSubmitsEveryProject() {
        Assignment__c first = assignmentOn(FIRST_PROJECT);
        Assignment__c second = assignmentOn(SECOND_PROJECT);
        Date week = monday();
        WorkPlannerController.SubmitOutcome outcome;

        System.runAs(engineer()) {
            TimesheetController.saveWeek(String.valueOf(week), payload(
                new List<Object>{
                    project(first, true, new List<Object>{cell(week, 8)}),
                    project(second, true, new List<Object>{cell(week, 2)})}));

            Test.startTest();
            outcome = WorkPlannerController.submitWeekForApproval(String.valueOf(week));
            Test.stopTest();
        }

        System.assertEquals('Submitted', outcome.status, 'The week went out.');
        System.assertEquals(true, outcome.queued,
            'Every project should have been queued: ' + outcome.message);

        System.assertEquals(0, [SELECT COUNT() FROM Timecard__c
                                WHERE Week_Start_Date__c = :week AND Status__c = 'Draft'],
            'No project may be left sitting in Draft after a submit.');
        System.assertEquals(2, [SELECT COUNT() FROM Timecard__c
                                WHERE Week_Start_Date__c = :week
                                  AND Status__c = 'Submitted'],
            'Both projects should be submitted.');
    }

    @isTest
    static void testBlankAndRubbishInputAreHandled() {
        TimesheetController.Week blankWeek;
        TimesheetController.Week noPayload;
        String badDate;

        System.runAs(engineer()) {
            Test.startTest();
            // A blank week falls back to today, pinned to the Monday.
            blankWeek = TimesheetController.getMyWeek(null);
            // A blank payload is a no-op rather than a wipe.
            noPayload = TimesheetController.saveWeek(String.valueOf(monday()), '   ');
            try {
                TimesheetController.getMyWeek('not-a-date');
                System.assert(false, 'Rubbish should not be read as a week.');
            } catch (AuraHandledException e) {
                badDate = e.getMessage();
            }
            Test.stopTest();
        }

        System.assertEquals(monday(), blankWeek.weekStart,
            'A blank week start should mean this week.');
        System.assertEquals(2, noPayload.projects.size(),
            'An empty payload still returns the week.');
        System.assertEquals(0, [SELECT COUNT() FROM Timecard__c],
            'An empty payload should not create a timecard.');
        System.assert(badDate != null && badDate.contains('not a date'),
            'The message should name the problem: ' + badDate);
    }
}