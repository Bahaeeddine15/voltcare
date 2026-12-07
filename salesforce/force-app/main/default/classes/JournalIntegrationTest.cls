@IsTest
private class JournalIntegrationTest {

    @IsTest
    static void testCreationJournal() {

        Integration_Log__c journal = JournalIntegration.creer(
            'PASSERELLE',
            'ERREUR',
            'Erreur de connexion',
            '{"error":"timeout"}',
            'MRK-001',
            'STATUT',
            500
        );

        System.assertEquals('PASSERELLE', journal.Source__c);
        System.assertEquals('ERREUR', journal.Niveau__c);
        System.assertEquals('Erreur de connexion', journal.Message__c);
        System.assertEquals('MRK-001', journal.Code_Borne__c);
        System.assertEquals('STATUT', journal.Type_Evenement__c);
        System.assertEquals(500, journal.Code_HTTP__c);
    }

    @IsTest
    static void testEnregistrementJournal() {

        List<Integration_Log__c> journaux = new List<Integration_Log__c>{
            JournalIntegration.creer(
                'PASSERELLE', 'ERREUR',
                'Message invalide', null,
                'MRK-001', 'STATUT', null
            ),
            JournalIntegration.creer(
                'API_IA', 'INFO',
                'Prediction effectuee', null,
                'CAS-001', 'POST /v1/predict', 200
            )
        };

        Test.startTest();
        JournalIntegration.enregistrer(journaux);
        Test.stopTest();

        List<Integration_Log__c> resultat = [
            SELECT Source__c, Niveau__c, Message__c
            FROM Integration_Log__c
        ];

        System.assertEquals(2, resultat.size());
    }

    @IsTest
    static void testLimitesChamps() {

        Integration_Log__c journal = JournalIntegration.creer(
            'PASSERELLE',
            'ERREUR',
            'X'.repeat(5100),
            'Y'.repeat(33000),
            'CODE-BORNE-TROP-LONG-001',
            'EVENEMENT-BEAUCOUP-TROP-LONG-001',
            null
        );

        System.assertEquals(5000, journal.Message__c.length());
        System.assertEquals(32768, journal.Contenu__c.length());
        System.assertEquals(20, journal.Code_Borne__c.length());
        System.assertEquals(30, journal.Type_Evenement__c.length());
    }

    @IsTest
    static void testListeVide() {

        Test.startTest();

        JournalIntegration.enregistrer(
            new List<Integration_Log__c>()
        );
        JournalIntegration.enregistrer(null);

        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM Integration_Log__c]
        );
    }
}