trigger BorneEventTrigger on Borne_Event__e (after insert) {
    BorneEventHandler.handle(Trigger.new);
}
