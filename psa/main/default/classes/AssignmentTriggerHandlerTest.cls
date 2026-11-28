@isTest
private class AssignmentTriggerHandlerTest {

    private static Project__c setupProject() {
        Account client = PSA_TestDataFactory.hospital('Guard Test Hospital');
        return PSA_TestDataFactory.project(client, 500000);
    }

    private static Contact setupEngineer() {
        Account employer = PSA_TestDataFactory.hospital('Guard Test Employer');
        return PSA_TestDataFactory.engineer(employer, 'Guarded', 2000, 1000);
    }

    @isTest
    static void ratesSnapshotFromTheEngineer() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();

        Test.startTest();
        Assignment__c a = new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(10),
            Hours_Per_Week__c = 20, Status__c = 'Confirmed');
        insert a;
        Test.stopTest();

        a = [SELECT Bill_Rate__c, Cost_Rate__c FROM Assignment__c WHERE Id = :a.Id];
        System.assertEquals(2000, a.Bill_Rate__c, 'Bill rate copies from the engineer at staffing time');
        System.assertEquals(1000, a.Cost_Rate__c, 'Cost rate copies from the engineer at staffing time');
    }

    @isTest
    static void explicitRatesSurviveTheSnapshot() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();

        Test.startTest();
        Assignment__c a = new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(10),
            Hours_Per_Week__c = 20, Bill_Rate__c = 3333, Cost_Rate__c = 1111,
            Status__c = 'Confirmed');
        insert a;
        Test.stopTest();

        a = [SELECT Bill_Rate__c FROM Assignment__c WHERE Id = :a.Id];
        System.assertEquals(3333, a.Bill_Rate__c, 'A negotiated rate must not be overwritten by the default');
    }

    @isTest
    static void overlappingConfirmedBookingIsRefused() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();
        insert new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
            Hours_Per_Week__c = 30, Status__c = 'Confirmed');

        Boolean refused = false;
        Test.startTest();
        try {
            insert new Assignment__c(
                Project__c = p.Id, Contact__c = eng.Id,
                Start_Date__c = Date.today().addDays(10), End_Date__c = Date.today().addDays(40),
                Hours_Per_Week__c = 20, Status__c = 'Confirmed');
        } catch (DmlException e) {
            refused = true;
            System.assert(e.getMessage().contains('capacity'),
                'The error should tell the staffing manager why: ' + e.getMessage());
        }
        Test.stopTest();

        System.assert(refused, '30 + 20 hours over the same dates must not be allowed');
    }

    @isTest
    static void nonOverlappingDatesAreFine() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();
        insert new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(10),
            Hours_Per_Week__c = 40, Status__c = 'Confirmed');

        Test.startTest();
        insert new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today().addDays(11), End_Date__c = Date.today().addDays(20),
            Hours_Per_Week__c = 40, Status__c = 'Confirmed');
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM Assignment__c WHERE Contact__c = :eng.Id],
            'Back-to-back full-time bookings are legitimate');
    }

    @isTest
    static void softBookedDoesNotConsumeCapacity() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();
        insert new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
            Hours_Per_Week__c = 40, Status__c = 'Soft Booked');

        Test.startTest();
        insert new Assignment__c(
            Project__c = p.Id, Contact__c = eng.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
            Hours_Per_Week__c = 40, Status__c = 'Confirmed');
        Test.stopTest();

        System.assertEquals(2, [SELECT COUNT() FROM Assignment__c WHERE Contact__c = :eng.Id],
            'A hold placed while a hospital decides must not block a real booking');
    }

    @isTest
    static void twoOverlappingRowsInOneTransactionAreCaught() {
        Project__c p = setupProject();
        Contact eng = setupEngineer();

        List<Assignment__c> both = new List<Assignment__c>{
            new Assignment__c(Project__c = p.Id, Contact__c = eng.Id,
                Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
                Hours_Per_Week__c = 30, Status__c = 'Confirmed'),
            new Assignment__c(Project__c = p.Id, Contact__c = eng.Id,
                Start_Date__c = Date.today().addDays(5), End_Date__c = Date.today().addDays(20),
                Hours_Per_Week__c = 30, Status__c = 'Confirmed')
        };

        Boolean refused = false;
        Test.startTest();
        try {
            insert both;
        } catch (DmlException e) {
            refused = true;
        }
        Test.stopTest();

        System.assert(refused,
            'Rows in the same transaction must count against each other, or a data load slips past the guard');
    }

    @isTest
    static void guardStaysBulkSafe() {
        Project__c p = setupProject();
        Account employer = PSA_TestDataFactory.hospital('Bulk Employer');
        List<Contact> crew = new List<Contact>();
        for (Integer i = 0; i < 50; i++) {
            crew.add(new Contact(FirstName = 'Bulk', LastName = 'Engineer' + i,
                AccountId = employer.Id, Is_Resource__c = true,
                Default_Bill_Rate__c = 2000, Default_Cost_Rate__c = 1000));
        }
        insert crew;

        List<Assignment__c> bookings = new List<Assignment__c>();
        for (Contact c : crew) {
            bookings.add(new Assignment__c(
                Project__c = p.Id, Contact__c = c.Id,
                Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
                Hours_Per_Week__c = 40, Status__c = 'Confirmed'));
        }

        Test.startTest();
        insert bookings;
        Integer queriesUsed = Limits.getQueries();
        Test.stopTest();

        System.assertEquals(50, [SELECT COUNT() FROM Assignment__c WHERE Project__c = :p.Id],
            'Fifty distinct engineers at full time is valid');
        System.assert(queriesUsed < 15,
            'Query count must not scale with engineer count. Used: ' + queriesUsed);
    }
}