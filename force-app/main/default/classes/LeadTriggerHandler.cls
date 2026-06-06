public class LeadTriggerHandler {

    public static void onAfterInsert(List<Lead> newLeads) {
        sendWelcomeEmails(newLeads);
        createBrokerCallTasks(newLeads);
    }

    private static void sendWelcomeEmails(List<Lead> leads) {
        List<EmailTemplate> templates = [
            SELECT Id FROM EmailTemplate WHERE Name = 'Lead Welcome Email' LIMIT 1
        ];
        if (templates.isEmpty()) {
            System.debug('LeadTriggerHandler: Email template not found. Skipping.');
            return;
        }
        Id templateId = templates[0].Id;

        List<OrgWideEmailAddress> orgEmails = [SELECT Id FROM OrgWideEmailAddress LIMIT 1];

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        for (Lead lead : leads) {
            if (String.isBlank(lead.Email)) continue;

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTemplateId(templateId);
            mail.setTargetObjectId(lead.Id);
            mail.setToAddresses(new List<String>{ lead.Email });
            mail.setSaveAsActivity(false);
            if (!orgEmails.isEmpty()) {
                mail.setOrgWideEmailAddressId(orgEmails[0].Id);
            }
            emails.add(mail);
        }
        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
            } catch (Exception e) {
                System.debug('LeadTriggerHandler: Email send error: ' + e.getMessage());
            }
        }
    }

    private static void createBrokerCallTasks(List<Lead> leads) {
        List<Task> tasks = new List<Task>();
        for (Lead lead : leads) {
            Task t = new Task();
            t.Subject      = 'Call client within 24 hours - ' + lead.FirstName + ' ' + lead.LastName;
            t.WhoId        = lead.Id;
            t.OwnerId      = lead.OwnerId;
            t.Status       = 'Not Started';
            t.Priority     = 'High';
            t.ActivityDate = Date.today().addDays(1);
            t.Description  = 'New lead. Client has received welcome email. Call ' + lead.FirstName
                           + ' at ' + (lead.Phone != null ? lead.Phone : '[no phone]')
                           + ' to discuss CRE requirements.';
            t.CallType     = 'Outbound';
            tasks.add(t);
        }
        if (!tasks.isEmpty()) {
            try {
                insert tasks;
            } catch (DmlException e) {
                System.debug('LeadTriggerHandler: Task insert error: ' + e.getMessage());
            }
        }
    }
}