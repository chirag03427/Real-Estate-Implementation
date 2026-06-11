# =============================================================================
# JLL x Rethink CRM - Complete Test Data Creation Script
# Creates all required records to test every trigger and automation
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_TestData.ps1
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
Write-Host "  JLL x Rethink - Test Data Creation"        -ForegroundColor Cyan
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

# =============================================================================
# Apex class that creates ALL test data in the correct dependency order
# =============================================================================
Write-Host ""
Write-Host "[1/3] Writing TestDataFactory.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\TestDataFactory.cls" @'
/**
 * TestDataFactory
 * Run from Developer Console -> Execute Anonymous:
 *   TestDataFactory.createAllTestData();
 *
 * Creates records in correct dependency order:
 * 1. Account (Landlord + Tenant)
 * 2. Contact (Tenant contact with email)
 * 3. Property__c
 * 4. Space__c
 * 5. Availability__c
 * 6. Lead + Space_Requirement__c
 * 7. Deal__c (multiple stages)
 * 8. Tour__c
 * 9. Proposal__c
 * 10. Lease__c (active, 30-day expiry, 90-day expiry, escalation due)
 * 11. Commission__c
 */
public class TestDataFactory {

    public static void createAllTestData() {
        System.debug('=== JLL TEST DATA CREATION STARTED ===');

        // ----------------------------------------------------------------
        // 1. ACCOUNTS
        // ----------------------------------------------------------------
        Account landlord = new Account(
            Name  = 'TEST - Cyber Hub Properties Ltd',
            Phone = '9876543210'
        );
        insert landlord;
        System.debug('Created Landlord Account: ' + landlord.Id);

        Account tenant = new Account(
            Name  = 'TEST - TechCorp India Pvt Ltd',
            Phone = '9123456789'
        );
        insert tenant;
        System.debug('Created Tenant Account: ' + tenant.Id);

        // ----------------------------------------------------------------
        // 2. CONTACT (Tenant primary contact with email)
        // ----------------------------------------------------------------
        Contact tenantContact = new Contact(
            FirstName = 'Rahul',
            LastName  = 'Sharma',
            Email     = 'rahul.sharma@techcorp-test.com',
            Phone     = '9123456789',
            AccountId = tenant.Id
        );
        insert tenantContact;
        System.debug('Created Tenant Contact: ' + tenantContact.Id);

        // ----------------------------------------------------------------
        // 3. PROPERTY
        // ----------------------------------------------------------------
        Property__c property = new Property__c(
            Name             = 'TEST - Cyber Hub Tower Block A',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id,
            Total_Area_sqft__c = 50000,
            GPS_Location__Latitude__s  = 28.4954,
            GPS_Location__Longitude__s = 77.0895
        );
        insert property;
        System.debug('Created Property: ' + property.Id);

        // ----------------------------------------------------------------
        // 4. SPACES (multiple for different test scenarios)
        // ----------------------------------------------------------------
        List<Space__c> spaces = new List<Space__c>();

        // Space 1: 5000 sqft, Rs 80/sqft - matches Space Requirement
        Space__c space1 = new Space__c(
            Property__c     = property.Id,
            Floor__c        = 5,
            Area_sqft__c    = 5000,
            Asking_Rent__c  = 80,
            Space_Status__c = 'Vacant'
        );

        // Space 2: 3000 sqft - for Tour testing
        Space__c space2 = new Space__c(
            Property__c     = property.Id,
            Floor__c        = 8,
            Area_sqft__c    = 3000,
            Asking_Rent__c  = 90,
            Space_Status__c = 'Vacant'
        );

        // Space 3: for Lease expiry testing (30 days)
        Space__c space3 = new Space__c(
            Property__c     = property.Id,
            Floor__c        = 10,
            Area_sqft__c    = 4000,
            Asking_Rent__c  = 85,
            Space_Status__c = 'Leased'
        );

        // Space 4: for Lease 90-day expiry testing
        Space__c space4 = new Space__c(
            Property__c     = property.Id,
            Floor__c        = 12,
            Area_sqft__c    = 6000,
            Asking_Rent__c  = 95,
            Space_Status__c = 'Leased'
        );

        // Space 5: for Closed Won testing
        Space__c space5 = new Space__c(
            Property__c     = property.Id,
            Floor__c        = 15,
            Area_sqft__c    = 7000,
            Asking_Rent__c  = 100,
            Space_Status__c = 'Under Offer'
        );

        spaces.add(space1);
        spaces.add(space2);
        spaces.add(space3);
        spaces.add(space4);
        spaces.add(space5);
        insert spaces;
        System.debug('Created 5 Spaces');

        // ----------------------------------------------------------------
        // 5. AVAILABILITY (for auto-match trigger testing)
        // Status = Available Now will trigger auto-match with Space Requirement
        // We insert it AFTER Space Requirement is created below
        // ----------------------------------------------------------------

        // ----------------------------------------------------------------
        // 6. LEAD + SPACE REQUIREMENT
        // Budget_Max = 500000 (Rs 5L/month)
        // Space 1: 5000 sqft x Rs 80 = Rs 400000 -> within budget -> MATCH
        // ----------------------------------------------------------------
        Lead testLead = new Lead(
            FirstName            = 'Priya',
            LastName             = 'Verma',
            Company              = 'TechCorp India Pvt Ltd',
            Phone                = '9123456789',
            Email                = 'priya.verma@techcorp-test.com',
            Status               = 'Open - Not Contacted',
            Preferred_Location__c = 'Gurgaon',
            Required_Area_sqft__c = 4000,
            Monthly_Budget__c    = 500000,
            Property_Type__c     = 'Grade A Office',
            Timeline__c          = '3-6 months'
        );
        insert testLead;
        System.debug('Created Lead: ' + testLead.Id);

        Space_Requirement__c requirement = new Space_Requirement__c(
            Min_Size__c           = 3000,
            Max_Size__c           = 8000,
            Budget_Min__c         = 200000,
            Budget_Max__c         = 500000,
            Property_Type__c      = 'Grade A Office',
            Preferred_Micromarket__c = 'Gurgaon',
            Occupancy_Date__c     = Date.today().addMonths(3),
            Lead__c               = testLead.Id
        );
        insert requirement;
        System.debug('Created Space Requirement: ' + requirement.Id);

        // NOW create Availability - triggers auto-match with requirement above
        Availability__c availability = new Availability__c(
            Space__c               = space1.Id,
            Availability_Status__c = 'Available Now',
            Asking_Price__c        = 80,
            Available_From__c      = Date.today()
        );
        insert availability;
        System.debug('Created Availability (triggers auto-match): ' + availability.Id);

        // ----------------------------------------------------------------
        // 7. DEALS (multiple stages for different test scenarios)
        // ----------------------------------------------------------------

        // Deal 1: Prospecting -> for Tour trigger test (stage should jump to Tour Scheduled)
        Deal__c dealProspecting = new Deal__c(
            Name               = 'TEST - TechCorp Gurgaon Office Deal',
            Deal_Stage__c      = 'Prospecting',
            Deal_Type__c       = 'Lease',
            Deal_Value__c      = 10000000,
            Commission_Rate__c = 2.5,
            Expected_Close_Date__c = Date.today().addMonths(3),
            Probability__c     = 10
        );

        // Deal 2: Legal & Documentation -> for Closed Won test
        Deal__c dealLegal = new Deal__c(
            Name               = 'TEST - TechCorp Mumbai Deal (Closed Won)',
            Deal_Stage__c      = 'Legal & Documentation',
            Deal_Type__c       = 'Lease',
            Deal_Value__c      = 8000000,
            Commission_Rate__c = 3.0,
            Expected_Close_Date__c = Date.today(),
            Probability__c     = 80
        );

        // Deal 3: Proposal Sent -> for Event trigger test
        Deal__c dealProposal = new Deal__c(
            Name               = 'TEST - TechCorp Bangalore Event Deal',
            Deal_Stage__c      = 'Proposal Sent',
            Deal_Type__c       = 'Lease',
            Deal_Value__c      = 6000000,
            Commission_Rate__c = 2.0,
            Expected_Close_Date__c = Date.today().addMonths(2),
            Probability__c     = 50
        );

        insert dealProspecting;
        insert dealLegal;
        insert dealProposal;
        System.debug('Created 3 Deals');

        // ----------------------------------------------------------------
        // 8. TOUR (linked to Prospecting deal)
        // Inserting this will fire TourTrigger -> Deal stage -> Tour Scheduled
        // ----------------------------------------------------------------
        Tour__c tour1 = new Tour__c(
            Deal__c      = dealProspecting.Id,
            Tour_Date__c = DateTime.now().addDays(2),
            Attendees__c = 'Priya Verma, Rahul Sharma',
            Spaces_Shown__c = 'Floor 5 - 5000 sqft, Floor 8 - 3000 sqft'
        );
        insert tour1;
        System.debug('Created Tour (deal should now be Tour Scheduled): ' + tour1.Id);

        // Tour 2: for Very Interested outcome test
        Tour__c tour2 = new Tour__c(
            Deal__c         = dealProposal.Id,
            Tour_Date__c    = DateTime.now().addDays(-1),
            Attendees__c    = 'Rahul Sharma',
            Spaces_Shown__c = 'Floor 15 - 7000 sqft'
        );
        insert tour2;
        System.debug('Created Tour 2 for outcome testing: ' + tour2.Id);

        // ----------------------------------------------------------------
        // 9. PROPOSAL (for approval process + trigger testing)
        // ----------------------------------------------------------------
        Proposal__c proposal = new Proposal__c(
            Deal__c              = dealProposal.Id,
            Space__c             = space2.Id,
            Proposal_Status__c   = 'Draft',
            Proposed_Rent__c     = 90,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12,
            Expiry_Date__c       = Date.today().addDays(7)
        );
        insert proposal;
        System.debug('Created Proposal: ' + proposal.Id);

        // ----------------------------------------------------------------
        // 10. LEASES (multiple scenarios for renewal scheduler testing)
        // ----------------------------------------------------------------

        // Lease A: expires in 30 days - should trigger urgent manager task
        Lease__c lease30 = new Lease__c(
            Property__c      = property.Id,
            Space__c         = space3.Id,
            Tenant__c        = tenant.Id,
            Deal__c          = dealLegal.Id,
            Lease_Status__c  = 'Active',
            Lease_Start__c   = Date.today().addYears(-3),
            Lease_End__c     = Date.today().addDays(30),
            Monthly_Rent__c  = 340000,
            Escalation_Pct__c = 5,
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'In Discussion',
            FM_Contract_Active__c = false
        );

        // Lease B: expires in 90 days - should trigger tenant email
        Lease__c lease90 = new Lease__c(
            Property__c      = property.Id,
            Space__c         = space4.Id,
            Tenant__c        = tenant.Id,
            Lease_Status__c  = 'Active',
            Lease_Start__c   = Date.today().addYears(-3),
            Lease_End__c     = Date.today().addDays(90),
            Monthly_Rent__c  = 570000,
            Escalation_Pct__c = 5,
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due',
            FM_Contract_Active__c = false
        );

        // Lease C: expires in 180 days - should trigger broker task
        Lease__c lease180 = new Lease__c(
            Property__c      = property.Id,
            Space__c         = space5.Id,
            Tenant__c        = tenant.Id,
            Lease_Status__c  = 'Active',
            Lease_Start__c   = Date.today().addYears(-2),
            Lease_End__c     = Date.today().addDays(180),
            Monthly_Rent__c  = 700000,
            Escalation_Pct__c = 5,
            Next_Escalation_Date__c = Date.today().addDays(30),
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due',
            FM_Contract_Active__c = false
        );

        insert lease30;
        insert lease90;
        insert lease180;
        System.debug('Created 3 Leases (30-day, 90-day, 180-day expiry)');

        // ----------------------------------------------------------------
        // 11. LEASE linked to Closed Won deal (for Deal Closing trigger)
        // We create this BEFORE changing deal to Closed Won
        // ----------------------------------------------------------------
        Lease__c leaseForClosing = new Lease__c(
            Property__c      = property.Id,
            Space__c         = space5.Id,
            Tenant__c        = tenant.Id,
            Deal__c          = dealLegal.Id,
            Lease_Status__c  = 'Draft',
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Monthly_Rent__c  = 700000,
            DocuSign_Status__c = 'Fully Executed',
            Renewal_Status__c  = 'Not Yet Due',
            FM_Contract_Active__c = false
        );
        insert leaseForClosing;
        System.debug('Created Lease for Closed Won test: ' + leaseForClosing.Id);

        // ----------------------------------------------------------------
        // 12. EVENT linked to Deal (for EventTrigger test)
        // EndDateTime in past -> triggers EventTriggerHandler
        // ----------------------------------------------------------------
        Event evt = new Event(
            Subject         = 'TEST - Site Visit - TechCorp',
            WhatId          = dealProposal.Id,
            StartDateTime   = System.now().addHours(-3),
            EndDateTime     = System.now().addHours(-2),
            DurationInMinutes = 60
        );
        insert evt;
        System.debug('Created past Event linked to Deal (triggers stage reminder): ' + evt.Id);

        // ----------------------------------------------------------------
        // SUMMARY OUTPUT
        // ----------------------------------------------------------------
        System.debug('');
        System.debug('=== TEST DATA CREATION COMPLETE ===');
        System.debug('');
        System.debug('RECORDS CREATED:');
        System.debug('Landlord Account: ' + landlord.Id);
        System.debug('Tenant Account:   ' + tenant.Id);
        System.debug('Tenant Contact:   ' + tenantContact.Id + ' (email: rahul.sharma@techcorp-test.com)');
        System.debug('Property:         ' + property.Id + ' (Cyber Hub Tower Block A)');
        System.debug('Space 1 (5000sqft): ' + space1.Id + ' <- matches Space Requirement');
        System.debug('Space 2 (3000sqft): ' + space2.Id + ' <- linked to Proposal');
        System.debug('Space 3 (4000sqft): ' + space3.Id + ' <- Lease 30-day expiry');
        System.debug('Space 4 (6000sqft): ' + space4.Id + ' <- Lease 90-day expiry');
        System.debug('Space 5 (7000sqft): ' + space5.Id + ' <- Lease 180-day expiry');
        System.debug('Availability:     ' + availability.Id + ' <- should have created auto-match Task');
        System.debug('Lead:             ' + testLead.Id);
        System.debug('Space Requirement:' + requirement.Id);
        System.debug('Deal (Prospecting):' + dealProspecting.Id + ' <- Tour should change to Tour Scheduled');
        System.debug('Deal (Legal):      ' + dealLegal.Id + ' <- change to Closed Won to test commission');
        System.debug('Deal (Proposal):   ' + dealProposal.Id + ' <- linked to Event and Tour');
        System.debug('Tour 1:           ' + tour1.Id + ' <- set Outcome = Very Interested to test');
        System.debug('Tour 2:           ' + tour2.Id + ' <- set Outcome = Not Interested to test');
        System.debug('Proposal:         ' + proposal.Id + ' <- set to Internal Review to test approval');
        System.debug('Lease (30-day):   ' + lease30.Id + ' <- run scheduler to test urgent task');
        System.debug('Lease (90-day):   ' + lease90.Id + ' <- run scheduler to test tenant email');
        System.debug('Lease (180-day):  ' + lease180.Id + ' <- run scheduler to test broker task');
        System.debug('Lease (closing):  ' + leaseForClosing.Id + ' <- linked to Legal deal');
        System.debug('Event:            ' + evt.Id + ' <- past event should have created stage reminder');
        System.debug('');
        System.debug('NEXT STEPS TO TEST:');
        System.debug('1. Check broker task list - Event trigger should have created Deal stage reminder');
        System.debug('2. Check broker task list - Availability auto-match task should have appeared');
        System.debug('3. Open Deal ' + dealProspecting.Id + ' - Stage should be Tour Scheduled (20%)');
        System.debug('4. Open Tour ' + tour1.Id + ' - set Outcome = Very Interested');
        System.debug('5. Open Tour ' + tour2.Id + ' - set Outcome = Not Interested');
        System.debug('6. Open Deal ' + dealLegal.Id + ' - change Stage to Closed Won');
        System.debug('   -> Commission auto-created, Space = Leased, congrats email sent');
        System.debug('7. Run LeaseRenewalScheduler manually to test renewal reminders');
        System.debug('8. Open Proposal ' + proposal.Id + ' - set Status = Internal Review -> Submit for Approval');
    }
}
'@

Write-SF "force-app\main\default\classes\TestDataFactory.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   TestDataFactory class written." -ForegroundColor Green

# =============================================================================
# DEPLOY
# =============================================================================
Write-Host ""
Write-Host "[2/3] Deploying TestDataFactory to org: $ORG..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\classes\TestDataFactory.cls" `
    --source-dir "force-app\main\default\classes\TestDataFactory.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "[3/3] Running TestDataFactory.createAllTestData()..." -ForegroundColor Yellow

# Execute the data creation via Apex anonymous
$apexCode = "TestDataFactory.createAllTestData();"
$apexCode | sf apex run --target-org $ORG

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  TEST DATA CREATION COMPLETE"                       -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  ALL RECORDS CREATED - CHECK DEVELOPER CONSOLE LOGS" -ForegroundColor White
Write-Host "  Setup -> Developer Console -> Debug -> Open Execute Anonymous Log"
Write-Host ""
Write-Host "  TESTING CHECKLIST:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  [1] AUTO-MATCH TEST:"
Write-Host "      Check broker Tasks - should see match notification for Space 1"
Write-Host ""
Write-Host "  [2] TOUR TRIGGER TEST:"
Write-Host "      Open Deal 'TEST - TechCorp Gurgaon Office Deal'"
Write-Host "      Stage should = Tour Scheduled, Probability = 20%"
Write-Host ""
Write-Host "  [3] TOUR OUTCOME TEST:"
Write-Host "      Open Tour 1 -> set Outcome = Very Interested -> save"
Write-Host "      Deal should advance to Proposal Sent (50%)"
Write-Host "      Open Tour 2 -> set Outcome = Not Interested -> save"
Write-Host "      Follow-up Task should appear"
Write-Host ""
Write-Host "  [4] EVENT TRIGGER TEST:"
Write-Host "      Check broker Tasks for Deal stage update reminder"
Write-Host ""
Write-Host "  [5] CLOSED WON TEST:"
Write-Host "      Open Deal 'TEST - TechCorp Mumbai Deal (Closed Won)'"
Write-Host "      Change Stage to Closed Won"
Write-Host "      Commission = 8000000 x 3% = Rs 240000"
Write-Host "      Space 5 -> Leased, Property -> Last Deal Date = today"
Write-Host ""
Write-Host "  [6] COMMISSION SPLIT TEST:"
Write-Host "      Open Commission record -> add 60% split"
Write-Host "      Try to save -> error (not 100%)"
Write-Host "      Add 40% split -> total 100% -> saves OK"
Write-Host ""
Write-Host "  [7] LEASE RENEWAL TEST:"
Write-Host "      Run in Developer Console:"
Write-Host "      LeaseRenewalScheduler s = new LeaseRenewalScheduler();"
Write-Host "      s.execute(null);"
Write-Host "      Lease 30-day -> urgent Task for manager"
Write-Host "      Lease 90-day -> email to tenant"
Write-Host "      Lease 180-day -> broker Task + escalation Task (Next_Escalation_Date = 30 days)"
Write-Host ""
Write-Host "  [8] APPROVAL PROCESS TEST:"
Write-Host "      Open Proposal -> set Status = Internal Review -> Submit for Approval"
Write-Host "      Approve -> Status = Sent to Client"
Write-Host "      Reject -> Status = Rejected"
Write-Host ""
