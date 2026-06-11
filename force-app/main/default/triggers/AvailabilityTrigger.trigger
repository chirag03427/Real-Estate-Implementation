trigger AvailabilityTrigger on Availability__c (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        AvailabilityMatchHandler.onAfterInsert(Trigger.new);
    }
}