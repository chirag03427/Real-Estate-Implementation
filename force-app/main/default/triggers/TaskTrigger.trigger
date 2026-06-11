trigger TaskTrigger on Task (after insert, after update) {
    if (Trigger.isAfter) {
        if (Trigger.isInsert) {
            TaskTriggerHandler.onAfterInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            TaskTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
        }
    }
}