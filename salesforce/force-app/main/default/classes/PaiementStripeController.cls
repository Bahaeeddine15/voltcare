/**
 * VC-55 (US-27) — Paiement d'une session de recharge par carte, avec Stripe en mode TEST.
 *
 * Déroulement (Stripe Checkout, page de paiement hébergée par Stripe) :
 *   1. demarrerPaiement : Apex calcule le montant, crée la page de paiement et renvoie son
 *      adresse. La carte est saisie chez Stripe : VoltCare ne la voit jamais.
 *   2. Stripe renvoie le client sur « Mes recharges ».
 *   3. verifierPaiement : Apex demande à Stripe si la session est réellement payée. Le
 *      retour du navigateur ne prouve rien : seule la réponse de Stripe fait foi.
 *
 * Sécurité :
 *   - le client est l'utilisateur connecté (User.ContactId, lu côté serveur) ; une session
 *     n'est lue que si Client__c est ce Contact ;
 *   - le montant est calculé côté serveur, jamais reçu du navigateur ;
 *   - la clé secrète est dans l'External Credential « VoltCare_Stripe » (chiffrée) ;
 *   - une clé de production est refusée (livemode) : ce projet n'encaisse pas d'argent réel.
 *
 * Une erreur de Stripe est renvoyée dans `erreur` et non levée : une exception annulerait
 * l'écriture du journal.
 */
public with sharing class PaiementStripeController {

    /** Tarif unique du réseau. */
    public static final Decimal PRIX_KWH_MAD = 4.00;
    /** Stripe refuse les très petits montants (0,50 € environ) : minimum de facturation. */
    public static final Decimal MONTANT_MINIMUM_MAD = 10.00;

    public static final String PAYEE = 'Payée';
    public static final String EN_ATTENTE = 'En attente';
    public static final String SOURCE = 'STRIPE';

    public static final String MESSAGE_PAS_CLIENT =
        'Cette page est réservée aux clients connectés au portail VoltCare.';
    public static final String MESSAGE_INTROUVABLE = 'Session de recharge introuvable.';
    public static final String MESSAGE_NON_PAYABLE = 'Seule une session terminée peut être payée.';
    public static final String MESSAGE_INDISPONIBLE =
        'Le paiement est momentanément indisponible. Réessayez dans un instant.';

    @TestVisible private static final String ENDPOINT = 'callout:VoltCare_Stripe/v1/checkout/sessions';
    /** Version figée : une évolution de l'API Stripe ne change pas le comportement. */
    private static final String VERSION_API = '2025-01-27.acacia';
    private static final Pattern FORMAT_CHEMIN = Pattern.compile('^/[A-Za-z0-9/_-]{0,200}$');
    private static final Integer DELAI_MS = 20000;

    public class Paiement {
        @AuraEnabled public String statut;    // Payée, En attente, ou null (non payée)
        @AuraEnabled public String url;       // page de paiement Stripe à ouvrir
        @AuraEnabled public String erreur;    // message à afficher au client
    }

    private class StripeException extends Exception {}

    /**
     * @param sessionId    session de recharge à payer.
     * @param cheminRetour chemin de la page « Mes recharges » (ex. /portail/mes-recharges).
     *                     Seul le chemin vient du navigateur ; le domaine est celui de l'org.
     */
    @AuraEnabled
    public static Paiement demarrerPaiement(Id sessionId, String cheminRetour) {
        return demarrer(contactConnecteId(), sessionId, cheminRetour);
    }

    @AuraEnabled
    public static Paiement verifierPaiement(Id sessionId) {
        return verifier(contactConnecteId(), sessionId);
    }

    /** Montant dû pour une énergie ; null si rien à payer. */
    public static Decimal montant(Decimal energieKwh) {
        if (energieKwh == null || energieKwh <= 0) {
            return null;
        }
        return Math.max(energieKwh * PRIX_KWH_MAD, MONTANT_MINIMUM_MAD).setScale(2, RoundingMode.HALF_UP);
    }

    public static Boolean estPayable(Session_Recharge__c session) {
        return session.Statut__c == 'Terminée'
            && session.Statut_Paiement__c != PAYEE
            && montant(session.Energie_kWh__c) != null;
    }

    // ------------------------------------------------------------------
    //  Déroulement
    // ------------------------------------------------------------------

    @TestVisible
    private static Paiement demarrer(Id contactId, Id sessionId, String cheminRetour) {
        Session_Recharge__c session = sessionDuClient(contactId, sessionId);
        if (session.Statut_Paiement__c == PAYEE) {
            return resultat(PAYEE, null, null);
        }
        if (!estPayable(session)) {
            throw erreur(MESSAGE_NON_PAYABLE);
        }
        if (cheminRetour == null || !FORMAT_CHEMIN.matcher(cheminRetour).matches()) {
            throw erreur(MESSAGE_INDISPONIBLE);
        }

        try {
            // Un paiement a déjà été ouvert : on le reprend au lieu d'en créer un second,
            // sinon le client pourrait payer deux fois la même recharge.
            Map<String, Object> existant = lirePage(session.Stripe_Session_Id__c);
            if (existant != null && 'paid'.equals(existant.get('payment_status'))) {
                return confirmer(session, existant);
            }
            if (existant != null && 'open'.equals(existant.get('status'))) {
                return resultat(EN_ATTENTE, (String) existant.get('url'), null);
            }

            Decimal aPayer = montant(session.Energie_kWh__c);
            Map<String, Object> pageStripe = creerPage(session, aPayer, cheminRetour);
            new AccesSessions().enregistrer(new Session_Recharge__c(
                Id = session.Id,
                Statut_Paiement__c = EN_ATTENTE,
                Montant_MAD__c = aPayer,
                Stripe_Session_Id__c = (String) pageStripe.get('id')
            ));
            return resultat(EN_ATTENTE, (String) pageStripe.get('url'), null);
        } catch (StripeException e) {
            return resultat(session.Statut_Paiement__c, null, MESSAGE_INDISPONIBLE);
        }
    }

    @TestVisible
    private static Paiement verifier(Id contactId, Id sessionId) {
        Session_Recharge__c session = sessionDuClient(contactId, sessionId);
        if (session.Statut_Paiement__c == PAYEE || session.Stripe_Session_Id__c == null) {
            return resultat(session.Statut_Paiement__c, null, null);
        }
        try {
            Map<String, Object> pageStripe = lirePage(session.Stripe_Session_Id__c);
            if (pageStripe != null && 'paid'.equals(pageStripe.get('payment_status'))) {
                return confirmer(session, pageStripe);
            }
            return resultat(EN_ATTENTE, null, null);
        } catch (StripeException e) {
            return resultat(session.Statut_Paiement__c, null, MESSAGE_INDISPONIBLE);
        }
    }

    /** Enregistre le paiement, après avoir vérifié qu'il correspond bien à cette session. */
    private static Paiement confirmer(Session_Recharge__c session, Map<String, Object> pageStripe) {
        Boolean conforme = (String) pageStripe.get('client_reference_id') == String.valueOf(session.Id)
            && (String) pageStripe.get('currency') == 'mad'
            && (Integer) pageStripe.get('amount_total') == centimes(session.Montant_MAD__c);
        if (!conforme) {
            throw echec('Paiement ' + pageStripe.get('id') + ' non conforme à la session ' + session.Id, null, null);
        }
        new AccesSessions().enregistrer(new Session_Recharge__c(
            Id = session.Id,
            Statut_Paiement__c = PAYEE,
            Date_Paiement__c = Datetime.now(),
            Reference_Paiement__c = (String) pageStripe.get('payment_intent')
        ));
        return resultat(PAYEE, null, null);
    }

    // ------------------------------------------------------------------
    //  API Stripe
    // ------------------------------------------------------------------

    private static Map<String, Object> creerPage(
        Session_Recharge__c session, Decimal aPayer, String cheminRetour
    ) {
        String retour = 'https://' + System.DomainCreator.getExperienceCloudSitesHostname() + cheminRetour
            + '?session=' + session.Id + '&paiement=';
        Map<String, String> parametres = new Map<String, String>{
            'mode' => 'payment',
            'locale' => 'fr',
            'payment_method_types[0]' => 'card',
            'adaptive_pricing[enabled]' => 'false',   // le client paie en dirhams, sans conversion
            'client_reference_id' => session.Id,
            'success_url' => retour + 'retour',
            'cancel_url' => retour + 'annule',
            'line_items[0][quantity]' => '1',
            'line_items[0][price_data][currency]' => 'mad',
            'line_items[0][price_data][unit_amount]' => String.valueOf(centimes(aPayer)),
            'line_items[0][price_data][product_data][name]' =>
                'Recharge VoltCare ' + session.Borne__r.Code_Borne__c,
            'line_items[0][price_data][product_data][description]' =>
                session.Name + ' - ' + session.Energie_kWh__c + ' kWh'
        };
        List<String> paires = new List<String>();
        for (String cle : parametres.keySet()) {
            paires.add(EncodingUtil.urlEncode(cle, 'UTF-8') + '='
                + EncodingUtil.urlEncode(parametres.get(cle), 'UTF-8'));
        }
        String corps = String.join(paires, '&');

        HttpRequest requete = nouvelleRequete('POST', ENDPOINT);
        requete.setHeader('Content-Type', 'application/x-www-form-urlencoded');
        // Double clic ou nouvel essai : Stripe renvoie la même page au lieu d'en créer deux.
        requete.setHeader('Idempotency-Key', EncodingUtil.convertToHex(Crypto.generateDigest(
            'SHA-256', Blob.valueOf(corps + '|' + session.Stripe_Session_Id__c))));
        requete.setBody(corps);
        HttpResponse reponse = envoyer(requete, session.Borne__r.Code_Borne__c);
        if (reponse.getStatusCode() != 200) {
            throw echec('Création refusée : ' + detail(reponse), session.Borne__r.Code_Borne__c, reponse.getStatusCode());
        }
        return lireCorps(reponse);
    }

    /** Page de paiement existante ; null s'il n'y en a pas (ou plus) chez Stripe. */
    private static Map<String, Object> lirePage(String identifiant) {
        if (String.isBlank(identifiant)) {
            return null;
        }
        HttpResponse reponse = envoyer(
            nouvelleRequete('GET', ENDPOINT + '/' + EncodingUtil.urlEncode(identifiant, 'UTF-8')), null);
        if (reponse.getStatusCode() == 404) {
            return null;
        }
        if (reponse.getStatusCode() != 200) {
            throw echec('Lecture refusée : ' + detail(reponse), null, reponse.getStatusCode());
        }
        return lireCorps(reponse);
    }

    private static HttpRequest nouvelleRequete(String methode, String endpoint) {
        HttpRequest requete = new HttpRequest();
        requete.setMethod(methode);
        requete.setEndpoint(endpoint);
        requete.setHeader('Stripe-Version', VERSION_API);
        requete.setTimeout(DELAI_MS);
        return requete;
    }

    private static HttpResponse envoyer(HttpRequest requete, String codeBorne) {
        try {
            return new Http().send(requete);
        } catch (CalloutException e) {
            throw echec('Appel impossible : ' + e.getMessage(), codeBorne, null);
        }
    }

    private static Map<String, Object> lireCorps(HttpResponse reponse) {
        Map<String, Object> corps;
        try {
            corps = (Map<String, Object>) JSON.deserializeUntyped(reponse.getBody());
        } catch (Exception e) {
            throw echec('Réponse illisible', null, reponse.getStatusCode());
        }
        if ((Boolean) corps.get('livemode') != false) {
            throw echec('Clé Stripe de production refusée : utiliser une clé de test (sk_test_...)',
                null, reponse.getStatusCode());
        }
        return corps;
    }

    /** Type et code d'erreur Stripe uniquement : le message peut reprendre un bout de la clé. */
    private static String detail(HttpResponse reponse) {
        try {
            Map<String, Object> corps = (Map<String, Object>) JSON.deserializeUntyped(reponse.getBody());
            Map<String, Object> cause = (Map<String, Object>) corps.get('error');
            return cause.get('type') + ' / ' + cause.get('code') + ' / ' + cause.get('param');
        } catch (Exception e) {
            return 'HTTP ' + reponse.getStatusCode();
        }
    }

    private static StripeException echec(String cause, String codeBorne, Integer codeHttp) {
        JournalIntegration.enregistrer(new List<Integration_Log__c>{
            JournalIntegration.creer(SOURCE, 'ERREUR', cause, null, codeBorne, 'PAIEMENT', codeHttp)
        });
        return new StripeException(cause);
    }

    // ------------------------------------------------------------------
    //  Accès aux données
    // ------------------------------------------------------------------

    private static Id contactConnecteId() {
        Id contactId = [SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId()].ContactId;
        if (contactId == null) {
            throw erreur(MESSAGE_PAS_CLIENT);
        }
        return contactId;
    }

    /** Même message pour une session inexistante et pour celle d'un autre client. */
    private static Session_Recharge__c sessionDuClient(Id contactId, Id sessionId) {
        List<Session_Recharge__c> sessions = new AccesSessions().lire(contactId, sessionId);
        if (contactId == null || sessions.isEmpty()) {
            throw erreur(MESSAGE_INTROUVABLE);
        }
        return sessions[0];
    }

    /**
     * Sans partage et en mode système : un client n'a aucun droit sur les sessions
     * (securite.md §4). La barrière est le filtre Client__c = :contactId.
     */
    private without sharing class AccesSessions {
        public List<Session_Recharge__c> lire(Id contactId, Id sessionId) {
            return [
                SELECT Id, Name, Statut__c, Energie_kWh__c, Borne__r.Code_Borne__c,
                       Statut_Paiement__c, Montant_MAD__c, Stripe_Session_Id__c
                FROM Session_Recharge__c
                WHERE Id = :sessionId AND Client__c = :contactId
                WITH SYSTEM_MODE
            ];
        }

        public void enregistrer(Session_Recharge__c session) {
            Database.update(session, AccessLevel.SYSTEM_MODE);
        }
    }

    private static Integer centimes(Decimal montantMad) {
        return montantMad == null ? null : (montantMad * 100).intValue();
    }

    private static Paiement resultat(String statut, String url, String message) {
        Paiement paiement = new Paiement();
        paiement.statut = statut;
        paiement.url = url;
        paiement.erreur = message;
        return paiement;
    }

    private static AuraHandledException erreur(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
