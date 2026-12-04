public with sharing class PurgeLogsBatch
    implements Database.Batchable<SObject> {

    public Database.QueryLocator start(Database.BatchableContext context) {
        Datetime limite = Datetime.now().addDays(-7);

        return Database.getQueryLocator([
            SELECT Id
            FROM Integration_Log__c
            WHERE CreatedDate < :limite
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
