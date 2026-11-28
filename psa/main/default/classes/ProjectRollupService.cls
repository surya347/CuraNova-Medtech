/**
 * Rolls approved timecard effort up to the Deployment Project.
 *
 * Timecard is a lookup to Project, not a master-detail, so these totals cannot be
 * roll-up summary fields. That was deliberate: master-detail would lock the project
 * record on every timecard save, and 200 engineers submitting on a Friday against
 * the same large deployment is a lock-contention problem. The cost of that choice
 * is this class.
 *
 * Two queries regardless of how many projects are passed in. No SOQL in a loop,
 * no DML in a loop.
 */
public with sharing class ProjectRollupService {

    public static void recalculate(Set<Id> projectIds) {
        if (projectIds == null) return;
        projectIds.remove(null);
        if (projectIds.isEmpty()) return;

        // Start every project at zero so a deleted timecard correctly reduces the total.
        Map<Id, Project__c> updates = new Map<Id, Project__c>();
        for (Id pid : projectIds) {
            updates.put(pid, new Project__c(
                Id = pid, Actual_Hours__c = 0, Actual_Cost__c = 0, Billed_Amount__c = 0));
        }

        // Query 1: hours grouped by project, assignment and billable flag.
        // Grouping by assignment rather than by rate keeps the group count small
        // and lets the rates come from the assignment snapshot, not from the contact.
        List<AggregateResult> rows = [
            SELECT Timecard__r.Project__c pid, Assignment__c aid,
                   Billable__c bil, SUM(Hours__c) hrs
            FROM Timecard_Entry__c
            WHERE Timecard__r.Project__c IN :projectIds
              AND Timecard__r.Status__c = 'Approved'
            GROUP BY Timecard__r.Project__c, Assignment__c, Billable__c
        ];
        if (rows.isEmpty()) {
            commitUpdates(updates.values());
            return;
        }

        Set<Id> assignmentIds = new Set<Id>();
        for (AggregateResult ar : rows) {
            assignmentIds.add((Id) ar.get('aid'));
        }

        // Query 2: the rates in force when each engineer was staffed.
        Map<Id, Assignment__c> rates = new Map<Id, Assignment__c>([
            SELECT Id, Bill_Rate__c, Cost_Rate__c
            FROM Assignment__c
            WHERE Id IN :assignmentIds
        ]);

        for (AggregateResult ar : rows) {
            Id pid = (Id) ar.get('pid');
            Project__c p = updates.get(pid);
            if (p == null) continue;

            Decimal hrs = (Decimal) ar.get('hrs');
            if (hrs == null) hrs = 0;
            Boolean billable = Boolean.valueOf(ar.get('bil'));
            Assignment__c a = rates.get((Id) ar.get('aid'));
            Decimal cost = (a != null && a.Cost_Rate__c != null) ? a.Cost_Rate__c : 0;
            Decimal bill = (a != null && a.Bill_Rate__c != null) ? a.Bill_Rate__c : 0;

            p.Actual_Hours__c += hrs;
            p.Actual_Cost__c  += hrs * cost;
            if (billable) {
                p.Billed_Amount__c += hrs * bill;
            }
        }

        commitUpdates(updates.values());
    }

    private static void commitUpdates(List<Project__c> toUpdate) {
        if (toUpdate.isEmpty()) return;
        Boolean previous = PSA_Bypass.inRollup;
        PSA_Bypass.inRollup = true;
        try {
            update toUpdate;
        } finally {
            PSA_Bypass.inRollup = previous;
        }
    }

    /** Resolve project ids from a set of timecard ids. */
    public static Set<Id> projectIdsForTimecards(Set<Id> timecardIds) {
        Set<Id> result = new Set<Id>();
        if (timecardIds == null) return result;
        timecardIds.remove(null);
        if (timecardIds.isEmpty()) return result;
        for (Timecard__c t : [SELECT Project__c FROM Timecard__c WHERE Id IN :timecardIds]) {
            if (t.Project__c != null) result.add(t.Project__c);
        }
        return result;
    }
}