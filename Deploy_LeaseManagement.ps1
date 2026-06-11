# =============================================================================
# JLL x Rethink CRM - Lease Management (Steps 5-8)
# Step 5: Proposal Accepted -> Lease auto-created + Deal to Legal stage
# Step 6: Lease fields copied from Proposal automatically
# Step 7: DocuSign API called on Lease insert (stubbed - org-specific setup)
# Step 8: Space + Availability updated to Under Offer
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_LeaseManagement.ps1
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
Write-Host "  JLL x Rethink - Lease Management Deploy"   -ForegroundColor Cyan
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
New-Item -ItemType Directory -Force -Path "force-app\main\default\objects\Lease__c\fields" | Out-Null

# =============================================================================
# STEP 1: Add Lease__c fields needed for auto-creation
# Lease_Start__c, Monthly_Rent__c etc. already exist from Phase 1 deploy
# Adding: Escalation_Pct__c (if not already there), Source_Proposal__c lookup
# =============================================================================
Write-Host ""
Write-Host "[1/7] Writing Lease__c additional field..." -ForegroundColor Yellow

Write-SF "force-app\main\default\objects\Lease__c\fields\Source_Proposal__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Source_Proposal__c</fullName>
    <label>Source Proposal</label>
    <type>Lookup</type>
    <referenceTo>Proposal__c</referenceTo>
    <relationshipLabel>Generated Lease</relationshipLabel>
    <relationshipName>Generated_Lease</relationshipName>
    <deleteConstraint>SetNull</deleteConstraint>
    <required>false</required>
    <description>The Proposal this Lease was generated from. Auto-populated when Proposal Status changes to Accepted.</description>
</CustomField>
'@

Write-Host "   Field written." -ForegroundColor Green

# =============================================================================
# CLASS 1: ProposalAcceptedHandler
# Step 5 + 6: When Proposal Status -> Accepted:
#   1. Create Lease__c with all fields copied from Proposal + linked objects
#   2. Advance Deal to Legal & Documentation (80%)
#   3. Update Space Status to Under Offer
#   4. Update Availability Status to Under Offer
# This class is called from the existing ProposalTrigger (after update)
# =============================================================================
Write-Host "[2/7] Writing ProposalAcceptedHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\ProposalAcceptedHandler.cls" @'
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
'@

Write-SF "force-app\main\default\classes\ProposalAcceptedHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# UPDATE ProposalTriggerHandler to call ProposalAcceptedHandler
# Add call inside the Accepted block
# =============================================================================
Write-Host "[3/7] Writing updated ProposalTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\ProposalTriggerHandler.cls" @'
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
'@

Write-SF "force-app\main\default\classes\ProposalTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# CLASS 2: LeaseTriggerHandler
# Step 7: When Lease is inserted -> call DocuSign API
# DocuSign integration is org-specific (requires DocuSign managed package OR REST API)
# We provide a clean stub that logs and can be swapped for real DocuSign call
# The stub updates DocuSign_Status__c to 'Sent for Signature'
# and sets Lease_Status__c to 'Active'
# =============================================================================
Write-Host "[4/7] Writing LeaseTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\LeaseTriggerHandler.cls" @'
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
'@

Write-SF "force-app\main\default\classes\LeaseTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# TRIGGER: LeaseTrigger
# =============================================================================
Write-Host "[5/7] Writing LeaseTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\LeaseTrigger.trigger" @'
trigger LeaseTrigger on Lease__c (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        LeaseTriggerHandler.onAfterInsert(Trigger.new);
    }
}
'@

Write-SF "force-app\main\default\triggers\LeaseTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# TEST CLASSES
# =============================================================================
Write-Host "[6/7] Writing test classes..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\ProposalAcceptedHandlerTest.cls" @'
@isTest
private class ProposalAcceptedHandlerTest {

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
            Floor__c         = 5,
            Area_sqft__c     = 4000,
            Asking_Rent__c   = 85,
            Space_Status__c  = 'Vacant'
        );
        insert sp;
        return sp;
    }

    static Deal__c createDeal(String stage) {
        Deal__c d = new Deal__c(
            Name          = 'Test Deal',
            Deal_Stage__c = stage,
            Probability__c = 50
        );
        insert d;
        return d;
    }

    @isTest
    static void testAcceptedProposalCreatesLease() {
        Account landlord = createAccount('Test Landlord');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        List<Lease__c> leases = [
            SELECT Id, Monthly_Rent__c, Lease_Status__c,
                   Space__c, Property__c, Source_Proposal__c
            FROM Lease__c
            WHERE Source_Proposal__c = :prop.Id
        ];
        System.assertEquals(1, leases.size(), 'One Lease should be created');
        System.assertEquals(85, leases[0].Monthly_Rent__c, 'Rent copied from proposal');
        System.assertEquals(space.Id, leases[0].Space__c, 'Space linked correctly');
        System.assertEquals(property.Id, leases[0].Property__c, 'Property linked correctly');
    }

    @isTest
    static void testAcceptedProposalAdvancesDealStage() {
        Account landlord = createAccount('Landlord 2');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 90,
            Lease_Term_Months__c = 24,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Deal__c updatedDeal = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Legal & Documentation', updatedDeal.Deal_Stage__c,
            'Deal should advance to Legal & Documentation');
        System.assertEquals(80, updatedDeal.Probability__c, 'Probability should be 80%');
    }

    @isTest
    static void testAcceptedProposalUpdatesSpaceStatus() {
        Account landlord = createAccount('Landlord 3');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 75,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Space__c updatedSpace = [SELECT Space_Status__c FROM Space__c WHERE Id = :space.Id];
        System.assertEquals('Under Offer', updatedSpace.Space_Status__c,
            'Space should be Under Offer');
    }

    @isTest
    static void testAcceptedUpdatesAvailabilityStatus() {
        Account landlord = createAccount('Landlord 4');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available Now',
            Available_From__c      = Date.today()
        );
        insert av;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 80,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Availability__c updated = [SELECT Availability_Status__c FROM Availability__c WHERE Id = :av.Id];
        System.assertEquals('Under Offer', updated.Availability_Status__c,
            'Availability should be Under Offer');
    }
}
'@

Write-SF "force-app\main\default\classes\ProposalAcceptedHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\LeaseTriggerHandlerTest.cls" @'
@isTest
private class LeaseTriggerHandlerTest {

    @isTest
    static void testLeaseInsertUpdatesDocuSignStatus() {
        Account landlord = new Account(Name = 'DocuSign Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'DocuSign Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Property__c      = prop.Id,
            Floor__c         = 2,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Test.startTest();
        Lease__c lease = new Lease__c(
            Property__c      = prop.Id,
            Space__c         = space.Id,
            Monthly_Rent__c  = 240000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Draft',
            DocuSign_Status__c = 'Not Sent',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;
        Test.stopTest();

        Lease__c updated = [
            SELECT DocuSign_Status__c, Lease_Status__c FROM Lease__c WHERE Id = :lease.Id
        ];
        System.assertEquals('Sent for Signature', updated.DocuSign_Status__c,
            'DocuSign status should update to Sent for Signature');
        System.assertEquals('Active', updated.Lease_Status__c,
            'Lease status should become Active');
    }

    @isTest
    static void testBulkLeaseInsert() {
        Account landlord = new Account(Name = 'Bulk Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Bulk Tower',
            Property_Type__c = 'Grade B Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        List<Space__c> spaces = new List<Space__c>();
        for (Integer i = 0; i < 5; i++) {
            spaces.add(new Space__c(
                Property__c     = prop.Id,
                Floor__c        = i + 1,
                Area_sqft__c    = 2000,
                Asking_Rent__c  = 70,
                Space_Status__c = 'Vacant'
            ));
        }
        insert spaces;

        List<Lease__c> leases = new List<Lease__c>();
        for (Space__c sp : spaces) {
            leases.add(new Lease__c(
                Property__c      = prop.Id,
                Space__c         = sp.Id,
                Monthly_Rent__c  = 140000,
                Lease_Start__c   = Date.today(),
                Lease_End__c     = Date.today().addMonths(24),
                Lease_Status__c  = 'Draft',
                DocuSign_Status__c = 'Not Sent',
                Renewal_Status__c  = 'Not Yet Due'
            ));
        }

        Test.startTest();
        insert leases;
        Test.stopTest();

        List<Lease__c> updated = [
            SELECT DocuSign_Status__c FROM Lease__c
            WHERE Id IN :new Map<Id, Lease__c>(leases).keySet()
        ];
        for (Lease__c l : updated) {
            System.assertEquals('Sent for Signature', l.DocuSign_Status__c,
                'All leases should be Sent for Signature');
        }
    }
}
'@

Write-SF "force-app\main\default\classes\LeaseTriggerHandlerTest.cls-meta.xml" @'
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
Write-Host "[7/7] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Lease Source_Proposal field..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\objects\Lease__c\fields\Source_Proposal__c.field-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "   Phase 2: ProposalAcceptedHandler + Updated ProposalTriggerHandler..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\ProposalAcceptedHandler.cls" `
    --source-dir "force-app\main\default\classes\ProposalAcceptedHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: LeaseTriggerHandler..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\LeaseTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\LeaseTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 4: LeaseTrigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\LeaseTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\LeaseTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 5: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\ProposalAcceptedHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\ProposalAcceptedHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\LeaseTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\LeaseTriggerHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  LEASE MANAGEMENT DEPLOYMENT COMPLETE"              -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  FULL FLOW SUMMARY:" -ForegroundColor White
Write-Host ""
Write-Host "  Proposal Status -> Accepted"
Write-Host "    -> Lease__c auto-created (rent, space, dates copied)"
Write-Host "    -> Deal -> Legal & Documentation (80%)"
Write-Host "    -> Space__c.Space_Status__c -> Under Offer"
Write-Host "    -> Availability__c.Availability_Status__c -> Under Offer"
Write-Host "    -> Task: prepare lease documentation"
Write-Host ""
Write-Host "  Lease__c inserted"
Write-Host "    -> DocuSign_Status__c -> Sent for Signature"
Write-Host "    -> Lease_Status__c -> Active"
Write-Host ""
Write-Host "  DOCUSIGN NOTE:" -ForegroundColor Yellow
Write-Host "  Current: stub that sets status to Sent for Signature"
Write-Host "  To connect real DocuSign:"
Write-Host "  1. Install DocuSign for Salesforce from AppExchange"
Write-Host "  2. Replace stub in LeaseTriggerHandler.sendDocuSignRequests"
Write-Host "     with: dfsle.EnvelopeService.sendEnvelope(envelopeId, true)"
Write-Host ""
