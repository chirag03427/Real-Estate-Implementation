public class LeaseTriggerHandler {

    public static void onAfterInsert(List<Lease__c> newLeases) {
        sendDocuSignRequests(newLeases);
        updateLeaseStatus(newLeases);
    }

    // -----------------------------------------------------------------------
    // DocuSign Integration
    // Two implementation options:
    //
    // OPTION A (Recommended): DocuSign for Salesforce managed package
    //   - Install DocuSign for Salesforce from AppExchange (free)
    //   - Replace the body of sendDocuSignRequests with:
    //     dfsle.EnvelopeService.sendEnvelope(envelopeId, true);
    //
    // OPTION B: DocuSign REST API via Named Credential
    //   - Create Named Credential in Setup: DocuSign_API
    //   - Replace stub below with actual callout
    //
    // Current implementation: logs intent + updates status field
    // Status is updated to 'Sent for Signature' immediately
    // Real DocuSign webhook will update it further (Viewed, Signed, Declined)
    // -----------------------------------------------------------------------
    private static void sendDocuSignRequests(List<Lease__c> leases) {
        // Fetch tenant email for DocuSign recipient
        Set<Id> tenantIds = new Set<Id>();
        for (Lease__c lease : leases) {
            if (lease.Tenant__c != null) tenantIds.add(lease.Tenant__c);
        }

        Map<Id, Account> tenantMap = new Map<Id, Account>();
        if (!tenantIds.isEmpty()) {
            for (Account acc : [SELECT Id, Name FROM Account WHERE Id IN :tenantIds]) {
                tenantMap.put(acc.Id, acc);
            }
        }

        List<Lease__c> leasesToUpdateDocuSign = new List<Lease__c>();

        for (Lease__c lease : leases) {
            // Log DocuSign send intent
            System.debug('LeaseTriggerHandler: Initiating DocuSign for Lease '
                + lease.Id
                + ' | Tenant: '
                + (tenantMap.containsKey(lease.Tenant__c)
                    ? tenantMap.get(lease.Tenant__c).Name : 'Not set'));

            // ----------------------------------------------------------------
            // TO CONNECT REAL DOCUSIGN:
            // Replace this comment block with your DocuSign API callout.
            // Example using Named Credential:
            //
            // HttpRequest req = new HttpRequest();
            // req.setEndpoint('callout:DocuSign_API/v2.1/accounts/{accountId}/envelopes');
            // req.setMethod('POST');
            // req.setHeader('Content-Type', 'application/json');
            // req.setBody(buildEnvelopeJson(lease, tenantMap.get(lease.Tenant__c)));
            // Http http = new Http();
            // HttpResponse res = http.send(req);
            // if (res.getStatusCode() == 201) {
            //     lease.DocuSign_Status__c = 'Sent for Signature';
            // }
            // ----------------------------------------------------------------

            // Stub: mark as Sent for Signature
            Lease__c leaseUpdate = new Lease__c(Id = lease.Id);
            leaseUpdate.DocuSign_Status__c = 'Sent for Signature';
            leasesToUpdateDocuSign.add(leaseUpdate);
        }

        if (!leasesToUpdateDocuSign.isEmpty()) {
            try {
                update leasesToUpdateDocuSign;
            } catch (DmlException e) {
                System.debug('LeaseTriggerHandler DocuSign update error: '
                    + e.getMessage());
            }
        }
    }

    // Set Lease_Status__c to Active when lease is created
    private static void updateLeaseStatus(List<Lease__c> leases) {
        List<Lease__c> toUpdate = new List<Lease__c>();
        for (Lease__c lease : leases) {
            if (lease.Lease_Status__c == 'Draft') {
                toUpdate.add(new Lease__c(
                    Id = lease.Id,
                    Lease_Status__c = 'Active'
                ));
            }
        }
        if (!toUpdate.isEmpty()) {
            try {
                update toUpdate;
            } catch (DmlException e) {
                System.debug('LeaseTriggerHandler status update error: '
                    + e.getMessage());
            }
        }
    }
}