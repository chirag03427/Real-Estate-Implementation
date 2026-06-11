# =============================================================================
# JLL - Fix EventTriggerHandler
# Root cause: WhatId prefix check was unreliable for custom objects
# Fix: query Deal__c directly to verify WhatId is a valid Deal
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_EventTriggerFix.ps1
# =============================================================================

$ErrorActionPreference = "Stop"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-SF($path, $content) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($path, $content, $utf8NoBom)
}

Write-Host "Detecting org..." -ForegroundColor Yellow
try {
    $orgJson = sf org list --json 2>$null | ConvertFrom-Json
    $defaultOrg = $orgJson.result.nonScratchOrgs | Where-Object { $_.isDefaultUsername -eq $true } | Select-Object -First 1
    if (-not $defaultOrg) { $defaultOrg = $orgJson.result.nonScratchOrgs | Select-Object -First 1 }
    $ORG = if ($defaultOrg.alias) { $defaultOrg.alias } else { $defaultOrg.username }
} catch { $ORG = $null }
if (-not $ORG) { $ORG = Read-Host "Enter org alias" }
Write-Host "Org: $ORG" -ForegroundColor Green

New-Item -ItemType Directory -Force -Path "force-app\main\default\classes" | Out-Null
New-Item -ItemType Directory -Force -Path "force-app\main\default\triggers" | Out-Null

Write-Host "Writing fixed EventTriggerHandler..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\EventTriggerHandler.cls" @'
public class EventTriggerHandler {

    public static void onAfterInsertOrUpdate(
        List<Event> newEvents,
        Map<Id, Event> oldEventMap
    ) {
        checkCompletedMeetingsLinkedToDeals(newEvents, oldEventMap);
    }

    private static void checkCompletedMeetingsLinkedToDeals(
        List<Event> events,
        Map<Id, Event> oldEventMap
    ) {
        DateTime now = System.now();

        // Step 1: Collect WhatIds from past events
        // On insert: fire if EndDateTime is in the past
        // On update: fire only if EndDateTime changed
        Set<Id> whatIds = new Set<Id>();
        Map<Id, Event> whatIdToEvent = new Map<Id, Event>();

        for (Event ev : events) {
            if (ev.WhatId == null) continue;
            if (ev.EndDateTime == null) continue;
            if (ev.EndDateTime > now) continue;

            // On update: skip if EndDateTime did not change
            if (oldEventMap != null) {
                Event oldEv = oldEventMap.get(ev.Id);
                if (oldEv != null && oldEv.EndDateTime == ev.EndDateTime) continue;
            }

            whatIds.add(ev.WhatId);
            whatIdToEvent.put(ev.WhatId, ev);
        }

        if (whatIds.isEmpty()) return;

        // Step 2: Query Deal__c records matching the WhatIds
        // This correctly handles custom object ID prefix without hardcoding
        List<Deal__c> deals = new List<Deal__c>();
        try {
            deals = [
                SELECT Id, Name, Deal_Stage__c, OwnerId
                FROM Deal__c
                WHERE Id IN :whatIds
                AND Deal_Stage__c NOT IN (
                    'Closed Won',
                    'Closed Lost',
                    'Closed - On Hold',
                    'Closed - Duplicate'
                )
            ];
        } catch (Exception e) {
            System.debug('EventTriggerHandler: Deal query error: ' + e.getMessage());
            return;
        }

        if (deals.isEmpty()) {
            System.debug('EventTriggerHandler: No active deals found for these WhatIds.');
            return;
        }

        // Step 3: Create reminder Task for each matched Deal
        List<Task> tasksToCreate = new List<Task>();

        for (Deal__c deal : deals) {
            Event ev = whatIdToEvent.get(deal.Id);
            if (ev == null) continue;

            Task t = new Task();
            t.Subject      = 'Update the Deal stage for this client - ' + deal.Name;
            t.WhatId       = deal.Id;
            t.OwnerId      = deal.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(1);
            t.Description  =
                'A meeting linked to this Deal was just completed.\n' +
                'Current Deal Stage: ' + deal.Deal_Stage__c + '\n\n' +
                'Please update the Deal stage to reflect the meeting outcome.\n' +
                'You have 24 hours to update the stage before this reminder expires.';
            tasksToCreate.add(t);
        }

        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
                System.debug('EventTriggerHandler: Created ' + tasksToCreate.size()
                    + ' Deal stage reminder tasks.');
            } catch (DmlException e) {
                System.debug('EventTriggerHandler: Task insert error: ' + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\EventTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\triggers\EventTrigger.trigger" @'
trigger EventTrigger on Event (after insert, after update) {
    if (Trigger.isAfter) {
        Map<Id, Event> oldMap = Trigger.isUpdate ? Trigger.oldMap : null;
        EventTriggerHandler.onAfterInsertOrUpdate(Trigger.new, oldMap);
    }
}
'@

Write-SF "force-app\main\default\triggers\EventTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

Write-SF "force-app\main\default\classes\EventTriggerHandlerTest.cls" @'
@isTest
private class EventTriggerHandlerTest {

    @isTest
    static void testPastEventLinkedToDealCreatesTask() {
        Deal__c deal = new Deal__c(
            Name          = 'Event Test Deal',
            Deal_Stage__c = 'Tour Completed',
            Probability__c = 40
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject           = 'Site Visit',
            WhatId            = deal.Id,
            StartDateTime     = System.now().addHours(-2),
            EndDateTime       = System.now().addHours(-1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Subject, Priority, ActivityDate
            FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(1, tasks.size(), 'Reminder task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
        System.assertEquals(Date.today().addDays(1), tasks[0].ActivityDate, 'Due tomorrow');
    }

    @isTest
    static void testFutureEventCreatesNoTask() {
        Deal__c deal = new Deal__c(
            Name          = 'Future Event Deal',
            Deal_Stage__c = 'Property Matching',
            Probability__c = 20
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject           = 'Future Meeting',
            WhatId            = deal.Id,
            StartDateTime     = System.now().addDays(2),
            EndDateTime       = System.now().addDays(2).addHours(1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Update the Deal stage%'];
        System.assertEquals(0, tasks.size(), 'No task for future events');
    }

    @isTest
    static void testClosedDealDoesNotCreateTask() {
        Deal__c deal = new Deal__c(
            Name          = 'Closed Deal Event',
            Deal_Stage__c = 'Closed Won',
            Probability__c = 100
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject           = 'Final Meeting',
            WhatId            = deal.Id,
            StartDateTime     = System.now().addHours(-3),
            EndDateTime       = System.now().addHours(-2),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhatId = :deal.Id
                            AND Subject LIKE 'Update the Deal stage%'];
        System.assertEquals(0, tasks.size(), 'No task for closed deals');
    }

    @isTest
    static void testEventWithNoWhatIdDoesNotFail() {
        Test.startTest();
        Event ev = new Event(
            Subject           = 'Personal Meeting',
            StartDateTime     = System.now().addHours(-2),
            EndDateTime       = System.now().addHours(-1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();
        System.assert(true, 'Should not throw when WhatId is null');
    }
}
'@

Write-SF "force-app\main\default\classes\EventTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "Deploying..." -ForegroundColor Yellow

Write-Host "   Phase 1: EventTriggerHandler class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\EventTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\EventTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host "   Phase 2: EventTrigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\EventTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\EventTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host "   Phase 3: Test class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\EventTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\EventTriggerHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  EventTrigger fix deployed."                        -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  TO TEST NOW - run in Developer Console:" -ForegroundColor Yellow
Write-Host "  Event ev = [SELECT Id, WhatId, EndDateTime FROM Event"
Write-Host "              WHERE Subject = 'TEST - Site Visit - TechCorp' LIMIT 1];"
Write-Host "  ev.EndDateTime = System.now().addHours(-1);"
Write-Host "  update ev;"
Write-Host "  Then check Task list - reminder Task should appear."
Write-Host ""
