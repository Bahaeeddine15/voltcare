
@IsTest
private class QualificationSignalementServiceTest {

    @IsTest
    static void testConfirmerSignalement() {

        User technicien =
            TestDataFactory.creerTechnicien('v105t');

        User responsable =
            TestDataFactory.creerResponsable('v105r');

        Group fileQualification = [
            SELECT Id
            FROM Group
            WHERE DeveloperName = 'Qualification_des_signalements'
            AND Type = 'Queue'
            LIMIT 1
        ];

        // Autoriser le responsable à accéder à la file.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new GroupMember(
                GroupId = fileQualification.Id,
                UserOrGroupId = responsable.Id
            );
        }


            Station__c station = TestDataFactory.creerStation(
                'ST-VC105',
                'Marrakech',
                technicien.Id
            );

            Borne__c borne = TestDataFactory.creerBorne(
                'B-VC105',
                station.Id
            );

            Contact client = TestDataFactory.creerClient(
                'Client VC105',
                'RFID-VC105'
            );

            Case ticket = new Case(
                Subject = 'Test confirmation VC-105',
                Type = 'Signalement',
                Origin = 'Portail client',
                Status = 'À qualifier',
                Priority = 'Low',
                ContactId = client.Id,
                Borne__c = borne.Id,
                OwnerId = fileQualification.Id
            );

            insert ticket;
            System.runAs(responsable) {
            Test.startTest();
            QualificationSignalementService.confirmer(ticket.Id);
            Test.stopTest();
            }
            Case resultat = [
                SELECT Status, OwnerId
                FROM Case
                WHERE Id = :ticket.Id
            ];

            System.assertEquals(
                'Nouveau',
                resultat.Status
            );

            System.assertEquals(
                technicien.Id,
                resultat.OwnerId,
                'Le ticket doit être affecté au technicien.'
            );
    }

    @IsTest
    static void testRejeterSignalement() {
        User responsable =
            TestDataFactory.creerResponsable('v105x');
        Contact client = TestDataFactory.creerClient(
            'Client VC105 rejet',
            'RFID-VC105R'
        );
        client.OwnerId = responsable.Id;
        client.Nb_Signalements_Non_Fondes__c = 2;
        update client;
        Case ticket = new Case(
            Subject = 'Test rejet VC-105',
            Type = 'Signalement',
            Origin = 'Portail client',
            Status = 'À qualifier',
            Priority = 'Low',
            ContactId = client.Id,
            OwnerId = responsable.Id
        );
        insert ticket;

        System.runAs(responsable) {
            Test.startTest();
            QualificationSignalementService.rejeter(ticket.Id);
            Test.stopTest();
        }

        Case resultat = [
            SELECT Status, Resolution__c
            FROM Case
            WHERE Id = :ticket.Id
        ];
        Contact clientMisAJour = [
            SELECT Nb_Signalements_Non_Fondes__c, Client_A_Verifier__c
            FROM Contact
            WHERE Id = :client.Id
        ];

        System.assertEquals('Clôturé', resultat.Status);
        System.assertEquals('Non reproduit', resultat.Resolution__c);
        System.assertEquals(
            3,
            clientMisAJour.Nb_Signalements_Non_Fondes__c
        );
        System.assertEquals(true, clientMisAJour.Client_A_Verifier__c);
    }

    @IsTest
    static void testConfirmerSansIdentifiant() {
        User responsable =
            TestDataFactory.creerResponsable('v105n');
        Boolean erreurLevee = false;

        System.runAs(responsable) {
            try {
                QualificationSignalementService.confirmer(null);
            } catch (AuraHandledException exceptionAttendue) {
                erreurLevee = true;
            }
        }

        System.assert(erreurLevee, 'Un identifiant de ticket est obligatoire.');
    }

    @IsTest
    static void testConfirmerSansBorne() {
        User responsable =
            TestDataFactory.creerResponsable('v105b');
        Case ticket = new Case(
            Subject = 'Test borne manquante VC-105',
            Type = 'Signalement',
            Origin = 'Portail client',
            Status = 'À qualifier',
            Priority = 'Low',
            OwnerId = responsable.Id
        );
        insert ticket;
        Boolean erreurLevee = false;

        System.runAs(responsable) {
            try {
                QualificationSignalementService.confirmer(ticket.Id);
            } catch (AuraHandledException exceptionAttendue) {
                erreurLevee = true;
            }
        }

        System.assert(erreurLevee, 'Une borne avec technicien est requise.');
    }
}
