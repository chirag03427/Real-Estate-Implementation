trigger DealTrigger on Deal__c (after update) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        List<Deal__c> closedWon = new List<Deal__c>();
        for (Deal__c deal : Trigger.new) {
            Deal__c oldDeal = Trigger.oldMap.get(deal.Id);
            if (deal.Deal_Stage__c == 'Closed Won'
                    && oldDeal.Deal_Stage__c != 'Closed Won') {
                closedWon.add(deal);
            }
        }
        if (!closedWon.isEmpty()) {
            DealClosingHandler.onDealClosedWon(closedWon);
        }
    }
}