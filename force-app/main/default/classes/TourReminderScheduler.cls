global class TourReminderScheduler implements Schedulable {

    global void execute(SchedulableContext sc) {
        sendTourReminders();
    }

    private static void sendTourReminders() {
        // Find Tours happening in the next 24-25 hours
        // (25 hour window catches tours even if scheduler runs slightly late)
        DateTime windowStart = System.now().addHours(23);
        DateTime windowEnd   = System.now().addHours(25);

        List<Tour__c> upcomingTours = [
            SELECT Id, Name, Tour_Date__c, Attendees__c,
                   Spaces_Shown__c,
                   OwnerId,
                   Owner.Email,
                   Owner.FirstName,
                   Deal__c,
                   Deal__r.Name
            FROM Tour__c
            WHERE Tour_Date__c >= :windowStart
            AND   Tour_Date__c <= :windowEnd
        ];

        if (upcomingTours.isEmpty()) {
            System.debug('TourReminderScheduler: No tours in next 24 hours.');
            return;
        }

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        for (Tour__c tour : upcomingTours) {
            if (String.isBlank(tour.Owner.Email)) continue;

            // Broker reminder email
            Messaging.SingleEmailMessage brokerEmail = new Messaging.SingleEmailMessage();
            brokerEmail.setToAddresses(new List<String>{ tour.Owner.Email });
            brokerEmail.setSubject('Reminder: Site Visit Tomorrow - ' + tour.Name);
            brokerEmail.setPlainTextBody(
                'Hi ' + tour.Owner.FirstName + ',\n\n' +
                'This is a reminder that you have a site visit scheduled for tomorrow.\n\n' +
                'Tour: ' + tour.Name + '\n' +
                'Date: ' + String.valueOf(tour.Tour_Date__c) + '\n' +
                'Deal: ' + (tour.Deal__r != null ? tour.Deal__r.Name : 'N/A') + '\n' +
                'Attendees: ' + (tour.Attendees__c != null ? tour.Attendees__c : 'Not set') + '\n' +
                'Spaces: ' + (tour.Spaces_Shown__c != null ? tour.Spaces_Shown__c : 'Not set') + '\n\n' +
                'Please confirm all arrangements are in place.\n\n' +
                'JLL x Rethink CRM'
            );
            brokerEmail.setSaveAsActivity(false);
            emails.add(brokerEmail);
        }

        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
                System.debug('TourReminderScheduler: Sent '
                    + emails.size() + ' reminder emails.');
            } catch (Exception e) {
                System.debug('TourReminderScheduler: Email error: ' + e.getMessage());
            }
        }
    }
}