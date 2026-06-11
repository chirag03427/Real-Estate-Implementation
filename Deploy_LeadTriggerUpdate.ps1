# =============================================================================
# JLL - Update LeadTriggerHandler to auto-create Space Requirement on Lead insert
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_LeadTriggerUpdate.ps1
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

Write-SF "force-app\main\default\classes\LeadTriggerHandler.cls" @'
public class LeadTriggerHandler {

    public static void onAfterInsert(List<Lead> newLeads) {
        sendWelcomeEmails(newLeads);
        createBrokerCallTasks(newLeads);
        createSpaceRequirements(newLeads);
    }

    // ACTION 1: Welcome email to client
    private static void sendWelcomeEmails(List<Lead> leads) {
        List<EmailTemplate> templates = [
            SELECT Id FROM EmailTemplate
            WHERE Name = ''Lead Welcome Email'' LIMIT 1
        ];
        if (templates.isEmpty()) {
            System.debug(''LeadTriggerHandler: Email template not found. Skipping.'');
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
            if (!orgEmails.isEmpty()) mail.setOrgWideEmailAddressId(orgEmails[0].Id);
            emails.add(mail);
        }
        if (!emails.isEmpty()) {
            try { Messaging.sendEmail(emails, false); }
            catch (Exception e) { System.debug(''LeadTriggerHandler email error: '' + e.getMessage()); }
        }
    }

    // ACTION 2: Broker call Task
    private static void createBrokerCallTasks(List<Lead> leads) {
        List<Task> tasks = new List<Task>();
        for (Lead lead : leads) {
            Task t = new Task();
            t.Subject      = ''Call client within 24 hours - '' + lead.FirstName + '' '' + lead.LastName;
            t.WhoId        = lead.Id;
            t.OwnerId      = lead.OwnerId;
            t.Status       = ''Not Started'';
            t.Priority     = ''High'';
            t.ActivityDate = Date.today().addDays(1);
            t.Description  = ''New lead created. Client has received welcome email. ''
                           + ''Please call '' + lead.FirstName + '' at ''
                           + (lead.Phone != null ? lead.Phone : ''[no phone]'')
                           + '' to discuss their CRE requirements.'';
            t.CallType     = ''Outbound'';
            tasks.add(t);
        }
        if (!tasks.isEmpty()) {
            try { insert tasks; }
            catch (DmlException e) { System.debug(''LeadTriggerHandler task error: '' + e.getMessage()); }
        }
    }

    // ACTION 3: Auto-create Space Requirement from Lead fields
    // Maps Lead fields to Space_Requirement__c fields
    // Broker can edit the requirement after creation to add more details
    private static void createSpaceRequirements(List<Lead> leads) {
        List<Space_Requirement__c> requirements = new List<Space_Requirement__c>();

        for (Lead lead : leads) {
            Space_Requirement__c req = new Space_Requirement__c();

            // Link to Lead
            req.Lead__c = lead.Id;

            // Map area from Lead.Required_Area_sqft__c
            if (lead.Required_Area_sqft__c != null) {
                req.Min_Size__c = lead.Required_Area_sqft__c * 0.8; // 20% below as min
                req.Max_Size__c = lead.Required_Area_sqft__c * 1.5; // 50% above as max
            }

            // Map budget from Lead.Monthly_Budget__c
            if (lead.Monthly_Budget__c != null) {
                req.Budget_Max__c = lead.Monthly_Budget__c;
                req.Budget_Min__c = lead.Monthly_Budget__c * 0.5;
            }

            // Map preferred location
            if (String.isNotBlank(lead.Preferred_Location__c)) {
                req.Preferred_Micromarket__c = lead.Preferred_Location__c;
            }

            // Map property type
            if (String.isNotBlank(lead.Property_Type__c)) {
                req.Property_Type__c = lead.Property_Type__c;
            }

            // Occupancy date based on timeline
            if (String.isNotBlank(lead.Timeline__c)) {
                if (lead.Timeline__c == ''Immediate (0-30 days)'') {
                    req.Occupancy_Date__c = Date.today().addDays(30);
                } else if (lead.Timeline__c == ''1-3 months'') {
                    req.Occupancy_Date__c = Date.today().addMonths(2);
                } else if (lead.Timeline__c == ''3-6 months'') {
                    req.Occupancy_Date__c = Date.today().addMonths(4);
                } else if (lead.Timeline__c == ''6-12 months'') {
                    req.Occupancy_Date__c = Date.today().addMonths(9);
                } else {
                    req.Occupancy_Date__c = Date.today().addMonths(6);
                }
            }

            requirements.add(req);
        }

        if (!requirements.isEmpty()) {
            try {
                insert requirements;
                System.debug(''LeadTriggerHandler: Created ''
                    + requirements.size() + '' Space Requirements'');
            } catch (DmlException e) {
                System.debug(''LeadTriggerHandler space req error: '' + e.getMessage());
            }
        }
    }
}
'@

Write-SF "force-app\main\default\classes\LeadTriggerHandler.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "Deploying..." -ForegroundColor Yellow
sf project deploy start `
    --source-dir "force-app\main\default\classes\LeadTriggerHandler.cls" `
    --source-dir "force-app\main\default\classes\LeadTriggerHandler.cls-meta.xml" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  LeadTriggerHandler updated."                       -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  ON NEW LEAD CREATION:" -ForegroundColor White
Write-Host "  1. Welcome email sent to client"
Write-Host "  2. Broker call Task created (due tomorrow)"
Write-Host "  3. Space Requirement auto-created with:"
Write-Host "     Min Size  = Required Area x 0.8"
Write-Host "     Max Size  = Required Area x 1.5"
Write-Host "     Budget Max = Monthly Budget"
Write-Host "     Location  = Preferred Location"
Write-Host "     Type      = Property Type"
Write-Host "     Occupancy = calculated from Timeline"
Write-Host ""
Write-Host "  TO SEE IT: Open Lead -> Related tab -> Space Requirements"
Write-Host ""
