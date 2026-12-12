/**
 * Publication des notifications de réaffectation Case (VC-98).
 */
public without sharing class NotificationTicketHandler {
    private static final String PERMISSION_SET_TECHNICIEN = 'VoltCare_Technicien';
    private static final String TYPE_REAFFECTATION = 'REAFFECTATION';

    @TestVisible
    private static List<Notification_Ticket__e> evenementsPubliesPourTest =
        new List<Notification_Ticket__e>();

    /** Échecs de publication journalisés (Integration_Log__c) au lieu de bloquer la réaffectation. */
    @TestVisible
    private static final String TYPE_JOURNAL = 'NOTIFICATION_TICKET';

    public static void traiter(List<Case> casesCourants, Map<Id, Case> anciennesValeurs) {
        if (casesCourants == null || casesCourants.isEmpty()) {
            return;
        }

        Set<Id> proprietairesCandidats = new Set<Id>();
        for (Case dossier : casesCourants) {
            Case ancien = anciennesValeurs == null ? null : anciennesValeurs.get(dossier.Id);
            if (ancien != null
                && dossier.OwnerId != ancien.OwnerId
                && dossier.OwnerId != null
                && dossier.OwnerId.getSObjectType() == User.SObjectType) {
                proprietairesCandidats.add(dossier.OwnerId);
            }
        }
        if (proprietairesCandidats.isEmpty()) {
            return;
        }

        // Requêtes en mode système : le trigger s'exécute aussi pour des utilisateurs sans
        // « Afficher la configuration » (ex. un responsable qui confirme un signalement, VC-105),
        // qui n'ont pas accès aux objets PermissionSet / PermissionSetAssignment.
        List<PermissionSet> permissionSets = [
            SELECT Id
            FROM PermissionSet
            WHERE Name = :PERMISSION_SET_TECHNICIEN
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (permissionSets.isEmpty()) {
            return;
        }

        Set<Id> utilisateursActifs = new Set<Id>();
        for (User utilisateur : [
            SELECT Id
            FROM User
            WHERE Id IN :proprietairesCandidats
            AND IsActive = true
            WITH SYSTEM_MODE
        ]) {
            utilisateursActifs.add(utilisateur.Id);
        }
        if (utilisateursActifs.isEmpty()) {
            return;
        }

        Set<Id> techniciens = new Set<Id>();
        for (PermissionSetAssignment attribution : [
            SELECT AssigneeId
            FROM PermissionSetAssignment
            WHERE AssigneeId IN :utilisateursActifs
            AND PermissionSetId = :permissionSets[0].Id
            WITH SYSTEM_MODE
        ]) {
            techniciens.add(attribution.AssigneeId);
        }
        if (techniciens.isEmpty()) {
            return;
        }

        List<Notification_Ticket__e> evenements = new List<Notification_Ticket__e>();
        for (Case dossier : casesCourants) {
            if (!techniciens.contains(dossier.OwnerId)) {
                continue;
            }

            Case ancien = anciennesValeurs == null ? null : anciennesValeurs.get(dossier.Id);
            if (ancien != null && dossier.OwnerId != ancien.OwnerId) {
                evenements.add(new Notification_Ticket__e(
                    Type_Notification__c = TYPE_REAFFECTATION,
                    Case_Id__c = String.valueOf(dossier.Id)
                ));
            }
        }
        if (evenements.isEmpty()) {
            return;
        }

        List<Database.SaveResult> resultats = EventBus.publish(evenements);
        journaliserEchecs(evenements, resultats);

        if (Test.isRunningTest()) {
            evenementsPubliesPourTest.addAll(evenements);
        }
    }

    /**
     * Un échec de publication ne doit pas annuler la réaffectation du ticket :
     * il est tracé dans le journal des intégrations (source TELEGRAM, niveau ERREUR).
     */
    @TestVisible
    private static void journaliserEchecs(
        List<Notification_Ticket__e> evenements,
        List<Database.SaveResult> resultats
    ) {
        List<Integration_Log__c> journaux = new List<Integration_Log__c>();
        for (Integer i = 0; i < resultats.size(); i++) {
            if (resultats[i].isSuccess()) {
                continue;
            }
            List<String> messages = new List<String>();
            for (Database.Error erreur : resultats[i].getErrors()) {
                messages.add(erreur.getMessage());
            }
            journaux.add(JournalIntegration.creer(
                'TELEGRAM',
                'ERREUR',
                'Notification de réaffectation non publiée pour le ticket ' + evenements[i].Case_Id__c,
                String.join(messages, ' | '),
                null,
                TYPE_JOURNAL,
                null
            ));
        }
        JournalIntegration.enregistrer(journaux);
    }
}
