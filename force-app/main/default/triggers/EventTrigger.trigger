trigger EventTrigger on Event (after insert, after update) {
    if (Trigger.isAfter) {
        Map<Id, Event> oldMap = Trigger.isUpdate ? Trigger.oldMap : null;
        EventTriggerHandler.onAfterInsertOrUpdate(Trigger.new, oldMap);
    }
}