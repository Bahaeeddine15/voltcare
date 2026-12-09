/**
 * VC-101 (US-21) — Page « Mon compte » du portail client.
 *
 * Le client connecté voit son nom, son email et son badge RFID, et peut
 * enregistrer ou changer son badge (Contact.Badge_RFID__c). Tant qu'il n'a pas
 * de badge, ses recharges ne lui sont pas rattachées (BorneEventHandler relie une
 * session au Contact dont Badge_RFID__c = badge de la session).
 *
 * Sécurité :
 *   - le Contact est TOUJOURS celui de l'utilisateur connecté (User.ContactId,
 *     lu côté serveur) : le client ne peut pas modifier le badge d'un autre ;
 *   - seul Badge_RFID__c est écrit, en mode système et sans partage (classe
 *     interne EcritureBadge) : le client n'a ni le droit de modifier l'objet Contact
 *     (permission set VoltCare_Client : lecture seule) ni l'accès en écriture à son
 *     propre Contact (partage du portail) ;
 *   - un badge déjà pris renvoie un message neutre, sans dire à qui il appartient.
 */
public with sharing class MonCompteController {

    /** Lettres, chiffres et tirets, 3 à 20 caractères (idTag OCPP 1.6 : 20 max). */
    private static final Pattern FORMAT_BADGE = Pattern.compile('^[A-Z0-9][A-Z0-9-]{2,19}$');

    public static final String MESSAGE_FORMAT =
        'Numéro de badge invalide : 3 à 20 caractères, lettres, chiffres et tirets (exemple : CLI-0042).';
    public static final String MESSAGE_DEJA_PRIS =
        'Ce badge est déjà associé à un autre compte. Vérifiez le numéro inscrit sur votre badge.';
    public static final String MESSAGE_PAS_CLIENT =
        'Cette page est réservée aux clients connectés au portail VoltCare.';

    public class MonCompte {
        @AuraEnabled public String prenom;
        @AuraEnabled public String nom;
        @AuraEnabled public String email;
        @AuraEnabled public String badge;
    }

    @AuraEnabled
    public static MonCompte getMonCompte() {
        return versMonCompte(contactConnecte());
    }

    @AuraEnabled
    public static MonCompte enregistrerBadge(String badge) {
        String normalise = badge == null ? '' : badge.trim().toUpperCase();
        if (!FORMAT_BADGE.matcher(normalise).matches()) {
            throw erreur(MESSAGE_FORMAT);
        }

        Contact contact = contactConnecte();
        if (normalise == contact.Badge_RFID__c) {
            return versMonCompte(contact);
        }

        try {
            new EcritureBadge().enregistrer(contact.Id, normalise);
        } catch (DmlException e) {
            if (e.getDmlType(0) == StatusCode.DUPLICATE_VALUE) {
                throw erreur(MESSAGE_DEJA_PRIS);
            }
            System.debug(LoggingLevel.ERROR, 'Badge non enregistré : ' + e.getDmlType(0) + ' - ' + e.getDmlMessage(0));
            throw erreur('Le badge n\'a pas pu être enregistré. Réessayez dans un instant.');
        }

        contact.Badge_RFID__c = normalise;
        return versMonCompte(contact);
    }

    /**
     * Seule écriture faite sans partage : un client du portail n'a pas le droit de
     * modifier son propre Contact (partage), et AccessLevel.SYSTEM_MODE ne lève que
     * les droits d'objet et de champ, pas le partage d'une classe « with sharing ».
     * Sûr : l'Id vient de contactConnecte() (User.ContactId lu côté serveur) et seul
     * Badge_RFID__c est écrit.
     */
    private without sharing class EcritureBadge {
        public void enregistrer(Id contactId, String badge) {
            Database.update(new Contact(Id = contactId, Badge_RFID__c = badge), AccessLevel.SYSTEM_MODE);
        }
    }

    private static Contact contactConnecte() {
        Id contactId = [SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId()].ContactId;
        if (contactId == null) {
            throw erreur(MESSAGE_PAS_CLIENT);
        }
        return [
            SELECT Id, FirstName, LastName, Email, Badge_RFID__c
            FROM Contact
            WHERE Id = :contactId
            WITH SYSTEM_MODE
        ];
    }

    private static MonCompte versMonCompte(Contact contact) {
        MonCompte compte = new MonCompte();
        compte.prenom = contact.FirstName;
        compte.nom = contact.LastName;
        compte.email = contact.Email;
        compte.badge = contact.Badge_RFID__c;
        return compte;
    }

    /** AuraHandledException dont getMessage() renvoie le texte (sinon « Script-thrown exception »). */
    private static AuraHandledException erreur(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
