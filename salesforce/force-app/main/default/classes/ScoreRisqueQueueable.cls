/**
 * VC-96 (US-15) — Score de risque horaire des bornes.
 *
 * Déroulement (contrat docs/contrat-api-ia.md §2 et §8) :
 *   1. calcule les 10 indicateurs de toutes les bornes (IndicateursBorne, VC-95) ;
 *   2. appelle POST /v1/predict via le Named Credential VoltCare_IA,
 *      en un seul appel par lot de 50 bornes (15 bornes = 1 appel) ;
 *   3. met à jour Score_Risque__c, Niveau_Risque__c, Facteurs_Risque__c,
 *      Date_Score__c et Version_Modele__c sur chaque Borne__c ;
 *   4. écrit une ligne dans Integration_Log__c (source API_IA).
 *
 * Règles :
 *   - score null (INDETERMINE) : l'ancien score est conservé, seul le niveau
 *     passe à « Indéterminé » ;
 *   - erreur HTTP (401, 422, 5xx), délai dépassé ou réponse illisible :
 *     aucune borne du lot n'est modifiée, les anciens scores restent ;
 *   - une borne sans données suffisantes (pas de mesures, compteur d'énergie
 *     manquant, valeur hors des plages du contrat) n'est pas envoyée : elle
 *     ne doit pas faire échouer l'appel des autres (une seule valeur hors
 *     plage donnerait un 422 pour tout le lot).
 *
 * Les appels HTTP ont lieu avant toute écriture (sinon Salesforce refuse
 * l'appel : « uncommitted work pending »).
 *
 * La création des tickets préventifs (score > 70) est faite par VC-98 à
 * partir de la mise à jour de Score_Risque__c, pas ici.
 */
public without sharing class ScoreRisqueQueueable implements Queueable, Database.AllowsCallouts {

    public static final String ENDPOINT = 'callout:VoltCare_IA/v1/predict';
    public static final Integer DELAI_MS = 120000;
    public static final Integer TAILLE_LOT = 50;

    public static final String SOURCE = 'API_IA';
    public static final String TYPE_EVENEMENT = 'SCORE_RISQUE';

    public static final String NIVEAU_INDETERMINE = 'Indéterminé';

    private static final Map<String, String> NIVEAUX = new Map<String, String>{
        'FAIBLE'      => 'Faible',
        'MOYEN'       => 'Moyen',
        'ELEVE'       => 'Élevé',
        'INDETERMINE' => NIVEAU_INDETERMINE
    };

    /** Date de calcul imposée (tests). Null : heure de l'exécution. */
    private final Datetime dateCalcul;

    public ScoreRisqueQueueable() {
        this(null);
    }

    public ScoreRisqueQueueable(Datetime dateCalcul) {
        this.dateCalcul = dateCalcul;
    }

    public void execute(QueueableContext contexte) {
        executer(dateCalcul == null ? System.now() : dateCalcul);
    }

    // ------------------------------------------------------------------
    //  Format JSON du contrat (noms de champs identiques à l'API)
    // ------------------------------------------------------------------

    public class Requete {
        public String date_calcul;
        public List<IndicateursBorne.Indicateurs> bornes;
    }

    public class Reponse {
        public String version_modele;
        public List<Resultat> resultats;
    }

    public class Resultat {
        public String code_borne;
        public Integer score_risque;
        public String niveau;
        public List<String> facteurs;
        public String avertissement;
    }

    /** Erreur d'appel : code HTTP (null si délai dépassé / pas de réponse). */
    private class AppelException extends Exception {
        public Integer codeHttp;
        public String contenu;
    }

    // ------------------------------------------------------------------
    //  Traitement
    // ------------------------------------------------------------------

    public static void executer(Datetime maintenant) {
        List<Integration_Log__c> journaux = new List<Integration_Log__c>();
        try {
            traiter(maintenant, journaux);
        } catch (Exception e) {
            journaux.add(journal(
                'ERREUR',
                'Score de risque interrompu, anciens scores conservés : '
                    + e.getTypeName() + ' - ' + e.getMessage(),
                e.getStackTraceString(),
                null
            ));
        }
        JournalIntegration.enregistrer(journaux);
    }

    private static void traiter(Datetime maintenant, List<Integration_Log__c> journaux) {
        List<Borne__c> bornes = [
            SELECT Id, Code_Borne__c, Date_Mise_En_Service__c
            FROM Borne__c
            WHERE Code_Borne__c != null
            ORDER BY Code_Borne__c
        ];
        if (bornes.isEmpty()) {
            journaux.add(journal('INFO', 'Score de risque : aucune borne à évaluer.', null, null));
            return;
        }

        Map<String, Borne__c> parCode = new Map<String, Borne__c>();
        Map<String, String> exclues = new Map<String, String>(); // code -> raison
        List<Borne__c> calculables = new List<Borne__c>();
        List<Id> ids = new List<Id>();
        Date jourCalcul = maintenant.dateGmt();

        for (Borne__c borne : bornes) {
            parCode.put(borne.Code_Borne__c, borne);
            // IndicateursBorne lève une exception pour tout le lot si une date
            // de mise en service est absente ou future : on écarte la borne avant.
            if (borne.Date_Mise_En_Service__c == null
                || borne.Date_Mise_En_Service__c > jourCalcul) {
                exclues.put(borne.Code_Borne__c, 'date de mise en service invalide');
            } else {
                calculables.add(borne);
                ids.add(borne.Id);
            }
        }

        List<IndicateursBorne.Indicateurs> indicateurs = ids.isEmpty()
            ? new List<IndicateursBorne.Indicateurs>()
            : IndicateursBorne.calculer(ids, maintenant);

        for (String code : IndicateursBorne.identifierBornesExclues(calculables, indicateurs)) {
            exclues.put(code, 'mesures ou compteur d\'énergie insuffisants sur 24 h');
        }

        List<IndicateursBorne.Indicateurs> aEnvoyer = new List<IndicateursBorne.Indicateurs>();
        for (IndicateursBorne.Indicateurs valeur : indicateurs) {
            String raison = horsPlage(valeur);
            if (raison == null) {
                aEnvoyer.add(valeur);
            } else {
                exclues.put(valeur.code_borne, raison);
            }
        }

        // 1. Appels HTTP (aucune écriture avant).
        Map<String, Borne__c> majParCode = new Map<String, Borne__c>();
        Integer evaluees = 0;
        Integer indeterminees = 0;
        Boolean appelEchoue = false;
        String version;
        List<String> avertissements = new List<String>();

        for (List<IndicateursBorne.Indicateurs> lot : decouper(aEnvoyer)) {
            Reponse reponse;
            try {
                reponse = appeler(maintenant, lot);
            } catch (AppelException e) {
                appelEchoue = true;
                journaux.add(journal(
                    'ERREUR',
                    e.getMessage() + ' Anciens scores conservés pour ' + lot.size() + ' borne(s).',
                    e.contenu,
                    e.codeHttp
                ));
                continue;
            }

            version = reponse.version_modele;
            Set<String> envoyees = new Set<String>();
            for (IndicateursBorne.Indicateurs valeur : lot) {
                envoyees.add(valeur.code_borne);
            }

            for (Resultat r : reponse.resultats) {
                if (r == null || !envoyees.contains(r.code_borne)) {
                    continue;
                }
                Borne__c maj = appliquer(parCode.get(r.code_borne), r, reponse.version_modele, maintenant);
                majParCode.put(r.code_borne, maj);
                if (maj.Niveau_Risque__c == NIVEAU_INDETERMINE) {
                    indeterminees++;
                } else {
                    evaluees++;
                }
                if (String.isNotBlank(r.avertissement)) {
                    avertissements.add(r.code_borne + ' : ' + r.avertissement);
                }
            }
        }

        // Bornes non envoyées : niveau « Indéterminé », ancien score conservé.
        // Pas de mise à jour si un appel a échoué (anciens scores conservés partout).
        if (!appelEchoue) {
            for (String code : exclues.keySet()) {
                majParCode.put(code, new Borne__c(
                    Id = parCode.get(code).Id,
                    Niveau_Risque__c = NIVEAU_INDETERMINE,
                    Date_Score__c = maintenant
                ));
            }
        }

        // 2. Écritures.
        List<String> codes = new List<String>(majParCode.keySet());
        List<Borne__c> majs = new List<Borne__c>();
        for (String code : codes) {
            majs.add(majParCode.get(code));
        }
        // Mode système explicite : la tâche tourne avec l'utilisateur qui l'a planifiée,
        // qui n'a pas forcément le droit d'écrire les champs de score.
        List<Database.SaveResult> resultats = Database.update(majs, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < resultats.size(); i++) {
            if (!resultats[i].isSuccess()) {
                Integration_Log__c ligne = journal(
                    'ERREUR',
                    'Score non enregistré : ' + messages(resultats[i].getErrors()),
                    null,
                    null
                );
                ligne.Code_Borne__c = codes[i];
                journaux.add(ligne);
            }
        }

        if (!appelEchoue) {
            journaux.add(journal('INFO', resume(evaluees, indeterminees, exclues, version), details(exclues, avertissements), aEnvoyer.isEmpty() ? null : 200));
        }
    }

    /** POST /v1/predict pour un lot. Lève AppelException si pas de réponse 200 lisible. */
    private static Reponse appeler(Datetime maintenant, List<IndicateursBorne.Indicateurs> lot) {
        Requete corps = new Requete();
        corps.date_calcul = maintenant.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        corps.bornes = lot;

        HttpRequest requete = new HttpRequest();
        requete.setEndpoint(ENDPOINT);
        requete.setMethod('POST');
        requete.setTimeout(DELAI_MS);
        requete.setHeader('Content-Type', 'application/json');
        requete.setBody(JSON.serialize(corps));

        HttpResponse reponse;
        try {
            reponse = new Http().send(requete);
        } catch (CalloutException e) {
            AppelException erreur = new AppelException(
                'API IA injoignable ou délai de ' + (DELAI_MS / 1000) + ' s dépassé : ' + e.getMessage() + '.'
            );
            erreur.contenu = requete.getBody();
            throw erreur;
        }

        Integer statut = reponse.getStatusCode();
        if (statut != 200) {
            AppelException erreur = new AppelException(messageHttp(statut));
            erreur.codeHttp = statut;
            erreur.contenu = reponse.getBody();
            throw erreur;
        }

        Reponse lue;
        try {
            lue = (Reponse) JSON.deserialize(reponse.getBody(), Reponse.class);
        } catch (Exception e) {
            lue = null;
        }
        if (lue == null || lue.resultats == null) {
            AppelException erreur = new AppelException('Réponse de l\'API IA illisible.');
            erreur.codeHttp = statut;
            erreur.contenu = reponse.getBody();
            throw erreur;
        }
        return lue;
    }

    private static String messageHttp(Integer statut) {
        if (statut == 401) {
            return 'API IA : clé refusée (401). Vérifier ApiKey du principal Appel_IA (External Credential VoltCare_IA).';
        }
        if (statut == 422) {
            return 'API IA : requête refusée (422), indicateurs hors format du contrat.';
        }
        if (statut == 503) {
            return 'API IA : modèle indisponible (503).';
        }
        return 'API IA : erreur HTTP ' + statut + '.';
    }

    private static Borne__c appliquer(Borne__c borne, Resultat r, String version, Datetime maintenant) {
        Borne__c maj = new Borne__c(
            Id = borne.Id,
            Date_Score__c = maintenant,
            Version_Modele__c = limiter(version, 40)
        );

        String niveau = r.niveau == null ? null : NIVEAUX.get(r.niveau.toUpperCase());
        if (r.score_risque == null || niveau == null || niveau == NIVEAU_INDETERMINE) {
            // Contrat §8.2 règle 2 : l'ancien score est conservé.
            maj.Niveau_Risque__c = NIVEAU_INDETERMINE;
            return maj;
        }

        maj.Score_Risque__c = r.score_risque;
        maj.Niveau_Risque__c = niveau;
        maj.Facteurs_Risque__c = r.facteurs == null || r.facteurs.isEmpty()
            ? null
            : limiter(String.join(r.facteurs, ', '), 255);
        return maj;
    }

    /** Plages du contrat §5.1 : une seule valeur hors plage = 422 pour tout le lot. */
    @TestVisible
    private static String horsPlage(IndicateursBorne.Indicateurs v) {
        if (v.age_mois == null || v.age_mois < 0 || v.age_mois > 240) {
            return 'age_mois hors plage (0-240)';
        }
        if (!temperatureValide(v.temperature_moy_24h)
            || !temperatureValide(v.temperature_max_24h)
            || !temperatureValide(v.temperature_max_1h)) {
            return 'température hors plage (-20 à 120 °C)';
        }
        if (v.tension_moy_24h == null || v.tension_moy_24h < 0 || v.tension_moy_24h > 300) {
            return 'tension_moy_24h hors plage (0-300 V)';
        }
        if (v.energie_24h_kwh == null || v.energie_24h_kwh < 0
            || v.nb_sessions_24h == null || v.nb_sessions_24h < 0
            || v.nb_pannes_30j == null || v.nb_pannes_30j < 0
            || v.jours_depuis_maintenance == null || v.jours_depuis_maintenance < 0) {
            return 'indicateur négatif ou manquant';
        }
        if (v.nb_mesures_24h == null || v.nb_mesures_24h < 0 || v.nb_mesures_24h > 24) {
            return 'nb_mesures_24h hors plage (0-24), mesures en double ?';
        }
        return null;
    }

    private static Boolean temperatureValide(Decimal valeur) {
        return valeur != null && valeur >= -20 && valeur <= 120;
    }

    private static List<List<IndicateursBorne.Indicateurs>> decouper(List<IndicateursBorne.Indicateurs> valeurs) {
        List<List<IndicateursBorne.Indicateurs>> lots = new List<List<IndicateursBorne.Indicateurs>>();
        List<IndicateursBorne.Indicateurs> courant = new List<IndicateursBorne.Indicateurs>();
        for (IndicateursBorne.Indicateurs valeur : valeurs) {
            courant.add(valeur);
            if (courant.size() == TAILLE_LOT) {
                lots.add(courant);
                courant = new List<IndicateursBorne.Indicateurs>();
            }
        }
        if (!courant.isEmpty()) {
            lots.add(courant);
        }
        return lots;
    }

    private static String resume(Integer evaluees, Integer indeterminees, Map<String, String> exclues, String version) {
        return 'Score de risque : ' + evaluees + ' borne(s) évaluée(s), '
            + indeterminees + ' indéterminée(s) par l\'API, '
            + exclues.size() + ' sans données suffisantes'
            + (version == null ? '.' : ' (modèle ' + version + ').');
    }

    private static String details(Map<String, String> exclues, List<String> avertissements) {
        List<String> lignes = new List<String>();
        for (String code : exclues.keySet()) {
            lignes.add(code + ' non envoyée : ' + exclues.get(code));
        }
        lignes.addAll(avertissements);
        return lignes.isEmpty() ? null : String.join(lignes, '\n');
    }

    private static Integration_Log__c journal(String niveau, String message, String contenu, Integer codeHttp) {
        return JournalIntegration.creer(SOURCE, niveau, message, contenu, null, TYPE_EVENEMENT, codeHttp);
    }

    private static String messages(List<Database.Error> erreurs) {
        List<String> textes = new List<String>();
        for (Database.Error erreur : erreurs) {
            textes.add(erreur.getMessage());
        }
        return String.join(textes, ' | ');
    }

    private static String limiter(String valeur, Integer longueur) {
        if (valeur == null || valeur.length() <= longueur) {
            return valeur;
        }
        return valeur.substring(0, longueur);
    }
}
