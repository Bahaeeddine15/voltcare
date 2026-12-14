trigger CaseNotificationTrigger on Case (after insert, after update) {
    NotificationTicketHandler.traiter(
        Trigger.new,
        Trigger.isUpdate ? Trigger.oldMap : null
    );
}
