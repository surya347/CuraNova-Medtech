/**
 * Data for the Work Planner: engineers down the side, weeks across the top,
 * committed hours in the grid.
 *
 * One query for every assignment in the window, then bucketed in memory. The
 * naive version queries per engineer per week, which at 30 engineers over 12
 * weeks is 360 queries against a limit of 100.
 */
public with sharing class WorkPlannerController {

    public class WeekCell {
        @AuraEnabled public String weekKey;
        @AuraEnabled public Date weekStart;
        @AuraEnabled public Decimal hours;
        @AuraEnabled public Decimal softHours;
        @AuraEnabled public String cellClass;
        @AuraEnabled public String title;
    }

    public class PlannerRow {
        @AuraEnabled public Id contactId;
        @AuraEnabled public String name;
        @AuraEnabled public String role;
        @AuraEnabled public String region;
        @AuraEnabled public String practice;
        @AuraEnabled public List<WeekCell> cells;
        @AuraEnabled public Boolean hasOverAllocation;
    }

    public class Planner {
        @AuraEnabled public List<String> weekLabels;
        @AuraEnabled public List<PlannerRow> rows;
        @AuraEnabled public Decimal capacity;
    }

    /**
     * Date.toStartOfWeek() follows the running user's locale, so the same grid
     * would start on Sunday for one viewer and Monday for another. CuraNova's week
     * starts Monday, so it is pinned here rather than left to whoever is logged in.
     * 1 January 1900 was a Monday, which gives a locale-free anchor.
     */
    @TestVisible
    private static Date mondayOf(Date d) {
        Integer offset = Math.mod(Date.newInstance(1900, 1, 1).daysBetween(d), 7);
        return d.addDays(-offset);
    }

    @AuraEnabled(cacheable=true)
    public static Planner getPlanner(String startDateText, Integer weekCount) {
        Planner planner = new Planner();
        planner.rows = new List<PlannerRow>();
        planner.weekLabels = new List<String>();

        Integer weeks = (weekCount == null || weekCount < 1) ? 8 : Math.min(weekCount, 26);
        Date anchor = String.isBlank(startDateText) ? Date.today() : Date.valueOf(startDateText);
        Date firstWeek = mondayOf(anchor);
        Date lastDay = firstWeek.addDays((weeks * 7) - 1);

        Decimal capacity = ResourceAvailabilityService.weeklyCapacity();
        planner.capacity = capacity;

        List<Date> weekStarts = new List<Date>();
        for (Integer i = 0; i < weeks; i++) {
            Date w = firstWeek.addDays(i * 7);
            weekStarts.add(w);
            planner.weekLabels.add(label(w));
        }

        List<Contact> engineers = [
            SELECT Id, Name, Resource_Role__c, Region__c, Practice__c
            FROM Contact WHERE Is_Resource__c = true ORDER BY Practice__c, Name];
        if (engineers.isEmpty()) return planner;

        Set<Id> engineerIds = (new Map<Id, Contact>(engineers)).keySet();

        List<Assignment__c> bookings = [
            SELECT Contact__c, Start_Date__c, End_Date__c, Hours_Per_Week__c, Status__c
            FROM Assignment__c
            WHERE Contact__c IN :engineerIds
              AND Status__c IN ('Confirmed', 'Soft Booked')
              AND Start_Date__c <= :lastDay
              AND End_Date__c >= :firstWeek];

        Map<Id, List<Assignment__c>> byResource = new Map<Id, List<Assignment__c>>();
        for (Assignment__c a : bookings) {
            if (!byResource.containsKey(a.Contact__c)) {
                byResource.put(a.Contact__c, new List<Assignment__c>());
            }
            byResource.get(a.Contact__c).add(a);
        }

        for (Contact c : engineers) {
            PlannerRow row = new PlannerRow();
            row.contactId = c.Id;
            row.name = c.Name;
            row.role = c.Resource_Role__c;
            row.region = c.Region__c;
            row.practice = c.Practice__c;
            row.cells = new List<WeekCell>();
            row.hasOverAllocation = false;

            List<Assignment__c> theirs = byResource.get(c.Id);

            for (Date w : weekStarts) {
                Date weekEnd = w.addDays(6);
                Decimal firm = 0;
                Decimal soft = 0;

                if (theirs != null) {
                    for (Assignment__c a : theirs) {
                        if (!ResourceAvailabilityService.overlaps(
                                w, weekEnd, a.Start_Date__c, a.End_Date__c)) continue;
                        Decimal h = (a.Hours_Per_Week__c == null) ? 0 : a.Hours_Per_Week__c;
                        if (a.Status__c == 'Confirmed') firm += h; else soft += h;
                    }
                }

                WeekCell cell = new WeekCell();
                cell.weekKey = c.Id + '-' + String.valueOf(w);
                cell.weekStart = w;
                cell.hours = firm;
                cell.softHours = soft;

                if (firm > capacity) {
                    cell.cellClass = 'cell over';
                    cell.title = 'Over-allocated: ' + firm + ' hours booked against ' + capacity;
                    row.hasOverAllocation = true;
                } else if (firm == capacity) {
                    cell.cellClass = 'cell full';
                    cell.title = 'Fully booked';
                } else if (firm > 0) {
                    cell.cellClass = 'cell partial';
                    cell.title = firm + ' of ' + capacity + ' hours booked';
                } else if (soft > 0) {
                    cell.cellClass = 'cell soft';
                    cell.title = soft + ' hours held, not confirmed';
                } else {
                    cell.cellClass = 'cell free';
                    cell.title = 'Free';
                }

                row.cells.add(cell);
            }
            planner.rows.add(row);
        }
        return planner;
    }

    private static String label(Date d) {
        List<String> months = new List<String>{
            'Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'};
        return String.valueOf(d.day()) + ' ' + months[d.month() - 1];
    }
}