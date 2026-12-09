// VC-96 — Historique de mesures horaires pour la démo (données fictives).
//
// Pourquoi : une borne n'a un score que si elle a des mesures sur les 24 dernières
// heures, dont le compteur d'énergie à t-24 h et à t (contrat API IA §5.1, VC-95).
// Sans ce script, il faudrait laisser tourner le simulateur 25 heures avant la démo.
//
// Ce que fait le script, pour chaque borne :
//   - garde toutes les mesures réelles déjà envoyées par la passerelle ;
//   - complète seulement les heures sans mesure réelle sur les 24 dernières heures
//     (aucune heure en double : sinon nb_mesures_24h > 24 et l'API refuse l'appel) ;
//   - aligne le compteur d'énergie sur la dernière mesure réelle, pour que les
//     prochaines mesures de la passerelle restent cohérentes. Les lignes « demo- »
//     d'un passage précédent sont recalculées, et supprimées si une vraie mesure
//     couvre la même heure : relancer le script après la 1re mesure réelle
//     suffit à tout réaligner ;
//   - donne un profil à certaines bornes pour que la démo montre les 3 niveaux
//     (valeurs vérifiées avec le modèle rf-2026-12-05) :
//       Élevé (≈ 85) : MRK-001, RBT-003   Moyen (≈ 55) : CAS-001, MRK-004   les autres : Faible.
//     Le modèle a appris que le risque est maximal juste AVANT la panne thermique (65 °C) :
//     maximum entre 63 et 65 °C, moyenne ≥ 53 °C. Au-delà de 65 °C, la borne est déjà en panne.
//
// Attention : l'indicateur qui pèse le plus est temperature_max_1h (la DERNIÈRE heure). Si la
// passerelle tourne, la dernière heure est une vraie mesure du simulateur (température normale)
// et le score de ces bornes redescend (≈ 25). Ces profils servent quand la dernière heure vient
// de ce script (simulateur arrêté, répétition de la démo).
//
// Quand : APRÈS avoir lancé le simulateur et la passerelle et attendu la première
// mesure agrégée (HH:00). Relançable sans risque (upsert sur Message_Id__c).
//
//   sf apex run --file scripts/apex/historique-mesures-demo.apex --target-org voltcare-demo
//
// Les lignes créées ont un Message_Id__c qui commence par « demo- ».
// Les supprimer :  DELETE [SELECT Id FROM Mesure_Borne__c WHERE Message_Id__c LIKE 'demo-%'];

Datetime maintenant = System.now();
Datetime fin = Datetime.newInstanceGmt(
    maintenant.yearGmt(), maintenant.monthGmt(), maintenant.dayGmt(),
    maintenant.hourGmt(), 0, 0
);
Datetime debut = fin.addHours(-24);
Datetime debutAncres = debut.addDays(-6);

List<Borne__c> bornes = [
    SELECT Id, Code_Borne__c
    FROM Borne__c
    WHERE Code_Borne__c != null
    ORDER BY Code_Borne__c
];
Set<Id> ids = new Map<Id, Borne__c>(bornes).keySet();

// Heures couvertes par une mesure RÉELLE (passerelle), par borne.
Map<Id, Set<Long>> reelles = new Map<Id, Set<Long>>();
// Lignes « demo- » déjà créées par un passage précédent : Id par borne et par heure.
Map<Id, Map<Long, Id>> demos = new Map<Id, Map<Long, Id>>();
// Dernière mesure réelle (7 derniers jours) : ancre du compteur d'énergie.
Map<Id, Mesure_Borne__c> ancres = new Map<Id, Mesure_Borne__c>();

for (Mesure_Borne__c m : [
    SELECT Id, Borne__c, Periode_Fin__c, Energie_Wh__c, Message_Id__c
    FROM Mesure_Borne__c
    WHERE Borne__c IN :ids
      AND Periode_Fin__c >= :debutAncres
      AND Periode_Fin__c <= :fin
    ORDER BY Periode_Fin__c DESC
]) {
    Boolean reelle = m.Message_Id__c == null || !m.Message_Id__c.startsWith('demo-');
    Long heure = m.Periode_Fin__c.getTime();
    if (reelle) {
        if (!ancres.containsKey(m.Borne__c)) {
            ancres.put(m.Borne__c, m);
        }
        if (m.Periode_Fin__c >= debut) {
            if (!reelles.containsKey(m.Borne__c)) {
                reelles.put(m.Borne__c, new Set<Long>());
            }
            reelles.get(m.Borne__c).add(heure);
        }
    } else {
        if (!demos.containsKey(m.Borne__c)) {
            demos.put(m.Borne__c, new Map<Long, Id>());
        }
        demos.get(m.Borne__c).put(heure, m.Id);
    }
}

// Profils de démo (code borne -> profil). Les bornes absentes ont un profil normal.
Map<String, String> profils = new Map<String, String>{
    'MRK-001' => 'eleve', 'RBT-003' => 'eleve',
    'CAS-001' => 'moyen', 'MRK-004' => 'moyen'
};

List<Mesure_Borne__c> nouvelles = new List<Mesure_Borne__c>();
List<Mesure_Borne__c> doublons = new List<Mesure_Borne__c>();
Integer sansAncre = 0;

for (Integer i = 0; i < bornes.size(); i++) {
    Borne__c borne = bornes[i];
    String profil = profils.containsKey(borne.Code_Borne__c) ? profils.get(borne.Code_Borne__c) : 'normal';
    Decimal parHeureWh = 2500 + Math.mod(i, 4) * 600; // énergie délivrée par heure

    Mesure_Borne__c ancre = ancres.get(borne.Id);
    Decimal compteurAncre = ancre == null ? 500000 : ancre.Energie_Wh__c;
    Datetime dateAncre = ancre == null ? fin : ancre.Periode_Fin__c;
    if (ancre == null) {
        sansAncre++;
    }

    Set<Long> dejaLa = reelles.containsKey(borne.Id) ? reelles.get(borne.Id) : new Set<Long>();
    Map<Long, Id> demosBorne = demos.containsKey(borne.Id) ? demos.get(borne.Id) : new Map<Long, Id>();

    for (Integer h = 0; h <= 24; h++) {
        Datetime periode = debut.addHours(h);
        if (dejaLa.contains(periode.getTime())) {
            // Heure couverte par une vraie mesure : supprimer une ligne demo- de la même heure.
            if (demosBorne.containsKey(periode.getTime())) {
                doublons.add(new Mesure_Borne__c(Id = demosBorne.get(periode.getTime())));
            }
            continue;
        }
        // Sinon : ligne demo- créée ou RECALCULÉE (alignée sur l'ancre actuelle).

        // Compteur linéaire autour de l'ancre : croissant dans le temps, jamais négatif.
        Decimal heuresDepuisAncre = (periode.getTime() - dateAncre.getTime()) / 3600000.0;
        Decimal compteur = Math.max(0.0, compteurAncre + heuresDepuisAncre * parHeureWh).round();

        Integer bruit = Math.mod(i * 7 + h * 13, 10);            // 0..9, déterministe
        Decimal tempMoy;
        Decimal tempMax;
        Decimal tension;
        if (profil == 'eleve') {
            // Juste sous le seuil de panne thermique : moyenne ≈ 56 °C, max 64,0–64,7 °C, tension basse.
            tempMoy = 55 + bruit * 0.3;
            tempMax = 64.0 + bruit * 0.08;
            tension = 214 + Math.mod(h * 7 + i, 9);
        } else if (profil == 'moyen') {
            // Échauffement modéré : moyenne ≈ 54 °C, max 63,0–63,3 °C.
            tempMoy = 53 + bruit * 0.2;
            tempMax = 63.0 + bruit * 0.03;
            tension = 221 + Math.mod(h * 7 + i, 5);
        } else {
            tempMoy = 33 + bruit * 0.8;
            tempMax = tempMoy + 6 + bruit * 0.3;
            tension = 229.5 + bruit * 0.15;
        }

        nouvelles.add(new Mesure_Borne__c(
            Borne__c = borne.Id,
            Message_Id__c = 'demo-' + borne.Code_Borne__c + '-' + (periode.getTime() / 1000),
            Periode_Debut__c = periode.addHours(-1),
            Periode_Fin__c = periode,
            Nb_Mesures__c = 120,
            Energie_Wh__c = compteur,
            Puissance_Moy_W__c = parHeureWh,
            Temperature_Moy_C__c = tempMoy.setScale(1),
            Temperature_Max_C__c = Math.min(tempMax, 95.0).setScale(1),
            Tension_Moy_V__c = tension.setScale(1)
        ));
    }
}

if (!doublons.isEmpty()) {
    delete doublons;
}
List<Database.UpsertResult> resultats = Database.upsert(nouvelles, Mesure_Borne__c.Fields.Message_Id__c, false);
Integer erreurs = 0;
for (Integer i = 0; i < resultats.size(); i++) {
    if (!resultats[i].isSuccess()) {
        erreurs++;
        System.debug(LoggingLevel.ERROR, nouvelles[i].Message_Id__c + ' : ' + resultats[i].getErrors()[0].getMessage());
    }
}

System.debug(LoggingLevel.ERROR, bornes.size() + ' bornes, ' + (nouvelles.size() - erreurs)
    + ' mesures horaires fictives créées ou recalculées, ' + doublons.size()
    + ' doublon(s) supprimé(s), ' + erreurs + ' erreur(s).');
if (sansAncre > 0) {
    System.debug(LoggingLevel.ERROR, sansAncre + ' borne(s) sans aucune mesure réelle : lancez le simulateur et la '
        + 'passerelle, attendez la mesure de HH:00, puis relancez ce script : les compteurs fictifs seront '
        + 'réalignés sur le vrai compteur (sinon énergie sur 24 h aberrante pendant une journée).');
}
