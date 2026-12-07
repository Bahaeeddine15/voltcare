/**
 * Traitement des Platform Events Borne_Event__e (VC-85).
 * Références : docs/contrat-platform-event.md v1.0 §6, docs/conception/seq-1-remontee-statut.puml
 *
 * Types traités : BOOT, STATUT, INJOIGNABLE, JOIGNABLE.
 * Types prévus au contrat mais hors périmètre VC-85 (ignorés sans erreur) :
 *   SESSION_DEBUT, SESSION_FIN.
 * Tout autre type (ou type vide) est journalisé dans Integration_Log__c.
 *
 * Limitation : « Firmware non traité : absent du contrat Platform Event v1.0 §3.2 ».
 *
 * ORDRE DE TRAITEMENT
 * - Les événements sont d'abord triés par Horodatage__c
 *   (à égalité : ordre d'origine).
 * - Les BOOT sont traités en premier afin de créer les bornes
 *   nécessaires au traitement des autres événements.
 * - Les événements STATUT, INJOIGNABLE et JOIGNABLE sont ensuite
 *   traités dans leur ordre chronologique.
 */
public without sharing class BorneEventHandler {

    public static final String TYPE_BOOT        = 'BOOT';
    public static final String TYPE_STATUT      = 'STATUT';
    public static final String TYPE_INJOIGNABLE = 'INJOIGNABLE';
    public static final String TYPE_JOIGNABLE   = 'JOIGNABLE';
    public static final String TYPE_SESSION_DEBUT = 'SESSION_DEBUT';
    public static final String TYPE_SESSION_FIN   = 'SESSION_FIN';

    private static final String SOURCE          = 'PASSERELLE';
    private static final String NIVEAU_ERREUR   = 'ERREUR';
    private static final String STATUT_INITIAL  = 'Disponible'; // Borne__c.Statut__c est obligatoire
    private static final Integer MAX_MESSAGE    = 5000;         // Integration_Log__c.Message__c
    private static final Integer MAX_CONTENU    = 32768;        // Integration_Log__c.Contenu__c
    private static final Integer MAX_CODE_BORNE = 20;           // Integration_Log__c.Code_borne__c
    private static final Integer MAX_TYPE       = 30;           // Integration_Log__c.Type_Evenement__c
    public static final String TYPE_MESURE_AGREGEE = 'MESURE_AGREGEE';

    // Sessions de recharge (VC-86)
    private static final String NIVEAU_INFO          = 'INFO';
    private static final String SESSION_EN_COURS     = 'En cours';
    private static final String SESSION_TERMINEE     = 'Terminée';
    private static final String SESSION_INTERROMPUE  = 'Interrompue';
    // Raisons d'arrêt OCPP classant la session « Interrompue » (dictionnaire §4)
    private static final Set<String> RAISONS_INTERRUPTION = new Set<String>{
        'EmergencyStop', 'PowerLoss', 'Other'
    };

    // Table de conversion OCPP -> Statut__c (contrat §6.3)
    private static final Map<String, String> STATUTS = new Map<String, String>{
        'Available'     => 'Disponible',
        'Reserved'      => 'Disponible',
        'Preparing'     => 'En charge',
        'Charging'      => 'En charge',
        'SuspendedEV'   => 'En charge',
        'SuspendedEVSE' => 'En charge',
        'Finishing'     => 'En charge',
        'Unavailable'   => 'Hors service',
        'Faulted'       => 'Hors service'
    };

    /**
     * Événement + horodatage effectif + rang d'origine. Le rang départage les horodatages
     * identiques, ce qui rend le tri déterministe (List.sort n'est pas garanti stable).
     * Trigger.new est en lecture seule : on ne peut pas y corriger un horodatage absent.
     */
    private class EvenementTrie implements Comparable {
        public Borne_Event__e event;
        public Datetime horodatage;
        public Integer rang;

        public EvenementTrie(Borne_Event__e event, Datetime horodatage, Integer rang) {
            this.event = event;
            this.horodatage = horodatage;
            this.rang = rang;
        }

        public Integer compareTo(Object autre) {
            EvenementTrie o = (EvenementTrie) autre;
            if (horodatage < o.horodatage) {
                return -1;
            }
            if (horodatage > o.horodatage) {
                return 1;
            }
            return rang - o.rang;
        }
    }

    public static void handle(List<Borne_Event__e> events) {
        if (events == null || events.isEmpty()) {
            return;
        }

        // 1. Trier chronologiquement (horodatage absent = heure courante)
        Datetime maintenant = System.now();
        List<EvenementTrie> tries = new List<EvenementTrie>();
        for (Integer i = 0; i < events.size(); i++) {
            Datetime horodatage = events[i].Horodatage__c == null ? maintenant : events[i].Horodatage__c;
            tries.add(new EvenementTrie(events[i], horodatage, i));
        }
        tries.sort();

        // 2. Répartir par famille et collecter les codes (aucune requête dans une boucle)
        List<EvenementTrie> bootEvents = new List<EvenementTrie>();
        List<EvenementTrie> etatEvents = new List<EvenementTrie>(); // STATUT, INJOIGNABLE, JOIGNABLE
        List<EvenementTrie> mesureEvents = new List<EvenementTrie>();
        List<EvenementTrie> sessionEvents = new List<EvenementTrie>();
        Set<String> codesBornes   = new Set<String>();
        Set<String> codesStations = new Set<String>();
        List<Integration_Log__c> logs = new List<Integration_Log__c>();

        for (EvenementTrie t : tries) {
            Borne_Event__e event = t.event;
            String type = event.Type__c;

            if (type == TYPE_BOOT) {
                bootEvents.add(t);
                if (String.isNotBlank(event.Code_Station__c)) {
                    codesStations.add(event.Code_Station__c);
                }
            } else if (type == TYPE_STATUT || type == TYPE_INJOIGNABLE || type == TYPE_JOIGNABLE) {
                etatEvents.add(t);
            } else if (type == TYPE_MESURE_AGREGEE) {
                mesureEvents.add(t);
            } else if (type == TYPE_SESSION_DEBUT || type == TYPE_SESSION_FIN) {
                sessionEvents.add(t);
            } else {
                logs.add(createLog(type, event.Code_Borne__c, 'Type d’événement inconnu : ' + type, event));
                continue;
            }

            if (String.isNotBlank(event.Code_Borne__c)) {
                codesBornes.add(event.Code_Borne__c);
            }
        }

        // 3. BOOT d'abord (peut créer des bornes que les autres événements du lot utilisent)
        Map<String, Borne__c> bornesByCode = chargerBornes(codesBornes);

        if (!bootEvents.isEmpty()) {
            traiterBoot(bootEvents, bornesByCode, chargerStations(codesStations), logs);
            bornesByCode = chargerBornes(codesBornes); // nouvelles bornes + valeurs à jour
        }

        // 4. STATUT / INJOIGNABLE / JOIGNABLE dans l'ordre chronologique.
        //    Les mises à jour d'une même borne sont fusionnées : un Id ne peut apparaître
        //    qu'une fois dans la liste d'update.
        //  MESURE_AGREGEE : création ou mise à jour des mesures
        if (!mesureEvents.isEmpty()) {
            traiterMesures(mesureEvents, bornesByCode, logs);
        }
        if (!sessionEvents.isEmpty()) {
            traiterSessions(sessionEvents, bornesByCode, logs);
        }
        if (!etatEvents.isEmpty()) {
            Map<String, Borne__c> majParCode = new Map<String, Borne__c>();
            Map<String, Borne_Event__e> sources = new Map<String, Borne_Event__e>();

            for (EvenementTrie t : etatEvents) {
                if (t.event.Type__c == TYPE_STATUT) {
                    traiterStatut(t, bornesByCode, majParCode, sources, logs);
                } else {
                    traiterJoignabilite(t, bornesByCode, majParCode, sources, logs);
                }
            }

            enregistrer(majParCode, sources, false, logs);
        }

        // 5. Journal : un échec d'écriture du journal ne doit pas bloquer le reste
        if (!logs.isEmpty()) {
            Database.insert(logs, false);
        }
    }

    // ------------------------------------------------------------------
    // BOOT : crée ou met à jour la borne et la rattache à sa station (§6.2)
    // Les événements arrivent triés : en cas de BOOT répétés, le plus récent l'emporte.
    // ------------------------------------------------------------------
    private static void traiterBoot(
        List<EvenementTrie> events,
        Map<String, Borne__c> bornesByCode,
        Map<String, Station__c> stationsByCode,
        List<Integration_Log__c> logs
    ) {
        Map<String, Borne__c> aCreer        = new Map<String, Borne__c>();
        Map<String, Borne__c> aMettreAJour  = new Map<String, Borne__c>();
        Map<String, Borne_Event__e> sources = new Map<String, Borne_Event__e>();

        for (EvenementTrie t : events) {
            Borne_Event__e event = t.event;
            String code = event.Code_Borne__c;

            if (String.isBlank(code)) {
                logs.add(createLog(TYPE_BOOT, null, 'Code borne manquant dans l’événement BOOT.', event));
                continue;
            }

            Station__c station = String.isBlank(event.Code_Station__c)
                ? null
                : stationsByCode.get(event.Code_Station__c);
            if (station == null) {
                logs.add(createLog(TYPE_BOOT, code,
                    'Station inconnue ou code station manquant : ' + event.Code_Station__c, event));
                continue;
            }

            Borne__c existante = bornesByCode.get(code);
            Borne__c borne;

            if (existante != null) {
                // Station__c est un Master-Detail non reparentable
                if (existante.Station__c != station.Id) {
                    logs.add(createLog(TYPE_BOOT, code,
                        'La borne est déjà rattachée à une autre station (changement impossible) : '
                        + event.Code_Station__c, event));
                    continue;
                }
                borne = aMettreAJour.get(code);
                if (borne == null) {
                    borne = new Borne__c(Id = existante.Id, Code_Borne__c = code);
                    aMettreAJour.put(code, borne);
                }
            } else {
                borne = aCreer.get(code);
                if (borne == null) {
                    borne = new Borne__c(
                        Code_Borne__c = code,
                        Name = code,
                        Station__c = station.Id,
                        Statut__c = STATUT_INITIAL,
                        Date_Mise_En_Service__c = Date.today().addMonths(-12)
                    );
                    aCreer.put(code, borne);
                }
            }

            borne.Fabricant__c = event.Fabricant__c;
            borne.Modele__c = event.Modele__c;
            borne.Puissance_Max_kW__c = event.Puissance_Max_kW__c;
            borne.Joignable__c = true;
            borne.Date_Dernier_Contact__c = t.horodatage;

            sources.put(code, event);
        }

        enregistrer(aCreer, sources, true, logs);
        enregistrer(aMettreAJour, sources, false, logs);
    }

    // ------------------------------------------------------------------
    // STATUT (§6.2, §6.3, §6.4)
    //  1. Borne inconnue -> journal.
    //  2. Plus ancien que Date_Dernier_Statut__c -> ignoré entièrement (§6.4 règle 1).
    //  3. L'événement est reçu : signe de vie (Joignable__c = true, contact), même si le
    //     statut OCPP est invalide (§6.2 : « tout événement reçu »).
    //  4. Statut OCPP invalide -> journal, sans toucher aux champs de statut.
    //  5. Sinon : Statut_OCPP__c, Statut__c, Dernier_Code_Erreur__c, Date_Dernier_Statut__c.
    // ------------------------------------------------------------------
    private static void traiterStatut(
        EvenementTrie t,
        Map<String, Borne__c> bornesByCode,
        Map<String, Borne__c> majParCode,
        Map<String, Borne_Event__e> sources,
        List<Integration_Log__c> logs
    ) {
        Borne_Event__e event = t.event;
        String code = event.Code_Borne__c;
        Borne__c actuelle = String.isBlank(code) ? null : bornesByCode.get(code);

        if (actuelle == null) {
            logs.add(createLog(TYPE_STATUT, code, 'Borne inconnue pour l’événement STATUT.', event));
            return;
        }

        if (actuelle.Date_Dernier_Statut__c != null && t.horodatage < actuelle.Date_Dernier_Statut__c) {
            return;
        }

        if (signeDeVie(actuelle, t.horodatage)) {
            Borne__c maj = preparer(majParCode, sources, actuelle, event);
            maj.Joignable__c = true;
            maj.Date_Dernier_Contact__c = t.horodatage;
        }

        String statutSalesforce = mapStatut(event.Statut_OCPP__c);
        if (statutSalesforce == null) {
            logs.add(createLog(TYPE_STATUT, code, 'Statut OCPP non reconnu : ' + event.Statut_OCPP__c, event));
            return;
        }

        Borne__c maj = preparer(majParCode, sources, actuelle, event);
        maj.Statut_OCPP__c = event.Statut_OCPP__c;
        maj.Statut__c = statutSalesforce;
        maj.Dernier_Code_Erreur__c = event.Code_Erreur__c;
        maj.Date_Dernier_Statut__c = t.horodatage;
        actuelle.Date_Dernier_Statut__c = t.horodatage; // état en mémoire pour la suite du lot
    }

    // ------------------------------------------------------------------
    // INJOIGNABLE / JOIGNABLE (§6.2)
    //
    //  INJOIGNABLE : la borne GARDE son statut ; Joignable__c = false ;
    //    Date_Dernier_Contact__c = Dernier_Heartbeat__c ; aucun ticket.
    //    - Dernier_Heartbeat__c est obligatoire pour ce type (§3.2). S'il manque, l'anomalie
    //      est journalisée ; Joignable__c passe quand même à false (la passerelle a constaté
    //      l'absence de heartbeat) mais Date_Dernier_Contact__c n'est pas modifiée :
    //      on ne l'efface pas avec une valeur nulle.
    //    - Ignoré si son horodatage n'est pas postérieur au dernier contact connu
    //      (la borne a donné signe de vie après, ou en même temps).
    //
    //  JOIGNABLE : signe de vie à l'horodatage de l'événement (voir signeDeVie).
    //    Ignoré s'il n'est pas postérieur au dernier contact connu : après un INJOIGNABLE,
    //    ce dernier contact est le dernier heartbeat, qui précède toute reprise légitime.
    // ------------------------------------------------------------------
    private static void traiterJoignabilite(
        EvenementTrie t,
        Map<String, Borne__c> bornesByCode,
        Map<String, Borne__c> majParCode,
        Map<String, Borne_Event__e> sources,
        List<Integration_Log__c> logs
    ) {
        Borne_Event__e event = t.event;
        String code = event.Code_Borne__c;
        Borne__c actuelle = String.isBlank(code) ? null : bornesByCode.get(code);

        if (actuelle == null) {
            logs.add(createLog(event.Type__c, code,
                'Borne inconnue pour l’événement ' + event.Type__c + '.', event));
            return;
        }

        if (event.Type__c == TYPE_JOIGNABLE) {
            if (signeDeVie(actuelle, t.horodatage)) {
                Borne__c maj = preparer(majParCode, sources, actuelle, event);
                maj.Joignable__c = true;
                maj.Date_Dernier_Contact__c = t.horodatage;
            }
            return;
        }

        // INJOIGNABLE
        Datetime dernierHeartbeat = event.Dernier_Heartbeat__c;
        if (dernierHeartbeat == null) {
            logs.add(createLog(TYPE_INJOIGNABLE, code,
                'Dernier_Heartbeat__c manquant : champ obligatoire pour INJOIGNABLE (contrat §3.2).', event));
        }

        if (actuelle.Date_Dernier_Contact__c != null && t.horodatage <= actuelle.Date_Dernier_Contact__c) {
            return; // la borne a donné signe de vie après (ou à) cet instant
        }

        Borne__c maj = preparer(majParCode, sources, actuelle, event);
        maj.Joignable__c = false;
        actuelle.Joignable__c = false;

        if (dernierHeartbeat != null) {
            maj.Date_Dernier_Contact__c = dernierHeartbeat;
            actuelle.Date_Dernier_Contact__c = dernierHeartbeat;
        }
    }

    // ------------------------------------------------------------------
    // Utilitaires
    // ------------------------------------------------------------------

    /**
     * Signe de vie de la borne à l'instant horodatage.
     * Il n'est pris en compte que s'il est postérieur au dernier contact connu : ainsi
     * un événement en retard ne fait ni reculer la date de contact, ni annuler un
     * INJOIGNABLE plus récent. (Après un INJOIGNABLE, le dernier contact est le dernier
     * heartbeat : une reprise légitime lui est strictement postérieure.)
     * Met à jour l'état en mémoire de la borne et retourne true si une écriture est nécessaire.
     */
    private static Boolean signeDeVie(Borne__c actuelle, Datetime horodatage) {
        if (actuelle.Date_Dernier_Contact__c != null && horodatage <= actuelle.Date_Dernier_Contact__c) {
            return false;
        }
        actuelle.Joignable__c = true;
        actuelle.Date_Dernier_Contact__c = horodatage;
        return true;
    }

    /** Conversion OCPP -> Statut__c. Retourne null si le statut est vide ou inconnu. */
    @TestVisible
    private static String mapStatut(String statutOcpp) {
        return String.isBlank(statutOcpp) ? null : STATUTS.get(statutOcpp);
    }

    /** Une seule instance à mettre à jour par borne : les événements d'un lot s'y fusionnent. */
    private static Borne__c preparer(
        Map<String, Borne__c> majParCode,
        Map<String, Borne_Event__e> sources,
        Borne__c actuelle,
        Borne_Event__e event
    ) {
        Borne__c maj = majParCode.get(actuelle.Code_Borne__c);
        if (maj == null) {
            maj = new Borne__c(Id = actuelle.Id, Code_Borne__c = actuelle.Code_Borne__c);
            majParCode.put(actuelle.Code_Borne__c, maj);
        }
        sources.put(actuelle.Code_Borne__c, event); // pour le journal en cas d'erreur DML
        return maj;
    }

    private static Map<String, Borne__c> chargerBornes(Set<String> codes) {
        Map<String, Borne__c> resultat = new Map<String, Borne__c>();
        if (codes.isEmpty()) {
            return resultat;
        }
        for (Borne__c borne : [
            SELECT Id, Code_Borne__c, Station__c, Date_Dernier_Statut__c,
                   Date_Dernier_Contact__c, Joignable__c
            FROM Borne__c
            WHERE Code_Borne__c IN :codes
        ]) {
            resultat.put(borne.Code_Borne__c, borne);
        }
        return resultat;
    }

    private static Map<String, Station__c> chargerStations(Set<String> codes) {
        Map<String, Station__c> resultat = new Map<String, Station__c>();
        if (codes.isEmpty()) {
            return resultat;
        }
        for (Station__c station : [
            SELECT Id, Code_Station__c
            FROM Station__c
            WHERE Code_Station__c IN :codes
        ]) {
            resultat.put(station.Code_Station__c, station);
        }
        return resultat;
    }

    /** Écriture partielle (allOrNone = false) : une erreur n'empêche pas les autres. */
    private static void enregistrer(
        Map<String, Borne__c> bornes,
        Map<String, Borne_Event__e> sources,
        Boolean creation,
        List<Integration_Log__c> logs
    ) {
        if (bornes.isEmpty()) {
            return;
        }

        List<String> codes = new List<String>(bornes.keySet());
        List<Borne__c> liste = new List<Borne__c>();
        for (String code : codes) {
            liste.add(bornes.get(code));
        }

        List<Database.SaveResult> resultats = creation
            ? Database.insert(liste, false)
            : Database.update(liste, false);

        for (Integer i = 0; i < resultats.size(); i++) {
            if (!resultats[i].isSuccess()) {
                Borne_Event__e source = sources.get(codes[i]);
                logs.add(createLog(
                    source == null ? null : source.Type__c,
                    codes[i],
                    messages(resultats[i].getErrors()),
                    source
                ));
            }
        }
    }

    private static String messages(List<Database.Error> erreurs) {
        List<String> textes = new List<String>();
        for (Database.Error erreur : erreurs) {
            textes.add(erreur.getMessage());
        }
        return String.join(textes, ' ');
    }

    private static Integration_Log__c createLog(
        String typeEvenement,
        String codeBorne,
        String message,
        Borne_Event__e event
    ) {
        return createLog(NIVEAU_ERREUR, typeEvenement, codeBorne, message, event);
    }

    /** Surcharge avec niveau explicite (INFO pour les cas non bloquants, ex. badge inconnu). */
    private static Integration_Log__c createLog(
        String niveau,
        String typeEvenement,
        String codeBorne,
        String message,
        Borne_Event__e event
    ) {
        return new Integration_Log__c(
            Niveau__c = niveau,
            Source__c = SOURCE,
            Type_Evenement__c = tronquer(typeEvenement, MAX_TYPE),
            Code_borne__c = tronquer(codeBorne, MAX_CODE_BORNE),
            Message__c = tronquer(message, MAX_MESSAGE),
            Contenu__c = event == null ? null : tronquer(JSON.serialize(event), MAX_CONTENU)
        );
    }

    private static String tronquer(String valeur, Integer max) {
        if (valeur == null || valeur.length() <= max) {
            return valeur;
        }
        return valeur.substring(0, max);
    }


    // ------------------------------------------------------------------
    // MESURE_AGREGEE : enregistrement des mesures (VC-87)
    // ------------------------------------------------------------------
    private static void traiterMesures(
        List<EvenementTrie> events,
        Map<String, Borne__c> bornesByCode,
        List<Integration_Log__c> logs
    ) {
        // Un seul enregistrement par Message_Id__c dans un même lot.
        // En cas de doublon, le dernier événement chronologique est conservé.
        Map<String, EvenementTrie> parMessageId = new Map<String, EvenementTrie>();

        for (EvenementTrie t : events) {
            Borne_Event__e event = t.event;
            String code = event.Code_Borne__c;

            if (String.isBlank(code) || !bornesByCode.containsKey(code)) {
                logs.add(createLog(
                    TYPE_MESURE_AGREGEE,
                    code,
                    'Borne inconnue ou code borne manquant pour MESURE_AGREGEE.',
                    event
                ));
                continue;
            }

            if (String.isBlank(event.Message_Id__c)) {
                logs.add(createLog(
                    TYPE_MESURE_AGREGEE,
                    code,
                    'Message_Id__c manquant pour MESURE_AGREGEE.',
                    event
                ));
                continue;
            }

            parMessageId.put(event.Message_Id__c, t);
        }

        if (parMessageId.isEmpty()) {
            return;
        }

        List<String> messageIds = new List<String>(parMessageId.keySet());
        List<Mesure_Borne__c> mesures = new List<Mesure_Borne__c>();
        List<Borne_Event__e> sources = new List<Borne_Event__e>();

        for (String messageId : messageIds) {
            Borne_Event__e event = parMessageId.get(messageId).event;
            Borne__c borne = bornesByCode.get(event.Code_Borne__c);

            mesures.add(new Mesure_Borne__c(
                Borne__c = borne.Id,
                Message_Id__c = event.Message_Id__c,
                Periode_Debut__c = event.Periode_Debut__c,
                Periode_Fin__c = event.Periode_Fin__c,
                Nb_Mesures__c = event.Nb_Mesures__c,
                Energie_Wh__c = event.Energie_Wh__c,
                Puissance_Moy_W__c = event.Puissance_Moy_W__c,
                Temperature_Moy_C__c = event.Temperature_Moy_C__c,
                Temperature_Max_C__c = event.Temperature_Max_C__c,
                Tension_Moy_V__c = event.Tension_Moy_V__c
            ));

            sources.add(event);
        }

        // Upsert via External ID : un message rejoué ne crée pas de doublon.
        List<Database.UpsertResult> resultats = Database.upsert(
            mesures,
            Mesure_Borne__c.Fields.Message_Id__c,
            false
        );

        for (Integer i = 0; i < resultats.size(); i++) {
            if (!resultats[i].isSuccess()) {
                logs.add(createLog(
                    TYPE_MESURE_AGREGEE,
                    sources[i].Code_Borne__c,
                    messages(resultats[i].getErrors()),
                    sources[i]
                ));
            }
        }
    }


    // ------------------------------------------------------------------
    // SESSION_DEBUT / SESSION_FIN : sessions de recharge (VC-86)
    //
    // Upsert idempotent sur Cle_Session__c = {code borne}-{transaction}.
    // Machine à états validée :
    //   L0  DÉBUT seul              -> Statut « En cours », Date_Fin nulle
    //   L1  FIN seule (provisoire)  -> Date_Fin renseignée MAIS Statut « En cours »
    //                                  (début non confirmé) ; énergie/durée nulles ;
    //                                  Date_Debut/Compteur_Debut = placeholders requis
    //   L2  DÉBUT + FIN cohérents   -> Statut final + énergie/durée calculées
    //   L3  DÉBUT + FIN incohérents -> Statut final, énergie nulle, compteurs bruts
    //
    // Marqueur L1 : Date_Fin__c != null && Statut__c == 'En cours'. Il NE dépend PAS
    // de l'énergie (nulle aussi en L3) : la confirmation du début ne se déduit jamais
    // de la seule présence d'une date ou d'un compteur, puisque L1 pose des placeholders.
    //
    // CONCESSION MÉTIER (validée) : en L1, le statut Salesforce reste « En cours »
    // bien que Date_Fin__c soit renseignée, jusqu'à réception du vrai SESSION_DEBUT.
    //
    // Agrégats Borne__c.Nb_Sessions__c / Energie_Delivree_kWh__c : Roll-up Summary,
    // JAMAIS écrits par Apex -> idempotents par construction (recalcul par la plateforme).
    // ------------------------------------------------------------------
    private static void traiterSessions(
        List<EvenementTrie> events,
        Map<String, Borne__c> bornesByCode,
        List<Integration_Log__c> logs
    ) {
        // 1. Valider et regrouper par clé de session (événements déjà triés chronologiquement)
        Map<String, List<EvenementTrie>> parCle = new Map<String, List<EvenementTrie>>();
        Map<String, String> codeParCle = new Map<String, String>();
        Set<String> badges = new Set<String>();

        for (EvenementTrie t : events) {
            Borne_Event__e e = t.event;
            String type = e.Type__c;
            String code = e.Code_Borne__c;

            if (String.isBlank(code) || e.Transaction_Id__c == null) {
                logs.add(createLog(type, code,
                    'Code borne ou Transaction_Id manquant : clé de session impossible à construire.', e));
                continue;
            }
            if (e.Horodatage__c == null) {
                // Horodatage obligatoire (contrat §3.1). Sans lui, aucune date fiable pour
                // Date_Debut__c / Date_Fin__c (requis) ni pour les placeholders provisoires.
                logs.add(createLog(type, code, 'Horodatage manquant pour ' + type + '.', e));
                continue;
            }
            if (!bornesByCode.containsKey(code)) {
                logs.add(createLog(type, code, 'Borne inconnue pour l’événement ' + type + '.', e));
                continue;
            }
            if (String.isBlank(e.Id_Tag__c)) {
                logs.add(createLog(type, code, 'Id_Tag manquant (badge obligatoire) pour ' + type + '.', e));
                continue;
            }
            if (type == TYPE_SESSION_DEBUT && e.Compteur_Debut_Wh__c == null) {
                logs.add(createLog(type, code, 'Compteur_Debut_Wh manquant pour SESSION_DEBUT.', e));
                continue;
            }
            if (type == TYPE_SESSION_FIN && e.Compteur_Fin_Wh__c == null) {
                logs.add(createLog(type, code, 'Compteur_Fin_Wh manquant pour SESSION_FIN.', e));
                continue;
            }

            String cle = code + '-' + String.valueOf(e.Transaction_Id__c.longValue());
            if (!parCle.containsKey(cle)) {
                parCle.put(cle, new List<EvenementTrie>());
                codeParCle.put(cle, code);
            }
            parCle.get(cle).add(t);
            badges.add(e.Id_Tag__c);
        }

        if (parCle.isEmpty()) {
            return;
        }

        // 2. Charger l'existant (1 SOQL) et les contacts par badge (1 SOQL)
        Map<String, Session_Recharge__c> existantes = new Map<String, Session_Recharge__c>();
        for (Session_Recharge__c s : [
            SELECT Id, Cle_Session__c, Statut__c, Date_Debut__c, Date_Fin__c,
                   Compteur_Debut_Wh__c, Compteur_Fin_Wh__c, Energie_kWh__c,
                   Duree_Minutes__c, Client__c, Id_Tag__c, Raison_Arret__c
            FROM Session_Recharge__c
            WHERE Cle_Session__c IN :parCle.keySet()
        ]) {
            existantes.put(s.Cle_Session__c, s);
        }

        Map<String, Id> contactParBadge = new Map<String, Id>();
        for (Contact c : [SELECT Id, Badge_RFID__c FROM Contact WHERE Badge_RFID__c IN :badges]) {
            contactParBadge.put(c.Badge_RFID__c, c.Id);
        }

        // 3. Fusionner les événements de chaque session et préparer l'upsert.
        //    Les journaux liés à un enregistrement (INFO « session créée », erreurs de calcul)
        //    sont préparés à part et n'émis qu'en cas de succès de l'upsert (voir étape 4).
        List<Session_Recharge__c> aUpserter = new List<Session_Recharge__c>();
        List<Borne_Event__e> sources = new List<Borne_Event__e>();
        List<List<Integration_Log__c>> logsParRecord = new List<List<Integration_Log__c>>();

        for (String cle : parCle.keySet()) {
            Session_Recharge__c existante = existantes.get(cle);
            Borne_Event__e derniere = null;
            List<Integration_Log__c> logsRec = new List<Integration_Log__c>();

            // État de départ (depuis l'existant éventuel)
            Boolean debutConfirme  = aUnDebutConfirme(existante);
            Boolean debutDansLot   = false;
            Datetime dateDebut     = existante == null ? null : existante.Date_Debut__c;
            Datetime dateFin       = existante == null ? null : existante.Date_Fin__c;
            Decimal compteurDebut  = existante == null ? null : existante.Compteur_Debut_Wh__c;
            Decimal compteurFin    = existante == null ? null : existante.Compteur_Fin_Wh__c;
            String raison          = existante == null ? null : existante.Raison_Arret__c;
            Decimal transactionId  = null;
            String idTagDebut      = null;
            Id clientDebut         = null;
            String idTagFin        = null;

            // Appliquer les événements dans l'ordre chronologique
            for (EvenementTrie t : parCle.get(cle)) {
                Borne_Event__e e = t.event;
                derniere = e;
                transactionId = e.Transaction_Id__c;
                if (e.Type__c == TYPE_SESSION_DEBUT) {
                    debutConfirme = true;
                    debutDansLot = true;
                    dateDebut = e.Horodatage__c;
                    compteurDebut = e.Compteur_Debut_Wh__c;
                    idTagDebut = e.Id_Tag__c;
                    clientDebut = contactParBadge.get(e.Id_Tag__c);
                } else { // SESSION_FIN
                    dateFin = e.Horodatage__c;
                    compteurFin = e.Compteur_Fin_Wh__c;
                    raison = e.Raison_Arret__c;
                    idTagFin = e.Id_Tag__c;
                }
            }

            // Identité (Id_Tag + Client) : le DÉBUT réel fait AUTORITÉ ; le badge du FIN
            // n'est qu'une valeur provisoire, utilisée tant que le DÉBUT est absent.
            String idTag;
            Id clientId;
            if (debutDansLot) {
                idTag = idTagDebut;
                clientId = clientDebut;
            } else if (debutConfirme) {
                // DÉBUT reçu dans un batch précédent : identité figée, le FIN ne l'écrase pas
                idTag = existante.Id_Tag__c;
                clientId = existante.Client__c;
            } else {
                // Provisoire (L1) : badge du FIN (ou identité provisoire déjà stockée)
                idTag = (idTagFin != null) ? idTagFin : (existante == null ? null : existante.Id_Tag__c);
                clientId = contactParBadge.get(idTag);
            }

            Boolean finRecue = (dateFin != null);
            String code = codeParCle.get(cle);

            Session_Recharge__c rec = new Session_Recharge__c(Cle_Session__c = cle);
            rec.Borne__c = bornesByCode.get(code).Id;
            rec.Transaction_Id__c = transactionId;
            rec.Id_Tag__c = idTag;
            rec.Client__c = clientId;

            // Champs de début (requis) : valeurs réelles si confirmées, sinon placeholders provisoires
            if (debutConfirme) {
                rec.Date_Debut__c = dateDebut;
                rec.Compteur_Debut_Wh__c = compteurDebut;
            } else {
                rec.Date_Debut__c = dateFin;            // placeholder (corrigé par le vrai DÉBUT)
                rec.Compteur_Debut_Wh__c = compteurFin; // placeholder (corrigé par le vrai DÉBUT)
            }

            if (finRecue) {
                rec.Date_Fin__c = dateFin;
                rec.Compteur_Fin_Wh__c = compteurFin;
                rec.Raison_Arret__c = raison;
            }

            if (!finRecue) {
                // L0 : session en charge
                rec.Statut__c = SESSION_EN_COURS;
            } else if (!debutConfirme) {
                // L1 : provisoire, en attente du DÉBUT. Journalisé une seule fois (à la création).
                rec.Statut__c = SESSION_EN_COURS;
                if (existante == null) {
                    logsRec.add(createLog(NIVEAU_INFO, TYPE_SESSION_FIN, code,
                        'SESSION_FIN reçue avant SESSION_DEBUT : session créée en provisoire, '
                        + 'statut « En cours » maintenu jusqu’à réception du début.', derniere));
                }
            } else {
                // L2 / L3 : finalisation. Un DÉBUT tardif ne peut JAMAIS rouvrir (Date_Fin présent).
                rec.Statut__c = statutFinalSession(raison);
                calculerEnergieEtDuree(
                    rec, existante, code, compteurDebut, compteurFin, dateDebut, dateFin, derniere, logsRec
                );
            }

            // Badge inconnu : session enregistrée sans client, journal INFO (une fois, à la création)
            if (clientId == null && existante == null) {
                logsRec.add(createLog(NIVEAU_INFO, derniere.Type__c, code,
                    'Badge inconnu (Id_Tag = ' + idTag + ') : session enregistrée sans client.', derniere));
            }

            aUpserter.add(rec);
            sources.add(derniere);
            logsParRecord.add(logsRec);
        }

        // 4. Upsert idempotent sur l'External ID : un événement rejoué ne crée pas de doublon.
        //    En cas de succès, on émet les journaux préparés pour l'enregistrement (INFO, erreurs
        //    de calcul) ; en cas d'échec, seule l'erreur DML est journalisée (pas de faux « créée »).
        List<Database.UpsertResult> resultats = Database.upsert(
            aUpserter, Session_Recharge__c.Fields.Cle_Session__c, false
        );
        for (Integer i = 0; i < resultats.size(); i++) {
            if (resultats[i].isSuccess()) {
                logs.addAll(logsParRecord[i]);
            } else {
                logs.add(createLog(
                    sources[i].Type__c, sources[i].Code_Borne__c,
                    messages(resultats[i].getErrors()), sources[i]
                ));
            }
        }
    }

    /**
     * Début confirmé = session existante qui n'est PAS en état provisoire (L1).
     * L1 (FIN sans DÉBUT) : Date_Fin__c renseignée ET Statut__c encore « En cours ».
     * Ce marqueur est indépendant de l'énergie (nulle aussi en L3).
     */
    private static Boolean aUnDebutConfirme(Session_Recharge__c s) {
        if (s == null) {
            return false;
        }
        Boolean provisoire = (s.Date_Fin__c != null && s.Statut__c == SESSION_EN_COURS);
        return !provisoire;
    }

    /** « Interrompue » pour les raisons d'arrêt du dictionnaire §4, « Terminée » par défaut (contrat §6.2). */
    private static String statutFinalSession(String raison) {
        return (raison != null && RAISONS_INTERRUPTION.contains(raison))
            ? SESSION_INTERROMPUE
            : SESSION_TERMINEE;
    }

    /**
     * Énergie = (compteur fin − début) / 1000 à 2 décimales ; durée = écart arrondi à la minute.
     * Valeur incohérente (compteur final < initial, ou fin < début) : le champ concerné reste
     * null, les données brutes sont conservées, et une erreur est journalisée UNIQUEMENT si
     * l'incohérence n'est pas déjà enregistrée à l'identique (évite les doublons au rejeu).
     */
    private static void calculerEnergieEtDuree(
        Session_Recharge__c rec, Session_Recharge__c existante, String code,
        Decimal compteurDebut, Decimal compteurFin, Datetime dateDebut, Datetime dateFin,
        Borne_Event__e source, List<Integration_Log__c> logs
    ) {
        // Énergie
        if (compteurDebut != null && compteurFin != null) {
            if (compteurFin >= compteurDebut) {
                rec.Energie_kWh__c = ((compteurFin - compteurDebut) / 1000).setScale(2, System.RoundingMode.HALF_UP);
            } else {
                rec.Energie_kWh__c = null;
                Boolean dejaJournalise = existante != null
                    && existante.Energie_kWh__c == null
                    && existante.Compteur_Fin_Wh__c == compteurFin
                    && existante.Compteur_Debut_Wh__c == compteurDebut;
                if (!dejaJournalise) {
                    logs.add(createLog(TYPE_SESSION_FIN, code,
                        'Compteur final (' + compteurFin + ') inférieur au compteur initial ('
                        + compteurDebut + ') : énergie non calculée, compteurs bruts conservés.', source));
                }
            }
        }

        // Durée (arrondie à la minute la plus proche)
        if (dateDebut != null && dateFin != null) {
            if (dateFin >= dateDebut) {
                rec.Duree_Minutes__c = Math.round((dateFin.getTime() - dateDebut.getTime()) / 60000.0);
            } else {
                rec.Duree_Minutes__c = null;
                Boolean dejaJournalise = existante != null
                    && existante.Duree_Minutes__c == null
                    && existante.Date_Fin__c == dateFin
                    && existante.Date_Debut__c == dateDebut;
                if (!dejaJournalise) {
                    logs.add(createLog(TYPE_SESSION_FIN, code,
                        'Date de fin antérieure à la date de début : durée non calculée.', source));
                }
            }
        }
    }

}