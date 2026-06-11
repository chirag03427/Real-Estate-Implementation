global class LeadInactivityScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        createFollowUpTasksForInactiveLeads();
    }

    private static void createFollowUpTasksForInactiveLeads() {
        Date cutoffDate = Date.today().addDays(-7);

        List<Lead> inactiveLeads = [
            SELECT Id, FirstName, LastName, OwnerId, Phone, Email,
                   Status, LastActivityDate
            FROM Lead
            WHERE IsConverted = false
            AND Status IN ('Open - Not Contacted', 'Working - Contacted')
            AND (
                LastActivityDate < :cutoffDate
                OR LastActivityDate = null
            )
        ];

        if (inactiveLeads.isEmpty()) {
            System.debug('LeadInactivityScheduler: No inactive leads found today.');
            return;
        }

        List<Task> tasksToCreate = new List<Task>();

        for (Lead lead : inactiveLeads) {
            Task t = new Task();
            t.Subject      = 'No contact in 7 days - follow up now: '
                           + lead.FirstName + ' ' + lead.LastName;
            t.WhoId        = lead.Id;
            t.OwnerId      = lead.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today();
            t.Description  = 'This lead has had no activity for 7 or more days. '
                           + 'Last Activity: '
                           + (lead.LastActivityDate != null
                                ? String.valueOf(lead.LastActivityDate)
                                : 'Never')
                           + '. Phone: '
                           + (lead.Phone != null ? lead.Phone : 'Not provided')
                           + '. Please follow up immediately.';
            t.CallType     = 'Outbound';
            tasksToCreate.add(t);
        }

        if (!tasksToCreate.isEmpty()) {
            try {
                insert tasksToCreate;
                System.debug('LeadInactivityScheduler: Created '
                    + tasksToCreate.size() + ' follow-up tasks.');
            } catch (DmlException e) {
                System.debug('LeadInactivityScheduler: Task insert failed: '
                    + e.getMessage());
            }
        }
    }
}