
/**
 * VC-95 — Indicateurs IA des bornes VoltCare.
 * Calcul en masse conforme au contrat API IA §5.1 et au Python VC-90.
 */
public without sharing class IndicateursBorne {

    public class IndicateursException extends Exception {}

    // Noms exactement conformes au JSON attendu par /v1/predict.
    public class Indicateurs {
        public String code_borne;
        public Integer age_mois;
        public Decimal temperature_moy_24h;
        public Decimal temperature_max_24h;
        public Decimal temperature_max_1h;
        public Decimal tension_moy_24h;
        public Decimal energie_24h_kwh;
        public Integer nb_sessions_24h;
        public Integer nb_pannes_30j;
        public Integer jours_depuis_maintenance;
        public Integer nb_mesures_24h;
    }

    private class Accumulateur {
        Integer nombre = 0;
        Decimal sommeTemperature = 0;
        Decimal sommeTension = 0;
        Decimal maximumTemperature;
        Decimal derniereTemperature;
        Datetime dernierePeriode;
        Decimal compteurDebut;
        Decimal compteurFin;
    }

    /**
     * Entrée principale utilisée par VC-96.
     * Quatre requêtes SOQL pour tout le lot, aucune dans une boucle.
     */
    public static List<Indicateurs> calculer(
        List<Id> idsBornes,
        Datetime dateCalcul
    ) {
        if (dateCalcul == null) {
            throw new IndicateursException('Date de calcul obligatoire');
        }
        if (idsBornes == null || idsBornes.isEmpty()) {
            return new List<Indicateurs>();
        }

        Set<Id> ids = new Set<Id>(idsBornes);

        Map<Id, Borne__c> parId = new Map<Id, Borne__c>([
            SELECT Id, Code_Borne__c, Date_Mise_En_Service__c
            FROM Borne__c
            WHERE Id IN :ids
        ]);

        List<Borne__c> bornes = new List<Borne__c>();
        Set<Id> dejaAjoutes = new Set<Id>();

        for (Id identifiant : idsBornes) {
            if (parId.containsKey(identifiant)
                && !dejaAjoutes.contains(identifiant)) {
                bornes.add(parId.get(identifiant));
                dejaAjoutes.add(identifiant);
            }
        }

        Datetime fin = finHeureUtc(dateCalcul);
        Datetime debut = fin.addHours(-24);
        Datetime debutSessions = dateCalcul.addHours(-24);
        Datetime debutPannes = dateCalcul.addDays(-30);

        List<Mesure_Borne__c> mesures = [
            SELECT Borne__c, Periode_Fin__c,
                   Temperature_Moy_C__c, Temperature_Max_C__c,
                   Tension_Moy_V__c, Energie_Wh__c
            FROM Mesure_Borne__c
            WHERE Borne__c IN :ids
              AND Periode_Fin__c >= :debut
              AND Periode_Fin__c <= :fin
            ORDER BY Borne__c, Periode_Fin__c
        ];

        List<Session_Recharge__c> sessions = [
            SELECT Borne__c, Date_Fin__c, Statut__c
            FROM Session_Recharge__c
            WHERE Borne__c IN :ids
              AND Date_Fin__c > :debutSessions
              AND Date_Fin__c <= :dateCalcul
              AND Statut__c IN ('Terminée', 'Interrompue')
        ];

        List<Case> tickets = [
            SELECT Borne__c, Type, CreatedDate, ClosedDate
            FROM Case
            WHERE Borne__c IN :ids
              AND CreatedDate <= :dateCalcul
              AND (
                  CreatedDate > :debutPannes
                  OR (
                      ClosedDate != null
                      AND ClosedDate <= :dateCalcul
                  )
              )
        ];

        return calculerDepuisDonnees(
            bornes, mesures, sessions, tickets, dateCalcul
        );
    }

    /**
     * Moteur de calcul sans SOQL.
     * Utilisable avec les fixtures des tests de référence VC-90.
     */
    public static List<Indicateurs> calculerDepuisDonnees(
        List<Borne__c> bornes,
        List<Mesure_Borne__c> mesures,
        List<Session_Recharge__c> sessions,
        List<Case> tickets,
        Datetime dateCalcul
    ) {
        if (dateCalcul == null) {
            throw new IndicateursException('Date de calcul obligatoire');
        }

        List<Indicateurs> resultat = new List<Indicateurs>();
        if (bornes == null || bornes.isEmpty()) return resultat;

        Datetime fin = finHeureUtc(dateCalcul);
        Datetime debut = fin.addHours(-24);
        Datetime debutSessions = dateCalcul.addHours(-24);
        Datetime debutPannes = dateCalcul.addDays(-30);
        Date jourCalcul = dateCalcul.dateGmt();

        Map<Id, Accumulateur> accumulateurs =
            new Map<Id, Accumulateur>();
        Map<Id, Integer> sessionsParBorne = new Map<Id, Integer>();
        Map<Id, Integer> pannesParBorne = new Map<Id, Integer>();
        Map<Id, Datetime> cloturesParBorne = new Map<Id, Datetime>();

        for (Borne__c borne : bornes) {
            if (borne.Id == null) {
                throw new IndicateursException(
                    'Identifiant de borne obligatoire'
                );
            }
            accumulateurs.put(borne.Id, new Accumulateur());
            sessionsParBorne.put(borne.Id, 0);
            pannesParBorne.put(borne.Id, 0);
        }

        // Mesures : intervalle (début, fin].
        // Compteurs d'énergie : valeurs aux deux bornes [début, fin].
        if (mesures != null) {
            for (Mesure_Borne__c mesure : mesures) {
                if (!accumulateurs.containsKey(mesure.Borne__c)
                    || mesure.Periode_Fin__c == null) continue;

                Accumulateur a = accumulateurs.get(mesure.Borne__c);
                Datetime periode = mesure.Periode_Fin__c;

                if (periode == debut) {
                    a.compteurDebut = mesure.Energie_Wh__c;
                }
                if (periode == fin) {
                    a.compteurFin = mesure.Energie_Wh__c;
                }

                if (periode <= debut || periode > fin) continue;

                if (mesure.Temperature_Moy_C__c == null
                    || mesure.Temperature_Max_C__c == null
                    || mesure.Tension_Moy_V__c == null) {
                    throw new IndicateursException(
                        'Mesure horaire incomplète'
                    );
                }

                a.nombre++;
                a.sommeTemperature += mesure.Temperature_Moy_C__c;
                a.sommeTension += mesure.Tension_Moy_V__c;

                if (a.maximumTemperature == null
                    || mesure.Temperature_Max_C__c > a.maximumTemperature) {
                    a.maximumTemperature = mesure.Temperature_Max_C__c;
                }

                if (a.dernierePeriode == null
                    || periode >= a.dernierePeriode) {
                    a.dernierePeriode = periode;
                    a.derniereTemperature = mesure.Temperature_Max_C__c;
                }
            }
        }

        // Une session/stop correspond à une session clôturée,
        // qu'elle soit Terminée ou Interrompue.
        if (sessions != null) {
            for (Session_Recharge__c session : sessions) {
                if (!sessionsParBorne.containsKey(session.Borne__c)
                    || session.Date_Fin__c == null) continue;

                if (session.Date_Fin__c > debutSessions
                    && session.Date_Fin__c <= dateCalcul
                    && (session.Statut__c == 'Terminée'
                        || session.Statut__c == 'Interrompue')) {
                    Id idBorne = session.Borne__c;
                    sessionsParBorne.put(
                        idBorne, sessionsParBorne.get(idBorne) + 1
                    );
                }
            }
        }

        // Pannes : tickets Type=Panne créés sur (t-30j, t].
        // Maintenance : dernière clôture de n'importe quel ticket.
        if (tickets != null) {
            for (Case ticket : tickets) {
                Id idBorne = ticket.Borne__c;
                if (!pannesParBorne.containsKey(idBorne)
                    || ticket.CreatedDate == null
                    || ticket.CreatedDate > dateCalcul) continue;

                if (ticket.Type == 'Panne'
                    && ticket.CreatedDate > debutPannes) {
                    pannesParBorne.put(
                        idBorne, pannesParBorne.get(idBorne) + 1
                    );
                }

                if (ticket.ClosedDate != null
                    && ticket.ClosedDate >= ticket.CreatedDate
                    && ticket.ClosedDate <= dateCalcul) {
                    Datetime precedente = cloturesParBorne.get(idBorne);
                    if (precedente == null
                        || ticket.ClosedDate > precedente) {
                        cloturesParBorne.put(idBorne, ticket.ClosedDate);
                    }
                }
            }
        }

        // Assemblage final des 10 indicateurs, dans l'ordre des bornes.
        for (Borne__c borne : bornes) {
            Accumulateur a = accumulateurs.get(borne.Id);

            if (borne.Date_Mise_En_Service__c == null
                || borne.Date_Mise_En_Service__c > jourCalcul) {
                throw new IndicateursException(
                    'Date de mise en service invalide : '
                    + borne.Code_Borne__c
                );
            }

            if (a.nombre == 0) {
             // Aucune mesure : ne pas bloquer les autres bornes.
              continue;
            }

            if (a.compteurDebut == null || a.compteurFin == null) {
                 // Compteur incomplet : ignorer cette borne sans bloquer le lot.
                continue;
            }

            Decimal differenceWh = a.compteurFin - a.compteurDebut;
            if (differenceWh < 0) {
                  // Compteur incohérent : ne pas bloquer les autres bornes.
               continue;
            }

            Date reference = cloturesParBorne.containsKey(borne.Id)
                ? cloturesParBorne.get(borne.Id).dateGmt()
                : borne.Date_Mise_En_Service__c;

            Indicateurs valeur = new Indicateurs();
            valeur.code_borne = borne.Code_Borne__c;
            valeur.age_mois = ageMois(
                borne.Date_Mise_En_Service__c, jourCalcul
            );
            valeur.temperature_moy_24h =
                (a.sommeTemperature / a.nombre).setScale(
                    1, RoundingMode.HALF_EVEN
                );
            valeur.temperature_max_24h = a.maximumTemperature;
            valeur.temperature_max_1h = a.derniereTemperature;
            valeur.tension_moy_24h =
                (a.sommeTension / a.nombre).setScale(
                    1, RoundingMode.HALF_EVEN
                );
            valeur.energie_24h_kwh =
                (differenceWh / 1000).setScale(
                    3, RoundingMode.HALF_EVEN
                );
            valeur.nb_sessions_24h = sessionsParBorne.get(borne.Id);
            valeur.nb_pannes_30j = pannesParBorne.get(borne.Id);
            valeur.jours_depuis_maintenance =
                reference.daysBetween(jourCalcul);
            valeur.nb_mesures_24h = a.nombre;

            resultat.add(valeur);
        }

        return resultat;
    }

    private static Datetime finHeureUtc(Datetime instant) {
        return Datetime.newInstanceGmt(
            instant.yearGmt(),
            instant.monthGmt(),
            instant.dayGmt(),
            instant.hourGmt(),
            0, 0
        );
    }

    private static Integer ageMois(Date debut, Date calcul) {
        Integer mois = (calcul.year() - debut.year()) * 12
            + calcul.month() - debut.month();

        if (calcul.day() < debut.day()) mois--;
        return mois;
    }

public static Set<String> identifierBornesExclues(
    List<Borne__c> bornesAttendues,
    List<Indicateurs> indicateursCalcules
) {
    Set<String> codesCalcules = new Set<String>();
    Set<String> codesExclus = new Set<String>();

    if (indicateursCalcules != null) {
        for (Indicateurs indicateur : indicateursCalcules) {
            if (indicateur != null
                && !String.isBlank(indicateur.code_borne)) {
                codesCalcules.add(indicateur.code_borne);
            }
        }
    }

    if (bornesAttendues != null) {
        for (Borne__c borne : bornesAttendues) {
            if (borne != null
                && !String.isBlank(borne.Code_Borne__c)
                && !codesCalcules.contains(borne.Code_Borne__c)) {
                codesExclus.add(borne.Code_Borne__c);
            }
        }
    }

    return codesExclus;
}

}
