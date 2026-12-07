/**
 * Tests de la logique « sessions de recharge » de BorneEventHandler (VC-86).
 * Références : contrat-platform-event.md §6.1-§6.2, dictionnaire-donnees.md §4.
 *
 * Machine à états testée :
 *   L0 DÉBUT seul · L1 FIN seule (provisoire) · L2 DÉBUT+FIN cohérents · L3 DÉBUT+FIN incohérents.
 * Marqueur L1 : Date_Fin__c != null && Statut__c == 'En cours' (indépendant de l'énergie).
 *
 * Données : TestDataFactory. Dates fixes (secondes entières) pour des assertions exactes.
 */
@IsTest
private class SessionsHandlerTest {

    private static final String CODE_STATION = 'ST-TEST-01';
    private static final String CODE_BORNE   = 'MRK-001';
    private static final String BADGE_CONNU  = 'CLI-0042';
    private static final Datetime T0 = Datetime.newInstance(2026, 12, 2, 10, 0, 0);

    @TestSetup
    static void init() {
        Station__c st = TestDataFactory.creerStation(CODE_STATION, 'Marrakech', null);
        TestDataFactory.creerBorne(CODE_BORNE, st.Id);
        TestDataFactory.creerClient('Dupont', BADGE_CONNU);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    private static Datetime heure(Integer minutes) {
        return T0.addMinutes(minutes);
    }

    private static String cle(Integer transactionId) {
        return CODE_BORNE + '-' + transactionId;
    }

    private static Borne_Event__e debut(
        String code, Integer transactionId, String idTag, Integer compteurDebut, Datetime h
    ) {
        return new Borne_Event__e(
            Type__c = 'SESSION_DEBUT',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Horodatage__c = h,
            Transaction_Id__c = transactionId,
            Id_Tag__c = idTag,
            Compteur_Debut_Wh__c = compteurDebut
        );
    }

    private static Borne_Event__e fin(
        String code, Integer transactionId, String idTag, Integer compteurFin, String raison, Datetime h
    ) {
        return new Borne_Event__e(
            Type__c = 'SESSION_FIN',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Horodatage__c = h,
            Transaction_Id__c = transactionId,
            Id_Tag__c = idTag,
            Compteur_Fin_Wh__c = compteurFin,
            Raison_Arret__c = raison
        );
    }

    private static Session_Recharge__c session(Integer transactionId) {
        return [
            SELECT Id, Cle_Session__c, Statut__c, Date_Debut__c, Date_Fin__c,
                   Compteur_Debut_Wh__c, Compteur_Fin_Wh__c, Energie_kWh__c, Duree_Minutes__c,
                   Client__c, Transaction_Id__c, Id_Tag__c, Raison_Arret__c, Borne__c
            FROM Session_Recharge__c WHERE Cle_Session__c = :cle(transactionId)
        ];
    }

    private static Boolean estProvisoire(Session_Recharge__c s) {
        return s.Date_Fin__c != null && s.Statut__c == 'En cours';
    }

    private static List<Integration_Log__c> logs() {
        return [SELECT Niveau__c, Type_Evenement__c, Code_borne__c, Message__c FROM Integration_Log__c];
    }

    private static Id idBorne() {
        return [SELECT Id FROM Borne__c WHERE Code_Borne__c = :CODE_BORNE].Id;
    }

    private static Id idClient() {
        return [SELECT Id FROM Contact WHERE Badge_RFID__c = :BADGE_CONNU].Id;
    }

    private static Borne__c borne() {
        return [
            SELECT Nb_Sessions__c, Energie_Delivree_kWh__c
            FROM Borne__c WHERE Code_Borne__c = :CODE_BORNE
        ];
    }

    // ------------------------------------------------------------------
    // DÉBUT (L0)
    // ------------------------------------------------------------------

    @IsTest
    static void debutBadgeConnuCreeSessionEnCours() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1287, BADGE_CONNU, 1000, T0)
        });

        Session_Recharge__c s = session(1287);
        System.assertEquals('En cours', s.Statut__c);
        System.assertEquals(idBorne(), s.Borne__c);
        System.assertEquals(idClient(), s.Client__c, 'Client rattaché par badge');
        System.assertEquals(T0, s.Date_Debut__c);
        System.assertEquals(1000, s.Compteur_Debut_Wh__c);
        System.assertEquals(null, s.Date_Fin__c);
        System.assertEquals(null, s.Energie_kWh__c);
        System.assertEquals(false, estProvisoire(s), 'Date_Fin nulle -> pas provisoire (L0)');
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void debutBadgeInconnuCreeSessionSansClientEtLogInfo() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1288, 'BADGE-INCONNU', 1000, T0)
        });

        Session_Recharge__c s = session(1288);
        System.assertEquals('En cours', s.Statut__c);
        System.assertEquals(null, s.Client__c, 'Badge inconnu -> pas de client');
        System.assertEquals('BADGE-INCONNU', s.Id_Tag__c, 'Badge brut conservé');

        List<Integration_Log__c> l = logs();
        System.assertEquals(1, l.size());
        System.assertEquals('INFO', l[0].Niveau__c);
    }

    // ------------------------------------------------------------------
    // DÉBUT puis FIN (L2)
    // ------------------------------------------------------------------

    @IsTest
    static void debutPuisFinCalculeEnergieEtDuree() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1290, BADGE_CONNU, 1000, T0)
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1290, BADGE_CONNU, 16000, null, heure(30))
        });

        Session_Recharge__c s = session(1290);
        System.assertEquals('Terminée', s.Statut__c);
        System.assertEquals(16000, s.Compteur_Fin_Wh__c);
        System.assertEquals(heure(30), s.Date_Fin__c);
        System.assertEquals(15.00, s.Energie_kWh__c, '(16000-1000)/1000');
        System.assertEquals(30, s.Duree_Minutes__c.intValue());
        System.assertEquals(false, estProvisoire(s));
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void finRaisonInterruptionDonneStatutInterrompue() {
        Integer tx = 1300;
        for (String raison : new List<String>{ 'EmergencyStop', 'PowerLoss', 'Other' }) {
            tx++;
            BorneEventHandler.handle(new List<Borne_Event__e>{
                debut(CODE_BORNE, tx, BADGE_CONNU, 1000, T0),
                fin(CODE_BORNE, tx, BADGE_CONNU, 16000, raison, heure(30))
            });
            System.assertEquals('Interrompue', session(tx).Statut__c, raison);
        }
    }

    @IsTest
    static void finRaisonNormaleDonneStatutTerminee() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1310, BADGE_CONNU, 1000, T0),
            fin(CODE_BORNE, 1310, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        System.assertEquals('Terminée', session(1310).Statut__c, 'Raison hors liste -> Terminée (défaut)');
    }

    // ------------------------------------------------------------------
    // FIN avant DÉBUT (L1) dans deux batches distincts
    // ------------------------------------------------------------------

    @IsTest
    static void finAvantDebutCreeProvisoirePuisFinalise() {
        // Batch 1 : FIN seule -> provisoire (L1)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1320, BADGE_CONNU, 16000, 'Local', heure(30))
        });

        Session_Recharge__c prov = session(1320);
        System.assertEquals('En cours', prov.Statut__c, 'Concession métier : En cours malgré Date_Fin');
        System.assertEquals(heure(30), prov.Date_Fin__c);
        System.assertEquals(heure(30), prov.Date_Debut__c, 'Placeholder = Date_Fin');
        System.assertEquals(16000, prov.Compteur_Debut_Wh__c, 'Placeholder = Compteur_Fin');
        System.assertEquals(null, prov.Energie_kWh__c);
        System.assertEquals(null, prov.Duree_Minutes__c);
        System.assertEquals(true, estProvisoire(prov));

        List<Integration_Log__c> l = logs();
        System.assertEquals(1, l.size(), 'Journal INFO d’attente du début');
        System.assertEquals('INFO', l[0].Niveau__c);

        // Batch 2 : le vrai DÉBUT arrive -> finalisation
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1320, BADGE_CONNU, 1000, T0)
        });

        Session_Recharge__c s = session(1320);
        System.assertEquals('Terminée', s.Statut__c);
        System.assertEquals(T0, s.Date_Debut__c, 'Placeholder remplacé par le vrai début');
        System.assertEquals(1000, s.Compteur_Debut_Wh__c);
        System.assertEquals(15.00, s.Energie_kWh__c);
        System.assertEquals(30, s.Duree_Minutes__c.intValue());
        System.assertEquals(false, estProvisoire(s));
    }

    @IsTest
    static void finFinDebutRejeuProvisoireSansLogEnDouble() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1330, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        // FIN rejouée : reste provisoire, pas de nouveau log INFO
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1330, BADGE_CONNU, 16000, 'Local', heure(30))
        });

        Session_Recharge__c prov = session(1330);
        System.assertEquals(true, estProvisoire(prov));
        System.assertEquals(null, prov.Energie_kWh__c);
        System.assertEquals(1, logs().size(), 'Pas de log INFO en double au rejeu de la FIN');
        System.assertEquals(1, [SELECT COUNT() FROM Session_Recharge__c]);

        // DÉBUT -> finalisation correcte
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1330, BADGE_CONNU, 1000, T0)
        });
        Session_Recharge__c s = session(1330);
        System.assertEquals('Terminée', s.Statut__c);
        System.assertEquals(15.00, s.Energie_kWh__c);
    }

    // ------------------------------------------------------------------
    // DÉBUT → FIN → DÉBUT : un DÉBUT tardif ne rouvre pas la session
    // ------------------------------------------------------------------

    @IsTest
    static void debutFinDebutNeRouvrePasLaSession() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1340, BADGE_CONNU, 1000, T0)
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1340, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        // DÉBUT rejoué après finalisation
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1340, BADGE_CONNU, 1000, T0)
        });

        Session_Recharge__c s = session(1340);
        System.assertEquals('Terminée', s.Statut__c, 'Statut final préservé');
        System.assertEquals(heure(30), s.Date_Fin__c, 'Date de fin préservée');
        System.assertEquals(15.00, s.Energie_kWh__c);
        System.assertEquals(1, [SELECT COUNT() FROM Session_Recharge__c]);
    }

    // ------------------------------------------------------------------
    // Idempotence des sessions et des agrégats (Roll-up)
    // ------------------------------------------------------------------

    @IsTest
    static void idempotenceSessionEtAgregats() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1350, BADGE_CONNU, 1000, T0)
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1350, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        // Rejeu complet
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1350, BADGE_CONNU, 1000, T0),
            fin(CODE_BORNE, 1350, BADGE_CONNU, 16000, 'Local', heure(30))
        });

        System.assertEquals(1, [SELECT COUNT() FROM Session_Recharge__c], 'Aucun doublon');
        System.assertEquals(15.00, session(1350).Energie_kWh__c);

        Borne__c b = borne();
        System.assertEquals(1, b.Nb_Sessions__c, 'Roll-up COUNT non doublé');
        System.assertEquals(15.00, b.Energie_Delivree_kWh__c, 'Roll-up SUM non doublé');
    }

    // ------------------------------------------------------------------
    // Compteurs incohérents (L3) et durée négative
    // ------------------------------------------------------------------

    @IsTest
    static void compteursIncoherentsEnergieNullLogErreur() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1360, BADGE_CONNU, 16000, T0),
            fin(CODE_BORNE, 1360, BADGE_CONNU, 1000, 'Local', heure(30))
        });

        Session_Recharge__c s = session(1360);
        System.assertEquals('Terminée', s.Statut__c, 'Statut final malgré l’incohérence');
        System.assertEquals(null, s.Energie_kWh__c, 'Pas d’énergie artificielle');
        System.assertEquals(16000, s.Compteur_Debut_Wh__c, 'Compteurs bruts conservés');
        System.assertEquals(1000, s.Compteur_Fin_Wh__c);
        System.assertEquals(30, s.Duree_Minutes__c.intValue(), 'Durée calculée (dates cohérentes)');
        System.assertEquals(false, estProvisoire(s), 'Statut final -> jamais confondu avec L1');

        List<Integration_Log__c> l = logs();
        System.assertEquals(1, l.size());
        System.assertEquals('ERREUR', l[0].Niveau__c);
    }

    @IsTest
    static void dureeNegativeLogErreurMaisEnergieCalculee() {
        // Début à 10:30, fin à 10:00 : durée négative, mais compteurs cohérents
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1370, BADGE_CONNU, 1000, heure(30)),
            fin(CODE_BORNE, 1370, BADGE_CONNU, 16000, 'Local', T0)
        });

        Session_Recharge__c s = session(1370);
        System.assertEquals(15.00, s.Energie_kWh__c, 'Énergie calculée (compteurs cohérents)');
        System.assertEquals(null, s.Duree_Minutes__c, 'Durée non calculée (fin avant début)');

        List<Integration_Log__c> l = logs();
        System.assertEquals(1, l.size());
        System.assertEquals('ERREUR', l[0].Niveau__c);
    }

    // ------------------------------------------------------------------
    // Différenciation L1 (provisoire) vs L3 (incohérent) : tous deux énergie nulle
    // ------------------------------------------------------------------

    @IsTest
    static void differenciationL1EtL3() {
        // L1 : FIN sans DÉBUT
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 1380, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        // L3 : DÉBUT + FIN incohérents
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 1381, BADGE_CONNU, 16000, T0),
            fin(CODE_BORNE, 1381, BADGE_CONNU, 1000, 'Local', heure(30))
        });

        Session_Recharge__c l1 = session(1380);
        Session_Recharge__c l3 = session(1381);

        System.assertEquals(null, l1.Energie_kWh__c, 'L1 : énergie nulle');
        System.assertEquals(null, l3.Energie_kWh__c, 'L3 : énergie nulle');
        System.assertEquals(true, estProvisoire(l1), 'L1 reconnue provisoire');
        System.assertEquals(false, estProvisoire(l3), 'L3 non provisoire malgré énergie nulle');
    }

    // ------------------------------------------------------------------
    // Borne inconnue et champs manquants
    // ------------------------------------------------------------------

    @IsTest
    static void borneInconnueEstJournaliseeSansSession() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut('INCONNUE-9', 1390, BADGE_CONNU, 1000, T0)
        });

        System.assertEquals(0, [SELECT COUNT() FROM Session_Recharge__c]);
        List<Integration_Log__c> l = logs();
        System.assertEquals(1, l.size());
        System.assertEquals('ERREUR', l[0].Niveau__c);
        System.assertEquals('INCONNUE-9', l[0].Code_borne__c);
    }

    @IsTest
    static void champsManquantsSontJournalisesSansSession() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            // Transaction_Id manquant -> clé impossible
            new Borne_Event__e(Type__c = 'SESSION_DEBUT', Message_Id__c = 'a',
                Code_Borne__c = CODE_BORNE, Horodatage__c = T0, Id_Tag__c = BADGE_CONNU,
                Compteur_Debut_Wh__c = 1000),
            // Compteur_Debut manquant pour un DÉBUT
            debut(CODE_BORNE, 1400, BADGE_CONNU, null, T0),
            // Id_Tag manquant
            new Borne_Event__e(Type__c = 'SESSION_FIN', Message_Id__c = 'b',
                Code_Borne__c = CODE_BORNE, Horodatage__c = heure(30), Transaction_Id__c = 1401,
                Compteur_Fin_Wh__c = 16000)
        });

        System.assertEquals(0, [SELECT COUNT() FROM Session_Recharge__c]);
        System.assertEquals(3, logs().size());
        for (Integration_Log__c l : logs()) {
            System.assertEquals('ERREUR', l.Niveau__c);
        }
    }

    // ------------------------------------------------------------------
    // Traitement bulk : DÉBUT + FIN de nombreuses sessions dans un seul batch
    // ------------------------------------------------------------------

    @IsTest
    static void bulkSessionsDansUnSeulBatch() {
        List<Borne_Event__e> events = new List<Borne_Event__e>();
        Integer nb = 50;
        for (Integer i = 0; i < nb; i++) {
            Integer tx = 2000 + i;
            events.add(debut(CODE_BORNE, tx, BADGE_CONNU, 1000, T0));
            events.add(fin(CODE_BORNE, tx, BADGE_CONNU, 16000, 'Local', heure(30)));
        }

        Test.startTest();
        BorneEventHandler.handle(events);
        Test.stopTest();

        System.assertEquals(nb, [SELECT COUNT() FROM Session_Recharge__c]);
        System.assertEquals(nb, [SELECT COUNT() FROM Session_Recharge__c WHERE Statut__c = 'Terminée']);
        System.assertEquals(0, logs().size());
        System.assertEquals(nb, borne().Nb_Sessions__c);
    }

    // ------------------------------------------------------------------
    // Bout-en-bout : publication sur le bus -> trigger -> session (DoD)
    // ------------------------------------------------------------------

    @IsTest
    static void boutEnBoutViaEventBus() {
        Test.startTest();
        EventBus.publish(new List<Borne_Event__e>{
            debut(CODE_BORNE, 2500, BADGE_CONNU, 1000, T0),
            fin(CODE_BORNE, 2500, BADGE_CONNU, 16000, 'Local', heure(30))
        });
        Test.stopTest();

        Session_Recharge__c s = session(2500);
        System.assertEquals('Terminée', s.Statut__c);
        System.assertEquals(idBorne(), s.Borne__c, 'Visible sur la fiche borne');
        System.assertEquals(idClient(), s.Client__c, 'Visible sur la fiche client');
        System.assertEquals(15.00, s.Energie_kWh__c);
        System.assertEquals(30, s.Duree_Minutes__c.intValue());

        Borne__c b = borne();
        System.assertEquals(1, b.Nb_Sessions__c);
        System.assertEquals(15.00, b.Energie_Delivree_kWh__c);
    }

    // ------------------------------------------------------------------
    // Cohérence du badge : le DÉBUT réel fait autorité sur le badge du FIN
    // ------------------------------------------------------------------

    @IsTest
    static void debutFaitAutoriteSurLeBadgeDuFin() {
        // DÉBUT badge connu, FIN avec un badge DIFFÉRENT : l'identité doit rester celle du DÉBUT.
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 2600, BADGE_CONNU, 1000, T0),
            fin(CODE_BORNE, 2600, 'CLI-9999', 16000, 'Local', heure(30))
        });

        Session_Recharge__c s = session(2600);
        System.assertEquals(BADGE_CONNU, s.Id_Tag__c, 'Id_Tag = badge du DÉBUT, pas celui du FIN');
        System.assertEquals(idClient(), s.Client__c, 'Client cohérent avec le badge du DÉBUT');
        System.assertEquals('Terminée', s.Statut__c);
        System.assertEquals(0, logs().size(), 'Badge du DÉBUT connu : aucun log');
    }

    @IsTest
    static void finFirstBadgeProvisoirePuisDebutReelFaitAutorite() {
        // Batch 1 : FIN seule avec badge inconnu -> provisoire, identité provisoire
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 2610, 'CLI-9999', 16000, 'Local', heure(30))
        });
        Session_Recharge__c prov = session(2610);
        System.assertEquals('CLI-9999', prov.Id_Tag__c, 'Badge provisoire = celui du FIN');
        System.assertEquals(null, prov.Client__c);

        // Batch 2 : vrai DÉBUT avec badge connu -> son identité fait autorité
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 2610, BADGE_CONNU, 1000, T0)
        });
        Session_Recharge__c s = session(2610);
        System.assertEquals(BADGE_CONNU, s.Id_Tag__c, 'Le DÉBUT réel remplace le badge provisoire');
        System.assertEquals(idClient(), s.Client__c);
        System.assertEquals('Terminée', s.Statut__c);
    }

    @IsTest
    static void finSeulGardeSonBadgeQuandDebutAbsent() {
        // Un DÉBUT dans un batch antérieur fige l'identité ; une FIN avec un autre badge ne l'écrase pas
        BorneEventHandler.handle(new List<Borne_Event__e>{
            debut(CODE_BORNE, 2620, BADGE_CONNU, 1000, T0)
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            fin(CODE_BORNE, 2620, 'CLI-9999', 16000, 'Local', heure(30))
        });

        Session_Recharge__c s = session(2620);
        System.assertEquals(BADGE_CONNU, s.Id_Tag__c, 'Identité du DÉBUT figée malgré un FIN divergent');
        System.assertEquals(idClient(), s.Client__c);
    }

    // ------------------------------------------------------------------
    // Horodatage manquant : événement invalide journalisé, les autres passent
    // ------------------------------------------------------------------

    @IsTest
    static void horodatageManquantEstJournaliseSansBloquerLesAutres() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            // DÉBUT sans horodatage -> invalide
            debut(CODE_BORNE, 2700, BADGE_CONNU, 1000, null),
            // FIN sans horodatage -> invalide
            fin(CODE_BORNE, 2701, BADGE_CONNU, 16000, 'Local', null),
            // Session valide complète -> doit aboutir
            debut(CODE_BORNE, 2702, BADGE_CONNU, 1000, T0),
            fin(CODE_BORNE, 2702, BADGE_CONNU, 16000, 'Local', heure(30))
        });

        System.assertEquals(1, [SELECT COUNT() FROM Session_Recharge__c], 'Seule la session valide existe');
        System.assertEquals('Terminée', session(2702).Statut__c);
        System.assertEquals(15.00, session(2702).Energie_kWh__c);

        List<Integration_Log__c> l = logs();
        System.assertEquals(2, l.size(), 'Les deux événements sans horodatage sont journalisés');
        for (Integration_Log__c log : l) {
            System.assertEquals('ERREUR', log.Niveau__c);
        }
    }
}
