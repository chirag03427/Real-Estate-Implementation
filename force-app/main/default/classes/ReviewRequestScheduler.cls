global class ReviewRequestScheduler implements Schedulable {

    private String tenantEmail;
    private String tenantFirstName;
    private String propertyName;

    global ReviewRequestScheduler(
        String tenantEmail,
        String tenantFirstName,
        String propertyName
    ) {
        this.tenantEmail     = tenantEmail;
        this.tenantFirstName = tenantFirstName;
        this.propertyName    = propertyName;
    }

    global void execute(SchedulableContext sc) {
        if (String.isBlank(tenantEmail)) return;

        Messaging.SingleEmailMessage reviewEmail = new Messaging.SingleEmailMessage();
        reviewEmail.setToAddresses(new List<String>{ tenantEmail });
        reviewEmail.setSubject('How was your experience? - JLL x Rethink');
        reviewEmail.setPlainTextBody(
            'Dear ' + tenantFirstName + ',\n\n' +
            'We hope your move-in at ' + propertyName + ' has gone smoothly.\n\n' +
            'We would love to hear about your experience working with the JLL x Rethink team. ' +
            'Your feedback helps us serve our clients better.\n\n' +
            'Please take 2 minutes to share your thoughts by replying to this email.\n\n' +
            'Thank you for choosing JLL x Rethink.\n\n' +
            'Warm regards,\n' +
            'JLL x Rethink CRE Team'
        );
        reviewEmail.setSaveAsActivity(false);

        try {
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ reviewEmail }, false);
        } catch (Exception e) {
            System.debug('ReviewRequestScheduler: Email error: ' + e.getMessage());
        }
    }
}