# =============================================================================
# JLL - Fix TourTriggerHandler
# Adds debug logging + null safety + ensures Task creates even without Deal
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_TourTriggerFix.ps1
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

Write-SF "force-app\main\default\classes\TourTriggerHandler.cls" @'
public class TourTriggerHandler {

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

    // AFTER INSERT: advance Deal to Tour Scheduled
    public static void onAfterInsert(List<Tour__c> newTours) {
        System.debug('TourTriggerHandler.onAfterInsert: ' + newTours.size() + ' tours');
        advanceDealOnTourCreated(newTours);
    }

    // AFTER UPDATE: process outcome when it is newly filled
    public static void onAfterUpdate(
        List<Tour__c> newTours,
        Map<Id, Tour__c> oldTourMap
    ) {
        List<Tour__c> outcomeFilled = new List<Tour__c>();
        for (Tour__c t : newTours) {
            Tour__c old = oldTourMap.get(t.Id);
            Boolean outcomeJustSet = String.isNotBlank(t.Tour_Outcome__c)
                && String.isBlank(old.Tour_Outcome__c);
            System.debug('TourTriggerHandler: Tour ' + t.Id
                + ' | old outcome: ' + old.Tour_Outcome__c
                + ' | new outcome: ' + t.Tour_Outcome__c
                + ' | justSet: ' + outcomeJustSet);
            if (outcomeJustSet) {
                outcomeFilled.add(t);
            }
        }
        System.debug('TourTriggerHandler: ' + outcomeFilled.size() + ' tours with new outcome');
        if (!outcomeFilled.isEmpty()) {
            processTourOutcomes(outcomeFilled);
        }
    }

    private static void advanceDealOnTourCreated(List<Tour__c> tours) {
        Set<Id> dealIds = new Set<Id>();
        for (Tour__c t : tours) {
            if (t.Deal__c != null) dealIds.add(t.Deal__c);
        }
        if (dealIds.isEmpty()) {
            System.debug('TourTriggerHandler.advanceDeal: No Deal IDs found on tours.');
            return;
        }

        List<Deal__c> deals = [
            SELECT Id, Deal_Stage__c, Probability__c
            FROM Deal__c WHERE Id IN :dealIds
        ];

        List<Deal__c> toUpdate = new List<Deal__c>();
        Integer tourScheduledOrder = STAGE_ORDER.get('Tour Scheduled');

        for (Deal__c deal : deals) {
            Integer current = STAGE_ORDER.containsKey(deal.Deal_Stage__c)
                ? STAGE_ORDER.get(deal.Deal_Stage__c) : 0;
            if (current < tourScheduledOrder) {
                deal.Deal_Stage__c  = 'Tour Scheduled';
                deal.Probability__c = 20;
                toUpdate.add(deal);
            }
        }

        if (!toUpdate.isEmpty()) {
            try {
                update toUpdate;
                System.debug('TourTriggerHandler: Advanced ' + toUpdate.size() + ' deals to Tour Scheduled');
            } catch (DmlException e) {
                System.debug('TourTriggerHandler.advanceDeal error: ' + e.getMessage());
            }
        }
    }

    private static void processTourOutcomes(List<Tour__c> tours) {
        // Collect Deal IDs - also handle Tours with no Deal
        Set<Id> dealIds = new Set<Id>();
        for (Tour__c t : tours) {
            if (t.Deal__c != null) dealIds.add(t.Deal__c);
        }

        // Fetch deals if any
        Map<Id, Deal__c> dealMap = new Map<Id, Deal__c>();
        if (!dealIds.isEmpty()) {
            for (Deal__c d : [
                SELECT Id, Name, Deal_Stage__c, OwnerId, Probability__c
                FROM Deal__c WHERE Id IN :dealIds
            ]) {
                dealMap.put(d.Id, d);
            }
        }

        List<Deal__c> dealsToUpdate = new List<Deal__c>();
        List<Task>    tasksToCreate = new List<Task>();
        Integer proposalOrder = STAGE_ORDER.get('Proposal Sent');

        for (Tour__c tour : tours) {
            String outcome  = tour.Tour_Outcome__c;
            Deal__c deal    = (tour.Deal__c != null) ? dealMap.get(tour.Deal__c) : null;
            Id taskOwner    = (deal != null) ? deal.OwnerId : tour.OwnerId;
            Id taskWhatId   = (deal != null) ? deal.Id : null;
            String dealName = (deal != null) ? deal.Name : 'No Deal linked';

            System.debug('TourTriggerHandler.processTourOutcomes: Tour=' + tour.Id
                + ' | Outcome=' + outcome + ' | Deal=' + dealName);

            if (outcome == 'Very Interested') {
                // Advance Deal stage if not already at Proposal or beyond
                if (deal != null) {
                    Integer currentOrder = STAGE_ORDER.containsKey(deal.Deal_Stage__c)
                        ? STAGE_ORDER.get(deal.Deal_Stage__c) : 0;
                    if (currentOrder < proposalOrder) {
                        deal.Deal_Stage__c  = 'Proposal Sent';
                        deal.Probability__c = 50;
                        dealsToUpdate.add(deal);
                    }
                }

                Task t = new Task();
                t.Subject      = 'Prepare and send proposal - client is Very Interested';
                t.WhatId       = taskWhatId;
                t.OwnerId      = taskOwner;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(2);
                t.Description  =
                    'Tour Outcome: Very Interested\n' +
                    'Deal: ' + dealName + '\n\n' +
                    'Client showed strong interest during the site visit.\n' +
                    'Prepare a formal proposal including:\n' +
                    '- Proposed rent and lease terms\n' +
                    '- Lock-in period\n' +
                    '- Send to client within 48 hours.';
                tasksToCreate.add(t);

            } else if (outcome == 'Shortlisted') {
                Task t = new Task();
                t.Subject      = 'Follow up after tour - client shortlisted property';
                t.WhatId       = taskWhatId;
                t.OwnerId      = taskOwner;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'Tour Outcome: Shortlisted\n' +
                    'Deal: ' + dealName + '\n\n' +
                    'Client shortlisted this property. Follow up to move toward proposal.';
                tasksToCreate.add(t);

            } else {
                // Not Interested / Need More Options / Second Visit Required
                Task t = new Task();
                t.Subject      = 'Follow up with client after tour and find alternative options';
                t.WhatId       = taskWhatId;
                t.OwnerId      = taskOwner;
                t.Status       = 'Not Started';
                t.Priority     = 'Normal';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'Tour Outcome: ' + outcome + '\n' +
                    'Deal: ' + dealName + '\n\n' +
                    'Client did not commit after the site visit.\n' +
                    'Call the client to understand objections.\n' +
                    'Use GeoSearch to find 2-3 alternative properties.';
                tasksToCreate.add(t);
            }
        }

        if (!dealsToUpdate.isEmpty()) {
            try {
                update dealsToUpdate;
                System.debug('TourTriggerHandler: Updated ' + dealsToUpdate.size() + ' deals');
            } catch (DmlException e) {
                System.debug('TourTriggerHandler deal update error: ' + e.getMessage());
            }
        }

        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
                System.debug('TourTriggerHandler: Created ' + tasksToCreate.size() + ' tasks');
            } catch (DmlException e) {
                System.debug('TourTriggerHandler task insert error: ' + e.getMessage());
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

Write-Host "Deploying..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\classes\TourTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\TourTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

sf project deploy start `
    --source-dir "force-app\main\default\triggers\TourTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\TourTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  TourTrigger fix deployed."                         -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  TO TEST:" -ForegroundColor Yellow
Write-Host "  1. Open any Tour record linked to a Deal"
Write-Host "  2. Set Tour Outcome = Very Interested -> Save"
Write-Host "  3. Check Task list - 'Prepare and send proposal' task appears"
Write-Host "  4. Check Deal - stage advances to Proposal Sent (50%)"
Write-Host ""
Write-Host "  IF STILL NO TASK - check debug log:"
Write-Host "  Setup -> Developer Console -> Debug -> Open Execute Anonymous"
Write-Host "  Run: Tour__c t = [SELECT Id,Tour_Outcome__c,Deal__c FROM Tour__c LIMIT 1];"
Write-Host "  System.debug(t);"
Write-Host "  Confirm Deal__c field is filled on the Tour record"
Write-Host ""
