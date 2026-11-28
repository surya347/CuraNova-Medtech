/**
 * One trigger per object. It routes and nothing else, so execution order is
 * knowable and the logic stays testable without DML.
 */
trigger TimecardEntryTrigger on Timecard_Entry__c (
    after insert, after update, after delete, after undelete) {

    TimecardEntryTriggerHandler.afterChange(
        Trigger.isDelete ? null : Trigger.new,
        Trigger.isInsert || Trigger.isUndelete ? null : Trigger.old);
}