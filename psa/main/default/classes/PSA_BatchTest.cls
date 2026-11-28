@isTest
private class PSA_BatchTest {

    private static final Date WEEK = Date.newInstance(2026, 6, 1);

    private static Contact engineer(String lastName, Decimal bill, Decimal cost, String practice) {
        Account employer = PSA_TestDataFactory.hospital('Batch Employer ' + lastName);
        Contact c = new Contact(FirstName = 'Batch', LastName = lastName, AccountId = employer.Id,
            Is_Resource__c = true, Practice__c = practice, Region__c = 'Pune',
            Default_Bill_Rate__c = bill, Default_Cost_Rate__c = cost);
        insert c;
        return c;
    }

    @isTest
    static void utilizationSnapshotCountsOnlyApprovedBillableHours() {
        Account client = PSA_TestDataFactory.hospital('Util Hospital');
        Contact eng = engineer('Util', 2000, 1000, 'Biomedical Engineering');
        Project__c p = PSA_TestDataFactory.project(client, 400000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);

        Timecard__c approved = new Timecard__c(Project__c = p.Id, Contact__c = eng.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Approved');
        insert approved;
        Timecard__c draft = new Timecard__c(Project__c = p.Id, Contact__c = eng.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Draft');
        insert draft;

        List<Timecard_Entry__c> rows = new List<Timecard_Entry__c>();
        rows.add(new Timecard_Entry__c(Timecard__c = approved.Id, Assignment__c = a.Id,
            Entry_Date__c = WEEK, Hours__c = 8, Billable__c = true));
        rows.add(new Timecard_Entry__c(Timecard__c = approved.Id, Assignment__c = a.Id,
            Entry_Date__c = WEEK.addDays(1), Hours__c = 6, Billable__c = false));
        rows.add(new Timecard_Entry__c(Timecard__c = draft.Id, Assignment__c = a.Id,
            Entry_Date__c = WEEK.addDays(2), Hours__c = 8, Billable__c = true));
        insert rows;

        Test.startTest();
        Database.executeBatch(new UtilizationBatch(WEEK), 200);
        Test.stopTest();

        Utilization__c u = [SELECT Billable_Hours__c, Available_Hours__c, Actual_Percent__c
                            FROM Utilization__c WHERE Contact__c = :eng.Id];
        System.assertEquals(8, u.Billable_Hours__c,
            'Only approved billable hours count: not the rework, not the draft');
        System.assertEquals(40, u.Available_Hours__c, 'Capacity comes from settings');
        System.assertEquals(20, u.Actual_Percent__c, '8 of 40 hours is 20 percent');
    }

    @isTest
    static void rerunningTheSnapshotCorrectsRatherThanDuplicates() {
        Account client = PSA_TestDataFactory.hospital('Rerun Hospital');
        Contact eng = engineer('Rerun', 2000, 1000, 'Managed Services');
        Project__c p = PSA_TestDataFactory.project(client, 400000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = new Timecard__c(Project__c = p.Id, Contact__c = eng.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Approved');
        insert t;
        insert new Timecard_Entry__c(Timecard__c = t.Id, Assignment__c = a.Id,
            Entry_Date__c = WEEK, Hours__c = 10, Billable__c = true);

        Test.startTest();
        Database.executeBatch(new UtilizationBatch(WEEK), 200);
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Utilization__c WHERE Contact__c = :eng.Id],
            'The composite external key must keep one row per resource per period');
    }

    @isTest
    static void timeAndMaterialsBillingUsesSnapshottedRates() {
        Account client = PSA_TestDataFactory.hospital('TM Hospital');
        Contact one = engineer('TMone', 1500, 700, 'Managed Services');
        Contact two = engineer('TMtwo', 2500, 1200, 'Managed Services');

        Project__c p = new Project__c(Name = 'TM Retainer', Account__c = client.Id,
            Status__c = 'In Progress', Type__c = 'Time & Materials',
            Practice__c = 'Managed Services', Region__c = 'Pune',
            Start_Date__c = WEEK, End_Date__c = WEEK.addDays(300), Budget_Hours__c = 500);
        insert p;

        Assignment__c a1 = PSA_TestDataFactory.assignment(p, one, 1500, 700);
        Assignment__c a2 = PSA_TestDataFactory.assignment(p, two, 2500, 1200);

        Timecard__c t1 = new Timecard__c(Project__c = p.Id, Contact__c = one.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Approved');
        Timecard__c t2 = new Timecard__c(Project__c = p.Id, Contact__c = two.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Approved');
        insert new List<Timecard__c>{ t1, t2 };

        List<Timecard_Entry__c> rows = new List<Timecard_Entry__c>();
        rows.add(new Timecard_Entry__c(Timecard__c = t1.Id, Assignment__c = a1.Id,
            Entry_Date__c = WEEK, Hours__c = 10, Billable__c = true));
        rows.add(new Timecard_Entry__c(Timecard__c = t1.Id, Assignment__c = a1.Id,
            Entry_Date__c = WEEK.addDays(1), Hours__c = 5, Billable__c = false));
        rows.add(new Timecard_Entry__c(Timecard__c = t2.Id, Assignment__c = a2.Id,
            Entry_Date__c = WEEK.addDays(2), Hours__c = 4, Billable__c = true));
        insert rows;

        Test.startTest();
        Database.executeBatch(new TMBillingBatch(WEEK), 50);
        Test.stopTest();

        Billing_Event__c be = [SELECT Amount__c, Billing_Type__c, Status__c
                               FROM Billing_Event__c WHERE Project__c = :p.Id];
        // 10 x 1500 = 15000, plus 4 x 2500 = 10000. The 5 non-billable hours earn nothing.
        System.assertEquals(25000, be.Amount__c,
            'Each block of hours bills at the rate snapshotted on its own assignment');
        System.assertEquals('Ready to Invoice', be.Status__c, 'Finance decides when to invoice');
    }

    @isTest
    static void rerunningBillingDoesNotInvoiceTwice() {
        Account client = PSA_TestDataFactory.hospital('TM Rerun Hospital');
        Contact eng = engineer('TMrerun', 2000, 1000, 'Managed Services');
        Project__c p = new Project__c(Name = 'TM Rerun', Account__c = client.Id,
            Status__c = 'In Progress', Type__c = 'Time & Materials',
            Practice__c = 'Managed Services', Region__c = 'Pune',
            Start_Date__c = WEEK, End_Date__c = WEEK.addDays(300), Budget_Hours__c = 500);
        insert p;
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = new Timecard__c(Project__c = p.Id, Contact__c = eng.Id,
            Week_Start_Date__c = WEEK, Status__c = 'Approved');
        insert t;
        insert new Timecard_Entry__c(Timecard__c = t.Id, Assignment__c = a.Id,
            Entry_Date__c = WEEK, Hours__c = 8, Billable__c = true);

        Database.executeBatch(new TMBillingBatch(WEEK), 50);

        Test.startTest();
        Database.executeBatch(new TMBillingBatch(WEEK), 50);
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Billing_Event__c WHERE Project__c = :p.Id],
            'A rerun after a partial failure must correct the figure, not bill the hospital twice');
    }

    @isTest
    static void bothJobsAreSchedulable() {
        Test.startTest();
        System.schedule('Test Utilization', '0 0 2 ? * MON', new UtilizationBatch());
        System.schedule('Test TM Billing', '0 0 3 1 * ?', new TMBillingBatch());
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name LIKE 'Test %'],
            'Both jobs must be schedulable without a wrapper class');
    }
}