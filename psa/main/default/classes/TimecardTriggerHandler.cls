/**
 * Handler for TimecardTrigger.
 *
 * Only a change of approval status alters what counts toward the project,
 * so everything else is filtered out before any query runs.
 */
public with sharing class TimecardTriggerHandler {

    @TestVisible
    private static final String SUBMITTED = 'Submitted';

    @TestVisible
    private static final String NO_MANAGER =
        'This deployment project has no Delivery Manager, so the timecard cannot be submitted.'
        + ' Ask the PMO to set one.';

    /**
     * Before update: stamp the approver so the approval process has somewhere to route.
     *
     * The delivery manager is read once per distinct project, not once per timecard --
     * a month-end bulk submit is one query whatever the volume. A project with nobody
     * accountable for it blocks the submit outright rather than creating an approval
     * request that would sit unrouted forever.
     */
    public static void beforeUpdate(List<Timecard__c> newRows, Map<Id, Timecard__c> oldMap) {
        if (PSA_Bypass.shouldSkip()) return;
        if (newRows == null || oldMap == null) return;

        List<Timecard__c> submitting = new List<Timecard__c>();
        Set<Id> projectIds = new Set<Id>();

        for (Timecard__c t : newRows) {
            Timecard__c prior = oldMap.get(t.Id);
            Boolean movedToSubmitted =
                t.Status__c == SUBMITTED && (prior == null || prior.Status__c != SUBMITTED);
            if (movedToSubmitted) {
                submitting.add(t);
                if (t.Project__c != null) projectIds.add(t.Project__c);
            }
        }
        if (submitting.isEmpty()) return;

        Map<Id, Project__c> projects = new Map<Id, Project__c>([
            SELECT Id, Delivery_Manager__c FROM Project__c WHERE Id IN :projectIds]);

        for (Timecard__c t : submitting) {
            Project__c p = (t.Project__c == null) ? null : projects.get(t.Project__c);
            Id manager = (p == null) ? null : p.Delivery_Manager__c;
            if (manager == null) {
                t.addError(NO_MANAGER);
            } else {
                t.Approver__c = manager;
            }
        }
    }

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