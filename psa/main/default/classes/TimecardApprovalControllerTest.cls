/**
 * Tests for TimecardApprovalController.
 *
 * COVERAGE GAP, AND WHY IT IS HERE
 * --------------------------------
 * This org has no active approval process on Timecard__c (SELECT Id FROM
 * ProcessDefinition returns nothing), and an approval process cannot be created
 * through the Tooling or Metadata surfaces used to build this feature: somebody
 * has to define and activate it in Setup > Approval Processes.
 *
 * Until that happens, any call that reaches Approval.process() throws
 * 'No applicable approval process was found.', and ProcessInstanceWorkitem rows
 * cannot be created at all - the object is read-only to Apex. So the following
 * paths are genuinely untestable today and are deliberately NOT faked here:
 *
 *   - getPendingApprovals() past the early return: the key-prefix match, the
 *     bulk Timecard__c query, and the PendingApproval mapping.
 *   - approve() and reject() past their input guards, i.e. the
 *     ProcessWorkitemRequest building and the submit() result accounting.
 *
 * Once an approval process on Timecard__c is active, add:
 *   - approvesAWholeBatch()        submit two timecards, approve both workitems,
 *                                  assert Status__c = 'Approved' on both.
 *   - approvePartialFailure()      approve one live workitem plus one already
 *                                  decided, assert the AuraHandledException names
 *                                  '1 went through, 1 did not'.
 *   - rejectSendsTheWeekBack()     reject with a comment, assert Status__c =
 *                                  'Rejected' and the comment lands on the
 *                                  ProcessInstanceStep.
 *   - pendingApprovalsListsTheWeek() submit as an engineer, run as the delivery
 *                                  manager, assert one row with the right
 *                                  resource, project, practice, margin and
 *                                  billable split.
 *
 * What is tested below runs green on today's org: the input guards, the
 * mandatory-reject-comment rule, the empty-queue path, and the non-billable
 * arithmetic the component colours its warnings from.
 */
@isTest
private class TimecardApprovalControllerTest {

    @isTest
    static void emptyQueueReturnsAnEmptyListNotNull() {
        Test.startTest();
        List<TimecardApprovalController.PendingApproval> rows =
            TimecardApprovalController.getPendingApprovals();
        Test.stopTest();

        System.assertNotEquals(null, rows, 'Should hand back a list, never null.');
        System.assertEquals(0, rows.size(),
            'No approval process is active, so nothing can be pending.');
    }

    @isTest
    static void approveRejectsANullList() {
        String message;
        try {
            TimecardApprovalController.approve(null, 'fine by me');
            System.assert(false, 'A null list should not have been accepted.');
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        System.assertEquals('Pick at least one week to approve.', message);
    }

    @isTest
    static void approveRejectsAnEmptyList() {
        String message;
        try {
            TimecardApprovalController.approve(new List<Id>(), null);
            System.assert(false, 'An empty list should not have been accepted.');
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        System.assertEquals('Pick at least one week to approve.', message);
    }

    /** A list of nothing but nulls is empty once filtered, and must say so. */
    @isTest
    static void approveRejectsAListOfNulls() {
        String message;
        try {
            TimecardApprovalController.approve(new List<Id>{ null, null }, 'ok');
            System.assert(false, 'A list holding only nulls should not have been accepted.');
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        System.assertEquals('Pick at least one week to approve.', message);
    }

    @isTest
    static void rejectRejectsANullWorkitem() {
        String message;
        try {
            TimecardApprovalController.reject(null, 'hours look wrong');
            System.assert(false, 'A null workitem should not have been accepted.');
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        System.assertEquals('No week was picked to reject.', message);
    }

    @isTest
    static void rejectDemandsAComment() {
        Id anyWorkitem = fakeWorkitemId();
        String expected =
            'Tell the engineer why the week is being rejected, so they know what to fix.';

        String onNull;
        try {
            TimecardApprovalController.reject(anyWorkitem, null);
            System.assert(false, 'A null comment should have been refused.');
        } catch (AuraHandledException e) {
            onNull = e.getMessage();
        }
        System.assertEquals(expected, onNull, 'A null comment must be refused.');

        String onEmpty;
        try {
            TimecardApprovalController.reject(anyWorkitem, '');
            System.assert(false, 'An empty comment should have been refused.');
        } catch (AuraHandledException e) {
            onEmpty = e.getMessage();
        }
        System.assertEquals(expected, onEmpty, 'An empty comment must be refused.');

        String onWhitespace;
        try {
            TimecardApprovalController.reject(anyWorkitem, '    \n  ');
            System.assert(false, 'A whitespace-only comment should have been refused.');
        } catch (AuraHandledException e) {
            onWhitespace = e.getMessage();
        }
        System.assertEquals(expected, onWhitespace,
            'Spaces and newlines are not a reason; they must be refused too.');
    }

    /**
     * The non-billable split is what the delivery manager actually scans the screen
     * for, so the arithmetic is asserted directly rather than inferred from the UI.
     */
    @isTest
    static void nonBillableArithmetic() {
        System.assertEquals(8, TimecardApprovalController.nonBillable(40, 32),
            'Forty hours with thirty-two billable leaves eight.');
        System.assertEquals(0, TimecardApprovalController.nonBillable(40, 40),
            'A fully billable week leaves nothing.');
        System.assertEquals(40, TimecardApprovalController.nonBillable(40, null),
            'A null billable roll-up means none of it is billable.');
        System.assertEquals(0, TimecardApprovalController.nonBillable(null, null),
            'An untouched timecard is zero, not null.');
        System.assertEquals(0, TimecardApprovalController.nonBillable(null, 12),
            'A null total cannot produce a negative gap.');
        System.assertEquals(0, TimecardApprovalController.nonBillable(30, 36),
            'Billable above total is nonsense, but it must not render as a negative.');
        System.assertEquals(0.5, TimecardApprovalController.nonBillable(7.5, 7),
            'Half hours survive the subtraction.');
    }

    /** A syntactically valid ProcessInstanceWorkitem Id that points at nothing. */
    private static Id fakeWorkitemId() {
        String prefix = ProcessInstanceWorkitem.SObjectType.getDescribe().getKeyPrefix();
        return Id.valueOf(prefix + '000000000001AAA');
    }
}