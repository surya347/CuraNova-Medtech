/**
 * One trigger per object, routing only.
 */
trigger TimecardTrigger on Timecard__c (after insert, after update, after delete) {

    TimecardTriggerHandler.afterChange(
        Trigger.isDelete ? null : Trigger.new,
        Trigger.isInsert ? null : Trigger.oldMap);
}