/**
 * Turns a won services deal into a Deployment Project with its milestones.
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
                     description='Creates a deployment project and its milestones from a won services opportunity.'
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
        createMilestones(projects);
    }

    private static void createMilestones(List<Project__c> projects) {
        List<Milestone_Template__mdt> templates = [
            SELECT MasterLabel, Sequence__c, Percent_Of_Value__c, Offset_Days__c
            FROM Milestone_Template__mdt
            WHERE Project_Type__c = 'Pump Rollout'
            ORDER BY Sequence__c];
        if (templates.isEmpty()) return;

        List<Milestone__c> milestones = new List<Milestone__c>();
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
    }
}