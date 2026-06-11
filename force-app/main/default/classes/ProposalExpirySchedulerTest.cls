@isTest
private class ProposalExpirySchedulerTest {

    @isTest
    static void testExpiringProposalCreatesTask() {
        Deal__c deal = new Deal__c(
            Name          = 'Expiry Test Deal',
            Deal_Stage__c = 'Proposal Sent',
            Probability__c = 40
        );
        insert deal;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 90,
            Lease_Term_Months__c = 24,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = Date.today()
        );
        insert prop;

        Test.startTest();
        ProposalExpiryScheduler scheduler = new ProposalExpiryScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject, Priority FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal expires today%'
        ];
        System.assertEquals(1, tasks.size(), 'Expiry task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testAcceptedProposalNotAlerted() {
        Deal__c deal = new Deal__c(
            Name          = 'Accepted Deal',
            Deal_Stage__c = 'Negotiation',
            Probability__c = 70
        );
        insert deal;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Accepted',
            Proposed_Rent__c     = 80,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = Date.today()
        );
        insert prop;

        Test.startTest();
        ProposalExpiryScheduler scheduler = new ProposalExpiryScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal expires today%'
        ];
        System.assertEquals(0, tasks.size(), 'No alert for accepted proposals');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Proposal Expiry',
            '0 0 9 * * ?',
            new ProposalExpiryScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Job should be scheduled');
    }
}