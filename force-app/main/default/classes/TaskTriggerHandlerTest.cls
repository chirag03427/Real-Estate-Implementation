@isTest
private class TaskTriggerHandlerTest {

    @isTest
    static void testInsertTaskIncrementsCounter() {
        Account acc = new Account(Name = 'Test Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Test', LastName = 'Contact',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject = 'Call', WhoId = con.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact c = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(1, c.Total_Activities__c, 'Counter should be 1 after insert');
    }

    @isTest
    static void testUpdateTaskToCompletedIncrementsCounter() {
        Account acc = new Account(Name = 'Update Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Update', LastName = 'Test',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        Task t = new Task(
            Subject = 'Email', WhoId = con.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        insert t;

        Contact afterInsert = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        Decimal countAfterInsert = afterInsert.Total_Activities__c;

        Test.startTest();
        t.Status = 'Completed';
        update t;
        Test.stopTest();

        Contact afterUpdate = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(
            countAfterInsert + 1,
            afterUpdate.Total_Activities__c,
            'Counter should increment when Task marked Completed'
        );
    }

    @isTest
    static void testLeadTaskDoesNotIncrementContact() {
        Lead lead = new Lead(
            FirstName = 'Lead', LastName = 'Test',
            Company = 'Lead Co', Status = 'Open - Not Contacted'
        );
        insert lead;

        Account acc = new Account(Name = 'Safe Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Safe', LastName = 'Contact',
            AccountId = acc.Id, Total_Activities__c = 5
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject = 'Lead call', WhoId = lead.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact unchanged = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(5, unchanged.Total_Activities__c, 'Should not change for Lead tasks');
    }

    @isTest
    static void testBulkInsert() {
        Account acc = new Account(Name = 'Bulk Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Bulk', LastName = 'Test',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 50; i++) {
            tasks.add(new Task(
                Subject = 'Task ' + i, WhoId = con.Id,
                Status = 'Not Started', Priority = 'Normal',
                ActivityDate = Date.today()
            ));
        }
        Test.startTest();
        insert tasks;
        Test.stopTest();

        Contact c = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(50, c.Total_Activities__c, 'Counter should be 50');
    }
}