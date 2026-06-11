public class ProposalTriggerHandler {

    public static void onAfterUpdate(
        List<Proposal__c> newProposals,
        Map<Id, Proposal__c> oldProposalMap
    ) {
        handleStatusChanges(newProposals, oldProposalMap);
    }

    private static void handleStatusChanges(
        List<Proposal__c> newProposals,
        Map<Id, Proposal__c> oldProposalMap
    ) {
        List<Proposal__c> proposalsToUpdate   = new List<Proposal__c>();
        List<Task>        tasksToCreate       = new List<Task>();
        List<Proposal__c> justAccepted        = new List<Proposal__c>();
        Set<Id>           dealIdsRejected     = new Set<Id>();

        for (Proposal__c prop : newProposals) {
            Proposal__c oldProp = oldProposalMap.get(prop.Id);
            String newStatus = prop.Proposal_Status__c;
            String oldStatus = oldProp.Proposal_Status__c;

            if (newStatus == oldStatus) continue;

            // STATUS -> Sent to Client: stamp sent date + expiry
            if (newStatus == 'Sent to Client' && oldStatus != 'Sent to Client') {
                Proposal__c propRecord = new Proposal__c(Id = prop.Id);
                propRecord.Sent_Date__c = Date.today();
                if (prop.Expiry_Date__c == null) {
                    propRecord.Expiry_Date__c = Date.today().addDays(7);
                }
                proposalsToUpdate.add(propRecord);
            }

            // STATUS -> Accepted: collect for lease creation
            if (newStatus == 'Accepted' && oldStatus != 'Accepted') {
                justAccepted.add(prop);

                // Also create task for broker
                if (prop.Deal__c != null) {
                    Task t = new Task();
                    t.Subject      = 'Proposal accepted - prepare lease documentation';
                    t.WhatId       = prop.Deal__c;
                    t.OwnerId      = prop.OwnerId;
                    t.Status       = 'Not Started';
                    t.Priority     = 'High';
                    t.ActivityDate = Date.today().addDays(3);
                    t.Description  =
                        'Client has accepted the proposal!\n' +
                        'Lease record has been auto-created in Salesforce.\n\n' +
                        'Next steps:\n' +
                        '1. Review the auto-created Lease record\n' +
                        '2. Confirm Tenant details on the Lease\n' +
                        '3. DocuSign will send the agreement automatically\n' +
                        '4. Track DocuSign Status on the Lease record\n' +
                        '5. Update Deal to Closed Won once fully signed';
                    tasksToCreate.add(t);
                }
            }

            // STATUS -> Rejected: task to revise
            if (newStatus == 'Rejected' && oldStatus != 'Rejected') {
                Task t = new Task();
                t.Subject      = 'Proposal rejected - revise terms and resubmit';
                t.WhatId       = prop.Deal__c != null ? prop.Deal__c : null;
                t.OwnerId      = prop.OwnerId;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'Proposal has been rejected.\n' +
                    'Proposal: ' + prop.Name + '\n\n' +
                    'Action required:\n' +
                    '1. Call client to understand rejection reason\n' +
                    '2. Revise rent, lease term, or lock-in period\n' +
                    '3. Submit revised proposal within 48 hours';
                tasksToCreate.add(t);
            }

            // STATUS -> Counter Proposal
            if (newStatus == 'Counter Proposal' && oldStatus != 'Counter Proposal') {
                Task t = new Task();
                t.Subject      = 'Client counter proposal received - review and respond';
                t.WhatId       = prop.Deal__c != null ? prop.Deal__c : null;
                t.OwnerId      = prop.OwnerId;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'Client has submitted a counter proposal.\n' +
                    'Proposal: ' + prop.Name + '\n\n' +
                    'Review counter offer notes and respond within 24 hours.';
                tasksToCreate.add(t);
            }
        }

        // Update proposals (sent date, expiry)
        if (!proposalsToUpdate.isEmpty()) {
            try { update proposalsToUpdate; }
            catch (DmlException e) {
                System.debug('ProposalTriggerHandler update error: ' + e.getMessage());
            }
        }

        // Insert tasks
        if (!tasksToCreate.isEmpty()) {
            try { insert tasksToCreate; }
            catch (DmlException e) {
                System.debug('ProposalTriggerHandler task error: ' + e.getMessage());
            }
        }

        // Delegate accepted proposals to ProposalAcceptedHandler
        if (!justAccepted.isEmpty()) {
            ProposalAcceptedHandler.onProposalAccepted(justAccepted);
        }
    }
}