/**
 * Publication des notifications de réaffectation Case (VC-98).
 */
public without sharing class NotificationTicketHandler {
    private static final String PERMISSION_SET_TECHNICIEN = 'VoltCare_Technicien';
    private static final String TYPE_REAFFECTATION = 'REAFFECTATION';

    @TestVisible
    private static List<Notification_Ticket__e> evenementsPubliesPourTest =
        new List<Notification_Ticket__e>();

    private class PublicationException extends Exception {}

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

        List<PermissionSet> permissionSets = [
            SELECT Id
            FROM PermissionSet
            WHERE Name = :PERMISSION_SET_TECHNICIEN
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
        List<String> erreurs = new List<String>();
        for (Integer i = 0; i < resultats.size(); i++) {
            if (!resultats[i].isSuccess()) {
                for (Database.Error erreur : resultats[i].getErrors()) {
                    erreurs.add(evenements[i].Case_Id__c + ': ' + erreur.getMessage());
                }
            }
        }
        if (!erreurs.isEmpty()) {
            throw new PublicationException(String.join(erreurs, ' | '));
        }

        if (Test.isRunningTest()) {
            evenementsPubliesPourTest.addAll(evenements);
        }
    }
}
