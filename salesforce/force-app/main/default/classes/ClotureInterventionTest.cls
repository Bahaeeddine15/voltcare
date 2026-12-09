/**
 * Tests des automatisations de clôture d'intervention (VC-99 / US-18).
 *
 * Couvre :
 *   - la règle de validation Resolution_obligatoire_a_la_cloture (toujours active) ;
 *   - le champ formule Case.Duree_Reparation_Heures__c (toujours actif) ;
 *   - le Flow Cloture_Intervention (remise de la borne à « Disponible »).
 *
 * Tests métier STRICTS : chaque méthode assère toujours le résultat attendu,
 * sans tenir compte de l'état d'activation du Flow. Les méthodes qui vérifient
 * le comportement du Flow Cloture_Intervention (remise de la borne à Disponible,
 * actualisation de Date_Dernier_Statut__c, borne témoin inchangée, absence de
 * réécriture sur un ticket déjà fermé) ÉCHOUERONT tant que le Flow est en « Draft ».
 * Elles doivent donc être exécutées APRÈS activation contrôlée du Flow.
 *
 * Réutilise TestDataFactory. Les bornes sont mises « Hors service » SANS
 * Statut_OCPP__c = « Faulted » afin de ne pas déclencher le Flow Ticket_de_panne
 * (qui exige les deux conditions). Les stations sont créées sans technicien pour
 * ne pas déclencher la réaffectation du Flow Affectation (Create / before save).
 * Chaque méthode crée ses propres données (codes préfixés VC99-) : aucune
 * dépendance à des enregistrements existants de l'org ni à un ordre d'exécution.
 *
 * Références : strategie-tests.md §3.3, user-stories.md US-18, dictionnaire-donnees.md.
 */
@IsTest
private class ClotureInterventionTest {

    private static final String STATUT_DISPONIBLE   = 'Disponible';
    private static final String STATUT_HORS_SERVICE = 'Hors service';
    private static final String STATUT_CLOTURE      = 'Clôturé';
    private static final String RESOLUTION_REPARE   = 'Réparé';

    // ------------------------------------------------------------------
    // Utilitaires
    // ------------------------------------------------------------------

    /**
     * Crée une station (sans technicien), une borne et met celle-ci « Hors service »
     * sans Statut_OCPP__c pour ne pas déclencher le Flow Ticket_de_panne.
     */
    private static Borne__c borneHorsService(String codeStation, String codeBorne) {
        Station__c station = TestDataFactory.creerStation(codeStation, 'Marrakech', null);
        Borne__c borne = TestDataFactory.creerBorne(codeBorne, station.Id);
        // Update minimal (Id + champ modifié) : ne pas réémettre le champ
        // Master-Detail non modifiable Station__c lors de la mise à jour.
        update new Borne__c(Id = borne.Id, Statut__c = STATUT_HORS_SERVICE);
        borne.Statut__c = STATUT_HORS_SERVICE;
        return borne;
    }

    private static Borne__c relire(Id borneId) {
        return [
            SELECT Id, Statut__c, Date_Dernier_Statut__c
            FROM Borne__c
            WHERE Id = :borneId
        ];
    }

    // ------------------------------------------------------------------
    // Règle de validation (toujours active)
    // ------------------------------------------------------------------

    @IsTest
    static void testClotureSansResolutionRefusee() {
        Borne__c borne = borneHorsService('ST-VC99-01', 'VC99-001');
        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Panne');

        Boolean refusee = false;
        String message = '';

        Test.startTest();
        try {
            ticket.Status = STATUT_CLOTURE; // sans renseigner Resolution__c
            update ticket;
        } catch (DmlException e) {
            refusee = true;
            message = e.getMessage();
        }
        Test.stopTest();

        System.assert(
            refusee,
            'La clôture sans résolution doit être refusée par la règle de validation'
        );
        System.assert(
            message.contains('résolution'),
            'Le message d\'erreur doit mentionner la résolution obligatoire. Reçu : ' + message
        );

        Case apres = [SELECT Id, IsClosed FROM Case WHERE Id = :ticket.Id];
        System.assertEquals(
            false,
            apres.IsClosed,
            'Le ticket ne doit pas être clôturé après le refus'
        );
    }

    @IsTest
    static void testClotureAvecResolutionReparee() {
        Borne__c borne = borneHorsService('ST-VC99-02', 'VC99-002');
        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Panne');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        Case apres = [
            SELECT Id, IsClosed, Resolution__c
            FROM Case
            WHERE Id = :ticket.Id
        ];
        System.assertEquals(true, apres.IsClosed, 'Le ticket doit être clôturé');
        System.assertEquals(
            RESOLUTION_REPARE,
            apres.Resolution__c,
            'La résolution renseignée doit être conservée'
        );
    }

    // ------------------------------------------------------------------
    // Comportement du Flow Cloture_Intervention
    // (exige le Flow ACTIF : à exécuter après activation contrôlée)
    // ------------------------------------------------------------------

    @IsTest
    static void testCloturePanneRemetSeulementLaBorneAssociee() {
        Borne__c borneTicket = borneHorsService('ST-VC99-03A', 'VC99-003A');
        Borne__c borneTemoin = borneHorsService('ST-VC99-03B', 'VC99-003B');

        Case ticket = TestDataFactory.creerTicket(borneTicket.Id, UserInfo.getUserId(), 'Panne');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        Borne__c associee = relire(borneTicket.Id);
        Borne__c temoin = relire(borneTemoin.Id);

        System.assertEquals(
            STATUT_DISPONIBLE,
            associee.Statut__c,
            'La borne du ticket Panne clôturé doit repasser Disponible'
        );
        System.assertEquals(
            STATUT_HORS_SERVICE,
            temoin.Statut__c,
            'La borne non associée au ticket ne doit pas être modifiée'
        );
    }

    @IsTest
    static void testDateDernierStatutActualiseeALaCloture() {
        Station__c station = TestDataFactory.creerStation('ST-VC99-04', 'Marrakech', null);
        Borne__c borne = TestDataFactory.creerBorne('VC99-004', station.Id);

        // On fixe une date ancienne et connue pour prouver l'actualisation réelle
        // (et non une simple valeur non nulle).
        Datetime dateAncienne = Datetime.newInstance(2025, 1, 1, 8, 0, 0);
        // Update minimal (Id + champs modifiés) : ne pas réémettre Station__c (Master-Detail).
        update new Borne__c(
            Id = borne.Id,
            Statut__c = STATUT_HORS_SERVICE,
            Date_Dernier_Statut__c = dateAncienne
        );

        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Panne');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        Borne__c apres = relire(borne.Id);
        System.assertEquals(
            STATUT_DISPONIBLE,
            apres.Statut__c,
            'La borne doit repasser Disponible à la clôture'
        );
        System.assert(
            apres.Date_Dernier_Statut__c > dateAncienne,
            'Date_Dernier_Statut__c doit être actualisée à l\'heure de clôture '
                + '(ancienne=' + dateAncienne + ', après=' + apres.Date_Dernier_Statut__c + ')'
        );
    }

    @IsTest
    static void testModificationCasFermeNeRemetPasLaBorne() {
        Borne__c borne = borneHorsService('ST-VC99-05', 'VC99-005');
        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Panne');

        // Première clôture : le Flow remet la borne Disponible.
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;

        System.assertEquals(
            STATUT_DISPONIBLE,
            relire(borne.Id).Statut__c,
            'Pré-condition : la première clôture doit remettre la borne Disponible'
        );

        // On remet la borne « Hors service ». Si une modification ultérieure du
        // ticket déjà fermé rouvrait la remise en service, on observerait un retour
        // à « Disponible » — ce que ce test interdit.
        update new Borne__c(Id = borne.Id, Statut__c = STATUT_HORS_SERVICE);

        Test.startTest();
        // Modification d'un ticket déjà clôturé (IsClosed déjà vrai à l'état précédent).
        ticket.Subject = 'Mise à jour après clôture';
        update ticket;
        Test.stopTest();

        System.assertEquals(
            STATUT_HORS_SERVICE,
            relire(borne.Id).Statut__c,
            'La modification d\'un ticket déjà fermé ne doit pas remettre la borne en service'
        );
    }

    @IsTest
    static void testClotureTicketNonPanneNeModifiePasLaBorne() {
        Borne__c borne = borneHorsService('ST-VC99-06', 'VC99-006');
        // Type non-Panne : le Flow ne doit pas s'appliquer (filtre Type = Panne).
        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Signalement');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        System.assertEquals(
            STATUT_HORS_SERVICE,
            relire(borne.Id).Statut__c,
            'La clôture d\'un ticket non-Panne ne doit pas modifier la borne'
        );
    }

    @IsTest
    static void testClotureTicketSansBorneNeProvoquePasDErreur() {
        // Ticket Panne sans borne associée : le Flow filtre Borne__c non nul,
        // la clôture doit aboutir sans erreur.
        Case ticket = TestDataFactory.creerTicket(null, UserInfo.getUserId(), 'Panne');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        Case apres = [SELECT Id, IsClosed FROM Case WHERE Id = :ticket.Id];
        System.assertEquals(
            true,
            apres.IsClosed,
            'Un ticket sans borne doit pouvoir être clôturé sans erreur'
        );
    }

    // ------------------------------------------------------------------
    // Champ formule (toujours actif)
    // ------------------------------------------------------------------

    @IsTest
    static void testDureeReparationCalculeeApresCloture() {
        Borne__c borne = borneHorsService('ST-VC99-07', 'VC99-007');
        Case ticket = TestDataFactory.creerTicket(borne.Id, UserInfo.getUserId(), 'Panne');

        Test.startTest();
        ticket.Status = STATUT_CLOTURE;
        ticket.Resolution__c = RESOLUTION_REPARE;
        update ticket;
        Test.stopTest();

        Case apres = [
            SELECT Id, IsClosed, CreatedDate, ClosedDate, Duree_Reparation_Heures__c
            FROM Case
            WHERE Id = :ticket.Id
        ];

        System.assertEquals(true, apres.IsClosed, 'Le ticket doit être clôturé');
        System.assertNotEquals(
            null,
            apres.Duree_Reparation_Heures__c,
            'La durée de réparation doit être calculée une fois le ticket clôturé'
        );
        System.assert(
            apres.Duree_Reparation_Heures__c >= 0,
            'La durée de réparation ne peut pas être négative : '
                + apres.Duree_Reparation_Heures__c
        );
    }
}
