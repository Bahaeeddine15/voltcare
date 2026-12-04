public with sharing class PurgeMesuresBatch
    implements Database.Batchable<SObject> {

    public Database.QueryLocator start(Database.BatchableContext context) {
        Datetime limite = Datetime.now().addHours(-72);

        return Database.getQueryLocator([
            SELECT Id
            FROM Mesure_Borne__c
            WHERE Periode_Fin__c < :limite
        ]);
    }

    public void execute(
        Database.BatchableContext context,
        List<SObject> scope
    ) {
        Database.delete(scope, false);
    }

    public void finish(Database.BatchableContext context) {
    }
}
