@isTest
public class PSA_TestDataFactory {

    public static Account hospital(String name) {
        Account a = new Account(Name = name);
        insert a;
        return a;
    }

    public static Contact engineer(Account employer, String lastName, Decimal bill, Decimal cost) {
        Contact c = new Contact(
            FirstName = 'Test', LastName = lastName, AccountId = employer.Id,
            Is_Resource__c = true, Resource_Role__c = 'Biomedical Engineer',
            Practice__c = 'Biomedical Engineering', Region__c = 'Pune',
            Default_Bill_Rate__c = bill, Default_Cost_Rate__c = cost);
        insert c;
        return c;
    }

    public static Project__c project(Account client, Decimal contractValue) {
        Project__c p = new Project__c(
            Name = 'Test Rollout', Account__c = client.Id, Status__c = 'In Progress',
            Type__c = 'Fixed Price', Practice__c = 'Biomedical Engineering',
            Region__c = 'Pune', Start_Date__c = Date.today().addDays(-30),
            End_Date__c = Date.today().addDays(30), Contract_Value__c = contractValue,
            Budget_Hours__c = 400);
        insert p;
        return p;
    }

    public static Assignment__c assignment(Project__c p, Contact c, Decimal bill, Decimal cost) {
        Assignment__c a = new Assignment__c(
            Project__c = p.Id, Contact__c = c.Id,
            Start_Date__c = p.Start_Date__c, End_Date__c = p.End_Date__c,
            Hours_Per_Week__c = 40, Bill_Rate__c = bill, Cost_Rate__c = cost,
            Status__c = 'Confirmed');
        insert a;
        return a;
    }

    public static Timecard__c timecard(Project__c p, Contact c, String status) {
        Timecard__c t = new Timecard__c(
            Project__c = p.Id, Contact__c = c.Id,
            Week_Start_Date__c = Date.today().toStartOfWeek(), Status__c = status);
        insert t;
        return t;
    }

    /** Builds entries without inserting, so a test can insert them in one DML. */
    public static List<Timecard_Entry__c> entries(
            Timecard__c t, Assignment__c a, Integer howMany, Decimal hours, Boolean billable) {
        List<Timecard_Entry__c> rows = new List<Timecard_Entry__c>();
        for (Integer i = 0; i < howMany; i++) {
            rows.add(new Timecard_Entry__c(
                Timecard__c = t.Id, Assignment__c = a.Id,
                Entry_Date__c = Date.today().addDays(-i),
                Hours__c = hours, Billable__c = billable));
        }
        return rows;
    }
}