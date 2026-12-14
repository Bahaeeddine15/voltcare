@IsTest
private class TicketAutomatisationTest {
    private class Fixture {
        User tech; User tech2; User manager; Station__c station; Borne__c borne;
    }
    private static Fixture fixture(String suffix, Boolean twoTechs) {
        Fixture f = new Fixture();
        f.tech = TestDataFactory.creerTechnicien('t' + suffix.left(5));
        if (twoTechs) f.tech2 = TestDataFactory.creerTechnicien('u' + suffix.left(5));
        f.manager = TestDataFactory.creerResponsable('m' + suffix.left(5));
        f.station = TestDataFactory.creerStation('ST98-' + suffix, 'Marrakech', f.tech.Id);
        f.borne = TestDataFactory.creerBorne('BR98-' + suffix, f.station.Id);
        return f;
    }
    @IsTest static void riskCrossingCreatesPreventiveCaseAndAffectationAssignsTech() {
        Fixture f = fixture('RISK1', false);
        update new Borne__c(Id=f.borne.Id, Score_Risque__c=70);
        System.assertEquals(0, [SELECT COUNT() FROM Case WHERE Borne__c=:f.borne.Id]);
        update new Borne__c(Id=f.borne.Id, Score_Risque__c=71);
        Case c = [SELECT Id, Type, Origin, Status, Score_Risque_Creation__c, OwnerId FROM Case WHERE Borne__c=:f.borne.Id];
        System.assertEquals('Maintenance préventive', c.Type);
        System.assertEquals('Prédiction IA', c.Origin);
        System.assertEquals('Nouveau', c.Status);
        System.assertEquals(71, c.Score_Risque_Creation__c);
        System.assertEquals(f.tech.Id, c.OwnerId);
        System.assertEquals(1, NotificationTicketHandler.evenementsPubliesPourTest.size(), 'La création publie un événement.');
        System.assertEquals('CREATION', NotificationTicketHandler.evenementsPubliesPourTest[0].Type_Notification__c);
        System.assertEquals(String.valueOf(c.Id), NotificationTicketHandler.evenementsPubliesPourTest[0].Case_Id__c);
    }
    @IsTest static void openCasePreventsPreventiveDuplicate() {
        Fixture f = fixture('RISK2', false);
        insert new Case(Subject='Open case', Type='Panne', Origin='Borne', Status='Nouveau', Priority='High', Borne__c=f.borne.Id);
        update new Borne__c(Id=f.borne.Id, Score_Risque__c=84);
        System.assertEquals(1, [SELECT COUNT() FROM Case WHERE Borne__c=:f.borne.Id AND IsClosed=false]);
    }
    @IsTest static void successiveUpdatesWithScoreAbove70DoNotDuplicatePreventiveCase() {
        Fixture f = fixture('RISK4', false);
        update new Borne__c(Id=f.borne.Id, Score_Risque__c=75);
        update new Borne__c(Id=f.borne.Id, Score_Risque__c=88);
        System.assertEquals(1, [SELECT COUNT() FROM Case WHERE Borne__c=:f.borne.Id AND IsClosed=false]);
        System.assertEquals(1, [SELECT COUNT() FROM Case WHERE Borne__c=:f.borne.Id AND Type='Maintenance préventive']);
    }
    @IsTest static void faultTransitionKeepsExistingCaseValues() {
        Fixture f = fixture('FAULT', false);
        update new Borne__c(Id=f.borne.Id, Statut__c='Hors service', Statut_OCPP__c='Faulted', Dernier_Code_Erreur__c='HighTemperature');
        Case c = [SELECT Type, Origin, Priority, Status, Code_Erreur__c, OwnerId FROM Case WHERE Borne__c=:f.borne.Id];
        System.assertEquals('Panne', c.Type); System.assertEquals('Borne', c.Origin);
        System.assertEquals('High', c.Priority); System.assertEquals('Nouveau', c.Status);
        System.assertEquals('HighTemperature', c.Code_Erreur__c); System.assertEquals(f.tech.Id, c.OwnerId);
    }
    @IsTest static void simultaneousTransitionsCreateOnlyFaultCase() {
        Fixture f = fixture('BOTH', false);
        update new Borne__c(Id=f.borne.Id, Statut__c='Hors service', Statut_OCPP__c='Faulted', Dernier_Code_Erreur__c='HighTemperature', Score_Risque__c=91);
        List<Case> cs = [SELECT Type, Origin FROM Case WHERE Borne__c=:f.borne.Id];
        System.assertEquals(1, cs.size()); System.assertEquals('Panne', cs[0].Type);
    }
    @IsTest static void reassignmentToOtherTechnicianDoesNotFail() {
        Fixture f = fixture('OWNER', true);
        Case c = new Case(Subject='Reassignment', Type='Panne', Origin='Borne', Status='Nouveau', Priority='High', Borne__c=f.borne.Id);
        insert c;
        c = [SELECT OwnerId FROM Case WHERE Id=:c.Id];
        System.assertEquals(f.tech.Id, c.OwnerId);
        System.assertEquals(1, NotificationTicketHandler.evenementsPubliesPourTest.size());
        System.assertEquals('CREATION', NotificationTicketHandler.evenementsPubliesPourTest[0].Type_Notification__c);
        NotificationTicketHandler.evenementsPubliesPourTest.clear();
        Test.startTest(); update new Case(Id=c.Id, OwnerId=f.tech2.Id); Test.stopTest();
        c = [SELECT OwnerId FROM Case WHERE Id=:c.Id]; System.assertEquals(f.tech2.Id, c.OwnerId);
        System.assertEquals(1, NotificationTicketHandler.evenementsPubliesPourTest.size());
        System.assertEquals('REAFFECTATION', NotificationTicketHandler.evenementsPubliesPourTest[0].Type_Notification__c);
        System.assertEquals(String.valueOf(c.Id), NotificationTicketHandler.evenementsPubliesPourTest[0].Case_Id__c);
    }
    @IsTest static void managerAndUnchangedOwnerDoNotFail() {
        Fixture f = fixture('OWNR2', false);
        Case c = new Case(Subject='Reassignment', Type='Panne', Origin='Borne', Status='Nouveau', Priority='High', Borne__c=f.borne.Id);
        insert c;
        NotificationTicketHandler.evenementsPubliesPourTest.clear();
        update new Case(Id=c.Id, OwnerId=f.manager.Id);
        update new Case(Id=c.Id, Subject='Subject changed');
        c = [SELECT OwnerId, Subject FROM Case WHERE Id=:c.Id];
        System.assertEquals(f.manager.Id, c.OwnerId); System.assertEquals('Subject changed', c.Subject);
        System.assertEquals(0, NotificationTicketHandler.evenementsPubliesPourTest.size(), 'Un utilisateur sans le Permission Set technicien ne doit pas être notifié.');
    }
    @IsTest static void passageAQualifierPublieUneNotificationPourLeResponsable() {
        Fixture f = fixture('QUAL2', false);
        Case c = new Case(
            Subject='Signalement à qualifier',
            Type='Signalement',
            Origin='Portail client',
            Status='Nouveau',
            Priority='Low',
            Borne__c=f.borne.Id
        );
        insert c;
        NotificationTicketHandler.evenementsPubliesPourTest.clear();

        update new Case(Id=c.Id, Status='À qualifier');

        System.assertEquals(1, NotificationTicketHandler.evenementsPubliesPourTest.size());
        System.assertEquals(
            'QUALIFICATION',
            NotificationTicketHandler.evenementsPubliesPourTest[0].Type_Notification__c
        );
        System.assertEquals(
            String.valueOf(c.Id),
            NotificationTicketHandler.evenementsPubliesPourTest[0].Case_Id__c
        );
    }
    @IsTest static void reassignmentToQueueDoesNotFail() {
        Fixture f = fixture('QUEUE', false);
        Case c = new Case(Subject='Queue transfer', Type='Panne', Origin='Borne', Status='Nouveau', Priority='High', Borne__c=f.borne.Id);
        insert c;
        Group queue = [SELECT Id FROM Group WHERE DeveloperName='Qualification_des_signalements' AND Type='Queue' LIMIT 1];
        NotificationTicketHandler.evenementsPubliesPourTest.clear();
        update new Case(Id=c.Id, OwnerId=queue.Id);
        c = [SELECT OwnerId FROM Case WHERE Id=:c.Id];
        System.assertEquals(queue.Id, c.OwnerId);
        System.assertEquals(0, NotificationTicketHandler.evenementsPubliesPourTest.size(), 'Une file ne doit pas recevoir d’événement de réaffectation.');
    }
    @IsTest static void signalementAQualifierResteDansLaFile() {
        // VC-104 : un signalement peu crédible est créé « À qualifier » dans la file de
        // qualification ; Affectation ne doit pas le donner au technicien de la station.
        Fixture f = fixture('QUALI', false);
        Group queue = [SELECT Id FROM Group WHERE DeveloperName='Qualification_des_signalements' AND Type='Queue' LIMIT 1];
        Case c = new Case(Subject='Signalement', Type='Signalement', Origin='Portail client', Status='À qualifier', Priority='Low', Borne__c=f.borne.Id, OwnerId=queue.Id);
        insert c;
        c = [SELECT OwnerId FROM Case WHERE Id=:c.Id];
        System.assertEquals(queue.Id, c.OwnerId, 'Le signalement à qualifier reste dans la file');

        Case credible = new Case(Subject='Signalement crédible', Type='Signalement', Origin='Portail client', Status='Nouveau', Priority='Medium', Borne__c=f.borne.Id);
        insert credible;
        credible = [SELECT OwnerId FROM Case WHERE Id=:credible.Id];
        System.assertEquals(f.tech.Id, credible.OwnerId, 'Un signalement crédible va au technicien');
    }
    @IsTest static void echecDePublicationJournaliseSansBloquer() {
        List<Notification_Ticket__e> evenements = new List<Notification_Ticket__e>{
            new Notification_Ticket__e(Type_Notification__c='REAFFECTATION', Case_Id__c='500000000000001'),
            new Notification_Ticket__e(Type_Notification__c='REAFFECTATION', Case_Id__c='500000000000002')
        };
        List<Database.SaveResult> resultats = (List<Database.SaveResult>) JSON.deserialize(
            '[{"success":true},{"success":false,"errors":[{"message":"Bus indisponible","statusCode":"UNKNOWN_EXCEPTION"}]}]',
            List<Database.SaveResult>.class
        );
        NotificationTicketHandler.journaliserEchecs(evenements, resultats);
        List<Integration_Log__c> journaux = [SELECT Niveau__c, Message__c, Contenu__c FROM Integration_Log__c WHERE Type_Evenement__c=:NotificationTicketHandler.TYPE_JOURNAL];
        System.assertEquals(1, journaux.size(), 'Un journal par échec');
        System.assertEquals('ERREUR', journaux[0].Niveau__c);
        System.assert(journaux[0].Message__c.contains('500000000000002'), journaux[0].Message__c);
        System.assert(journaux[0].Contenu__c.contains('Bus indisponible'), journaux[0].Contenu__c);
    }
}
