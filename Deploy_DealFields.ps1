# =============================================================================
# JLL - Add Property and Contact lookup fields to Deal__c
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_DealFields.ps1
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

New-Item -ItemType Directory -Force -Path "force-app\main\default\objects\Deal__c\fields" | Out-Null

# Property lookup on Deal
Write-SF "force-app\main\default\objects\Deal__c\fields\Property__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Property__c</fullName>
    <label>Property</label>
    <type>Lookup</type>
    <referenceTo>Property__c</referenceTo>
    <relationshipLabel>Deals</relationshipLabel>
    <relationshipName>Deals</relationshipName>
    <deleteConstraint>SetNull</deleteConstraint>
    <required>false</required>
    <description>The property being transacted in this deal.</description>
</CustomField>
'@

# Contact lookup on Deal
Write-SF "force-app\main\default\objects\Deal__c\fields\Client_Contact__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Client_Contact__c</fullName>
    <label>Client Contact</label>
    <type>Lookup</type>
    <referenceTo>Contact</referenceTo>
    <relationshipLabel>Deals</relationshipLabel>
    <relationshipName>Deals</relationshipName>
    <deleteConstraint>SetNull</deleteConstraint>
    <required>false</required>
    <description>The primary client contact person for this deal.</description>
</CustomField>
'@

# Account lookup on Deal (client company)
Write-SF "force-app\main\default\objects\Deal__c\fields\Client_Account__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Client_Account__c</fullName>
    <label>Client Account</label>
    <type>Lookup</type>
    <referenceTo>Account</referenceTo>
    <relationshipLabel>Deals</relationshipLabel>
    <relationshipName>Deals</relationshipName>
    <deleteConstraint>SetNull</deleteConstraint>
    <required>false</required>
    <description>The client company Account linked to this deal.</description>
</CustomField>
'@

# Lead lookup on Deal
Write-SF "force-app\main\default\objects\Deal__c\fields\Lead__c.field-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<CustomField xmlns="http://soap.sforce.com/2006/04/metadata">
    <fullName>Lead__c</fullName>
    <label>Lead</label>
    <type>Lookup</type>
    <referenceTo>Lead</referenceTo>
    <relationshipLabel>Deals</relationshipLabel>
    <relationshipName>Deals</relationshipName>
    <deleteConstraint>SetNull</deleteConstraint>
    <required>false</required>
    <description>The originating Lead this deal was created from.</description>
</CustomField>
'@

Write-Host "Deploying fields..." -ForegroundColor Yellow
sf project deploy start `
    --source-dir "force-app\main\default\objects\Deal__c\fields" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "Done. Deal__c now has:" -ForegroundColor Green
Write-Host "  Property__c      -> links to which building"
Write-Host "  Client_Contact__c -> links to the person"
Write-Host "  Client_Account__c -> links to the company"
Write-Host "  Lead__c           -> links to originating lead"
Write-Host ""
Write-Host "Add these to Deal page layout:"
Write-Host "Setup -> Object Manager -> Deal -> Page Layouts -> Edit -> drag fields onto layout"
