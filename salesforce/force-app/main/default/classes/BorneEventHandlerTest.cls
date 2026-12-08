/**
 * Tests de BorneEventHandler et de BorneEventTrigger (VC-85).
 * Données : TestDataFactory (creerStation, creerBorne, creerBornes uniquement).
 * Dates fixes (secondes entières) : heure(n) = 10:00 + n minutes, pour des assertions exactes.
 */
@IsTest
private class BorneEventHandlerTest {

    private static final String CODE_STATION = 'ST-TEST-01';
    private static final Datetime T0 = Datetime.newInstance(2026, 12, 2, 10, 0, 0);

    @TestSetup
    static void init() {
        TestDataFactory.creerStation(CODE_STATION, 'Marrakech', null);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    private static Datetime heure(Integer minutes) {
        return T0.addMinutes(minutes);
    }

    private static Id idStation() {
        return [SELECT Id FROM Station__c WHERE Code_Station__c = :CODE_STATION].Id;
    }

    private static Borne_Event__e eventStatut(String code, String statutOcpp, String codeErreur, Datetime horodatage) {
        return new Borne_Event__e(
            Type__c = 'STATUT',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Horodatage__c = horodatage,
            Statut_OCPP__c = statutOcpp,
            Code_Erreur__c = codeErreur
        );
    }

    private static Borne_Event__e eventBoot(String code, String codeStation, String modele, Datetime horodatage) {
        return new Borne_Event__e(
            Type__c = 'BOOT',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Code_Station__c = codeStation,
            Horodatage__c = horodatage,
            Fabricant__c = 'ABB',
            Modele__c = modele,
            Puissance_Max_kW__c = 50.0
        );
    }

    private static Borne_Event__e eventInjoignable(String code, Datetime horodatage, Datetime dernierHeartbeat) {
        return new Borne_Event__e(
            Type__c = 'INJOIGNABLE',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Horodatage__c = horodatage,
            Dernier_Heartbeat__c = dernierHeartbeat
        );
    }

    private static Borne_Event__e eventJoignable(String code, Datetime horodatage) {
        return new Borne_Event__e(
            Type__c = 'JOIGNABLE',
            Message_Id__c = String.valueOf(Crypto.getRandomLong()),
            Code_Borne__c = code,
            Horodatage__c = horodatage
        );
    }

    private static Borne__c borne(String code) {
        return [
            SELECT Id, Name, Station__c, Fabricant__c, Modele__c, Puissance_Max_kW__c,
                   Statut__c, Statut_OCPP__c, Dernier_Code_Erreur__c,
                   Date_Dernier_Statut__c, Date_Dernier_Contact__c, Joignable__c
            FROM Borne__c WHERE Code_Borne__c = :code
        ];
    }

    private static List<Integration_Log__c> logs() {
        return [
            SELECT Niveau__c, Source__c, Type_Evenement__c, Code_borne__c, Message__c, Contenu__c
            FROM Integration_Log__c
        ];
    }

    // ------------------------------------------------------------------
    // Critère « fini » : STATUT Faulted publié sur le bus -> « Hors service »
    // ------------------------------------------------------------------

    @IsTest
    static void statutFaultedViaTriggerPasseHorsService() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        Test.startTest();
        Database.SaveResult publication = EventBus.publish(
            eventStatut('MRK-001', 'Faulted', 'HighTemperature', System.now())
        );
        Test.stopTest();

        System.assert(publication.isSuccess(), 'La publication de l’événement doit réussir');
        Borne__c b = borne('MRK-001');
        System.assertEquals('Hors service', b.Statut__c);
        System.assertEquals('Faulted', b.Statut_OCPP__c);
        System.assertEquals('HighTemperature', b.Dernier_Code_Erreur__c);
        System.assertNotEquals(null, b.Date_Dernier_Statut__c);
        System.assertNotEquals(null, b.Date_Dernier_Contact__c);
        System.assertEquals(true, b.Joignable__c);
        System.assertEquals(0, logs().size());
    }

    // ------------------------------------------------------------------
    // BOOT
    // ------------------------------------------------------------------

    @IsTest
    static void bootCreeUneNouvelleBorne() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('NEW-001', CODE_STATION, 'Terra 54', T0)
        });

        Borne__c b = borne('NEW-001');
        System.assertEquals('NEW-001', b.Name);
        System.assertEquals(idStation(), b.Station__c);
        System.assertEquals('ABB', b.Fabricant__c);
        System.assertEquals('Terra 54', b.Modele__c);
        System.assertEquals(50.0, b.Puissance_Max_kW__c);
        System.assertEquals('Disponible', b.Statut__c);
        System.assertEquals(true, b.Joignable__c);
        System.assertEquals(T0, b.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void bootMetAJourUneBorneExistanteSansToucherSonStatut() {
        Borne__c existante = TestDataFactory.creerBorne('MRK-001', idStation());

        try {
            update new Borne__c(
                Id = existante.Id,
                Statut__c = 'En charge',
                Joignable__c = false
            );
        } catch (DmlException e) {
            Assert.fail(
                'CHAMPS=' + String.valueOf(e.getDmlFieldNames(0)) +
                ' | MESSAGE=' + e.getDmlMessage(0)
            );
        }

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('MRK-001', CODE_STATION, 'Terra 184', T0)
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals('Terra 184', b.Modele__c);
        System.assertEquals('ABB', b.Fabricant__c);
        System.assertEquals(50.0, b.Puissance_Max_kW__c);
        System.assertEquals('MRK-001', b.Name);
        System.assertEquals('En charge', b.Statut__c, 'Le BOOT ne change pas le statut');
        System.assertEquals(true, b.Joignable__c, 'Un BOOT prouve que la borne est joignable');
        System.assertEquals(T0, b.Date_Dernier_Contact__c);
        System.assertEquals(1, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c = 'MRK-001']);
    }

    @IsTest
    static void bootAvecStationInconnueEstJournalise() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('NEW-001', 'ST-INEXISTANTE', 'Terra 54', T0),
            eventBoot('NEW-002', null, 'Terra 54', T0)
        });

        System.assertEquals(0, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c IN ('NEW-001', 'NEW-002')]);
        List<Integration_Log__c> resultat = logs();
        System.assertEquals(2, resultat.size());
        System.assertEquals('BOOT', resultat[0].Type_Evenement__c);
        System.assertEquals('ERREUR', resultat[0].Niveau__c);
        System.assertEquals('PASSERELLE', resultat[0].Source__c);
    }

    @IsTest
    static void bootSansCodeBorneEstJournalise() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot(null, CODE_STATION, 'Terra 54', T0)
        });

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals('BOOT', resultat[0].Type_Evenement__c);
        System.assertEquals(null, resultat[0].Code_borne__c);
    }

    @IsTest
    static void bootVersUneAutreStationEstRefuseEtJournalise() {
        Id stationA = idStation();
        TestDataFactory.creerStation('ST-TEST-02', 'Casablanca', null);
        TestDataFactory.creerBorne('MRK-001', stationA);

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('MRK-001', 'ST-TEST-02', 'Terra 54', T0)
        });

        System.assertEquals(stationA, borne('MRK-001').Station__c);
        System.assertEquals(null, borne('MRK-001').Fabricant__c, 'Aucune mise à jour');
        System.assertEquals(1, logs().size());
    }

    @IsTest
    static void bootEtStatutDansLeMemeLotSontTousLesDeuxAppliques() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('NEW-001', CODE_STATION, 'Terra 54', heure(-1)),
            eventStatut('NEW-001', 'Faulted', 'HighTemperature', T0)
        });

        Borne__c b = borne('NEW-001');
        System.assertEquals('ABB', b.Fabricant__c);
        List<Integration_Log__c> lg = logs();
            List<String> lignes = new List<String>();

            for (Integration_Log__c l : lg) {
                lignes.add(
                    l.Type_Evenement__c + ' | ' +
                    l.Code_borne__c + ' | ' +
                    l.Message__c
                );
            }

            System.assertEquals(
                0,
                lg.size(),
                'LOGS=' + String.join(lignes, ' || ')
            );
        System.assertEquals('Hors service', b.Statut__c);
        System.assertEquals('HighTemperature', b.Dernier_Code_Erreur__c);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void deuxBootDeLaMemeBorneDansUnLotCreentUneSeuleBorne() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('NEW-001', CODE_STATION, 'Terra 54', T0),
            eventBoot('NEW-001', CODE_STATION, 'Terra 184', heure(1))
        });

        System.assertEquals(1, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c = 'NEW-001']);
        System.assertEquals('Terra 184', borne('NEW-001').Modele__c, 'Le dernier BOOT gagne');
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void bootsListesDansLeDesordreLePlusRecentParHorodatageGagne() {
        // Le BOOT le plus récent (10:01) est listé AVANT le plus ancien (10:00)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventBoot('NEW-001', CODE_STATION, 'Terra 184', heure(1)),
            eventBoot('NEW-001', CODE_STATION, 'Terra 54', T0)
        });

        Borne__c b = borne('NEW-001');
        System.assertEquals('Terra 184', b.Modele__c);
        System.assertEquals(heure(1), b.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size());
    }

    // ------------------------------------------------------------------
    // STATUT
    // ------------------------------------------------------------------

    @IsTest
    static void conversionDesNeufStatutsOcpp() {
        Map<String, String> attendu = new Map<String, String>{
            'Available' => 'Disponible', 'Reserved' => 'Disponible',
            'Preparing' => 'En charge', 'Charging' => 'En charge',
            'SuspendedEV' => 'En charge', 'SuspendedEVSE' => 'En charge',
            'Finishing' => 'En charge',
            'Unavailable' => 'Hors service', 'Faulted' => 'Hors service'
        };
        List<String> statutsOcpp = new List<String>(attendu.keySet());
        List<Borne__c> bornes = TestDataFactory.creerBornes(idStation(), 'OCP', statutsOcpp.size());

        List<Borne_Event__e> events = new List<Borne_Event__e>();
        for (Integer i = 0; i < statutsOcpp.size(); i++) {
            events.add(eventStatut(bornes[i].Code_Borne__c, statutsOcpp[i], null, T0));
        }

        BorneEventHandler.handle(events);

        for (Integer i = 0; i < statutsOcpp.size(); i++) {
            Borne__c b = borne(bornes[i].Code_Borne__c);
            System.assertEquals(attendu.get(statutsOcpp[i]), b.Statut__c, statutsOcpp[i]);
            System.assertEquals(statutsOcpp[i], b.Statut_OCPP__c, statutsOcpp[i]);
            System.assertEquals(T0, b.Date_Dernier_Statut__c, statutsOcpp[i]);
        }
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void codeErreurEstEnregistrePuisRemplace() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Faulted', 'HighTemperature', T0)
        });
        System.assertEquals('HighTemperature', borne('MRK-001').Dernier_Code_Erreur__c);

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Available', 'NoError', heure(5))
        });
        Borne__c b = borne('MRK-001');
        System.assertEquals('NoError', b.Dernier_Code_Erreur__c);
        System.assertEquals('Disponible', b.Statut__c);
        System.assertEquals(heure(5), b.Date_Dernier_Statut__c);
        System.assertEquals(heure(5), b.Date_Dernier_Contact__c);
    }

    @IsTest
    static void statutPlusAncienQueLeDernierStatutEstIgnore() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Date_Dernier_Statut__c' => T0
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Faulted', 'HighTemperature', heure(-10))
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals('Disponible', apres.Statut__c, 'Statut inchangé');
        System.assertEquals(null, apres.Statut_OCPP__c);
        System.assertEquals(T0, apres.Date_Dernier_Statut__c);
        System.assertEquals(0, logs().size(), 'Un événement en retard n’est pas une erreur');
    }

    @IsTest
    static void ordreDesStatutsDansUnMemeLotRespecteLHorodatage() {
        TestDataFactory.creerBornes(idStation(), 'ORD', 2);

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('ORD-001', 'Charging', null, T0),
            eventStatut('ORD-001', 'Faulted', 'HighTemperature', heure(-5)),
            eventStatut('ORD-002', 'Faulted', 'HighTemperature', heure(-5)),
            eventStatut('ORD-002', 'Charging', null, T0)
        });

        System.assertEquals('En charge', borne('ORD-001').Statut__c);
        System.assertEquals('En charge', borne('ORD-002').Statut__c);
        System.assertEquals(T0, borne('ORD-001').Date_Dernier_Statut__c);
        System.assertEquals(T0, borne('ORD-002').Date_Dernier_Statut__c);
        System.assertEquals(null, borne('ORD-001').Dernier_Code_Erreur__c, 'Le code erreur du plus récent');
    }

    @IsTest
    static void troisStatutsDansLeDesordreLeDernierParHorodatageGagne() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        // Ordre dans la liste : 10:10, 10:15, 10:05
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Charging', null, heure(10)),
            eventStatut('MRK-001', 'Available', null, heure(15)),
            eventStatut('MRK-001', 'Faulted', 'HighTemperature', heure(5))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals('Disponible', b.Statut__c);
        System.assertEquals('Available', b.Statut_OCPP__c);
        System.assertEquals(null, b.Dernier_Code_Erreur__c);
        System.assertEquals(heure(15), b.Date_Dernier_Statut__c);
        System.assertEquals(heure(15), b.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void statutOcppInvalideEstJournaliseMaisLeContactEstConserve() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Statut__c' => 'En charge',
            'Statut_OCPP__c' => 'Charging',
            'Dernier_Code_Erreur__c' => 'Ancien',
            'Joignable__c' => false,
            'Date_Dernier_Contact__c' => heure(-10)
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Bidon', 'AutreErreur', T0)
        });

        Borne__c apres = borne('MRK-001');
        // Statut non touché
        System.assertEquals('En charge', apres.Statut__c);
        System.assertEquals('Charging', apres.Statut_OCPP__c);
        System.assertEquals('Ancien', apres.Dernier_Code_Erreur__c);
        System.assertEquals(null, apres.Date_Dernier_Statut__c);
        // Contact conservé (contrat §6.2 : tout événement reçu)
        System.assertEquals(true, apres.Joignable__c);
        System.assertEquals(T0, apres.Date_Dernier_Contact__c);

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals('STATUT', resultat[0].Type_Evenement__c);
        System.assertEquals('MRK-001', resultat[0].Code_borne__c);
    }

    @IsTest
    static void statutOcppVideEstJournaliseEtNeFaitPasReculerLeContact() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Date_Dernier_Contact__c' => heure(5)
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', null, null, T0)
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals('Disponible', apres.Statut__c);
        System.assertEquals(true, apres.Joignable__c);
        System.assertEquals(heure(5), apres.Date_Dernier_Contact__c, 'Le contact ne recule pas');
        System.assertEquals(1, logs().size());
        System.debug('BORNES=' + [SELECT Id, Code_Borne__c FROM Borne__c]);
        System.debug('LOGS=' + logs());
    }

    @IsTest
    static void horodatageAbsentUtiliseLHeureCourante() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Faulted', 'HighTemperature', null)
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals('Hors service', b.Statut__c);
        System.assertNotEquals(null, b.Date_Dernier_Statut__c);
        System.assertNotEquals(null, b.Date_Dernier_Contact__c);
    }

    // ------------------------------------------------------------------
    // INJOIGNABLE / JOIGNABLE
    // ------------------------------------------------------------------

    @IsTest
    static void injoignableConserveLeStatutEtPositionneLaDateDeContact() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Statut__c' => 'En charge',
            'Statut_OCPP__c' => 'Charging'
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', T0, heure(-3))
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals('En charge', apres.Statut__c, 'Le statut est conservé');
        System.assertEquals('Charging', apres.Statut_OCPP__c);
        System.assertEquals(false, apres.Joignable__c);
        System.assertEquals(heure(-3), apres.Date_Dernier_Contact__c, 'Contact = Dernier_Heartbeat__c');
        System.assertEquals(0, logs().size());
        System.assertEquals(0, [SELECT COUNT() FROM Case], 'Aucun ticket pour une borne injoignable');
    }

    @IsTest
    static void injoignableSansHeartbeatEstJournaliseEtNEffacePasLaDateDeContact() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Statut__c' => 'En charge',
            'Date_Dernier_Contact__c' => heure(-10)
        });

        // Dernier_Heartbeat__c est obligatoire pour INJOIGNABLE (contrat §3.2)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', T0, null)
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals(false, apres.Joignable__c, 'L’absence de heartbeat est quand même constatée');
        System.assertEquals(heure(-10), apres.Date_Dernier_Contact__c, 'La date de contact n’est pas effacée');
        System.assertEquals('En charge', apres.Statut__c);

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals('INJOIGNABLE', resultat[0].Type_Evenement__c);
        System.assertEquals('ERREUR', resultat[0].Niveau__c);
        System.assertEquals('MRK-001', resultat[0].Code_borne__c);
    }

    @IsTest
    static void joignableRemetLaBorneJoignableEtActualiseLeContact() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Statut__c' => 'En charge',
            'Joignable__c' => false,
            'Date_Dernier_Contact__c' => heure(-10)
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventJoignable('MRK-001', T0)
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals(true, apres.Joignable__c);
        System.assertEquals(T0, apres.Date_Dernier_Contact__c);
        System.assertEquals('En charge', apres.Statut__c, 'JOIGNABLE ne change pas le statut');
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void injoignableObsoleteEstIgnoreSiLaBorneADejaDonneSigneDeVie() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        // 1) STATUT à 10:12 (contact 10:12), 2) INJOIGNABLE de 10:10 livré plus tard (autre transaction)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('MRK-001', 'Charging', null, heure(12))
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(true, b.Joignable__c);
        System.assertEquals(heure(12), b.Date_Dernier_Contact__c);
    }

    @IsTest
    static void injoignableAuMemeInstantQueLeDernierContactEstIgnore() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Date_Dernier_Contact__c' => heure(10)
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7))
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals(true, apres.Joignable__c, 'À égalité, le signe de vie l’emporte');
        System.assertEquals(heure(10), apres.Date_Dernier_Contact__c);
    }

    // ------------------------------------------------------------------
    // Séquences dont les horodatages ne suivent pas l'ordre de la liste
    // ------------------------------------------------------------------

    @IsTest
    static void injoignable1010ListeAvantJoignable1005DansLeMemeLot() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        // Chronologie réelle : JOIGNABLE 10:05 puis INJOIGNABLE 10:10 (dernier heartbeat 10:07)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7)),
            eventJoignable('MRK-001', heure(5))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(false, b.Joignable__c, 'Le dernier événement chronologique est INJOIGNABLE');
        System.assertEquals(heure(7), b.Date_Dernier_Contact__c, 'Contact = Dernier_Heartbeat__c');
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void joignable1005LivreApresInjoignable1010DansUnAutreLotEstIgnore() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7))
        });
        // Livré en retard : 10:05 précède le dernier heartbeat (10:07)
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventJoignable('MRK-001', heure(5))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(false, b.Joignable__c);
        System.assertEquals(heure(7), b.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size(), 'Un événement en retard n’est pas une erreur');
    }

    @IsTest
    static void joignableRecentApresInjoignableRemetLaBorneJoignable() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7))
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventJoignable('MRK-001', heure(12))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(true, b.Joignable__c);
        System.assertEquals(heure(12), b.Date_Dernier_Contact__c);
    }

    @IsTest
    static void joignableALHorodatageDuDernierHeartbeatEstConsidereEnRetard() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(5))
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventJoignable('MRK-001', heure(5))
        });

        System.assertEquals(false, borne('MRK-001').Joignable__c);
    }

    @IsTest
    static void injoignableAncienLivreApresUnJoignableRecentEstIgnore() {
        Borne__c b = TestDataFactory.creerBorne('MRK-001', idStation());
        maj(b, new Map<String, Object>{
            'Joignable__c' => false,
            'Date_Dernier_Contact__c' => T0
        });

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventJoignable('MRK-001', heure(12))
        });
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(10), heure(7))
        });

        Borne__c apres = borne('MRK-001');
        System.assertEquals(true, apres.Joignable__c);
        System.assertEquals(heure(12), apres.Date_Dernier_Contact__c);
    }

    @IsTest
    static void statutPlusRecentQueInjoignableRemetJoignableDansLeMemeLot() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', T0, heure(-3)),
            eventStatut('MRK-001', 'Charging', null, heure(1))
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(true, b.Joignable__c);
        System.assertEquals('En charge', b.Statut__c);
        System.assertEquals(heure(1), b.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void injoignablePlusRecentQueStatutListeAvantLuiEstAppliqueDansLeMemeLot() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        // Liste : INJOIGNABLE 10:04 avant STATUT 10:00 ; chronologie : STATUT puis INJOIGNABLE
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventInjoignable('MRK-001', heure(4), heure(1)),
            eventStatut('MRK-001', 'Charging', null, T0)
        });

        Borne__c b = borne('MRK-001');
        System.assertEquals(false, b.Joignable__c);
        System.assertEquals('En charge', b.Statut__c, 'Le statut du STATUT est conservé');
        System.assertEquals(heure(1), b.Date_Dernier_Contact__c);
    }

    @IsTest
    static void sequencesInjoignableJoignableDansUnMemeLot() {
        TestDataFactory.creerBornes(idStation(), 'SEQ', 2);

        BorneEventHandler.handle(new List<Borne_Event__e>{
            // SEQ-001 : perdue puis retrouvée -> joignable
            eventInjoignable('SEQ-001', T0, heure(-3)),
            eventJoignable('SEQ-001', heure(2)),
            // SEQ-002 : retrouvée puis reperdue -> injoignable
            eventJoignable('SEQ-002', T0),
            eventInjoignable('SEQ-002', heure(5), heure(2))
        });

        Borne__c b1 = borne('SEQ-001');
        System.assertEquals(true, b1.Joignable__c);
        System.assertEquals(heure(2), b1.Date_Dernier_Contact__c);

        Borne__c b2 = borne('SEQ-002');
        System.assertEquals(false, b2.Joignable__c);
        System.assertEquals(heure(2), b2.Date_Dernier_Contact__c);
        System.assertEquals(0, logs().size());
    }

    // ------------------------------------------------------------------
    // Bornes inconnues, types non pris en charge
    // ------------------------------------------------------------------

    @IsTest
    static void statutBorneInconnueEcritUneLigneDeJournal() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('INCONNUE-1', 'Faulted', 'HighTemperature', T0)
        });

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals('ERREUR', resultat[0].Niveau__c);
        System.assertEquals('PASSERELLE', resultat[0].Source__c);
        System.assertEquals('STATUT', resultat[0].Type_Evenement__c);
        System.assertEquals('INCONNUE-1', resultat[0].Code_borne__c);
        System.assertNotEquals(null, resultat[0].Message__c);
        System.assertNotEquals(null, resultat[0].Contenu__c, 'Le contenu de l’événement est conservé');
    }

    @IsTest
    static void injoignableEtJoignableBorneInconnueSontJournalises() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('INC-1', 'Faulted', null, T0),
            eventInjoignable('INC-2', T0, heure(-3)),
            eventJoignable('INC-3', T0),
            eventJoignable(null, T0)
        });

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(4, resultat.size());
        Set<String> types = new Set<String>();
        for (Integration_Log__c l : resultat) {
            types.add(l.Type_Evenement__c);
        }
        System.assertEquals(new Set<String>{ 'STATUT', 'INJOIGNABLE', 'JOIGNABLE' }, types);
    }

    @IsTest
    static void codeBorneTropLongEstTronquePourLeJournal() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            eventStatut('X'.repeat(25), 'Faulted', null, T0)
        });

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals(20, resultat[0].Code_borne__c.length());
    }

    // VC-86 : SESSION_DEBUT / SESSION_FIN sont désormais traités (voir SessionsHandlerTest).
    // Sans Transaction_Id, la clé de session ne peut être construite : l'événement est journalisé
    // et aucune session n'est créée ; la borne n'est pas affectée par un événement de session.
    @IsTest
    static void sessionsSansTransactionIdSontJournalisees() {
        TestDataFactory.creerBorne('MRK-001', idStation());
        List<Borne_Event__e> events = new List<Borne_Event__e>();
        for (String type : new List<String>{ 'SESSION_DEBUT', 'SESSION_FIN' }) {
            events.add(new Borne_Event__e(
                Type__c = type, Message_Id__c = 'x', Code_Borne__c = 'MRK-001', Horodatage__c = T0
            ));
        }

        BorneEventHandler.handle(events);

        System.assertEquals(2, logs().size(), 'Chaque session sans Transaction_Id est journalisée');
        System.assertEquals(0, [SELECT COUNT() FROM Session_Recharge__c]);
        Borne__c b = borne('MRK-001');
        System.assertEquals('Disponible', b.Statut__c, 'Une session ne change pas le statut de la borne');
        System.assertEquals(null, b.Date_Dernier_Contact__c, 'Une session ne touche pas le contact de la borne');
    }

    @IsTest
    static void typeInconnuOuVideEstJournalise() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            new Borne_Event__e(Type__c = 'TYPE_BIDON', Message_Id__c = 'x', Code_Borne__c = 'MRK-001', Horodatage__c = T0),
            new Borne_Event__e(Type__c = null, Message_Id__c = 'y', Code_Borne__c = 'MRK-001', Horodatage__c = T0)
        });

        System.assertEquals(2, logs().size());
        System.assertEquals('Disponible', borne('MRK-001').Statut__c);
    }

    // ------------------------------------------------------------------
    // Robustesse : erreurs partielles, doublons, listes vides, lots
    // ------------------------------------------------------------------

    @IsTest
    static void uneErreurSurUneBorneNeBloquePasLesAutres() {
        TestDataFactory.creerBornes(idStation(), 'ERR', 2);

        BorneEventHandler.handle(new List<Borne_Event__e>{
            // Code erreur trop long pour Borne__c.Dernier_Code_Erreur__c (40) : la mise à jour échoue
            eventStatut('ERR-001', 'Faulted', 'X'.repeat(41), T0),
            eventStatut('ERR-002', 'Faulted', 'HighTemperature', T0)
        });

        System.assertEquals('Disponible', borne('ERR-001').Statut__c, 'ERR-001 en erreur');
        System.assertEquals('Hors service', borne('ERR-002').Statut__c, 'ERR-002 traitée malgré l’erreur');

        List<Integration_Log__c> resultat = logs();
        System.assertEquals(1, resultat.size());
        System.assertEquals('ERR-001', resultat[0].Code_borne__c);
        System.assertEquals('STATUT', resultat[0].Type_Evenement__c);
    }

    @IsTest
    static void evenementsDupliquesOuRejouesSontIdempotents() {
        TestDataFactory.creerBornes(idStation(), 'DUP', 2);
        Borne_Event__e statut = eventStatut('DUP-001', 'Faulted', 'HighTemperature', T0);
        Borne_Event__e injoignable = eventInjoignable('DUP-002', T0, heure(-3));

        // Même événement deux fois dans le lot, puis rejoué dans un second appel
        BorneEventHandler.handle(new List<Borne_Event__e>{ statut, statut, injoignable, injoignable });
        BorneEventHandler.handle(new List<Borne_Event__e>{ statut, injoignable });

        Borne__c b1 = borne('DUP-001');
        System.assertEquals('Hors service', b1.Statut__c);
        System.assertEquals(T0, b1.Date_Dernier_Statut__c);

        Borne__c b2 = borne('DUP-002');
        System.assertEquals(false, b2.Joignable__c);
        System.assertEquals(heure(-3), b2.Date_Dernier_Contact__c);

        System.assertEquals(0, logs().size());
        System.assertEquals(2, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c LIKE 'DUP-%']);
    }

    @IsTest
    static void listeNulleOuVideNeFaitRien() {
        BorneEventHandler.handle(null);
        BorneEventHandler.handle(new List<Borne_Event__e>());
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void lotDe200StatutsSansRequeteDansUneBoucle() {
        List<Borne__c> bornes = TestDataFactory.creerBornes(idStation(), 'BLK', 200);

        List<Borne_Event__e> events = new List<Borne_Event__e>();
        for (Borne__c b : bornes) {
            events.add(eventStatut(b.Code_Borne__c, 'Faulted', 'HighTemperature', T0));
        }

        Integer requetesAvant = Limits.getQueries();
        Integer dmlAvant = Limits.getDmlStatements();
        BorneEventHandler.handle(events);
        Integer requetes = Limits.getQueries() - requetesAvant;
        Integer dml = Limits.getDmlStatements() - dmlAvant;

        System.assert(requetes <= 10, 'Requêtes SOQL utilisées : ' + requetes);
        System.assert(dml <= 5, 'Instructions DML utilisées : ' + dml);
        System.assertEquals(200, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c LIKE 'BLK-%' AND Statut__c = 'Hors service']);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void lotMixteDe200EvenementsDansLeDesordre() {
        List<Borne__c> bornes = TestDataFactory.creerBornes(idStation(), 'MIX', 200);
        List<Borne__c> aRendreInjoignables = new List<Borne__c>();
        for (Integer i = 135; i < 200; i++) {
            aRendreInjoignables.add(new Borne__c(
                Id = bornes[i].Id,
                Joignable__c = false
            ));
        }
        update aRendreInjoignables;

        // Liste construite à l'envers : les horodatages décroissent le long de la liste
        List<Borne_Event__e> events = new List<Borne_Event__e>();
        for (Integer i = 199; i >= 0; i--) {
            String code = bornes[i].Code_Borne__c;
            if (i < 70) {
                events.add(eventStatut(code, 'Faulted', 'HighTemperature', heure(i)));
            } else if (i < 135) {
                events.add(eventInjoignable(code, heure(i), heure(-3)));
            } else {
                events.add(eventJoignable(code, heure(i)));
            }
        }

        Integer requetesAvant = Limits.getQueries();
        Integer dmlAvant = Limits.getDmlStatements();
        BorneEventHandler.handle(events);
        Integer requetes = Limits.getQueries() - requetesAvant;
        Integer dml = Limits.getDmlStatements() - dmlAvant;

        System.assert(requetes <= 10, 'Requêtes SOQL utilisées : ' + requetes);
        System.assert(dml <= 5, 'Instructions DML utilisées : ' + dml);
        System.assertEquals(70, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c LIKE 'MIX-%' AND Statut__c = 'Hors service']);
        System.assertEquals(65, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c LIKE 'MIX-%' AND Joignable__c = false]);
        System.assertEquals(135, [SELECT COUNT() FROM Borne__c WHERE Code_Borne__c LIKE 'MIX-%' AND Joignable__c = true]);
        System.assertEquals(0, logs().size());
    }
    private static void maj(Borne__c b, Map<String, Object> valeurs) {
    Borne__c m = new Borne__c(Id = b.Id);

    for (String champ : valeurs.keySet()) {
        m.put(champ, valeurs.get(champ));
    }

    update m;
}
    // ------------------------------------------------------------------
    // MESURE_AGREGEE
    // ------------------------------------------------------------------

    @IsTest
    static void mesureAgregeeCreeUneMesureLieeALaBorne() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        BorneEventHandler.handle(new List<Borne_Event__e>{
            new Borne_Event__e(
                Type__c = 'MESURE_AGREGEE',
                Message_Id__c = 'MSG-TEST-001',
                Code_Borne__c = 'MRK-001',
                Horodatage__c = T0,
                Periode_Debut__c = heure(-5),
                Periode_Fin__c = T0,
                Nb_Mesures__c = 5,
                Energie_Wh__c = 1200,
                Puissance_Moy_W__c = 7200,
                Temperature_Moy_C__c = 32.5,
                Temperature_Max_C__c = 38.0,
                Tension_Moy_V__c = 230.0
            )
        });

        List<Mesure_Borne__c> resultat = [
            SELECT Borne__c, Message_Id__c, Nb_Mesures__c,
                    Energie_Wh__c, Puissance_Moy_W__c,
                    Temperature_Moy_C__c, Temperature_Max_C__c,
                    Tension_Moy_V__c
            FROM Mesure_Borne__c
            WHERE Message_Id__c = 'MSG-TEST-001'
        ];

        System.assertEquals(1, resultat.size());
        System.assertEquals(borne('MRK-001').Id, resultat[0].Borne__c);
        System.assertEquals(1200, resultat[0].Energie_Wh__c);
        System.assertEquals(5, resultat[0].Nb_Mesures__c);
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void mesureAgregeeRejoueeNeCreePasDeDoublon() {
        TestDataFactory.creerBorne('MRK-001', idStation());

        Borne_Event__e event = new Borne_Event__e(
            Type__c = 'MESURE_AGREGEE',
            Message_Id__c = 'MSG-TEST-002',
            Code_Borne__c = 'MRK-001',
            Horodatage__c = T0,
            Periode_Debut__c = heure(-5),
            Periode_Fin__c = T0,
            Nb_Mesures__c = 5,
            Energie_Wh__c = 1200,
            Puissance_Moy_W__c = 7200,
            Temperature_Moy_C__c = 32.5,
            Temperature_Max_C__c = 38.0,
            Tension_Moy_V__c = 230.0
        );

        BorneEventHandler.handle(new List<Borne_Event__e>{ event });
        BorneEventHandler.handle(new List<Borne_Event__e>{ event });

        System.assertEquals(
            1,
            [SELECT COUNT() FROM Mesure_Borne__c WHERE Message_Id__c = 'MSG-TEST-002']
        );
        System.assertEquals(0, logs().size());
    }

    @IsTest
    static void mesureAgregeeBorneInconnueEstJournalisee() {
        BorneEventHandler.handle(new List<Borne_Event__e>{
            new Borne_Event__e(
                Type__c = 'MESURE_AGREGEE',
                Message_Id__c = 'MSG-TEST-003',
                Code_Borne__c = 'INCONNUE',
                Horodatage__c = T0,
                Periode_Debut__c = heure(-5),
                Periode_Fin__c = T0,
                Nb_Mesures__c = 5,
                Energie_Wh__c = 1200,
                Puissance_Moy_W__c = 7200,
                Temperature_Moy_C__c = 32.5,
                Temperature_Max_C__c = 38.0,
                Tension_Moy_V__c = 230.0
            )
        });

        System.assertEquals(0, [SELECT COUNT() FROM Mesure_Borne__c]);
        System.assertEquals(1, logs().size());
        System.assertEquals('MESURE_AGREGEE', logs()[0].Type_Evenement__c);
    }
 @IsTest
    static void faultedCreeTicketEtAffecteAuTechnicien() {
        User tech = TestDataFactory.creerTechnicien('vc97t1');
        Station__c station = TestDataFactory.creerStation(
            'ST-VC97-01', 'Marrakech', tech.Id
        );
        Borne__c b = TestDataFactory.creerBorne(
            'MRK-VC97-001', station.Id
        );

        Test.startTest();
        Database.SaveResult publication = EventBus.publish(
            eventStatut(
                'MRK-VC97-001',
                'Faulted',
                'HighTemperature',
                System.now()
            )
        );
        Test.stopTest();

        System.assert(publication.isSuccess());

        List<Case> tickets = [
            SELECT Id, Type, Origin, Priority, Status,
                   Borne__c, Code_Erreur__c, OwnerId
            FROM Case
            WHERE Borne__c = :b.Id
        ];

        System.assertEquals(1, tickets.size(), 'Un seul ticket doit être créé');

        Case ticket = tickets[0];
        System.assertEquals('Panne', ticket.Type);
        System.assertEquals('Borne', ticket.Origin);
        System.assertEquals('High', ticket.Priority);
        System.assertEquals('Nouveau', ticket.Status);
        System.assertEquals(b.Id, ticket.Borne__c);
        System.assertEquals('HighTemperature', ticket.Code_Erreur__c);
        System.assertEquals(tech.Id, ticket.OwnerId);
    }

    @IsTest
    static void borneAvecTicketOuvertNeCreePasDeDoublon() {
        User tech = TestDataFactory.creerTechnicien('vc97t2');
        Station__c station = TestDataFactory.creerStation(
            'ST-VC97-02', 'Marrakech', tech.Id
        );
        Borne__c b = TestDataFactory.creerBorne(
            'MRK-VC97-002', station.Id
        );

        Case ticketExistant = new Case(
            Subject = 'Ticket existant VC-97',
            Type = 'Panne',
            Origin = 'Borne',
            Priority = 'High',
            Status = 'Nouveau',
            Borne__c = b.Id,
            OwnerId = tech.Id
        );
        insert ticketExistant;

        Test.startTest();
        Database.SaveResult publication = EventBus.publish(
            eventStatut(
                'MRK-VC97-002',
                'Faulted',
                'HighTemperature',
                System.now()
            )
        );
        Test.stopTest();

        System.assert(publication.isSuccess());

        List<Case> tickets = [
            SELECT Id
            FROM Case
            WHERE Borne__c = :b.Id
            AND IsClosed = false
        ];

        System.assertEquals(
            1,
            tickets.size(),
            'Aucun deuxième ticket ne doit être créé'
        );
        System.assertEquals(ticketExistant.Id, tickets[0].Id);
    }   
        @IsTest
    static void lotDe200FaultedCree200TicketsEtLesAffecte() {
        User tech = TestDataFactory.creerTechnicien('vc97bulk');

        Station__c station = TestDataFactory.creerStation(
            'ST-VC97-BULK',
            'Marrakech',
            tech.Id
        );

        List<Borne__c> bornes = TestDataFactory.creerBornes(
            station.Id,
            'VC97B',
            200
        );

        List<Borne_Event__e> evenements = new List<Borne_Event__e>();
        Set<Id> borneIds = new Set<Id>();

        for (Borne__c b : bornes) {
            borneIds.add(b.Id);

            evenements.add(
                eventStatut(
                    b.Code_Borne__c,
                    'Faulted',
                    'HighTemperature',
                    System.now()
                )
            );
        }

        Test.startTest();

        List<Database.SaveResult> publications =
            EventBus.publish(evenements);

        Test.stopTest();

        System.assertEquals(200, publications.size());

        for (Database.SaveResult publication : publications) {
            System.assert(
                publication.isSuccess(),
                'Chaque événement doit être publié correctement'
            );
        }

        List<Case> tickets = [
            SELECT Id, Borne__c, Type, Origin, Priority,
                   Status, Code_Erreur__c, OwnerId
            FROM Case
            WHERE Borne__c IN :borneIds
        ];

        System.assertEquals(
            200,
            tickets.size(),
            'Les 200 bornes doivent avoir chacune un ticket'
        );

        for (Case ticket : tickets) {
            System.assertEquals('Panne', ticket.Type);
            System.assertEquals('Borne', ticket.Origin);
            System.assertEquals('High', ticket.Priority);
            System.assertEquals('Nouveau', ticket.Status);
            System.assertEquals('HighTemperature', ticket.Code_Erreur__c);
            System.assertEquals(tech.Id, ticket.OwnerId);
        }
    }

}


