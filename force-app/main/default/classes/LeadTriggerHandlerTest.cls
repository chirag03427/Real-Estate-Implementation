@isTest
private class LeadTriggerHandlerTest {

    @isTest
    static void testLeadInsertCreatesBrokerTask() {
        Lead testLead = new Lead(
            FirstName = 'Test',
            LastName  = 'Client',
            Company   = 'Test Corp',
            Email     = 'testclient@example.com',
            Phone     = '9876543210',
            Status    = 'Open - Not Contacted'
        );
        Test.startTest();
        insert testLead;
        Test.stopTest();

        List<Task> tasks = [SELECT Id, Subject, Priority, Status, ActivityDate
                            FROM Task WHERE WhoId = :testLead.Id];
        System.assertEquals(1, tasks.size(), 'Expected 1 broker task');
        System.assertEquals('High', tasks[0].Priority, 'Priority should be High');
        System.assertEquals('Not Started', tasks[0].Status, 'Status should be Not Started');
        System.assert(tasks[0].Subject.contains('Call client within 24 hours'), 'Subject should mention 24 hours');
        System.assertEquals(Date.today().addDays(1), tasks[0].ActivityDate, 'Due tomorrow');
    }

    @isTest
    static void testLeadWithNoEmailDoesNotFail() {
        Lead testLead = new Lead(
            FirstName = 'No',
            LastName  = 'Email',
            Company   = 'Test Corp',
            Status    = 'Open - Not Contacted'
        );
        Test.startTest();
        insert testLead;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhoId = :testLead.Id];
        System.assertEquals(1, tasks.size(), 'Task should still be created without email');
    }

    @isTest
    static void testBulkLeadInsert() {
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < 50; i++) {
            leads.add(new Lead(
                FirstName = 'Bulk',
                LastName  = 'Lead' + i,
                Company   = 'Bulk Corp',
                Status    = 'Open - Not Contacted'
            ));
        }
        Test.startTest();
        insert leads;
        Test.stopTest();

        Integer taskCount = [SELECT COUNT() FROM Task WHERE Subject LIKE 'Call client within 24 hours%'];
        System.assertEquals(50, taskCount, '1 task per lead expected');
    }
}