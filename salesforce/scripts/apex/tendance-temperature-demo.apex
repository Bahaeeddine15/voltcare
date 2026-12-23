// VC-56 — Tendance de température « en hausse » pour la démo du résumé IA (données fictives).
//
// historique-mesures-demo.apex remplit les 24 dernières heures. Le résumé IA les compare aux
// heures d'avant : ce script ajoute 24 heures plus fraîches AVANT, pour MRK-001 et RBT-003
// (profil « chaud »). La borne semble donc s'être mise à chauffer depuis hier.
//
// Lancer APRÈS historique-mesures-demo.apex. Relançable sans risque (upsert sur Message_Id__c).
//
//   sf apex run --file scripts/apex/tendance-temperature-demo.apex --target-org voltcare-demo
//
// N'influence pas le score de risque, calculé sur les 24 dernières heures seulement.
// Lignes « demo- », supprimables comme celles de historique-mesures-demo.apex.

Datetime maintenant = System.now();
Datetime debut = Datetime.newInstanceGmt(
    maintenant.yearGmt(), maintenant.monthGmt(), maintenant.dayGmt(), maintenant.hourGmt(), 0, 0
).addHours(-24);

List<Mesure_Borne__c> nouvelles = new List<Mesure_Borne__c>();
for (Borne__c borne : [
    SELECT Id, Code_Borne__c,
           (SELECT Energie_Wh__c FROM Mesures_Borne__r WHERE Periode_Fin__c = :debut LIMIT 1)
    FROM Borne__c
    WHERE Code_Borne__c IN ('MRK-001', 'RBT-003')
]) {
    if (borne.Mesures_Borne__r.isEmpty()) {
        System.debug(LoggingLevel.ERROR, borne.Code_Borne__c
            + ' : lancer d\'abord historique-mesures-demo.apex.');
        continue;
    }
    Decimal compteur = borne.Mesures_Borne__r[0].Energie_Wh__c;
    for (Integer h = 1; h <= 24; h++) {
        Datetime periode = debut.addHours(-h);
        Decimal moyenne = 38 + Math.mod(h * 13, 10) * 0.3;
        nouvelles.add(new Mesure_Borne__c(
            Borne__c = borne.Id,
            Message_Id__c = 'demo-' + borne.Code_Borne__c + '-' + (periode.getTime() / 1000),
            Periode_Debut__c = periode.addHours(-1),
            Periode_Fin__c = periode,
            Nb_Mesures__c = 120,
            Energie_Wh__c = Math.max(0.0, compteur - h * 2500).round(),
            Puissance_Moy_W__c = 2500,
            Temperature_Moy_C__c = moyenne.setScale(1),
            Temperature_Max_C__c = (moyenne + 6).setScale(1),
            Tension_Moy_V__c = 230
        ));
    }
}
upsert nouvelles Message_Id__c;
System.debug(LoggingLevel.ERROR, nouvelles.size() + ' mesures fictives plus fraîches ajoutées.');
