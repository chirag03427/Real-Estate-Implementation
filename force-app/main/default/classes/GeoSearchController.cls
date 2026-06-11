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