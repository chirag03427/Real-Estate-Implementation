# =============================================================================
# Deploy refined HTML email template to Salesforce
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_EmailTemplate.ps1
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

New-Item -ItemType Directory -Force -Path "force-app\main\default\email\unfiled`$public" | Out-Null

Write-Host "Writing email template files..." -ForegroundColor Yellow


Write-SF "force-app\\main\\default\\email\\unfiled`$public\\LeadWelcomeEmail.email-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<EmailTemplate xmlns="http://soap.sforce.com/2006/04/metadata">
    <available>true</available>
    <encodingKey>UTF-8</encodingKey>
    <name>Lead Welcome Email</name>
    <style>freeForm</style>
    <subject>Welcome to Phenoble - We have received your enquiry</subject>
    <type>html</type>
    <uiType>Aloha</uiType>
    <description>Beautiful HTML welcome email sent automatically when a new Lead is created. Shows broker details, enquiry summary, and next steps.</description>
</EmailTemplate>
'@

Write-SF "force-app\\main\\default\\email\\unfiled`$public\\LeadWelcomeEmail.email" @'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Welcome to Phenoble</title>
</head>
<body style="margin:0;padding:0;background:#f1f5f9;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Arial,sans-serif">

<table width="100%" cellpadding="0" cellspacing="0" style="background:#f1f5f9;padding:32px 16px">
  <tr>
    <td align="center">
      <table width="600" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%">

        <!-- Header -->
        <tr>
          <td style="background:#0D2B4E;border-radius:14px 14px 0 0;padding:32px 40px 28px;text-align:left">

            <!-- Logo row -->
            <table cellpadding="0" cellspacing="0">
              <tr>
                <td style="background:#E63A1E;border-radius:8px;width:36px;height:36px;text-align:center;vertical-align:middle">
                  <span style="color:white;font-size:20px;line-height:36px;display:block">&#127970;</span>
                </td>
                <td style="padding-left:10px;vertical-align:middle">
                  <span style="color:white;font-size:16px;font-weight:600;letter-spacing:0.3px">Phenoble</span>
                </td>
              </tr>
            </table>

            <div style="height:20px"></div>

            <!-- Greeting -->
            <p style="color:rgba(255,255,255,0.55);font-size:13px;margin:0 0 6px">Welcome aboard</p>
            <h1 style="color:white;font-size:26px;font-weight:600;margin:0 0 10px;line-height:1.3">
              Hi {!Lead.FirstName}, we have received your enquiry!
            </h1>
            <p style="color:rgba(255,255,255,0.65);font-size:14px;margin:0;line-height:1.6">
              A dedicated broker is being assigned to you right now. You will hear from us within <strong style="color:white">24 hours.</strong>
            </p>

          </td>
        </tr>

        <!-- Trust bar -->
        <tr>
          <td style="background:#E63A1E;padding:10px 40px">
            <table width="100%" cellpadding="0" cellspacing="0">
              <tr>
                <td style="color:white;font-size:11px;font-weight:500">&#9989; Verified brokers</td>
                <td style="color:white;font-size:11px;font-weight:500;text-align:center">&#8987; Response within 24 hrs</td>
                <td style="color:white;font-size:11px;font-weight:500;text-align:right">&#128205; Pan-India coverage</td>
              </tr>
            </table>
          </td>
        </tr>

        <!-- Body -->
        <tr>
          <td style="background:#ffffff;padding:36px 40px">

            <!-- What happens next -->
            <p style="font-size:13px;font-weight:600;color:#64748b;text-transform:uppercase;letter-spacing:0.5px;margin:0 0 16px">What happens next</p>

            <!-- Step 1 -->
            <table cellpadding="0" cellspacing="0" style="margin-bottom:16px;width:100%">
              <tr>
                <td style="vertical-align:top;width:40px">
                  <div style="background:#eff6ff;border-radius:50%;width:36px;height:36px;text-align:center;line-height:36px;font-size:16px">&#128222;</div>
                </td>
                <td style="padding-left:14px;vertical-align:top">
                  <p style="font-size:14px;font-weight:600;color:#1a202c;margin:0 0 3px">Broker calls you within 24 hours</p>
                  <p style="font-size:13px;color:#64748b;margin:0;line-height:1.5">Our verified commercial real estate expert will call you to understand your exact requirements in detail.</p>
                </td>
              </tr>
            </table>

            <!-- Step 2 -->
            <table cellpadding="0" cellspacing="0" style="margin-bottom:16px;width:100%">
              <tr>
                <td style="vertical-align:top;width:40px">
                  <div style="background:#f0fdf4;border-radius:50%;width:36px;height:36px;text-align:center;line-height:36px;font-size:16px">&#127968;</div>
                </td>
                <td style="padding-left:14px;vertical-align:top">
                  <p style="font-size:14px;font-weight:600;color:#1a202c;margin:0 0 3px">Property matching begins</p>
                  <p style="font-size:13px;color:#64748b;margin:0;line-height:1.5">We search our entire database of Grade A, B, Co-working, Retail, and Industrial spaces to find your best options.</p>
                </td>
              </tr>
            </table>

            <!-- Step 3 -->
            <table cellpadding="0" cellspacing="0" style="margin-bottom:28px;width:100%">
              <tr>
                <td style="vertical-align:top;width:40px">
                  <div style="background:#fff7ed;border-radius:50%;width:36px;height:36px;text-align:center;line-height:36px;font-size:16px">&#128203;</div>
                </td>
                <td style="padding-left:14px;vertical-align:top">
                  <p style="font-size:14px;font-weight:600;color:#1a202c;margin:0 0 3px">Site visits and proposal</p>
                  <p style="font-size:13px;color:#64748b;margin:0;line-height:1.5">We arrange shortlisted property tours and send you a formal proposal with the best commercial terms.</p>
                </td>
              </tr>
            </table>

            <!-- Divider -->
            <div style="border-top:1px solid #f0f0f0;margin-bottom:24px"></div>

            <!-- Enquiry details -->
            <p style="font-size:13px;font-weight:600;color:#64748b;text-transform:uppercase;letter-spacing:0.5px;margin:0 0 14px">Your enquiry details</p>

            <table width="100%" cellpadding="0" cellspacing="0" style="background:#f8fafc;border-radius:10px;border:1px solid #e9eff5;padding:4px">
              <tr>
                <td style="padding:10px 16px;border-bottom:1px solid #f0f0f0">
                  <table width="100%" cellpadding="0" cellspacing="0">
                    <tr>
                      <td style="font-size:12px;color:#94a3b8;font-weight:500">&#128100; Name</td>
                      <td style="font-size:13px;color:#1a202c;font-weight:500;text-align:right">{!Lead.Name}</td>
                    </tr>
                  </table>
                </td>
              </tr>
              <tr>
                <td style="padding:10px 16px;border-bottom:1px solid #f0f0f0">
                  <table width="100%" cellpadding="0" cellspacing="0">
                    <tr>
                      <td style="font-size:12px;color:#94a3b8;font-weight:500">&#127970; Company</td>
                      <td style="font-size:13px;color:#1a202c;font-weight:500;text-align:right">{!Lead.Company}</td>
                    </tr>
                  </table>
                </td>
              </tr>
              <tr>
                <td style="padding:10px 16px;border-bottom:1px solid #f0f0f0">
                  <table width="100%" cellpadding="0" cellspacing="0">
                    <tr>
                      <td style="font-size:12px;color:#94a3b8;font-weight:500">&#128222; Phone</td>
                      <td style="font-size:13px;color:#1a202c;font-weight:500;text-align:right">{!Lead.Phone}</td>
                    </tr>
                  </table>
                </td>
              </tr>
              <tr>
                <td style="padding:10px 16px">
                  <table width="100%" cellpadding="0" cellspacing="0">
                    <tr>
                      <td style="font-size:12px;color:#94a3b8;font-weight:500">&#128231; Email</td>
                      <td style="font-size:13px;color:#1a202c;font-weight:500;text-align:right">{!Lead.Email}</td>
                    </tr>
                  </table>
                </td>
              </tr>
            </table>

            <div style="height:24px"></div>

            <!-- CTA note -->
            <table width="100%" cellpadding="0" cellspacing="0" style="background:#eff6ff;border-radius:10px;border-left:4px solid #3b82f6">
              <tr>
                <td style="padding:14px 16px">
                  <p style="font-size:13px;color:#1e40af;font-weight:600;margin:0 0 3px">&#128161; Need to update your requirements?</p>
                  <p style="font-size:12px;color:#3b82f6;margin:0;line-height:1.5">Simply reply to this email and your dedicated broker will update your profile immediately.</p>
                </td>
              </tr>
            </table>

          </td>
        </tr>

        <!-- Broker card -->
        <tr>
          <td style="background:#f8fafc;padding:24px 40px;border-top:1px solid #f0f0f0">
            <table cellpadding="0" cellspacing="0" width="100%">
              <tr>
                <td style="vertical-align:middle;width:52px">
                  <div style="background:#0D2B4E;border-radius:50%;width:48px;height:48px;text-align:center;line-height:48px;font-size:22px">&#128102;</div>
                </td>
                <td style="padding-left:14px;vertical-align:middle">
                  <p style="font-size:13px;font-weight:600;color:#1a202c;margin:0 0 3px">A dedicated broker will be in touch shortly</p>
                  <p style="font-size:11px;color:#64748b;margin:0">&#9989; Verified expert &nbsp;&#8226;&nbsp; &#8987; Avg. 2 hr response &nbsp;&#8226;&nbsp; &#11088; 500+ deals closed</p>
                </td>
                <td style="text-align:right;vertical-align:middle">
                  <span style="background:#ecfdf5;border:1px solid #a7f3d0;border-radius:20px;padding:4px 12px;font-size:11px;color:#059669;font-weight:600;white-space:nowrap">&#10003; Free service</span>
                </td>
              </tr>
            </table>
          </td>
        </tr>

        <!-- Footer -->
        <tr>
          <td style="background:#0D2B4E;border-radius:0 0 14px 14px;padding:20px 40px;text-align:center">
            <p style="color:rgba(255,255,255,0.5);font-size:11px;margin:0 0 6px">
              &copy; 2026 Phenoble. All rights reserved.
            </p>
            <p style="color:rgba(255,255,255,0.35);font-size:11px;margin:0">
              &#128274; This email was sent securely. Your information will never be shared with third parties.
            </p>
          </td>
        </tr>

      </table>
    </td>
  </tr>
</table>

</body>
</html>
'@

Write-Host "Deploying..." -ForegroundColor Yellow
sf project deploy start `
    --source-dir "force-app\\main\\default\\email" `
    --target-org $ORG `
    --wait 15

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  Email template deployed successfully."             -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Template: Lead Welcome Email"
Write-Host "  Now every new Lead gets a beautiful branded email"
Write-Host "  showing: broker card, next steps, enquiry details"
Write-Host ""
