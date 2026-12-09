// VC-96 — Planifie le score de risque toutes les heures à HH:05.
//
// Prérequis (voir docs/ia/VC-96(VC-43)_bahae_score_risque_horaire.md) :
//   1. métadonnées déployées (Named Credential VoltCare_IA, classes ScoreRisque*) ;
//   2. clé ApiKey saisie dans l'org (External Credential VoltCare_IA > principal Appel_IA) ;
//   3. permission set VoltCare_Integrations attribué à l'utilisateur qui lance ce script :
//        sf org assign permset --name VoltCare_Integrations --target-org voltcare-demo
//      (la tâche planifiée s'exécute avec cet utilisateur : sans cet accès, l'appel échoue).
//
// Lancer (depuis salesforce\) :
//   sf apex run --file scripts/apex/programmerScoreRisque.apex --target-org voltcare-demo
//
// Relancer le script remplace la planification existante (pas de doublon).

Id tache = ScoreRisqueScheduler.programmer();
CronTrigger planifiee = [SELECT NextFireTime FROM CronTrigger WHERE Id = :tache];
System.debug(LoggingLevel.ERROR, 'Score de risque planifié à HH:05. Prochaine exécution : ' + planifiee.NextFireTime);
