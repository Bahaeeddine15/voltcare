// VC-96 — Lance le calcul du score de risque tout de suite (test, démo),
// sans attendre HH:05. Même traitement que la tâche planifiée.
//
//   sf apex run --file scripts/apex/lancerScoreRisque.apex --target-org voltcare-demo
//
// Résultat après quelques secondes : scores sur les bornes, et une ligne
// Integration_Log__c (source API_IA, type SCORE_RISQUE) qui résume l'exécution.

Id job = System.enqueueJob(new ScoreRisqueQueueable());
System.debug(LoggingLevel.ERROR, 'Calcul du score lancé (job ' + job + ').');
