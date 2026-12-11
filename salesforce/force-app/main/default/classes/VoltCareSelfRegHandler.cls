/**
 * VC-101 (US-21) — Inscription libre au portail client (Configurable Self-Reg).
 *
 * Choisi dans Experience Builder : Administration → Login & Registration →
 * Registration Page Type « Configurable Self-Reg Page » → Self-Registration Handler.
 * Salesforce appelle createUser() APRÈS la vérification du code envoyé par email.
 *
 * Le nouveau client devient :
 *   - un Contact du compte « Clients VoltCare » (docs/conception/securite.md §8) ;
 *   - un utilisateur du portail avec le profil « VoltCare Client » ;
 *   - avec le permission set VoltCare_Client (attribué juste après, en asynchrone :
 *     on ne peut pas créer un Contact et attribuer un permission set dans la même
 *     transaction, erreur MIXED_DML_OPERATION).
 *
 * Le badge RFID n'est pas demandé ici : le client le saisit sur la page « Mon compte ».
 *
 * Nom d'utilisateur = l'adresse email, telle quelle : la page de connexion demande
 * un « nom d'utilisateur », le client tape donc simplement son email.
 * Un nom d'utilisateur est unique sur TOUT Salesforce : si l'email est déjà pris
 * (dans l'org ou ailleurs), l'inscription est refusée avec un message clair.
 */
global without sharing class VoltCareSelfRegHandler implements Auth.ConfigurableSelfRegHandler {

    public static final String NOM_COMPTE_CLIENTS = 'Clients VoltCare';
    public static final String NOM_PROFIL_CLIENT = 'VoltCare Client';
    public static final String PERMISSION_SET_CLIENT = 'VoltCare_Client';

    public static final String MESSAGE_EMAIL_PRIS =
        'Un compte existe déjà avec cette adresse email. Connectez-vous avec cette adresse '
        + 'ou utilisez « Mot de passe oublié ».';

    /** Message affiché sur la page d'inscription. */
    public class InscriptionException extends Exception {}

    @TestVisible
    private static Boolean creerSansSite = false;

    global Id createUser(Id accountId, Id profileId, Map<SObjectField, String> registrationAttributes, String password) {
        Id compteId = compteClients(accountId);
        User utilisateur = construireUtilisateur(profilClient(profileId), registrationAttributes);
        verifierEmailLibre(utilisateur.Username);

        if (String.isBlank(password)) {
            password = genererMotDePasse();
        }
        if (!(Test.isRunningTest() && creerSansSite)) {
            Site.validatePassword(utilisateur, password, password);
        }

        Id userId = creerUtilisateurExterne(utilisateur, compteId, password);
        if (userId != null) {
            attribuerPermissionSet(userId);
        }
        return userId;
    }

    @TestVisible
    private static User construireUtilisateur(Id profileId, Map<SObjectField, String> attributs) {
        User utilisateur = new User(ProfileId = profileId);
        for (SObjectField champ : attributs.keySet()) {
            utilisateur.put(champ, attributs.get(champ));
        }

        String email = utilisateur.Email == null ? null : utilisateur.Email.trim().toLowerCase();
        if (String.isBlank(email)) {
            throw new InscriptionException('Adresse email obligatoire.');
        }
        utilisateur.Email = email;
        if (String.isBlank(utilisateur.LastName)) {
            utilisateur.LastName = email.substringBefore('@');
        }
        utilisateur.Username = email;

        String base = (String.isBlank(utilisateur.FirstName) ? '' : utilisateur.FirstName.left(1))
            + utilisateur.LastName.replaceAll('[^A-Za-z0-9]', '');
        utilisateur.Alias = (base.length() == 0 ? 'client' : base).left(8).toLowerCase();
        utilisateur.CommunityNickname = (email.substringBefore('@') + '_'
            + String.valueOf(Crypto.getRandomInteger()).replace('-', '').left(6)).left(40);

        utilisateur.LanguageLocaleKey = 'fr';
        utilisateur.LocaleSidKey = 'fr_MA';
        utilisateur.TimeZoneSidKey = 'Africa/Casablanca';
        utilisateur.EmailEncodingKey = 'UTF-8';
        return utilisateur;
    }

    /** Refus clair si l'email sert déjà de nom d'utilisateur dans l'org. */
    @TestVisible
    private static void verifierEmailLibre(String username) {
        if ([SELECT COUNT() FROM User WHERE Username = :username] > 0) {
            throw new InscriptionException(MESSAGE_EMAIL_PRIS);
        }
    }

    /** Erreur « nom d'utilisateur déjà pris » renvoyée par Salesforce (email utilisé dans une autre org). */
    @TestVisible
    private static Boolean estUsernameDejaPris(Exception e) {
        String message = e.getMessage() == null ? '' : e.getMessage().toLowerCase();
        return message.contains('duplicate_username')
            || message.contains('duplicate username')
            || message.contains('username already exists')
            || message.contains('nom d\'utilisateur existe déjà')
            || message.contains('nom d\'utilisateur en double');
    }

    /** Compte « Clients VoltCare » ; à défaut, celui configuré dans le site. */
    @TestVisible
    private static Id compteClients(Id compteParDefaut) {
        List<Account> comptes = [SELECT Id FROM Account WHERE Name = :NOM_COMPTE_CLIENTS LIMIT 1];
        if (!comptes.isEmpty()) {
            return comptes[0].Id;
        }
        if (compteParDefaut == null) {
            throw new InscriptionException(
                'Compte « ' + NOM_COMPTE_CLIENTS + ' » introuvable : lancer scripts/apex/donnees-demo.apex.'
            );
        }
        return compteParDefaut;
    }

    @TestVisible
    private static Id profilClient(Id profilParDefaut) {
        List<Profile> profils = [SELECT Id FROM Profile WHERE Name = :NOM_PROFIL_CLIENT LIMIT 1];
        return profils.isEmpty() ? profilParDefaut : profils[0].Id;
    }

    private static Id creerUtilisateurExterne(User utilisateur, Id compteId, String password) {
        if (!(Test.isRunningTest() && creerSansSite)) {
            try {
                return Site.createExternalUser(utilisateur, compteId, password);
            } catch (Exception e) {
                if (estUsernameDejaPris(e)) {
                    throw new InscriptionException(MESSAGE_EMAIL_PRIS);
                }
                throw e;
            }
        }
        // Tests : Site.createExternalUser n'existe qu'en contexte de site.
        Contact contact = new Contact(
            AccountId = compteId,
            FirstName = utilisateur.FirstName,
            LastName = utilisateur.LastName,
            Email = utilisateur.Email
        );
        insert as system contact;
        utilisateur.ContactId = contact.Id;
        insert as system utilisateur;
        return utilisateur.Id;
    }

    @future
    @TestVisible
    private static void attribuerPermissionSet(Id userId) {
        List<PermissionSet> jeux = [SELECT Id FROM PermissionSet WHERE Name = :PERMISSION_SET_CLIENT LIMIT 1];
        if (jeux.isEmpty()) {
            return;
        }
        Integer deja = [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :userId AND PermissionSetId = :jeux[0].Id
        ];
        if (deja == 0) {
            // Mode système : la méthode s'exécute avec l'utilisateur invité du site.
            // L'accès à « Mon compte » ne dépend pas de cette attribution : il est
            // aussi donné par le profil VoltCare Client.
            insert as system new PermissionSetAssignment(AssigneeId = userId, PermissionSetId = jeux[0].Id);
        }
    }

    private static String genererMotDePasse() {
        Blob aleatoire = Crypto.generateAesKey(128);
        return 'Vc!' + EncodingUtil.convertToHex(aleatoire).left(16) + 'a9';
    }
}
