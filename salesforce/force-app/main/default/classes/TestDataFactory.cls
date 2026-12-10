/**
 * Fabrique de données de test VoltCare.
 *
 * Utilisée par les classes de test Apex pour créer les données métier
 * et les utilisateurs internes nécessaires aux scénarios.
 *
 * Références :
 * - strategie-tests.md §3.3
 * - dictionnaire-donnees.md v1.3
 * - securite.md v1.1
 *
 * Important :
 * - Les méthodes existantes sont conservées pour ne pas casser les tests.
 * - La création d'un véritable utilisateur Experience Cloud reste dans
 *   MonCompteControllerTest / SignalementControllerTest, car elle dépend
 *   du profil VoltCare Client et de l'activation du site Experience Cloud.
 */
@IsTest
public class TestDataFactory {

    public class TestDataException extends Exception {}

    // ---------------------------------------------------------------------
    // Constantes
    // ---------------------------------------------------------------------

    public static final String NOM_COMPTE_CLIENTS = 'Clients VoltCare';

    public static final String PS_RESPONSABLE = 'VoltCare_Responsable';
    public static final String PS_TECHNICIEN  = 'VoltCare_Technicien';
    public static final String PS_PASSERELLE  = 'VoltCare_Passerelle';

    private static final List<String> PROFILS_INTERNES = new List<String>{
        'VoltCare Interne',
        'Minimum Access - Salesforce',
        'Standard User'
    };

    private static final List<String> PROFILS_PASSERELLE = new List<String>{
        'Minimum Access - API Only Integrations'
    };

    // Rôles créés une seule fois par transaction : Responsable > Technicien.
    private static Id roleResponsableId;
    private static Id roleTechnicienId;

    // ---------------------------------------------------------------------
    // Clients et comptes
    // ---------------------------------------------------------------------

    /**
     * Retourne le compte « Clients VoltCare ».
     * Le crée s'il n'existe pas.
     */
    public static Account creerCompteClients() {
        List<Account> comptes = [
            SELECT Id, Name
            FROM Account
            WHERE Name = :NOM_COMPTE_CLIENTS
            LIMIT 1
        ];

        if (!comptes.isEmpty()) {
            return comptes[0];
        }

        Account compte = new Account(Name = NOM_COMPTE_CLIENTS);
        insert compte;
        return compte;
    }

    /**
     * Crée un client rattaché au compte « Clients VoltCare ».
     * Signature historique conservée pour les tests existants.
     */
    public static Contact creerClient(String nom, String badgeRfid) {
        return creerClient(null, nom, null, badgeRfid);
    }

    /**
     * Crée un client avec les informations utiles aux tests du portail.
     * Les champs facultatifs peuvent être null.
     */
    public static Contact creerClient(
        String prenom,
        String nom,
        String email,
        String badgeRfid
    ) {
        if (String.isBlank(nom)) {
            throw new TestDataException('Le nom du client est obligatoire.');
        }

        Contact client = new Contact(
            LastName = nom,
            AccountId = creerCompteClients().Id
        );

        if (!String.isBlank(prenom)) {
            client.FirstName = prenom;
        }
        if (!String.isBlank(email)) {
            client.Email = email;
        }
        if (!String.isBlank(badgeRfid)) {
            client.Badge_RFID__c = badgeRfid;
        }

        insert client;
        return client;
    }

    // ---------------------------------------------------------------------
    // Stations et bornes
    // ---------------------------------------------------------------------

    /**
     * Crée une station.
     * Le technicien est facultatif.
     */
    public static Station__c creerStation(
        String codeStation,
        String ville,
        Id technicienId
    ) {
        Station__c station = new Station__c(
            Name = 'Station ' + codeStation,
            Code_Station__c = codeStation,
            Ville__c = ville,
            Localisation__Latitude__s = 31.6295,
            Localisation__Longitude__s = -7.9811
        );

        if (technicienId != null) {
            station.Technicien__c = technicienId;
        }

        insert station;
        return station;
    }

    /**
     * Crée une borne rattachée à une station.
     */
    public static Borne__c creerBorne(String codeBorne, Id stationId) {
        Borne__c borne = nouvelleBorne(codeBorne, stationId);
        insert borne;
        return borne;
    }

    /**
     * Crée plusieurs bornes : PREFIXE-001, PREFIXE-002, etc.
     * Exemple : MRK-001, MRK-002.
     */
    public static List<Borne__c> creerBornes(
        Id stationId,
        String prefixe,
        Integer nombre
    ) {
        if (nombre == null || nombre < 1) {
            throw new TestDataException('Le nombre de bornes doit être supérieur à zéro.');
        }

        List<Borne__c> bornes = new List<Borne__c>();

        for (Integer i = 1; i <= nombre; i++) {
            String numero = String.valueOf(i).leftPad(3, '0');
            bornes.add(nouvelleBorne(prefixe + '-' + numero, stationId));
        }

        insert bornes;
        return bornes;
    }

    private static Borne__c nouvelleBorne(
        String codeBorne,
        Id stationId
    ) {
        if (String.isBlank(codeBorne)) {
            throw new TestDataException('Le code de la borne est obligatoire.');
        }
        if (stationId == null) {
            throw new TestDataException('La station de la borne est obligatoire.');
        }

        return new Borne__c(
            Name = codeBorne,
            Code_Borne__c = codeBorne,
            Station__c = stationId,
            Statut__c = 'Disponible',
            Date_Mise_En_Service__c = Date.today().addMonths(-12)
        );
    }

    // ---------------------------------------------------------------------
    // Sessions de recharge
    // ---------------------------------------------------------------------

    /**
     * Crée une session récente, utile notamment pour rendre crédible
     * un signalement client.
     */
    public static Session_Recharge__c creerSession(
        Borne__c borne,
        Contact client,
        Integer transactionId
    ) {
        if (borne == null || borne.Id == null) {
            throw new TestDataException('Une borne enregistrée est obligatoire pour créer une session.');
        }
        if (transactionId == null) {
            throw new TestDataException('L’identifiant de transaction est obligatoire.');
        }

        Session_Recharge__c session = new Session_Recharge__c(
            Borne__c = borne.Id,
            Client__c = client == null ? null : client.Id,
            Cle_Session__c = borne.Code_Borne__c + '-' + transactionId,
            Transaction_Id__c = transactionId,
            Id_Tag__c = client == null ? 'INCONNU' : client.Badge_RFID__c,
            Date_Debut__c = Datetime.now().addHours(-1),
            Compteur_Debut_Wh__c = 1000,
            Statut__c = 'En cours'
        );

        insert session;
        return session;
    }

    // ---------------------------------------------------------------------
    // Tickets (Case)
    // ---------------------------------------------------------------------

    /**
     * Crée un ticket de test explicitement affecté au propriétaire fourni.
     * Le Flow Affectation peut normalement produire la même affectation
     * à partir du technicien de la station.
     */
    public static Case creerTicket(
        Id borneId,
        Id proprietaireId,
        String type
    ) {

        if (proprietaireId == null) {
            throw new TestDataException('Le propriétaire du ticket est obligatoire.');
        }

        Case ticket = new Case(
            Subject = 'Ticket de test ' + type,
            Type = type,
            Origin = 'Borne',
            Status = 'Nouveau',
            Priority = 'Haute',
            Borne__c = borneId,
            OwnerId = proprietaireId
        );

        insert ticket;
        return ticket;
    }

    // ---------------------------------------------------------------------
    // Utilisateurs internes et passerelle
    // ---------------------------------------------------------------------

    public static User creerTechnicien(String alias) {
        return creerUtilisateur(
            alias,
            PROFILS_INTERNES,
            true,
            false,
            PS_TECHNICIEN
        );
    }

    public static User creerResponsable(String alias) {
        return creerUtilisateur(
            alias,
            PROFILS_INTERNES,
            true,
            true,
            PS_RESPONSABLE
        );
    }

    public static User creerPasserelle(String alias) {
        return creerUtilisateur(
            alias,
            PROFILS_PASSERELLE,
            false,
            false,
            PS_PASSERELLE
        );
    }

    /**
     * Crée un utilisateur interne ou d'intégration et lui attribue
     * le Permission Set correspondant.
     *
     * Les opérations de configuration (User, UserRole, PermissionSetAssignment)
     * sont isolées dans System.runAs afin d'éviter MIXED_DML_OPERATION
     * lorsqu'elles sont combinées aux données métier dans les tests.
     */
    private static User creerUtilisateur(
        String aliasUtilisateur,
        List<String> profils,
        Boolean avecRole,
        Boolean estResponsable,
        String nomPermissionSet
    ) {
        if (String.isBlank(aliasUtilisateur)) {
            throw new TestDataException('L’alias de l’utilisateur est obligatoire.');
        }

        User utilisateur;

        System.runAs(new User(Id = UserInfo.getUserId())) {
            Id roleId;

            if (avecRole) {
                creerRolesSiNecessaire();
                roleId = estResponsable
                    ? roleResponsableId
                    : roleTechnicienId;
            }

            utilisateur = new User(
                Alias = aliasUtilisateur,
                LastName = 'Test ' + aliasUtilisateur,
                Email = aliasUtilisateur + '@voltcare-test.example',
                Username = aliasUtilisateur + '.' +
                    String.valueOf(DateTime.now().getTime()) +
                    '@voltcare-test.example',
                ProfileId = obtenirProfilId(profils),
                UserRoleId = roleId,
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'fr',
                LocaleSidKey = 'fr_FR',
                TimeZoneSidKey = 'Africa/Casablanca'
            );

            insert utilisateur;

            insert new PermissionSetAssignment(
                AssigneeId = utilisateur.Id,
                PermissionSetId = obtenirPermissionSetId(nomPermissionSet)
            );
        }

        return utilisateur;
    }

    /**
     * Crée la hiérarchie de rôles une seule fois par transaction.
     */
    private static void creerRolesSiNecessaire() {
        if (roleResponsableId != null && roleTechnicienId != null) {
            return;
        }

        UserRole roleResponsable = new UserRole(
            Name = 'Test Responsable réseau',
            DeveloperName = 'Test_Responsable_Reseau'
        );
        insert roleResponsable;

        UserRole roleTechnicien = new UserRole(
            Name = 'Test Technicien',
            DeveloperName = 'Test_Technicien',
            ParentRoleId = roleResponsable.Id
        );
        insert roleTechnicien;

        roleResponsableId = roleResponsable.Id;
        roleTechnicienId = roleTechnicien.Id;
    }

    // ---------------------------------------------------------------------
    // Recherche des métadonnées de configuration
    // ---------------------------------------------------------------------

    /**
     * Retourne le premier profil disponible selon l'ordre de préférence.
     */
    private static Id obtenirProfilId(List<String> nomsProfils) {
        Map<String, Id> profilsParNom = new Map<String, Id>();

        for (Profile profil : [
            SELECT Id, Name
            FROM Profile
            WHERE Name IN :nomsProfils
        ]) {
            profilsParNom.put(profil.Name, profil.Id);
        }

        for (String nomProfil : nomsProfils) {
            if (profilsParNom.containsKey(nomProfil)) {
                return profilsParNom.get(nomProfil);
            }
        }

        throw new TestDataException(
            'Aucun profil trouvé parmi : ' + String.join(nomsProfils, ', ')
        );
    }

    /**
     * Retourne l'Id du Permission Set demandé.
     */
    private static Id obtenirPermissionSetId(String nomPermissionSet) {
        List<PermissionSet> permissionSets = [
            SELECT Id
            FROM PermissionSet
            WHERE Name = :nomPermissionSet
            LIMIT 1
        ];

        if (permissionSets.isEmpty()) {
            throw new TestDataException(
                'Permission Set introuvable : ' + nomPermissionSet +
                '. Vérifier son déploiement (VC-63 / VC-64).'
            );
        }

        return permissionSets[0].Id;
    }
}
