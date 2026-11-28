@isTest
private class WorkPlannerControllerTest {

    private static final Date MONDAY = Date.newInstance(2026, 6, 1);

    private static Contact engineer(String lastName) {
        Account employer = PSA_TestDataFactory.hospital('Planner Employer ' + lastName);
        Contact c = new Contact(FirstName = 'Planner', LastName = lastName,
            AccountId = employer.Id, Is_Resource__c = true,
            Resource_Role__c = 'Biomedical Engineer', Region__c = 'Pune',
            Practice__c = 'Biomedical Engineering',
            Default_Bill_Rate__c = 2000, Default_Cost_Rate__c = 1000);
        insert c;
        return c;
    }

    @isTest
    static void gridShapeMatchesTheRequestedWindow() {
        engineer('Shape');

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 4);
        Test.stopTest();

        System.assertEquals(4, p.weekLabels.size(), 'Four weeks requested, four columns returned');
        System.assertEquals(1, p.rows.size());
        System.assertEquals(4, p.rows[0].cells.size(), 'Every engineer gets a cell per week');
        System.assertEquals(40, p.capacity);
    }

    @isTest
    static void anUnbookedEngineerReadsAsFree() {
        engineer('Idle');

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 2);
        Test.stopTest();

        System.assertEquals('cell free', p.rows[0].cells[0].cellClass);
        System.assertEquals(0, p.rows[0].cells[0].hours);
        System.assertEquals(false, p.rows[0].hasOverAllocation);
    }

    @isTest
    static void partialAndFullWeeksAreDistinguished() {
        Contact c = engineer('Partial');
        Project__c proj = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Planner Hospital'), 400000);
        insert new Assignment__c(Project__c = proj.Id, Contact__c = c.Id,
            Start_Date__c = MONDAY, End_Date__c = MONDAY.addDays(6),
            Hours_Per_Week__c = 20, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
            Status__c = 'Confirmed');

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 2);
        Test.stopTest();

        System.assertEquals('cell partial', p.rows[0].cells[0].cellClass, '20 of 40 hours');
        System.assertEquals(20, p.rows[0].cells[0].hours);
        System.assertEquals('cell free', p.rows[0].cells[1].cellClass,
            'The booking ends before the second week');
    }

    @isTest
    static void softBookedWeeksAreShownButNotCountedAsFirm() {
        Contact c = engineer('Held');
        Project__c proj = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Held Hospital'), 400000);
        insert new Assignment__c(Project__c = proj.Id, Contact__c = c.Id,
            Start_Date__c = MONDAY, End_Date__c = MONDAY.addDays(13),
            Hours_Per_Week__c = 40, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
            Status__c = 'Soft Booked');

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 2);
        Test.stopTest();

        System.assertEquals('cell soft', p.rows[0].cells[0].cellClass,
            'A hold is visible to the planner but is not firm capacity');
        System.assertEquals(0, p.rows[0].cells[0].hours);
        System.assertEquals(40, p.rows[0].cells[0].softHours);
    }

    @isTest
    static void overAllocationIsFlaggedOnTheRow() {
        Contact c = engineer('Overbooked');
        Project__c a = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Over A'), 400000);
        Project__c b = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Over B'), 400000);

        // Two overlapping confirmed bookings, created with the guard bypassed so the
        // planner can be tested against data that already went wrong.
        insert new PSA_Settings__c(SetupOwnerId = UserInfo.getOrganizationId(),
                                   Bypass_Triggers__c = true);
        insert new List<Assignment__c>{
            new Assignment__c(Project__c = a.Id, Contact__c = c.Id,
                Start_Date__c = MONDAY, End_Date__c = MONDAY.addDays(6),
                Hours_Per_Week__c = 40, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
                Status__c = 'Confirmed'),
            new Assignment__c(Project__c = b.Id, Contact__c = c.Id,
                Start_Date__c = MONDAY, End_Date__c = MONDAY.addDays(6),
                Hours_Per_Week__c = 15, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
                Status__c = 'Confirmed')
        };

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 2);
        Test.stopTest();

        System.assertEquals(55, p.rows[0].cells[0].hours);
        System.assertEquals('cell over', p.rows[0].cells[0].cellClass);
        System.assertEquals(true, p.rows[0].hasOverAllocation,
            'The row flag is what drives the warning above the grid');
    }

    @isTest
    static void plannerStaysBulkSafeAcrossManyEngineersAndWeeks() {
        Account employer = PSA_TestDataFactory.hospital('Bulk Planner Employer');
        List<Contact> crew = new List<Contact>();
        for (Integer i = 0; i < 40; i++) {
            crew.add(new Contact(FirstName = 'Grid', LastName = 'Engineer' + i,
                AccountId = employer.Id, Is_Resource__c = true,
                Resource_Role__c = 'Biomedical Engineer', Region__c = 'Pune',
                Practice__c = 'Biomedical Engineering',
                Default_Bill_Rate__c = 2000, Default_Cost_Rate__c = 1000));
        }
        insert crew;

        Project__c proj = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Bulk Planner Hospital'), 400000);
        List<Assignment__c> bookings = new List<Assignment__c>();
        for (Contact c : crew) {
            bookings.add(new Assignment__c(Project__c = proj.Id, Contact__c = c.Id,
                Start_Date__c = MONDAY, End_Date__c = MONDAY.addDays(60),
                Hours_Per_Week__c = 40, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
                Status__c = 'Confirmed'));
        }
        insert bookings;

        Test.startTest();
        WorkPlannerController.Planner p =
            WorkPlannerController.getPlanner(String.valueOf(MONDAY), 12);
        Integer queriesUsed = Limits.getQueries();
        Test.stopTest();

        System.assertEquals(40, p.rows.size());
        System.assertEquals(12, p.weekLabels.size());
        System.assert(queriesUsed < 10,
            'A 40 by 12 grid must not query per cell. Used: ' + queriesUsed);
    }
}