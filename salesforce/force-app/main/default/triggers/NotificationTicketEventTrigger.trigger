trigger NotificationTicketEventTrigger on Notification_Ticket__e (after insert) {
    NotificationTelegram.recevoir(Trigger.new);
}
