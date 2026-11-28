/**
 * Answers one question: how much of an engineer's week is already committed
 * during a given date range.
 *
 * Used by the assignment trigger guard, the staffing console and the work planner.
 * Written once and shared, because the same calculation done three times drifts
 * three ways. Takes collections and returns maps, so it is bulk-safe wherever
 * it is called from.
 */
public with sharing class ResourceAvailabilityService {

    /** Two date ranges overlap when each starts on or before the other ends. */
    public static Boolean overlaps(Date aStart, Date aEnd, Date bStart, Date bEnd) {
        if (aStart == null || aEnd == null || bStart == null || bEnd == null) return false;
        return aStart <= bEnd && aEnd >= bStart;
    }

    /**
     * Confirmed assignments for these engineers that touch the given window,
     * grouped by engineer. One query no matter how many engineers are passed in.
     *
     * Soft-booked work is excluded on purpose: a hold placed while a hospital
     * decides should not block a real booking.
     */
    public static Map<Id, List<Assignment__c>> confirmedByResource(
            Set<Id> contactIds, Date windowStart, Date windowEnd, Set<Id> excludeIds) {

        Map<Id, List<Assignment__c>> grouped = new Map<Id, List<Assignment__c>>();
        if (contactIds == null || contactIds.isEmpty()) return grouped;
        if (windowStart == null || windowEnd == null) return grouped;

        Set<Id> skip = (excludeIds == null) ? new Set<Id>() : excludeIds;

        for (Assignment__c a : [
                SELECT Id, Contact__c, Start_Date__c, End_Date__c, Hours_Per_Week__c, Project__c
                FROM Assignment__c
                WHERE Contact__c IN :contactIds
                  AND Status__c = 'Confirmed'
                  AND Start_Date__c <= :windowEnd
                  AND End_Date__c >= :windowStart]) {

            if (skip.contains(a.Id)) continue;
            if (!grouped.containsKey(a.Contact__c)) {
                grouped.put(a.Contact__c, new List<Assignment__c>());
            }
            grouped.get(a.Contact__c).add(a);
        }
        return grouped;
    }

    /** Weekly capacity. A per-resource override could sit on Contact later. */
    public static Decimal weeklyCapacity() {
        PSA_Settings__c s = PSA_Settings__c.getInstance();
        if (s != null && s.Default_Hours_Per_Week__c != null && s.Default_Hours_Per_Week__c > 0) {
            return s.Default_Hours_Per_Week__c;
        }
        return 40;
    }

    /**
     * Committed hours per engineer across a window, for the staffing console's
     * availability column. Summed per engineer rather than per assignment.
     */
    public static Map<Id, Decimal> committedHours(
            Set<Id> contactIds, Date windowStart, Date windowEnd) {

        Map<Id, Decimal> totals = new Map<Id, Decimal>();
        for (Id cid : contactIds) totals.put(cid, 0);

        Map<Id, List<Assignment__c>> grouped =
            confirmedByResource(contactIds, windowStart, windowEnd, null);

        for (Id cid : grouped.keySet()) {
            Decimal sum = 0;
            for (Assignment__c a : grouped.get(cid)) {
                sum += (a.Hours_Per_Week__c == null) ? 0 : a.Hours_Per_Week__c;
            }
            totals.put(cid, sum);
        }
        return totals;
    }
}