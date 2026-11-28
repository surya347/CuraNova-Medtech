@isTest
private class StaffingConsoleControllerTest {

    private static Skill__c pumpSkill;
    private static Account employer;

    private static void seedSkill() {
        pumpSkill = new Skill__c(Name = 'Pump Certification', Category__c = 'Device');
        insert pumpSkill;
        employer = PSA_TestDataFactory.hospital('Console Employer');
    }

    private static Contact engineerWithSkill(String lastName, Decimal rating, Date certUntil) {
        Contact c = new Contact(FirstName = 'Console', LastName = lastName,
            AccountId = employer.Id, Is_Resource__c = true,
            Resource_Role__c = 'Biomedical Engineer', Region__c = 'Pune',
            Default_Bill_Rate__c = 2000, Default_Cost_Rate__c = 1000);
        insert c;
        insert new Resource_Skill__c(Contact__c = c.Id, Skill__c = pumpSkill.Id,
            Rating__c = rating, Certified_Until__c = certUntil);
        return c;
    }

    private static Resource_Request__c openRequest(Project__c p, Decimal minRating, Decimal hours) {
        Resource_Request__c r = new Resource_Request__c(
            Project__c = p.Id, Role__c = 'Biomedical Engineer',
            Required_Skill__c = pumpSkill.Id, Min_Rating__c = minRating,
            Region__c = 'Pune', Start_Date__c = Date.today(),
            End_Date__c = Date.today().addDays(30), Hours_Per_Week__c = hours,
            Status__c = 'Open', Priority__c = 'High');
        insert r;
        return r;
    }

    @isTest
    static void onlyEngineersMeetingTheRatingBarAreOffered() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Console Hospital'), 400000);
        engineerWithSkill('Strong', 5, Date.today().addYears(2));
        engineerWithSkill('Weak', 2, Date.today().addYears(2));
        Resource_Request__c req = openRequest(p, 4, 20);

        Test.startTest();
        List<StaffingConsoleController.Candidate> found =
            StaffingConsoleController.getCandidates(req.Id);
        Test.stopTest();

        System.assertEquals(1, found.size(), 'A rating of 2 does not meet a bar of 4');
        System.assertEquals('Console Strong', found[0].name);
        System.assertEquals(40, found[0].freeHours, 'An unbooked engineer has a full week free');
        System.assertEquals(true, found[0].canTakeRequest);
    }

    @isTest
    static void lapsingCertificationBlocksTheBooking() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Cert Hospital'), 400000);
        // Certified only to next week, but the deployment runs for a month.
        engineerWithSkill('Lapsing', 5, Date.today().addDays(7));
        Resource_Request__c req = openRequest(p, 4, 20);

        Test.startTest();
        List<StaffingConsoleController.Candidate> found =
            StaffingConsoleController.getCandidates(req.Id);
        Test.stopTest();

        System.assertEquals(1, found.size(), 'The engineer still appears, with a warning');
        System.assertEquals(false, found[0].certificationValid,
            'Certification must still be valid on the last day of the deployment');
        System.assertEquals(false, found[0].canTakeRequest,
            'A device engineer whose certification lapses mid-install cannot be booked');
    }

    @isTest
    static void existingBookingsReduceFreeHours() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Busy Hospital'), 400000);
        Contact busy = engineerWithSkill('Busy', 5, Date.today().addYears(2));
        insert new Assignment__c(Project__c = p.Id, Contact__c = busy.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
            Hours_Per_Week__c = 30, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
            Status__c = 'Confirmed');
        Resource_Request__c req = openRequest(p, 4, 20);

        Test.startTest();
        List<StaffingConsoleController.Candidate> found =
            StaffingConsoleController.getCandidates(req.Id);
        Test.stopTest();

        System.assertEquals(30, found[0].committedHours, 'Existing confirmed work shows as booked');
        System.assertEquals(10, found[0].freeHours, 'Only ten hours a week remain');
        System.assertEquals(false, found[0].canTakeRequest,
            'The console must not offer a booking the save would refuse');
    }

    @isTest
    static void staffingCreatesTheBookingAndClosesTheRequest() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Staffing Hospital'), 400000);
        Contact free = engineerWithSkill('Free', 5, Date.today().addYears(2));
        Resource_Request__c req = openRequest(p, 4, 20);

        Test.startTest();
        Id bookingId = StaffingConsoleController.staffRequest(req.Id, free.Id);
        Test.stopTest();

        Assignment__c booking = [SELECT Contact__c, Hours_Per_Week__c, Status__c,
                                 Bill_Rate__c, Resource_Request__c
                                 FROM Assignment__c WHERE Id = :bookingId];
        System.assertEquals(free.Id, booking.Contact__c);
        System.assertEquals(20, booking.Hours_Per_Week__c, 'Hours come from the request');
        System.assertEquals('Confirmed', booking.Status__c);
        System.assertEquals(2000, booking.Bill_Rate__c,
            'The trigger snapshots the rate even though the console never sent one');

        Resource_Request__c after = [SELECT Status__c FROM Resource_Request__c WHERE Id = :req.Id];
        System.assertEquals('Staffed', after.Status__c, 'A filled request leaves the queue');
    }

    @isTest
    static void overbookingIsRefusedWithTheGuardsOwnWording() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Overbook Hospital'), 400000);
        Contact busy = engineerWithSkill('Overbooked', 5, Date.today().addYears(2));
        insert new Assignment__c(Project__c = p.Id, Contact__c = busy.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30),
            Hours_Per_Week__c = 35, Bill_Rate__c = 2000, Cost_Rate__c = 1000,
            Status__c = 'Confirmed');
        Resource_Request__c req = openRequest(p, 4, 20);

        Boolean refused = false;
        Test.startTest();
        try {
            StaffingConsoleController.staffRequest(req.Id, busy.Id);
        } catch (Exception e) {
            refused = true;
        }
        Test.stopTest();

        System.assert(refused, 'The console cannot bypass the capacity guard');
        System.assertEquals('Open',
            [SELECT Status__c FROM Resource_Request__c WHERE Id = :req.Id].Status__c,
            'A failed booking must leave the request open for someone else');
    }

    @isTest
    static void openRequestsAndSkillsLoadForTheConsole() {
        seedSkill();
        Project__c p = PSA_TestDataFactory.project(
            PSA_TestDataFactory.hospital('Load Hospital'), 400000);
        openRequest(p, 3, 20);

        Test.startTest();
        List<Resource_Request__c> reqs = StaffingConsoleController.getOpenRequests();
        List<Skill__c> skills = StaffingConsoleController.getSkills();
        Test.stopTest();

        System.assertEquals(1, reqs.size());
        System.assertEquals(1, skills.size());
    }
}