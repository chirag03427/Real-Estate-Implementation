global class LeaseRenewalScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        checkLeaseRenewals();
        checkRentEscalations();
    }

    private static void checkLeaseRenewals() {
        Date today = Date.today();

        // Fetch all active leases with expiry data
        List<Lease__c> activeLeases = [
            SELECT Id, Name, Lease_Status__c, Lease_End__c,
                   Days_to_Expiry__c, Renewal_Status__c,
                   OwnerId,
                   Tenant__c, Tenant__r.Name,
                   Property__r.Name,
                   Monthly_Rent__c
            FROM Lease__c
            WHERE Lease_Status__c = 'Active'
            AND Lease_End__c != null
        ];

        if (activeLeases.isEmpty()) return;

        List<Task>    tasksToCreate    = new List<Task>();
        List<Lease__c> leasesToExpire  = new List<Lease__c>();
        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        // Get tenant primary contacts for 90-day email
        Set<Id> tenantIds = new Set<Id>();
        for (Lease__c lease : activeLeases) {
            if (lease.Tenant__c != null) tenantIds.add(lease.Tenant__c);
        }
        Map<Id, Contact> tenantContacts = new Map<Id, Contact>();
        if (!tenantIds.isEmpty()) {
            for (Contact c : [
                SELECT Id, FirstName, Email, AccountId
                FROM Contact
                WHERE AccountId IN :tenantIds
                AND Email != null
                ORDER BY CreatedDate ASC
            ]) {
                if (!tenantContacts.containsKey(c.AccountId)) {
                    tenantContacts.put(c.AccountId, c);
                }
            }
        }

        for (Lease__c lease : activeLeases) {
            if (lease.Lease_End__c == null) continue;
            Integer daysLeft = today.daysBetween(lease.Lease_End__c);

            // 0 days: mark expired
            if (daysLeft <= 0) {
                leasesToExpire.add(new Lease__c(
                    Id = lease.Id,
                    Lease_Status__c  = 'Expired',
                    Renewal_Status__c = 'Not Renewing'
                ));
                continue;
            }

            // 30 days: urgent manager escalation
            if (daysLeft == 30) {
                Task t = new Task();
                t.Subject      = 'URGENT: Lease expires in 30 days - manager action required';
                t.WhatId       = lease.Id;
                t.OwnerId      = lease.OwnerId;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = today;
                t.Description  =
                    'CRITICAL: Lease expires in 30 days\n' +
                    'Lease: ' + lease.Name + '\n' +
                    'Tenant: ' + (lease.Tenant__r != null ? lease.Tenant__r.Name : 'N/A') + '\n' +
                    'Property: ' + (lease.Property__r != null ? lease.Property__r.Name : 'N/A') + '\n' +
                    'Expiry Date: ' + String.valueOf(lease.Lease_End__c) + '\n\n' +
                    'Action required now:\n' +
                    '1. Contact tenant for final renewal decision\n' +
                    '2. If renewing - create new Proposal__c immediately\n' +
                    '3. If vacating - begin replacement tenant search\n' +
                    '4. Update Renewal_Status__c on the Lease record';
                tasksToCreate.add(t);
            }

            // 90 days: email to tenant
            if (daysLeft == 90 && lease.Tenant__c != null) {
                Contact tenantContact = tenantContacts.get(lease.Tenant__c);
                if (tenantContact != null && String.isNotBlank(tenantContact.Email)) {
                    Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
                    mail.setToAddresses(new List<String>{ tenantContact.Email });
                    mail.setSubject('Your lease is expiring in 90 days - action required');
                    mail.setPlainTextBody(
                        'Dear ' + tenantContact.FirstName + ',\n\n' +
                        'This is a courtesy reminder that your lease at ' +
                        (lease.Property__r != null ? lease.Property__r.Name : 'your property') +
                        ' is due to expire on ' + String.valueOf(lease.Lease_End__c) + '.\n\n' +
                        'We would love to continue our relationship. ' +
                        'Please contact your relationship manager to discuss renewal options.\n\n' +
                        'Warm regards,\nJLL x Rethink CRE Team'
                    );
                    mail.setSaveAsActivity(false);
                    emails.add(mail);
                }
            }

            // 180 days: Task for broker to start renewal conversation
            if (daysLeft == 180) {
                Task t = new Task();
                t.Subject      = 'Start lease renewal conversation - 180 days remaining';
                t.WhatId       = lease.Id;
                t.OwnerId      = lease.OwnerId;
                t.Status       = 'Not Started';
                t.Priority     = 'Normal';
                t.ActivityDate = today.addDays(7);
                t.Description  =
                    'Lease expires in 180 days.\n' +
                    'Lease: ' + lease.Name + '\n' +
                    'Tenant: ' + (lease.Tenant__r != null ? lease.Tenant__r.Name : 'N/A') + '\n' +
                    'Expiry: ' + String.valueOf(lease.Lease_End__c) + '\n\n' +
                    'Start renewal discussion now:\n' +
                    '1. Schedule a meeting with the tenant\n' +
                    '2. Understand if they plan to renew, expand, or vacate\n' +
                    '3. Update Renewal_Status__c to In Discussion\n' +
                    '4. Prepare renewal proposal if tenant is interested';
                tasksToCreate.add(t);
            }
        }

        // Execute DML
        if (!leasesToExpire.isEmpty()) {
            try { update leasesToExpire; }
            catch (DmlException e) {
                System.debug('LeaseRenewalScheduler: Expire update error: ' + e.getMessage());
            }
        }
        if (!tasksToCreate.isEmpty()) {
            try { insert tasksToCreate; }
            catch (DmlException e) {
                System.debug('LeaseRenewalScheduler: Task insert error: ' + e.getMessage());
            }
        }
        if (!emails.isEmpty()) {
            try { Messaging.sendEmail(emails, false); }
            catch (Exception e) {
                System.debug('LeaseRenewalScheduler: Email error: ' + e.getMessage());
            }
        }
    }

    // Step 7: Rent Escalation reminder 30 days before Next_Escalation_Date__c
    private static void checkRentEscalations() {
        Date triggerDate = Date.today().addDays(30);

        List<Lease__c> escalationDue = [
            SELECT Id, Name, OwnerId, Next_Escalation_Date__c,
                   Escalation_Pct__c, Monthly_Rent__c,
                   Tenant__r.Name, Property__r.Name
            FROM Lease__c
            WHERE Lease_Status__c = 'Active'
            AND Next_Escalation_Date__c = :triggerDate
        ];

        if (escalationDue.isEmpty()) return;

        List<Task> tasks = new List<Task>();
        for (Lease__c lease : escalationDue) {
            Decimal newRent = (lease.Monthly_Rent__c != null && lease.Escalation_Pct__c != null)
                ? lease.Monthly_Rent__c * (1 + (lease.Escalation_Pct__c / 100)) : 0;

            Task t = new Task();
            t.Subject      = 'Rent escalation due in 30 days - notify tenant and update lease terms';
            t.WhatId       = lease.Id;
            t.OwnerId      = lease.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(7);
            t.Description  =
                'Rent Escalation Alert\n\n' +
                'Lease: ' + lease.Name + '\n' +
                'Tenant: ' + (lease.Tenant__r != null ? lease.Tenant__r.Name : 'N/A') + '\n' +
                'Property: ' + (lease.Property__r != null ? lease.Property__r.Name : 'N/A') + '\n' +
                'Escalation Date: ' + String.valueOf(lease.Next_Escalation_Date__c) + '\n' +
                'Escalation: ' + (lease.Escalation_Pct__c != null
                    ? String.valueOf(lease.Escalation_Pct__c) : 'N/A') + '%\n' +
                'Current Rent: Rs ' + (lease.Monthly_Rent__c != null
                    ? String.valueOf(lease.Monthly_Rent__c) : 'N/A') + '\n' +
                'New Rent after escalation: Rs ' + (newRent > 0
                    ? String.valueOf(newRent.setScale(2)) : 'N/A') + '\n\n' +
                'Actions:\n' +
                '1. Notify tenant in writing about the rent increase\n' +
                '2. Update Monthly_Rent__c on the Lease record on escalation date\n' +
                '3. Update Next_Escalation_Date__c for the next cycle\n' +
                '4. Ensure tenant has acknowledged the increase';
            tasks.add(t);
        }

        if (!tasks.isEmpty()) {
            try { insert tasks; }
            catch (DmlException e) {
                System.debug('LeaseRenewalScheduler: Escalation task error: ' + e.getMessage());
            }
        }
    }
}