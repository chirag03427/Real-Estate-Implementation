@isTest
private class LeaseTriggerHandlerTest {

    @isTest
    static void testLeaseInsertUpdatesDocuSignStatus() {
        Account landlord = new Account(Name = 'DocuSign Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'DocuSign Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        Space__c space = new Space__c(
            Property__c      = prop.Id,
            Floor__c         = 2,
            Area_sqft__c     = 3000,
            Asking_Rent__c   = 80,
            Space_Status__c  = 'Vacant'
        );
        insert space;

        Test.startTest();
        Lease__c lease = new Lease__c(
            Property__c      = prop.Id,
            Space__c         = space.Id,
            Monthly_Rent__c  = 240000,
            Lease_Start__c   = Date.today(),
            Lease_End__c     = Date.today().addMonths(36),
            Lease_Status__c  = 'Draft',
            DocuSign_Status__c = 'Not Sent',
            Renewal_Status__c  = 'Not Yet Due'
        );
        insert lease;
        Test.stopTest();

        Lease__c updated = [
            SELECT DocuSign_Status__c, Lease_Status__c FROM Lease__c WHERE Id = :lease.Id
        ];
        System.assertEquals('Sent for Signature', updated.DocuSign_Status__c,
            'DocuSign status should update to Sent for Signature');
        System.assertEquals('Active', updated.Lease_Status__c,
            'Lease status should become Active');
    }

    @isTest
    static void testBulkLeaseInsert() {
        Account landlord = new Account(Name = 'Bulk Landlord');
        insert landlord;

        Property__c prop = new Property__c(
            Name             = 'Bulk Tower',
            Property_Type__c = 'Grade B Office',
            Status__c        = 'Active',
            Owner_Account__c = landlord.Id
        );
        insert prop;

        List<Space__c> spaces = new List<Space__c>();
        for (Integer i = 0; i < 5; i++) {
            spaces.add(new Space__c(
                Property__c     = prop.Id,
                Floor__c        = i + 1,
                Area_sqft__c    = 2000,
                Asking_Rent__c  = 70,
                Space_Status__c = 'Vacant'
            ));
        }
        insert spaces;

        List<Lease__c> leases = new List<Lease__c>();
        for (Space__c sp : spaces) {
            leases.add(new Lease__c(
                Property__c      = prop.Id,
                Space__c         = sp.Id,
                Monthly_Rent__c  = 140000,
                Lease_Start__c   = Date.today(),
                Lease_End__c     = Date.today().addMonths(24),
                Lease_Status__c  = 'Draft',
                DocuSign_Status__c = 'Not Sent',
                Renewal_Status__c  = 'Not Yet Due'
            ));
        }

        Test.startTest();
        insert leases;
        Test.stopTest();

        List<Lease__c> updated = [
            SELECT DocuSign_Status__c FROM Lease__c
            WHERE Id IN :new Map<Id, Lease__c>(leases).keySet()
        ];
        for (Lease__c l : updated) {
            System.assertEquals('Sent for Signature', l.DocuSign_Status__c,
                'All leases should be Sent for Signature');
        }
    }
}