@isTest
private class TourReminderSchedulerTest {

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Tour Reminder',
            '0 0 8 * * ?',
            new TourReminderScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Scheduler job should be created');
    }

    @isTest
    static void testReminderRunsWithNoTours() {
        Test.startTest();
        TourReminderScheduler s = new TourReminderScheduler();
        s.execute(null);
        Test.stopTest();
        System.assert(true, 'Should not throw error when no tours found');
    }
}