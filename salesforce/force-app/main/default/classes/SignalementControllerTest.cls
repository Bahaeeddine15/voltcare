@IsTest
private class SignalementControllerTest {

    private static final String EMAIL_CLIENT =
        'signalement.client@voltcare-test.example';

    private static final String TYPE_PROBLEME =
        'La recharge ne démarre pas';

    // Image PNG de 1 × 1 pixel.
    private static final String PNG_BASE64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

    @TestSetup
    static void preparer() {

        // Création de la file de qualification si elle n'existe pas.
        List<Group> files = [
            SELECT Id
            FROM Group
            WHERE Type = 'Queue'
            AND DeveloperName = 'Qualification_des_signalements'
            LIMIT 1
        ];

        if (files.isEmpty()) {
            Group fileQualification = new Group(
                Name = 'Qualification des signalements',
                DeveloperName = 'Qualification_des_signalements',
                Type = 'Queue'
            );
            insert as system fileQualification;

            insert as system new QueueSobject(
                QueueId = fileQualification.Id,
                SobjectType = 'Case'
            );
        }

        User proprietaire;

        System.runAs(new User(Id = UserInfo.getUserId())) {
            UserRole role = new UserRole(
                Name = 'Test Propriétaire signalement',
                DeveloperName = 'Test_Proprietaire_Signalement'
            );
            insert as system role;

            proprietaire = utilisateur(
                'propsig',
                UserInfo.getProfileId()
            );
            proprietaire.UserRoleId = role.Id;
            insert as system proprietaire;
        }

        System.runAs(proprietaire) {
            Account compte = new Account(
                Name = 'Clients VoltCare',
                OwnerId = proprietaire.Id
            );
            insert as system compte;

            Contact contact = new Contact(
                AccountId = compte.Id,
                FirstName = 'Nadia',
                LastName = 'Signalement',
                Email = EMAIL_CLIENT
            );
            insert as system contact;

            User client = utilisateur(
                'sigcli',
                [
                    SELECT Id
                    FROM Profile
                    WHERE Name = 'VoltCare Client'
                    LIMIT 1
                ].Id
            );

            client.FirstName = 'Nadia';
            client.Email = EMAIL_CLIENT;
            client.ContactId = contact.Id;

            try {
                insert as system client;
            } catch (DmlException e) {
                if (e.getDmlType(0) == StatusCode.PORTAL_NO_ACCESS) {
                    return;
                }
                throw e;
            }

            insert as system new PermissionSetAssignment(
                AssigneeId = client.Id,
                PermissionSetId = [
                    SELECT Id
                    FROM PermissionSet
                    WHERE Name = 'VoltCare_Client'
                    LIMIT 1
                ].Id
            );
        }
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    private static User utilisateur(String alias, Id profilId) {
        return new User(
            Alias = alias,
            LastName = 'Test ' + alias,
            Email = alias + '@voltcare-test.example',
            Username = alias + '.' + System.currentTimeMillis()
                + '@voltcare-test.example',
            ProfileId = profilId,
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'fr',
            LocaleSidKey = 'fr_FR',
            TimeZoneSidKey = 'Africa/Casablanca'
        );
    }

    private static User client() {
        List<User> clients = [
            SELECT Id, ContactId
            FROM User
            WHERE Email = :EMAIL_CLIENT
            AND ContactId != null
            LIMIT 1
        ];

        return clients.isEmpty() ? null : clients[0];
    }

    private static Contact contactClient() {
        return [
            SELECT Id, Client_A_Verifier__c
            FROM Contact
            WHERE Email = :EMAIL_CLIENT
            LIMIT 1
        ];
    }

    private static Id queueQualification() {
        return [
            SELECT Id
            FROM Group
            WHERE Type = 'Queue'
            AND DeveloperName = 'Qualification_des_signalements'
            LIMIT 1
        ].Id;
    }

    private static Borne__c creerBorne(Boolean joignable) {
        String suffixe = String.valueOf(
            Math.mod(DateTime.now().getTime(), 1000000000)
        );

        Station__c station = TestDataFactory.creerStation(
            'ST-' + suffixe,
            'Marrakech',
            null
        );

        Borne__c borne = TestDataFactory.creerBorne(
            'B-' + suffixe,
            station.Id
        );

        borne.Joignable__c = joignable;
        update as system borne;

        return borne;
    }

    private static Case signalementDuClient(
        User clientPortail,
        Borne__c borne,
        String statut
    ) {
        return new Case(
            Subject = 'Signalement existant',
            Status = statut,
            Origin = 'Portail client',
            Priority = 'Low',
            Type = 'Signalement',
            ContactId = clientPortail.ContactId,
            Borne__c = borne.Id,
            Type_Probleme_Client__c = TYPE_PROBLEME,
            OwnerId = queueQualification()
        );
    }

    private static String soumettreEtCapturerErreur(Id borneId) {
        try {
            SignalementController.soumettre(
                borneId,
                TYPE_PROBLEME,
                'La recharge ne fonctionne pas.',
                true
            );
        } catch (AuraHandledException e) {
            return e.getMessage();
        }

        return null;
    }

    private static String ajouterPhotoEtCapturerErreur(
        Id caseId,
        String nomFichier
    ) {
        try {
            SignalementController.ajouterPhoto(caseId, nomFichier, PNG_BASE64);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }

        return null;
    }

    // ------------------------------------------------------------------
    // Liste des bornes
    // ------------------------------------------------------------------

    @IsTest
    static void getBornesAfficheLeCodeEtLaStation() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Borne__c lue = [
            SELECT Code_Borne__c, Station__r.Name
            FROM Borne__c
            WHERE Id = :borne.Id
        ];

        List<SignalementController.BorneOption> options;

        System.runAs(clientPortail) {
            Test.startTest();
            options = SignalementController.getBornes();
            Test.stopTest();
        }

        Boolean trouvee = false;

        for (SignalementController.BorneOption option : options) {
            if (option.value == borne.Id) {
                trouvee = true;
                System.assertEquals(lue.Code_Borne__c, option.code);
                System.assertEquals(
                    lue.Code_Borne__c + ' · ' + lue.Station__r.Name,
                    option.label
                );
            }
        }

        System.assert(trouvee, 'La borne doit être proposée au client.');
    }

    // ------------------------------------------------------------------
    // Création du ticket et crédibilité
    // ------------------------------------------------------------------

    @IsTest
    static void signalementCredibleCreeTicketNouveau() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        // Une borne injoignable rend le signalement crédible.
        Borne__c borne = creerBorne(false);

        SignalementController.Resultat resultat;

        System.runAs(clientPortail) {
            Test.startTest();
            resultat = SignalementController.soumettre(
                borne.Id,
                TYPE_PROBLEME,
                'La borne ne répond plus.',
                true
            );
            Test.stopTest();
        }

        Case ticket = [
            SELECT Id, Status, Type, Origin, ContactId,
                   Borne__c, Type_Probleme_Client__c,
                   Notifier_Client__c
            FROM Case
            WHERE Id = :resultat.caseId
        ];

        System.assertEquals(false, resultat.ticketExistant);
        System.assertEquals('Nouveau', ticket.Status);
        System.assertEquals('Signalement', ticket.Type);
        System.assertEquals('Portail client', ticket.Origin);
        System.assertEquals(clientPortail.ContactId, ticket.ContactId);
        System.assertEquals(borne.Id, ticket.Borne__c);
        System.assertEquals(TYPE_PROBLEME, ticket.Type_Probleme_Client__c);
        System.assertEquals(true, ticket.Notifier_Client__c);
        System.assertEquals(
            SignalementController.MESSAGE_SUCCES,
            resultat.message
        );
    }

    @IsTest
    static void sessionRecenteRendLeSignalementCredible() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        // Borne joignable, sans erreur ni risque : seule la session compte.
        Borne__c borne = creerBorne(true);

        Contact contact = contactClient();
        contact.Badge_RFID__c = 'CLI-SIG-0001';
        update contact;

        TestDataFactory.creerSession(borne, contact, 4242);

        SignalementController.Resultat resultat;

        System.runAs(clientPortail) {
            Test.startTest();
            resultat = SignalementController.soumettre(
                borne.Id,
                TYPE_PROBLEME,
                'La recharge s’est arrêtée après quelques minutes.',
                false
            );
            Test.stopTest();
        }

        Case ticket = [
            SELECT Status, Priority
            FROM Case
            WHERE Id = :resultat.caseId
        ];

        System.assertEquals('Nouveau', ticket.Status);
        System.assertEquals('Medium', ticket.Priority);
    }

    @IsTest
    static void signalementNonCredibleEstMisEnQualification() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Contact contact = contactClient();
        contact.Nb_Signalements_Non_Fondes__c = 3;
        update contact;

        SignalementController.Resultat resultat;

        System.runAs(clientPortail) {
            Test.startTest();
            resultat = SignalementController.soumettre(
                borne.Id,
                TYPE_PROBLEME,
                'Je souhaite signaler un problème.',
                false
            );
            Test.stopTest();
        }

        Case ticket = [
            SELECT Id, Status, OwnerId, Priority
            FROM Case
            WHERE Id = :resultat.caseId
        ];

        System.assertEquals('À qualifier', ticket.Status);
        System.assertEquals('Low', ticket.Priority);
        System.assertEquals(queueQualification(), ticket.OwnerId);
        System.assertEquals(false, resultat.ticketExistant);
        System.assertEquals(
            SignalementController.MESSAGE_SUCCES,
            resultat.message,
            'Le client reçoit le même message, crédible ou non.'
        );
    }

    @IsTest
    static void ticketDejaOuvertRecoitUnCommentaire() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        // Ticket ouvert qui n'est pas un signalement du client.
        Case ticketExistant = new Case(
            Subject = 'Intervention sur la borne',
            Status = 'Nouveau',
            Origin = 'Portail client',
            Priority = 'Medium',
            OwnerId = queueQualification(),
            Borne__c = borne.Id
        );
        insert ticketExistant;

        SignalementController.Resultat resultat;

        System.runAs(clientPortail) {
            Test.startTest();
            resultat = SignalementController.soumettre(
                borne.Id,
                TYPE_PROBLEME,
                'La recharge s’arrête immédiatement.',
                true
            );
            Test.stopTest();
        }

        System.assertEquals(true, resultat.ticketExistant);
        System.assertEquals(ticketExistant.Id, resultat.caseId);
        System.assertEquals(
            SignalementController.MESSAGE_SUCCES,
            resultat.message
        );

        List<CaseComment> commentaires = [
            SELECT Id, CommentBody, IsPublished
            FROM CaseComment
            WHERE ParentId = :ticketExistant.Id
        ];

        System.assertEquals(1, commentaires.size());
        System.assert(
            commentaires[0].CommentBody.startsWith(
                'Signalement client : '
            )
        );
        System.assertEquals(true, commentaires[0].IsPublished);
    }

    // ------------------------------------------------------------------
    // Anti-abus
    // ------------------------------------------------------------------

    @IsTest
    static void doublonOuvertSurMemeBorneEstRefuse() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Case ticket = new Case(
            Subject = 'Signalement existant',
            Status = 'Nouveau',
            Origin = 'Portail client',
            Priority = 'Medium',
            Type = 'Signalement',
            ContactId = clientPortail.ContactId,
            Borne__c = borne.Id
        );
        insert ticket;

        String message;

        System.runAs(clientPortail) {
            Test.startTest();
            message = soumettreEtCapturerErreur(borne.Id);
            Test.stopTest();
        }

        System.assertEquals(
            'Vous avez déjà un signalement en cours pour cette borne.',
            message
        );
    }

    @IsTest
    static void quatriemeSignalementEn24HeuresEstRefuse() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        // Trois signalements déjà créés dans les dernières 24 heures.
        List<Case> signalements = new List<Case>();

        for (Integer i = 0; i < 3; i++) {
            signalements.add(new Case(
                Subject = 'Signalement précédent ' + i,
                Status = 'Nouveau',
                Origin = 'Portail client',
                Priority = 'Medium',
                Type = 'Signalement',
                ContactId = clientPortail.ContactId,
                Borne__c = borne.Id
            ));
        }

        insert signalements;

        String message;

        System.runAs(clientPortail) {
            Test.startTest();
            message = soumettreEtCapturerErreur(borne.Id);
            Test.stopTest();
        }

        System.assertEquals(
            'Vous avez atteint la limite de trois signalements sur 24 heures. Réessayez ultérieurement.',
            message
        );
    }

    // ------------------------------------------------------------------
    // Mes signalements
    // ------------------------------------------------------------------

    @IsTest
    static void mesSignalementsNeReveleNiLeTriNiLesTicketsDesAutres() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Case aQualifier = signalementDuClient(clientPortail, borne, 'À qualifier');

        Case ticketSansClient = new Case(
            Subject = 'Intervention sur la borne',
            Status = 'À qualifier',
            Origin = 'Portail client',
            Priority = 'Low',
            Type = 'Signalement',
            OwnerId = queueQualification(),
            Borne__c = borne.Id
        );

        insert new List<Case>{ aQualifier, ticketSansClient };

        List<SignalementController.SignalementResume> liste;

        System.runAs(clientPortail) {
            Test.startTest();
            liste = SignalementController.getMesSignalements();
            Test.stopTest();
        }

        System.assertEquals(1, liste.size(), 'Seuls les signalements du client');
        System.assertEquals(aQualifier.Id, liste[0].id);
        System.assertEquals('En cours', liste[0].statut, '« À qualifier » n’est jamais affiché');
        System.assert(liste[0].libelle.startsWith(TYPE_PROBLEME));
        System.assert(liste[0].detail.startsWith('Envoyé le '));
    }

    @IsTest
    static void mesSignalementsAfficheResoluApresReparation() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Case repare = signalementDuClient(clientPortail, borne, 'Clôturé');
        repare.Resolution__c = 'Réparé';
        insert repare;

        List<SignalementController.SignalementResume> liste;

        System.runAs(clientPortail) {
            Test.startTest();
            liste = SignalementController.getMesSignalements();
            Test.stopTest();
        }

        System.assertEquals(1, liste.size());
        System.assertEquals('Résolu', liste[0].statut);
        System.assert(liste[0].detail.startsWith('Résolu le '));
    }

    // ------------------------------------------------------------------
    // Photo
    // ------------------------------------------------------------------

    @IsTest
    static void photoEstJointeAuTicketDuClient() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);
        Case ticket = signalementDuClient(clientPortail, borne, 'À qualifier');
        insert ticket;

        System.runAs(clientPortail) {
            Test.startTest();
            SignalementController.ajouterPhoto(ticket.Id, 'borne.png', PNG_BASE64);
            Test.stopTest();
        }

        System.assertEquals(
            1,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :ticket.Id]
        );
    }

    @IsTest
    static void photoRefuseeSurLeTicketDunAutreClient() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);

        Case ticketSansClient = new Case(
            Subject = 'Intervention sur la borne',
            Status = 'À qualifier',
            Origin = 'Portail client',
            Priority = 'Low',
            OwnerId = queueQualification(),
            Borne__c = borne.Id
        );
        insert ticketSansClient;

        String message;

        System.runAs(clientPortail) {
            Test.startTest();
            message = ajouterPhotoEtCapturerErreur(ticketSansClient.Id, 'borne.png');
            Test.stopTest();
        }

        System.assertEquals(
            'Vous ne pouvez pas joindre une photo à ce ticket.',
            message
        );
    }

    @IsTest
    static void photoAuFormatNonAutoriseEstRefusee() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }

        Borne__c borne = creerBorne(true);
        Case ticket = signalementDuClient(clientPortail, borne, 'À qualifier');
        insert ticket;

        String message;

        System.runAs(clientPortail) {
            Test.startTest();
            message = ajouterPhotoEtCapturerErreur(ticket.Id, 'document.pdf');
            Test.stopTest();
        }

        System.assertEquals(
            'Format non autorisé. Utilisez une photo JPG ou PNG.',
            message
        );
    }

    // ------------------------------------------------------------------
    // Accès
    // ------------------------------------------------------------------

    @IsTest
    static void fonctionnaliteReserveeAuxClientsConnectes() {
        // Le contexte par défaut est celui de l'utilisateur interne.
        Test.startTest();

        try {
            SignalementController.getBornes();
            System.assert(false, 'Une exception était attendue.');
        } catch (AuraHandledException e) {
            System.assertEquals(
                'Cette fonctionnalité est réservée aux clients connectés.',
                e.getMessage()
            );
        }

        Test.stopTest();
    }
}