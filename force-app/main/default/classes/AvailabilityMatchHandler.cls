public class AvailabilityMatchHandler {

    public static void onAfterInsert(List<Availability__c> newAvailabilities) {
        matchAvailabilitiesToRequirements(newAvailabilities);
    }

    private static void matchAvailabilitiesToRequirements(
        List<Availability__c> availabilities
    ) {
        // Step 1: Only process records with Status = Available Now
        List<Id> spaceIds = new List<Id>();
        Map<Id, Availability__c> spaceIdToAvailability = new Map<Id, Availability__c>();

        for (Availability__c av : availabilities) {
            if (av.Availability_Status__c == 'Available Now'
                    && av.Space__c != null) {
                spaceIds.add(av.Space__c);
                spaceIdToAvailability.put(av.Space__c, av);
            }
        }

        if (spaceIds.isEmpty()) return;

        // Step 2: Fetch Space + Property details for matching
        List<Space__c> spaces = [
            SELECT Id, Name, Area_sqft__c, Asking_Rent__c, Space_Status__c,
                   Floor__c,
                   Property__c,
                   Property__r.Name,
                   Property__r.Property_Type__c,
                   Property__r.GPS_Location__Latitude__s,
                   Property__r.GPS_Location__Longitude__s
            FROM Space__c
            WHERE Id IN :spaceIds
        ];

        if (spaces.isEmpty()) return;

        // Step 3: Fetch all open Space Requirements
        List<Space_Requirement__c> requirements = [
            SELECT Id, Name,
                   Min_Size__c, Max_Size__c,
                   Budget_Min__c, Budget_Max__c,
                   Preferred_Micromarket__c,
                   Property_Type__c,
                   Occupancy_Date__c,
                   Lead__c,
                   Lead__r.FirstName,
                   Lead__r.LastName,
                   Lead__r.OwnerId,
                   OwnerId
            FROM Space_Requirement__c
            WHERE Lead__c != null
        ];

        if (requirements.isEmpty()) {
            System.debug('AvailabilityMatchHandler: No open requirements found.');
            return;
        }

        // Step 4: Match each space against each requirement
        List<Task> tasksToCreate = new List<Task>();

        for (Space__c space : spaces) {
            Availability__c avail = spaceIdToAvailability.get(space.Id);

            for (Space_Requirement__c req : requirements) {

                // CHECK 1: Area match
                // Space area must be within client min-max range
                if (req.Min_Size__c != null && space.Area_sqft__c != null
                        && space.Area_sqft__c < req.Min_Size__c) continue;

                if (req.Max_Size__c != null && space.Area_sqft__c != null
                        && space.Area_sqft__c > req.Max_Size__c) continue;

                // CHECK 2: Budget match
                // Asking rent per sqft must be within client max budget per sqft
                // Budget_Max__c on requirement = total monthly budget
                // We compare: space.Asking_Rent__c * space.Area_sqft__c <= req.Budget_Max__c
                if (req.Budget_Max__c != null
                        && space.Asking_Rent__c != null
                        && space.Area_sqft__c != null) {
                    Decimal totalMonthlyRent = space.Asking_Rent__c * space.Area_sqft__c;
                    if (totalMonthlyRent > req.Budget_Max__c) continue;
                }

                // CHECK 3: Property Type match
                // Only check if requirement has a type set
                if (String.isNotBlank(req.Property_Type__c)
                        && String.isNotBlank(space.Property__r.Property_Type__c)) {
                    if (space.Property__r.Property_Type__c != req.Property_Type__c) continue;
                }

                // CHECK 4: Location match (loose - substring match)
                // If requirement has a preferred micromarket, check if property
                // name or location contains that text
                if (String.isNotBlank(req.Preferred_Micromarket__c)
                        && String.isNotBlank(space.Property__r.Name)) {
                    String reqLocation = req.Preferred_Micromarket__c.toLowerCase();
                    String propName    = space.Property__r.Name.toLowerCase();
                    if (!propName.contains(reqLocation)
                            && !reqLocation.contains(propName)) {
                        // Location does not match - skip
                        // Note: loose match - if broker leaves location blank, skip check
                        continue;
                    }
                }

                // MATCH FOUND - build broker notification Task
                String clientName = '';
                Id taskOwner = req.OwnerId; // default to requirement owner

                if (req.Lead__r != null) {
                    clientName = req.Lead__r.FirstName + ' ' + req.Lead__r.LastName;
                    taskOwner  = req.Lead__r.OwnerId; // assign to lead owner (broker)
                }

                Task t = new Task();
                t.Subject = 'New property matches your client requirement - review and present';
                t.OwnerId = taskOwner;

                // Link Task to the Lead so it appears in Lead activity
                if (req.Lead__c != null) {
                    t.WhoId = req.Lead__c;
                }

                // Link Task to the Space record via WhatId
                t.WhatId       = space.Id;
                t.Status       = 'Not Started';
                t.Priority     = 'High';
                t.ActivityDate = Date.today().addDays(1);
                t.Description  =
                    'MATCH FOUND\n\n' +
                    'Client: ' + clientName + '\n' +
                    'Requirement: ' + req.Name + '\n' +
                    'Client Budget: Rs ' + (req.Budget_Max__c != null
                        ? String.valueOf(req.Budget_Max__c) : 'Not set') + '/month\n' +
                    'Client Area: ' + (req.Min_Size__c != null
                        ? String.valueOf(req.Min_Size__c) : '0')
                        + ' to ' + (req.Max_Size__c != null
                        ? String.valueOf(req.Max_Size__c) : 'open') + ' sqft\n' +
                    'Client Location: ' + (req.Preferred_Micromarket__c != null
                        ? req.Preferred_Micromarket__c : 'Any') + '\n\n' +
                    'Matched Property: ' + space.Property__r.Name + '\n' +
                    'Space: ' + space.Name +
                        ' | Floor ' + (space.Floor__c != null
                            ? String.valueOf(Integer.valueOf(space.Floor__c)) : 'N/A') + '\n' +
                    'Area: ' + (space.Area_sqft__c != null
                        ? String.valueOf(space.Area_sqft__c) : 'N/A') + ' sqft\n' +
                    'Asking Rent: Rs ' + (space.Asking_Rent__c != null
                        ? String.valueOf(space.Asking_Rent__c) : 'N/A') + ' per sqft\n' +
                    'Total Monthly Rent: Rs ' + (space.Asking_Rent__c != null
                            && space.Area_sqft__c != null
                        ? String.valueOf(space.Asking_Rent__c * space.Area_sqft__c) : 'N/A') + '\n\n' +
                    'Action: Contact the client, arrange a site visit, and present this option.';

                tasksToCreate.add(t);
            }
        }

        if (tasksToCreate.isEmpty()) {
            System.debug('AvailabilityMatchHandler: No matches found.');
            return;
        }

        // Step 5: Insert all Tasks in one DML (bulkified)
        try {
            insert tasksToCreate;
            System.debug('AvailabilityMatchHandler: Created '
                + tasksToCreate.size() + ' match notification tasks.');
        } catch (DmlException e) {
            System.debug('AvailabilityMatchHandler: Task insert error: '
                + e.getMessage());
        }
    }
}