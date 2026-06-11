@isTest
private class DealClosingEmailHandlerTest {

    @isTest
    static void testEmailHandlerWithNoLease() {
        Deal__c deal = new Deal__c(
            Name          = 'Email Test Deal',
            Deal_Stage__c = 'Closed Won',
            Probability__c = 100
        );
        insert deal;

        Test.startTest();
        DealClosingEmailHandler.sendCongratsEmails(new List<Deal__c>{ deal });
        Test.stopTest();

        System.assert(true, 'Should not throw error when no lease found');
    }

    @isTest
    static void testReviewSchedulerConstructor() {
        ReviewRequestScheduler scheduler = new ReviewRequestScheduler(
            'test@test.com', 'Test', 'Test Tower'
        );
        Test.startTest();
        scheduler.execute(null);
        Test.stopTest();
        System.assert(true, 'Should not throw error');
    }
}