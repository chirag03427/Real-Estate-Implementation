trigger TourTrigger on Tour__c (after insert, after update) {
    if (Trigger.isAfter) {
        if (Trigger.isInsert) {
            TourTriggerHandler.onAfterInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            TourTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
        }
    }
}