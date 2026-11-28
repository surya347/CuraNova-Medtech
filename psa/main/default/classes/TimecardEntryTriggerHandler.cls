/**
 * Handler for TimecardEntryTrigger. All logic lives here; the trigger only routes.
 */
public with sharing class TimecardEntryTriggerHandler {

    public static void afterChange(List<Timecard_Entry__c> newRows, List<Timecard_Entry__c> oldRows) {
        if (PSA_Bypass.shouldSkip()) return;

        // Collect from both old and new so a reparented or deleted entry still
        // reduces the total on the project it used to belong to.
        Set<Id> timecardIds = new Set<Id>();
        if (newRows != null) {
            for (Timecard_Entry__c e : newRows) timecardIds.add(e.Timecard__c);
        }
        if (oldRows != null) {
            for (Timecard_Entry__c e : oldRows) timecardIds.add(e.Timecard__c);
        }

        ProjectRollupService.recalculate(
            ProjectRollupService.projectIdsForTimecards(timecardIds));
    }
}