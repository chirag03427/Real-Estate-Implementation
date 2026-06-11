@isTest
private class AvailabilityMatchHandlerTest {

    @isTest
    static void testMatchCreatesTask() {
        // Setup: Property + Space
        Account landlord = new Account(Name = 'Test Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Cyber Hub Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Floor 3 Unit A',
            Property__c      = prop.Id,
            Floor__c         = 3,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        // Setup: Lead + Space Requirement that matches the space above
        Lead lead = new Lead(
            FirstName = 'Raj',
            LastName  = 'Kumar',
            Company   = 'TechCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c      = 2000,
            Max_Size__c      = 5000,
            Budget_Max__c    = 300000,
            Property_Type__c = 'Grade A Office',
            Lead__c          = lead.Id
        );
        insert req;

        // Act: create Availability - this fires the trigger
        Test.startTest();
        Availability__c av = new Availability__c(
            Space__c                = space.Id,
            Availability_Status__c  = 'Available Now',
            Asking_Price__c         = 80,
            Available_From__c       = Date.today()
        );
        insert av;
        Test.stopTest();

        // Assert: Task created for the broker
        List<Task> tasks = [
            SELECT Id, Subject, Priority, Description, OwnerId
            FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];

        System.assertEquals(1, tasks.size(), '1 match task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
        System.assert(
            tasks[0].Description.contains('Cyber Hub Tower'),
            'Description should contain property name'
        );
        System.assert(
            tasks[0].Description.contains('Raj Kumar'),
            'Description should contain client name'
        );
    }

    @isTest
    static void testNoMatchWhenAreaTooLarge() {
        Account landlord = new Account(Name = 'Small Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Small Office',
            Property_Type__c = 'Grade B Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Floor 1',
            Property__c      = prop.Id,
            Area_sqft__c     = 500,
            Asking_Rent__c   = 50,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Lead lead = new Lead(
            FirstName = 'Big',
            LastName  = 'Client',
            Company   = 'BigCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        // Requirement wants 5000+ sqft - space only has 500
        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c  = 5000,
            Max_Size__c  = 20000,
            Budget_Max__c = 2000000,
            Lead__c      = lead.Id
        );
        insert req;

        Test.startTest();
        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available Now',
            Available_From__c      = Date.today()
        );
        insert av;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(0, tasks.size(), 'No match - space too small');
    }

    @isTest
    static void testNoTaskWhenStatusNotAvailableNow() {
        Account landlord = new Account(Name = 'Future Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Future Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Future Floor',
            Property__c      = prop.Id,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Lead lead = new Lead(
            FirstName = 'Future',
            LastName  = 'Client',
            Company   = 'FutureCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c   = 1000,
            Max_Size__c   = 5000,
            Budget_Max__c = 500000,
            Lead__c       = lead.Id
        );
        insert req;

        Test.startTest();
        // Status is "Available From Date" - should NOT trigger match
        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available From Date',
            Available_From__c      = Date.today().addMonths(3)
        );
        insert av;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(0, tasks.size(), 'No task when status is not Available Now');
    }

    @isTest
    static void testBulkAvailabilitiesInsert() {
        Account landlord = new Account(Name = 'Bulk Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Bulk Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        List<Space__c> spaces = new List<Space__c>();
        for (Integer i = 0; i < 5; i++) {
            spaces.add(new Space__c(
                Name             = 'Floor ' + i,
                Property__c      = prop.Id,
                Area_sqft__c     = 3000,
                Asking_Rent__c   = 80,
                Space_Status__c  = 'Vacant'
            ));
        }
        insert spaces;

        Lead lead = new Lead(
            FirstName = 'Bulk',
            LastName  = 'Client',
            Company   = 'BulkCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c   = 1000,
            Max_Size__c   = 5000,
            Budget_Max__c = 500000,
            Lead__c       = lead.Id
        );
        insert req;

        List<Availability__c> avails = new List<Availability__c>();
        for (Space__c sp : spaces) {
            avails.add(new Availability__c(
                Space__c               = sp.Id,
                Availability_Status__c = 'Available Now',
                Available_From__c      = Date.today()
            ));
        }

        Test.startTest();
        insert avails;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(5, tasks.size(), '5 tasks for 5 matching spaces');
    }
}