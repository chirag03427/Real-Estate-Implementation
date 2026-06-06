trigger TaskTrigger on Task (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        TaskTriggerHandler.onAfterInsert(Trigger.new);
    }
}