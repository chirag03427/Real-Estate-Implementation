@isTest
private class LeadInactivitySchedulerTest {

    @isTest
    static void testSchedulerCreatesTasksForInactiveLeads() {
        Lead activeLead = new Lead(
            FirstName = 'Active',
            LastName  = 'Lead',
            Company   = 'Test Corp',
            Status    = 'Open - Not Contacted'
        );
        insert activeLead;

        Lead inactiveLead = new Lead(
            FirstName = 'Inactive',
            LastName  = 'Lead',
            Company   = 'Old Corp',
            Status    = 'Open - Not Contacted',
            Phone     = '9876543210'
        );
        insert inactiveLead;

        Test.startTest();

        LeadInactivityScheduler scheduler = new LeadInactivityScheduler();
        scheduler.execute(null);

        Test.stopTest();

        List<Task> tasks = [
            SELECT Id, Subject, Priority, Status
            FROM Task
            WHERE Subject LIKE 'No contact in 7 days%'
        ];

        System.assert(tasks.size() >= 1, 'At least 1 follow-up task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
        System.assertEquals('Not Started', tasks[0].Status, 'Status must be Not Started');
    }

    @isTest
    static void testSchedulerNoInactiveLeads() {
        Test.startTest();
        LeadInactivityScheduler scheduler = new LeadInactivityScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject LIKE 'No contact in 7 days%'
        ];
        System.assertEquals(0, tasks.size(), 'No tasks when no inactive leads');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String cronExp = '0 0 8 * * ?';
        String jobId = System.schedule(
            'Test Lead Inactivity Job',
            cronExp,
            new LeadInactivityScheduler()
        );
        Test.stopTest();

        System.assertNotEquals(null, jobId, 'Job ID should not be null after scheduling');
    }
}