/**
 * One trigger per object, routing only.
 * Before-save: rate snapshot and the over-allocation guard.
 */
trigger AssignmentTrigger on Assignment__c (before insert, before update) {

    AssignmentTriggerHandler.beforeChange(
        Trigger.new,
        Trigger.isUpdate ? Trigger.oldMap : null);
}