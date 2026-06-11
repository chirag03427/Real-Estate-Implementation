@isTest
private class ProposalAcceptedHandlerTest {

    static Account createAccount(String name) {
        Account acc = new Account(Name = name);
        insert acc;
        return acc;
    }

    static Property__c createProperty(Id ownerId) {
        Property__c prop = new Property__c(
            Name             = 'Test Tower',
            Property_Type__c = 'Grade A Office',
            Status__c        = 'Active',
            Owner_Account__c = ownerId
        );
        insert prop;
        return prop;
    }

    static Space__c createSpace(Id propertyId) {
        Space__c sp = new Space__c(
            Property__c      = propertyId,
            Floor__c         = 5,
            Area_sqft__c     = 4000,
            Asking_Rent__c   = 85,
            Space_Status__c  = 'Vacant'
        );
        insert sp;
        return sp;
    }

    static Deal__c createDeal(String stage) {
        Deal__c d = new Deal__c(
            Name          = 'Test Deal',
            Deal_Stage__c = stage,
            Probability__c = 50
        );
        insert d;
        return d;
    }

    @isTest
    static void testAcceptedProposalCreatesLease() {
        Account landlord = createAccount('Test Landlord');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 85,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        List<Lease__c> leases = [
            SELECT Id, Monthly_Rent__c, Lease_Status__c,
                   Space__c, Property__c, Source_Proposal__c
            FROM Lease__c
            WHERE Source_Proposal__c = :prop.Id
        ];
        System.assertEquals(1, leases.size(), 'One Lease should be created');
        System.assertEquals(85, leases[0].Monthly_Rent__c, 'Rent copied from proposal');
        System.assertEquals(space.Id, leases[0].Space__c, 'Space linked correctly');
        System.assertEquals(property.Id, leases[0].Property__c, 'Property linked correctly');
    }

    @isTest
    static void testAcceptedProposalAdvancesDealStage() {
        Account landlord = createAccount('Landlord 2');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 90,
            Lease_Term_Months__c = 24,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Deal__c updatedDeal = [SELECT Deal_Stage__c, Probability__c FROM Deal__c WHERE Id = :deal.Id];
        System.assertEquals('Legal & Documentation', updatedDeal.Deal_Stage__c,
            'Deal should advance to Legal & Documentation');
        System.assertEquals(80, updatedDeal.Probability__c, 'Probability should be 80%');
    }

    @isTest
    static void testAcceptedProposalUpdatesSpaceStatus() {
        Account landlord = createAccount('Landlord 3');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 75,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Space__c updatedSpace = [SELECT Space_Status__c FROM Space__c WHERE Id = :space.Id];
        System.assertEquals('Under Offer', updatedSpace.Space_Status__c,
            'Space should be Under Offer');
    }

    @isTest
    static void testAcceptedUpdatesAvailabilityStatus() {
        Account landlord = createAccount('Landlord 4');
        Property__c property = createProperty(landlord.Id);
        Space__c space = createSpace(property.Id);
        Deal__c deal = createDeal('Proposal Sent');

        Availability__c av = new Availability__c(
            Space__c               = space.Id,
            Availability_Status__c = 'Available Now',
            Available_From__c      = Date.today()
        );
        insert av;

        Proposal__c prop = new Proposal__c(
            Deal__c              = deal.Id,
            Space__c             = space.Id,
            Proposal_Status__c   = 'Sent to Client',
            Proposed_Rent__c     = 80,
            Lease_Term_Months__c = 36,
            Lock_In_Period__c    = 12
        );
        insert prop;

        Test.startTest();
        prop.Proposal_Status__c = 'Accepted';
        update prop;
        Test.stopTest();

        Availability__c updated = [SELECT Availability_Status__c FROM Availability__c WHERE Id = :av.Id];
        System.assertEquals('Under Offer', updated.Availability_Status__c,
            'Availability should be Under Offer');
    }
}