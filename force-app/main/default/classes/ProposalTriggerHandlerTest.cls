@isTest
private class ProposalTriggerHandlerTest {

    static Deal__c createDeal(String stage) {
        Deal__c d = new Deal__c(
            Name          = 'Test Deal',
            Deal_Stage__c = stage,
            Probability__c = 30
        );
        insert d;
        return d;
    }

    static Proposal__c createProposal(Id dealId, String status) {
        Proposal__c p = new Proposal__c(
            Deal__c              = dealId,
            Proposal_Status__c   = status,
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert p;
        return p;
    }

    @isTest
    static void testSentToClientStampsSentDate() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Internal Review');

        Test.startTest();
        prop.Proposal_Status__c = 'Sent to Client';
        update prop;
        Test.stopTest();

        Proposal__c updated = [
            SELECT Sent_Date__c, Expiry_Date__c FROM Proposal__c WHERE Id = :prop.Id
        ];
        System.assertEquals(Date.today(), updated.Sent_Date__c,
            'Sent Date should be today');
        System.assertEquals(Date.today().addDays(7), updated.Expiry_Date__c,
            'Expiry Date should be today + 7');
    }

    @isTest
    static void testSentToClientDoesNotOverrideExistingExpiry() {
        Deal__c deal     = createDeal('Proposal Sent');
        Date customExpiry = Date.today().addDays(14);
        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Internal Review',
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = customExpiry
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Sent to Client';
        update prop;
        Test.stopTest();

        Proposal__c updated = [SELECT Expiry_Date__c FROM Proposal__c WHERE Id = :prop.Id];
        System.assertEquals(customExpiry, updated.Expiry_Date__c,
            'Custom expiry date should not be overridden');
    }

    @isTest
    static void testAcceptedAdvancesDealToNegotiation() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Negotiation', updated.Deal_Stage__c,
            'Deal should move to Negotiation');
        System.assertEquals(70, updated.Probability__c,
            'Probability should be 70%');

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal accepted%'
        ];
        System.assertEquals(1, tasks.size(), 'Lease prep task should be created');
    }

    @isTest
    static void testRejectedCreatesRevisionTask() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Rejected';
        update prop;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal rejected%'
        ];
        System.assertEquals(1, tasks.size(), 'Revision task should be created');
    }

    @isTest
    static void testCounterProposalCreatesReviewTask() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Counter Proposal';
        update prop;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Client counter proposal%'
        ];
        System.assertEquals(1, tasks.size(), 'Counter proposal task should be created');
    }

    @isTest
    static void testNoChangeSameStatusNoAction() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Counter_Offer_Notes__c = 'Some notes updated';
        update prop;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id];
        System.assertEquals(0, tasks.size(), 'No task when status unchanged');
    }
}