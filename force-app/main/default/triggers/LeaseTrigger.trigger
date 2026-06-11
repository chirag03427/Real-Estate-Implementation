trigger LeaseTrigger on Lease__c (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        LeaseTriggerHandler.onAfterInsert(Trigger.new);
    }
}