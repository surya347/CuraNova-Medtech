/**
 * Weekly billable utilization per engineer.
 *
 * Snapshot rather than live calculation. Utilization could be computed on demand
 * from timecards, and for one engineer over one week that would be fine. Across
 * the whole firm and a year of history it is an aggregation over tens of thousands
 * of entries every time a dashboard loads. Storing the result makes dashboards
 * instant and, more importantly, makes trends honest: a past week keeps the number
 * it actually had, even after someone back-dates a timecard.
 *
 * Upserts on a composite external key, so a rerun after a failure corrects rather
 * than duplicates.
 */
public with sharing class UtilizationBatch implements Database.Batchable<SObject>, Schedulable {

    private final Date periodStart;
    private final Date periodEnd;

    /** Default: the week just gone. */
    public UtilizationBatch() {
        this(mondayOf(Date.today()).addDays(-7));
    }

    public UtilizationBatch(Date weekStart) {
        this.periodStart = weekStart;
        this.periodEnd = weekStart.addDays(6);
    }

    /**
     * Date.toStartOfWeek() follows the running user's locale: en_US starts the week
     * on Sunday, en_GB on Monday. The same scheduled job would then measure a
     * different seven days depending on who happened to schedule it, and the
     * snapshots would not reconcile with the Work Planner or the timesheet.
     * CuraNova's week starts Monday, so it is pinned here. 1 January 1900 was a
     * Monday, which gives a locale-free anchor.
     */
    @TestVisible
    private static Date mondayOf(Date d) {
        Integer offset = Math.mod(Date.newInstance(1900, 1, 1).daysBetween(d), 7);
        return d.addDays(-offset);
    }

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new UtilizationBatch(), 200);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([
            SELECT Id, Practice__c, Target_Utilization__c
            FROM Contact
            WHERE Is_Resource__c = true]);
    }

    public void execute(Database.BatchableContext bc, List<Contact> scope) {
        if (scope.isEmpty()) return;

        Set<Id> resourceIds = (new Map<Id, Contact>(scope)).keySet();

        // ONE aggregate query for the whole scope.
        // The naive version loops the scope and queries inside it: at a batch size
        // of 200 that is 200 queries against a limit of 100, and it fails.
        Map<Id, Decimal> billableByResource = new Map<Id, Decimal>();
        for (AggregateResult ar : [
                SELECT Timecard__r.Contact__c cid, SUM(Hours__c) hrs
                FROM Timecard_Entry__c
                WHERE Timecard__r.Contact__c IN :resourceIds
                  AND Timecard__r.Status__c = 'Approved'
                  AND Billable__c = true
                  AND Entry_Date__c >= :periodStart
                  AND Entry_Date__c <= :periodEnd
                GROUP BY Timecard__r.Contact__c]) {

            Decimal hrs = (Decimal) ar.get('hrs');
            billableByResource.put((Id) ar.get('cid'), hrs == null ? 0 : hrs);
        }

        Map<String, Decimal> targets = practiceTargets();
        Decimal available = ResourceAvailabilityService.weeklyCapacity();

        List<Utilization__c> rows = new List<Utilization__c>();
        for (Contact c : scope) {
            Decimal billable = billableByResource.containsKey(c.Id)
                               ? billableByResource.get(c.Id) : 0;

            // A per-engineer override wins; otherwise the practice target applies.
            Decimal target = c.Target_Utilization__c;
            if (target == null && c.Practice__c != null && targets.containsKey(c.Practice__c)) {
                target = targets.get(c.Practice__c);
            }

            rows.add(new Utilization__c(
                Contact__c = c.Id,
                Period_Start__c = periodStart,
                Period_End__c = periodEnd,
                Available_Hours__c = available,
                Billable_Hours__c = billable,
                Target_Percent__c = target,
                External_Key__c = c.Id + '-' + String.valueOf(periodStart)));
        }

        if (!rows.isEmpty()) {
            upsert rows Utilization__c.External_Key__c;
        }
    }

    public void finish(Database.BatchableContext bc) {
        // Nothing to chain yet. Margin alerting would hang off here.
    }

    /**
     * Practice targets live in Custom Metadata so the delivery team can change
     * them without a release. They are copied onto each snapshot, so changing a
     * target later does not rewrite how past weeks were judged.
     */
    private static Map<String, Decimal> practiceTargets() {
        Map<String, Decimal> targets = new Map<String, Decimal>();
        for (Utilization_Target__mdt t : [
                SELECT MasterLabel, Target_Percent__c FROM Utilization_Target__mdt]) {
            targets.put(t.MasterLabel, t.Target_Percent__c);
        }
        // The org spells one practice with an ampersand; accept both.
        if (targets.containsKey('Validation and Compliance')) {
            targets.put('Validation & Compliance', targets.get('Validation and Compliance'));
        }
        return targets;
    }
}