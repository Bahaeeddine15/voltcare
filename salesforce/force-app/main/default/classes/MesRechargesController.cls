/**
 * VC-103 (US-23) — Page « Mes recharges » du portail client.
 *
 * Le client connecté consulte l'historique de ses sessions de recharge et un
 * résumé mensuel (énergie, nombre, durée moyenne). Les clients n'ont AUCUN
 * droit sur l'objet Session_Recharge__c (securite.md §4) : la page passe donc
 * exclusivement par ce contrôleur.
 *
 * Sécurité (securite.md §5) — inchangée depuis la phase 1 :
 *   - le Contact est TOUJOURS celui de l'utilisateur connecté (User.ContactId,
 *     lu côté serveur depuis UserInfo) : le LWC ne transmet jamais de ContactId ;
 *   - la lecture se fait en mode système, sans partage (classe interne
 *     LectureSessions), car un client n'a ni droit d'objet ni partage sur les
 *     sessions — la seule barrière est le filtre WHERE Client__c = :contactId ;
 *   - seuls les champs affichés sur la page sont renvoyés.
 *
 * Phase 2 : résumé mensuel + filtres mois / ville. Le filtre mois est validé
 * côté serveur (format AAAA-MM) ; le filtre ville est facultatif (vide = toutes).
 * Indicateurs et sessions portent toujours sur le même ensemble filtré.
 */
public with sharing class MesRechargesController {

    /** Format du filtre mois : AAAA-MM, mois 01 à 12. */
    private static final Pattern FORMAT_MOIS = Pattern.compile('^[0-9]{4}-(0[1-9]|1[0-2])$');

    public static final String MESSAGE_PAS_CLIENT =
        'Cette page est réservée aux clients connectés au portail VoltCare.';
    public static final String MESSAGE_MOIS_INVALIDE =
        'Mois invalide : format attendu AAAA-MM (exemple : 2026-10).';

    /** Résultat complet renvoyé à la page : sessions filtrées + résumé + filtres appliqués. */
    public class MesRecharges {
        @AuraEnabled public List<Recharge> sessions;
        @AuraEnabled public Resume resume;
        @AuraEnabled public String mois;    // AAAA-MM réellement appliqué
        @AuraEnabled public String ville;   // null = toutes les villes
        // Villes du client sur le mois, AVANT filtre ville : alimente la liste
        // déroulante pour qu'elle reste complète même quand une ville est filtrée.
        @AuraEnabled public List<String> villesDisponibles;
    }

    /** Indicateurs mensuels de la maquette, calculés sur l'ensemble filtré. */
    public class Resume {
        @AuraEnabled public Decimal energieTotaleKwh;
        @AuraEnabled public Integer nombreRecharges;
        @AuraEnabled public Integer dureeMoyenneMinutes;   // null si aucune durée connue
        @AuraEnabled public Datetime derniereRecharge;     // null si aucune session
    }

    /** Représentation aplatie d'une session pour l'affichage (maquette « Mes recharges »). */
    public class Recharge {
        @AuraEnabled public Id id;
        @AuraEnabled public Id borneId;
        @AuraEnabled public String codeBorne;
        @AuraEnabled public String ville;
        @AuraEnabled public String adresse;
        @AuraEnabled public Datetime dateDebut;
        @AuraEnabled public Datetime dateFin;
        @AuraEnabled public Integer dureeMinutes;
        @AuraEnabled public Decimal energieKwh;
        @AuraEnabled public String statut;
        // VC-55 — paiement (Stripe, mode test)
        @AuraEnabled public String statutPaiement;   // Payée, En attente, ou null (non payée)
        @AuraEnabled public Decimal montantMad;      // null si rien à payer
        @AuraEnabled public Boolean payable;
    }

    /**
     * Historique filtré du client connecté + résumé mensuel.
     * @param mois  mois au format AAAA-MM ; vide → mois courant.
     * @param ville ville de la station ; vide → toutes les villes.
     */
    // Pas de cache : la page se rafraîchit seule (sessions en cours / nouvelles recharges),
    // chaque appel doit relire les sessions.
    @AuraEnabled
    public static MesRecharges getMesRecharges(String mois, String ville) {
        Id contactId = contactConnecteId();

        String moisApplique = String.isBlank(mois) ? moisCourant() : mois.trim();
        Datetime[] plage = plageDuMois(moisApplique);
        String villeFiltre = String.isBlank(ville) ? null : ville.trim();

        List<Recharge> sessions = new List<Recharge>();
        Set<String> villesDuMois = new Set<String>();
        for (Session_Recharge__c session : new LectureSessions().parClientEtMois(contactId, plage[0], plage[1])) {
            // Villes calculées sur TOUT le mois (avant filtre ville) : la liste
            // déroulante reste complète même lorsqu'une ville est sélectionnée.
            String villeSession = villeDe(session);
            if (villeSession != null) {
                villesDuMois.add(villeSession);
            }
            // Le filtre ville est un filtre d'affichage : appliqué en mémoire pour
            // garder une seule requête ; il ne touche jamais la barrière de sécurité.
            if (villeFiltre == null || villeFiltre == villeSession) {
                sessions.add(versRecharge(session));
            }
        }

        List<String> villesDisponibles = new List<String>(villesDuMois);
        villesDisponibles.sort();

        MesRecharges resultat = new MesRecharges();
        resultat.sessions = sessions;
        resultat.resume = resumer(sessions);
        resultat.mois = moisApplique;
        resultat.ville = villeFiltre;
        resultat.villesDisponibles = villesDisponibles;
        return resultat;
    }

    /**
     * Id du Contact de l'utilisateur connecté, lu côté serveur. Un utilisateur
     * interne (sans Contact) n'est pas un client du portail : rejet explicite.
     */
    private static Id contactConnecteId() {
        Id contactId = [SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId()].ContactId;
        if (contactId == null) {
            throw erreur(MESSAGE_PAS_CLIENT);
        }
        return contactId;
    }

    /**
     * Bornes [début, fin[ du mois demandé. Valide le format AAAA-MM côté serveur ;
     * un mois vide retombe sur le mois courant.
     */
    @TestVisible
    private static Datetime[] plageDuMois(String mois) {
        String valeur = String.isBlank(mois) ? moisCourant() : mois.trim();
        if (!FORMAT_MOIS.matcher(valeur).matches()) {
            throw erreur(MESSAGE_MOIS_INVALIDE);
        }
        Integer annee = Integer.valueOf(valeur.substring(0, 4));
        Integer moisNum = Integer.valueOf(valeur.substring(5, 7));
        Datetime debut = Datetime.newInstance(annee, moisNum, 1, 0, 0, 0);
        return new Datetime[]{ debut, debut.addMonths(1) };
    }

    /** Calcule les indicateurs mensuels sur l'ensemble déjà filtré (mois + ville). */
    @TestVisible
    private static Resume resumer(List<Recharge> sessions) {
        Resume resume = new Resume();
        resume.nombreRecharges = sessions.size();
        resume.energieTotaleKwh = 0;

        Integer sommeDuree = 0;
        Integer nbAvecDuree = 0;
        for (Recharge session : sessions) {
            if (session.energieKwh != null) {
                resume.energieTotaleKwh += session.energieKwh;
            }
            if (session.dureeMinutes != null) {
                sommeDuree += session.dureeMinutes;
                nbAvecDuree++;
            }
        }
        resume.energieTotaleKwh = resume.energieTotaleKwh.setScale(2);
        resume.dureeMoyenneMinutes = nbAvecDuree == 0
            ? null
            : (Integer) Math.round((Double) sommeDuree / nbAvecDuree);
        // Sessions triées par Date_Debut__c décroissante : la première est la plus récente.
        resume.derniereRecharge = sessions.isEmpty() ? null : sessions[0].dateDebut;
        return resume;
    }

    /**
     * Lecture sans partage : un client du portail n'a aucun accès partagé aux
     * sessions, et WITH SYSTEM_MODE lève les droits d'objet et de champ.
     * Sûr : l'Id vient de contactConnecteId() (côté serveur) et le filtre
     * Client__c = :contactId est inconditionnel — c'est l'unique barrière (§5).
     */
    private without sharing class LectureSessions {
        public List<Session_Recharge__c> parClientEtMois(Id contactId, Datetime debut, Datetime fin) {
            return [
                SELECT Id, Date_Debut__c, Date_Fin__c, Duree_Minutes__c,
                       Energie_kWh__c, Statut__c, Statut_Paiement__c, Montant_MAD__c,
                       Borne__c, Borne__r.Code_Borne__c,
                       Borne__r.Station__r.Ville__c, Borne__r.Station__r.Adresse__c
                FROM Session_Recharge__c
                WHERE Client__c = :contactId
                  AND Date_Debut__c >= :debut
                  AND Date_Debut__c < :fin
                WITH SYSTEM_MODE
                ORDER BY Date_Debut__c DESC
            ];
        }
    }

    private static Recharge versRecharge(Session_Recharge__c session) {
        Recharge recharge = new Recharge();
        recharge.id = session.Id;
        recharge.borneId = session.Borne__c;
        recharge.codeBorne = session.Borne__r.Code_Borne__c;
        recharge.ville = villeDe(session);
        recharge.adresse = session.Borne__r.Station__r == null ? null : session.Borne__r.Station__r.Adresse__c;
        recharge.dateDebut = session.Date_Debut__c;
        recharge.dateFin = session.Date_Fin__c;
        recharge.dureeMinutes = session.Duree_Minutes__c == null
            ? null
            : session.Duree_Minutes__c.intValue();
        recharge.energieKwh = session.Energie_kWh__c;
        recharge.statut = session.Statut__c;
        recharge.statutPaiement = session.Statut_Paiement__c;
        recharge.payable = PaiementStripeController.estPayable(session);
        if (session.Statut_Paiement__c == PaiementStripeController.PAYEE) {
            recharge.montantMad = session.Montant_MAD__c;   // montant réellement payé
        } else if (recharge.payable) {
            recharge.montantMad = PaiementStripeController.montant(session.Energie_kWh__c);
        }
        return recharge;
    }

    private static String villeDe(Session_Recharge__c session) {
        return session.Borne__r.Station__r == null ? null : session.Borne__r.Station__r.Ville__c;
    }

    private static String moisCourant() {
        Date aujourdHui = Date.today();
        String moisNum = (aujourdHui.month() < 10 ? '0' : '') + String.valueOf(aujourdHui.month());
        return String.valueOf(aujourdHui.year()) + '-' + moisNum;
    }

    /** AuraHandledException dont getMessage() renvoie le texte (sinon « Script-thrown exception »). */
    private static AuraHandledException erreur(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
