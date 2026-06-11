global class ProposalExpiryScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        checkExpiringProposals();
    }

    private static void checkExpiringProposals() {
        Date today = Date.today();

        // Find proposals expiring today that are still active
        List<Proposal__c> expiringProposals = [
            SELECT Id, Name, OwnerId, Deal__c, Deal__r.Name,
                   Expiry_Date__c, Proposal_Status__c,
                   Proposed_Rent__c, Lease_Term_Months__c
            FROM Proposal__c
            WHERE Expiry_Date__c = :today
            AND Proposal_Status__c NOT IN (
                'Accepted',
                'Rejected',
                'Withdrawn',
                'Expired'
            )
        ];

        if (expiringProposals.isEmpty()) {
            System.debug('ProposalExpiryScheduler: No expiring proposals today.');
            return;
        }

        List<Task>        tasks             = new List<Task>();
        List<Proposal__c> proposalsToExpire = new List<Proposal__c>();

        for (Proposal__c prop : expiringProposals) {
            // Create urgent Task for broker
            Task t = new Task();
            t.Subject      = 'Proposal expires today - get client decision now';
            t.WhatId       = prop.Deal__c != null ? prop.Deal__c : null;
            t.OwnerId      = prop.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = today;
            t.Description  =
                'URGENT: Proposal expires today!\n\n' +
                'Proposal: ' + prop.Name + '\n' +
                'Deal: ' + (prop.Deal__r != null ? prop.Deal__r.Name : 'N/A') + '\n' +
                'Expiry Date: ' + String.valueOf(prop.Expiry_Date__c) + '\n' +
                'Status: ' + prop.Proposal_Status__c + '\n\n' +
                'Action required IMMEDIATELY:\n' +
                '1. Call the client right now\n' +
                '2. Get a Yes / No / Counter decision today\n' +
                '3. If client needs more time, update Expiry Date and get manager approval\n' +
                '4. If no response by end of day, update Status to Expired\n\n' +
                'Proposed Rent: Rs ' + (prop.Proposed_Rent__c != null
                    ? String.valueOf(prop.Proposed_Rent__c) : 'N/A') + '/sqft\n' +
                'Lease Term: ' + (prop.Lease_Term_Months__c != null
                    ? String.valueOf(Integer.valueOf(prop.Lease_Term_Months__c)) : 'N/A') + ' months';
            tasks.add(t);
        }

        if (!tasks.isEmpty()) {
            try {
                insert tasks;
                System.debug('ProposalExpiryScheduler: Created '
                    + tasks.size() + ' expiry alert tasks.');
            } catch (DmlException e) {
                System.debug('ProposalExpiryScheduler: Task insert error: '
                    + e.getMessage());
            }
        }
    }
}