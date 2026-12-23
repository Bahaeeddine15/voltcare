/**
 * VC-56 — Tests du résumé IA de la borne. L'appel à Agentforce n'est pas disponible
 * dans un test Apex : il est remplacé par un FauxRedacteur.
 */
@IsTest
private class ResumeBorneControllerTest {

    private class FauxRedacteur extends ResumeBorneController.Redacteur {
        public String reponse;
        public Boolean enPanne = false;
        public String donneesRecues;

        public override String rediger(String donnees) {
            donneesRecues = donnees;
            if (enPanne) {
                throw new IllegalArgumentException('Quota Einstein dépassé');
            }
            return reponse;
        }
    }

    @TestSetup
    static void preparer() {
        User tech1 = TestDataFactory.creerTechnicien('resu1');
        User tech2 = TestDataFactory.creerTechnicien('resu2');
        Station__c station = TestDataFactory.creerStation('ST-RES-01', 'Marrakech', tech1.Id);
        Borne__c borne = TestDataFactory.creerBorne('RES-001', station.Id);
        update as system new Borne__c(
            Id = borne.Id, Score_Risque__c = 82, Niveau_Risque__c = 'Élevé',
            Facteurs_Risque__c = 'température élevée', Date_Score__c = Datetime.now()
        );

        Case panne = TestDataFactory.creerTicket(borne.Id, tech1.Id, 'Panne');
        update as system new Case(Id = panne.Id, Code_Erreur__c = 'HighTemperature', Description = 'Appeler Nadia Client');
        // Panne d'un autre technicien : invisible pour tech1, mais comptée dans l'historique.
        // Le Flow Affectation donne tout nouveau ticket au technicien de la station : on
        // change donc le propriétaire après la création.
        Case panneAutre = TestDataFactory.creerTicket(borne.Id, tech2.Id, 'Panne');
        update as system new Case(Id = panneAutre.Id, OwnerId = tech2.Id);

        Datetime fin = Datetime.newInstanceGmt(Date.today(), Time.newInstance(0, 0, 0, 0));
        insert as system new List<Mesure_Borne__c>{
            mesure(borne.Id, fin, 50, 61, 'RES-M1'),
            mesure(borne.Id, fin.addHours(-1), 48, 55, 'RES-M2'),
            mesure(borne.Id, fin.addHours(-48), 35, 40, 'RES-M3')
        };
    }

    private static Mesure_Borne__c mesure(Id borneId, Datetime fin, Decimal moyenne, Decimal maximum, String messageId) {
        return new Mesure_Borne__c(
            Borne__c = borneId, Message_Id__c = messageId,
            Periode_Debut__c = fin.addHours(-1), Periode_Fin__c = fin,
            Temperature_Moy_C__c = moyenne, Temperature_Max_C__c = maximum,
            Tension_Moy_V__c = 230, Puissance_Moy_W__c = 7000, Energie_Wh__c = 1000, Nb_Mesures__c = 60
        );
    }

    private static User utilisateur(String alias) {
        return [SELECT Id FROM User WHERE Alias = :alias LIMIT 1];
    }

    private static Case ticketDe(User technicien) {
        return [SELECT Id FROM Case WHERE OwnerId = :technicien.Id AND Type = 'Panne' LIMIT 1];
    }

    private static FauxRedacteur installer(String reponse) {
        FauxRedacteur faux = new FauxRedacteur();
        faux.reponse = reponse;
        ResumeBorneController.redacteur = faux;
        return faux;
    }

    @IsTest
    static void technicienObtientLeResumeDepuisSonTicket() {
        User technicien = utilisateur('resu1');
        Case ticket = ticketDe(technicien);
        FauxRedacteur faux = installer('## **Pannes récentes :** 2 pannes');

        ResumeBorneController.Resultat resultat;
        System.runAs(technicien) {
            resultat = ResumeBorneController.resumer(ticket.Id);
        }

        Assert.areEqual('RES-001', resultat.codeBorne);
        Assert.areEqual('Pannes récentes : 2 pannes', resultat.resume, 'Le Markdown est retiré');
        Assert.isNull(resultat.avertissement);

        String donnees = faux.donneesRecues;
        Assert.isTrue(donnees.contains('82 sur 100'), donnees);
        Assert.isTrue(donnees.contains('température élevée'), donnees);
        Assert.isTrue(donnees.contains('tendance en hausse'), donnees);
        Assert.isTrue(donnees.contains('maximum 61 °C'), donnees);
        Assert.isTrue(donnees.contains('HighTemperature (surchauffe)'), donnees);
        Assert.isTrue(donnees.contains('derniers jours : 2.'), 'Les pannes des autres techniciens comptent : ' + donnees);
        Assert.isFalse(donnees.contains('Nadia'), 'Aucun texte libre ni donnée personnelle envoyé à l\'IA');
    }

    @IsTest
    static void ticketDUnAutreTechnicienRefuse() {
        Case ticketAutre = ticketDe(utilisateur('resu2'));
        installer('ne doit pas être appelé');
        System.runAs(utilisateur('resu1')) {
            try {
                ResumeBorneController.resumer(ticketAutre.Id);
                Assert.fail('Accès refusé attendu');
            } catch (AuraHandledException e) {
                Assert.areEqual(ResumeBorneController.MESSAGE_ACCES, e.getMessage());
            }
        }
    }

    @IsTest
    static void resumeDepuisLaBorne() {
        installer('Résumé');
        Borne__c borne = [SELECT Id FROM Borne__c WHERE Code_Borne__c = 'RES-001'];
        Assert.areEqual('Résumé', ResumeBorneController.resumer(borne.Id).resume);
    }

    @IsTest
    static void ticketSansBorne() {
        Case ticket = new Case(Subject = 'Sans borne', Origin = 'Web', Status = 'Nouveau');
        insert as system ticket;
        try {
            ResumeBorneController.resumer(ticket.Id);
            Assert.fail('Message attendu');
        } catch (AuraHandledException e) {
            Assert.areEqual(ResumeBorneController.MESSAGE_SANS_BORNE, e.getMessage());
        }
    }

    @IsTest
    static void identifiantInvalideRefuse() {
        for (Id invalide : new List<Id>{ null, UserInfo.getUserId() }) {
            try {
                ResumeBorneController.resumer(invalide);
                Assert.fail('Refus attendu');
            } catch (AuraHandledException e) {
                Assert.areEqual(ResumeBorneController.MESSAGE_ACCES, e.getMessage());
            }
        }
    }

    @IsTest
    static void iaIndisponibleGardeLesDonneesEtJournalise() {
        User technicien = utilisateur('resu1');
        Case ticket = ticketDe(technicien);
        FauxRedacteur faux = installer(null);
        faux.enPanne = true;

        ResumeBorneController.Resultat resultat;
        System.runAs(technicien) {
            resultat = ResumeBorneController.resumer(ticket.Id);
        }

        Assert.isNull(resultat.resume);
        Assert.areEqual(ResumeBorneController.MESSAGE_IA_INDISPONIBLE, resultat.avertissement);
        Assert.isFalse(resultat.faits.isEmpty(), 'Le technicien garde les données');

        // Écrit même si le technicien n'a aucun droit sur le journal.
        Integration_Log__c journal = [
            SELECT Niveau__c, Message__c FROM Integration_Log__c WHERE Source__c = 'AGENTFORCE' WITH SYSTEM_MODE
        ];
        Assert.areEqual('ERREUR', journal.Niveau__c);
        Assert.isTrue(journal.Message__c.contains('Quota Einstein'), journal.Message__c);
    }

    @IsTest
    static void reponseVideTraiteeCommeUnEchec() {
        installer('  ');
        Borne__c borne = [SELECT Id FROM Borne__c WHERE Code_Borne__c = 'RES-001'];
        ResumeBorneController.Resultat resultat = ResumeBorneController.resumer(borne.Id);
        Assert.isNull(resultat.resume);
        Assert.areEqual(ResumeBorneController.MESSAGE_IA_INDISPONIBLE, resultat.avertissement);
    }

    @IsTest
    static void tendancesDeTemperature() {
        Datetime fin = Datetime.newInstance(2026, 12, 20, 10, 0, 0);
        Assert.isTrue(ResumeBorneController.faitTemperature(new List<Mesure_Borne__c>()).contains('aucune mesure'));

        Mesure_Borne__c recente = mesure(null, fin, 30, 33, 'T1');
        Assert.isTrue(ResumeBorneController.faitTemperature(new List<Mesure_Borne__c>{ recente })
            .contains('pas assez de mesures'));
        Assert.isTrue(ResumeBorneController.faitTemperature(new List<Mesure_Borne__c>{
            recente, mesure(null, fin.addHours(-30), 31, 33, 'T2') }).contains('tendance stable'));
        Assert.isTrue(ResumeBorneController.faitTemperature(new List<Mesure_Borne__c>{
            recente, mesure(null, fin.addHours(-30), 40, 44, 'T3') }).contains('tendance en baisse'));
        // Une mesure de plus de 7 jours avant la dernière est ignorée.
        Assert.isTrue(ResumeBorneController.faitTemperature(new List<Mesure_Borne__c>{
            recente, mesure(null, fin.addDays(-8), 40, 44, 'T4') }).contains('pas assez de mesures'));
    }

    @IsTest
    static void scoreEtFacteursEnClair() {
        String fait = ResumeBorneController.faitScore(new Borne__c(
            Score_Risque__c = 82, Niveau_Risque__c = 'Élevé', Facteurs_Risque__c = 'tension_moy_24h, facteur_inconnu'));
        Assert.isTrue(fait.contains('niveau Élevé'), fait);
        Assert.isTrue(fait.contains('tension électrique moyenne sur 24 h, facteur_inconnu'), fait);

        // Mesures manquantes : l'ancien score ne doit pas passer pour le risque actuel.
        fait = ResumeBorneController.faitScore(new Borne__c(
            Score_Risque__c = 7, Niveau_Risque__c = 'Indéterminé'));
        Assert.isTrue(fait.startsWith('Risque actuel : indéterminé'), fait);
        Assert.isTrue(fait.contains('Dernier score connu : 7 sur 100'), fait);

        Assert.isTrue(ResumeBorneController.faitScore(new Borne__c()).contains('pas encore calculé'));
    }

    @IsTest
    static void listeDesPannes() {
        Assert.isTrue(ResumeBorneController.faitsPannes(new List<Case>())[0].startsWith('Aucune panne'));

        // CreatedDate et IsClosed ne sont pas modifiables : passage par le JSON.
        List<Case> pannes = new List<Case>();
        for (Integer i = 0; i <= ResumeBorneController.MAX_PANNES; i++) {
            pannes.add((Case) JSON.deserialize(
                '{"attributes":{"type":"Case"},"CreatedDate":"2026-12-10T08:00:00.000+0000","IsClosed":true,'
                + '"ClosedDate":"2026-12-10T10:00:00.000+0000","Resolution__c":"Réparé","Status":"Clos",'
                + '"Code_Erreur__c":"NoError"}', Case.class));
        }
        List<String> faits = ResumeBorneController.faitsPannes(pannes);
        Assert.areEqual(ResumeBorneController.MAX_PANNES + 1, faits.size(), 'Liste limitée');
        Assert.isTrue(faits[0].startsWith('Plus de '), faits[0]);
        Assert.isTrue(faits[1].contains('sans code d\'erreur'), 'NoError n\'est pas une erreur : ' + faits[1]);
        Assert.isTrue(faits[1].contains('(Réparé)'), faits[1]);
    }

    @IsTest
    static void entreeEnvoyeeAuModele() {
        ConnectApi.EinsteinPromptTemplateGenerationsInput entree = ResumeBorneController.entree('abc');
        Assert.areEqual('abc', entree.inputParams.get('Input:donnees').value);
        Assert.isFalse(entree.isPreview);
    }
}
