public class TaskTriggerHandler {

    public static void onAfterInsert(List<Task> newTasks) {
        incrementContactActivityCounter(newTasks);
    }

    private static void incrementContactActivityCounter(List<Task> tasks) {
        Set<Id> contactIds = new Set<Id>();
        Map<Id, Integer> contactTaskCount = new Map<Id, Integer>();

        for (Task t : tasks) {
            if (t.WhoId != null && ((String)t.WhoId).startsWith('003')) {
                Id cId = t.WhoId;
                if (contactTaskCount.containsKey(cId)) {
                    contactTaskCount.put(cId, contactTaskCount.get(cId) + 1);
                } else {
                    contactTaskCount.put(cId, 1);
                    contactIds.add(cId);
                }
            }
        }

        if (contactIds.isEmpty()) return;

        List<Contact> contacts = [
            SELECT Id, Total_Activities__c
            FROM Contact
            WHERE Id IN :contactIds
        ];

        for (Contact c : contacts) {
            Decimal current = (c.Total_Activities__c != null) ? c.Total_Activities__c : 0;
            c.Total_Activities__c = current + contactTaskCount.get(c.Id);
        }

        if (!contacts.isEmpty()) {
            try {
                update contacts;
            } catch (DmlException e) {
                System.debug('TaskTriggerHandler: Update error: ' + e.getMessage());
            }
        }
    }
}