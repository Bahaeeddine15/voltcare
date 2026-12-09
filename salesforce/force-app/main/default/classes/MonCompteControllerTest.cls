/**
 * VC-101 — Tests de la page « Mon compte » (MonCompteController).
 * Un vrai utilisateur du portail (profil VoltCare Client) est créé : un compte
 * client doit appartenir à un utilisateur qui a un rôle.
 *
 * Un utilisateur du portail ne peut être créé que si un site Experience Cloud
 * actif compte le profil VoltCare Client parmi ses membres (sinon PORTAL_NO_ACCESS).
 * Sur une org sans portail (org perso), les tests qui en ont besoin s'arrêtent
 * sans échouer ; sur l'org de démo, ils s'exécutent en entier.
 */
@IsTest
private class MonCompteControllerTest {

    private static final String EMAIL_CLIENT = 'nadia.client@voltcare-test.example';

    @TestSetup
    static void preparer() {
        User proprietaire;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            UserRole role = new UserRole(Name = 'Test Propriétaire portail', DeveloperName = 'Test_Proprietaire_Portail');
            insert as system role;
            proprietaire = utilisateur('proprio', UserInfo.getProfileId());
            proprietaire.UserRoleId = role.Id;
            insert as system proprietaire;
        }

        System.runAs(proprietaire) {
            Account compte = new Account(Name = 'Clients VoltCare', OwnerId = proprietaire.Id);
            insert as system compte;
            List<Contact> contacts = new List<Contact>{
                new Contact(AccountId = compte.Id, FirstName = 'Nadia', LastName = 'Client', Email = EMAIL_CLIENT),
                new Contact(AccountId = compte.Id, FirstName = 'Karim', LastName = 'Autre',
                            Email = 'karim@voltcare-test.example', Badge_RFID__c = 'CLI-0001')
            };
            insert as system contacts;   // Badge_RFID__c : pas de droit d'écriture pour l'admin (API 67.0, mode utilisateur)

            User client = utilisateur('nadia', [SELECT Id FROM Profile WHERE Name = 'VoltCare Client' LIMIT 1].Id);
            client.FirstName = 'Nadia';
            client.Email = EMAIL_CLIENT;
            client.ContactId = contacts[0].Id;
            try {
                insert as system client;
            } catch (DmlException e) {
                if (e.getDmlType(0) == StatusCode.PORTAL_NO_ACCESS) {
                    return;   // pas encore de portail sur cette org : voir l'en-tête
                }
                throw e;
            }
            insert as system new PermissionSetAssignment(
                AssigneeId = client.Id,
                PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'VoltCare_Client' LIMIT 1].Id
            );
        }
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

    /** Utilisateur du portail, ou null si l'org n'a pas encore de portail (voir l'en-tête). */
    private static User client() {
        List<User> clients = [SELECT Id FROM User WHERE Email = :EMAIL_CLIENT AND ContactId != null LIMIT 1];
        if (clients.isEmpty()) {
            System.debug(LoggingLevel.WARN, 'Pas de portail actif pour le profil VoltCare Client : test ignoré.');
            return null;
        }
        return clients[0];
    }

    private static Contact contactClient() {
        return [SELECT Badge_RFID__c FROM Contact WHERE Email = :EMAIL_CLIENT LIMIT 1];
    }

    private static String messageErreur(String badge) {
        try {
            MonCompteController.enregistrerBadge(badge);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void affichageDuCompteDuClientConnecte() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        MonCompteController.MonCompte compte;
        System.runAs(clientPortail) {
            compte = MonCompteController.getMonCompte();
        }
        System.assertEquals('Nadia', compte.prenom);
        System.assertEquals('Client', compte.nom);
        System.assertEquals(EMAIL_CLIENT, compte.email);
        System.assertEquals(null, compte.badge, 'Nouveau client : pas encore de badge');
    }

    @IsTest
    static void enregistrementDuBadgeNormalise() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        MonCompteController.MonCompte compte;
        System.runAs(clientPortail) {
            compte = MonCompteController.enregistrerBadge('  cli-0042 ');
        }
        System.assertEquals('CLI-0042', compte.badge);
        System.assertEquals('CLI-0042', contactClient().Badge_RFID__c, 'Écrit sur le Contact du client');
    }

    @IsTest
    static void changementDeBadge() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        System.runAs(clientPortail) {
            MonCompteController.enregistrerBadge('CLI-0042');
            MonCompteController.enregistrerBadge('CLI-0042');   // même badge : rien à faire, pas d'erreur
            MonCompteController.enregistrerBadge('CLI-0043');
        }
        System.assertEquals('CLI-0043', contactClient().Badge_RFID__c);
    }

    @IsTest
    static void badgeDejaPrisParUnAutreClient() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        String message;
        System.runAs(clientPortail) {
            message = messageErreur('CLI-0001');
        }
        System.assertEquals(MonCompteController.MESSAGE_DEJA_PRIS, message);
        System.assert(!message.contains('Karim'), 'Le message ne révèle pas le titulaire du badge');
        System.assertEquals(null, contactClient().Badge_RFID__c);
    }

    @IsTest
    static void formatsInvalidesRefuses() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        List<String> invalides = new List<String>{
            null, '', '   ', 'AB', 'CLI 0042', 'CLI_0042', '-CLI-0042', 'CLI-0042-TROP-LONG-XYZ', 'CLI-0042<script>'
        };
        System.runAs(clientPortail) {
            for (String badge : invalides) {
                System.assertEquals(MonCompteController.MESSAGE_FORMAT, messageErreur(badge), 'Refusé : ' + badge);
            }
        }
        System.assertEquals(null, contactClient().Badge_RFID__c);
    }

    @IsTest
    static void reserveAuxClientsDuPortail() {
        // Utilisateur interne (pas de Contact) : message clair, rien n'est modifié.
        System.assertEquals(MonCompteController.MESSAGE_PAS_CLIENT, messageErreur('CLI-0042'));
        try {
            MonCompteController.getMonCompte();
            System.assert(false, 'Exception attendue');
        } catch (AuraHandledException e) {
            System.assertEquals(MonCompteController.MESSAGE_PAS_CLIENT, e.getMessage());
        }
    }

    @IsTest
    static void leClientNeModifieQueSonPropreContact() {
        User clientPortail = client();
        if (clientPortail == null) {
            return;
        }
        System.runAs(clientPortail) {
            MonCompteController.enregistrerBadge('CLI-0042');
        }
        Contact autre = [SELECT Badge_RFID__c FROM Contact WHERE Email = 'karim@voltcare-test.example'];
        System.assertEquals('CLI-0001', autre.Badge_RFID__c, 'Le badge des autres clients ne change pas');
    }
}
