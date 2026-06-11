# =============================================================================
# JLL x Rethink CRM - Lead Validation Rules
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_ValidationRules.ps1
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
Write-Host "  JLL x Rethink - Lead Validation Rules"     -ForegroundColor Cyan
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

New-Item -ItemType Directory -Force -Path "force-app\main\default\objects\Lead\validationRules" | Out-Null

Write-Host ""
Write-Host "[1/3] Writing validation rule files..." -ForegroundColor Yellow

# =============================================================================
# RULE 1: Budget Must Be Greater Than Zero
# Fires when: Monthly_Budget__c is filled but is 0 or negative
# Error shown: "Budget must be greater than zero"
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Budget_Must_Be_Positive.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Budget_Must_Be_Positive</fullName>
    <active>true</active>
    <description>Monthly Budget must be greater than zero when filled. Prevents brokers from entering 0 or negative budget values.</description>
    <errorConditionFormula>
        AND(
            NOT(ISBLANK(Monthly_Budget__c)),
            Monthly_Budget__c &lt;= 0
        )
    </errorConditionFormula>
    <errorMessage>Monthly Budget must be greater than zero. Please enter a valid budget amount.</errorMessage>
    <errorDisplayField>Monthly_Budget__c</errorDisplayField>
</ValidationRule>
'@

# =============================================================================
# RULE 2: Grade A Office Minimum Area 500 sqft
# Fires when: Property_Type__c = Grade A Office AND Required_Area_sqft__c < 500
# Error shown on the Area field
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Grade_A_Minimum_500sqft.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Grade_A_Minimum_500sqft</fullName>
    <active>true</active>
    <description>Grade A Office requirement must be at least 500 sqft. Smaller requirements should use Grade B or Co-working instead.</description>
    <errorConditionFormula>
        AND(
            TEXT(Property_Type__c) = "Grade A Office",
            NOT(ISBLANK(Required_Area_sqft__c)),
            Required_Area_sqft__c &lt; 500
        )
    </errorConditionFormula>
    <errorMessage>Grade A Office requirements must be at least 500 sqft. For smaller spaces, please select Grade B Office or Co-working as the Property Type.</errorMessage>
    <errorDisplayField>Required_Area_sqft__c</errorDisplayField>
</ValidationRule>
'@

# =============================================================================
# RULE 3: Preferred Location Required for Working Leads
# Fires when: Status = Working - Contacted AND Preferred_Location__c is blank
# Broker must capture location before progressing the lead
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Location_Required_For_Working_Leads.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Location_Required_For_Working_Leads</fullName>
    <active>true</active>
    <description>Preferred Location is mandatory when Lead Status is Working - Contacted. Broker must capture location preference before progressing.</description>
    <errorConditionFormula>
        AND(
            ISPICKVAL(Status, "Working - Contacted"),
            ISBLANK(Preferred_Location__c)
        )
    </errorConditionFormula>
    <errorMessage>Preferred Location is required for a Working lead. Please enter the client preferred location (e.g. Gurgaon, BKC Mumbai) before saving.</errorMessage>
    <errorDisplayField>Preferred_Location__c</errorDisplayField>
</ValidationRule>
'@

# =============================================================================
# RULE 4: Phone or Email Required
# Fires when: both Phone AND Email are blank
# At least one contact method must be captured
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Phone_Or_Email_Required.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Phone_Or_Email_Required</fullName>
    <active>true</active>
    <description>At least Phone or Email must be filled. A lead with no contact details is useless for the broker.</description>
    <errorConditionFormula>
        AND(
            ISBLANK(Phone),
            ISBLANK(Email)
        )
    </errorConditionFormula>
    <errorMessage>Please enter at least a Phone number or Email address. A lead with no contact details cannot be followed up.</errorMessage>
</ValidationRule>
'@

# =============================================================================
# RULE 5: Area Must Be Positive When Filled
# Fires when: Required_Area_sqft__c is filled but 0 or negative
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Area_Must_Be_Positive.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Area_Must_Be_Positive</fullName>
    <active>true</active>
    <description>Required Area must be a positive number when filled. Prevents 0 or negative area values.</description>
    <errorConditionFormula>
        AND(
            NOT(ISBLANK(Required_Area_sqft__c)),
            Required_Area_sqft__c &lt;= 0
        )
    </errorConditionFormula>
    <errorMessage>Required Area must be greater than zero. Please enter the actual space requirement in sqft.</errorMessage>
    <errorDisplayField>Required_Area_sqft__c</errorDisplayField>
</ValidationRule>
'@

# =============================================================================
# RULE 6: Max Budget Must Be Greater Than Min Budget
# Fires when: both Budget_Min__c and Budget_Max__c are filled but Max <= Min
# Note: These fields are on Space_Requirement__c but adding Lead-level check too
# For Lead object we check Monthly_Budget__c > 0 (already done in Rule 1)
# This rule checks Required_Area__c makes sense with budget
# Budget per sqft should be reasonable (> 10 Rs per sqft minimum)
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Budget_Per_Sqft_Reasonable.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Budget_Per_Sqft_Reasonable</fullName>
    <active>true</active>
    <description>When both Budget and Area are filled, budget per sqft must be at least 10 rupees. Catches data entry errors like budget in thousands vs lakhs.</description>
    <errorConditionFormula>
        AND(
            NOT(ISBLANK(Monthly_Budget__c)),
            NOT(ISBLANK(Required_Area_sqft__c)),
            Monthly_Budget__c &gt; 0,
            Required_Area_sqft__c &gt; 0,
            (Monthly_Budget__c / Required_Area_sqft__c) &lt; 10
        )
    </errorConditionFormula>
    <errorMessage>Budget per sqft seems too low (less than Rs 10/sqft). Please check your Budget and Area values. Budget should be in Rupees, not thousands.</errorMessage>
    <errorDisplayField>Monthly_Budget__c</errorDisplayField>
</ValidationRule>
'@

# =============================================================================
# RULE 7: Cannot Close Lead Without a Reason
# Fires when: Status is set to Closed - Not Converted but Description is blank
# Broker must explain why the lead was lost
# =============================================================================
Write-SF "force-app\main\default\objects\Lead\validationRules\Closed_Lead_Needs_Reason.validationRule-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ValidationRule xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Closed_Lead_Needs_Reason</fullName>
    <active>true</active>
    <description>When closing a lead as Not Converted, broker must enter a reason in the Description field. This helps track why leads are lost.</description>
    <errorConditionFormula>
        AND(
            ISPICKVAL(Status, "Closed - Not Converted"),
            ISBLANK(Description)
        )
    </errorConditionFormula>
    <errorMessage>Please enter a reason in the Description field before closing this lead. Example: Budget too low, Client going direct, Not interested in current market.</errorMessage>
    <errorDisplayField>Description</errorDisplayField>
</ValidationRule>
'@

Write-Host "   All 7 validation rule files written." -ForegroundColor Green

# =============================================================================
# DEPLOY
# =============================================================================
Write-Host ""
Write-Host "[2/3] Deploying validation rules to org: $ORG..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\objects\Lead\validationRules" `
    --target-org $ORG `
    --wait 15

if ($LASTEXITCODE -eq 0) {
    Write-Host ""
    Write-Host "====================================================" -ForegroundColor Green
    Write-Host "  ALL 7 VALIDATION RULES DEPLOYED"                   -ForegroundColor Green
    Write-Host "====================================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "  RULES ACTIVE ON LEAD OBJECT:" -ForegroundColor White
    Write-Host "   1. Budget_Must_Be_Positive" -ForegroundColor Gray
    Write-Host "      Budget must be > 0 when filled" -ForegroundColor DarkGray
    Write-Host "   2. Grade_A_Minimum_500sqft" -ForegroundColor Gray
    Write-Host "      Grade A Office needs min 500 sqft" -ForegroundColor DarkGray
    Write-Host "   3. Location_Required_For_Working_Leads" -ForegroundColor Gray
    Write-Host "      Preferred Location required when Status = Working" -ForegroundColor DarkGray
    Write-Host "   4. Phone_Or_Email_Required" -ForegroundColor Gray
    Write-Host "      At least one contact method needed" -ForegroundColor DarkGray
    Write-Host "   5. Area_Must_Be_Positive" -ForegroundColor Gray
    Write-Host "      Required Area must be > 0 when filled" -ForegroundColor DarkGray
    Write-Host "   6. Budget_Per_Sqft_Reasonable" -ForegroundColor Gray
    Write-Host "      Budget/sqft must be at least Rs 10" -ForegroundColor DarkGray
    Write-Host "   7. Closed_Lead_Needs_Reason" -ForegroundColor Gray
    Write-Host "      Description required before closing lead" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  TO TEST:" -ForegroundColor Yellow
    Write-Host "   Create/edit a Lead and try saving with missing/wrong values" -ForegroundColor Gray
    Write-Host "   Salesforce will show error and block the save" -ForegroundColor Gray
    Write-Host ""
}
