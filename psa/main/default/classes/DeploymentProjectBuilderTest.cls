/**
 * DeploymentProjectBuilder is what turns a won deal into something delivery can work
 * from, so the duplicate guard matters as much as the happy path: an opportunity that
 * is reopened and re-closed fires the flow twice.
 */
@isTest
private class DeploymentProjectBuilderTest {

    private static final String LONG_NAME =
        'Mahatma Gandhi Memorial Multi Speciality Hospital Infusion Pump Rollout Phase Two';

    @testSetup
    static void setup() {
        Account hospital = PSA_TestDataFactory.hospital('CuraNova Builder Hospital');

        insert new List<Opportunity>{
            new Opportunity(
                Name = LONG_NAME, AccountId = hospital.Id, StageName = 'Prospecting',
                CloseDate = Date.newInstance(2026, 4, 6), Amount = 900000,
                Deployment_Fee__c = 750000),
            new Opportunity(
                Name = 'Bare Deal', AccountId = hospital.Id, StageName = 'Prospecting',
                CloseDate = Date.newInstance(2026, 5, 4))
        };
    }

    private static Id oppIdNamed(String name) {
        return [SELECT Id FROM Opportunity WHERE Name = :name LIMIT 1].Id;
    }

    @isTest
    static void aWonDealBecomesAProjectWithItsMilestones() {
        Id oppId = oppIdNamed(LONG_NAME);
        Integer templates = [SELECT COUNT() FROM Milestone_Template__mdt
                             WHERE Project_Type__c = 'Pump Rollout'];

        Test.startTest();
        DeploymentProjectBuilder.build(new List<Id>{oppId});
        Test.stopTest();

        Project__c p = [SELECT Id, Name, Account__c, Opportunity__c, Status__c, Type__c,
                               Contract_Value__c, Start_Date__c, End_Date__c
                        FROM Project__c WHERE Opportunity__c = :oppId];

        System.assertEquals(750000, p.Contract_Value__c,
            'The contract value should come from the deployment fee, not the deal amount.');
        System.assertEquals('Planned', p.Status__c, 'A new project starts as planned.');
        System.assertEquals(Date.newInstance(2026, 4, 6), p.Start_Date__c,
            'Delivery starts when the deal closes.');
        System.assertEquals(p.Start_Date__c.addDays(70), p.End_Date__c,
            'The default window is ten weeks.');
        System.assertEquals(70, p.Name.length(),
            'A deal name longer than the project name field should be cut, not rejected.');

        System.assertEquals(templates,
            [SELECT COUNT() FROM Milestone__c WHERE Project__c = :p.Id],
            'Every template for a pump rollout should have produced a milestone.');

        Milestone__c first = [SELECT Amount__c, Target_Date__c, Status__c, Sequence__c
                              FROM Milestone__c WHERE Project__c = :p.Id
                              ORDER BY Sequence__c LIMIT 1];
        System.assertEquals(75000, first.Amount__c,
            'The first milestone is ten per cent of the contract value.');
        System.assertEquals('Not Started', first.Status__c, 'Milestones start unworked.');
    }

    /**
     * Documented, not endorsed. A deal with no deployment fee is priced at zero and
     * stamped Fixed Price, and the contract-value validation rule then refuses the
     * insert. So the flow fails loudly instead of leaving a project nobody can bill --
     * but the deal silently produces nothing, which is worth fixing in the builder.
     */
    @isTest
    static void aDealWithNoFeeIsRefusedByTheContractValueRule() {
        Id oppId = oppIdNamed('Bare Deal');

        Boolean refused = false;
        String message = '';
        Test.startTest();
        try {
            DeploymentProjectBuilder.build(new List<Id>{oppId});
        } catch (DmlException e) {
            refused = true;
            message = e.getDmlMessage(0);
        }
        Test.stopTest();

        System.assert(refused, 'A fee-less deal cannot currently produce a project.');
        System.assert(message.contains('contract value'),
            'The contract value rule should be what stops it. Got: ' + message);
        System.assertEquals(0, [SELECT COUNT() FROM Project__c WHERE Opportunity__c = :oppId],
            'A refused insert must leave nothing behind.');
    }

    @isTest
    static void anOpportunityThatAlreadyHasAProjectIsSkipped() {
        Id oppId = oppIdNamed(LONG_NAME);
        DeploymentProjectBuilder.build(new List<Id>{oppId});
        Integer afterFirst = [SELECT COUNT() FROM Project__c WHERE Opportunity__c = :oppId];

        Test.startTest();
        DeploymentProjectBuilder.build(new List<Id>{oppId});
        Test.stopTest();

        System.assertEquals(1, afterFirst, 'The first run should create exactly one project.');
        System.assertEquals(1, [SELECT COUNT() FROM Project__c WHERE Opportunity__c = :oppId],
            'A second run must not give the hospital a second project and a second invoice run.');
        System.assertEquals(
            [SELECT COUNT() FROM Milestone_Template__mdt WHERE Project_Type__c = 'Pump Rollout'],
            [SELECT COUNT() FROM Milestone__c],
            'Nor a second set of milestones.');
    }

    @isTest
    static void emptyAndNullInputAreIgnored() {
        Integer before = [SELECT COUNT() FROM Project__c];

        Test.startTest();
        DeploymentProjectBuilder.build(null);
        DeploymentProjectBuilder.build(new List<Id>());
        DeploymentProjectBuilder.build(new List<Id>{null});
        Test.stopTest();

        System.assertEquals(before, [SELECT COUNT() FROM Project__c],
            'Nothing to build means nothing built, and no exception either.');
    }
}