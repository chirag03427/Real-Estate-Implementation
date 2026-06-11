# =============================================================================
# JLL x Rethink CRM - Step 5: Scheduled Apex (No Contact Alert)
# Runs daily at 8 AM, finds Leads with no activity for 7+ days,
# creates a follow-up Task for each broker.
#
# Run from VS Code terminal (inside your project folder):
#   powershell -ExecutionPolicy Bypass -File .\Deploy_Step5.ps1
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
Write-Host "  JLL x Rethink - Step 5: Scheduled Apex"    -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ""

# Detect org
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

# =============================================================================
# CLASS 1: LeadInactivityScheduler
# Implements Schedulable - this is the class you schedule to run at 8 AM daily
# It queries Leads inactive for 7+ days and creates Tasks for brokers
# =============================================================================
Write-Host ""
Write-Host "[1/3] Writing LeadInactivityScheduler.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\LeadInactivityScheduler.cls" @'
global class LeadInactivityScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        createFollowUpTasksForInactiveLeads();
    }

    private static void createFollowUpTasksForInactiveLeads() {
        Date cutoffDate = Date.today().addDays(-7);

        List<Lead> inactiveLeads = [
            SELECT Id, FirstName, LastName, OwnerId, Phone, Email,
                   Status, LastActivityDate
            FROM Lead
            WHERE IsConverted = false
            AND Status IN ('Open - Not Contacted', 'Working - Contacted')
            AND (
                LastActivityDate < :cutoffDate
                OR LastActivityDate = null
            )
        ];

        if (inactiveLeads.isEmpty()) {
            System.debug('LeadInactivityScheduler: No inactive leads found today.');
            return;
        }

        List<Task> tasksToCreate = new List<Task>();

        for (Lead lead : inactiveLeads) {
            Task t = new Task();
            t.Subject      = 'No contact in 7 days - follow up now: '
                           + lead.FirstName + ' ' + lead.LastName;
            t.WhoId        = lead.Id;
            t.OwnerId      = lead.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today();
            t.Description  = 'This lead has had no activity for 7 or more days. '
                           + 'Last Activity: '
                           + (lead.LastActivityDate != null
                                ? String.valueOf(lead.LastActivityDate)
                                : 'Never')
                           + '. Phone: '
                           + (lead.Phone != null ? lead.Phone : 'Not provided')
                           + '. Please follow up immediately.';
            t.CallType     = 'Outbound';
            tasksToCreate.add(t);
        }

        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
                System.debug('LeadInactivityScheduler: Created '
                    + tasksToCreate.size() + ' follow-up tasks.');
            } catch (DmlException e) {
                System.debug('LeadInactivityScheduler: Task insert failed: '
                    + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\LeadInactivityScheduler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# =============================================================================
# CLASS 2: LeadInactivitySchedulerTest
# Test class - required for deployment (75% code coverage rule)
# =============================================================================
Write-Host "[2/3] Writing LeadInactivitySchedulerTest.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\LeadInactivitySchedulerTest.cls" @'
@isTest
private class LeadInactivitySchedulerTest {

    @isTest
    static void testSchedulerCreatesTasksForInactiveLeads() {
        Lead activeLead = new Lead(
            FirstName = 'Active',
            LastName  = 'Lead',
            Company   = 'Test Corp',
            Status    = 'Open - Not Contacted'
        );
        insert activeLead;

        Lead inactiveLead = new Lead(
            FirstName = 'Inactive',
            LastName  = 'Lead',
            Company   = 'Old Corp',
            Status    = 'Open - Not Contacted',
            Phone     = '9876543210'
        );
        insert inactiveLead;

        Test.startTest();

        LeadInactivityScheduler scheduler = new LeadInactivityScheduler();
        scheduler.execute(null);

        Test.stopTest();

        List<Task> tasks = [
            SELECT Id, Subject, Priority, Status
            FROM Task
            WHERE Subject LIKE 'No contact in 7 days%'
        ];

        System.assert(tasks.size() >= 1, 'At least 1 follow-up task should be created');
        System.assertEquals('High', tasks[0].Priority, 'Priority must be High');
        System.assertEquals('Not Started', tasks[0].Status, 'Status must be Not Started');
    }

    @isTest
    static void testSchedulerNoInactiveLeads() {
        Test.startTest();
        LeadInactivityScheduler scheduler = new LeadInactivityScheduler();
        scheduler.execute(null);
        Test.stopTest();

        List<Task> tasks = [
            SELECT Id FROM Task
            WHERE Subject LIKE 'No contact in 7 days%'
        ];
        System.assertEquals(0, tasks.size(), 'No tasks when no inactive leads');
    }

    @isTest
    static void testSchedulerCanBeScheduled() {
        Test.startTest();
        String cronExp = '0 0 8 * * ?';
        String jobId = System.schedule(
            'Test Lead Inactivity Job',
            cronExp,
            new LeadInactivityScheduler()
        );
        Test.stopTest();

        System.assertNotEquals(null, jobId, 'Job ID should not be null after scheduling');
    }
}
'@

Write-SF "force-app\main\default\classes\LeadInactivitySchedulerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Files written." -ForegroundColor Green

# =============================================================================
# DEPLOY
# =============================================================================
Write-Host ""
Write-Host "[3/3] Deploying to org: $ORG..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\classes\LeadInactivityScheduler.cls" `
    --source-dir "force-app\main\default\classes\LeadInactivityScheduler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\LeadInactivitySchedulerTest.cls" `
    --source-dir "force-app\main\default\classes\LeadInactivitySchedulerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

if ($LASTEXITCODE -eq 0) {
    Write-Host ""
    Write-Host "====================================================" -ForegroundColor Green
    Write-Host "  DEPLOYED SUCCESSFULLY"                              -ForegroundColor Green
    Write-Host "====================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  NEXT STEP - Schedule the job to run at 8 AM daily:" -ForegroundColor Yellow
    Write-Host "  Go to Setup -> Apex Classes -> Schedule Apex"        -ForegroundColor Gray
    Write-Host "  Job Name:   Lead Inactivity Daily Check"             -ForegroundColor Gray
    Write-Host "  Class:      LeadInactivityScheduler"                 -ForegroundColor Gray
    Write-Host "  Frequency:  Daily"                                   -ForegroundColor Gray
    Write-Host "  Start Time: 8:00 AM"                                 -ForegroundColor Gray
    Write-Host ""
    Write-Host "  OR run this in Developer Console -> Execute Anonymous:" -ForegroundColor Yellow
    Write-Host "  System.schedule('Lead Inactivity Daily Check',"      -ForegroundColor Cyan
    Write-Host "    '0 0 8 * * ?', new LeadInactivityScheduler());"    -ForegroundColor Cyan
    Write-Host ""
}
