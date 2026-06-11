# =============================================================================
# JLL x Rethink CRM - Deal Closing (Steps 1-3)
# Step 1: Deal Stage -> Closed Won triggers all actions
# Step 2: Commission__c auto-created with gross amount calculated
# Step 3: Space -> Leased, Availability -> Leased, Property.Last_Deal_Date stamped
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_DealClosing.ps1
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
Write-Host "  JLL x Rethink - Deal Closing Deploy"       -ForegroundColor Cyan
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
# CLASS 1: DealClosingHandler
#
# Triggered when Deal__c.Deal_Stage__c changes to "Closed Won"
#
# Actions (all in one transaction):
# 1. Create Commission__c record
#    - Gross_Commission__c = Deal_Value__c * (Commission_Rate__c / 100)
#    - Status = Pending Invoice
# 2. Find linked Lease__c and update:
#    - Lease_Status__c = Active (if not already)
# 3. Find linked Space__c via Lease__c and update:
#    - Space_Status__c = Leased
# 4. Find linked Availability__c for that Space and update:
#    - Availability_Status__c = Leased
# 5. Update parent Property__c:
#    - Last_Deal_Date__c = today
# 6. Create celebration Task for broker:
#    - "Deal Closed - submit commission invoice"
# =============================================================================
Write-Host ""
Write-Host "[1/5] Writing DealClosingHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\DealClosingHandler.cls" @'
public class DealClosingHandler {

    public static void onDealClosedWon(List<Deal__c> closedDeals) {
        if (closedDeals.isEmpty()) return;

        Set<Id> dealIds = new Set<Id>();
        for (Deal__c d : closedDeals) dealIds.add(d.Id);

        // Fetch full deal data for commission calculation
        List<Deal__c> deals = [
            SELECT Id, Name, Deal_Value__c, Commission_Rate__c,
                   OwnerId, Expected_Close_Date__c, Deal_Type__c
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

        // Build maps for quick lookup
        Map<Id, Lease__c>  dealToLease    = new Map<Id, Lease__c>();
        Set<Id>            spaceIds       = new Set<Id>();
        Set<Id>            propertyIds    = new Set<Id>();

        for (Lease__c lease : leases) {
            dealToLease.put(lease.Deal__c, lease);
            if (lease.Space__c != null)           spaceIds.add(lease.Space__c);
            if (lease.Space__r.Property__c != null) propertyIds.add(lease.Space__r.Property__c);
        }

        // Lists for all DML operations
        List<Commission__c>    commissionsToCreate  = new List<Commission__c>();
        List<Lease__c>         leasesToUpdate       = new List<Lease__c>();
        List<Space__c>         spacesToUpdate        = new List<Space__c>();
        List<Property__c>      propertiesToUpdate   = new List<Property__c>();
        List<Task>             tasksToCreate        = new List<Task>();

        // Step 2: Create Commission for each closed deal
        for (Deal__c deal : deals) {
            Commission__c comm = new Commission__c();
            comm.Deal__c              = deal.Id;
            comm.Commission_Status__c = 'Pending Invoice';

            // Calculate gross commission
            // Gross = Deal Value * Commission Rate %
            if (deal.Deal_Value__c != null && deal.Commission_Rate__c != null) {
                comm.Gross_Commission__c = deal.Deal_Value__c
                    * (deal.Commission_Rate__c / 100);
            } else {
                comm.Gross_Commission__c = 0;
            }
            commissionsToCreate.add(comm);

            // Step 3: Update Lease to Active if linked
            Lease__c lease = dealToLease.get(deal.Id);
            if (lease != null && lease.Lease_Status__c != 'Active') {
                leasesToUpdate.add(new Lease__c(
                    Id = lease.Id,
                    Lease_Status__c = 'Active'
                ));
            }

            // Broker celebration + action task
            Task t = new Task();
            t.Subject      = 'Deal Closed Won - submit commission invoice';
            t.WhatId       = deal.Id;
            t.OwnerId      = deal.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(2);

            Decimal grossComm = (deal.Deal_Value__c != null
                && deal.Commission_Rate__c != null)
                ? deal.Deal_Value__c * (deal.Commission_Rate__c / 100) : 0;

            t.Description  =
                'DEAL CLOSED!\n' +
                'Deal: ' + deal.Name + '\n' +
                'Deal Value: Rs ' + (deal.Deal_Value__c != null
                    ? String.valueOf(deal.Deal_Value__c) : 'N/A') + '\n' +
                'Commission Rate: ' + (deal.Commission_Rate__c != null
                    ? String.valueOf(deal.Commission_Rate__c) : 'N/A') + '%\n' +
                'Gross Commission: Rs ' + String.valueOf(grossComm) + '\n\n' +
                'Actions:\n' +
                '1. Commission record auto-created - check in related list\n' +
                '2. Raise invoice to client for Rs ' + String.valueOf(grossComm) + '\n' +
                '3. Update Commission Status to Invoice Raised\n' +
                '4. Coordinate with finance for payment collection\n' +
                '5. Add broker commission splits in Commission Split records';
            tasksToCreate.add(t);
        }

        // Step 3: Update Space Status to Leased
        if (!spaceIds.isEmpty()) {
            List<Space__c> spaces = [
                SELECT Id, Space_Status__c, Property__c
                FROM Space__c
                WHERE Id IN :spaceIds
            ];
            for (Space__c sp : spaces) {
                sp.Space_Status__c = 'Leased';
                spacesToUpdate.add(sp);
            }
        }

        // Step 3: Update Availability to Leased
        if (!spaceIds.isEmpty()) {
            List<Availability__c> avails = [
                SELECT Id, Availability_Status__c
                FROM Availability__c
                WHERE Space__c IN :spaceIds
                AND Availability_Status__c NOT IN ('Leased', 'Withdrawn')
            ];
            List<Availability__c> availsToUpdate = new List<Availability__c>();
            for (Availability__c av : avails) {
                av.Availability_Status__c = 'Leased';
                availsToUpdate.add(av);
            }
            if (!availsToUpdate.isEmpty()) {
                try { update availsToUpdate; }
                catch (DmlException e) {
                    System.debug('DealClosingHandler: Availability update error: '
                        + e.getMessage());
                }
            }
        }

        // Step 3: Stamp Last_Deal_Date on Property
        if (!propertyIds.isEmpty()) {
            List<Property__c> properties = [
                SELECT Id, Last_Deal_Date__c
                FROM Property__c
                WHERE Id IN :propertyIds
            ];
            for (Property__c prop : properties) {
                prop.Last_Deal_Date__c = Date.today();
                propertiesToUpdate.add(prop);
            }
        }

        // Execute all DML
        if (!commissionsToCreate.isEmpty()) {
            try { insert commissionsToCreate; }
            catch (DmlException e) {
                System.debug('DealClosingHandler: Commission insert error: '
                    + e.getMessage());
            }
        }

        if (!leasesToUpdate.isEmpty()) {
            try { update leasesToUpdate; }
            catch (DmlException e) {
                System.debug('DealClosingHandler: Lease update error: '
                    + e.getMessage());
            }
        }

        if (!spacesToUpdate.isEmpty()) {
            try { update spacesToUpdate; }
            catch (DmlException e) {
                System.debug('DealClosingHandler: Space update error: '
                    + e.getMessage());
            }
        }

        if (!propertiesToUpdate.isEmpty()) {
            try { update propertiesToUpdate; }
            catch (DmlException e) {
                System.debug('DealClosingHandler: Property update error: '
                    + e.getMessage());
            }
        }

        if (!tasksToCreate.isEmpty()) {
            try { insert tasksToCreate; }
            catch (DmlException e) {
                System.debug('DealClosingHandler: Task insert error: '
                    + e.getMessage());
            }
        }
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

# =============================================================================
# TRIGGER: DealTrigger
# Fires after update on Deal__c
# Detects stage change to Closed Won
# =============================================================================
Write-Host "[2/5] Writing DealTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\DealTrigger.trigger" @'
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
'@

Write-SF "force-app\main\default\triggers\DealTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# TEST CLASS
# =============================================================================
Write-Host "[3/5] Writing test class..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\DealClosingHandlerTest.cls" @'
@isTest
private class DealClosingHandlerTest {

    static Account createAccount(String name) {
        Account acc = new Account(Name = name);
        insert acc;
        return acc;
    }

    static Property__c createProperty(Id ownerId) {
        Property__c prop = new Property__c(
            Name             = 'Test Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = ownerId
        );
        insert prop;
        return prop;
    }

    static Space__c createSpace(Id propertyId) {
        Space__c sp = new Space__c(
            Property__c      = propertyId,
            Floor__c         = 3,
            Area_sqft__c     = 5000,
            Asking_Rent__c   = 90,
            Space_Status__c  = 'Under Offer'
        );
        insert sp;
        return sp;
    }

    static Deal__c createDeal(String stage, Decimal value, Decimal rate) {
        Deal__c d = new Deal__c(
            Name              = 'Test Deal',
            Deal_Stage__c     = stage,
            Deal_Value__c     = value,
            Commission_Rate__c = rate,
            Probability__c    = 80
        );
        insert d;
        return d;
    }

    @isTest
    static void testClosedWonCreatesCommission() {
        Account landlord = createAccount('Test Landlord');
        Deal__c deal = createDeal('Legal & Documentation', 10000000, 2.5);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [
            SELECT Id, Gross_Commission__c, Commission_Status__c
            FROM Commission__c
            WHERE Deal__c = :deal.Id
        ];
        System.assertEquals(1, comms.size(), 'One Commission record should be created');
        System.assertEquals(250000, comms[0].Gross_Commission__c,
            'Commission = 10000000 * 2.5% = 250000');
        System.assertEquals('Pending Invoice', comms[0].Commission_Status__c,
            'Status should be Pending Invoice');
    }

    @isTest
    static void testClosedWonUpdatesSpaceToLeased() {
        Account landlord = createAccount('Space Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 5000000, 3.0);

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 450000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Space__c updated = [SELECT Space_Status__c FROM Space__c WHERE Id = :space.Id];
        System.assertEquals('Leased', updated.Space_Status__c,
            'Space should be marked Leased');
    }

    @isTest
    static void testClosedWonStampsPropertyLastDealDate() {
        Account landlord = createAccount('Property Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 8000000, 2.0);

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 600000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Property__c updatedProp = [SELECT Last_Deal_Date__c FROM Property__c WHERE Id = :prop.Id];
        System.assertEquals(Date.today(), updatedProp.Last_Deal_Date__c,
            'Last Deal Date should be stamped as today');
    }

    @isTest
    static void testClosedWonUpdatesAvailabilityToLeased() {
        Account landlord = createAccount('Availability Landlord');
        Property__c prop = createProperty(landlord.Id);
        Space__c space = createSpace(prop.Id);
        Deal__c deal = createDeal('Legal & Documentation', 6000000, 3.0);

        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Under Offer',
            Available_From__c      = Date.today()
        );
        insert av;

        Lease__c lease = new Lease__c(
            Deal__c          = deal.Id,
            Space__c         = space.Id,
            Property__c      = prop.Id,
            Monthly_Rent__c  = 450000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Active',
            DocuSign_Status__c = 'Sent for Signature',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        Availability__c updated = [SELECT Availability_Status__c FROM Availability__c WHERE Id = :av.Id];
        System.assertEquals('Leased', updated.Availability_Status__c,
            'Availability should be Leased');
    }

    @isTest
    static void testClosedWonCreatesBrokerTask() {
        Deal__c deal = createDeal('Legal & Documentation', 12000000, 2.0);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject, Priority FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Deal Closed Won%'
        ];
        System.assertEquals(1, tasks.size(), 'Broker task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testNoDuplicateCommissionOnMultipleUpdates() {
        Deal__c deal = createDeal('Legal & Documentation', 5000000, 2.0);

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;

        // Update deal again - should NOT create another commission
        deal.Probability__c = 100;
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [SELECT Id FROM Commission__c WHERE Deal__c = :deal.Id];
        System.assertEquals(1, comms.size(), 'Only one Commission should exist');
    }

    @isTest
    static void testDealWithZeroValueCreatesCommissionWithZero() {
        Deal__c deal = new Deal__c(
            Name          = 'Zero Value Deal',
            Deal_Stage__c = 'Legal & Documentation',
            Probability__c = 80
        );
        insert deal;

        Test.startTest();
        deal.Deal_Stage__c = 'Closed Won';
        update deal;
        Test.stopTest();

        List<Commission__c> comms = [SELECT Gross_Commission__c FROM Commission__c WHERE Deal__c = :deal.Id];
        System.assertEquals(1, comms.size(), 'Commission should still be created');
        System.assertEquals(0, comms[0].Gross_Commission__c, 'Commission = 0 for null deal value');
    }

    @isTest
    static void testBulkDealClose() {
        List<Deal__c> deals = new List<Deal__c>();
        for (Integer i = 0; i < 10; i++) {
            deals.add(new Deal__c(
                Name               = 'Bulk Deal ' + i,
                Deal_Stage__c      = 'Legal & Documentation',
                Deal_Value__c      = 5000000,
                Commission_Rate__c = 2.0,
                Probability__c     = 80
            ));
        }
        insert deals;

        Test.startTest();
        for (Deal__c d : deals) d.Deal_Stage__c = 'Closed Won';
        update deals;
        Test.stopTest();

        Integer commCount = [SELECT COUNT() FROM Commission__c
                             WHERE Deal__c IN :new Map<Id,Deal__c>(deals).keySet()];
        System.assertEquals(10, commCount, '10 commissions for 10 closed deals');
    }
}
'@

Write-SF "force-app\main\default\classes\DealClosingHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   All files written." -ForegroundColor Green

# =============================================================================
# DEPLOY - 3 phases
# =============================================================================
Write-Host ""
Write-Host "[4/5] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: DealClosingHandler class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\DealClosingHandler.cls" `
    --source-dir "force-app\main\default\classes\DealClosingHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 2: DealTrigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\DealTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\DealTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Test Class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\DealClosingHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\DealClosingHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  DEAL CLOSING DEPLOYMENT COMPLETE"                  -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  WHAT HAPPENS WHEN DEAL = CLOSED WON:" -ForegroundColor White
Write-Host ""
Write-Host "  Commission__c created:"
Write-Host "    Gross_Commission = Deal_Value x Commission_Rate %"
Write-Host "    Status = Pending Invoice"
Write-Host ""
Write-Host "  Lease__c updated:"
Write-Host "    Lease_Status = Active"
Write-Host ""
Write-Host "  Space__c updated:"
Write-Host "    Space_Status = Leased"
Write-Host ""
Write-Host "  Availability__c updated:"
Write-Host "    Availability_Status = Leased"
Write-Host ""
Write-Host "  Property__c updated:"
Write-Host "    Last_Deal_Date = today"
Write-Host ""
Write-Host "  Broker Task created:"
Write-Host "    Deal Closed Won - submit commission invoice"
Write-Host "    Due: 2 days"
Write-Host ""
Write-Host "  COMMISSION FORMULA EXAMPLE:" -ForegroundColor Yellow
Write-Host "  Deal Value = Rs 1 Crore, Rate = 2.5%"
Write-Host "  Gross Commission = Rs 1,00,00,000 x 2.5% = Rs 2,50,000"
Write-Host ""
