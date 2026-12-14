/** Publie les événements internes de notification des tickets VoltCare. */
public without sharing class NotificationTicketHandler {
    private static final String PERMISSION_SET_TECHNICIEN = 'VoltCare_Technicien';
    private static final String TYPE_CREATION = 'CREATION';
    private static final String TYPE_QUALIFICATION = 'QUALIFICATION';
    private static final String TYPE_REAFFECTATION = 'REAFFECTATION';
    private static final String STATUS_A_QUALIFIER = 'À qualifier';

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
            if (dossier.Borne__c != null
                && ancien != null
                && dossier.OwnerId != ancien.OwnerId
                && dossier.OwnerId != null
                && dossier.OwnerId.getSObjectType() == User.SObjectType) {
                proprietairesCandidats.add(dossier.OwnerId);
            }
        }

        Set<Id> techniciens = new Set<Id>();
        if (!proprietairesCandidats.isEmpty()) {
            // Le trigger peut s'exécuter pour des utilisateurs sans accès aux objets de configuration.
            Set<Id> proprietairesActifs = new Set<Id>();
            for (User utilisateur : [
                SELECT Id
                FROM User
                WHERE Id IN :proprietairesCandidats
                AND IsActive = true
                WITH SYSTEM_MODE
            ]) {
                proprietairesActifs.add(utilisateur.Id);
            }

            List<PermissionSet> permissionSets = [
                SELECT Id
                FROM PermissionSet
                WHERE Name = :PERMISSION_SET_TECHNICIEN
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (!permissionSets.isEmpty() && !proprietairesActifs.isEmpty()) {
                for (PermissionSetAssignment attribution : [
                    SELECT AssigneeId
                    FROM PermissionSetAssignment
                    WHERE AssigneeId IN :proprietairesActifs
                    AND PermissionSetId = :permissionSets[0].Id
                    WITH SYSTEM_MODE
                ]) {
                    techniciens.add(attribution.AssigneeId);
                }
            }
        }

        List<Notification_Ticket__e> evenements = new List<Notification_Ticket__e>();
        for (Case dossier : casesCourants) {
            if (dossier.Borne__c == null) {
                continue;
            }

            Case ancien = anciennesValeurs == null ? null : anciennesValeurs.get(dossier.Id);
            if (ancien == null) {
                evenements.add(new Notification_Ticket__e(
                    Type_Notification__c = dossier.Status == STATUS_A_QUALIFIER
                        ? TYPE_QUALIFICATION
                        : TYPE_CREATION,
                    Case_Id__c = String.valueOf(dossier.Id)
                ));
            } else if (dossier.Status == STATUS_A_QUALIFIER
                && ancien.Status != STATUS_A_QUALIFIER) {
                evenements.add(new Notification_Ticket__e(
                    Type_Notification__c = TYPE_QUALIFICATION,
                    Case_Id__c = String.valueOf(dossier.Id)
                ));
            } else if (dossier.OwnerId != ancien.OwnerId
                && dossier.OwnerId != null
                && dossier.OwnerId.getSObjectType() == User.SObjectType
                && techniciens.contains(dossier.OwnerId)) {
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
     * Un échec de publication ne doit pas annuler le ticket :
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
                'Notification non publiée pour le ticket ' + evenements[i].Case_Id__c,
                String.join(messages, ' | '),
                null,
                TYPE_JOURNAL,
                null
            ));
        }
        JournalIntegration.enregistrer(journaux);
    }
}
