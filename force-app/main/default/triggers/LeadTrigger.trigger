trigger LeadTrigger on Lead (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        LeadTriggerHandler.onAfterInsert(Trigger.new);
    }
}