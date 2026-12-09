trigger CaseNotificationTrigger on Case (after update) {
    NotificationTicketHandler.traiter(
        Trigger.new,
        Trigger.oldMap
    );
}
