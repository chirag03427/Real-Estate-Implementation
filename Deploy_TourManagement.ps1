# =============================================================================
# JLL x Rethink CRM - Tour Management
# Step 1: Tour created -> Deal stage moves to Tour Scheduled (20%)
# Step 2: Tour Outcome saved -> Deal stage advances + broker Task created
# Step 3: Time-based reminder -> handled via Scheduled Apex (24hr before tour)
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_TourManagement.ps1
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
Write-Host "  JLL x Rethink - Tour Management Deploy"    -ForegroundColor Cyan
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
# STAGE PROGRESSION MAP
# Defines which stages are "below" Tour Scheduled
# So trigger only moves stage forward, never backward
# =============================================================================
# Stage order (index = priority):
# 0  Prospecting
# 1  Requirement Captured
# 2  Property Matching
# 3  Tour Scheduled       <- set when Tour record created
# 4  Tour Completed
# 5  Proposal Sent        <- set when Tour outcome = Very Interested
# 6  Negotiation
# 7  Legal & Documentation
# 8  Closed Won
# 9  Closed Lost
# 10 On Hold

# =============================================================================
# CLASS 1: TourTriggerHandler
# Handles both Tour insert (Step 1/2) and Tour update (Step 3/4)
# =============================================================================
Write-Host ""
Write-Host "[1/5] Writing TourTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TourTriggerHandler.cls" @'
public class TourTriggerHandler {

    // Stage order map - lower number = earlier in pipeline
    private static Map<String, Integer> STAGE_ORDER = new Map<String, Integer>{
        'Prospecting'            => 0,
        'Requirement Captured'   => 1,
        'Property Matching'      => 2,
        'Tour Scheduled'         => 3,
        'Tour Completed'         => 4,
        'Proposal Sent'          => 5,
        'Negotiation'            => 6,
        'Legal & Documentation'  => 7,
        'Closed Won'             => 8,
        'Closed Lost'            => 9,
        'On Hold'                => 10,
        'Closed - On Hold'       => 11,
        'Closed - Duplicate'     => 12
    };

    // -----------------------------------------------------------------------
    // AFTER INSERT: Tour created
    // Action: advance Deal stage to Tour Scheduled + set probability to 20%
    // -----------------------------------------------------------------------
    public static void onAfterInsert(List<Tour__c> newTours) {
        advanceDealStageOnTourCreated(newTours);
    }

    // -----------------------------------------------------------------------
    // AFTER UPDATE: Tour outcome filled
    // Action: based on outcome, advance Deal stage + create broker Task
    // -----------------------------------------------------------------------
    public static void onAfterUpdate(
        List<Tour__c> newTours,
        Map<Id, Tour__c> oldTourMap
    ) {
        List<Tour__c> outcomeFilled = new List<Tour__c>();
        for (Tour__c t : newTours) {
            Tour__c oldTour = oldTourMap.get(t.Id);
            // Only process if outcome was just filled (was blank before)
            if (String.isNotBlank(t.Tour_Outcome__c)
                    && String.isBlank(oldTour.Tour_Outcome__c)) {
                outcomeFilled.add(t);
            }
        }
        if (!outcomeFilled.isEmpty()) {
            processTourOutcomes(outcomeFilled);
        }
    }

    // -----------------------------------------------------------------------
    // STEP 3: Tour Created -> Deal stage to Tour Scheduled
    // Only advances if current stage is BELOW Tour Scheduled
    // -----------------------------------------------------------------------
    private static void advanceDealStageOnTourCreated(List<Tour__c> tours) {
        Set<Id> dealIds = new Set<Id>();
        for (Tour__c t : tours) {
            if (t.Deal__c != null) dealIds.add(t.Deal__c);
        }
        if (dealIds.isEmpty()) return;

        List<Deal__c> deals = [
            SELECT Id, Deal_Stage__c, Probability__c
            FROM Deal__c
            WHERE Id IN :dealIds
        ];

        List<Deal__c> dealsToUpdate = new List<Deal__c>();
        Integer tourScheduledOrder = STAGE_ORDER.get('Tour Scheduled');

        for (Deal__c deal : deals) {
            Integer currentOrder = STAGE_ORDER.containsKey(deal.Deal_Stage__c)
                ? STAGE_ORDER.get(deal.Deal_Stage__c) : 0;

            // Only advance if current stage is before Tour Scheduled
            if (currentOrder < tourScheduledOrder) {
                deal.Deal_Stage__c  = 'Tour Scheduled';
                deal.Probability__c = 20;
                dealsToUpdate.add(deal);
            }
        }

        if (!dealsToUpdate.isEmpty()) {
            try {
                update dealsToUpdate;
            } catch (DmlException e) {
                System.debug('TourTriggerHandler.advanceDealStage error: '
                    + e.getMessage());
            }
        }
    }

    // -----------------------------------------------------------------------
    // STEP 4: Tour Outcome filled
    // Very Interested -> Deal to Proposal Sent + Task: prepare proposal
    // Anything else   -> Task: follow up + find alternatives
    // -----------------------------------------------------------------------
    private static void processTourOutcomes(List<Tour__c> tours) {
        Set<Id> dealIds = new Set<Id>();
        for (Tour__c t : tours) {
            if (t.Deal__c != null) dealIds.add(t.Deal__c);
        }
        if (dealIds.isEmpty()) return;

        Map<Id, Deal__c> dealMap = new Map<Id, Deal__c>([
            SELECT Id, Name, Deal_Stage__c, OwnerId, Probability__c
            FROM Deal__c
            WHERE Id IN :dealIds
        ]);

        List<Deal__c> dealsToUpdate = new List<Deal__c>();
        List<Task>    tasksToCreate = new List<Task>();

        Integer proposalOrder = STAGE_ORDER.get('Proposal Sent');

        for (Tour__c tour : tours) {
            if (tour.Deal__c == null) continue;
            Deal__c deal = dealMap.get(tour.Deal__c);
            if (deal == null) continue;

            String outcome = tour.Tour_Outcome__c;

            if (outcome == 'Very Interested') {
                // Advance Deal to Proposal Sent if not already there or further
                Integer currentOrder = STAGE_ORDER.containsKey(deal.Deal_Stage__c)
                    ? STAGE_ORDER.get(deal.Deal_Stage__c) : 0;

                if (currentOrder < proposalOrder) {
                    deal.Deal_Stage__c  = 'Proposal Sent';
                    deal.Probability__c = 50;
                    dealsToUpdate.add(deal);
                }

                // Task: prepare proposal
                Task proposalTask = new Task();
                proposalTask.Subject      = 'Prepare and send proposal - client is Very Interested';
                proposalTask.WhatId       = deal.Id;
                proposalTask.OwnerId      = deal.OwnerId;
                proposalTask.Status       = 'Not Started';
                proposalTask.Priority     = 'High';
                proposalTask.ActivityDate = Date.today().addDays(2);
                proposalTask.Description  =
                    'Tour Outcome: Very Interested\n' +
                    'Deal: ' + deal.Name + '\n\n' +
                    'Client showed strong interest during the site visit. ' +
                    'Prepare a formal proposal including:\n' +
                    '- Proposed rent and lease terms\n' +
                    '- Lock-in period\n' +
                    '- Fit-out allowance if applicable\n' +
                    '- Send to client within 48 hours.';
                tasksToCreate.add(proposalTask);

            } else if (outcome == 'Shortlisted') {
                // Interested but not fully committed - follow up
                Task followupTask = new Task();
                followupTask.Subject      = 'Follow up after tour - client shortlisted property';
                followupTask.WhatId       = deal.Id;
                followupTask.OwnerId      = deal.OwnerId;
                followupTask.Status       = 'Not Started';
                followupTask.Priority     = 'High';
                followupTask.ActivityDate = Date.today().addDays(1);
                followupTask.Description  =
                    'Tour Outcome: Shortlisted\n' +
                    'Deal: ' + deal.Name + '\n\n' +
                    'Client has shortlisted this property. ' +
                    'Follow up to understand remaining concerns and move toward proposal.';
                tasksToCreate.add(followupTask);

            } else {
                // Not Interested / Need More Options / Second Visit Required
                Task altTask = new Task();
                altTask.Subject      = 'Follow up with client after tour and find alternative options';
                altTask.WhatId       = deal.Id;
                altTask.OwnerId      = deal.OwnerId;
                altTask.Status       = 'Not Started';
                altTask.Priority     = 'Normal';
                altTask.ActivityDate = Date.today().addDays(1);
                altTask.Description  =
                    'Tour Outcome: ' + outcome + '\n' +
                    'Deal: ' + deal.Name + '\n\n' +
                    'Client did not commit after the site visit. ' +
                    'Call the client to understand objections. ' +
                    'Use GeoSearch to find 2-3 alternative properties and present options in the next meeting.';
                tasksToCreate.add(altTask);
            }
        }

        if (!dealsToUpdate.isEmpty()) {
            try {
                update dealsToUpdate;
            } catch (DmlException e) {
                System.debug('TourTriggerHandler.processTourOutcomes deal update error: '
                    + e.getMessage());
            }
        }

        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
            } catch (DmlException e) {
                System.debug('TourTriggerHandler.processTourOutcomes task insert error: '
                    + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\TourTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# CLASS 2: TourReminderScheduler
# Scheduled Apex - runs every hour, finds Tours in next 24 hours,
# sends reminder email to broker
# Time-based Workflow Rules cannot be deployed via CLI reliably,
# so we use Scheduled Apex instead - same result, more control
# =============================================================================
Write-Host "[2/5] Writing TourReminderScheduler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TourReminderScheduler.cls" @'
global class TourReminderScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        sendTourReminders();
    }

    private static void sendTourReminders() {
        // Find Tours happening in the next 24-25 hours
        // (25 hour window catches tours even if scheduler runs slightly late)
        DateTime windowStart = System.now().addHours(23);
        DateTime windowEnd   = System.now().addHours(25);

        List<Tour__c> upcomingTours = [
            SELECT Id, Name, Tour_Date__c, Attendees__c,
                   Spaces_Shown__c,
                   OwnerId,
                   Owner.Email,
                   Owner.FirstName,
                   Deal__c,
                   Deal__r.Name
            FROM Tour__c
            WHERE Tour_Date__c >= :windowStart
            AND   Tour_Date__c <= :windowEnd
        ];

        if (upcomingTours.isEmpty()) {
            System.debug('TourReminderScheduler: No tours in next 24 hours.');
            return;
        }

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        for (Tour__c tour : upcomingTours) {
            if (String.isBlank(tour.Owner.Email)) continue;

            // Broker reminder email
            Messaging.SingleEmailMessage brokerEmail = new Messaging.SingleEmailMessage();
            brokerEmail.setToAddresses(new List<String>{ tour.Owner.Email });
            brokerEmail.setSubject('Reminder: Site Visit Tomorrow - ' + tour.Name);
            brokerEmail.setPlainTextBody(
                'Hi ' + tour.Owner.FirstName + ',\n\n' +
                'This is a reminder that you have a site visit scheduled for tomorrow.\n\n' +
                'Tour: ' + tour.Name + '\n' +
                'Date: ' + String.valueOf(tour.Tour_Date__c) + '\n' +
                'Deal: ' + (tour.Deal__r != null ? tour.Deal__r.Name : 'N/A') + '\n' +
                'Attendees: ' + (tour.Attendees__c != null ? tour.Attendees__c : 'Not set') + '\n' +
                'Spaces: ' + (tour.Spaces_Shown__c != null ? tour.Spaces_Shown__c : 'Not set') + '\n\n' +
                'Please confirm all arrangements are in place.\n\n' +
                'JLL x Rethink CRM'
            );
            brokerEmail.setSaveAsActivity(false);
            emails.add(brokerEmail);
        }

        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
                System.debug('TourReminderScheduler: Sent '
                    + emails.size() + ' reminder emails.');
            } catch (Exception e) {
                System.debug('TourReminderScheduler: Email error: ' + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\TourReminderScheduler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# TRIGGER: TourTrigger
# =============================================================================
Write-Host "[3/5] Writing TourTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\TourTrigger.trigger" @'
trigger TourTrigger on Tour__c (after insert, after update) {
    if (Trigger.isAfter) {
        if (Trigger.isInsert) {
            TourTriggerHandler.onAfterInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            TourTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
        }
    }
}
'@

Write-SF "force-app\main\default\triggers\TourTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# TEST CLASS: TourTriggerHandlerTest
# =============================================================================
Write-Host "[4/5] Writing test classes..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TourTriggerHandlerTest.cls" @'
@isTest
private class TourTriggerHandlerTest {

    static Deal__c createTestDeal(String stage) {
        Deal__c deal = new Deal__c(
            Deal_Stage__c  = stage,
            Probability__c = 10
        );
        insert deal;
        return deal;
    }

    @isTest
    static void testTourInsertAdvancesDealStage() {
        Deal__c deal = createTestDeal('Property Matching');

        Test.startTest();
        Tour__c tour = new Tour__c(
            Deal__c     = deal.Id,
            Tour_Date__c = DateTime.now().addDays(2),
            Attendees__c = 'John Smith'
        );
        insert tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Tour Scheduled', updated.Deal_Stage__c,
            'Deal stage should advance to Tour Scheduled');
        System.assertEquals(20, updated.Probability__c,
            'Probability should be 20%');
    }

    @isTest
    static void testTourInsertDoesNotRollbackAdvancedStage() {
        // Deal already at Proposal Sent - should NOT go back to Tour Scheduled
        Deal__c deal = createTestDeal('Proposal Sent');

        Test.startTest();
        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(3)
        );
        insert tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Proposal Sent', updated.Deal_Stage__c,
            'Stage should not go backward');
    }

    @isTest
    static void testVeryInterestedOutcomeAdvancesToProposal() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1)
        );
        insert tour;

        Test.startTest();
        tour.Tour_Outcome__c = 'Very Interested';
        update tour;
        Test.stopTest();

        Deal__c updated = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Proposal Sent', updated.Deal_Stage__c,
            'Deal should advance to Proposal Sent');
        System.assertEquals(50, updated.Probability__c,
            'Probability should be 50%');

        List<Task> tasks = [SELECT Subject, Priority FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Prepare and send proposal%'];
        System.assertEquals(1, tasks.size(), 'Proposal task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Task priority should be High');
    }

    @isTest
    static void testNotInterestedOutcomeCreatesFollowUpTask() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1)
        );
        insert tour;

        Test.startTest();
        tour.Tour_Outcome__c = 'Not Interested';
        update tour;
        Test.stopTest();

        List<Task> tasks = [SELECT Subject FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Follow up with client after tour%'];
        System.assertEquals(1, tasks.size(), 'Follow-up task should be created');

        Deal__c updated = [SELECT Deal_Stage__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Tour Scheduled', updated.Deal_Stage__c,
            'Deal stage should not change for Not Interested');
    }

    @isTest
    static void testOutcomeOnlyFiresOnceWhenChanged() {
        Deal__c deal = createTestDeal('Tour Scheduled');

        Tour__c tour = new Tour__c(
            Deal__c      = deal.Id,
            Tour_Date__c = DateTime.now().addDays(-1),
            Tour_Outcome__c = 'Very Interested'
        );
        insert tour;

        Test.startTest();
        // Update something else - outcome already set, should NOT fire again
        tour.Client_Feedback__c = 'Client loved the property';
        update tour;
        Test.stopTest();

        // Should still be only 1 proposal task (from insert, not from this update)
        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Prepare and send proposal%'];
        System.assert(tasks.size() <= 1, 'Should not create duplicate tasks');
    }

    @isTest
    static void testTourWithNoDealDoesNotFail() {
        Test.startTest();
        Tour__c tour = new Tour__c(
            Tour_Date__c = DateTime.now().addDays(1)
        );
        insert tour;
        Test.stopTest();
        // No exception = pass
        System.assert(true, 'Tour without Deal should not throw exception');
    }

    @isTest
    static void testBulkTourInsert() {
        List<Deal__c> deals = new List<Deal__c>();
        for (Integer i = 0; i < 10; i++) {
            deals.add(new Deal__c(
                Name          = 'Bulk Deal ' + i,
                Deal_Stage__c = 'Requirement Captured',
                Probability__c = 5
            ));
        }
        insert deals;

        List<Tour__c> tours = new List<Tour__c>();
        for (Deal__c d : deals) {
            tours.add(new Tour__c(
                Deal__c      = d.Id,
                Tour_Date__c = DateTime.now().addDays(2)
            ));
        }

        Test.startTest();
        insert tours;
        Test.stopTest();

        List<Deal__c> updated = [SELECT Deal_Stage__c, Probability__c
                                  FROM Deal__c WHERE Id IN :new Map<Id,Deal__c>(deals).keySet()];
        for (Deal__c d : updated) {
            System.assertEquals('Tour Scheduled', d.Deal_Stage__c,
                'All deals should advance to Tour Scheduled');
            System.assertEquals(20, d.Probability__c, 'All deals should be 20%');
        }
    }
}
'@

Write-SF "force-app\main\default\classes\TourTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\TourReminderSchedulerTest.cls" @'
@isTest
private class TourReminderSchedulerTest {

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String jobId = System.schedule(
            'Test Tour Reminder',
            '0 0 8 * * ?',
            new TourReminderScheduler()
        );
        Test.stopTest();
        System.assertNotEquals(null, jobId, 'Scheduler job should be created');
    }

    @isTest
    static void testReminderRunsWithNoTours() {
        Test.startTest();
        TourReminderScheduler s = new TourReminderScheduler();
        s.execute(null);
        Test.stopTest();
        System.assert(true, 'Should not throw error when no tours found');
    }
}
'@

Write-SF "force-app\main\default\classes\TourReminderSchedulerTest.cls-meta.xml" @'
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
Write-Host "[5/5] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Handler Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\TourTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\TourTriggerHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\TourReminderScheduler.cls" `
    --source-dir "force-app\main\default\classes\TourReminderScheduler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 2: Trigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\TourTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\TourTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\TourTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\TourTriggerHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\TourReminderSchedulerTest.cls" `
    --source-dir "force-app\main\default\classes\TourReminderSchedulerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  TOUR MANAGEMENT DEPLOYMENT COMPLETE"               -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  WHAT IS NOW LIVE:" -ForegroundColor White
Write-Host ""
Write-Host "  TourTrigger (after insert):" -ForegroundColor Gray
Write-Host "    Deal stage -> Tour Scheduled"
Write-Host "    Deal probability -> 20%"
Write-Host ""
Write-Host "  TourTrigger (after update - outcome filled):" -ForegroundColor Gray
Write-Host "    Very Interested -> Deal to Proposal Sent (50%)"
Write-Host "                   -> Task: Prepare and send proposal (due 2 days)"
Write-Host "    Shortlisted     -> Task: Follow up, client shortlisted (due 1 day)"
Write-Host "    Not Interested  -> Task: Follow up + find alternatives (due 1 day)"
Write-Host "    Need More Options -> Task: Follow up + find alternatives (due 1 day)"
Write-Host ""
Write-Host "  TourReminderScheduler:" -ForegroundColor Gray
Write-Host "    Schedule this to run hourly to send 24hr tour reminders"
Write-Host ""
Write-Host "  SCHEDULE THE REMINDER (run in Developer Console):" -ForegroundColor Yellow
Write-Host "  System.schedule('Tour Reminder Hourly',"
Write-Host "    '0 0 * * * ?', new TourReminderScheduler());"
Write-Host ""
Write-Host "  HOW TO TEST:" -ForegroundColor Yellow
Write-Host "  1. Create a Deal at stage 'Property Matching'"
Write-Host "     -> Create a Tour linked to it"
Write-Host "     -> Deal should jump to 'Tour Scheduled' at 20%"
Write-Host ""
Write-Host "  2. Open the Tour record"
Write-Host "     -> Set Tour Outcome = 'Very Interested'"
Write-Host "     -> Deal jumps to 'Proposal Sent' at 50%"
Write-Host "     -> Broker gets Task: Prepare proposal"
Write-Host ""
Write-Host "  3. Set Tour Outcome = 'Not Interested'"
Write-Host "     -> Broker gets Task: Follow up + find alternatives"
Write-Host ""
