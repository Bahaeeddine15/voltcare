/**
 * VC-96 — Tests du score de risque horaire (Queueable + Scheduler).
 * L'API IA est simulée par HttpCalloutMock : aucun appel réel.
 */
@IsTest
private class ScoreRisqueTest {

    // État partagé avec le faux serveur (les classes internes n'ont pas de statiques).
    private static Integer nbAppels = 0;
    private static HttpRequest derniereRequete;

    /**
     * Faux serveur IA.
     * - statut 200 sans corps imposé : répond pour chaque borne reçue, avec le
     *   score de `scores` (30 par défaut, null = INDETERMINE) ;
     * - corps imposé : renvoyé tel quel ;
     * - delai = true : lève CalloutException (délai dépassé).
     */
    private class FauxServeurIA implements HttpCalloutMock {
        public Integer statut = 200;
        public String corps;
        public Boolean delai = false;
        public Map<String, Integer> scores = new Map<String, Integer>();
        public Boolean scoreNull = false;

        public HttpResponse respond(HttpRequest requete) {
            nbAppels++;
            derniereRequete = requete;
            if (delai) {
                throw new CalloutException('Read timed out');
            }
            HttpResponse reponse = new HttpResponse();
            reponse.setStatusCode(statut);
            reponse.setHeader('Content-Type', 'application/json');
            reponse.setBody(corps != null ? corps : repondre(requete));
            return reponse;
        }

        private String repondre(HttpRequest requete) {
            if (statut != 200) {
                return '{"detail":"Erreur"}';
            }
            Map<String, Object> recu = (Map<String, Object>) JSON.deserializeUntyped(requete.getBody());
            List<Object> resultats = new List<Object>();
            for (Object element : (List<Object>) recu.get('bornes')) {
                String code = (String) ((Map<String, Object>) element).get('code_borne');
                Integer score = scoreNull ? null
                    : (scores.containsKey(code) ? scores.get(code) : 30);
                resultats.add(new Map<String, Object>{
                    'code_borne' => code,
                    'score_risque' => score,
                    'niveau' => niveau(score),
                    'facteurs' => score == null
                        ? new List<String>()
                        : new List<String>{ 'temperature_max_1h', 'nb_pannes_30j' },
                    'avertissement' => score == null ? 'Données incomplètes : 3 mesures sur 24' : null
                });
            }
            return JSON.serialize(new Map<String, Object>{
                'version_modele' => 'rf-2026-12-05',
                'resultats' => resultats
            });
        }

        private String niveau(Integer score) {
            if (score == null) return 'INDETERMINE';
            if (score > 70) return 'ELEVE';
            if (score >= 40) return 'MOYEN';
            return 'FAIBLE';
        }
    }

    // ------------------------------------------------------------------
    //  Données
    // ------------------------------------------------------------------

    private static Datetime finHeure() {
        Datetime maintenant = System.now();
        return Datetime.newInstanceGmt(
            maintenant.yearGmt(), maintenant.monthGmt(), maintenant.dayGmt(),
            maintenant.hourGmt(), 0, 0
        );
    }

    /** Calcul à HH:05, comme la planification. */
    private static Datetime dateCalcul() {
        return finHeure().addMinutes(5);
    }

    /** 25 mesures horaires par borne : de t-24 h (compteur de départ) à t. */
    private static void creerMesures(List<Borne__c> bornes) {
        Datetime fin = finHeure();
        List<Mesure_Borne__c> mesures = new List<Mesure_Borne__c>();
        for (Integer i = 0; i < bornes.size(); i++) {
            for (Integer h = 0; h <= 24; h++) {
                Datetime periode = fin.addHours(h - 24);
                mesures.add(new Mesure_Borne__c(
                    Borne__c = bornes[i].Id,
                    Message_Id__c = 'VC96-' + i + '-' + h,
                    Periode_Debut__c = periode.addHours(-1),
                    Periode_Fin__c = periode,
                    Nb_Mesures__c = 120,
                    Energie_Wh__c = 10000 + h * 500,
                    Puissance_Moy_W__c = 7200,
                    Temperature_Moy_C__c = 40,
                    Temperature_Max_C__c = 50,
                    Tension_Moy_V__c = 230
                ));
            }
        }
        insert mesures;
    }

    private static List<Borne__c> creerBornesAvecMesures(String prefixe, Integer nb) {
        Station__c station = TestDataFactory.creerStation('ST-' + prefixe, 'Marrakech', null);
        List<Borne__c> bornes = TestDataFactory.creerBornes(station.Id, prefixe, nb);
        creerMesures(bornes);
        return bornes;
    }

    private static void lancer(FauxServeurIA serveur) {
        Test.setMock(HttpCalloutMock.class, serveur);
        Test.startTest();
        System.enqueueJob(new ScoreRisqueQueueable(dateCalcul()));
        Test.stopTest();
    }

    private static Map<String, Borne__c> bornesParCode() {
        Map<String, Borne__c> resultat = new Map<String, Borne__c>();
        for (Borne__c b : [
            SELECT Code_Borne__c, Score_Risque__c, Niveau_Risque__c, Facteurs_Risque__c,
                   Date_Score__c, Version_Modele__c
            FROM Borne__c
        ]) {
            resultat.put(b.Code_Borne__c, b);
        }
        return resultat;
    }

    private static List<Integration_Log__c> journaux(String niveau) {
        return [
            SELECT Message__c, Contenu__c, Code_HTTP__c, Source__c, Type_Evenement__c, Code_Borne__c
            FROM Integration_Log__c
            WHERE Source__c = 'API_IA' AND Niveau__c = :niveau
        ];
    }

    /** Scores « d'avant » pour vérifier qu'ils sont conservés. */
    private static void scoresPrecedents(List<Borne__c> bornes) {
        for (Borne__c b : bornes) {
            b.Score_Risque__c = 40;
            b.Niveau_Risque__c = 'Moyen';
            b.Facteurs_Risque__c = 'age_mois';
            b.Version_Modele__c = 'rf-ancien';
        }
        // Champs de score : pas de droit d'écriture pour l'utilisateur de test (DML en mode utilisateur, API 67.0).
        update as system bornes;
    }

    private static void verifierScoresConserves() {
        for (Borne__c b : bornesParCode().values()) {
            System.assertEquals(40, b.Score_Risque__c, b.Code_Borne__c + ' : ancien score conservé');
            System.assertEquals('Moyen', b.Niveau_Risque__c, b.Code_Borne__c + ' : ancien niveau conservé');
            System.assertEquals('rf-ancien', b.Version_Modele__c);
            System.assertEquals(null, b.Date_Score__c);
        }
    }

    // ------------------------------------------------------------------
    //  Succès
    // ------------------------------------------------------------------

    @IsTest
    static void succesMetAJourLesScoresEnUnSeulAppel() {
        creerBornesAvecMesures('VC96', 3);
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.scores = new Map<String, Integer>{ 'VC96-001' => 84, 'VC96-002' => 12, 'VC96-003' => 55 };

        lancer(serveur);

        System.assertEquals(1, nbAppels, 'Un seul appel pour toutes les bornes');
        System.assertEquals(ScoreRisqueQueueable.ENDPOINT, derniereRequete.getEndpoint());
        System.assertEquals('POST', derniereRequete.getMethod());
        System.assertEquals('application/json', derniereRequete.getHeader('Content-Type'));
        System.assertEquals(null, derniereRequete.getHeader('X-API-Key'), 'La clé vient du Named Credential, jamais du code');

        Map<String, Object> envoye = (Map<String, Object>) JSON.deserializeUntyped(derniereRequete.getBody());
        System.assertEquals(dateCalcul().formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\''), envoye.get('date_calcul'));
        List<Object> bornesEnvoyees = (List<Object>) envoye.get('bornes');
        System.assertEquals(3, bornesEnvoyees.size());
        Map<String, Object> premiere = (Map<String, Object>) bornesEnvoyees[0];
        System.assertEquals('VC96-001', premiere.get('code_borne'));
        System.assertEquals(24, premiere.get('nb_mesures_24h'));
        System.assertEquals(12.0, ((Decimal) premiere.get('energie_24h_kwh')).setScale(1));
        System.assertEquals(11, ((Map<String, Object>) bornesEnvoyees[0]).size(), 'code_borne + 10 indicateurs');

        Map<String, Borne__c> bornes = bornesParCode();
        System.assertEquals(84, bornes.get('VC96-001').Score_Risque__c);
        System.assertEquals('Élevé', bornes.get('VC96-001').Niveau_Risque__c);
        System.assertEquals('temperature_max_1h, nb_pannes_30j', bornes.get('VC96-001').Facteurs_Risque__c);
        System.assertEquals('rf-2026-12-05', bornes.get('VC96-001').Version_Modele__c);
        System.assertEquals(dateCalcul(), bornes.get('VC96-001').Date_Score__c);
        System.assertEquals(12, bornes.get('VC96-002').Score_Risque__c);
        System.assertEquals('Faible', bornes.get('VC96-002').Niveau_Risque__c);
        System.assertEquals(55, bornes.get('VC96-003').Score_Risque__c);
        System.assertEquals('Moyen', bornes.get('VC96-003').Niveau_Risque__c);

        List<Integration_Log__c> infos = journaux('INFO');
        System.assertEquals(1, infos.size(), 'Une ligne de journal par exécution');
        System.assertEquals(200, infos[0].Code_HTTP__c);
        System.assertEquals('SCORE_RISQUE', infos[0].Type_Evenement__c);
        System.assert(infos[0].Message__c.contains('3 borne(s) évaluée(s)'), infos[0].Message__c);
        System.assertEquals(0, journaux('ERREUR').size());
    }

    @IsTest
    static void indetermineConserveLAncienScore() {
        List<Borne__c> bornes = creerBornesAvecMesures('VC96', 2);
        scoresPrecedents(bornes);
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.scoreNull = true;

        lancer(serveur);

        for (Borne__c b : bornesParCode().values()) {
            System.assertEquals(40, b.Score_Risque__c, 'Score null : ancien score conservé');
            System.assertEquals('Indéterminé', b.Niveau_Risque__c);
            System.assertEquals('age_mois', b.Facteurs_Risque__c);
            System.assertEquals(dateCalcul(), b.Date_Score__c);
        }
        List<Integration_Log__c> infos = journaux('INFO');
        System.assertEquals(1, infos.size());
        System.assert(infos[0].Message__c.contains('2 indéterminée(s)'), infos[0].Message__c);
        System.assert(infos[0].Contenu__c.contains('Données incomplètes'), 'Avertissements de l\'API journalisés');
    }

    // ------------------------------------------------------------------
    //  Erreurs : anciens scores conservés + ligne ERREUR
    // ------------------------------------------------------------------

    @IsTest
    static void erreur401ConserveLesScores() {
        scoresPrecedents(creerBornesAvecMesures('VC96', 2));
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.statut = 401;
        serveur.corps = '{"detail":"Clé API invalide"}';

        lancer(serveur);

        verifierScoresConserves();
        List<Integration_Log__c> erreurs = journaux('ERREUR');
        System.assertEquals(1, erreurs.size());
        System.assertEquals(401, erreurs[0].Code_HTTP__c);
        System.assert(erreurs[0].Message__c.contains('ApiKey'), erreurs[0].Message__c);
        System.assertEquals('{"detail":"Clé API invalide"}', erreurs[0].Contenu__c);
        System.assertEquals(0, journaux('INFO').size());
    }

    @IsTest
    static void erreur500ConserveLesScores() {
        scoresPrecedents(creerBornesAvecMesures('VC96', 2));
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.statut = 500;

        lancer(serveur);

        verifierScoresConserves();
        List<Integration_Log__c> erreurs = journaux('ERREUR');
        System.assertEquals(1, erreurs.size());
        System.assertEquals(500, erreurs[0].Code_HTTP__c);
        System.assertEquals('API_IA', erreurs[0].Source__c);
    }

    @IsTest
    static void delaiDepasseConserveLesScores() {
        scoresPrecedents(creerBornesAvecMesures('VC96', 2));
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.delai = true;

        lancer(serveur);

        verifierScoresConserves();
        List<Integration_Log__c> erreurs = journaux('ERREUR');
        System.assertEquals(1, erreurs.size());
        System.assertEquals(null, erreurs[0].Code_HTTP__c, 'Pas de réponse : pas de code HTTP');
        System.assert(erreurs[0].Message__c.contains('délai'), erreurs[0].Message__c);
    }

    @IsTest
    static void reponseIllisibleConserveLesScores() {
        scoresPrecedents(creerBornesAvecMesures('VC96', 2));
        FauxServeurIA serveur = new FauxServeurIA();
        serveur.corps = '<html>Service Unavailable</html>';

        lancer(serveur);

        verifierScoresConserves();
        System.assertEquals(1, journaux('ERREUR').size());
    }

    // ------------------------------------------------------------------
    //  Données insuffisantes et volumes
    // ------------------------------------------------------------------

    @IsTest
    static void borneSansMesuresNEstPasEnvoyee() {
        List<Borne__c> avecMesures = creerBornesAvecMesures('VC96', 2);
        Borne__c sansMesures = TestDataFactory.creerBorne('VC96-NEUVE', avecMesures[0].Station__c);
        sansMesures.Score_Risque__c = 25;
        sansMesures.Niveau_Risque__c = 'Faible';
        update as system sansMesures;

        lancer(new FauxServeurIA());

        List<Object> envoyees = (List<Object>) ((Map<String, Object>)
            JSON.deserializeUntyped(derniereRequete.getBody())).get('bornes');
        System.assertEquals(2, envoyees.size(), 'La borne sans mesures n\'est pas envoyée');

        Map<String, Borne__c> bornes = bornesParCode();
        System.assertEquals(30, bornes.get('VC96-001').Score_Risque__c);
        System.assertEquals(25, bornes.get('VC96-NEUVE').Score_Risque__c, 'Ancien score conservé');
        System.assertEquals('Indéterminé', bornes.get('VC96-NEUVE').Niveau_Risque__c);

        Integration_Log__c info = journaux('INFO')[0];
        System.assert(info.Message__c.contains('1 sans données suffisantes'), info.Message__c);
        System.assert(info.Contenu__c.contains('VC96-NEUVE'), info.Contenu__c);
    }

    @IsTest
    static void aucuneDonneeNAppellePasLAPI() {
        Station__c station = TestDataFactory.creerStation('ST-VC96-VIDE', 'Marrakech', null);
        TestDataFactory.creerBornes(station.Id, 'VC96', 2);

        lancer(new FauxServeurIA());

        System.assertEquals(0, nbAppels, 'Rien à envoyer : pas d\'appel (l\'API refuse un lot vide)');
        for (Borne__c b : bornesParCode().values()) {
            System.assertEquals('Indéterminé', b.Niveau_Risque__c);
        }
        System.assertEquals(1, journaux('INFO').size());
    }

    @IsTest
    static void plusDe50BornesDeuxAppels() {
        creerBornesAvecMesures('VC96', 51);

        lancer(new FauxServeurIA());

        System.assertEquals(2, nbAppels, 'L\'API accepte 50 bornes au plus par appel');
        System.assertEquals(51, [SELECT COUNT() FROM Borne__c WHERE Score_Risque__c = 30]);
    }

    @IsTest
    static void valeurHorsPlageEstEcartee() {
        IndicateursBorne.Indicateurs v = new IndicateursBorne.Indicateurs();
        v.code_borne = 'X';
        v.age_mois = 12;
        v.temperature_moy_24h = 40;
        v.temperature_max_24h = 50;
        v.temperature_max_1h = 50;
        v.tension_moy_24h = 230;
        v.energie_24h_kwh = 12;
        v.nb_sessions_24h = 3;
        v.nb_pannes_30j = 0;
        v.jours_depuis_maintenance = 30;
        v.nb_mesures_24h = 24;
        System.assertEquals(null, ScoreRisqueQueueable.horsPlage(v));

        v.nb_mesures_24h = 25;
        System.assertNotEquals(null, ScoreRisqueQueueable.horsPlage(v), 'Mesures en double : 422 évité');
        v.nb_mesures_24h = 24;
        v.temperature_max_1h = 130;
        System.assertNotEquals(null, ScoreRisqueQueueable.horsPlage(v));
        v.temperature_max_1h = 50;
        v.age_mois = 300;
        System.assertNotEquals(null, ScoreRisqueQueueable.horsPlage(v));
    }

    // ------------------------------------------------------------------
    //  Planification
    // ------------------------------------------------------------------

    @IsTest
    static void programmerPlanifieAHH05SansDoublon() {
        Test.startTest();
        ScoreRisqueScheduler.programmer();
        Id tache = ScoreRisqueScheduler.programmer();
        Test.stopTest();

        List<CronTrigger> taches = [
            SELECT Id, CronExpression FROM CronTrigger
            WHERE CronJobDetail.Name = :ScoreRisqueScheduler.NOM_TACHE
        ];
        System.assertEquals(1, taches.size(), 'Relancer le script ne crée pas de doublon');
        System.assertEquals(tache, taches[0].Id);
        System.assertEquals('0 5 * * * ?', taches[0].CronExpression);
    }

    @IsTest
    static void lePlanificateurLanceLeCalcul() {
        creerBornesAvecMesures('VC96', 2);
        Test.setMock(HttpCalloutMock.class, new FauxServeurIA());

        Test.startTest();
        new ScoreRisqueScheduler().execute(null);
        Test.stopTest();

        System.assertEquals(1, nbAppels);
        System.assertEquals(2, [SELECT COUNT() FROM Borne__c WHERE Score_Risque__c = 30]);
    }
}
