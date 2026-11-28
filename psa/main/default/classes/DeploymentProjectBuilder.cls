/**
 * Turns a won services deal into a Deployment Project with its milestones and
 * its task plan.
 *
 * Called from a record-triggered flow rather than a trigger: the flow owns the
 * entry criteria an admin may want to change, this owns the logic that reads
 * Custom Metadata and inserts a parent plus children in one transaction.
 *
 * Bulk-safe throughout. The duplicate guard is not optional -- an opportunity that
 * is reopened and re-closed fires the flow again, and without the check the
 * hospital ends up with two deployment projects and two sets of invoices.
 */
public with sharing class DeploymentProjectBuilder {

    @InvocableMethod(label='Create Deployment Project'
                     description='Creates a deployment project, its milestones and its task plan from a won services opportunity.'
                     category='CuraNova PSA')
    public static void build(List<Id> opportunityIds) {
        if (opportunityIds == null || opportunityIds.isEmpty()) return;

        Set<Id> oppIds = new Set<Id>(opportunityIds);
        oppIds.remove(null);
        if (oppIds.isEmpty()) return;

        // Guard: drop any opportunity that already produced a project.
        for (Project__c existing : [SELECT Opportunity__c FROM Project__c
                                    WHERE Opportunity__c IN :oppIds]) {
            oppIds.remove(existing.Opportunity__c);
        }
        if (oppIds.isEmpty()) return;

        List<Opportunity> opps = [
            SELECT Id, Name, AccountId, Amount, Deployment_Fee__c, CloseDate
            FROM Opportunity WHERE Id IN :oppIds];
        if (opps.isEmpty()) return;

        List<Project__c> projects = new List<Project__c>();
        for (Opportunity o : opps) {
            Decimal fee = (o.Deployment_Fee__c != null && o.Deployment_Fee__c > 0)
                          ? o.Deployment_Fee__c : 0;
            Date starts = (o.CloseDate != null) ? o.CloseDate : Date.today();

            projects.add(new Project__c(
                Name = (o.Name != null && o.Name.length() > 70 ? o.Name.substring(0, 70) : o.Name),
                Account__c = o.AccountId,
                Opportunity__c = o.Id,
                Status__c = 'Planned',
                Type__c = 'Fixed Price',
                Practice__c = 'Biomedical Engineering',
                Region__c = 'Pune',
                Start_Date__c = starts,
                End_Date__c = starts.addDays(70),
                Contract_Value__c = fee));
        }

        insert projects;
        List<Milestone__c> milestones = createMilestones(projects);
        createTasks(projects, milestones);
    }

    private static List<Milestone__c> createMilestones(List<Project__c> projects) {
        List<Milestone__c> milestones = new List<Milestone__c>();

        List<Milestone_Template__mdt> templates = [
            SELECT MasterLabel, Sequence__c, Percent_Of_Value__c, Offset_Days__c
            FROM Milestone_Template__mdt
            WHERE Project_Type__c = 'Pump Rollout'
            ORDER BY Sequence__c];
        if (templates.isEmpty()) return milestones;

        for (Project__c p : projects) {
            Decimal value = (p.Contract_Value__c == null) ? 0 : p.Contract_Value__c;
            for (Milestone_Template__mdt t : templates) {
                Decimal share = (t.Percent_Of_Value__c == null) ? 0 : t.Percent_Of_Value__c;
                Integer offset = (t.Offset_Days__c == null) ? 0 : Integer.valueOf(t.Offset_Days__c);

                milestones.add(new Milestone__c(
                    Name = t.MasterLabel,
                    Project__c = p.Id,
                    Sequence__c = t.Sequence__c,
                    Amount__c = (value * share / 100).setScale(2),
                    Target_Date__c = p.Start_Date__c.addDays(offset),
                    Status__c = 'Not Started'));
            }
        }

        if (!milestones.isEmpty()) insert milestones;
        return milestones;
    }

    /**
     * The task plan, from Custom Metadata, so the delivery team can change the
     * standard shape of a deployment without a release.
     *
     * A template with a blank Practice applies to every practice; one that names a
     * practice applies only there. Each task is attached to the earliest milestone
     * it finishes on or before, which is what makes milestone completion meaningful:
     * the milestone is billable because the tasks feeding it are done.
     *
     * One query for the templates whatever the number of projects.
     */
    private static void createTasks(List<Project__c> projects, List<Milestone__c> milestones) {
        if (projects == null || projects.isEmpty()) return;

        List<Task_Template__mdt> templates = [
            SELECT MasterLabel, Practice__c, Sequence__c, Offset_Days__c,
                   Duration_Days__c, Planned_Hours__c
            FROM Task_Template__mdt
            ORDER BY Sequence__c];
        if (templates.isEmpty()) return;

        // Milestones per project, earliest target date first, so a task can be
        // matched to the one it feeds.
        Map<Id, List<Milestone__c>> milestonesByProject = new Map<Id, List<Milestone__c>>();
        if (milestones != null) {
            for (Milestone__c m : milestones) {
                if (!milestonesByProject.containsKey(m.Project__c)) {
                    milestonesByProject.put(m.Project__c, new List<Milestone__c>());
                }
                milestonesByProject.get(m.Project__c).add(m);
            }
        }

        List<Project_Task__c> tasks = new List<Project_Task__c>();
        for (Project__c p : projects) {
            List<Milestone__c> theirs = milestonesByProject.get(p.Id);

            for (Task_Template__mdt t : templates) {
                Boolean appliesHere = String.isBlank(t.Practice__c)
                                      || t.Practice__c == p.Practice__c;
                if (!appliesHere) continue;

                Integer offset = (t.Offset_Days__c == null) ? 0 : Integer.valueOf(t.Offset_Days__c);
                Integer runs = (t.Duration_Days__c == null || t.Duration_Days__c < 1)
                               ? 1 : Integer.valueOf(t.Duration_Days__c);

                Date starts = p.Start_Date__c.addDays(offset);
                Date ends = starts.addDays(runs - 1);

                tasks.add(new Project_Task__c(
                    Name = t.MasterLabel,
                    Project__c = p.Id,
                    Milestone__c = milestoneFor(theirs, ends),
                    Sequence__c = t.Sequence__c,
                    Start_Date__c = starts,
                    End_Date__c = ends,
                    Planned_Hours__c = t.Planned_Hours__c,
                    Percent_Complete__c = 0,
                    Status__c = 'Not Started'));
            }
        }

        if (!tasks.isEmpty()) insert tasks;
    }

    /** The earliest milestone the task finishes on or before; null if none fits. */
    private static Id milestoneFor(List<Milestone__c> milestones, Date taskEnd) {
        if (milestones == null || milestones.isEmpty() || taskEnd == null) return null;

        Milestone__c best = null;
        for (Milestone__c m : milestones) {
            if (m.Target_Date__c == null || m.Target_Date__c < taskEnd) continue;
            if (best == null || m.Target_Date__c < best.Target_Date__c) best = m;
        }
        return (best == null) ? null : best.Id;
    }
}