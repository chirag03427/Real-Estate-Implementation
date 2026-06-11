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