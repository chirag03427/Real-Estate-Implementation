@isTest
private class EventTriggerHandlerTest {

    @isTest
    static void testPastEventLinkedToDealCreatesReminderTask() {
        Deal__c deal = new Deal__c(
            Name = 'Test Deal',
            Deal_Stage__c = 'Tour Completed'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Site Visit',
            WhatId = deal.Id,
            StartDateTime = System.now().addHours(-2),
            EndDateTime = System.now().addHours(-1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id, Subject, Priority
            FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(1, tasks.size(), 'Reminder task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testFutureEventDoesNotCreateTask() {
        Deal__c deal = new Deal__c(
            Name = 'Future Deal',
            Deal_Stage__c = 'Property Matching'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Future Meeting',
            WhatId = deal.Id,
            StartDateTime = System.now().addDays(2),
            EndDateTime = System.now().addDays(2).addHours(1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(0, tasks.size(), 'No task for future events');
    }

    @isTest
    static void testClosedDealDoesNotCreateReminder() {
        Deal__c deal = new Deal__c(
            Name = 'Closed Deal',
            Deal_Stage__c = 'Closed Won'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Final Meeting',
            WhatId = deal.Id,
            StartDateTime = System.now().addHours(-3),
            EndDateTime = System.now().addHours(-2),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(0, tasks.size(), 'No reminder for closed deals');
    }
}