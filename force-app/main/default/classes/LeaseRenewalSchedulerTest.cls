@isTest
private class LeaseRenewalSchedulerTest {

    static Lease__c createLease(Integer daysUntilExpiry, String status) {
        Account landlord = new Account(Name = 'Test Landlord ' + daysUntilExpiry);
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Test Property ' + daysUntilExpiry,
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Property__c     = prop.Id,
            Area_sqft__c    = 3000,
            Asking_Rent__c  = 80,
            Space_Status__c = 'Leased'
        );
        insert space;

        Lease__c lease = new Lease__c(
            Property__c      = prop.Id,
            Space__c         = space.Id,
            Lease_Status__c  = status,
            Lease_Start__c   = Date.today().addMonths(-24),
            Lease_End__c     = Date.today().addDays(daysUntilExpiry),
            Monthly_Rent__c  = 240000,
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;
        return lease;
    }

    @isTest
    static void test180DayTaskCreated() {
        Lease__c lease = createLease(180, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'Start lease renewal conversation%'];
        System.assertEquals(1, tasks.size(), '180-day task should be created');
    }

    @isTest
    static void test30DayUrgentTaskCreated() {
        Lease__c lease = createLease(30, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject, Priority FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'URGENT: Lease expires in 30 days%'];
        System.assertEquals(1, tasks.size(), '30-day urgent task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority should be High');
    }

    @isTest
    static void testExpiredLeaseMarkedCorrectly() {
        Lease__c lease = createLease(-1, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        Lease__c updated = [SELECT Lease_Status__c FROM Lease__c WHERE Id = :lease.Id];
        System.assertEquals('Expired', updated.Lease_Status__c, 'Lease should be marked Expired');
    }

    @isTest
    static void testRentEscalationTaskCreated() {
        Account landlord = new Account(Name = 'Escalation Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Escalation Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Lease__c lease = new Lease__c(
            Property__c           = prop.Id,
            Lease_Status__c       = 'Active',
            Lease_Start__c        = Date.today().addMonths(-12),
            Lease_End__c          = Date.today().addMonths(24),
            Monthly_Rent__c       = 300000,
            Escalation_Pct__c     = 5,
            Next_Escalation_Date__c = Date.today().addDays(30),
            DocuSign_Status__c    = 'Fully Executed',
            Renewal_Status__c     = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'Rent escalation due in 30 days%'];
        System.assertEquals(1, tasks.size(), 'Escalation reminder task should be created');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Lease Renewal',
            '0 0 8 * * ?',
            new LeaseRenewalScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Job should be scheduled successfully');
    }
}