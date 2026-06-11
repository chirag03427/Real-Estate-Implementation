# =============================================================================
# JLL x Rethink CRM - Proposal Management
# Step 1: Proposal fields already exist on Proposal__c object
# Step 2: Approval Process - cannot deploy via CLI, generates UI instructions
# Step 3: Apex Trigger - when Status -> Sent to Client, stamp sent date + expiry
# Step 4: Scheduled Apex - daily check for expiring proposals
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_ProposalManagement.ps1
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
Write-Host "  JLL x Rethink - Proposal Management"       -ForegroundColor Cyan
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
New-Item -ItemType Directory -Force -Path "force-app\main\default\objects\Proposal__c\fields" | Out-Null

# =============================================================================
# STEP 1: Add missing fields to Proposal__c
# Sent_Date__c and Expiry_Date__c (already have Expiry_Date__c from Phase 1)
# Adding Sent_Date__c which gets stamped when status -> Sent to Client
# =============================================================================
Write-Host ""
Write-Host "[1/7] Writing Proposal__c additional fields..." -ForegroundColor Yellow

Write-SF "force-app\main\default\objects\Proposal__c\fields\Sent_Date__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Sent_Date__c</fullName>
    <label>Sent Date</label>
    <type>Date</type>
    <required>false</required>
    <description>Date the proposal was sent to the client. Auto-stamped by trigger when Status changes to Sent to Client.</description>
</CustomField>
'@

Write-Host "   Field written." -ForegroundColor Green

# =============================================================================
# CLASS 1: ProposalTriggerHandler
# Step 3: When Proposal Status changes to "Sent to Client":
#   - Stamp Sent_Date__c = today
#   - Set Expiry_Date__c = today + 7 days (if not already set)
# Also handles: when status changes to "Accepted":
#   - Advance linked Deal to Negotiation stage
#   - Create Task for broker to start lease preparation
# And: when status changes to "Rejected":
#   - Create Task for broker to revise and resubmit
# =============================================================================
Write-Host "[2/7] Writing ProposalTriggerHandler.cls..." -ForegroundColor Yellow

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
        List<Proposal__c> proposalsToUpdate  = new List<Proposal__c>();
        List<Task>        tasksToCreate      = new List<Task>();
        Set<Id>           dealIdsToAdvance   = new Set<Id>();
        Set<Id>           dealIdsRejected    = new Set<Id>();
        Map<Id, String>   proposalNameByDeal = new Map<Id, String>();

        for (Proposal__c prop : newProposals) {
            Proposal__c oldProp = oldProposalMap.get(prop.Id);
            String newStatus = prop.Proposal_Status__c;
            String oldStatus = oldProp.Proposal_Status__c;

            if (newStatus == oldStatus) continue;

            // STATUS -> Sent to Client
            // Stamp Sent Date + set Expiry to today + 7 days
            if (newStatus == 'Sent to Client' && oldStatus != 'Sent to Client') {
                Proposal__c propRecord = new Proposal__c(Id = prop.Id);
                propRecord.Sent_Date__c = Date.today();
                if (prop.Expiry_Date__c == null) {
                    propRecord.Expiry_Date__c = Date.today().addDays(7);
                }
                proposalsToUpdate.add(propRecord);
            }

            // STATUS -> Accepted
            // Advance Deal to Negotiation + Task for broker
            if (newStatus == 'Accepted' && oldStatus != 'Accepted') {
                if (prop.Deal__c != null) {
                    dealIdsToAdvance.add(prop.Deal__c);
                    proposalNameByDeal.put(prop.Deal__c, prop.Name);
                }
            }

            // STATUS -> Rejected (by client or manager)
            // Task for broker to revise proposal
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
                    '1. Call the client to understand rejection reason\n' +
                    '2. Revise rent, lease term, or lock-in period\n' +
                    '3. Submit revised proposal within 48 hours\n' +
                    '4. Update Proposal Status to Counter Proposal if negotiating';
                tasksToCreate.add(t);
            }

            // STATUS -> Counter Proposal
            // Client has come back with changes - task to review and respond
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
                    'Review the counter offer notes on the Proposal record.\n' +
                    'Discuss with manager and respond within 24 hours.';
                tasksToCreate.add(t);
            }
        }

        // Update Sent Date and Expiry Date on proposals
        if (!proposalsToUpdate.isEmpty()) {
            try {
                update proposalsToUpdate;
            } catch (DmlException e) {
                System.debug('ProposalTriggerHandler: Proposal update error: '
                    + e.getMessage());
            }
        }

        // Advance Deal stage for accepted proposals
        if (!dealIdsToAdvance.isEmpty()) {
            List<Deal__c> deals = [
                SELECT Id, Name, Deal_Stage__c, Probability__c, OwnerId
                FROM Deal__c
                WHERE Id IN :dealIdsToAdvance
            ];

            List<Deal__c> dealsToUpdate = new List<Deal__c>();
            for (Deal__c deal : deals) {
                // Only advance if not already at Negotiation or beyond
                Set<String> beyondNegotiation = new Set<String>{
                    'Negotiation', 'Legal & Documentation',
                    'Closed Won', 'Closed Lost',
                    'Closed - On Hold', 'Closed - Duplicate'
                };
                if (!beyondNegotiation.contains(deal.Deal_Stage__c)) {
                    deal.Deal_Stage__c  = 'Negotiation';
                    deal.Probability__c = 70;
                    dealsToUpdate.add(deal);
                }

                // Create Task for broker to prepare lease
                Task t = new Task();
                t.Subject      = 'Proposal accepted - prepare lease documentation';
                t.WhatId       = deal.Id;
                t.OwnerId      = deal.OwnerId;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(3);
                t.Description  =
                    'Client has accepted the proposal!\n' +
                    'Deal: ' + deal.Name + '\n\n' +
                    'Next steps:\n' +
                    '1. Inform the landlord of acceptance\n' +
                    '2. Create a Lease__c record in Salesforce\n' +
                    '3. Coordinate with legal team for agreement drafting\n' +
                    '4. Send agreement via DocuSign\n' +
                    '5. Update Deal Stage to Legal & Documentation once docs are shared';
                tasksToCreate.add(t);
            }

            if (!dealsToUpdate.isEmpty()) {
                try {
                    update dealsToUpdate;
                } catch (DmlException e) {
                    System.debug('ProposalTriggerHandler: Deal advance error: '
                        + e.getMessage());
                }
            }
        }

        // Insert all Tasks
        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
            } catch (DmlException e) {
                System.debug('ProposalTriggerHandler: Task insert error: '
                    + e.getMessage());
            }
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
# TRIGGER: ProposalTrigger
# =============================================================================
Write-Host "[3/7] Writing ProposalTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\ProposalTrigger.trigger" @'
trigger ProposalTrigger on Proposal__c (after update) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        ProposalTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
    }
}
'@

Write-SF "force-app\main\default\triggers\ProposalTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# CLASS 2: ProposalExpiryScheduler
# Step 4: Runs daily, finds proposals expiring today, creates urgent Task
# =============================================================================
Write-Host "[4/7] Writing ProposalExpiryScheduler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\ProposalExpiryScheduler.cls" @'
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
'@

Write-SF "force-app\main\default\classes\ProposalExpiryScheduler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# TEST CLASSES
# =============================================================================
Write-Host "[5/7] Writing test classes..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\ProposalTriggerHandlerTest.cls" @'
@isTest
private class ProposalTriggerHandlerTest {

    static Deal__c createDeal(String stage) {
        Deal__c d = new Deal__c(
            Name          = 'Test Deal',
            Deal_Stage__c = stage,
            Probability__c = 30
        );
        insert d;
        return d;
    }

    static Proposal__c createProposal(Id dealId, String status) {
        Proposal__c p = new Proposal__c(
            Deal__c              = dealId,
            Proposal_Status__c   = status,
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert p;
        return p;
    }

    @isTest
    static void testSentToClientStampsSentDate() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Internal Review');

        Test.startTest();
        prop.Proposal_Status__c = 'Sent to Client';
        update prop;
        Test.stopTest();

        Proposal__c updated = [
            SELECT Sent_Date__c, Expiry_Date__c FROM Proposal__c WHERE Id = :prop.Id
        ];
        System.assertEquals(Date.today(), updated.Sent_Date__c,
            'Sent Date should be today');
        System.assertEquals(Date.today().addDays(7), updated.Expiry_Date__c,
            'Expiry Date should be today + 7');
    }

    @isTest
    static void testSentToClientDoesNotOverrideExistingExpiry() {
        Deal__c deal     = createDeal('Proposal Sent');
        Date customExpiry = Date.today().addDays(14);
        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Internal Review',
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = customExpiry
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Sent to Client';
        update prop;
        Test.stopTest();

        Proposal__c updated = [SELECT Expiry_Date__c FROM Proposal__c WHERE Id = :prop.Id];
        System.assertEquals(customExpiry, updated.Expiry_Date__c,
            'Custom expiry date should not be overridden');
    }

    @isTest
    static void testAcceptedAdvancesDealToNegotiation() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Negotiation', updated.Deal_Stage__c,
            'Deal should move to Negotiation');
        System.assertEquals(70, updated.Probability__c,
            'Probability should be 70%');

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal accepted%'
        ];
        System.assertEquals(1, tasks.size(), 'Lease prep task should be created');
    }

    @isTest
    static void testRejectedCreatesRevisionTask() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Rejected';
        update prop;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal rejected%'
        ];
        System.assertEquals(1, tasks.size(), 'Revision task should be created');
    }

    @isTest
    static void testCounterProposalCreatesReviewTask() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Proposal_Status__c = 'Counter Proposal';
        update prop;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Client counter proposal%'
        ];
        System.assertEquals(1, tasks.size(), 'Counter proposal task should be created');
    }

    @isTest
    static void testNoChangeSameStatusNoAction() {
        Deal__c deal     = createDeal('Proposal Sent');
        Proposal__c prop = createProposal(deal.Id, 'Sent to Client');

        Test.startTest();
        prop.Counter_Offer_Notes__c = 'Some notes updated';
        update prop;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id];
        System.assertEquals(0, tasks.size(), 'No task when status unchanged');
    }
}
'@

Write-SF "force-app\main\default\classes\ProposalTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\ProposalExpirySchedulerTest.cls" @'
@isTest
private class ProposalExpirySchedulerTest {

    @isTest
    static void testExpiringProposalCreatesTask() {
        Deal__c deal = new Deal__c(
            Name          = 'Expiry Test Deal',
            Deal_Stage__c = 'Proposal Sent',
            Probability__c = 40
        );
        insert deal;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 90,
            Lease_Term_Months__c = 24,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = Date.today()
        );
        insert prop;

        Test.startTest();
        ProposalExpiryScheduler scheduler = new ProposalExpiryScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject, Priority FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal expires today%'
        ];
        System.assertEquals(1, tasks.size(), 'Expiry task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testAcceptedProposalNotAlerted() {
        Deal__c deal = new Deal__c(
            Name          = 'Accepted Deal',
            Deal_Stage__c = 'Negotiation',
            Probability__c = 70
        );
        insert deal;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Proposal_Status__c   = 'Accepted',
            Proposed_Rent__c     = 80,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = Date.today()
        );
        insert prop;

        Test.startTest();
        ProposalExpiryScheduler scheduler = new ProposalExpiryScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task WHERE WhatId = :deal.Id
            AND Subject LIKE 'Proposal expires today%'
        ];
        System.assertEquals(0, tasks.size(), 'No alert for accepted proposals');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Proposal Expiry',
            '0 0 9 * * ?',
            new ProposalExpiryScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Job should be scheduled');
    }
}
'@

Write-SF "force-app\main\default\classes\ProposalExpirySchedulerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Test classes written." -ForegroundColor Green

# =============================================================================
# DEPLOY - 4 phases
# =============================================================================
Write-Host ""
Write-Host "[6/7] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Proposal__c Sent_Date field..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\objects\Proposal__c\fields\Sent_Date__c.field-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "   Phase 2: Handler Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\ProposalExpiryScheduler.cls" `
    --source-dir "force-app\main\default\classes\ProposalExpiryScheduler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Trigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\ProposalTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\ProposalTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 4: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\ProposalTriggerHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\ProposalExpirySchedulerTest.cls" `
    --source-dir "force-app\main\default\classes\ProposalExpirySchedulerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

# =============================================================================
# [7/7] APPROVAL PROCESS SETUP INSTRUCTIONS
# Cannot be deployed via CLI - must be done in Setup UI
# =============================================================================
Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  PROPOSAL DEPLOYMENT COMPLETE"                       -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  DEPLOYED:" -ForegroundColor White
Write-Host "   - Proposal__c.Sent_Date__c field"
Write-Host "   - ProposalTriggerHandler.cls"
Write-Host "   - ProposalExpiryScheduler.cls"
Write-Host "   - ProposalTrigger.trigger"
Write-Host "   - Test classes"
Write-Host ""
Write-Host "  TRIGGER BEHAVIOUR:" -ForegroundColor White
Write-Host "   Status -> Sent to Client  : Sent_Date = today, Expiry = today+7"
Write-Host "   Status -> Accepted         : Deal -> Negotiation (70%), Task: prepare lease"
Write-Host "   Status -> Rejected         : Task: revise and resubmit"
Write-Host "   Status -> Counter Proposal : Task: review and respond"
Write-Host ""
Write-Host "  SCHEDULE EXPIRY CHECK (run in Developer Console):" -ForegroundColor Yellow
Write-Host "  System.schedule('Proposal Expiry Daily',"
Write-Host "    '0 0 9 * * ?', new ProposalExpiryScheduler());"
Write-Host ""
Write-Host "========================================================" -ForegroundColor Cyan
Write-Host "  APPROVAL PROCESS SETUP - DO THIS IN SALESFORCE UI"    -ForegroundColor Cyan
Write-Host "========================================================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  Cannot be deployed via CLI. Setup in Salesforce UI:"
Write-Host ""
Write-Host "  1. Setup -> search 'Approval Processes' -> Proposal"
Write-Host "     Click: Create New Approval Process -> Use Standard Setup Wizard"
Write-Host ""
Write-Host "  2. Step 1 - Enter Name and Description:"
Write-Host "     Process Name: Proposal Manager Approval"
Write-Host "     Unique Name:  Proposal_Manager_Approval"
Write-Host "     Click Next"
Write-Host ""
Write-Host "  3. Step 2 - Specify Entry Criteria:"
Write-Host "     Field: Proposal Status | Operator: equals | Value: Internal Review"
Write-Host "     Click Next"
Write-Host ""
Write-Host "  4. Step 3 - Specify Approver Field and Record Editability:"
Write-Host "     Approver: Automatically assign using specific approver"
Write-Host "     Select your Manager user"
Write-Host "     Record Editability: Admin only"
Write-Host "     Click Next"
Write-Host ""
Write-Host "  5. Step 4 - Select Notification Templates:"
Write-Host "     Use default templates or select custom ones"
Write-Host "     Click Next -> Save"
Write-Host ""
Write-Host "  6. Add Approval Steps:"
Write-Host "     Click 'New Approval Step'"
Write-Host "     Step Name: Manager Review"
Write-Host "     Assigned Approver: your manager user"
Write-Host "     Click Save"
Write-Host ""
Write-Host "  7. Add Final Approval Actions:"
Write-Host "     In Final Approval Actions section -> Add New Action -> Field Update"
Write-Host "     Field: Proposal Status | New Value: Sent to Client"
Write-Host "     Save"
Write-Host ""
Write-Host "  8. Add Final Rejection Actions:"
Write-Host "     In Final Rejection Actions -> Add New Action -> Field Update"
Write-Host "     Field: Proposal Status | New Value: Rejected"
Write-Host "     Save"
Write-Host ""
Write-Host "  9. Activate the Approval Process"
Write-Host "     Click Activate button at the top"
Write-Host ""
Write-Host "  HOW IT WORKS AFTER SETUP:"
Write-Host "   Broker sets Proposal Status = Internal Review"
Write-Host "   -> Approval Process triggers automatically"
Write-Host "   -> Manager gets email notification"
Write-Host "   -> Manager clicks Approve or Reject in email"
Write-Host "   -> On Approve: Status auto-updates to Sent to Client"
Write-Host "      -> ProposalTrigger fires: stamps Sent Date + sets Expiry"
Write-Host "   -> On Reject: Status auto-updates to Rejected"
Write-Host "      -> ProposalTrigger fires: Task created for broker to revise"
Write-Host ""
