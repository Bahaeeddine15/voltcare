/**
 * VC-96 (US-15) — Planification du score de risque à HH:05, chaque heure.
 *
 * HH:05 laisse 5 minutes aux mesures agrégées de l'heure écoulée (envoyées par
 * la passerelle à HH:00) pour arriver dans Salesforce.
 *
 * Un Scheduled Apex ne peut pas faire d'appel HTTP : il lance le Queueable,
 * qui fait l'appel à l'API IA.
 *
 * Planifier : scripts/apex/programmerScoreRisque.apex
 */
public with sharing class ScoreRisqueScheduler implements Schedulable {

    public static final String NOM_TACHE = 'VoltCare - Score de risque (HH:05)';
    public static final String CRON = '0 5 * * * ?';

    public void execute(SchedulableContext contexte) {
        System.enqueueJob(new ScoreRisqueQueueable());
    }

    /** Remplace la planification existante (relancer le script ne crée pas de doublon). */
    public static Id programmer() {
        for (CronTrigger tache : [
            SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :NOM_TACHE
        ]) {
            System.abortJob(tache.Id);
        }
        return System.schedule(NOM_TACHE, CRON, new ScoreRisqueScheduler());
    }
}
