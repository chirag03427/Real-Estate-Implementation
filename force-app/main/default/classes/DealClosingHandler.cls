public class DealClosingHandler {

    public static void onDealClosedWon(List<Deal__c> closedDeals) {
        if (closedDeals.isEmpty()) return;

        Set<Id> dealIds = new Set<Id>();
        for (Deal__c d : closedDeals) dealIds.add(d.Id);

        // Fetch deals with Property__c field
        List<Deal__c> deals = [
            SELECT Id, Name, Deal_Value__c, Commission_Rate__c,
                   OwnerId, Expected_Close_Date__c, Deal_Type__c,
                   Property__c
            FROM Deal__c
            WHERE Id IN :dealIds
        ];

        // Find Leases linked to these deals
        List<Lease__c> leases = [
            SELECT Id, Space__c, Space__r.Property__c,
                   Lease_Status__c, Deal__c
            FROM Lease__c
            WHERE Deal__c IN :dealIds
        ];

        Map<Id, Lease__c>  dealToLease   = new Map<Id, Lease__c>();
        Set<Id>            spaceIds      = new Set<Id>();
        Set<Id>            propertyIds   = new Set<Id>();

        for (Lease__c lease : leases) {
            dealToLease.put(lease.Deal__c, lease);
            if (lease.Space__c != null)             spaceIds.add(lease.Space__c);
            if (lease.Space__r.Property__c != null) propertyIds.add(lease.Space__r.Property__c);
        }

        // Also collect Property IDs directly from Deal.Property__c
        for (Deal__c deal : deals) {
            if (deal.Property__c != null) propertyIds.add(deal.Property__c);
        }

        List<Commission__c> commissionsToCreate = new List<Commission__c>();
        List<Lease__c>      leasesToUpdate      = new List<Lease__c>();
        List<Task>          tasksToCreate       = new List<Task>();

        for (Deal__c deal : deals) {
            // Commission calculation
            Commission__c comm = new Commission__c();
            comm.Deal__c              = deal.Id;
            comm.Commission_Status__c = 'Pending Invoice';
            comm.Gross_Commission__c  = (deal.Deal_Value__c != null
                && deal.Commission_Rate__c != null)
                ? deal.Deal_Value__c * (deal.Commission_Rate__c / 100) : 0;
            commissionsToCreate.add(comm);

            // Update Lease to Active
            Lease__c lease = dealToLease.get(deal.Id);
            if (lease != null && lease.Lease_Status__c != 'Active') {
                leasesToUpdate.add(new Lease__c(
                    Id = lease.Id,
                    Lease_Status__c = 'Active'
                ));
                // Add Space from Lease
                if (lease.Space__c != null) spaceIds.add(lease.Space__c);
            }

            // Broker task
            Decimal grossComm = comm.Gross_Commission__c;
            Task t = new Task();
            t.Subject      = 'Deal Closed Won - submit commission invoice';
            t.WhatId       = deal.Id;
            t.OwnerId      = deal.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(2);
            t.Description  =
                'DEAL CLOSED!\n' +
                'Deal: ' + deal.Name + '\n' +
                'Deal Value: Rs ' + (deal.Deal_Value__c != null
                    ? String.valueOf(deal.Deal_Value__c) : 'N/A') + '\n' +
                'Commission Rate: ' + (deal.Commission_Rate__c != null
                    ? String.valueOf(deal.Commission_Rate__c) : 'N/A') + '%\n' +
                'Gross Commission: Rs ' + String.valueOf(grossComm) + '\n\n' +
                'Actions:\n' +
                '1. Commission record auto-created\n' +
                '2. Raise invoice for Rs ' + String.valueOf(grossComm) + '\n' +
                '3. Add Commission Split records for each broker\n' +
                '4. Update Commission Status to Invoice Raised';
            tasksToCreate.add(t);
        }

        // Update Spaces to Leased
        // Source 1: from Lease records
        // Source 2: from Property__c on Deal -> find all Spaces linked to that property
        List<Space__c> spacesToUpdate = new List<Space__c>();
        Set<Id> updatedSpaceIds = new Set<Id>();

        // Direct Space IDs from Leases
        for (Id spId : spaceIds) {
            spacesToUpdate.add(new Space__c(Id = spId, Space_Status__c = 'Leased'));
            updatedSpaceIds.add(spId);
        }

        // Fallback: if Deal has Property__c but no Lease Space found,
        // find spaces on that property that are Under Offer and mark Leased
        if (!propertyIds.isEmpty()) {
            List<Space__c> propertySpaces = [
                SELECT Id, Property__c, Space_Status__c
                FROM Space__c
                WHERE Property__c IN :propertyIds
                AND Space_Status__c = 'Under Offer'
                AND Id NOT IN :updatedSpaceIds
            ];
            for (Space__c sp : propertySpaces) {
                spacesToUpdate.add(new Space__c(Id = sp.Id, Space_Status__c = 'Leased'));
                updatedSpaceIds.add(sp.Id);
            }
        }

        // Update Availability to Leased
        if (!updatedSpaceIds.isEmpty()) {
            List<Availability__c> avails = [
                SELECT Id FROM Availability__c
                WHERE Space__c IN :updatedSpaceIds
                AND Availability_Status__c NOT IN ('Leased', 'Withdrawn')
            ];
            if (!avails.isEmpty()) {
                List<Availability__c> toUpdate = new List<Availability__c>();
                for (Availability__c av : avails) {
                    toUpdate.add(new Availability__c(
                        Id = av.Id,
                        Availability_Status__c = 'Leased'
                    ));
                }
                try { update toUpdate; }
                catch (DmlException e) {
                    System.debug('DealClosingHandler Availability error: ' + e.getMessage());
                }
            }
        }

        // Stamp Last_Deal_Date on Properties
        if (!propertyIds.isEmpty()) {
            List<Property__c> props = [SELECT Id FROM Property__c WHERE Id IN :propertyIds];
            List<Property__c> propsToUpdate = new List<Property__c>();
            for (Property__c prop : props) {
                propsToUpdate.add(new Property__c(
                    Id = prop.Id,
                    Last_Deal_Date__c = Date.today()
                ));
            }
            if (!propsToUpdate.isEmpty()) {
                try { update propsToUpdate; }
                catch (DmlException e) {
                    System.debug('DealClosingHandler Property error: ' + e.getMessage());
                }
            }
        }

        // Execute DML
        if (!commissionsToCreate.isEmpty()) {
            try { insert commissionsToCreate; }
            catch (DmlException e) { System.debug('Commission error: ' + e.getMessage()); }
        }
        if (!leasesToUpdate.isEmpty()) {
            try { update leasesToUpdate; }
            catch (DmlException e) { System.debug('Lease error: ' + e.getMessage()); }
        }
        if (!spacesToUpdate.isEmpty()) {
            try { update spacesToUpdate; }
            catch (DmlException e) { System.debug('Space error: ' + e.getMessage()); }
        }
        if (!tasksToCreate.isEmpty()) {
            try { insert tasksToCreate; }
            catch (DmlException e) { System.debug('Task error: ' + e.getMessage()); }
        }

        // Send congratulations email
        DealClosingEmailHandler.sendCongratsEmails(deals);
    }
}