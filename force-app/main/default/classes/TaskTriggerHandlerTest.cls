@isTest
private class TaskTriggerHandlerTest {

    @isTest
    static void testTaskIncreasesContactCounter() {
        Account acc = new Account(Name = 'Test Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Test',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 0
        );
        insert con;

        Test.startTest();
        Task t = new Task(
            Subject      = 'Follow up call',
            WhoId        = con.Id,
            Status       = 'Completed',
            Priority     = 'Normal',
            ActivityDate = Date.today()
        );
        insert t;
        Test.stopTest();

        Contact updated = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(1, updated.Total_Activities__c, 'Counter should be 1');
    }

    @isTest
    static void testMultipleTasksBulk() {
        Account acc = new Account(Name = 'Bulk Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Bulk',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 5
        );
        insert con;

        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 3; i++) {
            tasks.add(new Task(
                Subject      = 'Task ' + i,
                WhoId        = con.Id,
                Status       = 'Completed',
                Priority     = 'Normal',
                ActivityDate = Date.today()
            ));
        }
        Test.startTest();
        insert tasks;
        Test.stopTest();

        Contact updated = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(8, updated.Total_Activities__c, '5 + 3 = 8');
    }

    @isTest
    static void testLeadTaskDoesNotAffectContact() {
        Lead lead = new Lead(
            FirstName = 'Lead',
            LastName  = 'Test',
            Company   = 'Lead Corp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Account acc = new Account(Name = 'Safe Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Safe',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 2
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject      = 'Lead task',
            WhoId        = lead.Id,
            Status       = 'Completed',
            Priority     = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact unchanged = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(2, unchanged.Total_Activities__c, 'Should not change for Lead tasks');
    }
}