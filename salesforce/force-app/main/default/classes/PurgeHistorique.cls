public with sharing class PurgeHistorique implements Schedulable {

    public void execute(SchedulableContext context) {
        Database.executeBatch(new PurgeMesuresBatch(), 200);
        Database.executeBatch(new PurgeLogsBatch(), 200);
    }
}
