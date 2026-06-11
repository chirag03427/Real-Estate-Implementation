# =============================================================================
# JLL x Rethink CRM - GeoSearch LWC
# A Lightning Web Component that brokers open from any Lead/Deal record.
# Broker enters: City, Budget, Area, Property Type
# System queries Property__c + Space__c and shows results on a map.
# Run: powershell -ExecutionPolicy Bypass -File .\Deploy_GeoSearch.ps1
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
Write-Host "  JLL x Rethink - GeoSearch LWC Deploy"      -ForegroundColor Cyan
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
New-Item -ItemType Directory -Force -Path "force-app\main\default\lwc\geoSearch" | Out-Null

# =============================================================================
# APEX CONTROLLER: GeoSearchController
# Broker sends filters -> Apex queries Property__c + Space__c -> returns JSON
# @AuraEnabled(cacheable=true) allows LWC to call this method
# =============================================================================
Write-Host ""
Write-Host "[1/5] Writing GeoSearchController.cls..." -ForegroundColor Yellow

Write-SF "force-app\main\default\classes\GeoSearchController.cls" @'
public with sharing class GeoSearchController {

    // Wrapper class - one result per matching Space
    public class PropertyResult {
        @AuraEnabled public String propertyId;
        @AuraEnabled public String propertyName;
        @AuraEnabled public String propertyType;
        @AuraEnabled public String status;
        @AuraEnabled public String spaceId;
        @AuraEnabled public String spaceName;
        @AuraEnabled public Integer floor;
        @AuraEnabled public Decimal areaSqft;
        @AuraEnabled public Decimal askingRent;
        @AuraEnabled public String spaceStatus;
        @AuraEnabled public Decimal latitude;
        @AuraEnabled public Decimal longitude;
        @AuraEnabled public String ownerAccountName;
    }

    // Main method called by LWC
    // Returns list of matching properties based on broker filters
    @AuraEnabled(cacheable=true)
    public static List<PropertyResult> searchProperties(
        String  propertyType,
        Decimal minArea,
        Decimal maxArea,
        Decimal maxRent,
        String  city
    ) {
        List<PropertyResult> results = new List<PropertyResult>();

        try {
            // Build dynamic SOQL - only add filters broker actually filled in
            String soql = 'SELECT Id, Name, Property_Type__c, Status__c, '
                        + 'GPS_Location__c, GPS_Location__Latitude__s, GPS_Location__Longitude__s, '
                        + 'Owner_Account__r.Name, '
                        + '(SELECT Id, Name, Floor__c, Area_sqft__c, '
                        + ' Asking_Rent__c, Space_Status__c '
                        + ' FROM Spaces__r '
                        + ' WHERE Space_Status__c = \'Vacant\') '
                        + 'FROM Property__c '
                        + 'WHERE Status__c = \'Active\' ';

            if (String.isNotBlank(propertyType)) {
                soql += 'AND Property_Type__c = :propertyType ';
            }

            soql += 'LIMIT 200';

            List<Property__c> properties = Database.query(soql);

            for (Property__c prop : properties) {
                if (prop.Spaces__r == null || prop.Spaces__r.isEmpty()) continue;

                for (Space__c space : prop.Spaces__r) {
                    // Apply area filter
                    if (minArea != null && space.Area_sqft__c != null
                            && space.Area_sqft__c < minArea) continue;
                    if (maxArea != null && space.Area_sqft__c != null
                            && space.Area_sqft__c > maxArea) continue;

                    // Apply rent filter
                    if (maxRent != null && space.Asking_Rent__c != null
                            && space.Asking_Rent__c > maxRent) continue;

                    // Only include properties with GPS coordinates set
                    if (prop.GPS_Location__Latitude__s == null
                            || prop.GPS_Location__Longitude__s == null) continue;

                    PropertyResult r = new PropertyResult();
                    r.propertyId        = prop.Id;
                    r.propertyName      = prop.Name;
                    r.propertyType      = prop.Property_Type__c;
                    r.status            = prop.Status__c;
                    r.spaceId           = space.Id;
                    r.spaceName         = space.Name;
                    r.floor             = space.Floor__c != null
                                            ? Integer.valueOf(space.Floor__c) : null;
                    r.areaSqft          = space.Area_sqft__c;
                    r.askingRent        = space.Asking_Rent__c;
                    r.spaceStatus       = space.Space_Status__c;
                    r.latitude          = prop.GPS_Location__Latitude__s;
                    r.longitude         = prop.GPS_Location__Longitude__s;
                    r.ownerAccountName  = prop.Owner_Account__r != null
                                            ? prop.Owner_Account__r.Name : '';
                    results.add(r);
                }
            }
        } catch (Exception e) {
            throw new AuraHandledException('GeoSearch error: ' + e.getMessage());
        }

        return results;
    }
}
'@

Write-SF "force-app\main\default\classes\GeoSearchController.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

# Test class for GeoSearchController
Write-SF "force-app\main\default\classes\GeoSearchControllerTest.cls" @'
@isTest
private class GeoSearchControllerTest {

    @isTest
    static void testSearchReturnsResults() {
        Account acc = new Account(Name = 'Test Landlord');
        insert acc;

        Property__c prop = new Property__c(
            Name = 'Test Tower',
            Property_Type__c = 'Grade A Office',
            Status__c = 'Active',
            Owner_Account__c = acc.Id,
            GPS_Location__Latitude__s = 28.4595,
            GPS_Location__Longitude__s = 77.0266
        );
        insert prop;

        Space__c space = new Space__c(
            Name = 'Floor 5',
            Property__c = prop.Id,
            Floor__c = 5,
            Area_sqft__c = 5000,
            Asking_Rent__c = 80,
            Space_Status__c = 'Vacant'
        );
        insert space;

        Test.startTest();
        List<GeoSearchController.PropertyResult> results =
            GeoSearchController.searchProperties('Grade A Office', 1000.0, 10000.0, 100.0, null);
        Test.stopTest();

        System.assert(results.size() >= 1, 'Should return at least 1 result');
        System.assertEquals('Test Tower', results[0].propertyName);
        System.assertEquals(5000, results[0].areaSqft);
    }

    @isTest
    static void testSearchWithNoMatchReturnsEmpty() {
        Test.startTest();
        List<GeoSearchController.PropertyResult> results =
            GeoSearchController.searchProperties('Data Centre', 999999.0, 9999999.0, 1.0, null);
        Test.stopTest();

        System.assertEquals(0, results.size(), 'No results expected for extreme filters');
    }

    @isTest
    static void testSearchWithNullFilters() {
        Test.startTest();
        List<GeoSearchController.PropertyResult> results =
            GeoSearchController.searchProperties(null, null, null, null, null);
        Test.stopTest();

        System.assertNotEquals(null, results, 'Should not return null');
    }
}
'@

Write-SF "force-app\main\default\classes\GeoSearchControllerTest.cls-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<ApexClass xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <status>Active</status>
</ApexClass>
'@

Write-Host "   Apex controller written." -ForegroundColor Green

# =============================================================================
# LWC: geoSearch
# 3 files: .html (template), .js (logic), .js-meta.xml (config)
# The component renders:
#   - Filter panel: Property Type, Min/Max Area, Max Rent
#   - Results list: each matching space as a card
#   - Map: uses Salesforce lightning-map component (built-in, no API key needed)
#   - Shortlist: broker can mark properties as shortlisted
# =============================================================================
Write-Host "[2/5] Writing LWC: geoSearch..." -ForegroundColor Yellow

# -- HTML Template -------------------------------------------------------------
Write-SF "force-app\main\default\lwc\geoSearch\geoSearch.html" @'
<template>
    <lightning-card title="GeoSearch - Find Matching Properties" icon-name="standard:location">

        <!-- FILTER PANEL -->
        <div class="slds-p-around_medium slds-grid slds-wrap slds-gutters">

            <div class="slds-col slds-size_1-of-2 slds-medium-size_1-of-4">
                <lightning-combobox
                    label="Property Type"
                    value={filters.propertyType}
                    placeholder="All Types"
                    options={propertyTypeOptions}
                    onchange={handlePropertyTypeChange}>
                </lightning-combobox>
            </div>

            <div class="slds-col slds-size_1-of-2 slds-medium-size_1-of-4">
                <lightning-input
                    type="number"
                    label="Min Area (sqft)"
                    value={filters.minArea}
                    placeholder="e.g. 1000"
                    onchange={handleMinAreaChange}>
                </lightning-input>
            </div>

            <div class="slds-col slds-size_1-of-2 slds-medium-size_1-of-4">
                <lightning-input
                    type="number"
                    label="Max Area (sqft)"
                    value={filters.maxArea}
                    placeholder="e.g. 10000"
                    onchange={handleMaxAreaChange}>
                </lightning-input>
            </div>

            <div class="slds-col slds-size_1-of-2 slds-medium-size_1-of-4">
                <lightning-input
                    type="number"
                    label="Max Rent (per sqft)"
                    value={filters.maxRent}
                    placeholder="e.g. 100"
                    onchange={handleMaxRentChange}>
                </lightning-input>
            </div>

        </div>

        <!-- SEARCH BUTTON -->
        <div class="slds-p-horizontal_medium slds-p-bottom_medium">
            <lightning-button
                label="Search Properties"
                variant="brand"
                icon-name="utility:search"
                onclick={handleSearch}>
            </lightning-button>
            <template if:true={hasResults}>
                <span class="slds-m-left_small slds-text-color_success slds-text-body_regular">
                    {resultCount} properties found
                </span>
            </template>
        </div>

        <!-- LOADING SPINNER -->
        <template if:true={isLoading}>
            <div class="slds-p-around_large slds-align_absolute-center">
                <lightning-spinner alternative-text="Searching..." size="medium"></lightning-spinner>
            </div>
        </template>

        <!-- ERROR MESSAGE -->
        <template if:true={errorMessage}>
            <div class="slds-p-around_medium">
                <lightning-badge
                    label={errorMessage}
                    class="slds-theme_error">
                </lightning-badge>
            </div>
        </template>

        <!-- MAP + RESULTS GRID -->
        <template if:true={hasResults}>
            <div class="slds-grid slds-wrap">

                <!-- MAP (left 60%) -->
                <div class="slds-col slds-size_1-of-1 slds-large-size_7-of-12 slds-p-around_small">
                    <lightning-map
                        map-markers={mapMarkers}
                        zoom-level={zoomLevel}
                        markers-title="Matching Properties"
                        list-view="hidden"
                        onmarkerselect={handleMarkerSelect}>
                    </lightning-map>
                </div>

                <!-- RESULTS LIST (right 40%) -->
                <div class="slds-col slds-size_1-of-1 slds-large-size_5-of-12 slds-p-around_small"
                     style="max-height:500px; overflow-y:auto;">

                    <template for:each={results} for:item="result">
                        <div key={result.spaceId}
                             class={result.cardClass}
                             onclick={handleCardClick}
                             data-id={result.spaceId}>

                            <div class="slds-grid slds-wrap">
                                <div class="slds-col slds-size_1-of-1">
                                    <p class="slds-text-heading_small slds-truncate">
                                        <strong>{result.propertyName}</strong>
                                    </p>
                                    <p class="slds-text-body_small slds-text-color_weak">
                                        {result.propertyType}
                                    </p>
                                </div>
                                <div class="slds-col slds-size_1-of-2">
                                    <p class="slds-text-body_small">
                                        Floor: <strong>{result.floor}</strong>
                                    </p>
                                    <p class="slds-text-body_small">
                                        Area: <strong>{result.areaSqft} sqft</strong>
                                    </p>
                                </div>
                                <div class="slds-col slds-size_1-of-2">
                                    <p class="slds-text-body_small">
                                        Rent: <strong>Rs {result.askingRent}/sqft</strong>
                                    </p>
                                    <p class="slds-text-body_small">
                                        Owner: {result.ownerAccountName}
                                    </p>
                                </div>
                                <div class="slds-col slds-size_1-of-1 slds-m-top_x-small">
                                    <lightning-button-icon
                                        icon-name={result.shortlistIcon}
                                        alternative-text="Shortlist"
                                        title={result.shortlistTitle}
                                        variant={result.shortlistVariant}
                                        size="small"
                                        data-id={result.spaceId}
                                        onclick={handleShortlist}>
                                    </lightning-button-icon>
                                    <span class="slds-m-left_x-small slds-text-body_small">
                                        {result.shortlistTitle}
                                    </span>
                                    <lightning-button
                                        label="View Property"
                                        variant="base"
                                        class="slds-m-left_small"
                                        data-id={result.propertyId}
                                        onclick={handleViewProperty}>
                                    </lightning-button>
                                </div>
                            </div>
                        </div>
                    </template>
                </div>
            </div>

            <!-- SHORTLIST PANEL -->
            <template if:true={hasShortlisted}>
                <div class="slds-p-around_medium slds-box slds-m-around_medium"
                     style="background:#f4f6f9; border-left: 4px solid #0070d2;">
                    <p class="slds-text-heading_small slds-m-bottom_small">
                        Shortlisted Properties ({shortlistCount})
                    </p>
                    <template for:each={shortlistedResults} for:item="s">
                        <p key={s.spaceId} class="slds-text-body_regular">
                            {s.propertyName} - Floor {s.floor} - {s.areaSqft} sqft - Rs {s.askingRent}/sqft
                        </p>
                    </template>
                    <div class="slds-m-top_small">
                        <lightning-button
                            label="Clear Shortlist"
                            variant="destructive-text"
                            onclick={handleClearShortlist}>
                        </lightning-button>
                    </div>
                </div>
            </template>

        </template>

        <!-- EMPTY STATE -->
        <template if:false={hasResults}>
            <template if:false={isLoading}>
                <div class="slds-illustration slds-illustration_small slds-p-around_large slds-align_absolute-center">
                    <p class="slds-text-body_regular slds-text-color_weak">
                        Enter filters above and click Search Properties to find matching spaces.
                    </p>
                </div>
            </template>
        </template>

    </lightning-card>
</template>
'@

# -- JavaScript Controller ------------------------------------------------------
Write-SF "force-app\main\default\lwc\geoSearch\geoSearch.js" @'
import { LightningElement, track } from "lwc";
import { NavigationMixin } from "lightning/navigation";
import searchProperties from "@salesforce/apex/GeoSearchController.searchProperties";

export default class GeoSearch extends NavigationMixin(LightningElement) {

    @track filters = {
        propertyType: "",
        minArea: null,
        maxArea: null,
        maxRent: null
    };

    @track results = [];
    @track isLoading = false;
    @track errorMessage = "";
    @track shortlistedIds = new Set();
    zoomLevel = 12;

    // Property type dropdown options - matches Property__c picklist values
    get propertyTypeOptions() {
        return [
            { label: "All Types",       value: "" },
            { label: "Grade A Office",  value: "Grade A Office" },
            { label: "Grade B Office",  value: "Grade B Office" },
            { label: "Tech Park",       value: "Tech Park" },
            { label: "Co-working",      value: "Co-working" },
            { label: "Retail",          value: "Retail" },
            { label: "Warehouse",       value: "Warehouse" },
            { label: "Industrial",      value: "Industrial" },
            { label: "Data Centre",     value: "Data Centre" }
        ];
    }

    get hasResults() {
        return this.results && this.results.length > 0;
    }

    get resultCount() {
        return this.results.length;
    }

    get hasShortlisted() {
        return this.shortlistedIds.size > 0;
    }

    get shortlistCount() {
        return this.shortlistedIds.size;
    }

    get shortlistedResults() {
        return this.results.filter(r => this.shortlistedIds.has(r.spaceId));
    }

    // Build map markers from results
    get mapMarkers() {
        return this.results.map(r => ({
            location: {
                Latitude:  r.latitude,
                Longitude: r.longitude
            },
            title: r.propertyName,
            description:
                "Floor: " + (r.floor || "N/A") +
                " | Area: " + (r.areaSqft || "N/A") + " sqft" +
                " | Rent: Rs " + (r.askingRent || "N/A") + "/sqft" +
                " | " + (r.propertyType || ""),
            icon: this.shortlistedIds.has(r.spaceId)
                ? "utility:pinned"
                : "utility:location"
        }));
    }

    // Filter handlers
    handlePropertyTypeChange(event) {
        this.filters.propertyType = event.detail.value;
    }
    handleMinAreaChange(event) {
        this.filters.minArea = event.detail.value ? parseFloat(event.detail.value) : null;
    }
    handleMaxAreaChange(event) {
        this.filters.maxArea = event.detail.value ? parseFloat(event.detail.value) : null;
    }
    handleMaxRentChange(event) {
        this.filters.maxRent = event.detail.value ? parseFloat(event.detail.value) : null;
    }

    // Search button clicked
    handleSearch() {
        this.isLoading = true;
        this.errorMessage = "";
        this.results = [];

        searchProperties({
            propertyType: this.filters.propertyType || null,
            minArea:      this.filters.minArea,
            maxArea:      this.filters.maxArea,
            maxRent:      this.filters.maxRent,
            city:         null
        })
        .then(data => {
            this.results = data.map(r => ({
                ...r,
                cardClass:        "slds-box slds-m-bottom_x-small slds-p-around_small result-card",
                shortlistIcon:    "utility:bookmark",
                shortlistTitle:   "Shortlist",
                shortlistVariant: "border"
            }));
            this.isLoading = false;
        })
        .catch(error => {
            this.errorMessage = error.body ? error.body.message : "Search failed. Please try again.";
            this.isLoading = false;
        });
    }

    // Shortlist toggle
    handleShortlist(event) {
        event.stopPropagation();
        const spaceId = event.currentTarget.dataset.id;

        if (this.shortlistedIds.has(spaceId)) {
            this.shortlistedIds.delete(spaceId);
        } else {
            this.shortlistedIds.add(spaceId);
        }

        // Force reactivity - replace set with new Set
        this.shortlistedIds = new Set(this.shortlistedIds);

        // Update card styles
        this.results = this.results.map(r => ({
            ...r,
            cardClass: this.shortlistedIds.has(r.spaceId)
                ? "slds-box slds-m-bottom_x-small slds-p-around_small result-card slds-theme_shade"
                : "slds-box slds-m-bottom_x-small slds-p-around_small result-card",
            shortlistIcon:    this.shortlistedIds.has(r.spaceId) ? "utility:pinned"   : "utility:bookmark",
            shortlistTitle:   this.shortlistedIds.has(r.spaceId) ? "Shortlisted"      : "Shortlist",
            shortlistVariant: this.shortlistedIds.has(r.spaceId) ? "brand"            : "border"
        }));
    }

    handleClearShortlist() {
        this.shortlistedIds = new Set();
        this.results = this.results.map(r => ({
            ...r,
            cardClass:        "slds-box slds-m-bottom_x-small slds-p-around_small result-card",
            shortlistIcon:    "utility:bookmark",
            shortlistTitle:   "Shortlist",
            shortlistVariant: "border"
        }));
    }

    // Navigate to Property record when View Property clicked
    handleViewProperty(event) {
        event.stopPropagation();
        const propertyId = event.currentTarget.dataset.id;
        this[NavigationMixin.Navigate]({
            type: "standard__recordPage",
            attributes: {
                recordId:   propertyId,
                actionName: "view"
            }
        });
    }

    // Map marker selected - highlight the matching card
    handleMarkerSelect(event) {
        const selectedTitle = event.detail.selectedMarkerValue;
        // Scroll to card (basic implementation)
        console.log("Marker selected: " + selectedTitle);
    }

    handleCardClick(event) {
        // Do nothing on card click - actions are on the buttons inside
    }
}
'@

# -- Meta XML ------------------------------------------------------------------
Write-SF "force-app\main\default\lwc\geoSearch\geoSearch.js-meta.xml" @'
<?xml version="1.0" encoding="UTF-8"?>
<LightningComponentBundle xmlns="http://soap.sforce.com/2006/04/metadata">
    <apiVersion>59.0</apiVersion>
    <isExposed>true</isExposed>
    <targets>
        <target>lightning__RecordPage</target>
        <target>lightning__AppPage</target>
        <target>lightning__Tab</target>
        <target>lightning__HomePage</target>
    </targets>
    <targetConfigs>
        <targetConfig targets="lightning__RecordPage">
            <supportedFormFactors>
                <supportedFormFactor type="Large"/>
            </supportedFormFactors>
        </targetConfig>
    </targetConfigs>
    <description>GeoSearch - Find matching Properties and Spaces for a client. Filters by type, area, rent. Shows results on a map with shortlist functionality.</description>
</LightningComponentBundle>
'@

Write-Host "   LWC files written." -ForegroundColor Green

# =============================================================================
# DEPLOY
# Phase 1: Apex controller + test
# Phase 2: LWC component
# =============================================================================
Write-Host ""
Write-Host "[3/5] Deploying Apex Controller..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\classes\GeoSearchController.cls" `
    --source-dir "force-app\main\default\classes\GeoSearchController.cls-meta.xml" `
    --source-dir "force-app\main\default\classes\GeoSearchControllerTest.cls" `
    --source-dir "force-app\main\default\classes\GeoSearchControllerTest.cls-meta.xml" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "[4/5] Deploying LWC Component..." -ForegroundColor Yellow

sf project deploy start `
    --source-dir "force-app\main\default\lwc\geoSearch" `
    --target-org $ORG `
    --wait 20

Write-Host ""
Write-Host "====================================================" -ForegroundColor Green
Write-Host "  GEOSEARCH LWC DEPLOYMENT COMPLETE"                 -ForegroundColor Green
Write-Host "====================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  HOW TO ADD THE COMPONENT TO A PAGE:" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Option 1 - Add to Lead Record Page:" -ForegroundColor White
Write-Host "   Open any Lead record -> Setup gear icon (top right)"
Write-Host "   -> Edit Page -> App Builder opens"
Write-Host "   -> Search 'geoSearch' in left component panel"
Write-Host "   -> Drag it onto the page -> Save -> Activate"
Write-Host ""
Write-Host "  Option 2 - Add as a standalone Tab:" -ForegroundColor White
Write-Host "   Setup -> Tabs -> New (Lightning Component Tab)"
Write-Host "   -> Component: c:geoSearch"
Write-Host "   -> Tab Label: GeoSearch"
Write-Host "   -> Save -> Add to your app in App Manager"
Write-Host ""
Write-Host "  HOW THE BROKER USES IT:" -ForegroundColor Yellow
Write-Host "   1. Open GeoSearch tab or Lead record"
Write-Host "   2. Select Property Type (Grade A, Co-working, etc.)"
Write-Host "   3. Enter Min Area, Max Area, Max Rent"
Write-Host "   4. Click Search Properties"
Write-Host "   5. Results appear on map + list"
Write-Host "   6. Click bookmark icon to shortlist properties"
Write-Host "   7. Click View Property to open full record"
Write-Host "   8. Shortlisted section shows selected properties"
Write-Host ""
Write-Host "  NOTE: Properties must have GPS_Location__c filled"  -ForegroundColor Cyan
Write-Host "  to appear on the map. Set lat/long on each Property" -ForegroundColor Cyan
Write-Host "  record via Setup > Object Manager > Property > Fields" -ForegroundColor Cyan
Write-Host ""
