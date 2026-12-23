/**
 * VC-103 — Tests de la page « Mes recharges » (MesRechargesController).
 *
 * Deux familles de tests, clairement séparées :
 *
 *  A) TESTS UNITAIRES (sans portail) — s'exécutent sur TOUTE org, y compris une
 *     org personnelle. Ils couvrent la logique pure : validation du format mois,
 *     calcul des indicateurs, cas limites (durée/énergie manquante, résultat vide)
 *     et le rejet des utilisateurs internes.
 *
 *  B) TESTS D'INTÉGRATION (portail) — exigent de VRAIS utilisateurs Experience
 *     Cloud (profil VoltCare Client) et donc l'ORG DE DÉMO. Ils valident
 *     l'isolation (securite.md §5) et les filtres mois/ville de bout en bout.
 *     Sur une org sans site Experience Cloud actif, ils sont IGNORÉS (WARN) ;
 *     sur l'org de démo, un portail mal configuré provoque un ÉCHEC EXPLICITE
 *     (voir `exigerClientPortail`). Un test ignoré n'est pas une preuve de sécurité.
 */
@IsTest
private class MesRechargesControllerTest {

    private static final String PROFIL_CLIENT = 'VoltCare Client';

    private static final String EMAIL_NADIA = 'nadia.recharges@voltcare-test.example';
    private static final String EMAIL_KARIM = 'karim.recharges@voltcare-test.example';
    private static final String BADGE_NADIA = 'CLI-0042';
    private static final String BADGE_KARIM = 'CLI-0001';

    @TestSetup
    static void preparer() {
        User proprietaire;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            UserRole role = new UserRole(
                Name = 'Test Propriétaire portail recharges',
                DeveloperName = 'Test_Proprio_Portail_Recharges'
            );
            insert as system role;
            proprietaire = utilisateur('proprR', UserInfo.getProfileId());
            proprietaire.UserRoleId = role.Id;
            insert as system proprietaire;
        }

        System.runAs(proprietaire) {
            Account compte = new Account(Name = 'Clients VoltCare', OwnerId = proprietaire.Id);
            insert as system compte;

            Contact nadia = new Contact(AccountId = compte.Id, FirstName = 'Nadia', LastName = 'Recharges',
                                        Email = EMAIL_NADIA, Badge_RFID__c = BADGE_NADIA);
            Contact karim = new Contact(AccountId = compte.Id, FirstName = 'Karim', LastName = 'Autre',
                                        Email = EMAIL_KARIM, Badge_RFID__c = BADGE_KARIM);
            insert as system new List<Contact>{ nadia, karim };

            Borne__c borneMrk = borne('MRK-001', 'MRK', 'Marrakech', 'av. Mohammed V');
            Borne__c borneCas = borne('CAS-003', 'CAS', 'Casablanca', 'Maârif');

            // Mois courant sauf N4 (mois précédent). Jours 1 à 6 (≤ aujourd'hui si besoin,
            // mais de toute façon dans la plage du mois, filtrée par mois et non par « avant maintenant »).
            insert as system new List<Session_Recharge__c>{
                session(borneMrk.Id, nadia.Id, BADGE_NADIA, 1001, ceMois(5),   'Terminée',   18.4, 47),
                session(borneMrk.Id, nadia.Id, BADGE_NADIA, 1002, ceMois(3),   'Interrompue', 3.1, 12),
                session(borneCas.Id, nadia.Id, BADGE_NADIA, 1003, ceMois(4),   'Terminée',   22.9, 65),
                session(borneMrk.Id, nadia.Id, BADGE_NADIA, 1004, moisDernier(10), 'Terminée', 9.8, 41),
                session(borneMrk.Id, karim.Id, BADGE_KARIM, 2001, ceMois(6),   'Terminée',   15.2, 55),
                session(borneMrk.Id, karim.Id, BADGE_KARIM, 2002, ceMois(2),   'Terminée',    4.4, 22),
                session(borneMrk.Id, null,     'INCONNU',   3001, ceMois(1),   'Terminée',    5.0, 20)
            };

            // Profil portail absent (certaines orgs) : requête sécurisée via List,
            // aucune exception SOQL. Sans ce profil, pas d'utilisateur portail.
            List<Profile> profilsClient = [SELECT Id FROM Profile WHERE Name = :PROFIL_CLIENT LIMIT 1];
            if (profilsClient.isEmpty()) {
                return;
            }

            try {
                insert as system new List<User>{
                    construireClientPortail('nadR', nadia.Id, EMAIL_NADIA, profilsClient[0].Id),
                    construireClientPortail('karR', karim.Id, EMAIL_KARIM, profilsClient[0].Id)
                };
            } catch (DmlException e) {
                if (e.getDmlType(0) == StatusCode.PORTAL_NO_ACCESS) {
                    return;   // profil présent mais pas de site actif : détecté côté test
                }
                throw e;
            }
        }
    }

    // ==================================================================
    //  A) TESTS UNITAIRES — exécutés sur TOUTE org (aucun portail requis)
    // ==================================================================

    @IsTest
    static void moisParDefautEstLeMoisCourant() {
        Datetime[] plage = MesRechargesController.plageDuMois(null);
        Date aujourdHui = Date.today();
        System.assertEquals(Datetime.newInstance(aujourdHui.year(), aujourdHui.month(), 1, 0, 0, 0), plage[0],
            'Mois vide → premier jour du mois courant');
        System.assertEquals(plage[0].addMonths(1), plage[1], 'Fin = mois courant + 1');
    }

    @IsTest
    static void moisValideDonneLaBonnePlage() {
        Datetime[] plage = MesRechargesController.plageDuMois('2026-10');
        System.assertEquals(Datetime.newInstance(2026, 10, 1, 0, 0, 0), plage[0]);
        System.assertEquals(Datetime.newInstance(2026, 11, 1, 0, 0, 0), plage[1]);
    }

    @IsTest
    static void formatMoisInvalideRejete() {
        List<String> invalides = new List<String>{
            '2026', '2026-13', '2026-00', '26-10', '2026/10', '2026-1', 'octobre', '2026-10-01', 'abcd-ef'
        };
        for (String mois : invalides) {
            try {
                MesRechargesController.plageDuMois(mois);
                System.assert(false, 'Format refusé attendu : ' + mois);
            } catch (AuraHandledException e) {
                System.assertEquals(MesRechargesController.MESSAGE_MOIS_INVALIDE, e.getMessage(), 'Pour : ' + mois);
            }
        }
    }

    @IsTest
    static void resumeCalculeLesIndicateurs() {
        Datetime t1 = Datetime.now();
        Datetime t2 = t1.addHours(-2);
        List<MesRechargesController.Recharge> sessions = new List<MesRechargesController.Recharge>{
            recharge(t1, 18.4, 47),   // la plus récente
            recharge(t2, 3.1, 12)
        };
        MesRechargesController.Resume resume = MesRechargesController.resumer(sessions);
        System.assertEquals(2, resume.nombreRecharges);
        System.assertEquals(21.50, resume.energieTotaleKwh, 'Somme des énergies');
        System.assertEquals(30, resume.dureeMoyenneMinutes, 'Moyenne arrondie de 47 et 12');
        System.assertEquals(t1, resume.derniereRecharge, 'La plus récente (sessions triées DESC)');
    }

    @IsTest
    static void resumeGereDureeOuEnergieManquante() {
        List<MesRechargesController.Recharge> sessions = new List<MesRechargesController.Recharge>{
            recharge(Datetime.now(), 10.0, null),   // sans durée
            recharge(Datetime.now().addHours(-1), null, 30)   // sans énergie
        };
        MesRechargesController.Resume resume = MesRechargesController.resumer(sessions);
        System.assertEquals(2, resume.nombreRecharges);
        System.assertEquals(10.00, resume.energieTotaleKwh, 'Les énergies nulles comptent pour 0');
        System.assertEquals(30, resume.dureeMoyenneMinutes, 'Moyenne sur les seules sessions avec durée');
    }

    @IsTest
    static void resumeVide() {
        MesRechargesController.Resume resume =
            MesRechargesController.resumer(new List<MesRechargesController.Recharge>());
        System.assertEquals(0, resume.nombreRecharges);
        System.assertEquals(0.00, resume.energieTotaleKwh);
        System.assertEquals(null, resume.dureeMoyenneMinutes, 'Aucune durée → moyenne nulle');
        System.assertEquals(null, resume.derniereRecharge, 'Aucune session → pas de dernière recharge');
    }

    @IsTest
    static void utilisateurInterneSansContactRejete() {
        // L'utilisateur qui exécute le test est interne (ContactId = null).
        try {
            MesRechargesController.getMesRecharges(null, null);
            System.assert(false, 'Exception attendue pour un utilisateur sans Contact');
        } catch (AuraHandledException e) {
            System.assertEquals(MesRechargesController.MESSAGE_PAS_CLIENT, e.getMessage());
        }
    }

    // ==================================================================
    //  B) TESTS D'INTÉGRATION — OBLIGATOIRES sur l'org de démo (portail actif)
    // ==================================================================

    @IsTest
    static void isolationNadiaNeVoitQueSesSessions() {
        User nadia = exigerClientPortail(EMAIL_NADIA);
        if (nadia == null) {
            return;
        }
        assertSeulesSesSessions(nadia);
    }

    @IsTest
    static void isolationKarimNeVoitQueSesSessions() {
        User karim = exigerClientPortail(EMAIL_KARIM);
        if (karim == null) {
            return;
        }
        assertSeulesSesSessions(karim);
    }

    @IsTest
    static void indicateursMensuelsDeNadia() {
        User nadia = exigerClientPortail(EMAIL_NADIA);
        if (nadia == null) {
            return;
        }
        MesRechargesController.MesRecharges resultat;
        System.runAs(nadia) {
            resultat = MesRechargesController.getMesRecharges(null, null);   // mois courant, toutes villes
        }
        // Nadia, mois courant : 3 sessions (18.4 + 3.1 + 22.9) ; N4 (mois précédent) exclue.
        System.assertEquals(3, resultat.resume.nombreRecharges, 'Seules les sessions du mois courant');
        System.assertEquals(44.40, resultat.resume.energieTotaleKwh, 'Énergie totale du mois');
        System.assertEquals(41, resultat.resume.dureeMoyenneMinutes, 'Moyenne de 47, 12 et 65');
        System.assertEquals('MRK-001', resultat.sessions[0].codeBorne, 'La plus récente en tête (jour 5)');
        System.assertEquals(18.4, resultat.sessions[0].energieKwh);
        // VC-55 : une session terminée est payable, une session interrompue ne l'est pas.
        System.assertEquals(true, resultat.sessions[0].payable, 'Session terminée : payable');
        System.assertEquals(73.60, resultat.sessions[0].montantMad, '18,4 kWh x 4 MAD');
        System.assertEquals('Interrompue', resultat.sessions[2].statut);
        System.assertEquals(false, resultat.sessions[2].payable, 'Session interrompue : non payable');
        System.assertEquals(null, resultat.sessions[2].montantMad);
    }

    @IsTest
    static void filtreParMoisPrecedent() {
        User nadia = exigerClientPortail(EMAIL_NADIA);
        if (nadia == null) {
            return;
        }
        Date moisPrec = Date.today().toStartOfMonth().addMonths(-1);
        String mois = String.valueOf(moisPrec.year()) + '-' + (moisPrec.month() < 10 ? '0' : '') + moisPrec.month();

        MesRechargesController.MesRecharges resultat;
        System.runAs(nadia) {
            resultat = MesRechargesController.getMesRecharges(mois, null);
        }
        System.assertEquals(1, resultat.resume.nombreRecharges, 'Seule la session du mois précédent (N4)');
        System.assertEquals(9.80, resultat.resume.energieTotaleKwh);
        System.assertEquals(mois, resultat.mois, 'Mois appliqué renvoyé');
    }

    @IsTest
    static void filtreParVille() {
        User nadia = exigerClientPortail(EMAIL_NADIA);
        if (nadia == null) {
            return;
        }
        MesRechargesController.MesRecharges casablanca;
        MesRechargesController.MesRecharges marrakech;
        System.runAs(nadia) {
            casablanca = MesRechargesController.getMesRecharges(null, 'Casablanca');
            marrakech  = MesRechargesController.getMesRecharges(null, 'Marrakech');
        }
        System.assertEquals(1, casablanca.resume.nombreRecharges, 'Nadia a 1 session à Casablanca ce mois');
        System.assertEquals('Casablanca', casablanca.sessions[0].ville);
        System.assertEquals(22.90, casablanca.resume.energieTotaleKwh, 'Indicateurs alignés sur le filtre ville');

        System.assertEquals(2, marrakech.resume.nombreRecharges, 'Nadia a 2 sessions à Marrakech ce mois');
        for (MesRechargesController.Recharge r : marrakech.sessions) {
            System.assertEquals('Marrakech', r.ville);
        }

        // villesDisponibles reste complet, INDÉPENDAMMENT du filtre ville appliqué :
        // les deux villes du mois restent proposables même quand une seule est filtrée.
        System.assertEquals(new List<String>{ 'Casablanca', 'Marrakech' }, casablanca.villesDisponibles,
            'Les villes du mois restent complètes malgré le filtre Casablanca');
        System.assertEquals(casablanca.villesDisponibles, marrakech.villesDisponibles,
            'La liste des villes ne dépend pas de la ville filtrée');
    }

    @IsTest
    static void resultatVidePourClientSansSession() {
        User nadia = exigerClientPortail(EMAIL_NADIA);
        if (nadia == null) {
            return;
        }
        delete [SELECT Id FROM Session_Recharge__c WHERE Client__c = :nadia.ContactId];

        MesRechargesController.MesRecharges resultat;
        System.runAs(nadia) {
            resultat = MesRechargesController.getMesRecharges(null, null);
        }
        System.assertEquals(0, resultat.sessions.size(), 'Aucune session : liste vide, sans erreur');
        System.assertEquals(0, resultat.resume.nombreRecharges);
        System.assertEquals(0.00, resultat.resume.energieTotaleKwh);
        System.assertEquals(null, resultat.resume.dureeMoyenneMinutes);
        System.assertEquals(null, resultat.resume.derniereRecharge);
    }

    // ------------------------------------------------------------------
    //  Vérification d'isolation réutilisée pour Nadia et pour Karim
    // ------------------------------------------------------------------

    /**
     * Exécute le contrôleur en tant que `client` (mois courant, toutes villes) et
     * vérifie que chaque session renvoyée lui appartient, et jamais celles d'un
     * autre client ni la session sans client (Client__c = null).
     */
    private static void assertSeulesSesSessions(User client) {
        MesRechargesController.MesRecharges resultat;
        System.runAs(client) {
            resultat = MesRechargesController.getMesRecharges(null, null);
        }
        System.assert(!resultat.sessions.isEmpty(), 'Le client a au moins une session ce mois-ci');

        Set<Id> sesSessions = new Map<Id, Session_Recharge__c>([
            SELECT Id FROM Session_Recharge__c WHERE Client__c = :client.ContactId
        ]).keySet();
        // Sessions des autres clients + la session sans client (le != SOQL exclut les null).
        Set<Id> autresSessions = new Map<Id, Session_Recharge__c>([
            SELECT Id FROM Session_Recharge__c
            WHERE Client__c != :client.ContactId OR Client__c = null
        ]).keySet();

        for (MesRechargesController.Recharge r : resultat.sessions) {
            System.assert(sesSessions.contains(r.id),
                'La session ' + r.id + ' appartient bien au client connecté');
            System.assert(!autresSessions.contains(r.id),
                'Aucune session d\'un autre client ni session sans client (Client__c = null)');
        }
    }

    // ------------------------------------------------------------------
    //  Politique org perso (ignoré) / org de démo (échec explicite)
    // ------------------------------------------------------------------

    /**
     * Renvoie l'utilisateur portail d'email `email`, ou null si l'org n'a aucun
     * site Experience Cloud actif (org personnelle → test ignoré, acceptable).
     *
     * Si un site est actif mais que l'utilisateur est introuvable, le portail
     * est mal configuré sur l'org de démo : ÉCHEC EXPLICITE (pas de réussite
     * silencieuse). Appeler systématiquement cette méthode AVANT les assertions.
     */
    private static User exigerClientPortail(String email) {
        List<User> users = [
            SELECT Id, ContactId FROM User WHERE Email = :email AND ContactId != null LIMIT 1
        ];
        if (!users.isEmpty()) {
            return users[0];
        }

        System.assert(!siteExperienceActif(),
            'Org de démo : un site Experience Cloud est actif mais l\'utilisateur portail ' + email +
            ' est introuvable (profil « ' + PROFIL_CLIENT + ' » non membre du site ?). ' +
            'Test d\'isolation NON exécuté — configuration de portail à corriger.');

        System.debug(LoggingLevel.WARN,
            'VC-103 : aucun site Experience Cloud actif → test d\'intégration IGNORÉ (org personnelle). ' +
            'Un test ignoré n\'est pas une preuve de sécurité : à exécuter sur l\'org de démo.');
        return null;
    }

    /**
     * Vrai si l'org possède un site Experience Cloud actif ; faux si les Digital
     * Experiences ne sont pas activées. SOQL dynamique : sur une org sans portail,
     * le type Network n'existe pas — la résolution est différée à l'exécution
     * (sinon erreur de compilation « Invalid type: Schema.Network »).
     */
    private static Boolean siteExperienceActif() {
        try {
            return !Database.query('SELECT Id FROM Network WHERE Status = \'Live\' LIMIT 1').isEmpty();
        } catch (Exception e) {
            return false;   // Digital Experiences non activé sur cette org (org personnelle)
        }
    }

    // ------------------------------------------------------------------
    //  Fabriques de données
    // ------------------------------------------------------------------

    private static Borne__c borne(String codeBorne, String codeStation, String ville, String adresse) {
        Station__c station = new Station__c(
            Name = 'Station ' + codeStation, Code_Station__c = codeStation, Ville__c = ville,
            Adresse__c = adresse, Localisation__Latitude__s = 31.6295, Localisation__Longitude__s = -7.9811
        );
        insert as system station;
        Borne__c b = new Borne__c(
            Name = codeBorne, Code_Borne__c = codeBorne, Station__c = station.Id,
            Statut__c = 'Disponible', Date_Mise_En_Service__c = Date.today().addMonths(-6)
        );
        insert as system b;
        return b;
    }

    /** Datetime le `jour` du mois courant à 08h00. Dans la plage du mois (filtrée par mois, pas par « avant maintenant »). */
    private static Datetime ceMois(Integer jour) {
        return Datetime.newInstance(Date.today().toStartOfMonth().addDays(jour - 1), Time.newInstance(8, 0, 0, 0));
    }

    /** Datetime le `jour` du mois précédent à 08h00. */
    private static Datetime moisDernier(Integer jour) {
        return Datetime.newInstance(Date.today().toStartOfMonth().addMonths(-1).addDays(jour - 1), Time.newInstance(8, 0, 0, 0));
    }

    private static Session_Recharge__c session(
        Id borneId, Id clientId, String badge, Integer txn, Datetime debut,
        String statut, Decimal energie, Integer duree
    ) {
        return new Session_Recharge__c(
            Borne__c = borneId,
            Client__c = clientId,
            Cle_Session__c = 'SES-' + txn,
            Transaction_Id__c = txn,
            Id_Tag__c = badge,
            Date_Debut__c = debut,
            Date_Fin__c = debut.addMinutes(duree),
            Duree_Minutes__c = duree,
            Energie_kWh__c = energie,
            Compteur_Debut_Wh__c = 1000,
            Statut__c = statut
        );
    }

    private static MesRechargesController.Recharge recharge(Datetime dateDebut, Decimal energie, Integer duree) {
        MesRechargesController.Recharge r = new MesRechargesController.Recharge();
        r.dateDebut = dateDebut;
        r.energieKwh = energie;
        r.dureeMinutes = duree;
        return r;
    }

    private static User construireClientPortail(String alias, Id contactId, String email, Id profilId) {
        User u = utilisateur(alias, profilId);
        u.ContactId = contactId;
        u.Email = email;
        return u;
    }

    private static User utilisateur(String alias, Id profilId) {
        return new User(
            Alias = alias,
            LastName = 'Test ' + alias,
            Email = alias + '@voltcare-test.example',
            Username = alias + '.' + System.currentTimeMillis() + '@voltcare-test.example',
            ProfileId = profilId,
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'fr',
            LocaleSidKey = 'fr_FR',
            TimeZoneSidKey = 'Africa/Casablanca'
        );
    }
}
