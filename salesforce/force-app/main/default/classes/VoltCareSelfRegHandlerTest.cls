/**
 * VC-101 — Tests de l'inscription libre au portail (VoltCareSelfRegHandler).
 * Site.createExternalUser n'existe qu'en contexte de site : en test, le handler
 * crée lui-même le Contact et l'utilisateur (creerSansSite).
 */
@IsTest
private class VoltCareSelfRegHandlerTest {

    private static User proprietaireAvecRole() {
        User proprietaire;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            UserRole role = new UserRole(Name = 'Test Propriétaire inscription', DeveloperName = 'Test_Proprietaire_Inscription');
            insert as system role;
            proprietaire = new User(
                Alias = 'proprio',
                LastName = 'Propriétaire',
                Email = 'proprio@voltcare-test.example',
                Username = 'proprio.' + System.currentTimeMillis() + '@voltcare-test.example',
                ProfileId = UserInfo.getProfileId(),
                UserRoleId = role.Id,
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'fr',
                LocaleSidKey = 'fr_FR',
                TimeZoneSidKey = 'Africa/Casablanca'
            );
            insert as system proprietaire;
        }
        return proprietaire;
    }

    private static Map<SObjectField, String> attributs(String email, String prenom, String nom) {
        return new Map<SObjectField, String>{
            User.Email => email,
            User.FirstName => prenom,
            User.LastName => nom
        };
    }

    @IsTest
    static void inscriptionCreeContactUtilisateurEtPermissionSet() {
        User proprietaire = proprietaireAvecRole();
        Account compte;
        System.runAs(proprietaire) {
            compte = new Account(Name = VoltCareSelfRegHandler.NOM_COMPTE_CLIENTS, OwnerId = proprietaire.Id);
            insert as system compte;
        }
        VoltCareSelfRegHandler.creerSansSite = true;

        // Email unique : le nom d'utilisateur (= l'email) doit être libre sur tout Salesforce.
        String emailSaisi = ' Nadia.Client.' + System.currentTimeMillis() + '@VoltCare-Test.EXAMPLE ';
        String emailAttendu = emailSaisi.trim().toLowerCase();

        Id userId;
        System.runAs(proprietaire) {
            Test.startTest();
            try {
                userId = new VoltCareSelfRegHandler().createUser(
                    null, null, attributs(emailSaisi, 'Nadia', 'El Idrissi'), null
                );
            } catch (DmlException e) {
                // Pas encore de site actif avec le profil VoltCare Client comme membre (org sans portail).
                System.assertEquals(StatusCode.PORTAL_NO_ACCESS, e.getDmlType(0), e.getMessage());
                System.debug(LoggingLevel.WARN, 'Pas de portail actif pour le profil VoltCare Client : test ignoré.');
            }
            Test.stopTest();
        }
        if (userId == null) {
            return;
        }

        User cree = [
            SELECT Username, Email, Profile.Name, ContactId, Contact.AccountId, Contact.LastName,
                   LanguageLocaleKey, TimeZoneSidKey
            FROM User WHERE Id = :userId
        ];
        System.assertEquals(emailAttendu, cree.Email);
        System.assertEquals(emailAttendu, cree.Username, 'Le client se connecte avec son email');
        System.assertEquals(VoltCareSelfRegHandler.NOM_PROFIL_CLIENT, cree.Profile.Name);
        System.assertEquals(compte.Id, cree.Contact.AccountId, 'Contact du compte « Clients VoltCare »');
        System.assertEquals('El Idrissi', cree.Contact.LastName);
        System.assertEquals('fr', cree.LanguageLocaleKey);
        System.assertEquals('Africa/Casablanca', cree.TimeZoneSidKey);
        System.assertEquals(1, [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :userId AND PermissionSet.Name = :VoltCareSelfRegHandler.PERMISSION_SET_CLIENT
        ], 'Permission set VoltCare_Client attribué');
    }

    @IsTest
    static void utilisateurConstruitAvecDesValeursSures() {
        Id profilId = UserInfo.getProfileId();
        User u = VoltCareSelfRegHandler.construireUtilisateur(profilId, attributs('Omar.Tazi@Example.com', 'Omar', 'Tazi'));

        System.assertEquals(profilId, u.ProfileId);
        System.assertEquals('omar.tazi@example.com', u.Username, 'Nom d\'utilisateur = email');
        System.assertEquals('otazi', u.Alias);
        System.assert(u.Alias.length() <= 8);
        System.assert(u.CommunityNickname.startsWith('omar.tazi_'), u.CommunityNickname);
        System.assertEquals('UTF-8', u.EmailEncodingKey);
    }

    @IsTest
    static void nomParDefautEtAliasLimite() {
        User sansNom = VoltCareSelfRegHandler.construireUtilisateur(
            UserInfo.getProfileId(), new Map<SObjectField, String>{ User.Email => 'sara@example.com' }
        );
        System.assertEquals('sara', sansNom.LastName, 'Nom déduit de l\'email');

        User nomLong = VoltCareSelfRegHandler.construireUtilisateur(
            UserInfo.getProfileId(), attributs('a@example.com', 'Abdelilah', 'Ben Abdeljalil-Ouazzani')
        );
        System.assertEquals('abenabde', nomLong.Alias);
    }

    @IsTest
    static void emailObligatoire() {
        try {
            VoltCareSelfRegHandler.construireUtilisateur(UserInfo.getProfileId(), attributs('  ', 'X', 'Y'));
            System.assert(false, 'Exception attendue');
        } catch (VoltCareSelfRegHandler.InscriptionException e) {
            System.assert(e.getMessage().contains('email'), e.getMessage());
        }
    }

    @IsTest
    static void emailDejaUtiliseRefuse() {
        User proprietaire = proprietaireAvecRole();
        // Libre : aucune exception.
        VoltCareSelfRegHandler.verifierEmailLibre('personne.' + System.currentTimeMillis() + '@voltcare-test.example');
        try {
            VoltCareSelfRegHandler.verifierEmailLibre(proprietaire.Username);
            System.assert(false, 'Exception attendue');
        } catch (VoltCareSelfRegHandler.InscriptionException e) {
            System.assertEquals(VoltCareSelfRegHandler.MESSAGE_EMAIL_PRIS, e.getMessage());
        }
    }

    @IsTest
    static void detectionUsernameDejaPris() {
        System.assert(VoltCareSelfRegHandler.estUsernameDejaPris(
            new VoltCareSelfRegHandler.InscriptionException('DUPLICATE_USERNAME, Duplicate Username.')));
        System.assert(!VoltCareSelfRegHandler.estUsernameDejaPris(
            new VoltCareSelfRegHandler.InscriptionException('Mot de passe trop court')));
    }

    @IsTest
    static void compteClientsParNomPuisParDefaut() {
        Id parDefaut = UserInfo.getUserId();   // n'importe quel Id : il est renvoyé tel quel
        System.assertEquals(parDefaut, VoltCareSelfRegHandler.compteClients(parDefaut), 'Sans compte nommé : celui du site');
        try {
            VoltCareSelfRegHandler.compteClients(null);
            System.assert(false, 'Exception attendue');
        } catch (VoltCareSelfRegHandler.InscriptionException e) {
            System.assert(e.getMessage().contains('Clients VoltCare'));
        }

        Account compte = new Account(Name = VoltCareSelfRegHandler.NOM_COMPTE_CLIENTS);
        insert as system compte;
        System.assertEquals(compte.Id, VoltCareSelfRegHandler.compteClients(parDefaut));
    }

    @IsTest
    static void profilClientParNom() {
        Id client = [SELECT Id FROM Profile WHERE Name = :VoltCareSelfRegHandler.NOM_PROFIL_CLIENT LIMIT 1].Id;
        System.assertEquals(client, VoltCareSelfRegHandler.profilClient(UserInfo.getProfileId()));
    }

    @IsTest
    static void attributionDuPermissionSet() {
        User proprietaire = proprietaireAvecRole();
        Test.startTest();
        VoltCareSelfRegHandler.attribuerPermissionSet(proprietaire.Id);
        Test.stopTest();
        System.assertEquals(1, [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :proprietaire.Id AND PermissionSet.Name = :VoltCareSelfRegHandler.PERMISSION_SET_CLIENT
        ]);
    }
}
