
@IsTest
private class IndicateursBorneTest {

    private static final Datetime CALCUL =
        Datetime.newInstanceGmt(2026, 12, 1, 0, 5, 0);

    private static Datetime dateUtc(
        Integer mois, Integer jour, Integer heure
    ) {
        return Datetime.newInstanceGmt(2026, mois, jour, heure, 0, 0);
    }

    private static Mesure_Borne__c mesure(
        Id borneId,
        Datetime periode,
        Decimal tempMoy,
        Decimal tempMax,
        Decimal tension,
        Decimal energie
    ) {
        return new Mesure_Borne__c(
            Borne__c = borneId,
            Periode_Fin__c = periode,
            Temperature_Moy_C__c = tempMoy,
            Temperature_Max_C__c = tempMax,
            Tension_Moy_V__c = tension,
            Energie_Wh__c = energie
        );
    }

    private static Session_Recharge__c session(
        Id borneId,
        Datetime fin
    ) {
        return new Session_Recharge__c(
            Borne__c = borneId,
            Date_Fin__c = fin,
            Statut__c = 'Terminée'
        );
    }

    private static Case ticket(
        Id borneId,
        String creation,
        String cloture
    ) {
        String donnees =
            '{"attributes":{"type":"Case"},'
            + '"Borne__c":"' + String.valueOf(borneId) + '",'
            + '"Type":"Panne",'
            + '"CreatedDate":"' + creation + '"';

        if (cloture != null) {
            donnees += ',"ClosedDate":"' + cloture + '"';
        }

        return (Case) JSON.deserialize(
            donnees + '}',
            Case.class
        );
    }

    /**
     * Les 10 cas correspondent à
     * ai-service/tests/exemples_indicateurs.json.
     */
    @IsTest
    static void testDixCasReferenceVC90() {

        Station__c station = TestDataFactory.creerStation(
            'ST-VC95-01', 'Marrakech', null
        );

        Borne__c principale = TestDataFactory.creerBorne(
            'MRK-001', station.Id
        );

        Borne__c autre = TestDataFactory.creerBorne(
            'CAS-005', station.Id
        );

        for (Integer numero = 1; numero <= 10; numero++) {

            Boolean sansTicket = numero == 2 || numero == 10;
            Boolean panneOuverte = numero == 4;
            Boolean picThermique = numero == 3;
            Boolean energieConstante = numero == 8;

            Id idBorne = numero == 2 ? autre.Id : principale.Id;
            Id idAutre = numero == 2 ? principale.Id : autre.Id;

            String code = numero == 2 ? 'CAS-001' : 'MRK-001';

            Date miseEnService = numero == 2
                ? Date.newInstance(2026, 1, 1)
                : Date.newInstance(2026, 6, 1);

            Borne__c borne = new Borne__c(
                Id = idBorne,
                Code_Borne__c = code,
                Date_Mise_En_Service__c = miseEnService
            );

            Decimal compteur23 = energieConstante ? 1000 : 2000;
            Decimal compteur24 = energieConstante ? 1000 : 2500;

            List<Mesure_Borne__c> mesures =
                new List<Mesure_Borne__c>{
                    mesure(
                        idBorne, dateUtc(11, 30, 0),
                        30, 35, 230, 1000
                    ),
                    mesure(
                        idBorne, dateUtc(11, 30, 23),
                        40, picThermique ? 95 : 45,
                        220, compteur23
                    ),
                    mesure(
                        idBorne, dateUtc(12, 1, 0),
                        50, 60, 240, compteur24
                    )
                };

            List<Session_Recharge__c> sessions =
                new List<Session_Recharge__c>();

            if (numero != 2 && numero != 8) {
                sessions.add(
                    session(idBorne, dateUtc(11, 30, 12))
                );
            }

            List<Case> tickets = new List<Case>();

            if (!sansTicket) {
                tickets.add(
                    ticket(
                        idBorne,
                        '2026-11-20T10:00:00.000Z',
                        panneOuverte
                            ? null
                            : '2026-11-21T12:00:00.000Z'
                    )
                );
            }

            // Cas 5 : données anciennes exclues.
            if (numero == 5) {
                sessions.add(
                    session(idBorne, dateUtc(11, 29, 12))
                );

                tickets.add(
                    ticket(
                        idBorne,
                        '2026-10-01T10:00:00.000Z',
                        '2026-10-02T10:00:00.000Z'
                    )
                );
            }

            // Cas 6 : plusieurs statuts Faulted dans le
            // simulateur, mais un seul ticket réel.
            // Seul le Case compte, pas les statuts.

            // Cas 7 : événements futurs exclus.
            if (numero == 7) {
                mesures.add(
                    mesure(
                        idBorne, dateUtc(12, 1, 1),
                        50, 110, 240, 5000
                    )
                );

                sessions.add(
                    session(idBorne, dateUtc(12, 1, 11))
                );

                tickets.add(
                    ticket(
                        idBorne,
                        '2026-12-01T10:00:00.000Z',
                        null
                    )
                );
            }

            // Cas 9 : données d'une autre borne ignorées.
            if (numero == 9) {
                mesures.add(
                    mesure(
                        idAutre, dateUtc(12, 1, 0),
                        50, 115, 240, 9000
                    )
                );

                sessions.add(
                    session(idAutre, dateUtc(11, 30, 12))
                );

                tickets.add(
                    ticket(
                        idAutre,
                        '2026-11-30T10:00:00.000Z',
                        null
                    )
                );
            }

            Integer requetesAvant = Limits.getQueries();

            List<IndicateursBorne.Indicateurs> resultats =
                IndicateursBorne.calculerDepuisDonnees(
                    new List<Borne__c>{ borne },
                    mesures,
                    sessions,
                    tickets,
                    CALCUL
                );

            System.assertEquals(
                requetesAvant,
                Limits.getQueries(),
                'Aucune requête SOQL dans le calcul pur'
            );

            System.assertEquals(1, resultats.size());

            IndicateursBorne.Indicateurs r = resultats[0];

            String contexte = 'Cas de référence VC-90 n°'
                + String.valueOf(numero);

            Integer pannesAttendues = sansTicket ? 0 : 1;
            Integer sessionsAttendues =
                (numero == 2 || numero == 8) ? 0 : 1;

            Integer maintenanceAttendue =
                numero == 2 ? 334
                : (numero == 4 || numero == 10 ? 183 : 10);

            System.assertEquals(code, r.code_borne, contexte);
            System.assertEquals(
                numero == 2 ? 11 : 6,
                r.age_mois, contexte
            );
            System.assertEquals(
                45.0, r.temperature_moy_24h, contexte
            );
            System.assertEquals(
                picThermique ? 95.0 : 60.0,
                r.temperature_max_24h, contexte
            );
            System.assertEquals(
                60.0, r.temperature_max_1h, contexte
            );
            System.assertEquals(
                230.0, r.tension_moy_24h, contexte
            );
            System.assertEquals(
                energieConstante ? 0.0 : 1.5,
                r.energie_24h_kwh, contexte
            );
            System.assertEquals(
                sessionsAttendues, r.nb_sessions_24h, contexte
            );
            System.assertEquals(
                pannesAttendues, r.nb_pannes_30j, contexte
            );
            System.assertEquals(
                maintenanceAttendue,
                r.jours_depuis_maintenance,
                contexte
            );
            System.assertEquals(
                2, r.nb_mesures_24h, contexte
            );
        }
    }

    @IsTest
    static void testCalculEnMasse15Bornes() {

        Station__c station = TestDataFactory.creerStation(
            'ST-VC95-BULK', 'Marrakech', null
        );

        List<Borne__c> bornes = TestDataFactory.creerBornes(
            station.Id, 'VC95', 15
        );

        // Calcul à HH:05 en UTC.
        Datetime maintenant = System.now();
        Datetime fin = Datetime.newInstanceGmt(
            maintenant.yearGmt(),
            maintenant.monthGmt(),
            maintenant.dayGmt(),
            maintenant.hourGmt(), 0, 0
        );
        Datetime calcul = fin.addMinutes(5);
        Datetime debut = fin.addHours(-24);

        List<Id> idsBornes = new List<Id>();
        List<Mesure_Borne__c> mesures =
            new List<Mesure_Borne__c>();

        for (Integer i = 0; i < bornes.size(); i++) {
            idsBornes.add(bornes[i].Id);

            for (Integer h = 0; h < 3; h++) {
                Datetime periode = h == 0
                    ? debut
                    : (h == 1 ? fin.addHours(-1) : fin);

                mesures.add(new Mesure_Borne__c(
                    Borne__c = bornes[i].Id,
                    Message_Id__c = 'VC95-' + i + '-' + h,
                    Periode_Debut__c = periode.addHours(-1),
                    Periode_Fin__c = periode,
                    Nb_Mesures__c = 120,
                    Energie_Wh__c = h == 0 ? 1000
                        : (h == 1 ? 2000 : 2500),
                    Puissance_Moy_W__c = 7200,
                    Temperature_Moy_C__c = h == 0 ? 30
                        : (h == 1 ? 40 : 50),
                    Temperature_Max_C__c = h == 0 ? 35
                        : (h == 1 ? 45 : 60),
                    Tension_Moy_V__c = h == 0 ? 230
                        : (h == 1 ? 220 : 240)
                ));
            }
        }

        // Insertion en masse des 45 mesures.
        insert mesures;

        Test.startTest();

        Integer requetesAvant = Limits.getQueries();

        List<IndicateursBorne.Indicateurs> resultats =
            IndicateursBorne.calculer(idsBornes, calcul);

        Integer requetesUtilisees =
            Limits.getQueries() - requetesAvant;

        Test.stopTest();

        System.assertEquals(15, resultats.size());

        // Les 15 bornes doivent utiliser seulement 4 requêtes.
        System.assertEquals(4, requetesUtilisees);

        for (IndicateursBorne.Indicateurs r : resultats) {
            System.assertEquals(45.0, r.temperature_moy_24h);
            System.assertEquals(60.0, r.temperature_max_24h);
            System.assertEquals(60.0, r.temperature_max_1h);
            System.assertEquals(230.0, r.tension_moy_24h);
            System.assertEquals(1.5, r.energie_24h_kwh);
            System.assertEquals(2, r.nb_mesures_24h);
            System.assertEquals(0, r.nb_sessions_24h);
            System.assertEquals(0, r.nb_pannes_30j);
        }
    }

    @IsTest
    static void testBorneSansMesuresNeBloquePasLeLot() {

        Station__c station = TestDataFactory.creerStation(
            'ST-VC95-MISS', 'Marrakech', null
        );

        List<Borne__c> bornes = TestDataFactory.creerBornes(
            station.Id, 'VC95-MISS', 2
        );

        Id borneValide = bornes[0].Id;

        Datetime calcul = Datetime.newInstanceGmt(
            2026, 12, 1, 0, 5, 0
        );

        List<Mesure_Borne__c> mesures = new List<Mesure_Borne__c>{
            mesure(
                borneValide,
                Datetime.newInstanceGmt(2026, 11, 30, 0, 0, 0),
                30, 35, 230, 1000
            ),
            mesure(
                borneValide,
                Datetime.newInstanceGmt(2026, 11, 30, 23, 0, 0),
                40, 45, 220, 2000
            ),
            mesure(
                borneValide,
                Datetime.newInstanceGmt(2026, 12, 1, 0, 0, 0),
                50, 60, 240, 2500
            )
        };

        List<IndicateursBorne.Indicateurs> resultats =
            IndicateursBorne.calculerDepuisDonnees(
                bornes,
                mesures,
                new List<Session_Recharge__c>(),
                new List<Case>(),
                calcul
            );

        System.assertEquals(
            1,
            resultats.size(),
            'La borne sans mesures ne doit pas bloquer la borne valide'
        );

        System.assertEquals(
            bornes[0].Code_Borne__c,
            resultats[0].code_borne
        );
    }

@IsTest
static void testCompteurEnergieManquantNeBloquePasLeLot() {
    Station__c station = TestDataFactory.creerStation(
        'ST-VC95-ENERGIE', 'Marrakech', null
    );

    List<Borne__c> bornes = TestDataFactory.creerBornes(
        station.Id, 'VC95-E', 2
    );

    Id valide = bornes[0].Id;
    Id incomplet = bornes[1].Id;

    List<Mesure_Borne__c> mesures = new List<Mesure_Borne__c>{
        // Première borne : historique complet.
        mesure(valide, dateUtc(11, 30, 0), 30, 35, 230, 1000),
        mesure(valide, dateUtc(11, 30, 23), 40, 45, 220, 2000),
        mesure(valide, dateUtc(12, 1, 0), 50, 60, 240, 2500),

        // Deuxième borne : compteur initial absent.
        mesure(incomplet, dateUtc(11, 30, 23), 40, 45, 220, 2000),
        mesure(incomplet, dateUtc(12, 1, 0), 50, 60, 240, 2500)
    };

    List<IndicateursBorne.Indicateurs> resultats =
        IndicateursBorne.calculerDepuisDonnees(
            bornes,
            mesures,
            new List<Session_Recharge__c>(),
            new List<Case>(),
            CALCUL
        );

    System.assertEquals(
        1,
        resultats.size(),
        'Une borne sans compteur initial ne doit pas bloquer le lot'
    );

    System.assertEquals(
        bornes[0].Code_Borne__c,
        resultats[0].code_borne
    );
}

@IsTest
static void testCompteurEnergieNegatifNeBloquePasLeLot() {

    Station__c station = TestDataFactory.creerStation(
        'ST-VC95-NEG', 'Marrakech', null
    );

    List<Borne__c> bornes = TestDataFactory.creerBornes(
        station.Id, 'VC95-NEG', 2
    );

    Id valide = bornes[0].Id;
    Id invalide = bornes[1].Id;

    List<Mesure_Borne__c> mesures = new List<Mesure_Borne__c>{
        // Borne valide : énergie positive.
        mesure(valide, dateUtc(11, 30, 0), 30, 35, 230, 1000),
        mesure(valide, dateUtc(11, 30, 23), 40, 45, 220, 2000),
        mesure(valide, dateUtc(12, 1, 0), 50, 60, 240, 2500),

        // Borne invalide : compteur final inférieur au début.
        mesure(invalide, dateUtc(11, 30, 0), 30, 35, 230, 3000),
        mesure(invalide, dateUtc(11, 30, 23), 40, 45, 220, 2000),
        mesure(invalide, dateUtc(12, 1, 0), 50, 60, 240, 1000)
    };

    List<IndicateursBorne.Indicateurs> resultats =
        IndicateursBorne.calculerDepuisDonnees(
            bornes,
            mesures,
            new List<Session_Recharge__c>(),
            new List<Case>(),
            CALCUL
        );

    System.assertEquals(
        1,
        resultats.size(),
        'La borne invalide ne doit pas bloquer le lot'
    );

    System.assertEquals(
        bornes[0].Code_Borne__c,
        resultats[0].code_borne
    );

    System.assertEquals(
        1.5,
        resultats[0].energie_24h_kwh
    );
}

@IsTest
static void testIdentifierBornesExclues() {

    // Trois bornes attendues.
    List<Borne__c> bornes = new List<Borne__c>{
        new Borne__c(Code_Borne__c = 'MRK-001'),
        new Borne__c(Code_Borne__c = 'MRK-002'),
        new Borne__c(Code_Borne__c = 'MRK-003')
    };

    // Les indicateurs sont disponibles pour seulement deux bornes.
    IndicateursBorne.Indicateurs premier =
        new IndicateursBorne.Indicateurs();
    premier.code_borne = 'MRK-001';

    IndicateursBorne.Indicateurs deuxieme =
        new IndicateursBorne.Indicateurs();
    deuxieme.code_borne = 'MRK-002';

    List<IndicateursBorne.Indicateurs> calcules =
        new List<IndicateursBorne.Indicateurs>{
            premier, deuxieme
        };

    Set<String> exclus = IndicateursBorne.identifierBornesExclues(
        bornes, calcules
    );

    System.assertEquals(
        1,
        exclus.size(),
        'Une seule borne doit être exclue'
    );

    System.assert(
        exclus.contains('MRK-003'),
        'MRK-003 doit être identifiée comme exclue'
    );

    System.assert(
        !exclus.contains('MRK-001'),
        'MRK-001 possède des indicateurs valides'
    );
}
}
