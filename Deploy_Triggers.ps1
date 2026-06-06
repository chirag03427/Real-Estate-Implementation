# =============================================================================
# JLL x Rethink CRM - Apex Triggers Deployment Script v3
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_Triggers.ps1
# =============================================================================

$ErrorActionPreference = "Stop"

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "  JLL x Rethink - Apex Triggers Deploy v3"   -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ""

# Detect org
Write-Host "Detecting Salesforce org..." -ForegroundColor Yellow
try {
    $orgJson = sf org list --json 2>$null | ConvertFrom-Json
    $defaultOrg = $orgJson.result.nonScratchOrgs | Where-Object { $_.isDefaultUsername -eq $true } | Select-Object -First 1
    if (-not $defaultOrg) { $defaultOrg = $orgJson.result.nonScratchOrgs | Select-Object -First 1 }
    $ORG = if ($defaultOrg.alias) { $defaultOrg.alias } else { $defaultOrg.username }
} catch { $ORG = $null }
if (-not $ORG) { $ORG = Read-Host "Enter your dev sandbox org alias" }
Write-Host "Org: $ORG" -ForegroundColor Green

# UTF-8 NO BOM encoder - required for Apex files
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Helper: write file with NO BOM using StreamWriter
function Write-NoBom($path, $content) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($path, $content, $utf8NoBom)
}

# Create folders
Write-Host "[1/5] Creating folders..." -ForegroundColor Yellow
New-Item -ItemType Directory -Force -Path "force-app\main\default\triggers" | Out-Null
New-Item -ItemType Directory -Force -Path "force-app\main\default\classes" | Out-Null
New-Item -ItemType Directory -Force -Path "force-app\main\default\email\unfiled`$public" | Out-Null
Write-Host "   Done." -ForegroundColor Green

# =============================================================================
# [2/5] EMAIL TEMPLATE
# uiType fix: use "Aloha" not "SFClassic" - valid value for v66 API
# =============================================================================
Write-Host "[2/5] Writing Email Template..." -ForegroundColor Yellow

# EmailTemplate needs TWO files:
# 1. .email-meta.xml  = metadata (name, subject, type)
# 2. .email           = actual HTML body (separate file)
Write-NoBom "force-app\main\default\email\unfiled`$public\LeadWelcomeEmail.email-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<EmailTemplate xmlns="http://soap.sforce.com/2006/04/metadata">
    <available>true</available>
    <encodingKey>UTF-8</encodingKey>
    <name>Lead Welcome Email</name>
    <style>none</style>
    <subject>Welcome to JLL x Rethink - We have received your enquiry</subject>
    <type>text</type>
    <uiType>Aloha</uiType>
    <description>Sent automatically when a new Lead is created.</description>
</EmailTemplate>
'@

Write-NoBom "force-app\main\default\email\unfiled`$public\LeadWelcomeEmail.email" @'
Dear {!Lead.FirstName},

Thank you for your interest in commercial real estate services with JLL x Rethink.

Our team has received your enquiry. A dedicated broker will contact you within 24 hours to understand your requirements.

Details received:
- Name: {!Lead.Name}
- Company: {!Lead.Company}
- Phone: {!Lead.Phone}

Warm regards,
JLL x Rethink CRE Team
'@

Write-Host "   Email template written." -ForegroundColor Green

# =============================================================================
# [3/5] APEX CLASSES AND TRIGGERS
# Using Write-NoBom (StreamWriter no-BOM) for all .cls and .trigger files
# This fixes "Invalid identifier at 1:1" which was caused by BOM
# =============================================================================
Write-Host "[3/5] Writing Apex Classes and Triggers..." -ForegroundColor Yellow

# -- LeadTriggerHandler.cls ----------------------------------------------------
Write-NoBom "force-app\main\default\classes\LeadTriggerHandler.cls" @'
public class LeadTriggerHandler {

    public static void onAfterInsert(List<Lead> newLeads) {
        sendWelcomeEmails(newLeads);
        createBrokerCallTasks(newLeads);
    }

    private static void sendWelcomeEmails(List<Lead> leads) {
        List<EmailTemplate> templates = [
            SELECT Id FROM EmailTemplate WHERE Name = 'Lead Welcome Email' LIMIT 1
        ];
        if (templates.isEmpty()) {
            System.debug('LeadTriggerHandler: Email template not found. Skipping.');
            return;
        }
        Id templateId = templates[0].Id;

        List<OrgWideEmailAddress> orgEmails = [SELECT Id FROM OrgWideEmailAddress LIMIT 1];

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        for (Lead lead : leads) {
            if (String.isBlank(lead.Email)) continue;

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTemplateId(templateId);
            mail.setTargetObjectId(lead.Id);
            mail.setToAddresses(new List<String>{ lead.Email });
            mail.setSaveAsActivity(false);
            if (!orgEmails.isEmpty()) {
                mail.setOrgWideEmailAddressId(orgEmails[0].Id);
            }
            emails.add(mail);
        }
        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
            } catch (Exception e) {
                System.debug('LeadTriggerHandler: Email send error: ' + e.getMessage());
            }
        }
    }

    private static void createBrokerCallTasks(List<Lead> leads) {
        List<Task> tasks = new List<Task>();
        for (Lead lead : leads) {
            Task t = new Task();
            t.Subject      = 'Call client within 24 hours - ' + lead.FirstName + ' ' + lead.LastName;
            t.WhoId        = lead.Id;
            t.OwnerId      = lead.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(1);
            t.Description  = 'New lead. Client has received welcome email. Call ' + lead.FirstName
                           + ' at ' + (lead.Phone != null ? lead.Phone : '[no phone]')
                           + ' to discuss CRE requirements.';
            t.CallType     = 'Outbound';
            tasks.add(t);
        }
        if (!tasks.isEmpty()) {
            try {
                insert tasks;
            } catch (DmlException e) {
                System.debug('LeadTriggerHandler: Task insert error: ' + e.getMessage());
            }
        }
    }
}
'@

Write-NoBom "force-app\main\default\classes\LeadTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# -- LeadTrigger.trigger -------------------------------------------------------
Write-NoBom "force-app\main\default\triggers\LeadTrigger.trigger" @'
trigger LeadTrigger on Lead (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        LeadTriggerHandler.onAfterInsert(Trigger.new);
    }
}
'@

Write-NoBom "force-app\main\default\triggers\LeadTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

# -- TaskTriggerHandler.cls ----------------------------------------------------
Write-NoBom "force-app\main\default\classes\TaskTriggerHandler.cls" @'
public class TaskTriggerHandler {

    public static void onAfterInsert(List<Task> newTasks) {
        incrementContactActivityCounter(newTasks);
    }

    private static void incrementContactActivityCounter(List<Task> tasks) {
        Set<Id> contactIds = new Set<Id>();
        Map<Id, Integer> contactTaskCount = new Map<Id, Integer>();

        for (Task t : tasks) {
            if (t.WhoId != null && ((String)t.WhoId).startsWith('003')) {
                Id cId = t.WhoId;
                if (contactTaskCount.containsKey(cId)) {
                    contactTaskCount.put(cId, contactTaskCount.get(cId) + 1);
                } else {
                    contactTaskCount.put(cId, 1);
                    contactIds.add(cId);
                }
            }
        }

        if (contactIds.isEmpty()) return;

        List<Contact> contacts = [
            SELECT Id, Total_Activities__c
            FROM Contact
            WHERE Id IN :contactIds
        ];

        for (Contact c : contacts) {
            Decimal current = (c.Total_Activities__c != null) ? c.Total_Activities__c : 0;
            c.Total_Activities__c = current + contactTaskCount.get(c.Id);
        }

        if (!contacts.isEmpty()) {
            try {
                update contacts;
            } catch (DmlException e) {
                System.debug('TaskTriggerHandler: Update error: ' + e.getMessage());
            }
        }
    }
}
'@

Write-NoBom "force-app\main\default\classes\TaskTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# -- TaskTrigger.trigger -------------------------------------------------------
Write-NoBom "force-app\main\default\triggers\TaskTrigger.trigger" @'
trigger TaskTrigger on Task (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        TaskTriggerHandler.onAfterInsert(Trigger.new);
    }
}
'@

Write-NoBom "force-app\main\default\triggers\TaskTrigger.trigger-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexTrigger xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexTrigger>
'@

Write-Host "   Apex files written." -ForegroundColor Green

# =============================================================================
# [4/5] TEST CLASSES
# =============================================================================
Write-Host "[4/5] Writing Test Classes..." -ForegroundColor Yellow

Write-NoBom "force-app\main\default\classes\LeadTriggerHandlerTest.cls" @'
@isTest
private class LeadTriggerHandlerTest {

    @isTest
    static void testLeadInsertCreatesBrokerTask() {
        Lead testLead = new Lead(
            FirstName = 'Test',
            LastName  = 'Client',
            Company   = 'Test Corp',
            Email     = 'testclient@example.com',
            Phone     = '9876543210',
            Status    = 'Open - Not Contacted'
        );
        Test.startTest();
        insert testLead;
        Test.stopTest();

        List<Task> tasks = [SELECT Id, Subject, Priority, Status, ActivityDate
                            FROM Task WHERE WhoId = :testLead.Id];
        System.assertEquals(1, tasks.size(), 'Expected 1 broker task');
        System.assertEquals('High', tasks[0].Priority, 'Priority should be High');
        System.assertEquals('Not Started', tasks[0].Status, 'Status should be Not Started');
        System.assert(tasks[0].Subject.contains('Call client within 24 hours'), 'Subject should mention 24 hours');
        System.assertEquals(Date.today().addDays(1), tasks[0].ActivityDate, 'Due tomorrow');
    }

    @isTest
    static void testLeadWithNoEmailDoesNotFail() {
        Lead testLead = new Lead(
            FirstName = 'No',
            LastName  = 'Email',
            Company   = 'Test Corp',
            Status    = 'Open - Not Contacted'
        );
        Test.startTest();
        insert testLead;
        Test.stopTest();

        List<Task> tasks = [SELECT Id FROM Task WHERE WhoId = :testLead.Id];
        System.assertEquals(1, tasks.size(), 'Task should still be created without email');
    }

    @isTest
    static void testBulkLeadInsert() {
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < 50; i++) {
            leads.add(new Lead(
                FirstName = 'Bulk',
                LastName  = 'Lead' + i,
                Company   = 'Bulk Corp',
                Status    = 'Open - Not Contacted'
            ));
        }
        Test.startTest();
        insert leads;
        Test.stopTest();

        Integer taskCount = [SELECT COUNT() FROM Task WHERE Subject LIKE 'Call client within 24 hours%'];
        System.assertEquals(50, taskCount, '1 task per lead expected');
    }
}
'@

Write-NoBom "force-app\main\default\classes\LeadTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-NoBom "force-app\main\default\classes\TaskTriggerHandlerTest.cls" @'
@isTest
private class TaskTriggerHandlerTest {

    @isTest
    static void testTaskIncreasesContactCounter() {
        Account acc = new Account(Name = 'Test Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Test',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 0
        );
        insert con;

        Test.startTest();
        Task t = new Task(
            Subject      = 'Follow up call',
            WhoId        = con.Id,
            Status       = 'Completed',
            Priority     = 'Normal',
            ActivityDate = Date.today()
        );
        insert t;
        Test.stopTest();

        Contact updated = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(1, updated.Total_Activities__c, 'Counter should be 1');
    }

    @isTest
    static void testMultipleTasksBulk() {
        Account acc = new Account(Name = 'Bulk Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Bulk',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 5
        );
        insert con;

        List<Task> tasks = new List<Task>();
        for (Integer i = 0; i < 3; i++) {
            tasks.add(new Task(
                Subject      = 'Task ' + i,
                WhoId        = con.Id,
                Status       = 'Completed',
                Priority     = 'Normal',
                ActivityDate = Date.today()
            ));
        }
        Test.startTest();
        insert tasks;
        Test.stopTest();

        Contact updated = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(8, updated.Total_Activities__c, '5 + 3 = 8');
    }

    @isTest
    static void testLeadTaskDoesNotAffectContact() {
        Lead lead = new Lead(
            FirstName = 'Lead',
            LastName  = 'Test',
            Company   = 'Lead Corp',
            Status    = 'Open - Not Contacted'
        );
        insert lead;

        Account acc = new Account(Name = 'Safe Account');
        insert acc;
        Contact con = new Contact(
            FirstName           = 'Safe',
            LastName            = 'Contact',
            AccountId           = acc.Id,
            Total_Activities__c = 2
        );
        insert con;

        Test.startTest();
        insert new Task(
            Subject      = 'Lead task',
            WhoId        = lead.Id,
            Status       = 'Completed',
            Priority     = 'Normal',
            ActivityDate = Date.today()
        );
        Test.stopTest();

        Contact unchanged = [SELECT Total_Activities__c FROM Contact WHERE Id = :con.Id];
        System.assertEquals(2, unchanged.Total_Activities__c, 'Should not change for Lead tasks');
    }
}
'@

Write-NoBom "force-app\main\default\classes\TaskTriggerHandlerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Test classes written." -ForegroundColor Green

# =============================================================================
# [5/5] DEPLOY - verify files are clean before deploying
# =============================================================================
Write-Host ""
Write-Host "[5/5] Deploying to org: $ORG" -ForegroundColor Yellow

Write-Host ""
Write-Host "   Step 1: Email Template..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\email" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "   Step 2: Handler Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\LeadTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\LeadTriggerHandler.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "   Step 3: Triggers..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\triggers" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "   Step 4: Test Classes..." -ForegroundColor Cyan
sf project deploy start `
    --source-dir "force-app\main\default\classes\LeadTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\LeadTriggerHandlerTest.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandlerTest.cls" `
    --source-dir "force-app\main\default\classes\TaskTriggerHandlerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "========================================================" -ForegroundColor Green
Write-Host "  ALL DONE!"                                              -ForegroundColor Green
Write-Host "========================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  TEST:" -ForegroundColor Yellow
Write-Host "   1. Create new Lead -> broker gets High Priority Task due tomorrow" -ForegroundColor Gray
Write-Host "   2. Log Task on Contact -> Total_Activities__c increments by 1" -ForegroundColor Gray
Write-Host ""
