/**
 * VC-56 (US-28) — Résumé de l'historique d'une borne, rédigé par Agentforce.
 *
 * Depuis le ticket (ou la fiche de la borne), le technicien obtient en un clic :
 * pannes récentes, tendance de température, score de risque et facteurs.
 *
 * Principe : Apex CALCULE les faits (requêtes, moyennes, tendance), l'IA ne fait
 * que les RÉDIGER à partir du modèle de prompt « Resume_Borne » (Prompt Builder).
 * Les faits sont renvoyés avec le résumé : le technicien peut le vérifier, et il
 * garde l'information si Agentforce est indisponible (quota, droit, panne).
 *
 * Sécurité :
 *   - l'accès au ticket ou à la borne est vérifié avec les droits de l'utilisateur ;
 *   - l'historique est ensuite lu en mode système : le technicien ne voit que ses
 *     tickets et n'a pas de droit sur les mesures, mais le résumé doit tenir compte
 *     de toutes les pannes de la borne ;
 *   - AUCUNE donnée personnelle n'est envoyée à l'IA : ni client, ni technicien, ni
 *     texte libre (objet, description) — seulement des dates, codes et mesures.
 */
public with sharing class ResumeBorneController {

    public static final String MODELE = 'Resume_Borne';
    public static final String SOURCE = 'AGENTFORCE';
    public static final String TYPE_EVENEMENT = 'RESUME_BORNE';

    public static final String MESSAGE_SANS_BORNE =
        'Ce ticket n\'est rattaché à aucune borne : aucun historique à résumer.';
    public static final String MESSAGE_ACCES =
        'Enregistrement introuvable ou non autorisé.';
    public static final String MESSAGE_IA_INDISPONIBLE =
        'Agentforce n\'a pas pu rédiger le résumé. Voici les données de la borne.';

    @TestVisible private static final Integer JOURS_PANNES = 90;
    @TestVisible private static final Integer MAX_PANNES = 10;
    private static final Integer JOURS_MESURES = 7;
    /** Écart (°C) à partir duquel la température est dite en hausse ou en baisse. */
    private static final Decimal SEUIL_TENDANCE = 2;

    /** Niveau posé par ScoreRisqueQueueable quand les mesures manquent : l'ancien score est conservé. */
    private static final String NIVEAU_INDETERMINE = 'Indéterminé';

    /** Indicateurs du modèle IA (contrat §5.1), dits en clair au technicien. */
    private static final Map<String, String> LIBELLES_FACTEURS = new Map<String, String>{
        'age_mois' => 'âge de la borne',
        'temperature_moy_24h' => 'température moyenne sur 24 h',
        'temperature_max_24h' => 'température maximale sur 24 h',
        'temperature_max_1h' => 'température maximale de la dernière heure',
        'tension_moy_24h' => 'tension électrique moyenne sur 24 h',
        'energie_24h_kwh' => 'énergie délivrée sur 24 h',
        'nb_sessions_24h' => 'nombre de recharges sur 24 h',
        'nb_pannes_30j' => 'nombre de pannes sur 30 jours',
        'jours_depuis_maintenance' => 'temps écoulé depuis la dernière maintenance'
    };

    /** Codes d'erreur OCPP 1.6 émis par les bornes, avec leur signification. */
    private static final Map<String, String> LIBELLES_ERREURS = new Map<String, String>{
        'GroundFailure' => 'défaut de mise à la terre',
        'HighTemperature' => 'surchauffe',
        'OverCurrentFailure' => 'surintensité',
        'OverVoltage' => 'surtension',
        'UnderVoltage' => 'sous-tension',
        'PowerMeterFailure' => 'compteur d\'énergie défaillant',
        'ConnectorLockFailure' => 'verrouillage du connecteur défaillant',
        'EVCommunicationError' => 'erreur de communication avec le véhicule',
        'InternalError' => 'erreur interne'
    };

    public class Resultat {
        @AuraEnabled public String codeBorne;
        @AuraEnabled public String resume;          // null si l'IA n'a pas répondu
        @AuraEnabled public String avertissement;   // renseigné si l'IA n'a pas répondu
        @AuraEnabled public List<String> faits;     // données calculées par Apex
        @AuraEnabled public Datetime genereLe;
    }

    /** Appel à l'IA, isolé pour pouvoir être remplacé dans les tests. */
    public virtual class Redacteur {
        public virtual String rediger(String donnees) {
            ConnectApi.EinsteinPromptTemplateGenerationsRepresentation reponse =
                ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(MODELE, entree(donnees));
            return reponse.generations.isEmpty() ? null : reponse.generations[0].text;
        }
    }

    @TestVisible private static Redacteur redacteur = new Redacteur();

    /**
     * @param recordId Id d'un ticket (Case) ou d'une borne (Borne__c).
     */
    @AuraEnabled
    public static Resultat resumer(Id recordId) {
        Id borneId = borneAccessible(recordId);

        LectureHistorique lecture = new LectureHistorique();
        Borne__c borne = lecture.borne(borneId);

        Resultat resultat = new Resultat();
        resultat.codeBorne = borne.Code_Borne__c;
        resultat.genereLe = Datetime.now();
        resultat.faits = new List<String>{
            faitEtat(borne),
            faitScore(borne),
            faitTemperature(lecture.mesures(borneId))
        };
        resultat.faits.addAll(faitsPannes(lecture.pannes(borneId)));

        try {
            resultat.resume = nettoyer(redacteur.rediger(String.join(resultat.faits, '\n')));
            if (resultat.resume == null) {
                signalerEchec(resultat, 'Réponse vide');
            }
        } catch (Exception e) {
            signalerEchec(resultat, e.getTypeName() + ' : ' + e.getMessage());
        }
        return resultat;
    }

    /** Vérifie l'accès avec les droits de l'utilisateur, puis renvoie l'Id de la borne. */
    private static Id borneAccessible(Id recordId) {
        if (recordId == null) {
            throw erreur(MESSAGE_ACCES);
        }
        if (recordId.getSobjectType() == Case.SObjectType) {
            List<Case> tickets = [SELECT Borne__c FROM Case WHERE Id = :recordId WITH USER_MODE];
            if (tickets.isEmpty()) {
                throw erreur(MESSAGE_ACCES);
            }
            if (tickets[0].Borne__c == null) {
                throw erreur(MESSAGE_SANS_BORNE);
            }
            return tickets[0].Borne__c;
        }
        if (recordId.getSobjectType() == Borne__c.SObjectType) {
            List<Borne__c> bornes = [SELECT Id FROM Borne__c WHERE Id = :recordId WITH USER_MODE];
            if (!bornes.isEmpty()) {
                return bornes[0].Id;
            }
        }
        throw erreur(MESSAGE_ACCES);
    }

    // ------------------------------------------------------------------
    //  Faits transmis à l'IA (et affichés au technicien)
    // ------------------------------------------------------------------

    private static String faitEtat(Borne__c borne) {
        String texte = 'Borne ' + borne.Code_Borne__c + ' : statut ' + borne.Statut__c;
        if (borne.Joignable__c == false) {
            texte += ', injoignable';
        }
        if (codeErreurReel(borne.Dernier_Code_Erreur__c)) {
            texte += ', dernier code d\'erreur ' + codeExplique(borne.Dernier_Code_Erreur__c);
        }
        if (borne.Date_Mise_En_Service__c != null) {
            texte += ', en service depuis le ' + jour(borne.Date_Mise_En_Service__c);
        }
        return texte + '.';
    }

    @TestVisible
    private static String faitScore(Borne__c borne) {
        if (borne.Score_Risque__c == null) {
            return 'Score de risque : pas encore calculé.';
        }
        if (borne.Niveau_Risque__c == NIVEAU_INDETERMINE) {
            return 'Risque actuel : indéterminé, faute de mesures récentes. Dernier score connu : '
                + nombre(borne.Score_Risque__c) + ' sur 100. Facteurs de ce dernier score : '
                + facteursEnClair(borne.Facteurs_Risque__c) + '.';
        }
        String texte = 'Score de risque : ' + nombre(borne.Score_Risque__c) + ' sur 100';
        if (borne.Niveau_Risque__c != null) {
            texte += ', niveau ' + borne.Niveau_Risque__c;
        }
        if (borne.Date_Score__c != null) {
            texte += ', calculé le ' + instant(borne.Date_Score__c);
        }
        return texte + '. Facteurs : ' + facteursEnClair(borne.Facteurs_Risque__c) + '.';
    }

    /** « tension_moy_24h, age_mois » → texte lisible ; un facteur inconnu est laissé tel quel. */
    private static String facteursEnClair(String facteurs) {
        if (String.isBlank(facteurs)) {
            return 'non précisés';
        }
        List<String> libelles = new List<String>();
        for (String facteur : facteurs.split(',')) {
            String code = facteur.trim();
            libelles.add(LIBELLES_FACTEURS.containsKey(code) ? LIBELLES_FACTEURS.get(code) : code);
        }
        return String.join(libelles, ', ');
    }

    private static String codeExplique(String code) {
        return LIBELLES_ERREURS.containsKey(code) ? code + ' (' + LIBELLES_ERREURS.get(code) + ')' : code;
    }

    /**
     * Compare les 24 dernières heures mesurées aux jours précédents. La référence est la
     * DERNIÈRE mesure reçue (et non l'heure actuelle) : une borne muette depuis deux jours
     * garde une tendance lisible, avec la date de sa dernière mesure.
     * @param mesures triées de la plus récente à la plus ancienne.
     */
    @TestVisible
    private static String faitTemperature(List<Mesure_Borne__c> mesures) {
        if (mesures.isEmpty()) {
            return 'Température : aucune mesure disponible.';
        }
        Datetime derniere = mesures[0].Periode_Fin__c;
        Datetime limiteRecente = derniere.addHours(-24);
        Datetime limiteAncienne = derniere.addDays(-JOURS_MESURES);

        Decimal sommeRecente = 0;
        Decimal sommeAncienne = 0;
        Integer nbRecentes = 0;
        Integer nbAnciennes = 0;
        Decimal maximum;
        for (Mesure_Borne__c mesure : mesures) {
            if (mesure.Periode_Fin__c <= limiteAncienne) {
                continue;
            }
            if (mesure.Periode_Fin__c > limiteRecente) {
                sommeRecente += mesure.Temperature_Moy_C__c;
                nbRecentes++;
                if (maximum == null || mesure.Temperature_Max_C__c > maximum) {
                    maximum = mesure.Temperature_Max_C__c;
                }
            } else {
                sommeAncienne += mesure.Temperature_Moy_C__c;
                nbAnciennes++;
            }
        }

        Decimal moyenneRecente = (sommeRecente / nbRecentes).setScale(1, RoundingMode.HALF_UP);
        String texte = 'Température : moyenne ' + nombre(moyenneRecente) + ' °C et maximum ' + nombre(maximum)
            + ' °C sur les 24 dernières heures mesurées (dernière mesure le ' + instant(derniere) + ')';
        if (nbAnciennes == 0) {
            return texte + ', pas assez de mesures pour établir une tendance.';
        }
        Decimal moyenneAncienne = (sommeAncienne / nbAnciennes).setScale(1, RoundingMode.HALF_UP);
        Decimal ecart = moyenneRecente - moyenneAncienne;
        String tendance = ecart >= SEUIL_TENDANCE ? 'en hausse' : (ecart <= -SEUIL_TENDANCE ? 'en baisse' : 'stable');
        return texte + ', contre ' + nombre(moyenneAncienne) + ' °C les jours précédents : tendance ' + tendance + '.';
    }

    @TestVisible
    private static List<String> faitsPannes(List<Case> pannes) {
        if (pannes.isEmpty()) {
            return new List<String>{ 'Aucune panne sur les ' + JOURS_PANNES + ' derniers jours.' };
        }
        Boolean tronque = pannes.size() > MAX_PANNES;
        List<String> faits = new List<String>{
            tronque
                ? 'Plus de ' + MAX_PANNES + ' pannes sur les ' + JOURS_PANNES + ' derniers jours ; les plus récentes :'
                : 'Pannes sur les ' + JOURS_PANNES + ' derniers jours : ' + pannes.size() + '.'
        };
        for (Integer i = 0; i < Math.min(pannes.size(), MAX_PANNES); i++) {
            Case panne = pannes[i];
            String texte = '- Panne du ' + instant(panne.CreatedDate) + ' : '
                + (codeErreurReel(panne.Code_Erreur__c) ? 'code ' + codeExplique(panne.Code_Erreur__c) : 'sans code d\'erreur');
            if (panne.IsClosed) {
                texte += ', clôturée' + (panne.ClosedDate == null ? '' : ' le ' + instant(panne.ClosedDate));
                if (panne.Resolution__c != null) {
                    texte += ' (' + panne.Resolution__c + ')';
                }
            } else {
                texte += ', ticket ouvert (' + panne.Status + ')';
            }
            faits.add(texte + '.');
        }
        return faits;
    }

    /** « NoError » est la valeur OCPP d'une borne sans défaut : ce n'est pas une erreur. */
    private static Boolean codeErreurReel(String code) {
        return !String.isBlank(code) && code != 'NoError';
    }

    // ------------------------------------------------------------------
    //  Appel à Agentforce
    // ------------------------------------------------------------------

    @TestVisible
    private static ConnectApi.EinsteinPromptTemplateGenerationsInput entree(String donnees) {
        ConnectApi.WrappedValue valeur = new ConnectApi.WrappedValue();
        valeur.value = donnees;

        ConnectApi.EinsteinPromptTemplateGenerationsInput entree =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        entree.isPreview = false;
        entree.inputParams = new Map<String, ConnectApi.WrappedValue>{ 'Input:donnees' => valeur };
        entree.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        entree.additionalConfig.applicationName = 'PromptTemplateGenerationsInvocable';
        return entree;
    }

    /** Le résumé est affiché en texte brut : on retire le Markdown que le modèle ajoute parfois. */
    @TestVisible
    private static String nettoyer(String texte) {
        if (String.isBlank(texte)) {
            return null;
        }
        return texte.replace('**', '').replaceAll('(?m)^#+\\s*', '').trim();
    }

    /** L'échec est journalisé, jamais bloquant : le technicien garde les données. */
    private static void signalerEchec(Resultat resultat, String cause) {
        resultat.avertissement = MESSAGE_IA_INDISPONIBLE;
        JournalIntegration.enregistrer(new List<Integration_Log__c>{
            JournalIntegration.creer(SOURCE, 'ERREUR', cause, null, resultat.codeBorne, TYPE_EVENEMENT, null)
        });
    }

    // ------------------------------------------------------------------
    //  Mise en forme
    // ------------------------------------------------------------------

    private static String jour(Date valeur) {
        return Datetime.newInstance(valeur, Time.newInstance(12, 0, 0, 0)).format('dd/MM/yyyy');
    }

    private static String instant(Datetime valeur) {
        return valeur.format('dd/MM/yyyy HH:mm');
    }

    private static String nombre(Decimal valeur) {
        return valeur.stripTrailingZeros().toPlainString().replace('.', ',');
    }

    private static AuraHandledException erreur(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /**
     * Lecture sans partage de l'historique d'UNE borne, dont l'accès vient d'être
     * vérifié par borneAccessible(). Aucun champ client ni texte libre n'est lu.
     */
    private without sharing class LectureHistorique {
        public Borne__c borne(Id borneId) {
            return [
                SELECT Code_Borne__c, Statut__c, Joignable__c, Dernier_Code_Erreur__c, Date_Mise_En_Service__c,
                       Score_Risque__c, Niveau_Risque__c, Facteurs_Risque__c, Date_Score__c
                FROM Borne__c
                WHERE Id = :borneId
                WITH SYSTEM_MODE
            ];
        }

        public List<Case> pannes(Id borneId) {
            Datetime debut = Datetime.now().addDays(-JOURS_PANNES);
            return [
                SELECT Code_Erreur__c, Status, IsClosed, CreatedDate, ClosedDate, Resolution__c
                FROM Case
                WHERE Borne__c = :borneId AND Type = 'Panne' AND CreatedDate >= :debut
                WITH SYSTEM_MODE
                ORDER BY CreatedDate DESC
                LIMIT :(MAX_PANNES + 1)
            ];
        }

        public List<Mesure_Borne__c> mesures(Id borneId) {
            return [
                SELECT Periode_Fin__c, Temperature_Moy_C__c, Temperature_Max_C__c
                FROM Mesure_Borne__c
                WHERE Borne__c = :borneId
                WITH SYSTEM_MODE
                ORDER BY Periode_Fin__c DESC
                LIMIT 200
            ];
        }
    }
}
