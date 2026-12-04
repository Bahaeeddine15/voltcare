@IsTest
private class PurgeHistoriqueTest {

    private static Borne__c creerBorneTest() {
        Station__c station = TestDataFactory.creerStation(
            'ST-PURGE',
            'Marrakech',
            null
        );

        return TestDataFactory.creerBorne(
            'BR-PURGE-001',
            station.Id
        );
    }

    private static Mesure_Borne__c creerMesure(
        Id borneId,
        String messageId,
        Datetime periodeFin
    ) {
        return new Mesure_Borne__c(
            Borne__c = borneId,
            Message_Id__c = messageId,
            Periode_Debut__c = periodeFin.addMinutes(-15),
            Periode_Fin__c = periodeFin,
            Nb_Mesures__c = 5,
            Energie_Wh__c = 1200,
            Puissance_Moy_W__c = 800,
            Temperature_Moy_C__c = 30,
            Temperature_Max_C__c = 35,
            Tension_Moy_V__c = 230
        );
    }

    private static Integration_Log__c creerLogTest() {
        return new Integration_Log__c(
            Niveau__c = 'ERREUR',
            Source__c = 'PASSERELLE',
            Type_Evenement__c = 'TEST',
            Code_borne__c = 'BR-PURGE-001',
            Message__c = 'Log de test',
            Contenu__c = '{"test":true}'
        );
    }

    @IsTest
    static void purgeMesuresSupprimeAnciennesEtConserveRecentes() {
        Borne__c borne = creerBorneTest();

        Datetime maintenant = Datetime.now();

        Mesure_Borne__c ancienne = creerMesure(
            borne.Id,
            'PURGE-OLD-000000000000000000000001',
            maintenant.addHours(-80)
        );

        Mesure_Borne__c recente = creerMesure(
            borne.Id,
            'PURGE-NEW-000000000000000000000002',
            maintenant.addHours(-2)
        );

        insert new List<Mesure_Borne__c>{ ancienne, recente };

        Test.startTest();
        Database.executeBatch(
            new PurgeMesuresBatch(),
            200
        );
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Mesure_Borne__c WHERE Id = :ancienne.Id],
            'Une mesure de plus de 72 heures doit être supprimée.'
        );

        System.assertEquals(
            1,
            [SELECT COUNT() FROM Mesure_Borne__c WHERE Id = :recente.Id],
            'Une mesure récente doit être conservée.'
        );
    }

    @IsTest
    static void purgeLogsSupprimeAnciensEtConserveRecents() {
        Integration_Log__c ancien = creerLogTest();
        Integration_Log__c recent = creerLogTest();

        insert new List<Integration_Log__c>{ ancien, recent };

        Test.setCreatedDate(
            ancien.Id,
            Datetime.now().addDays(-8)
        );

        Test.setCreatedDate(
            recent.Id,
            Datetime.now().addDays(-1)
        );

        Test.startTest();
        Database.executeBatch(
            new PurgeLogsBatch(),
            200
        );
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Integration_Log__c WHERE Id = :ancien.Id],
            'Un log de plus de 7 jours doit être supprimé.'
        );

        System.assertEquals(
            1,
            [SELECT COUNT() FROM Integration_Log__c WHERE Id = :recent.Id],
            'Un log récent doit être conservé.'
        );
    }

    @IsTest
    static void planificationQuotidienneEstEnregistree() {
        String cron = '0 0 2 * * ?';

        String jobId = System.schedule(
            'Test Purge Historique VoltCare',
            cron,
            new PurgeHistorique()
        );

        CronTrigger job = [
            SELECT Id, CronExpression, State
            FROM CronTrigger
            WHERE Id = :jobId
        ];

        System.assertEquals(
            cron,
            job.CronExpression,
            'La purge doit être programmée chaque jour à 2 h.'
        );

        System.assertEquals(
            'WAITING',
            job.State,
            'La tâche planifiée doit être en attente de sa prochaine exécution.'
        );
    }
}
