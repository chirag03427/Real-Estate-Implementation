public class EventTriggerHandler {

    // Called after Event insert or update
    public static void onAfterInsertOrUpdate(
        List<Event> newEvents,
        Map<Id, Event> oldEventMap
    ) {
        checkCompletedMeetingsLinkedToDeals(newEvents, oldEventMap);
    }

    private static void checkCompletedMeetingsLinkedToDeals(
        List<Event> events,
        Map<Id, Event> oldEventMap
    ) {
        // Collect Deal IDs from Events that:
        // 1. Are linked to a Deal__c record (WhatId starts with custom object prefix)
        // 2. EndDateTime is in the past (meeting has happened)
        // 3. On update: EndDateTime just crossed into the past (newly completed)

        DateTime now = System.now();
        Map<Id, Id> dealIdToEventOwnerId = new Map<Id, Id>();
        Map<Id, Id> dealIdToEventId = new Map<Id, Id>();

        for (Event ev : events) {
            if (ev.WhatId == null) continue;
            if (ev.EndDateTime == null) continue;
            if (ev.EndDateTime > now) continue;

            // On insert: any past event linked to a deal
            // On update: only fire if EndDateTime changed (meeting time was updated)
            if (oldEventMap != null) {
                Event oldEv = oldEventMap.get(ev.Id);
                // Skip if EndDateTime did not change - already processed
                if (oldEv != null && oldEv.EndDateTime == ev.EndDateTime) continue;
            }

            String whatIdStr = (String) ev.WhatId;
            // Deal__c objects - check by querying rather than prefix assumption
            dealIdToEventOwnerId.put(ev.WhatId, ev.OwnerId);
            dealIdToEventId.put(ev.WhatId, ev.Id);
        }

        if (dealIdToEventOwnerId.isEmpty()) return;

        // Query Deal records to check stage
        // Only create reminder if deal is still in an active stage
        List<Deal__c> deals = new List<Deal__c>();
        try {
            deals = [
                SELECT Id, Name, Deal_Stage__c, OwnerId
                FROM Deal__c
                WHERE Id IN :dealIdToEventOwnerId.keySet()
                AND Deal_Stage__c NOT IN (
                    'Closed Won',
                    'Closed Lost',
                    'Closed - On Hold',
                    'Closed - Duplicate'
                )
            ];
        } catch (Exception e) {
            System.debug('EventTriggerHandler: Deal query error: ' + e.getMessage());
            return;
        }

        if (deals.isEmpty()) return;

        List<Task> reminderTasks = new List<Task>();

        for (Deal__c deal : deals) {
            Task reminder = new Task();
            reminder.Subject      = 'Update the Deal stage for this client - ' + deal.Name;
            reminder.WhatId       = deal.Id;
            reminder.OwnerId      = deal.OwnerId;
            reminder.Status       = 'Not Started';
            reminder.Priority     = 'High';
            reminder.ActivityDate = Date.today().addDays(1);
            reminder.Description  = 'A meeting linked to this Deal was just completed. '
                                  + 'Current Deal Stage: ' + deal.Deal_Stage__c + '. '
                                  + 'Please update the Deal stage to reflect the meeting outcome. '
                                  + 'This reminder auto-expires in 24 hours.';
            reminderTasks.add(reminder);
        }

        if (!reminderTasks.isEmpty()) {
            try {
                insert reminderTasks;
                System.debug('EventTriggerHandler: Created ' + reminderTasks.size()
                    + ' Deal stage reminder tasks.');
            } catch (DmlException e) {
                System.debug('EventTriggerHandler: Task insert error: ' + e.getMessage());
            }
        }
    }
}