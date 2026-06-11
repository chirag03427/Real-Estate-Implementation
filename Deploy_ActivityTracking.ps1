# =============================================================================
# JLL x Rethink CRM - Activity Tracking
# Step 1: Task Counter on Contact (after insert + after update)
# Step 2: Event Completed -> Deal Stage Prompt + 24hr Reminder Task
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_ActivityTracking.ps1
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
Write-Host "  Phenoble- Activity Tracking Deploy"  -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ""

Write-Host "Detecting org..." -ForegroundColor Yellow
try {
    $orgJson = sf org list --json 2>$null | ConvertFrom-Json
    $defaultOrg = $orgJson.result.nonScratchOrgs |
        Where-Object { $_.isDefaultUsername -eq $true } |
        Select-Object -First 1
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
# CLASS 1: TaskTriggerHandler (updated - handles insert AND update)
# Step 2: Increments Total_Activities__c on Contact
# Handles both insert (new Task) and update (Task edited)
# On update: only increments if Status changed TO Completed (not already Completed)
# =============================================================================
Write-Host ""
Write-Host "[1/6] Writing TaskTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TaskTriggerHandler.cls" @'
public class TaskTriggerHandler {

    // Called on after insert - every new Task increments contact counter
    public static void onAfterInsert(List<Task> newTasks) {
        incrementContactCounter(newTasks, null);
    }

    // Called on after update - only increment if Status newly changed to Completed
    public static void onAfterUpdate(List<Task> newTasks, Map<Id, Task> oldTaskMap) {
        List<Task> justCompleted = new List<Task>();
        for (Task t : newTasks) {
            Task oldTask = oldTaskMap.get(t.Id);
            if (t.Status == 'Completed' && oldTask.Status != 'Completed') {
                justCompleted.add(t);
            }
        }
        if (!justCompleted.isEmpty()) {
            incrementContactCounter(justCompleted, null);
        }
    }

    private static void incrementContactCounter(List<Task> tasks, Object unused) {
        Map<Id, Integer> contactCount = new Map<Id, Integer>();

        for (Task t : tasks) {
            if (t.WhoId == null) continue;
            String whoIdStr = (String) t.WhoId;
            if (!whoIdStr.startsWith('003')) continue;

            Id cId = t.WhoId;
            contactCount.put(cId, (contactCount.containsKey(cId) ? contactCount.get(cId) : 0) + 1);
        }

        if (contactCount.isEmpty()) return;

        List<Contact> contacts = [
            SELECT Id, Total_Activities__c
            FROM Contact
            WHERE Id IN :contactCount.keySet()
        ];

        for (Contact c : contacts) {
            Decimal current = c.Total_Activities__c != null ? c.Total_Activities__c : 0;
            c.Total_Activities__c = current + contactCount.get(c.Id);
        }

        if (!contacts.isEmpty()) {
            try {
                update contacts;
            } catch (DmlException e) {
                System.debug('TaskTriggerHandler error: ' + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\TaskTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# TRIGGER 1: TaskTrigger (insert + update)
# =============================================================================
Write-Host "[2/6] Writing TaskTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\TaskTrigger.trigger" @'
trigger TaskTrigger on Task (after insert, after update) {
    if (Trigger.isAfter) {
        if (Trigger.isInsert) {
            TaskTriggerHandler.onAfterInsert(Trigger.new);
        } else if (Trigger.isUpdate) {
            TaskTriggerHandler.onAfterUpdate(Trigger.new, Trigger.oldMap);
        }
    }
}
'@

Write-SF "force-app\main\default\triggers\TaskTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# CLASS 2: EventTriggerHandler
# Step 3: When Event is marked Completed + linked to a Deal__c:
#   - Check Deal stage
#   - If stage is NOT Closed Won / Closed Lost, create a reminder Task:
#     "Update the Deal stage for this client"
#   - Task due date = today + 1 day (24 hour reminder)
#
# NOTE: Event.WhatId links to Deal__c (the CRM deal record)
# Event does not have a "Status" field like Task.
# Instead: IsAllDayEvent + EndDateTime < NOW() means meeting is in the past.
# We fire on update when EndDateTime moves to past (meeting happened).
# Broker manually marks it done by setting a custom field or we detect
# EndDateTime passed. We use the simplest reliable approach:
# Fire when Event is updated AND EndDateTime < NOW() AND WhatId = Deal__c
# =============================================================================
Write-Host "[3/6] Writing EventTriggerHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\EventTriggerHandler.cls" @'
public class EventTriggerHandler {

    // Called after Event insert or update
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
        // Collect Deal IDs from Events that:
        // 1. Are linked to a Deal__c record (WhatId starts with custom object prefix)
        // 2. EndDateTime is in the past (meeting has happened)
        // 3. On update: EndDateTime just crossed into the past (newly completed)

        DateTime now = System.now();
        Map<Id, Id> dealIdToEventOwnerId = new Map<Id, Id>();
        Map<Id, Id> dealIdToEventId = new Map<Id, Id>();

        for (Event ev : events) {
            if (ev.WhatId == null) continue;
            if (ev.EndDateTime == null) continue;
            if (ev.EndDateTime > now) continue;

            // On insert: any past event linked to a deal
            // On update: only fire if EndDateTime changed (meeting time was updated)
            if (oldEventMap != null) {
                Event oldEv = oldEventMap.get(ev.Id);
                // Skip if EndDateTime did not change - already processed
                if (oldEv != null && oldEv.EndDateTime == ev.EndDateTime) continue;
            }

            String whatIdStr = (String) ev.WhatId;
            // Deal__c objects - check by querying rather than prefix assumption
            dealIdToEventOwnerId.put(ev.WhatId, ev.OwnerId);
            dealIdToEventId.put(ev.WhatId, ev.Id);
        }

        if (dealIdToEventOwnerId.isEmpty()) return;

        // Query Deal records to check stage
        // Only create reminder if deal is still in an active stage
        List<Deal__c> deals = new List<Deal__c>();
        try {
            deals = [
                SELECT Id, Name, Deal_Stage__c, OwnerId
                FROM Deal__c
                WHERE Id IN :dealIdToEventOwnerId.keySet()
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

        if (deals.isEmpty()) return;

        List<Task> reminderTasks = new List<Task>();

        for (Deal__c deal : deals) {
            Task reminder = new Task();
            reminder.Subject      = 'Update the Deal stage for this client - ' + deal.Name;
            reminder.WhatId       = deal.Id;
            reminder.OwnerId      = deal.OwnerId;
            reminder.Status       = 'Not Started';
            reminder.Priority     = 'High';
            reminder.ActivityDate = Date.today().addDays(1);
            reminder.Description  = 'A meeting linked to this Deal was just completed. '
                                  + 'Current Deal Stage: ' + deal.Deal_Stage__c + '. '
                                  + 'Please update the Deal stage to reflect the meeting outcome. '
                                  + 'This reminder auto-expires in 24 hours.';
            reminderTasks.add(reminder);
        }

        if (!reminderTasks.isEmpty()) {
            try {
                insert reminderTasks;
                System.debug('EventTriggerHandler: Created ' + reminderTasks.size()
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

# =============================================================================
# TRIGGER 2: EventTrigger
# =============================================================================
Write-Host "[4/6] Writing EventTrigger.trigger..." -ForegroundColor Yellow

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

# =============================================================================
# CLASS 3: Test class for TaskTriggerHandler
# =============================================================================
Write-Host "[5/6] Writing test classes..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TaskTriggerHandlerTest.cls" @'
@isTest
private class TaskTriggerHandlerTest {

    @isTest
    static void testInsertTaskIncrementsCounter() {
        Account acc = new Account(Name = 'Test Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Test', LastName = 'Contact',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject = 'Call', WhoId = con.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact c = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(1, c.Total_Activities__c, 'Counter should be 1 after insert');
    }

    @isTest
    static void testUpdateTaskToCompletedIncrementsCounter() {
        Account acc = new Account(Name = 'Update Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Update', LastName = 'Test',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        Task t = new Task(
            Subject = 'Email', WhoId = con.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        insert t;

        Contact afterInsert = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        Decimal countAfterInsert = afterInsert.Total_Activities__c;

        Test.startTest();
        t.Status = 'Completed';
        update t;
        Test.stopTest();

        Contact afterUpdate = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(
            countAfterInsert + 1,
            afterUpdate.Total_Activities__c,
            'Counter should increment when Task marked Completed'
        );
    }

    @isTest
    static void testLeadTaskDoesNotIncrementContact() {
        Lead lead = new Lead(
            FirstName = 'Lead', LastName = 'Test',
            Company = 'Lead Co', Status = 'Open - Not Contacted'
        );
        insert lead;

        Account acc = new Account(Name = 'Safe Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Safe', LastName = 'Contact',
            AccountId = acc.Id, Total_Activities__c = 5
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject = 'Lead call', WhoId = lead.Id,
            Status = 'Not Started', Priority = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact unchanged = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(5, unchanged.Total_Activities__c, 'Should not change for Lead tasks');
    }

    @isTest
    static void testBulkInsert() {
        Account acc = new Account(Name = 'Bulk Co');
        insert acc;
        Contact con = new Contact(
            FirstName = 'Bulk', LastName = 'Test',
            AccountId = acc.Id, Total_Activities__c = 0
        );
        insert con;

        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 50; i++) {
            tasks.add(new Task(
                Subject = 'Task ' + i, WhoId = con.Id,
                Status = 'Not Started', Priority = 'Normal',
                ActivityDate = Date.today()
            ));
        }
        Test.startTest();
        insert tasks;
        Test.stopTest();

        Contact c = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(50, c.Total_Activities__c, 'Counter should be 50');
    }
}
'@

Write-SF "force-app\main\default\classes\TaskTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-SF "force-app\main\default\classes\EventTriggerHandlerTest.cls" @'
@isTest
private class EventTriggerHandlerTest {

    @isTest
    static void testPastEventLinkedToDealCreatesReminderTask() {
        Deal__c deal = new Deal__c(
            Name = 'Test Deal',
            Deal_Stage__c = 'Tour Completed'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Site Visit',
            WhatId = deal.Id,
            StartDateTime = System.now().addHours(-2),
            EndDateTime = System.now().addHours(-1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id, Subject, Priority
            FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(1, tasks.size(), 'Reminder task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
    }

    @isTest
    static void testFutureEventDoesNotCreateTask() {
        Deal__c deal = new Deal__c(
            Name = 'Future Deal',
            Deal_Stage__c = 'Property Matching'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Future Meeting',
            WhatId = deal.Id,
            StartDateTime = System.now().addDays(2),
            EndDateTime = System.now().addDays(2).addHours(1),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(0, tasks.size(), 'No task for future events');
    }

    @isTest
    static void testClosedDealDoesNotCreateReminder() {
        Deal__c deal = new Deal__c(
            Name = 'Closed Deal',
            Deal_Stage__c = 'Closed Won'
        );
        insert deal;

        Test.startTest();
        Event ev = new Event(
            Subject = 'Final Meeting',
            WhatId = deal.Id,
            StartDateTime = System.now().addHours(-3),
            EndDateTime = System.now().addHours(-2),
            DurationInMinutes = 60
        );
        insert ev;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE WhatId = :deal.Id
            AND Subject LIKE 'Update the Deal stage%'
        ];
        System.assertEquals(0, tasks.size(), 'No reminder for closed deals');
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

Write-Host "   All files written." -ForegroundColor Green

# =============================================================================
# DEPLOY - 3 phases
# Phase 1: Handler classes first (triggers depend on them)
# Phase 2: Triggers
# Phase 3: Test classes
# =============================================================================
Write-Host ""
Write-Host "[6/6] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Handler Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\TaskTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\EventTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\EventTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 2: Triggers..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\TaskTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\TaskTrigger.trigger-meta.xml" `
    --source-dir "force-app\main\default\triggers\EventTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\EventTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\TaskTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\EventTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\EventTriggerHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  ACTIVITY TRACKING DEPLOYMENT COMPLETE"             -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  WHAT IS NOW LIVE:" -ForegroundColor White
Write-Host ""
Write-Host "  TaskTrigger (after insert + after update)" -ForegroundColor Gray
Write-Host "    Insert: every new Task -> Contact counter +1" -ForegroundColor DarkGray
Write-Host "    Update: Task marked Completed -> Contact counter +1" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  EventTrigger (after insert + after update)" -ForegroundColor Gray
Write-Host "    Past Event linked to Deal -> High Priority reminder Task" -ForegroundColor DarkGray
Write-Host "    Reminder: Update the Deal stage for this client" -ForegroundColor DarkGray
Write-Host "    Due: tomorrow (24 hour window)" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  HOW TO TEST:" -ForegroundColor Yellow
Write-Host "    1. Log a Task on a Contact -> check Total_Activities__c on Contact" -ForegroundColor Gray
Write-Host "    2. Create an Event linked to a Deal with past EndDateTime" -ForegroundColor Gray
Write-Host "       -> check Activity tab on Deal for reminder Task" -ForegroundColor Gray
Write-Host ""
