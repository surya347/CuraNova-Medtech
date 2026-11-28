/**
 * Handler for AssignmentTrigger. Both jobs run before-save, so neither costs a
 * second DML on the same record.
 *
 * 1. Snapshot the rates in force when the engineer is staffed.
 * 2. Refuse a booking that pushes someone past their weekly capacity.
 *
 * The guard cannot be a validation rule: it has to sum overlapping assignments
 * across sibling records, and a formula only sees the record in front of it.
 */
public with sharing class AssignmentTriggerHandler {

    public static void beforeChange(List<Assignment__c> newRows, Map<Id, Assignment__c> oldMap) {
        if (PSA_Bypass.shouldSkip() || newRows == null || newRows.isEmpty()) return;
        snapshotRates(newRows, oldMap);
        guardOverAllocation(newRows, oldMap);
    }

    /**
     * Copy bill and cost rates from the engineer when they are not already set.
     * Stored on the assignment, never read live from the contact, so a later rate
     * change cannot rewrite the margin on work already done.
     */
    private static void snapshotRates(List<Assignment__c> newRows, Map<Id, Assignment__c> oldMap) {
        Set<Id> needRates = new Set<Id>();
        for (Assignment__c a : newRows) {
            if (a.Contact__c != null && (a.Bill_Rate__c == null || a.Cost_Rate__c == null)) {
                needRates.add(a.Contact__c);
            }
        }
        if (needRates.isEmpty()) return;

        Map<Id, Contact> engineers = new Map<Id, Contact>([
            SELECT Id, Default_Bill_Rate__c, Default_Cost_Rate__c
            FROM Contact WHERE Id IN :needRates]);

        for (Assignment__c a : newRows) {
            Contact c = engineers.get(a.Contact__c);
            if (c == null) continue;
            if (a.Bill_Rate__c == null) a.Bill_Rate__c = c.Default_Bill_Rate__c;
            if (a.Cost_Rate__c == null) a.Cost_Rate__c = c.Default_Cost_Rate__c;
        }
    }

    private static void guardOverAllocation(List<Assignment__c> newRows, Map<Id, Assignment__c> oldMap) {
        // Only confirmed bookings consume capacity.
        List<Assignment__c> confirmed = new List<Assignment__c>();
        Set<Id> contactIds = new Set<Id>();
        Set<Id> selfIds = new Set<Id>();
        Date windowStart;
        Date windowEnd;

        for (Assignment__c a : newRows) {
            if (a.Status__c != 'Confirmed') continue;
            if (a.Contact__c == null || a.Start_Date__c == null || a.End_Date__c == null) continue;

            confirmed.add(a);
            contactIds.add(a.Contact__c);
            if (a.Id != null) selfIds.add(a.Id);
            if (windowStart == null || a.Start_Date__c < windowStart) windowStart = a.Start_Date__c;
            if (windowEnd == null || a.End_Date__c > windowEnd) windowEnd = a.End_Date__c;
        }
        if (confirmed.isEmpty()) return;

        // One query for every engineer in the transaction, covering the widest window.
        Map<Id, List<Assignment__c>> existing =
            ResourceAvailabilityService.confirmedByResource(contactIds, windowStart, windowEnd, selfIds);

        Decimal capacity = ResourceAvailabilityService.weeklyCapacity();
        List<Assignment__c> alreadySeen = new List<Assignment__c>();

        for (Assignment__c a : confirmed) {
            Decimal booked = 0;

            // Hours already committed in the database that overlap this booking.
            List<Assignment__c> theirs = existing.get(a.Contact__c);
            if (theirs != null) {
                for (Assignment__c other : theirs) {
                    if (ResourceAvailabilityService.overlaps(
                            a.Start_Date__c, a.End_Date__c,
                            other.Start_Date__c, other.End_Date__c)) {
                        booked += (other.Hours_Per_Week__c == null) ? 0 : other.Hours_Per_Week__c;
                    }
                }
            }

            // Hours from other rows in this same transaction. Without this, loading
            // two overlapping bookings at once would slip past the guard.
            for (Assignment__c peer : alreadySeen) {
                if (peer.Contact__c == a.Contact__c &&
                    ResourceAvailabilityService.overlaps(
                        a.Start_Date__c, a.End_Date__c,
                        peer.Start_Date__c, peer.End_Date__c)) {
                    booked += (peer.Hours_Per_Week__c == null) ? 0 : peer.Hours_Per_Week__c;
                }
            }

            Decimal wanted = (a.Hours_Per_Week__c == null) ? 0 : a.Hours_Per_Week__c;

            if (booked + wanted > capacity) {
                a.addError(
                    'This booking would commit ' + (booked + wanted) +
                    ' hours a week against a capacity of ' + capacity +
                    '. The engineer already has ' + booked +
                    ' hours booked across overlapping dates.');
            } else {
                alreadySeen.add(a);
            }
        }
    }
}