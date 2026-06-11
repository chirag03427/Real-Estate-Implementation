trigger CommissionSplitTrigger on Commission_Split__c (after insert, after update) {
    if (Trigger.isAfter) {
        CommissionSplitTriggerHandler.onAfterInsertOrUpdate(Trigger.new);
    }
}