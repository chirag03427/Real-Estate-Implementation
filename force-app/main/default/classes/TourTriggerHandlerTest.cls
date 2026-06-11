@isTest
private class TourTriggerHandlerTest {

    static Deal__c createTestDeal(String stage) {
        Deal__c deal = new Deal__c(
            Deal_Stage__c  = stage,
            Probability__c = 10
        );
        insert deal;
        return deal;
    }

    @isTest
    static void testTourInsertAdvancesDealStage() {
        Deal__c deal = createTestDeal('Property Matching');

        Test.startTest();
        Tour__c tour = new Tour__c(
            Deal__c     = deal.Id,
            Tour_Date__c = DateTime.now().addDays(2),
            Attendees__c = 'John Smith'
        );
        insert tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Tour Scheduled', updated.Deal_Stage__c,
            'Deal stage should advance to Tour Scheduled');
        System.assertEquals(20, updated.Probability__c,
            'Probability should be 20%');
    }

    @isTest
    static void testTourInsertDoesNotRollbackAdvancedStage() {
        // Deal already at Proposal Sent - should NOT go back to Tour Scheduled
        Deal__c deal = createTestDeal('Proposal Sent');

        Test.startTest();
        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(3)
        );
        insert tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Proposal Sent', updated.Deal_Stage__c,
            'Stage should not go backward');
    }

    @isTest
    static void testVeryInterestedOutcomeAdvancesToProposal() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1)
        );
        insert tour;

        Test.startTest();
        tour.Tour_Outcome__c = 'Very Interested';
        update tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Proposal Sent', updated.Deal_Stage__c,
            'Deal should advance to Proposal Sent');
        System.assertEquals(50, updated.Probability__c,
            'Probability should be 50%');

        List<Task> tasks = [SELECT Subject, Priority FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Prepare and send proposal%'];
        System.assertEquals(1, tasks.size(), 'Proposal task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Task priority should be High');
    }

    @isTest
    static void testNotInterestedOutcomeCreatesFollowUpTask() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1)
        );
        insert tour;

        Test.startTest();
        tour.Tour_Outcome__c = 'Not Interested';
        update tour;
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Follow up with client after tour%'];
        System.assertEquals(1, tasks.size(), 'Follow-up task should be created');

        Deal__c updated = [SELECT Deal_Stage__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Tour Scheduled', updated.Deal_Stage__c,
            'Deal stage should not change for Not Interested');
    }

    @isTest
    static void testOutcomeOnlyFiresOnceWhenChanged() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1),
            Tour_Outcome__c = 'Very Interested'
        );
        insert tour;

        Test.startTest();
        // Update something else - outcome already set, should NOT fire again
        tour.Client_Feedback__c = 'Client loved the property';
        update tour;
        Test.stopTest();

        // Should still be only 1 proposal task (from insert, not from this update)
        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Prepare and send proposal%'];
        System.assert(tasks.size() <= 1, 'Should not create duplicate tasks');
    }

    @isTest
    static void testTourWithNoDealDoesNotFail() {
        Test.startTest();
        Tour__c tour = new Tour__c(
            Tour_Date__c = DateTime.now().addDays(1)
        );
        insert tour;
        Test.stopTest();
        // No exception = pass
        System.assert(true, 'Tour without Deal should not throw exception');
    }

    @isTest
    static void testBulkTourInsert() {
        List<Deal__c> deals = new List<Deal__c>();
        for (Integer i = 0; i < 10; i++) {
            deals.add(new Deal__c(
                Name          = 'Bulk Deal ' + i,
                Deal_Stage__c = 'Requirement Captured',
                Probability__c = 5
            ));
        }
        insert deals;

        List<Tour__c> tours = new List<Tour__c>();
        for (Deal__c d : deals) {
            tours.add(new Tour__c(
                Deal__c      = d.Id,
                Tour_Date__c = DateTime.now().addDays(2)
            ));
        }

        Test.startTest();
        insert tours;
        Test.stopTest();

        List<Deal__c> updated = [SELECT Deal_Stage__c, Probability__c
                                  FROM Deal__c WHERE Id IN :new Map<Id,Deal__c>(deals).keySet()];
        for (Deal__c d : updated) {
            System.assertEquals('Tour Scheduled', d.Deal_Stage__c,
                'All deals should advance to Tour Scheduled');
            System.assertEquals(20, d.Probability__c, 'All deals should be 20%');
        }
    }
}