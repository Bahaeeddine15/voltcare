@IsTest
private class NotificationTelegramTest {
    private static List<String> chats = new List<String>();
    private static List<String> messages = new List<String>();
    private static Integer statusCode = 200;
    private static String responseBody = '{"ok":true}';
    private static Boolean throwCallout = false;

    private class Fixture {
        User technicien;
        User technicien2;
        User responsable;
        Borne__c borne;
    }

    private class TelegramMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            System.assertEquals(
                'callout:Telegram_Legacy/sendMessage',
                request.getEndpoint()
            );

            if (NotificationTelegramTest.throwCallout) {
                throw new CalloutException('Simulated Telegram callout failure');
            }

            Map<String, Object> contenu =
                (Map<String, Object>) JSON.deserializeUntyped(request.getBody());

            NotificationTelegramTest.chats.add(
                String.valueOf(contenu.get('chat_id'))
            );
            NotificationTelegramTest.messages.add(
                String.valueOf(contenu.get('text'))
            );

            HttpResponse response = new HttpResponse();
            response.setStatusCode(NotificationTelegramTest.statusCode);
            response.setBody(NotificationTelegramTest.responseBody);
            return response;
        }
    }

    private static Fixture creerFixture(String suffixe) {
        return creerFixture(suffixe, false);
    }

    private static Fixture creerFixture(
        String suffixe,
        Boolean avecSecondTechnicien
    ) {
        Fixture fixture = new Fixture();
        fixture.technicien = TestDataFactory.creerTechnicien('tg' + suffixe);

        if (avecSecondTechnicien) {
            fixture.technicien2 =
                TestDataFactory.creerTechnicien('t2tg' + suffixe);
        }

        fixture.responsable = TestDataFactory.creerResponsable('mg' + suffixe);

        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<User> utilisateurs = new List<User>{
                new User(
                    Id = fixture.technicien.Id,
                    Telegram_Chat_Id__c = 'chat-tech-' + suffixe
                ),
                new User(
                    Id = fixture.responsable.Id,
                    Telegram_Chat_Id__c = 'chat-manager-' + suffixe
                )
            };

            if (fixture.technicien2 != null) {
                utilisateurs.add(new User(
                    Id = fixture.technicien2.Id,
                    Telegram_Chat_Id__c = 'chat-tech2-' + suffixe
                ));
            }

            update utilisateurs;
        }

        Station__c station = TestDataFactory.creerStation(
            'ST-TG-' + suffixe,
            'Marrakech',
            fixture.technicien.Id
        );

        fixture.borne = TestDataFactory.creerBorne(
            'MRK-TEST-' + suffixe,
            station.Id
        );

        return fixture;
    }

    private static Case creerTicket(Fixture fixture, String statut) {
        Case ticket = new Case(
            Subject = 'Test Telegram',
            Type = statut == 'À qualifier' ? 'Signalement' : 'Panne',
            Origin = statut == 'À qualifier' ? 'Portail client' : 'Borne',
            Status = statut,
            Priority = 'High',
            Borne__c = fixture.borne.Id,
            Code_Erreur__c = 'GroundFailure'
        );

        if (statut == 'À qualifier') {
            ticket.OwnerId = fixture.responsable.Id;
        }

        insert ticket;

        return [
            SELECT Id, CaseNumber
            FROM Case
            WHERE Id = :ticket.Id
            WITH SYSTEM_MODE
        ];
    }

    private static void configurerMock(Integer codeHttp, String corps) {
        chats.clear();
        messages.clear();
        statusCode = codeHttp;
        responseBody = corps;
        throwCallout = false;

        NotificationTelegram.envoiSimuleEnTest = true;
        Test.setMock(HttpCalloutMock.class, new TelegramMock());
    }

    private static void envoyerEvenement(
        Case ticket,
        String typeNotification
    ) {
        Test.startTest();

        System.enqueueJob(new NotificationTelegram(
            new List<Notification_Ticket__e>{
                new Notification_Ticket__e(
                    Type_Notification__c = typeNotification,
                    Case_Id__c = String.valueOf(ticket.Id)
                )
            }
        ));

        Test.stopTest();
    }

    @IsTest
    static void creationPublieEtEnvoieAuTechnicienEtAuResponsable() {
        Fixture fixture = creerFixture('01');
        Case ticket = creerTicket(fixture, 'Nouveau');
        configurerMock(200, '{"ok":true}');

        Test.startTest();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(
            1,
            NotificationTicketHandler.evenementsPubliesPourTest.size()
        );

        System.assertEquals(
            'CREATION',
            NotificationTicketHandler.evenementsPubliesPourTest[0]
                .Type_Notification__c
        );

        System.assertEquals(2, chats.size());
        System.assert(chats.contains('chat-tech-01'));
        System.assert(chats.contains('chat-manager-01'));

        System.assert(
            messages[0].contains(ticket.CaseNumber)
            || messages[1].contains(ticket.CaseNumber)
        );

        System.assert(
            messages[0].contains('MRK-TEST-01')
            || messages[1].contains('MRK-TEST-01')
        );

        System.assert(
            messages[0].contains('GroundFailure')
            || messages[1].contains('GroundFailure')
        );
    }

    @IsTest
    static void ticketAQualifierNotifieSeulementLeResponsable() {
        Fixture fixture = creerFixture('02');
        creerTicket(fixture, 'À qualifier');
        configurerMock(200, '{"ok":true}');

        Test.startTest();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(
            1,
            NotificationTicketHandler.evenementsPubliesPourTest.size()
        );

        System.assertEquals(
            'QUALIFICATION',
            NotificationTicketHandler.evenementsPubliesPourTest[0]
                .Type_Notification__c
        );

        System.assertEquals(1, chats.size());
        System.assertEquals('chat-manager-02', chats[0]);
    }

    @IsTest
    static void reaffectationNotifieLeNouveauTechnicienEtLeResponsable() {
        Fixture fixture = creerFixture('04', true);
        User nouveauTechnicien = fixture.technicien2;

        nouveauTechnicien = [
            SELECT Id, Name
            FROM User
            WHERE Id = :nouveauTechnicien.Id
            WITH SYSTEM_MODE
        ];

        Case ticket = creerTicket(fixture, 'Nouveau');
        update new Case(Id = ticket.Id, OwnerId = nouveauTechnicien.Id);

        configurerMock(200, '{"ok":true}');

        Test.startTest();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(
            'REAFFECTATION',
            NotificationTicketHandler.evenementsPubliesPourTest[1]
                .Type_Notification__c
        );

        System.assert(chats.contains('chat-tech2-04'));
        System.assert(chats.contains('chat-manager-04'));
        System.assertEquals(false, chats.contains('chat-tech-04'));

        Boolean aReaffectationDansMessage = false;

        for (String message : messages) {
            if (
                message.contains('Ticket réaffecté')
                && message.contains(nouveauTechnicien.Name)
            ) {
                aReaffectationDansMessage = true;
            }
        }

        System.assert(
            aReaffectationDansMessage,
            'Le message indique le nouveau technicien.'
        );
    }

    @IsTest
    static void echecTelegramEstJournaliseSansBloquerLeTicket() {
        Fixture fixture = creerFixture('03');
        Case ticket = creerTicket(fixture, 'Nouveau');

        configurerMock(503, '{"ok":false,"description":"Service unavailable"}');

        Test.startTest();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(
            ticket.Id,
            [SELECT Id FROM Case WHERE Id = :ticket.Id].Id
        );

        System.assertEquals(2, chats.size());

        System.assertEquals(
            2,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
                AND Code_Borne__c = 'MRK-TEST-03'
            ],
            'Chaque échec d’envoi doit être journalisé.'
        );
    }

    @IsTest
    static void erreurCalloutEstJournaliseePourChaqueDestinataire() {
        Fixture fixture = creerFixture('05');
        Case ticket = creerTicket(fixture, 'Nouveau');

        configurerMock(200, '{"ok":true}');
        throwCallout = true;

        envoyerEvenement(ticket, 'CREATION');

        System.assertEquals(
            2,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
                AND Code_Borne__c = 'MRK-TEST-05'
            ]
        );
    }

    @IsTest
    static void refusTelegramAvecHttp200EstJournalise() {
        Fixture fixture = creerFixture('06');
        Case ticket = creerTicket(fixture, 'Nouveau');

        configurerMock(200, '{"ok":false,"description":"Forbidden"}');

        envoyerEvenement(ticket, 'CREATION');

        System.assertEquals(
            2,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
                AND Code_Borne__c = 'MRK-TEST-06'
            ]
        );
    }

    @IsTest
    static void reponseTelegramIllisibleEstJournalisee() {
        Fixture fixture = creerFixture('07');
        Case ticket = creerTicket(fixture, 'Nouveau');

        configurerMock(200, 'not-json');

        envoyerEvenement(ticket, 'CREATION');

        System.assertEquals(
            2,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
                AND Code_Borne__c = 'MRK-TEST-07'
            ]
        );
    }

    @IsTest
    static void evenementsSansTicketOuAvecTypeInvalideSontJournalises() {
        Fixture fixture = creerFixture('08');
        Case ticket = creerTicket(fixture, 'Nouveau');

        Case ticketSupprime = new Case(
            Subject = 'Ticket supprimé',
            Type = 'Panne',
            Origin = 'Borne',
            Status = 'Nouveau',
            Priority = 'High'
        );

        insert ticketSupprime;
        delete ticketSupprime;

        // Correction : simuler les éventuels callouts du Queueable.
        configurerMock(200, '{"ok":true}');

        Test.startTest();

        System.enqueueJob(new NotificationTelegram(
            new List<Notification_Ticket__e>{
                new Notification_Ticket__e(
                    Type_Notification__c = 'CREATION',
                    Case_Id__c = 'invalid'
                ),
                new Notification_Ticket__e(
                    Type_Notification__c = 'CREATION',
                    Case_Id__c = String.valueOf(UserInfo.getUserId())
                ),
                new Notification_Ticket__e(
                    Type_Notification__c = 'CREATION',
                    Case_Id__c = String.valueOf(ticketSupprime.Id)
                ),
                new Notification_Ticket__e(
                    Type_Notification__c = 'INCONNU',
                    Case_Id__c = String.valueOf(ticket.Id)
                )
            }
        ));

        Test.stopTest();

        System.assertEquals(
            4,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
            ]
        );
    }

    @IsTest
    static void appelAvecAucunEvenementNeFaitRien() {
        Test.startTest();

        NotificationTelegram.recevoir(null);
        NotificationTelegram.recevoir(new List<Notification_Ticket__e>());
        System.enqueueJob(new NotificationTelegram(null));

        Test.stopTest();

        System.assertEquals(
            0,
            [
                SELECT COUNT()
                FROM Integration_Log__c
                WHERE Type_Evenement__c = 'TELEGRAM_SEND'
            ]
        );
    }
}