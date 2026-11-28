/**
 * Covers the approval leg of the timecard flow: who gets asked, what happens when
 * nobody is accountable for a project, and who may still touch locked hours.
 */
@isTest
private class TimecardApprovalTest {

    private static final Date MANAGED_WEEK = Date.newInstance(2026, 3, 2);
    private static final Date ORPHAN_WEEK = Date.newInstance(2026, 3, 9);

    @testSetup
    static void setup() {
        // A login and ordinary records cannot share one transaction. runAs resets the
        // DML type for its block, which is the only way to seed both here.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            PSA_TestDataFactory.deliveryUser('approver', true);
        }

        Account hospital = PSA_TestDataFactory.hospital('CuraNova Test Hospital');
        Contact engineer = PSA_TestDataFactory.engineerFor(
            hospital, 'Kulkarni', UserInfo.getUserId());

        Project__c managed = PSA_TestDataFactory.projectWithManager(
            hospital, 500000, UserInfo.getUserId());
        Project__c orphan = PSA_TestDataFactory.project(hospital, 250000);

        PSA_TestDataFactory.assignment(managed, engineer, 90, 45);
        PSA_TestDataFactory.timecardForWeek(managed, engineer, 'Draft', MANAGED_WEEK);
        PSA_TestDataFactory.timecardForWeek(orphan, engineer, 'Draft', ORPHAN_WEEK);
    }

    private static Timecard__c cardForWeek(Date wk) {
        return [SELECT Id, Status__c, Approver__c, Project__c, Week_Start_Date__c
                FROM Timecard__c
                WHERE Week_Start_Date__c = :PSA_TestDataFactory.mondayOf(wk)
                LIMIT 1];
    }

    private static Timecard_Entry__c lineFor(Timecard__c card) {
        Assignment__c a = [SELECT Id FROM Assignment__c LIMIT 1];
        return new Timecard_Entry__c(
            Timecard__c = card.Id, Assignment__c = a.Id,
            Entry_Date__c = card.Week_Start_Date__c, Hours__c = 8, Billable__c = true);
    }

    private static User approverUser() {
        return [SELECT Id FROM User WHERE Username LIKE 'psa.approver.%' LIMIT 1];
    }

    @isTest
    static void submittingStampsTheProjectDeliveryManager() {
        Timecard__c card = cardForWeek(MANAGED_WEEK);

        Test.startTest();
        card.Status__c = 'Submitted';
        update card;
        Test.stopTest();

        Timecard__c saved = [SELECT Status__c, Approver__c FROM Timecard__c WHERE Id = :card.Id];
        System.assertEquals('Submitted', saved.Status__c, 'The submit should have gone through.');
        System.assertEquals(UserInfo.getUserId(), saved.Approver__c,
            'The approver should be the delivery manager named on the deployment project.');
    }

    @isTest
    static void submittingWithoutADeliveryManagerIsRefused() {
        Timecard__c card = cardForWeek(ORPHAN_WEEK);
        card.Status__c = 'Submitted';

        Boolean refused = false;
        String message = '';
        Test.startTest();
        try {
            update card;
        } catch (DmlException e) {
            refused = true;
            message = e.getDmlMessage(0);
        }
        Test.stopTest();

        System.assert(refused,
            'A project with nobody accountable for it must not accept a submit.');
        System.assert(message.contains('no Delivery Manager'),
            'The engineer should be told what is missing. Got: ' + message);

        Timecard__c saved = [SELECT Status__c, Approver__c FROM Timecard__c WHERE Id = :card.Id];
        System.assertEquals('Draft', saved.Status__c,
            'A refused submit must leave the timecard where it was.');
        System.assertEquals(null, saved.Approver__c, 'Nothing should have been stamped.');
    }

    @isTest
    static void lockedEntriesAreClosedToAnyoneWithoutThePermission() {
        Timecard__c card = cardForWeek(MANAGED_WEEK);

        Timecard_Entry__c existing = lineFor(card);
        insert existing;

        card.Status__c = 'Submitted';
        update card;

        Test.startTest();

        String insertMessage = '';
        try {
            insert lineFor(card);
            System.assert(false, 'Adding a line to a submitted timecard should be refused.');
        } catch (DmlException e) {
            insertMessage = e.getDmlMessage(0);
        }

        String updateMessage = '';
        try {
            existing.Hours__c = 2;
            update existing;
            System.assert(false, 'Rewriting a line on a submitted timecard should be refused.');
        } catch (DmlException e) {
            updateMessage = e.getDmlMessage(0);
        }

        String deleteMessage = '';
        try {
            delete existing;
            System.assert(false, 'Deleting a line on a submitted timecard should be refused.');
        } catch (DmlException e) {
            deleteMessage = e.getDmlMessage(0);
        }

        Test.stopTest();

        System.assert(insertMessage.contains('submitted'),
            'The message should name the status. Got: ' + insertMessage);
        System.assert(updateMessage.contains('submitted'),
            'The message should name the status. Got: ' + updateMessage);
        System.assert(deleteMessage.contains('submitted'),
            'The message should name the status. Got: ' + deleteMessage);

        System.assertEquals(1,
            [SELECT COUNT() FROM Timecard_Entry__c WHERE Timecard__c = :card.Id],
            'Nothing should have been added or removed.');
    }

    @isTest
    static void theApproverMayStillCorrectALockedTimecard() {
        Timecard__c card = cardForWeek(MANAGED_WEEK);
        card.Status__c = 'Submitted';
        update card;

        User approver = approverUser();
        Timecard_Entry__c correction = lineFor(card);

        Test.startTest();
        System.runAs(approver) {
            insert correction;
        }
        Test.stopTest();

        System.assertNotEquals(null, correction.Id,
            'The Approve Timecards permission should let an approver fix a locked line.');
        System.assertEquals(1,
            [SELECT COUNT() FROM Timecard_Entry__c WHERE Timecard__c = :card.Id],
            'The approver line should have been written.');
    }

    @isTest
    static void theWorkPlannerSubmitsTheRunningUsersWeek() {
        Test.startTest();
        WorkPlannerController.SubmitOutcome outcome =
            WorkPlannerController.submitWeekForApproval(String.valueOf(MANAGED_WEEK));
        Test.stopTest();

        System.assertNotEquals(null, outcome.timecardId, 'The week should have been resolved.');
        System.assertEquals('Submitted', outcome.status, 'The week should be marked submitted.');
        System.assert(String.isNotBlank(outcome.message),
            'The outcome must say what became of the approval request.');

        Timecard__c saved = [SELECT Status__c, Approver__c FROM Timecard__c
                             WHERE Id = :outcome.timecardId];
        System.assertEquals('Submitted', saved.Status__c, 'The status should be persisted.');
        System.assertEquals(UserInfo.getUserId(), saved.Approver__c,
            'Submitting through the planner should stamp the approver too.');
    }

    @isTest
    static void theWorkPlannerRefusesALoginWithNoResourceRecord() {
        User approver = approverUser();
        Boolean refused = false;

        Test.startTest();
        System.runAs(approver) {
            try {
                WorkPlannerController.submitWeekForApproval(String.valueOf(MANAGED_WEEK));
            } catch (Exception e) {
                refused = true;
            }
        }
        Test.stopTest();

        System.assert(refused, 'A login with no resource contact cannot submit a week.');
    }

    @isTest
    static void theBypassSilencesTheLockGuard() {
        Timecard__c card = cardForWeek(MANAGED_WEEK);
        card.Status__c = 'Submitted';
        update card;

        PSA_Settings__c settings = PSA_Settings__c.getOrgDefaults();
        settings.Bypass_Triggers__c = true;
        upsert settings;

        Timecard_Entry__c loaded = lineFor(card);

        Test.startTest();
        insert loaded;
        Test.stopTest();

        System.assertNotEquals(null, loaded.Id,
            'A data load with the bypass on should not be stopped by the lock guard.');
    }
}