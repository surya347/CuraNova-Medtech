/**
 * Tests assert behaviour, not coverage. Every one of these checks a number the
 * business would notice being wrong.
 */
@isTest
private class ProjectRollupServiceTest {

    @isTest
    static void approvedHoursRollUpWithCostAndRevenue() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 500000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = PSA_TestDataFactory.timecard(p, eng, 'Approved');

        List<Timecard_Entry__c> rows = PSA_TestDataFactory.entries(t, a, 4, 8, true);
        rows.addAll(PSA_TestDataFactory.entries(t, a, 1, 5, false));

        Test.startTest();
        insert rows;
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c, Actual_Cost__c, Billed_Amount__c,
                            Margin__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(37, after.Actual_Hours__c, 'All approved hours count toward effort');
        System.assertEquals(37000, after.Actual_Cost__c, 'Cost uses every hour, billable or not');
        System.assertEquals(64000, after.Billed_Amount__c, 'Only billable hours earn revenue');
        System.assertEquals(463000, after.Margin__c, 'Margin is contract value less actual cost');
    }

    @isTest
    static void unapprovedTimecardsAreIgnored() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 500000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c draft = PSA_TestDataFactory.timecard(p, eng, 'Draft');

        Test.startTest();
        insert PSA_TestDataFactory.entries(draft, a, 5, 8, true);
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(0, after.Actual_Hours__c,
            'Hours an approver has not seen must not reach the project');
    }

    @isTest
    static void approvingATimecardPullsItsHoursIn() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 500000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = PSA_TestDataFactory.timecard(p, eng, 'Submitted');
        insert PSA_TestDataFactory.entries(t, a, 5, 8, true);

        Test.startTest();
        t.Status__c = 'Approved';
        update t;
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(40, after.Actual_Hours__c, 'Approval brings the hours in');
    }

    @isTest
    static void deletingEntriesReducesTheTotal() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 500000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = PSA_TestDataFactory.timecard(p, eng, 'Approved');
        List<Timecard_Entry__c> rows = PSA_TestDataFactory.entries(t, a, 5, 8, true);
        insert rows;

        Test.startTest();
        delete rows;
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(0, after.Actual_Hours__c, 'A removed entry must reduce the total');
    }

    @isTest
    static void twoHundredEntriesInOneTransaction() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 5000000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = PSA_TestDataFactory.timecard(p, eng, 'Approved');

        Test.startTest();
        insert PSA_TestDataFactory.entries(t, a, 200, 8, true);
        Integer queriesUsed = Limits.getQueries();
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(1600, after.Actual_Hours__c, 'Quarter-end volume must still total correctly');
        System.assert(queriesUsed < 20,
            'The rollup must not scale its query count with record count. Used: ' + queriesUsed);
    }

    @isTest
    static void bypassSilencesTheHandlers() {
        Account client = PSA_TestDataFactory.hospital('Test Hospital');
        Account employer = PSA_TestDataFactory.hospital('Test Employer');
        Contact eng = PSA_TestDataFactory.engineer(employer, 'Engineer', 2000, 1000);
        Project__c p = PSA_TestDataFactory.project(client, 500000);
        Assignment__c a = PSA_TestDataFactory.assignment(p, eng, 2000, 1000);
        Timecard__c t = PSA_TestDataFactory.timecard(p, eng, 'Approved');

        insert new PSA_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(),
                                   Bypass_Triggers__c = true);

        Test.startTest();
        insert PSA_TestDataFactory.entries(t, a, 5, 8, true);
        Test.stopTest();

        Project__c after = [SELECT Actual_Hours__c FROM Project__c WHERE Id = :p.Id];
        System.assertEquals(0, after.Actual_Hours__c,
            'With the bypass on, a data load must not fire rollups record by record');
    }
}