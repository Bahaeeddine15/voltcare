/**
 * VC-55 — Tests du paiement Stripe. Aucun appel réel : Stripe est simulé.
 * Un appel HTTP est interdit après une écriture en base dans la même transaction :
 * chaque test prépare ses données AVANT Test.startTest() et n'appelle le service qu'une fois.
 */
@IsTest
private class PaiementStripeControllerTest {

    private static final String CHEMIN = '/portail/mes-recharges';
    private static final String PAGE_ID = 'cs_test_abc';
    private static final String PAGE_URL = 'https://checkout.stripe.com/c/pay/cs_test_abc';

    private class FauxStripe implements HttpCalloutMock {
        public List<HttpRequest> requetes = new List<HttpRequest>();
        public Integer codeLecture = 200;
        public Integer codeCreation = 200;
        public String corpsLecture;
        public String corpsCreation;
        public Boolean coupure = false;

        public HttpResponse respond(HttpRequest requete) {
            requetes.add(requete);
            if (coupure) {
                throw new CalloutException('Read timed out');
            }
            Boolean lecture = requete.getMethod() == 'GET';
            HttpResponse reponse = new HttpResponse();
            reponse.setStatusCode(lecture ? codeLecture : codeCreation);
            reponse.setBody(lecture ? corpsLecture : corpsCreation);
            return reponse;
        }
    }

    @TestSetup
    static void preparer() {
        Contact nadia = TestDataFactory.creerClient('Nadia', 'PAY-0001');
        TestDataFactory.creerClient('Karim', 'PAY-0002');
        Station__c station = TestDataFactory.creerStation('ST-PAY-01', 'Marrakech', null);
        Borne__c borne = TestDataFactory.creerBorne('PAY-001', station.Id);
        Session_Recharge__c session = TestDataFactory.creerSession(borne, nadia, 5001);
        update as system new Session_Recharge__c(
            Id = session.Id, Statut__c = 'Terminée', Energie_kWh__c = 18.4, Date_Fin__c = Datetime.now()
        );
    }

    private static Session_Recharge__c lireSession() {
        return [
            SELECT Id, Client__c, Statut_Paiement__c, Montant_MAD__c, Stripe_Session_Id__c,
                   Date_Paiement__c, Reference_Paiement__c
            FROM Session_Recharge__c
            WHERE Cle_Session__c = 'PAY-001-5001'
            WITH SYSTEM_MODE
        ];
    }

    private static Session_Recharge__c sessionEnAttente() {
        Session_Recharge__c session = lireSession();
        update as system new Session_Recharge__c(
            Id = session.Id, Statut_Paiement__c = 'En attente', Montant_MAD__c = 73.60, Stripe_Session_Id__c = PAGE_ID
        );
        return lireSession();
    }

    private static FauxStripe installer() {
        FauxStripe faux = new FauxStripe();
        faux.corpsCreation = pageStripe('open', 'unpaid', null, 7360, false);
        Test.setMock(HttpCalloutMock.class, faux);
        return faux;
    }

    private static String pageStripe(
        String statut, String paiement, Id sessionId, Integer montant, Boolean production
    ) {
        return JSON.serialize(new Map<String, Object>{
            'id' => PAGE_ID, 'url' => PAGE_URL, 'status' => statut, 'payment_status' => paiement,
            'client_reference_id' => sessionId, 'amount_total' => montant, 'currency' => 'mad',
            'payment_intent' => paiement == 'paid' ? 'pi_123' : null, 'livemode' => production
        });
    }

    private static List<Integration_Log__c> journaux() {
        return [SELECT Message__c, Code_HTTP__c FROM Integration_Log__c WHERE Source__c = 'STRIPE' WITH SYSTEM_MODE];
    }

    @IsTest
    static void montantCalcule() {
        Assert.areEqual(73.60, PaiementStripeController.montant(18.4));
        Assert.areEqual(10.00, PaiementStripeController.montant(0.3), 'Minimum de facturation');
        Assert.isNull(PaiementStripeController.montant(0));
        Assert.isNull(PaiementStripeController.montant(null));
    }

    @IsTest
    static void seuleUneSessionTermineeEstPayable() {
        Assert.isTrue(PaiementStripeController.estPayable(
            new Session_Recharge__c(Statut__c = 'Terminée', Energie_kWh__c = 5)));
        Assert.isFalse(PaiementStripeController.estPayable(
            new Session_Recharge__c(Statut__c = 'En cours', Energie_kWh__c = 5)));
        Assert.isFalse(PaiementStripeController.estPayable(
            new Session_Recharge__c(Statut__c = 'Terminée', Energie_kWh__c = 0)));
        Assert.isFalse(PaiementStripeController.estPayable(
            new Session_Recharge__c(Statut__c = 'Terminée', Energie_kWh__c = 5, Statut_Paiement__c = 'Payée')));
    }

    @IsTest
    static void ouvrePageDePaiement() {
        FauxStripe faux = installer();
        Session_Recharge__c session = lireSession();

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.isNull(paiement.erreur);
        Assert.areEqual(PAGE_URL, paiement.url);

        Assert.areEqual(1, faux.requetes.size());
        HttpRequest requete = faux.requetes[0];
        Assert.areEqual(PaiementStripeController.ENDPOINT, requete.getEndpoint());
        Assert.isNotNull(requete.getHeader('Idempotency-Key'));
        String corps = EncodingUtil.urlDecode(requete.getBody(), 'UTF-8');
        Assert.isTrue(corps.contains('[unit_amount]=7360'), corps);
        Assert.isTrue(corps.contains('[currency]=mad'), corps);
        Assert.isTrue(corps.contains('client_reference_id=' + session.Id), corps);
        Assert.isTrue(corps.contains(CHEMIN + '?session=' + session.Id + '&paiement=retour'), corps);

        session = lireSession();
        Assert.areEqual('En attente', session.Statut_Paiement__c);
        Assert.areEqual(73.60, session.Montant_MAD__c);
        Assert.areEqual(PAGE_ID, session.Stripe_Session_Id__c);
    }

    @IsTest
    static void reprendLaPageDejaOuverte() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('open', 'unpaid', session.Id, 7360, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual(PAGE_URL, paiement.url);
        Assert.areEqual(1, faux.requetes.size(), 'Aucune seconde page créée');
        Assert.areEqual('GET', faux.requetes[0].getMethod());
    }

    @IsTest
    static void pageExpireeRemplacee() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('expired', 'unpaid', session.Id, 7360, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual(PAGE_URL, paiement.url);
        Assert.areEqual(2, faux.requetes.size(), 'Lecture puis création');
    }

    /** Le client a payé puis fermé l'onglet avant de revenir : « Reprendre » ne le fait pas payer deux fois. */
    @IsTest
    static void dejaPayeChezStripeNEstPasRepaye() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('complete', 'paid', session.Id, 7360, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual('Payée', paiement.statut);
        Assert.isNull(paiement.url);
        Assert.areEqual('Payée', lireSession().Statut_Paiement__c);
    }

    @IsTest
    static void paiementConfirmeEnregistre() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('complete', 'paid', session.Id, 7360, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement = PaiementStripeController.verifier(session.Client__c, session.Id);
        Test.stopTest();

        Assert.areEqual('Payée', paiement.statut);
        session = lireSession();
        Assert.areEqual('Payée', session.Statut_Paiement__c);
        Assert.areEqual('pi_123', session.Reference_Paiement__c);
        Assert.isNotNull(session.Date_Paiement__c);
    }

    @IsTest
    static void retourSansPaiementResteEnAttente() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('open', 'unpaid', session.Id, 7360, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement = PaiementStripeController.verifier(session.Client__c, session.Id);
        Test.stopTest();

        Assert.areEqual('En attente', paiement.statut);
        Assert.areEqual('En attente', lireSession().Statut_Paiement__c);
    }

    @IsTest
    static void montantDifferentRefuse() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        faux.corpsLecture = pageStripe('complete', 'paid', session.Id, 100, false);

        Test.startTest();
        PaiementStripeController.Paiement paiement = PaiementStripeController.verifier(session.Client__c, session.Id);
        Test.stopTest();

        Assert.areEqual(PaiementStripeController.MESSAGE_INDISPONIBLE, paiement.erreur);
        Assert.areEqual('En attente', lireSession().Statut_Paiement__c);
        Assert.areEqual(1, journaux().size());
    }

    @IsTest
    static void cleDeProductionRefusee() {
        FauxStripe faux = installer();
        faux.corpsCreation = pageStripe('open', 'unpaid', null, 7360, true);
        Session_Recharge__c session = lireSession();

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual(PaiementStripeController.MESSAGE_INDISPONIBLE, paiement.erreur);
        Assert.isNull(paiement.url);
        Assert.isTrue(journaux()[0].Message__c.contains('production'), journaux()[0].Message__c);
    }

    @IsTest
    static void erreurStripeJournaliseeSansSecret() {
        FauxStripe faux = installer();
        faux.codeCreation = 401;
        faux.corpsCreation = '{"error":{"type":"invalid_request_error","message":"Invalid API Key provided: sk_test_xyz"}}';
        Session_Recharge__c session = lireSession();

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual(PaiementStripeController.MESSAGE_INDISPONIBLE, paiement.erreur);
        Integration_Log__c journal = journaux()[0];
        Assert.areEqual(401, journal.Code_HTTP__c);
        Assert.isFalse(journal.Message__c.contains('sk_test'), 'La clé ne doit jamais être journalisée');
        Assert.isNull(lireSession().Statut_Paiement__c);
    }

    @IsTest
    static void stripeInjoignable() {
        FauxStripe faux = installer();
        faux.coupure = true;
        Session_Recharge__c session = lireSession();

        Test.startTest();
        PaiementStripeController.Paiement paiement =
            PaiementStripeController.demarrer(session.Client__c, session.Id, CHEMIN);
        Test.stopTest();

        Assert.areEqual(PaiementStripeController.MESSAGE_INDISPONIBLE, paiement.erreur);
        Assert.areEqual(1, journaux().size());
    }

    @IsTest
    static void sessionDUnAutreClientIntrouvable() {
        FauxStripe faux = installer();
        Session_Recharge__c session = sessionEnAttente();
        Id karim = [SELECT Id FROM Contact WHERE Badge_RFID__c = 'PAY-0002' WITH SYSTEM_MODE].Id;

        for (Id contactId : new List<Id>{ karim, null }) {
            try {
                PaiementStripeController.demarrer(contactId, session.Id, CHEMIN);
                Assert.fail('Refus attendu');
            } catch (AuraHandledException e) {
                Assert.areEqual(PaiementStripeController.MESSAGE_INTROUVABLE, e.getMessage());
            }
            try {
                PaiementStripeController.verifier(contactId, session.Id);
                Assert.fail('Refus attendu');
            } catch (AuraHandledException e) {
                Assert.areEqual(PaiementStripeController.MESSAGE_INTROUVABLE, e.getMessage());
            }
        }
        Assert.isTrue(faux.requetes.isEmpty(), 'Stripe n\'est pas appelé');
    }

    @IsTest
    static void cheminDeRetourExterneRefuse() {
        FauxStripe faux = installer();
        Session_Recharge__c session = lireSession();
        for (String chemin : new List<String>{ null, 'https://exemple.test', '@exemple.test', '/a?b=c' }) {
            try {
                PaiementStripeController.demarrer(session.Client__c, session.Id, chemin);
                Assert.fail('Refus attendu : ' + chemin);
            } catch (AuraHandledException e) {
                Assert.areEqual(PaiementStripeController.MESSAGE_INDISPONIBLE, e.getMessage());
            }
        }
        Assert.isTrue(faux.requetes.isEmpty());
    }

    @IsTest
    static void utilisateurInterneRefuse() {
        Session_Recharge__c session = lireSession();
        try {
            PaiementStripeController.demarrerPaiement(session.Id, CHEMIN);
            Assert.fail('Refus attendu');
        } catch (AuraHandledException e) {
            Assert.areEqual(PaiementStripeController.MESSAGE_PAS_CLIENT, e.getMessage());
        }
        try {
            PaiementStripeController.verifierPaiement(session.Id);
            Assert.fail('Refus attendu');
        } catch (AuraHandledException e) {
            Assert.areEqual(PaiementStripeController.MESSAGE_PAS_CLIENT, e.getMessage());
        }
    }
}
