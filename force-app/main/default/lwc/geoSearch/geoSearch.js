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