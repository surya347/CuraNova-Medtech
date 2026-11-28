/**
 * The timecards waiting in the running user's approval queue, and the two things
 * a delivery manager does with them: wave a batch through, or send one back.
 *
 * Two queries, never one per row. An approver with thirty weeks waiting would
 * otherwise spend thirty of the hundred SOQL calls a transaction gets.
 */
public with sharing class TimecardApprovalController {

    /** One week awaiting a decision, flattened for the component. */
    public class PendingApproval {
        @AuraEnabled public Id workitemId;
        @AuraEnabled public Id timecardId;
        @AuraEnabled public String resourceName;
        @AuraEnabled public String projectName;
        @AuraEnabled public String practice;
        @AuraEnabled public Date weekStart;
        @AuraEnabled public Decimal totalHours;
        @AuraEnabled public Decimal billableHours;
        @AuraEnabled public Decimal projectMarginPercent;
        @AuraEnabled public Decimal nonBillableHours;
    }

    /**
     * An AuraHandledException built so the text survives in both directions.
     *
     * The constructor argument is what the component shows; setMessage is what
     * getMessage() returns, and without it the message is replaced by
     * 'Script-thrown exception' in debug logs and in Apex callers.
     */
    private static AuraHandledException refuse(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /**
     * Hours the client will not be billed for. Either roll-up can be null before
     * any entry exists, and a hand-edited billable roll-up could in theory exceed
     * the total, which would read as a negative and confuse the person scanning it.
     */
    @TestVisible
    private static Decimal nonBillable(Decimal total, Decimal billable) {
        Decimal t = (total == null) ? 0 : total;
        Decimal b = (billable == null) ? 0 : billable;
        Decimal gap = t - b;
        return (gap < 0) ? 0 : gap;
    }

    /**
     * Timecards sitting on the running user's desk.
     *
     * The workitem query is not filtered to Timecard__c in SOQL: TargetObjectId is
     * polymorphic, so the type is settled in memory against the object's key prefix
     * rather than against a hard-coded three characters.
     */
    @AuraEnabled(cacheable=true)
    public static List<PendingApproval> getPendingApprovals() {
        List<PendingApproval> pending = new List<PendingApproval>();

        String timecardPrefix = Timecard__c.SObjectType.getDescribe().getKeyPrefix();

        Map<Id, Id> workitemByTimecard = new Map<Id, Id>();
        for (ProcessInstanceWorkitem w : [
                SELECT Id, ProcessInstance.TargetObjectId
                FROM ProcessInstanceWorkitem
                WHERE ActorId = :UserInfo.getUserId()
                ORDER BY CreatedDate
                LIMIT 2000]) {
            Id target = w.ProcessInstance.TargetObjectId;
            if (target == null) continue;
            if (String.valueOf(target).substring(0, 3) != timecardPrefix) continue;
            workitemByTimecard.put(target, w.Id);
        }
        if (workitemByTimecard.isEmpty()) return pending;

        for (Timecard__c t : [
                SELECT Id, Week_Start_Date__c, Total_Hours__c, Billable_Hours__c, Status__c,
                       Contact__r.Name, Project__r.Name, Project__r.Practice__c,
                       Project__r.MarginPercentage__c
                FROM Timecard__c
                WHERE Id IN :workitemByTimecard.keySet()
                ORDER BY Week_Start_Date__c DESC, Contact__r.Name]) {
            PendingApproval row = new PendingApproval();
            row.workitemId = workitemByTimecard.get(t.Id);
            row.timecardId = t.Id;
            row.resourceName = (t.Contact__r == null) ? 'Unnamed resource' : t.Contact__r.Name;
            row.projectName = (t.Project__r == null) ? 'No project' : t.Project__r.Name;
            row.practice = (t.Project__r == null) ? null : t.Project__r.Practice__c;
            row.weekStart = t.Week_Start_Date__c;
            row.totalHours = (t.Total_Hours__c == null) ? 0 : t.Total_Hours__c;
            row.billableHours = (t.Billable_Hours__c == null) ? 0 : t.Billable_Hours__c;
            row.projectMarginPercent =
                (t.Project__r == null) ? null : t.Project__r.MarginPercentage__c;
            row.nonBillableHours = nonBillable(t.Total_Hours__c, t.Billable_Hours__c);
            pending.add(row);
        }
        return pending;
    }

    /**
     * Approve a batch of weeks in one go.
     *
     * allOrNone is false deliberately: if one week has been recalled or already
     * decided by somebody else, the rest of the batch should still land. The caller
     * is told afterwards how the batch split.
     */
    @AuraEnabled
    public static void approve(List<Id> workitemIds, String comments) {
        if (workitemIds == null || workitemIds.isEmpty()) {
            throw refuse('Pick at least one week to approve.');
        }

        List<Approval.ProcessWorkitemRequest> requests =
            new List<Approval.ProcessWorkitemRequest>();
        for (Id workitemId : workitemIds) {
            if (workitemId == null) continue;
            Approval.ProcessWorkitemRequest req = new Approval.ProcessWorkitemRequest();
            req.setWorkitemId(workitemId);
            req.setAction('Approve');
            req.setComments(String.isBlank(comments) ? 'Approved.' : comments);
            requests.add(req);
        }
        if (requests.isEmpty()) {
            throw refuse('Pick at least one week to approve.');
        }
        submit(requests);
    }

    /**
     * Send one week back.
     *
     * The comment is not optional here. A rejection with no reason gives the
     * engineer nothing to act on, and the week comes straight back unchanged.
     */
    @AuraEnabled
    public static void reject(Id workitemId, String comments) {
        if (workitemId == null) {
            throw refuse('No week was picked to reject.');
        }
        if (String.isBlank(comments)) {
            throw refuse(
                'Tell the engineer why the week is being rejected, so they know what to fix.');
        }

        Approval.ProcessWorkitemRequest req = new Approval.ProcessWorkitemRequest();
        req.setWorkitemId(workitemId);
        req.setAction('Reject');
        req.setComments(comments);
        submit(new List<Approval.ProcessWorkitemRequest>{ req });
    }

    /** Runs the batch and reports the split, naming the first thing that went wrong. */
    private static void submit(List<Approval.ProcessWorkitemRequest> requests) {
        List<Approval.ProcessResult> results = Approval.process(requests, false);

        Integer succeeded = 0;
        Integer failed = 0;
        String firstError;
        for (Approval.ProcessResult res : results) {
            if (res.isSuccess()) {
                succeeded++;
                continue;
            }
            failed++;
            if (firstError == null) {
                List<Database.Error> errs = res.getErrors();
                firstError = (errs != null && !errs.isEmpty())
                    ? errs[0].getMessage()
                    : 'The approval request was not accepted.';
            }
        }

        if (failed > 0) {
            throw refuse(succeeded + ' went through, ' + failed
                + ' did not. First problem: ' + firstError);
        }
    }
}