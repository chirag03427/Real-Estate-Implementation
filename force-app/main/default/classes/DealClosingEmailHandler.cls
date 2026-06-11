public class DealClosingEmailHandler {

    public static void sendCongratsEmails(List<Deal__c> closedDeals) {
        if (closedDeals.isEmpty()) return;

        Set<Id> dealIds = new Set<Id>();
        for (Deal__c d : closedDeals) dealIds.add(d.Id);

        // Find Leases linked to closed deals to get Tenant contact info
        List<Lease__c> leases = [
            SELECT Id, Deal__c, Tenant__c,
                   Tenant__r.Name,
                   Monthly_Rent__c,
                   Lease_Start__c, Lease_End__c,
                   Space__r.Area_sqft__c,
                   Property__r.Name
            FROM Lease__c
            WHERE Deal__c IN :dealIds
            AND Tenant__c != null
        ];

        // Find primary contact for each tenant account
        Set<Id> accountIds = new Set<Id>();
        Map<Id, Lease__c> dealToLease = new Map<Id, Lease__c>();
        for (Lease__c lease : leases) {
            accountIds.add(lease.Tenant__c);
            dealToLease.put(lease.Deal__c, lease);
        }

        Map<Id, Contact> accountToContact = new Map<Id, Contact>();
        if (!accountIds.isEmpty()) {
            List<Contact> contacts = [
                SELECT Id, FirstName, LastName, Email, AccountId
                FROM Contact
                WHERE AccountId IN :accountIds
                AND Email != null
                ORDER BY CreatedDate ASC
            ];
            for (Contact c : contacts) {
                if (!accountToContact.containsKey(c.AccountId)) {
                    accountToContact.put(c.AccountId, c);
                }
            }
        }

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        for (Deal__c deal : closedDeals) {
            Lease__c lease = dealToLease.get(deal.Id);
            if (lease == null) continue;

            Contact tenant = accountToContact.get(lease.Tenant__c);
            if (tenant == null || String.isBlank(tenant.Email)) continue;

            // Congratulations email
            Messaging.SingleEmailMessage congratsEmail = new Messaging.SingleEmailMessage();
            congratsEmail.setToAddresses(new List<String>{ tenant.Email });
            congratsEmail.setSubject('Congratulations - Your lease agreement is confirmed');
            congratsEmail.setPlainTextBody(
                'Dear ' + tenant.FirstName + ',\n\n' +
                'Congratulations! We are delighted to confirm that your lease agreement is now fully executed.\n\n' +
                'Lease Summary:\n' +
                'Property: ' + (lease.Property__r != null ? lease.Property__r.Name : 'N/A') + '\n' +
                'Monthly Rent: Rs ' + (lease.Monthly_Rent__c != null
                    ? String.valueOf(lease.Monthly_Rent__c) : 'N/A') + '\n' +
                'Lease Start: ' + (lease.Lease_Start__c != null
                    ? String.valueOf(lease.Lease_Start__c) : 'N/A') + '\n' +
                'Lease End: ' + (lease.Lease_End__c != null
                    ? String.valueOf(lease.Lease_End__c) : 'N/A') + '\n\n' +
                'Your relationship manager will be in touch shortly to assist with move-in coordination.\n\n' +
                'Thank you for trusting JLL x Rethink for your commercial real estate needs.\n\n' +
                'Warm regards,\n' +
                ' Phenoble CRE Team'
            );
            congratsEmail.setSaveAsActivity(false);
            emails.add(congratsEmail);

            // Schedule review request email after 7 days
            String jobName = 'Review Request - ' + tenant.Email + ' - ' + deal.Id;
            String cronExpr = buildCronFor7DaysLater();
            try {
                System.schedule(
                    jobName,
                    cronExpr,
                    new ReviewRequestScheduler(
                        tenant.Email,
                        tenant.FirstName,
                        lease.Property__r != null ? lease.Property__r.Name : 'your property'
                    )
                );
            } catch (Exception e) {
                System.debug('DealClosingEmailHandler: Could not schedule review email: '
                    + e.getMessage());
            }
        }

        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
            } catch (Exception e) {
                System.debug('DealClosingEmailHandler: Email send error: ' + e.getMessage());
            }
        }
    }

    // Build cron expression for 7 days from now at 10 AM
    private static String buildCronFor7DaysLater() {
        DateTime target = System.now().addDays(7);
        return '0 0 10 ' + target.day() + ' ' + target.month() + ' ? ' + target.year();
    }
}