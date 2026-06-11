public class TaskTriggerHandler {

    // Called on after insert - every new Task increments contact counter
    public static void onAfterInsert(List<Task> newTasks) {
        incrementContactCounter(newTasks, null);
    }

    // Called on after update - only increment if Status newly changed to Completed
    public static void onAfterUpdate(List<Task> newTasks, Map<Id, Task> oldTaskMap) {
        List<Task> justCompleted = new List<Task>();
        for (Task t : newTasks) {
            Task oldTask = oldTaskMap.get(t.Id);
            if (t.Status == 'Completed' && oldTask.Status != 'Completed') {
                justCompleted.add(t);
            }
        }
        if (!justCompleted.isEmpty()) {
            incrementContactCounter(justCompleted, null);
        }
    }

    private static void incrementContactCounter(List<Task> tasks, Object unused) {
        Map<Id, Integer> contactCount = new Map<Id, Integer>();

        for (Task t : tasks) {
            if (t.WhoId == null) continue;
            String whoIdStr = (String) t.WhoId;
            if (!whoIdStr.startsWith('003')) continue;

            Id cId = t.WhoId;
            contactCount.put(cId, (contactCount.containsKey(cId) ? contactCount.get(cId) : 0) + 1);
        }

        if (contactCount.isEmpty()) return;

        List<Contact> contacts = [
            SELECT Id, Total_Activities__c
            FROM Contact
            WHERE Id IN :contactCount.keySet()
        ];

        for (Contact c : contacts) {
            Decimal current = c.Total_Activities__c != null ? c.Total_Activities__c : 0;
            c.Total_Activities__c = current + contactCount.get(c.Id);
        }

        if (!contacts.isEmpty()) {
            try {
                update contacts;
            } catch (DmlException e) {
                System.debug('TaskTriggerHandler error: ' + e.getMessage());
            }
        }
    }
}