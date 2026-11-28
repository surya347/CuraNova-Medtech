/**
 * Handler for TimecardTrigger.
 *
 * Only a change of approval status alters what counts toward the project,
 * so everything else is filtered out before any query runs.
 */
public with sharing class TimecardTriggerHandler {

    public static void afterChange(List<Timecard__c> newRows, Map<Id, Timecard__c> oldMap) {
        if (PSA_Bypass.shouldSkip()) return;

        Set<Id> projectIds = new Set<Id>();

        if (newRows != null) {
            for (Timecard__c t : newRows) {
                Timecard__c prior = (oldMap == null) ? null : oldMap.get(t.Id);
                Boolean statusMoved = (prior == null) || (prior.Status__c != t.Status__c);
                Boolean projectMoved = (prior != null) && (prior.Project__c != t.Project__c);

                if (statusMoved || projectMoved) {
                    if (t.Project__c != null) projectIds.add(t.Project__c);
                    if (prior != null && prior.Project__c != null) projectIds.add(prior.Project__c);
                }
            }
        }

        if (oldMap != null && newRows == null) {
            for (Timecard__c t : oldMap.values()) {
                if (t.Project__c != null) projectIds.add(t.Project__c);
            }
        }

        ProjectRollupService.recalculate(projectIds);
    }
}