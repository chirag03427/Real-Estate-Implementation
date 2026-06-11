# =============================================================================
# JLL x Rethink CRM - Availability Auto-Match
# When a new Availability record is created with Status = Available Now,
# system matches it against all open Space_Requirement__c records and
# creates a Task for the broker for each match found.
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_AvailabilityMatch.ps1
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
Write-Host "  JLL x Rethink - Availability Auto-Match"   -ForegroundColor Cyan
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
# CLASS: AvailabilityMatchHandler
#
# Logic flow:
# 1. New Availability__c created with Status = "Available Now"
# 2. Fetch linked Space__c (area, rent, property type, location)
# 3. Query all open Space_Requirement__c records
# 4. For each requirement, check:
#    - Area: space.Area_sqft__c between req.Min_Size__c and req.Max_Size__c
#    - Rent: space.Asking_Rent__c within req.Budget_Max__c per sqft
#    - Property Type: matches if requirement has one set
#    - Location: loose match on Preferred_Micromarket__c contains city substring
# 5. For each match: create Task for the Lead owner (broker)
#    Task says exactly which client + which property matched
# =============================================================================
Write-Host ""
Write-Host "[1/4] Writing AvailabilityMatchHandler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\AvailabilityMatchHandler.cls" @'
public class AvailabilityMatchHandler {

    public static void onAfterInsert(List<Availability__c> newAvailabilities) {
        matchAvailabilitiesToRequirements(newAvailabilities);
    }

    private static void matchAvailabilitiesToRequirements(
        List<Availability__c> availabilities
    ) {
        // Step 1: Only process records with Status = Available Now
        List<Id> spaceIds = new List<Id>();
        Map<Id, Availability__c> spaceIdToAvailability = new Map<Id, Availability__c>();

        for (Availability__c av : availabilities) {
            if (av.Availability_Status__c == 'Available Now'
                    && av.Space__c != null) {
                spaceIds.add(av.Space__c);
                spaceIdToAvailability.put(av.Space__c, av);
            }
        }

        if (spaceIds.isEmpty()) return;

        // Step 2: Fetch Space + Property details for matching
        List<Space__c> spaces = [
            SELECT Id, Name, Area_sqft__c, Asking_Rent__c, Space_Status__c,
                   Floor__c,
                   Property__c,
                   Property__r.Name,
                   Property__r.Property_Type__c,
                   Property__r.GPS_Location__Latitude__s,
                   Property__r.GPS_Location__Longitude__s
            FROM Space__c
            WHERE Id IN :spaceIds
        ];

        if (spaces.isEmpty()) return;

        // Step 3: Fetch all open Space Requirements
        List<Space_Requirement__c> requirements = [
            SELECT Id, Name,
                   Min_Size__c, Max_Size__c,
                   Budget_Min__c, Budget_Max__c,
                   Preferred_Micromarket__c,
                   Property_Type__c,
                   Occupancy_Date__c,
                   Lead__c,
                   Lead__r.FirstName,
                   Lead__r.LastName,
                   Lead__r.OwnerId,
                   OwnerId
            FROM Space_Requirement__c
            WHERE Lead__c != null
        ];

        if (requirements.isEmpty()) {
            System.debug('AvailabilityMatchHandler: No open requirements found.');
            return;
        }

        // Step 4: Match each space against each requirement
        List<Task> tasksToCreate = new List<Task>();

        for (Space__c space : spaces) {
            Availability__c avail = spaceIdToAvailability.get(space.Id);

            for (Space_Requirement__c req : requirements) {

                // CHECK 1: Area match
                // Space area must be within client min-max range
                if (req.Min_Size__c != null && space.Area_sqft__c != null
                        && space.Area_sqft__c < req.Min_Size__c) continue;

                if (req.Max_Size__c != null && space.Area_sqft__c != null
                        && space.Area_sqft__c > req.Max_Size__c) continue;

                // CHECK 2: Budget match
                // Asking rent per sqft must be within client max budget per sqft
                // Budget_Max__c on requirement = total monthly budget
                // We compare: space.Asking_Rent__c * space.Area_sqft__c <= req.Budget_Max__c
                if (req.Budget_Max__c != null
                        && space.Asking_Rent__c != null
                        && space.Area_sqft__c != null) {
                    Decimal totalMonthlyRent = space.Asking_Rent__c * space.Area_sqft__c;
                    if (totalMonthlyRent > req.Budget_Max__c) continue;
                }

                // CHECK 3: Property Type match
                // Only check if requirement has a type set
                if (String.isNotBlank(req.Property_Type__c)
                        && String.isNotBlank(space.Property__r.Property_Type__c)) {
                    if (space.Property__r.Property_Type__c != req.Property_Type__c) continue;
                }

                // CHECK 4: Location match (loose - substring match)
                // If requirement has a preferred micromarket, check if property
                // name or location contains that text
                if (String.isNotBlank(req.Preferred_Micromarket__c)
                        && String.isNotBlank(space.Property__r.Name)) {
                    String reqLocation = req.Preferred_Micromarket__c.toLowerCase();
                    String propName    = space.Property__r.Name.toLowerCase();
                    if (!propName.contains(reqLocation)
                            && !reqLocation.contains(propName)) {
                        // Location does not match - skip
                        // Note: loose match - if broker leaves location blank, skip check
                        continue;
                    }
                }

                // MATCH FOUND - build broker notification Task
                String clientName = '';
                Id taskOwner = req.OwnerId; // default to requirement owner

                if (req.Lead__r != null) {
                    clientName = req.Lead__r.FirstName + ' ' + req.Lead__r.LastName;
                    taskOwner  = req.Lead__r.OwnerId; // assign to lead owner (broker)
                }

                Task t = new Task();
                t.Subject = 'New property matches your client requirement - review and present';
                t.OwnerId = taskOwner;

                // Link Task to the Lead so it appears in Lead activity
                if (req.Lead__c != null) {
                    t.WhoId = req.Lead__c;
                }

                // Link Task to the Space record via WhatId
                t.WhatId       = space.Id;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'MATCH FOUND\n\n' +
                    'Client: ' + clientName + '\n' +
                    'Requirement: ' + req.Name + '\n' +
                    'Client Budget: Rs ' + (req.Budget_Max__c != null
                        ? String.valueOf(req.Budget_Max__c) : 'Not set') + '/month\n' +
                    'Client Area: ' + (req.Min_Size__c != null
                        ? String.valueOf(req.Min_Size__c) : '0')
                        + ' to ' + (req.Max_Size__c != null
                        ? String.valueOf(req.Max_Size__c) : 'open') + ' sqft\n' +
                    'Client Location: ' + (req.Preferred_Micromarket__c != null
                        ? req.Preferred_Micromarket__c : 'Any') + '\n\n' +
                    'Matched Property: ' + space.Property__r.Name + '\n' +
                    'Space: ' + space.Name +
                        ' | Floor ' + (space.Floor__c != null
                            ? String.valueOf(Integer.valueOf(space.Floor__c)) : 'N/A') + '\n' +
                    'Area: ' + (space.Area_sqft__c != null
                        ? String.valueOf(space.Area_sqft__c) : 'N/A') + ' sqft\n' +
                    'Asking Rent: Rs ' + (space.Asking_Rent__c != null
                        ? String.valueOf(space.Asking_Rent__c) : 'N/A') + ' per sqft\n' +
                    'Total Monthly Rent: Rs ' + (space.Asking_Rent__c != null
                            && space.Area_sqft__c != null
                        ? String.valueOf(space.Asking_Rent__c * space.Area_sqft__c) : 'N/A') + '\n\n' +
                    'Action: Contact the client, arrange a site visit, and present this option.';

                tasksToCreate.add(t);
            }
        }

        if (tasksToCreate.isEmpty()) {
            System.debug('AvailabilityMatchHandler: No matches found.');
            return;
        }

        // Step 5: Insert all Tasks in one DML (bulkified)
        try {
            insert tasksToCreate;
            System.debug('AvailabilityMatchHandler: Created '
                + tasksToCreate.size() + ' match notification tasks.');
        } catch (DmlException e) {
            System.debug('AvailabilityMatchHandler: Task insert error: '
                + e.getMessage());
        }
    }
}
'@

Write-SF "force-app\main\default\classes\AvailabilityMatchHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# TRIGGER: AvailabilityTrigger
# Fires after insert on Availability__c
# =============================================================================
Write-Host "[2/4] Writing AvailabilityTrigger.trigger..." -ForegroundColor Yellow

Write-SF "force-app\main\default\triggers\AvailabilityTrigger.trigger" @'
trigger AvailabilityTrigger on Availability__c (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        AvailabilityMatchHandler.onAfterInsert(Trigger.new);
    }
}
'@

Write-SF "force-app\main\default\triggers\AvailabilityTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# =============================================================================
# TEST CLASS: AvailabilityMatchHandlerTest
# =============================================================================
Write-Host "[3/4] Writing test class..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\AvailabilityMatchHandlerTest.cls" @'
@isTest
private class AvailabilityMatchHandlerTest {

    @isTest
    static void testMatchCreatesTask() {
        // Setup: Property + Space
        Account landlord = new Account(Name = 'Test Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Cyber Hub Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Floor 3 Unit A',
            Property__c      = prop.Id,
            Floor__c         = 3,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        // Setup: Lead + Space Requirement that matches the space above
        Lead lead = new Lead(
            FirstName = 'Raj',
            LastName  = 'Kumar',
            Company   = 'TechCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c      = 2000,
            Max_Size__c      = 5000,
            Budget_Max__c    = 300000,
            Property_Type__c = 'Grade A Office',
            Lead__c          = lead.Id
        );
        insert req;

        // Act: create Availability - this fires the trigger
        Test.startTest();
        Availability__c av = new Availability__c(
            Space__c                = space.Id,
            Availability_Status__c  = 'Available Now',
            Asking_Price__c         = 80,
            Available_From__c       = Date.today()
        );
        insert av;
        Test.stopTest();

        // Assert: Task created for the broker
        List<Task> tasks = [
            SELECT Id, Subject, Priority, Description, OwnerId
            FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];

        System.assertEquals(1, tasks.size(), '1 match task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
        System.assert(
            tasks[0].Description.contains('Cyber Hub Tower'),
            'Description should contain property name'
        );
        System.assert(
            tasks[0].Description.contains('Raj Kumar'),
            'Description should contain client name'
        );
    }

    @isTest
    static void testNoMatchWhenAreaTooLarge() {
        Account landlord = new Account(Name = 'Small Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Small Office',
            Property_Type__c = 'Grade B Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Floor 1',
            Property__c      = prop.Id,
            Area_sqft__c     = 500,
            Asking_Rent__c   = 50,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Lead lead = new Lead(
            FirstName = 'Big',
            LastName  = 'Client',
            Company   = 'BigCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        // Requirement wants 5000+ sqft - space only has 500
        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c  = 5000,
            Max_Size__c  = 20000,
            Budget_Max__c = 2000000,
            Lead__c      = lead.Id
        );
        insert req;

        Test.startTest();
        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available Now',
            Available_From__c      = Date.today()
        );
        insert av;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(0, tasks.size(), 'No match - space too small');
    }

    @isTest
    static void testNoTaskWhenStatusNotAvailableNow() {
        Account landlord = new Account(Name = 'Future Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Future Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Name             = 'Future Floor',
            Property__c      = prop.Id,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Lead lead = new Lead(
            FirstName = 'Future',
            LastName  = 'Client',
            Company   = 'FutureCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c   = 1000,
            Max_Size__c   = 5000,
            Budget_Max__c = 500000,
            Lead__c       = lead.Id
        );
        insert req;

        Test.startTest();
        // Status is "Available From Date" - should NOT trigger match
        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available From Date',
            Available_From__c      = Date.today().addMonths(3)
        );
        insert av;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(0, tasks.size(), 'No task when status is not Available Now');
    }

    @isTest
    static void testBulkAvailabilitiesInsert() {
        Account landlord = new Account(Name = 'Bulk Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Bulk Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        List<Space__c> spaces = new List<Space__c>();
        for (Integer i = 0; i < 5; i++) {
            spaces.add(new Space__c(
                Name             = 'Floor ' + i,
                Property__c      = prop.Id,
                Area_sqft__c     = 3000,
                Asking_Rent__c   = 80,
                Space_Status__c  = 'Vacant'
            ));
        }
        insert spaces;

        Lead lead = new Lead(
            FirstName = 'Bulk',
            LastName  = 'Client',
            Company   = 'BulkCorp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Space_Requirement__c req = new Space_Requirement__c(
            Min_Size__c   = 1000,
            Max_Size__c   = 5000,
            Budget_Max__c = 500000,
            Lead__c       = lead.Id
        );
        insert req;

        List<Availability__c> avails = new List<Availability__c>();
        for (Space__c sp : spaces) {
            avails.add(new Availability__c(
                Space__c               = sp.Id,
                Availability_Status__c = 'Available Now',
                Available_From__c      = Date.today()
            ));
        }

        Test.startTest();
        insert avails;
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject = 'New property matches your client requirement - review and present'
        ];
        System.assertEquals(5, tasks.size(), '5 tasks for 5 matching spaces');
    }
}
'@

Write-SF "force-app\main\default\classes\AvailabilityMatchHandlerTest.cls-meta.xml" @'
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
Write-Host "[4/4] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Phase 1: Handler Class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\AvailabilityMatchHandler.cls" `
    --source-dir "force-app\main\default\classes\AvailabilityMatchHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 2: Trigger..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers\AvailabilityTrigger.trigger" `
    --source-dir "force-app\main\default\triggers\AvailabilityTrigger.trigger-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "   Phase 3: Test Class..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\AvailabilityMatchHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\AvailabilityMatchHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  AVAILABILITY AUTO-MATCH DEPLOYMENT COMPLETE"       -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  HOW IT WORKS:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  1. Landlord agent creates a new Availability__c record"
Write-Host "     with Status = 'Available Now'"
Write-Host ""
Write-Host "  2. Trigger fires automatically"
Write-Host "     Fetches: Space area, rent, property type"
Write-Host ""
Write-Host "  3. System checks ALL open Space_Requirement__c records"
Write-Host "     Matching criteria:"
Write-Host "     - Area: between client Min_Size and Max_Size"
Write-Host "     - Budget: total rent (rent x area) within client Budget_Max"
Write-Host "     - Property Type: matches if client has set one"
Write-Host "     - Location: loose text match on Preferred_Micromarket"
Write-Host ""
Write-Host "  4. For each match: broker gets a High Priority Task"
Write-Host "     Subject: 'New property matches your client requirement'"
Write-Host "     Due: Tomorrow"
Write-Host "     Description: Full match details - client name, property name,"
Write-Host "     area, rent, total monthly cost"
Write-Host ""
Write-Host "  HOW TO TEST:" -ForegroundColor Yellow
Write-Host "   1. Create a Space_Requirement__c linked to a Lead"
Write-Host "      (set Min_Size, Max_Size, Budget_Max, Property_Type)"
Write-Host "   2. Create an Availability__c record linked to a matching Space"
Write-Host "      Set Status = 'Available Now'"
Write-Host "   3. Check broker's Task list - match notification should appear"
Write-Host ""
