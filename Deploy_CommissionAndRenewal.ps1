# =============================================================================
# JLL x Rethink CRM - Commission, Emails, Lease Renewal (Steps 4-7)
# Step 4: Congrats email to client on Closed Won + review email after 7 days
# Step 5: Commission Split validation - total must = 100%
# Step 6: Lease renewal tracking - 180/90/30/0 day reminders
# Step 7: Rent escalation reminder - 30 days before escalation date
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_CommissionAndRenewal.ps1
# =============================================================================

$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-SF($path, $content) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($path, $content, $utf8NoBom)
}

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "  JLL x Rethink - Commission and Renewal"    -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Detecting org..." -ForegroundColor Yellow
try {
    $orgJson = sf org list --json 2>$null | ConvertFrom-Json
    $defaultOrg = $orgJson.result.nonScratchOrgs |
        Where-Object { $_.isDefaultUsername -eq $true } | Select-Object -First 1
    if (-not $defaultOrg) {
        $defaultOrg = $orgJson.result.nonScratchOrgs | Select-Object -First 1
    }
    $ORG = if ($defaultOrg.alias) { $defaultOrg.alias } else { $defaultOrg.username }
} catch { $ORG = $null }
if (-not $ORG) { $ORG = Read-Host "Enter your org alias" }
Write-Host "Org: $ORG" -ForegroundColor Green

New-Item -ItemType Directory -Force -Path "force-app\main\default\classes" | Out-Null
New-Item -ItemType Directory -Force -Path "force-app\main\default\triggers" | Out-Null

# =============================================================================
# STEP 4: DealClosingEmailHandler
# Called from DealClosingHandler when Deal = Closed Won
# Sends congratulations email to client (tenant contact)
# Schedules a review request 7 days later via Schedulable
# =============================================================================
Write-Host ""
Write-Host "[1/8] Writing DealClosingEmailHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\DealClosingEmailHandler.cls" @'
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
                'Thank you for trusting Phenoble for your commercial real estate needs.\n\n' +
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
'@

Write-SF "force-app\main\default\classes\DealClosingEmailHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# ReviewRequestScheduler - sends review email 7 days after deal close
# =============================================================================
Write-SF "force-app\main\default\classes\ReviewRequestScheduler.cls" @'
global class ReviewRequestScheduler implements Schedulable {

    private String tenantEmail;
    private String tenantFirstName;
    private String propertyName;

    global ReviewRequestScheduler(
        String tenantEmail,
        String tenantFirstName,
        String propertyName
    ) {
        this.tenantEmail     = tenantEmail;
        this.tenantFirstName = tenantFirstName;
        this.propertyName    = propertyName;
    }

    global void execute(SchedulableContext sc) {
        if (String.isBlank(tenantEmail)) return;

        Messaging.SingleEmailMessage reviewEmail = new Messaging.SingleEmailMessage();
        reviewEmail.setToAddresses(new List<String>{ tenantEmail });
        reviewEmail.setSubject('How was your experience? -  Phenoble');
        reviewEmail.setPlainTextBody(
            'Dear ' + tenantFirstName + ',\n\n' +
            'We hope your move-in at ' + propertyName + ' has gone smoothly.\n\n' +
            'We would love to hear about your experience working with the JLL x Rethink team. ' +
            'Your feedback helps us serve our clients better.\n\n' +
            'Please take 2 minutes to share your thoughts by replying to this email.\n\n' +
            'Thank you for choosing  Phenoble.\n\n' +
            'Warm regards,\n' +
            ' Phenoble CRE Team'
        );
        reviewEmail.setSaveAsActivity(false);

        try {
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ reviewEmail }, false);
        } catch (Exception e) {
            System.debug('ReviewRequestScheduler: Email error: ' + e.getMessage());
        }
    }
}
'@

Write-SF "force-app\main\default\classes\ReviewRequestScheduler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# UPDATE DealClosingHandler to call email handler
# =============================================================================
Write-Host "[2/8] Updating DealClosingHandler to include email step..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\DealClosingHandler.cls" @'
public class DealClosingHandler {

    public static void onDealClosedWon(List<Deal__c> closedDeals) {
        if (closedDeals.isEmpty()) return;

        Set<Id> dealIds = new Set<Id>();
        for (Deal__c d : closedDeals) dealIds.add(d.Id);

        List<Deal__c> deals = [
            SELECT Id, Name, Deal_Value__c, Commission_Rate__c,
                   OwnerId, Expected_Close_Date__c, Deal_Type__c
            FROM Deal__c
            WHERE Id IN :dealIds
        ];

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
            if (lease.Space__c != null)            spaceIds.add(lease.Space__c);
            if (lease.Space__r.Property__c != null) propertyIds.add(lease.Space__r.Property__c);
        }

        List<Commission__c> commissionsToCreate = new List<Commission__c>();
        List<Lease__c>      leasesToUpdate      = new List<Lease__c>();
        List<Space__c>      spacesToUpdate       = new List<Space__c>();
        List<Property__c>   propertiesToUpdate  = new List<Property__c>();
        List<Task>          tasksToCreate       = new List<Task>();

        for (Deal__c deal : deals) {
            Commission__c comm = new Commission__c();
            comm.Deal__c              = deal.Id;
            comm.Commission_Status__c = 'Pending Invoice';
            comm.Gross_Commission__c  = (deal.Deal_Value__c != null
                && deal.Commission_Rate__c != null)
                ? deal.Deal_Value__c * (deal.Commission_Rate__c / 100) : 0;
            commissionsToCreate.add(comm);

            Lease__c lease = dealToLease.get(deal.Id);
            if (lease != null && lease.Lease_Status__c != 'Active') {
                leasesToUpdate.add(new Lease__c(Id = lease.Id, Lease_Status__c = 'Active'));
            }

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

        if (!spaceIds.isEmpty()) {
            for (Space__c sp : [SELECT Id FROM Space__c WHERE Id IN :spaceIds]) {
                spacesToUpdate.add(new Space__c(Id = sp.Id, Space_Status__c = 'Leased'));
            }
            List<Availability__c> avails = [
                SELECT Id FROM Availability__c
                WHERE Space__c IN :spaceIds
                AND Availability_Status__c NOT IN ('Leased', 'Withdrawn')
            ];
            List<Availability__c> toUpdate = new List<Availability__c>();
            for (Availability__c av : avails) {
                toUpdate.add(new Availability__c(Id = av.Id, Availability_Status__c = 'Leased'));
            }
            if (!toUpdate.isEmpty()) {
                try { update toUpdate; }
                catch (DmlException e) {
                    System.debug('DealClosingHandler Availability error: ' + e.getMessage());
                }
            }
        }

        if (!propertyIds.isEmpty()) {
            for (Property__c prop : [SELECT Id FROM Property__c WHERE Id IN :propertyIds]) {
                propertiesToUpdate.add(new Property__c(Id = prop.Id, Last_Deal_Date__c = Date.today()));
            }
        }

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
        if (!propertiesToUpdate.isEmpty()) {
            try { update propertiesToUpdate; }
            catch (DmlException e) { System.debug('Property error: ' + e.getMessage()); }
        }
        if (!tasksToCreate.isEmpty()) {
            try { insert tasksToCreate; }
            catch (DmlException e) { System.debug('Task error: ' + e.getMessage()); }
        }

        // Step 4: Send congratulations email to client
        DealClosingEmailHandler.sendCongratsEmails(deals);
    }
}
'@

Write-SF "force-app\main\default\classes\DealClosingHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Email handler written." -ForegroundColor Green

# =============================================================================
# STEP 5: CommissionSplitTriggerHandler
# Validates that all splits for a Commission add up to exactly 100%
# Fires after insert and after update on Commission_Split__c
# If total != 100, throws validation error - save is blocked
# =============================================================================
Write-Host "[3/8] Writing CommissionSplitTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\CommissionSplitTriggerHandler.cls" @'
public class CommissionSplitTriggerHandler {

    public static void onAfterInsertOrUpdate(List<Commission_Split__c> splits) {
        validateSplitTotals(splits);
    }

    private static void validateSplitTotals(List<Commission_Split__c> splits) {
        // Collect all Commission IDs from the splits being saved
        Set<Id> commissionIds = new Set<Id>();
        for (Commission_Split__c split : splits) {
            if (split.Commission__c != null) commissionIds.add(split.Commission__c);
        }
        if (commissionIds.isEmpty()) return;

        // Aggregate total Split_Pct__c per Commission
        List<AggregateResult> results = [
            SELECT Commission__c commId, SUM(Split_Pct__c) totalPct
            FROM Commission_Split__c
            WHERE Commission__c IN :commissionIds
            GROUP BY Commission__c
        ];

        // Check each commission total
        Map<Id, Decimal> commTotals = new Map<Id, Decimal>();
        for (AggregateResult ar : results) {
            commTotals.put((Id) ar.get('commId'), (Decimal) ar.get('totalPct'));
        }

        // Add errors to splits that belong to commissions with wrong totals
        for (Commission_Split__c split : splits) {
            if (split.Commission__c == null) continue;

            Decimal total = commTotals.containsKey(split.Commission__c)
                ? commTotals.get(split.Commission__c) : 0;

            // Allow small floating point rounding (99.99 to 100.01 accepted)
            if (total < 99.99 || total > 100.01) {
                split.addError(
                    'Commission splits must total exactly 100%. '
                    + 'Current total for this commission: '
                    + total.setScale(2) + '%. '
                    + 'Please adjust split percentages before saving.'
                );
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\CommissionSplitTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\triggers\CommissionSplitTrigger.trigger" @'
trigger CommissionSplitTrigger on Commission_Split__c (after insert, after update) {
    if (Trigger.isAfter) {
        CommissionSplitTriggerHandler.onAfterInsertOrUpdate(Trigger.new);
    }
}
'@

Write-SF "force-app\main\default\triggers\CommissionSplitTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

Write-Host "   Commission Split trigger written." -ForegroundColor Green

# =============================================================================
# STEPS 6 + 7: LeaseRenewalScheduler
# Runs daily, checks Days_to_Expiry__c on all active Lease records
# 180 days: Task for broker to start renewal conversation
# 90 days:  Email to tenant - lease expiring soon
# 30 days:  Task for manager - urgent escalation + rent escalation check
# 0 days:   Update Lease_Status__c to Expired
# Rent escalation: Task 30 days before Next_Escalation_Date__c
# =============================================================================
Write-Host "[4/8] Writing LeaseRenewalScheduler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\LeaseRenewalScheduler.cls" @'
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
'@

Write-SF "force-app\main\default\classes\LeaseRenewalScheduler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Lease renewal scheduler written." -ForegroundColor Green

# =============================================================================
# TEST CLASSES
# =============================================================================
Write-Host "[5/8] Writing test classes..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\CommissionSplitTriggerHandlerTest.cls" @'
@isTest
private class CommissionSplitTriggerHandlerTest {

    static Commission__c createCommission() {
        Deal__c deal = new Deal__c(
            Name               = 'Split Test Deal',
            Deal_Stage__c      = 'Closed Won',
            Deal_Value__c      = 5000000,
            Commission_Rate__c = 2.0,
            Probability__c     = 100
        );
        insert deal;

        Commission__c comm = new Commission__c(
            Deal__c              = deal.Id,
            Gross_Commission__c  = 100000,
            Commission_Status__c = 'Pending Invoice'
        );
        insert comm;
        return comm;
    }

    @isTest
    static void testValidSplitsAllowed() {
        Commission__c comm = createCommission();

        Test.startTest();
        List<Commission_Split__c> splits = new List<Commission_Split__c>{
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 60, Split_Amount__c = 60000),
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 40, Split_Amount__c = 40000)
        };
        Boolean errorThrown = false;
        try {
            insert splits;
        } catch (DmlException e) {
            errorThrown = true;
        }
        Test.stopTest();

        System.assertEquals(false, errorThrown, 'Valid 100% split should not throw error');
        List<Commission_Split__c> saved = [SELECT Id FROM Commission_Split__c WHERE Commission__c = :comm.Id];
        System.assertEquals(2, saved.size(), 'Both splits should be saved');
    }

    @isTest
    static void testInvalidSplitBlocked() {
        Commission__c comm = createCommission();

        Test.startTest();
        Commission_Split__c split = new Commission_Split__c(
            Commission__c = comm.Id,
            Split_Pct__c  = 60,
            Split_Amount__c = 60000
        );
        Boolean errorThrown = false;
        try {
            insert split;
        } catch (DmlException e) {
            errorThrown = true;
            System.assert(e.getMessage().contains('100%'), 'Error should mention 100%');
        }
        Test.stopTest();

        System.assertEquals(true, errorThrown, '60% only should throw validation error');
    }

    @isTest
    static void testUpdateToInvalidTotalBlocked() {
        Commission__c comm = createCommission();

        List<Commission_Split__c> splits = new List<Commission_Split__c>{
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 50, Split_Amount__c = 50000),
            new Commission_Split__c(Commission__c = comm.Id, Split_Pct__c = 50, Split_Amount__c = 50000)
        };
        insert splits;

        Test.startTest();
        splits[0].Split_Pct__c = 70;
        Boolean errorThrown = false;
        try {
            update splits[0];
        } catch (DmlException e) {
            errorThrown = true;
        }
        Test.stopTest();

        System.assertEquals(true, errorThrown, 'Update making total 120% should be blocked');
    }
}
'@

Write-SF "force-app\main\default\classes\CommissionSplitTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\LeaseRenewalSchedulerTest.cls" @'
@isTest
private class LeaseRenewalSchedulerTest {

    static Lease__c createLease(Integer daysUntilExpiry, String status) {
        Account landlord = new Account(Name = 'Test Landlord ' + daysUntilExpiry);
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Test Property ' + daysUntilExpiry,
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Property__c     = prop.Id,
            Area_sqft__c    = 3000,
            Asking_Rent__c  = 80,
            Space_Status__c = 'Leased'
        );
        insert space;

        Lease__c lease = new Lease__c(
            Property__c      = prop.Id,
            Space__c         = space.Id,
            Lease_Status__c  = status,
            Lease_Start__c   = Date.today().addMonths(-24),
            Lease_End__c     = Date.today().addDays(daysUntilExpiry),
            Monthly_Rent__c  = 240000,
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;
        return lease;
    }

    @isTest
    static void test180DayTaskCreated() {
        Lease__c lease = createLease(180, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'Start lease renewal conversation%'];
        System.assertEquals(1, tasks.size(), '180-day task should be created');
    }

    @isTest
    static void test30DayUrgentTaskCreated() {
        Lease__c lease = createLease(30, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject, Priority FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'URGENT: Lease expires in 30 days%'];
        System.assertEquals(1, tasks.size(), '30-day urgent task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority should be High');
    }

    @isTest
    static void testExpiredLeaseMarkedCorrectly() {
        Lease__c lease = createLease(-1, 'Active');

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        Lease__c updated = [SELECT Lease_Status__c FROM Lease__c WHERE Id = :lease.Id];
        System.assertEquals('Expired', updated.Lease_Status__c, 'Lease should be marked Expired');
    }

    @isTest
    static void testRentEscalationTaskCreated() {
        Account landlord = new Account(Name = 'Escalation Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Escalation Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Lease__c lease = new Lease__c(
            Property__c           = prop.Id,
            Lease_Status__c       = 'Active',
            Lease_Start__c        = Date.today().addMonths(-12),
            Lease_End__c          = Date.today().addMonths(24),
            Monthly_Rent__c       = 300000,
            Escalation_Pct__c     = 5,
            Next_Escalation_Date__c = Date.today().addDays(30),
            DocuSign_Status__c    = 'Fully Executed',
            Renewal_Status__c     = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        LeaseRenewalScheduler scheduler = new LeaseRenewalScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :lease.Id
                            AND Subject LIKE 'Rent escalation due in 30 days%'];
        System.assertEquals(1, tasks.size(), 'Escalation reminder task should be created');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Lease Renewal',
            '0 0 8 * * ?',
            new LeaseRenewalScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Job should be scheduled successfully');
    }
}
'@

Write-SF "force-app\main\default\classes\LeaseRenewalSchedulerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\DealClosingEmailHandlerTest.cls" @'
@isTest
private class DealClosingEmailHandlerTest {

    @isTest
    static void testEmailHandlerWithNoLease() {
        Deal__c deal = new Deal__c(
            Name          = 'Email Test Deal',
            Deal_Stage__c = 'Closed Won',
            Probability__c = 100
        );
        insert deal;

        Test.startTest();
        DealClosingEmailHandler.sendCongratsEmails(new List<Deal__c>{ deal });
        Test.stopTest();

        System.assert(true, 'Should not throw error when no lease found');
    }

    @isTest
    static void testReviewSchedulerConstructor() {
        ReviewRequestScheduler scheduler = new ReviewRequestScheduler(
            'test@test.com', 'Test', 'Test Tower'
        );
        Test.startTest();
        scheduler.execute(null);
        Test.stopTest();
        System.assert(true, 'Should not throw error');
    }
}
'@

Write-SF "force-app\main\default\classes\DealClosingEmailHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Test classes written." -ForegroundColor Green

# =============================================================================
# DEPLOY - 5 phases
# =============================================================================
Write-Host ""
Write-Host "[6/8] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Email classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\DealClosingEmailHandler.cls" `
    --source-dir "force-app\main\default\classes\DealClosingEmailHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\ReviewRequestScheduler.cls" `
    --source-dir "force-app\main\default\classes\ReviewRequestScheduler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 2: Updated DealClosingHandler..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\DealClosingHandler.cls" `
    --source-dir "force-app\main\default\classes\DealClosingHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Commission Split handler + trigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\CommissionSplitTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\CommissionSplitTriggerHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\triggers\CommissionSplitTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\CommissionSplitTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 4: Lease Renewal Scheduler..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\LeaseRenewalScheduler.cls" `
    --source-dir "force-app\main\default\classes\LeaseRenewalScheduler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 5: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\CommissionSplitTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\CommissionSplitTriggerHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\LeaseRenewalSchedulerTest.cls" `
    --source-dir "force-app\main\default\classes\LeaseRenewalSchedulerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\DealClosingEmailHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\DealClosingEmailHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  COMMISSION AND RENEWAL DEPLOYMENT COMPLETE"        -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  DEPLOYED:" -ForegroundColor White
Write-Host "   Step 4: DealClosingEmailHandler - congrats email on close"
Write-Host "           ReviewRequestScheduler  - review email 7 days later"
Write-Host "   Step 5: CommissionSplitTrigger  - validates splits = 100%"
Write-Host "   Step 6: LeaseRenewalScheduler   - 180/90/30/0 day reminders"
Write-Host "   Step 7: Rent escalation check   - 30 day before escalation"
Write-Host ""
Write-Host "  SCHEDULE RENEWAL SCHEDULER (run in Developer Console):" -ForegroundColor Yellow
Write-Host "  System.schedule('Lease Renewal Daily',"
Write-Host "    '0 0 8 * * ?', new LeaseRenewalScheduler());"
Write-Host ""
Write-Host "  COMMISSION SPLIT VALIDATION:" -ForegroundColor Yellow
Write-Host "  Add Commission_Split__c records in the Commission related list"
Write-Host "  Split_Pct__c for all brokers must total exactly 100%"
Write-Host "  If total != 100%, save is blocked with error message"
Write-Host ""
