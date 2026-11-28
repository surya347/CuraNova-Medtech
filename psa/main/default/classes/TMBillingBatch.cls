/**
 * Monthly billing for time-and-materials deployments.
 *
 * The deliberate contrast with CuraNova_Milestone_Billing. That one is a flow,
 * because a completed milestone creates one billing event from fields already on
 * the record. This one sums every approved billable hour for a month across many
 * assignments and multiplies by the rate snapshotted on each, so it is Batch Apex.
 * Same business outcome, two tools, and the reason is the shape of the work.
 *
 * Upserts on an external key of project plus month, so rerunning after a partial
 * failure corrects the figure rather than invoicing the hospital twice.
 */
public with sharing class TMBillingBatch implements Database.Batchable<SObject>, Schedulable {

    private final Date periodStart;
    private final Date periodEnd;

    /** Default: the month just gone. */
    public TMBillingBatch() {
        this(Date.today().toStartOfMonth().addMonths(-1));
    }

    public TMBillingBatch(Date monthStart) {
        this.periodStart = monthStart.toStartOfMonth();
        this.periodEnd = this.periodStart.addMonths(1).addDays(-1);
    }

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new TMBillingBatch(), 50);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        // The org spells this value with an ampersand.
        return Database.getQueryLocator([
            SELECT Id, Name FROM Project__c
            WHERE Type__c = 'Time & Materials'
              AND Status__c IN ('Planned', 'In Progress')]);
    }

    public void execute(Database.BatchableContext bc, List<Project__c> scope) {
        if (scope.isEmpty()) return;

        Set<Id> projectIds = (new Map<Id, Project__c>(scope)).keySet();

        // One aggregate for the whole scope, grouped by project and assignment so
        // each block of hours can take the rate that was in force when staffed.
        List<AggregateResult> rows = [
            SELECT Timecard__r.Project__c pid, Assignment__c aid, SUM(Hours__c) hrs
            FROM Timecard_Entry__c
            WHERE Timecard__r.Project__c IN :projectIds
              AND Timecard__r.Status__c = 'Approved'
              AND Billable__c = true
              AND Entry_Date__c >= :periodStart
              AND Entry_Date__c <= :periodEnd
            GROUP BY Timecard__r.Project__c, Assignment__c];
        if (rows.isEmpty()) return;

        Set<Id> assignmentIds = new Set<Id>();
        for (AggregateResult ar : rows) assignmentIds.add((Id) ar.get('aid'));

        Map<Id, Assignment__c> rates = new Map<Id, Assignment__c>([
            SELECT Id, Bill_Rate__c FROM Assignment__c WHERE Id IN :assignmentIds]);

        Map<Id, Decimal> earnedByProject = new Map<Id, Decimal>();
        for (AggregateResult ar : rows) {
            Id pid = (Id) ar.get('pid');
            Decimal hrs = (Decimal) ar.get('hrs');
            if (hrs == null) continue;

            Assignment__c a = rates.get((Id) ar.get('aid'));
            Decimal rate = (a != null && a.Bill_Rate__c != null) ? a.Bill_Rate__c : 0;

            Decimal running = earnedByProject.containsKey(pid) ? earnedByProject.get(pid) : 0;
            earnedByProject.put(pid, running + (hrs * rate));
        }

        String monthKey = String.valueOf(periodStart).substring(0, 7);
        List<Billing_Event__c> events = new List<Billing_Event__c>();

        for (Id pid : earnedByProject.keySet()) {
            Decimal earned = earnedByProject.get(pid);
            if (earned == null || earned <= 0) continue;

            events.add(new Billing_Event__c(
                Project__c = pid,
                Amount__c = earned.setScale(2),
                Event_Date__c = periodEnd,
                Status__c = 'Ready to Invoice',
                Billing_Type__c = 'Time and Materials',
                External_Id__c = 'TM-' + pid + '-' + monthKey));
        }

        if (!events.isEmpty()) {
            upsert events Billing_Event__c.External_Id__c;
        }
    }

    public void finish(Database.BatchableContext bc) {
        // Finance notification would hang off here.
    }
}