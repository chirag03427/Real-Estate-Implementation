trigger ProposalTrigger on Proposal__c (after update) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        ProposalTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
    }
}