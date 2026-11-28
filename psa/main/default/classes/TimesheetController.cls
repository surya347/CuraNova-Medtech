/**
 * The engineer's own week: read it, save it, send it for approval.
 *
 * A Timecard__c points at one deployment project, and the approver is that
 * project's Delivery Manager, so a week is one timecard per project rather than
 * one timecard. Somebody splitting Tuesday across two rollouts ends up with two
 * timecards going to two different managers, and everything here is shaped
 * around that: the week is grouped by project, saved project by project, and
 * submitted project by project with an outcome for each.
 *
 * Query budget is fixed, not per project: the contact, the week's timecards,
 * their entries, the assignments, and -- only when something was rejected --
 * the approval history. Nothing runs inside a loop.
 */
public with sharing class TimesheetController {

    private static final Set<String> EDITABLE_STATUSES = new Set<String>{
        'Draft', 'Rejected'};

    private static final Set<String> LOCKED_STATUSES = new Set<String>{
        'Submitted', 'Approved'};

    private static final List<String> WEEKDAYS = new List<String>{
        'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'};

    private static final List<String> MONTHS = new List<String>{
        'Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'};

    // No day of real work is longer than this, and a stray keypress that turns 8
    // into 88 would otherwise sail into an approved invoice.
    private static final Decimal MAX_HOURS_PER_DAY = 24;

    /* ----------------------------------------------------------------- *
     * Read wrappers
     * ----------------------------------------------------------------- */

    /** One column of the grid. */
    public class DayHeader {
        @AuraEnabled public Date dayDate;
        @AuraEnabled public String dateText;
        @AuraEnabled public String weekday;
        @AuraEnabled public String dayLabel;
        @AuraEnabled public Boolean isWeekend;
    }

    /** One cell: the hours on a day for an assignment, and the entry behind it. */
    public class DayValue {
        @AuraEnabled public String key;
        @AuraEnabled public String dateText;
        @AuraEnabled public Decimal hours;
        @AuraEnabled public Id entryId;
    }

    /** One row of the grid: an assignment, across the seven days. */
    public class EntryRow {
        @AuraEnabled public Id assignmentId;
        @AuraEnabled public String label;
        @AuraEnabled public String subtitle;
        @AuraEnabled public Boolean billable;
        @AuraEnabled public String notes;
        @AuraEnabled public Boolean active;
        @AuraEnabled public List<DayValue> days;
        @AuraEnabled public Decimal rowTotal;
    }

    /** One project's timecard for the week. */
    public class ProjectGroup {
        @AuraEnabled public Id projectId;
        @AuraEnabled public String projectName;
        @AuraEnabled public String practice;
        @AuraEnabled public Id timecardId;
        @AuraEnabled public String status;
        @AuraEnabled public Boolean editable;
        @AuraEnabled public String lockNote;
        @AuraEnabled public String rejectionNote;
        @AuraEnabled public List<EntryRow> rows;
        @AuraEnabled public Decimal projectTotal;
    }

    /** Everything the component needs for one week. */
    public class Week {
        @AuraEnabled public Date weekStart;
        @AuraEnabled public String weekStartText;
        @AuraEnabled public String weekLabel;
        @AuraEnabled public Id resourceId;
        @AuraEnabled public String resourceName;
        @AuraEnabled public List<DayHeader> days;
        @AuraEnabled public List<ProjectGroup> projects;
        @AuraEnabled public Decimal grandTotal;
        @AuraEnabled public Boolean anythingSubmittable;
    }

    /** What came of submitting one project's week, so the toast can be honest. */
    public class SubmitResult {
        @AuraEnabled public Id timecardId;
        @AuraEnabled public Id projectId;
        @AuraEnabled public String projectName;
        @AuraEnabled public String status;
        @AuraEnabled public Boolean queued;
        @AuraEnabled public String message;
    }

    /* ----------------------------------------------------------------- *
     * Save payload (deserialized from the component)
     * ----------------------------------------------------------------- */

    public class SaveCell {
        public String entryId;
        public String dateText;
        public Decimal hours;
    }

    public class SaveRow {
        public String assignmentId;
        public Boolean billable;
        public String notes;
        public List<SaveCell> cells;
    }

    public class SaveProject {
        public String projectId;
        public String timecardId;
        public List<SaveRow> rows;
    }

    public class SavePayload {
        public List<SaveProject> projects;
    }

    /* ----------------------------------------------------------------- *
     * Public entry points
     * ----------------------------------------------------------------- */

    @AuraEnabled(cacheable=true)
    public static Week getMyWeek(String weekStartText) {
        Contact me = resource();
        return buildWeek(me, mondayOf(parseDate(weekStartText)));
    }

    /**
     * Write the edited grid back.
     *
     * Per project: make sure a Draft timecard exists, then reconcile its entries
     * against what came in -- insert the new non-zero cells, update the changed
     * ones, delete the cells that have been cleared. Cleared rather than zeroed:
     * a 0-hour entry still counts as a line on the timecard and would show up on
     * the approver's screen as a day worked.
     */
    @AuraEnabled
    public static Week saveWeek(String weekStartText, String payloadJson) {
        Contact me = resource();
        Date weekStart = mondayOf(parseDate(weekStartText));
        Date weekEnd = weekStart.addDays(6);

        List<SaveProject> incoming = parsePayload(payloadJson);
        if (incoming.isEmpty()) return buildWeek(me, weekStart);

        Set<Id> projectIds = new Set<Id>();
        for (SaveProject p : incoming) {
            if (String.isNotBlank(p.projectId)) projectIds.add((Id) p.projectId);
        }
        if (projectIds.isEmpty()) return buildWeek(me, weekStart);

        Map<Id, Timecard__c> cardByProject = new Map<Id, Timecard__c>();
        for (Timecard__c t : [
                SELECT Id, Status__c, Project__c, Project__r.Name
                FROM Timecard__c
                WHERE Contact__c = :me.Id
                  AND Week_Start_Date__c = :weekStart
                  AND Project__c IN :projectIds]) {
            cardByProject.put(t.Project__c, t);
        }

        // Refuse the whole save rather than half of it: a partial write would leave
        // the engineer unsure which project kept their edits.
        for (Timecard__c t : cardByProject.values()) {
            if (LOCKED_STATUSES.contains(t.Status__c)) {
                throw refuse('The week on ' + nameOf(t) + ' is already '
                    + t.Status__c.toLowerCase() + ', so its hours are locked.'
                    + ' Ask your delivery manager to reject or recall it before editing.');
            }
        }

        List<Timecard__c> toCreate = new List<Timecard__c>();
        for (Id projectId : projectIds) {
            if (cardByProject.containsKey(projectId)) continue;
            toCreate.add(new Timecard__c(
                Contact__c = me.Id, Project__c = projectId,
                Week_Start_Date__c = weekStart, Status__c = 'Draft'));
        }
        if (!toCreate.isEmpty()) {
            insert toCreate;
            for (Timecard__c t : toCreate) cardByProject.put(t.Project__c, t);
        }

        Map<Id, Timecard__c> cardById = new Map<Id, Timecard__c>();
        for (Timecard__c t : cardByProject.values()) cardById.put(t.Id, t);

        // Existing entries keyed by assignment and day, so a cell can be matched
        // without trusting the entry id the browser sent back.
        Map<String, Timecard_Entry__c> existing = new Map<String, Timecard_Entry__c>();
        if (!cardById.isEmpty()) {
            for (Timecard_Entry__c e : [
                    SELECT Id, Timecard__c, Assignment__c, Entry_Date__c,
                           Hours__c, Billable__c, Notes__c
                    FROM Timecard_Entry__c
                    WHERE Timecard__c IN :cardById.keySet()]) {
                existing.put(cellKey(e.Assignment__c, e.Entry_Date__c), e);
            }
        }

        List<Timecard_Entry__c> inserts = new List<Timecard_Entry__c>();
        List<Timecard_Entry__c> updates = new List<Timecard_Entry__c>();
        List<Timecard_Entry__c> removals = new List<Timecard_Entry__c>();
        Set<String> seen = new Set<String>();

        for (SaveProject p : incoming) {
            if (String.isBlank(p.projectId)) continue;
            Timecard__c card = cardByProject.get((Id) p.projectId);
            if (card == null || p.rows == null) continue;

            for (SaveRow r : p.rows) {
                if (r == null || String.isBlank(r.assignmentId) || r.cells == null) continue;
                Id assignmentId = (Id) r.assignmentId;
                Boolean billable = (r.billable == null) ? true : r.billable;
                String notes = trim255(r.notes);

                for (SaveCell c : r.cells) {
                    if (c == null || String.isBlank(c.dateText)) continue;
                    Date day = Date.valueOf(c.dateText);
                    if (day < weekStart || day > weekEnd) {
                        throw refuse('A day outside the week beginning '
                            + prettyDate(weekStart) + ' was sent back. Reload and try again.');
                    }

                    Decimal hours = (c.hours == null) ? 0 : c.hours;
                    if (hours < 0) {
                        throw refuse('Hours cannot be negative. Check '
                            + prettyDate(day) + '.');
                    }
                    if (hours > MAX_HOURS_PER_DAY) {
                        throw refuse('A day cannot hold more than '
                            + MAX_HOURS_PER_DAY + ' hours. Check ' + prettyDate(day) + '.');
                    }

                    String key = cellKey(assignmentId, day);
                    if (!seen.add(key)) continue;

                    Timecard_Entry__c prior = existing.get(key);

                    if (prior == null) {
                        if (hours <= 0) continue;
                        inserts.add(new Timecard_Entry__c(
                            Timecard__c = card.Id, Assignment__c = assignmentId,
                            Entry_Date__c = day, Hours__c = hours,
                            Billable__c = billable, Notes__c = notes));
                        continue;
                    }

                    if (hours <= 0) {
                        removals.add(prior);
                        continue;
                    }

                    Boolean changed = prior.Hours__c != hours
                        || prior.Billable__c != billable
                        || prior.Notes__c != notes;
                    if (changed) {
                        prior.Hours__c = hours;
                        prior.Billable__c = billable;
                        prior.Notes__c = notes;
                        updates.add(prior);
                    }
                }
            }
        }

        try {
            if (!inserts.isEmpty()) insert inserts;
            if (!updates.isEmpty()) update updates;
            if (!removals.isEmpty()) delete removals;
        } catch (DmlException e) {
            throw refuse(e.getDmlMessage(0));
        }

        return buildWeek(me, weekStart);
    }

    /**
     * Send every project's week for approval.
     *
     * The status is written first and the approval request raised second, on
     * purpose: TimecardTriggerHandler stamps Approver__c during that update, and
     * the approval process has nobody to route to until it is there.
     *
     * Both steps run with allOrNone false. A project with no Delivery Manager is
     * blocked by the trigger, and that must not take the engineer's other project
     * down with it -- the caller is told row by row what happened.
     */
    @AuraEnabled
    public static List<SubmitResult> submitWeek(String weekStartText) {
        Contact me = resource();
        Date weekStart = mondayOf(parseDate(weekStartText));

        List<Timecard__c> cards = [
            SELECT Id, Status__c, Project__c, Project__r.Name
            FROM Timecard__c
            WHERE Contact__c = :me.Id AND Week_Start_Date__c = :weekStart
            ORDER BY Project__r.Name];
        if (cards.isEmpty()) {
            throw refuse('There is no timecard for the week beginning '
                + prettyDate(weekStart) + '. Enter some hours and save first.');
        }

        List<Timecard__c> submitting = new List<Timecard__c>();
        for (Timecard__c t : cards) {
            if (EDITABLE_STATUSES.contains(t.Status__c)) submitting.add(t);
        }
        if (submitting.isEmpty()) {
            throw refuse('Every project for the week beginning ' + prettyDate(weekStart)
                + ' has already been submitted or approved.');
        }

        Map<Id, SubmitResult> resultByCard = new Map<Id, SubmitResult>();
        List<Timecard__c> ordered = new List<Timecard__c>();
        for (Timecard__c t : submitting) {
            SubmitResult r = new SubmitResult();
            r.timecardId = t.Id;
            r.projectId = t.Project__c;
            r.projectName = nameOf(t);
            r.status = t.Status__c;
            r.queued = false;
            resultByCard.put(t.Id, r);
            t.Status__c = 'Submitted';
            ordered.add(t);
        }

        List<Id> stamped = new List<Id>();
        List<Database.SaveResult> saves = Database.update(ordered, false);
        for (Integer i = 0; i < saves.size(); i++) {
            SubmitResult r = resultByCard.get(ordered[i].Id);
            if (saves[i].isSuccess()) {
                r.status = 'Submitted';
                stamped.add(ordered[i].Id);
            } else {
                // Most often: the deployment project has no Delivery Manager.
                r.message = firstDmlError(saves[i]);
            }
        }

        if (!stamped.isEmpty()) {
            List<Approval.ProcessSubmitRequest> requests =
                new List<Approval.ProcessSubmitRequest>();
            for (Id cardId : stamped) {
                Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
                req.setObjectId(cardId);
                req.setComments('Submitted from the Timesheet.');
                requests.add(req);
            }
            try {
                List<Approval.ProcessResult> approvals = Approval.process(requests, false);
                for (Integer i = 0; i < approvals.size(); i++) {
                    SubmitResult r = resultByCard.get(stamped[i]);
                    r.queued = approvals[i].isSuccess();
                    r.message = approvals[i].isSuccess()
                        ? 'Sent to your delivery manager for approval.'
                        : firstApprovalError(approvals[i]);
                }
            } catch (Exception e) {
                for (Id cardId : stamped) {
                    SubmitResult r = resultByCard.get(cardId);
                    r.queued = false;
                    r.message = 'The week is marked submitted, but no approval request'
                        + ' could be raised: ' + e.getMessage();
                }
            }
        }

        List<SubmitResult> out = new List<SubmitResult>();
        for (Timecard__c t : ordered) out.add(resultByCard.get(t.Id));
        return out;
    }

    /* ----------------------------------------------------------------- *
     * Builders
     * ----------------------------------------------------------------- */

    private static Week buildWeek(Contact me, Date weekStart) {
        Date weekEnd = weekStart.addDays(6);

        Week week = new Week();
        week.weekStart = weekStart;
        week.weekStartText = String.valueOf(weekStart);
        week.weekLabel = prettyDate(weekStart) + ' to ' + prettyDate(weekEnd);
        week.resourceId = me.Id;
        week.resourceName = me.Name;
        week.projects = new List<ProjectGroup>();
        week.grandTotal = 0;
        week.anythingSubmittable = false;
        week.days = new List<DayHeader>();

        for (Integer i = 0; i < 7; i++) {
            Date day = weekStart.addDays(i);
            DayHeader h = new DayHeader();
            h.dayDate = day;
            h.dateText = String.valueOf(day);
            h.weekday = WEEKDAYS[i];
            h.dayLabel = WEEKDAYS[i] + ' ' + day.day();
            h.isWeekend = (i >= 5);
            week.days.add(h);
        }

        Map<Id, Timecard__c> cardByProject = new Map<Id, Timecard__c>();
        Map<Id, Timecard__c> cardById = new Map<Id, Timecard__c>();
        for (Timecard__c t : [
                SELECT Id, Status__c, Project__c, Project__r.Name, Project__r.Practice__c
                FROM Timecard__c
                WHERE Contact__c = :me.Id AND Week_Start_Date__c = :weekStart]) {
            cardByProject.put(t.Project__c, t);
            cardById.put(t.Id, t);
        }

        List<Timecard_Entry__c> entries = new List<Timecard_Entry__c>();
        if (!cardById.isEmpty()) {
            entries = [
                SELECT Id, Timecard__c, Assignment__c, Entry_Date__c,
                       Hours__c, Billable__c, Notes__c
                FROM Timecard_Entry__c
                WHERE Timecard__c IN :cardById.keySet()];
        }

        Map<String, Timecard_Entry__c> entryByCell = new Map<String, Timecard_Entry__c>();
        Set<Id> entryAssignmentIds = new Set<Id>();
        for (Timecard_Entry__c e : entries) {
            entryByCell.put(cellKey(e.Assignment__c, e.Entry_Date__c), e);
            if (e.Assignment__c != null) entryAssignmentIds.add(e.Assignment__c);
        }

        // The confirmed bookings that touch the week, plus anything already booked
        // against on this timecard -- an assignment that has since been completed
        // must not quietly drop the hours already entered against it.
        List<Assignment__c> assignments = [
            SELECT Id, Name, Project__c, Project__r.Name, Project__r.Practice__c,
                   Hours_Per_Week__c, Status__c
            FROM Assignment__c
            WHERE Contact__c = :me.Id
              AND (Id IN :entryAssignmentIds
                   OR (Status__c = 'Confirmed'
                       AND Start_Date__c <= :weekEnd
                       AND End_Date__c >= :weekStart))
            ORDER BY Project__r.Name, Name];

        Map<Id, String> rejectionByCard = rejectionNotes(cardById);

        Map<Id, ProjectGroup> groupByProject = new Map<Id, ProjectGroup>();
        List<Id> order = new List<Id>();

        for (Assignment__c a : assignments) {
            ProjectGroup g = groupByProject.get(a.Project__c);
            if (g == null) {
                g = newGroup(a.Project__c,
                        (a.Project__r == null) ? null : a.Project__r.Name,
                        (a.Project__r == null) ? null : a.Project__r.Practice__c,
                        cardByProject.get(a.Project__c), rejectionByCard);
                groupByProject.put(a.Project__c, g);
                order.add(a.Project__c);
            }

            EntryRow row = new EntryRow();
            row.assignmentId = a.Id;
            row.label = a.Name;
            row.subtitle = (a.Hours_Per_Week__c == null)
                ? 'No weekly plan' : a.Hours_Per_Week__c + ' h planned a week';
            row.active = (a.Status__c == 'Confirmed');
            row.days = new List<DayValue>();
            row.rowTotal = 0;
            row.billable = true;
            row.notes = null;

            Boolean sawEntry = false;
            for (DayHeader h : week.days) {
                Timecard_Entry__c e = entryByCell.get(cellKey(a.Id, h.dayDate));
                DayValue v = new DayValue();
                v.key = a.Id + '-' + h.dateText;
                v.dateText = h.dateText;
                v.hours = (e == null || e.Hours__c == null) ? null : e.Hours__c;
                v.entryId = (e == null) ? null : e.Id;
                if (v.hours != null) row.rowTotal += v.hours;
                if (e != null && !sawEntry) {
                    // The billable flag and note live per row in the UI; the first
                    // entry that exists is what the row shows.
                    row.billable = (e.Billable__c == null) ? true : e.Billable__c;
                    row.notes = e.Notes__c;
                    sawEntry = true;
                }
                row.days.add(v);
            }

            g.rows.add(row);
            g.projectTotal += row.rowTotal;
        }

        // A timecard whose project no longer has any shown assignment still belongs
        // on screen: its status and hours are part of the engineer's week.
        for (Timecard__c t : cardByProject.values()) {
            if (groupByProject.containsKey(t.Project__c)) continue;
            ProjectGroup g = newGroup(t.Project__c,
                    (t.Project__r == null) ? null : t.Project__r.Name,
                    (t.Project__r == null) ? null : t.Project__r.Practice__c,
                    t, rejectionByCard);
            groupByProject.put(t.Project__c, g);
            order.add(t.Project__c);
        }

        for (Id projectId : order) {
            ProjectGroup g = groupByProject.get(projectId);
            week.grandTotal += g.projectTotal;
            if (g.editable) week.anythingSubmittable = true;
            week.projects.add(g);
        }
        return week;
    }

    private static ProjectGroup newGroup(Id projectId, String projectName,
            String practice, Timecard__c card, Map<Id, String> rejectionByCard) {
        ProjectGroup g = new ProjectGroup();
        g.projectId = projectId;
        g.projectName = String.isBlank(projectName) ? 'Unnamed project' : projectName;
        g.practice = String.isBlank(practice) ? 'No practice set' : practice;
        g.rows = new List<EntryRow>();
        g.projectTotal = 0;
        g.timecardId = (card == null) ? null : card.Id;
        g.status = (card == null) ? 'Not started' : card.Status__c;
        g.editable = (card == null) || EDITABLE_STATUSES.contains(card.Status__c);

        if (!g.editable) {
            g.lockNote = 'This week is ' + g.status.toLowerCase()
                + ', so its hours can no longer be changed here. Ask your delivery'
                + ' manager to reject it if something needs correcting.';
        }
        if (card != null && card.Status__c == 'Rejected') {
            String note = rejectionByCard.get(card.Id);
            g.rejectionNote = String.isBlank(note)
                ? 'Your delivery manager sent this week back. No reason was recorded.'
                : note;
        }
        return g;
    }

    /**
     * The comment attached to the rejection, so the engineer knows what to fix.
     *
     * Wrapped: approval history is not readable for every profile, and losing the
     * note is a far smaller problem than losing the whole screen.
     */
    private static Map<Id, String> rejectionNotes(Map<Id, Timecard__c> cardById) {
        Map<Id, String> notes = new Map<Id, String>();
        Set<Id> rejected = new Set<Id>();
        for (Timecard__c t : cardById.values()) {
            if (t.Status__c == 'Rejected') rejected.add(t.Id);
        }
        if (rejected.isEmpty()) return notes;

        try {
            for (ProcessInstance pi : [
                    SELECT TargetObjectId,
                           (SELECT Comments, StepStatus, CreatedDate
                            FROM Steps ORDER BY CreatedDate DESC LIMIT 1)
                    FROM ProcessInstance
                    WHERE TargetObjectId IN :rejected
                    ORDER BY CreatedDate ASC]) {
                if (pi.Steps == null || pi.Steps.isEmpty()) continue;
                String comment = pi.Steps[0].Comments;
                if (String.isBlank(comment)) continue;
                notes.put(pi.TargetObjectId, 'Sent back: ' + comment);
            }
        } catch (Exception e) {
            // No approval history visible to this user; the card still renders.
        }
        return notes;
    }

    /* ----------------------------------------------------------------- *
     * Helpers
     * ----------------------------------------------------------------- */

    /**
     * The contact behind the running login.
     *
     * Everything on this screen is the engineer's own week, so without that link
     * there is nothing to show and nothing to save.
     */
    private static Contact resource() {
        List<Contact> me = [
            SELECT Id, Name FROM Contact
            WHERE User__c = :UserInfo.getUserId() AND Is_Resource__c = true
            LIMIT 1];
        if (me.isEmpty()) {
            throw refuse('Your login is not linked to a delivery resource.'
                + ' Ask the PMO to set the Salesforce User field on your contact record.');
        }
        return me[0];
    }

    /**
     * An AuraHandledException built so the text survives in both directions.
     *
     * The constructor argument is what the component shows; setMessage is what
     * getMessage() returns, and without it the message is replaced by
     * 'Script-thrown exception' in debug logs and in Apex callers.
     */
    private static AuraHandledException refuse(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /**
     * Date.toStartOfWeek() follows the running user's locale, so the same week
     * would start on Sunday for one viewer and Monday for another. CuraNova's week
     * starts Monday, so it is pinned here rather than left to whoever is logged in.
     * 1 January 1900 was a Monday, which gives a locale-free anchor.
     */
    @TestVisible
    private static Date mondayOf(Date d) {
        Integer offset = Math.mod(Date.newInstance(1900, 1, 1).daysBetween(d), 7);
        return d.addDays(-offset);
    }

    private static Date parseDate(String text) {
        if (String.isBlank(text)) return Date.today();
        try {
            return Date.valueOf(text.trim());
        } catch (Exception e) {
            throw refuse('"' + text + '" is not a date the week can start from.'
                + ' Pick a day from the date field.');
        }
    }

    @TestVisible
    private static List<SaveProject> parsePayload(String payloadJson) {
        List<SaveProject> empty = new List<SaveProject>();
        if (String.isBlank(payloadJson)) return empty;
        try {
            SavePayload parsed = (SavePayload) JSON.deserialize(payloadJson, SavePayload.class);
            if (parsed == null || parsed.projects == null) return empty;
            return parsed.projects;
        } catch (Exception e) {
            throw refuse('The week could not be read back from the screen.'
                + ' Reload the page and try again.');
        }
    }

    private static String cellKey(Id assignmentId, Date day) {
        return String.valueOf(assignmentId) + '|' + String.valueOf(day);
    }

    private static String trim255(String value) {
        if (String.isBlank(value)) return null;
        String t = value.trim();
        return (t.length() > 255) ? t.substring(0, 255) : t;
    }

    private static String nameOf(Timecard__c t) {
        return (t.Project__r == null || String.isBlank(t.Project__r.Name))
            ? 'this project' : t.Project__r.Name;
    }

    private static String prettyDate(Date d) {
        return String.valueOf(d.day()) + ' ' + MONTHS[d.month() - 1] + ' ' + d.year();
    }

    private static String firstDmlError(Database.SaveResult res) {
        List<Database.Error> errs = res.getErrors();
        if (errs != null && !errs.isEmpty()) return errs[0].getMessage();
        return 'The week could not be submitted.';
    }

    private static String firstApprovalError(Approval.ProcessResult res) {
        List<Database.Error> errs = res.getErrors();
        if (errs != null && !errs.isEmpty()) return errs[0].getMessage();
        return 'The approval request was not accepted.';
    }
}