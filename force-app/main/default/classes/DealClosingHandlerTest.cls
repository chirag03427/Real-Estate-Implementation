@isTest
private class DealClosingHandlerTest {

    static Account createAccount(String name) {
        Account acc = new Account(Name = name);
        insert acc;
        return acc;
    }

    static Property__c createProperty(Id ownerId) {
        Property__c prop = new Property__c(
            Name             = 'Test Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = ownerId
        );
        insert prop;
        return prop;
    }

    static Space__c createSpace(Id propertyId) {
        Space__c sp = new Space__c(
            Property__c      = propertyId,
            Floor__c         = 3,
            Area_sqft__c     = 5000,
            Asking_Rent__c   = 90,
            Space_Status__c  = 'Under Offer'
        );
        insert sp;
        return sp;
    }

    static Deal__c createDeal(String stage, Decimal value, Decimal rate) {
        Deal__c d = new Deal__c(
            Name              = 'Test Deal',
            Deal_Stage__c     = stage,
            Deal_Value__c     = value,
            Commission_Rate__c = rate,
            Probability__c    = 80
        );
        insert d;
        return d;
    }

    @isTest
    static void testClosedWonCreatesCommission() {
        Account landlord = createAccount('Test Landlord');
        Deal__c deal = createDeal('Legal & Documentation', 10000000, 2.5);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [
            SELECT Id, Gross_Commission__c, Commission_Status__c
            FROM Commission__c
            WHERE Deal__c = :deal.Id
        ];
        System.assertEquals(1, comms.size(), 'One Commission record should be created');
        System.assertEquals(250000, comms[0].Gross_Commission__c,
            'Commission = 10000000 * 2.5% = 250000');
        System.assertEquals('Pending Invoice', comms[0].Commission_Status__c,
            'Status should be Pending Invoice');
    }

    @isTest
    static void testClosedWonUpdatesSpaceToLeased() {
        Account landlord = createAccount('Space Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 5000000, 3.0);

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 450000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Space__c updated = [SELECT Space_Status__c FROM Space__c WHERE Id = :space.Id];
        System.assertEquals('Leased', updated.Space_Status__c,
            'Space should be marked Leased');
    }

    @isTest
    static void testClosedWonStampsPropertyLastDealDate() {
        Account landlord = createAccount('Property Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 8000000, 2.0);

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 600000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Property__c updatedProp = [SELECT Last_Deal_Date__c FROM Property__c WHERE Id = :prop.Id];
        System.assertEquals(Date.today(), updatedProp.Last_Deal_Date__c,
            'Last Deal Date should be stamped as today');
    }

    @isTest
    static void testClosedWonUpdatesAvailabilityToLeased() {
        Account landlord = createAccount('Availability Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 6000000, 3.0);

        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Under Offer',
            Available_From__c      = Date.today()
        );
        insert av;

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 450000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Sent for Signature',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Availability__c updated = [SELECT Availability_Status__c FROM Availability__c WHERE Id = :av.Id];
        System.assertEquals('Leased', updated.Availability_Status__c,
            'Availability should be Leased');
    }

    @isTest
    static void testClosedWonCreatesBrokerTask() {
        Deal__c deal = createDeal('Legal & Documentation', 12000000, 2.0);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject, Priority FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Deal Closed Won%'
        ];
        System.assertEquals(1, tasks.size(), 'Broker task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testNoDuplicateCommissionOnMultipleUpdates() {
        Deal__c deal = createDeal('Legal & Documentation', 5000000, 2.0);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;

        // Update deal again - should NOT create another commission
        deal.Probability__c = 100;
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [SELECT Id FROM Commission__c WHERE Deal__c = :deal.Id];
        System.assertEquals(1, comms.size(), 'Only one Commission should exist');
    }

    @isTest
    static void testDealWithZeroValueCreatesCommissionWithZero() {
        Deal__c deal = new Deal__c(
            Name          = 'Zero Value Deal',
            Deal_Stage__c = 'Legal & Documentation',
            Probability__c = 80
        );
        insert deal;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [SELECT Gross_Commission__c FROM Commission__c WHERE Deal__c = :deal.Id];
        System.assertEquals(1, comms.size(), 'Commission should still be created');
        System.assertEquals(0, comms[0].Gross_Commission__c, 'Commission = 0 for null deal value');
    }

    @isTest
    static void testBulkDealClose() {
        List<Deal__c> deals = new List<Deal__c>();
        for (Integer i = 0; i < 10; i++) {
            deals.add(new Deal__c(
                Name               = 'Bulk Deal ' + i,
                Deal_Stage__c      = 'Legal & Documentation',
                Deal_Value__c      = 5000000,
                Commission_Rate__c = 2.0,
                Probability__c     = 80
            ));
        }
        insert deals;

        Test.startTest();
        for (Deal__c d : deals) d.Deal_Stage__c = 'Closed Won';
        update deals;
        Test.stopTest();

        Integer commCount = [SELECT COUNT() FROM Commission__c
                             WHERE Deal__c IN :new Map<Id,Deal__c>(deals).keySet()];
        System.assertEquals(10, commCount, '10 commissions for 10 closed deals');
    }
}