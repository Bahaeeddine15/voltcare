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

    // Prévus au contrat, traités par des tickets ultérieurs : ignorés sans erreur
    private static final Set<String> TYPES_HORS_PERIMETRE = new Set<String>{
        'SESSION_DEBUT', 'SESSION_FIN'
    };

    private static final String SOURCE          = 'PASSERELLE';
    private static final String NIVEAU_ERREUR   = 'ERREUR';
    private static final String STATUT_INITIAL  = 'Disponible'; // Borne__c.Statut__c est obligatoire
    private static final Integer MAX_MESSAGE    = 5000;         // Integration_Log__c.Message__c
    private static final Integer MAX_CONTENU    = 32768;        // Integration_Log__c.Contenu__c
    private static final Integer MAX_CODE_BORNE = 20;           // Integration_Log__c.Code_borne__c
    private static final Integer MAX_TYPE       = 30;           // Integration_Log__c.Type_Evenement__c
    public static final String TYPE_MESURE_AGREGEE = 'MESURE_AGREGEE';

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
            } else if (type != null && TYPES_HORS_PERIMETRE.contains(type)) {
                continue; // hors périmètre VC-85 : ignoré volontairement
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
        return new Integration_Log__c(
            Niveau__c = NIVEAU_ERREUR,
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

}