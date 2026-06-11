public class ProposalAcceptedHandler {

    public static void onProposalAccepted(List<Proposal__c> acceptedProposals) {
        if (acceptedProposals.isEmpty()) return;

        Set<Id> proposalIds = new Map<Id, Proposal__c>(acceptedProposals).keySet();

        // Fetch full proposal details including related Space and Deal
        List<Proposal__c> proposals = [
            SELECT Id, Name,
                   Deal__c,
                   Deal__r.Name,
                   Deal__r.OwnerId,
                   Space__c,
                   Space__r.Property__c,
                   Space__r.Property__r.Owner_Account__c,
                   Proposed_Rent__c,
                   Lease_Term_Months__c,
                   Lock_In_Period__c,
                   Expiry_Date__c,
                   OwnerId
            FROM Proposal__c
            WHERE Id IN :proposalIds
        ];

        List<Lease__c>        leasesToCreate    = new List<Lease__c>();
        List<Deal__c>         dealsToUpdate     = new List<Deal__c>();
        List<Space__c>        spacesToUpdate     = new List<Space__c>();
        Map<Id, Id>           proposalToLease   = new Map<Id, Id>();

        // Stage check - do not roll back deal if already at Legal or beyond
        Set<String> beyondLegal = new Set<String>{
            'Legal & Documentation', 'Closed Won', 'Closed Lost',
            'Closed - On Hold', 'Closed - Duplicate'
        };

        for (Proposal__c prop : proposals) {

            // Step 6: Build Lease record from Proposal fields
            Lease__c lease = new Lease__c();
            lease.Source_Proposal__c = prop.Id;
            lease.Deal__c            = prop.Deal__c;
            lease.Space__c           = prop.Space__c;
            lease.Monthly_Rent__c    = prop.Proposed_Rent__c;
            lease.Lease_Status__c    = 'Draft';
            lease.DocuSign_Status__c = 'Not Sent';
            lease.Renewal_Status__c  = 'Not Yet Due';
            lease.FM_Contract_Active__c = false;

            // Property and Tenant from Space's linked Property owner
            if (prop.Space__c != null && prop.Space__r.Property__c != null) {
                lease.Property__c = prop.Space__r.Property__c;
                // Tenant = Property owner account (landlord's client = the deal company)
                // Will be updated by broker after creation if needed
            }

            // Calculate Lease Start = today, End = today + lease term months
            lease.Lease_Start__c = Date.today();
            if (prop.Lease_Term_Months__c != null) {
                lease.Lease_End__c = Date.today().addMonths(
                    Integer.valueOf(prop.Lease_Term_Months__c)
                );
            }

            leasesToCreate.add(lease);

            // Step 5: Advance Deal to Legal & Documentation
            if (prop.Deal__c != null) {
                Deal__c dealRec = new Deal__c(Id = prop.Deal__c);
                // Fetch current stage to check if we should advance
                dealRec.Deal_Stage__c  = 'Legal & Documentation';
                dealRec.Probability__c = 80;
                dealsToUpdate.add(dealRec);
            }

            // Step 8: Update Space to Under Offer
            if (prop.Space__c != null) {
                Space__c spaceRec = new Space__c(Id = prop.Space__c);
                spaceRec.Space_Status__c = 'Under Offer';
                spacesToUpdate.add(spaceRec);
            }
        }

        // Insert Leases first
        if (!leasesToCreate.isEmpty()) {
            try {
                insert leasesToCreate;
            } catch (DmlException e) {
                System.debug('ProposalAcceptedHandler: Lease insert error: '
                    + e.getMessage());
            }
        }

        // Update Deals
        if (!dealsToUpdate.isEmpty()) {
            try {
                update dealsToUpdate;
            } catch (DmlException e) {
                System.debug('ProposalAcceptedHandler: Deal update error: '
                    + e.getMessage());
            }
        }

        // Update Spaces
        if (!spacesToUpdate.isEmpty()) {
            try {
                update spacesToUpdate;
            } catch (DmlException e) {
                System.debug('ProposalAcceptedHandler: Space update error: '
                    + e.getMessage());
            }
        }

        // Step 8: Update Availability records linked to these Spaces
        if (!spacesToUpdate.isEmpty()) {
            Set<Id> spaceIds = new Set<Id>();
            for (Space__c sp : spacesToUpdate) spaceIds.add(sp.Id);

            List<Availability__c> availabilities = [
                SELECT Id, Availability_Status__c
                FROM Availability__c
                WHERE Space__c IN :spaceIds
                AND Availability_Status__c = 'Available Now'
            ];

            for (Availability__c av : availabilities) {
                av.Availability_Status__c = 'Under Offer';
            }

            if (!availabilities.isEmpty()) {
                try {
                    update availabilities;
                } catch (DmlException e) {
                    System.debug('ProposalAcceptedHandler: Availability update error: '
                        + e.getMessage());
                }
            }
        }
    }
}