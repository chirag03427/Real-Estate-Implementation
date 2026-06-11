@isTest
private class CommissionSplitTriggerHandlerTest {

    static Commission__c createCommission() {
        Deal__c deal = new Deal__c(
            Name               = 'Split Test Deal',
            Deal_Stage__c      = 'Closed Won',
            Deal_Value__c      = 5000000,
            Commission_Rate__c = 2.0,
            Probability__c     = 100
        );
        insert deal;

        Commission__c comm = new Commission__c(
            Deal__c              = deal.Id,
            Gross_Commission__c  = 100000,
            Commission_Status__c = 'Pending Invoice'
        );
        insert comm;
        return comm;
    }

    @isTest
    static void testValidSplitsAllowed() {
        Commission__c comm = createCommission();

        Test.startTest();
        List<Commission_Split__c> splits = new List<Commission_Split__c>{
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 60, Split_Amount__c = 60000),
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 40, Split_Amount__c = 40000)
        };
        Boolean errorThrown = false;
        try {
            insert splits;
        } catch (DmlException e) {
            errorThrown = true;
        }
        Test.stopTest();

        System.assertEquals(false, errorThrown, 'Valid 100% split should not throw error');
        List<Commission_Split__c> saved = [SELECT Id FROM Commission_Split__c WHERE Commission__c = :comm.Id];
        System.assertEquals(2, saved.size(), 'Both splits should be saved');
    }

    @isTest
    static void testInvalidSplitBlocked() {
        Commission__c comm = createCommission();

        Test.startTest();
        Commission_Split__c split = new Commission_Split__c(
            Commission__c = comm.Id,
            Split_Pct__c  = 60,
            Split_Amount__c = 60000
        );
        Boolean errorThrown = false;
        try {
            insert split;
        } catch (DmlException e) {
            errorThrown = true;
            System.assert(e.getMessage().contains('100%'), 'Error should mention 100%');
        }
        Test.stopTest();

        System.assertEquals(true, errorThrown, '60% only should throw validation error');
    }

    @isTest
    static void testUpdateToInvalidTotalBlocked() {
        Commission__c comm = createCommission();

        List<Commission_Split__c> splits = new List<Commission_Split__c>{
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 50, Split_Amount__c = 50000),
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 50, Split_Amount__c = 50000)
        };
        insert splits;

        Test.startTest();
        splits[0].Split_Pct__c = 70;
        Boolean errorThrown = false;
        try {
            update splits[0];
        } catch (DmlException e) {
            errorThrown = true;
        }
        Test.stopTest();

        System.assertEquals(true, errorThrown, 'Update making total 120% should be blocked');
    }
}