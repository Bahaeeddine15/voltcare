/**
 * Consomme les événements de tickets et envoie les alertes via le Named Credential Telegram.
 */
public without sharing class NotificationTelegram implements Queueable, Database.AllowsCallouts {
    private static final Integer EVENEMENTS_PAR_JOB = 40;
    private static final String TYPE_CREATION = 'CREATION';
    private static final String TYPE_QUALIFICATION = 'QUALIFICATION';
    private static final String TYPE_REAFFECTATION = 'REAFFECTATION';
    private static final String STATUS_A_QUALIFIER = 'À qualifier';
    private static final String PERMISSION_SET_TECHNICIEN = 'VoltCare_Technicien';
    private static final String PERMISSION_SET_RESPONSABLE = 'VoltCare_Responsable';
    private static final String TYPE_JOURNAL = 'TELEGRAM_SEND';

    /**
     * Les responsables sont lus dans l'org, même pendant un test : dès que l'un d'eux a un
     * chat Telegram, tout test qui crée un ticket tenterait un envoi réel (interdit).
     * Seul NotificationTelegramTest, qui simule Telegram, active l'envoi.
     */
    @TestVisible
    private static Boolean envoiSimuleEnTest = false;

    private List<String> idsTickets;
    private List<String> typesNotifications;
    private Integer indexDebut;

    public NotificationTelegram(List<Notification_Ticket__e> evenements) {
        idsTickets = new List<String>();
        typesNotifications = new List<String>();
        indexDebut = 0;

        if (evenements == null) {
            return;
        }
        for (Notification_Ticket__e evenement : evenements) {
            idsTickets.add(evenement.Case_Id__c);
            typesNotifications.add(evenement.Type_Notification__c);
        }
    }

    private NotificationTelegram(
        List<String> ids,
        List<String> types,
        Integer prochainIndex
    ) {
        idsTickets = ids;
        typesNotifications = types;
        indexDebut = prochainIndex;
    }

    public static void recevoir(List<Notification_Ticket__e> evenements) {
        if (evenements == null || evenements.isEmpty()) {
            return;
        }
        System.enqueueJob(new NotificationTelegram(evenements));
    }

    public void execute(QueueableContext contexte) {
        Integer indexFin = indexDebut + EVENEMENTS_PAR_JOB;
        if (indexFin > idsTickets.size()) {
            indexFin = idsTickets.size();
        }

        List<Integration_Log__c> journaux = new List<Integration_Log__c>();
        Set<Id> idsCases = new Set<Id>();
        Map<Integer, Id> idCaseParIndex = new Map<Integer, Id>();
        for (Integer i = indexDebut; i < indexFin; i++) {
            if (String.isBlank(idsTickets[i])) {
                ajouterJournal(
                    journaux,
                    'Événement Telegram sans identifiant de ticket.',
                    null,
                    null,
                    null
                );
                continue;
            }
            try {
                Id idCase = Id.valueOf(idsTickets[i]);
                if (idCase.getSObjectType() != Case.SObjectType) {
                    ajouterJournal(
                        journaux,
                        'Événement Telegram avec un identifiant qui ne correspond pas à un Case.',
                        null,
                        null,
                        null
                    );
                    continue;
                }
                idsCases.add(idCase);
                idCaseParIndex.put(i, idCase);
            } catch (StringException erreurId) {
                ajouterJournal(
                    journaux,
                    'Événement Telegram avec un identifiant de ticket invalide.',
                    null,
                    null,
                    null
                );
            }
        }

        Map<Id, Case> tickets = new Map<Id, Case>();
        if (!idsCases.isEmpty()) {
            tickets = new Map<Id, Case>([
                SELECT Id, CaseNumber, Status, Type, OwnerId,
                    Borne__r.Code_Borne__c,
                    Borne__r.Dernier_Code_Erreur__c,
                    Borne__r.Station__r.Technicien__c,
                    Code_Erreur__c, Type_Probleme_Client__c
                FROM Case
                WHERE Id IN :idsCases
                WITH SYSTEM_MODE
            ]);
        }

        Set<Id> utilisateursCandidats = new Set<Id>();
        for (Case ticket : tickets.values()) {
            if (ticket.OwnerId != null
                && ticket.OwnerId.getSObjectType() == User.SObjectType) {
                utilisateursCandidats.add(ticket.OwnerId);
            }
            if (ticket.Borne__r != null
                && ticket.Borne__r.Station__r != null
                && ticket.Borne__r.Station__r.Technicien__c != null) {
                utilisateursCandidats.add(ticket.Borne__r.Station__r.Technicien__c);
            }
        }

        Set<String> nomsPermissionSets = new Set<String>{
            PERMISSION_SET_TECHNICIEN,
            PERMISSION_SET_RESPONSABLE
        };
        Map<String, Id> idsPermissionSets = new Map<String, Id>();
        for (PermissionSet permissionSet : [
            SELECT Id, Name
            FROM PermissionSet
            WHERE Name IN :nomsPermissionSets
            WITH SYSTEM_MODE
        ]) {
            idsPermissionSets.put(permissionSet.Name, permissionSet.Id);
        }

        Set<Id> idsTechniciens = new Set<Id>();
        Id idPermissionTechnicien = idsPermissionSets.get(PERMISSION_SET_TECHNICIEN);
        if (idPermissionTechnicien != null && !utilisateursCandidats.isEmpty()) {
            for (PermissionSetAssignment attribution : [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE AssigneeId IN :utilisateursCandidats
                AND PermissionSetId = :idPermissionTechnicien
                WITH SYSTEM_MODE
            ]) {
                idsTechniciens.add(attribution.AssigneeId);
            }
        }

        Set<Id> idsResponsables = new Set<Id>();
        Id idPermissionResponsable = idsPermissionSets.get(PERMISSION_SET_RESPONSABLE);
        if (idPermissionResponsable != null) {
            for (PermissionSetAssignment attribution : [
                SELECT AssigneeId
                FROM PermissionSetAssignment
                WHERE PermissionSetId = :idPermissionResponsable
                WITH SYSTEM_MODE
            ]) {
                idsResponsables.add(attribution.AssigneeId);
            }
        }

        Set<Id> idsUtilisateurs = new Set<Id>();
        idsUtilisateurs.addAll(idsTechniciens);
        idsUtilisateurs.addAll(idsResponsables);
        Map<Id, User> utilisateurs = new Map<Id, User>();
        if (!idsUtilisateurs.isEmpty()) {
            utilisateurs = new Map<Id, User>([
                SELECT Id, Name, IsActive, Telegram_Chat_Id__c,
                    UserRoleId, UserRole.ParentRoleId
                FROM User
                WHERE Id IN :idsUtilisateurs
                AND IsActive = true
                WITH SYSTEM_MODE
            ]);
        }

        Map<Id, List<User>> responsablesParRole = new Map<Id, List<User>>();
        List<User> tousLesResponsables = new List<User>();
        for (Id idResponsable : idsResponsables) {
            User responsable = utilisateurs.get(idResponsable);
            if (responsable == null) {
                continue;
            }
            tousLesResponsables.add(responsable);
            if (responsable.UserRoleId != null) {
                if (!responsablesParRole.containsKey(responsable.UserRoleId)) {
                    responsablesParRole.put(responsable.UserRoleId, new List<User>());
                }
                responsablesParRole.get(responsable.UserRoleId).add(responsable);
            }
        }

        for (Integer i = indexDebut; i < indexFin; i++) {
            if (!idCaseParIndex.containsKey(i)) {
                continue;
            }

            Id idCase = idCaseParIndex.get(i);
            Case ticket = tickets.get(idCase);
            if (ticket == null) {
                ajouterJournal(
                    journaux,
                    'Ticket introuvable pour l’événement Telegram.',
                    null,
                    null,
                    null
                );
                continue;
            }

            String typeNotification = typesNotifications[i];
            if (typeNotification != TYPE_CREATION
                && typeNotification != TYPE_QUALIFICATION
                && typeNotification != TYPE_REAFFECTATION) {
                ajouterJournal(
                    journaux,
                    'Type de notification Telegram non reconnu pour le ticket ' + ticket.CaseNumber + '.',
                    obtenirCodeBorne(ticket),
                    null,
                    null
                );
                continue;
            }

            Boolean qualification = typeNotification == TYPE_QUALIFICATION
                || ticket.Status == STATUS_A_QUALIFIER;
            Id idTechnicien = obtenirIdTechnicien(
                ticket,
                typeNotification,
                idsTechniciens
            );
            User technicienContexte;
            if (idTechnicien != null && idsTechniciens.contains(idTechnicien)) {
                technicienContexte = utilisateurs.get(idTechnicien);
            }
            User technicien = qualification ? null : technicienContexte;

            List<User> responsables = obtenirResponsables(
                technicienContexte,
                ticket,
                responsablesParRole,
                tousLesResponsables
            );
            if (responsables.isEmpty()) {
                ajouterJournal(
                    journaux,
                    'Aucun responsable actif configuré pour le ticket ' + ticket.CaseNumber + '.',
                    obtenirCodeBorne(ticket),
                    null,
                    null
                );
            }

            String message = construireMessage(ticket, typeNotification, technicien, qualification);
            Set<Id> idsDestinataires = new Set<Id>();
            for (User responsable : responsables) {
                idsDestinataires.add(responsable.Id);
            }
            if (!qualification && technicien != null) {
                idsDestinataires.add(technicien.Id);
            } else if (!qualification) {
                ajouterJournal(
                    journaux,
                    'Aucun technicien actif configuré pour le ticket ' + ticket.CaseNumber + '.',
                    obtenirCodeBorne(ticket),
                    null,
                    null
                );
            }

            for (Id idDestinataire : idsDestinataires) {
                User destinataire = utilisateurs.get(idDestinataire);
                if (destinataire == null || String.isBlank(destinataire.Telegram_Chat_Id__c)) {
                    ajouterJournal(
                        journaux,
                        'Chat Telegram manquant pour un destinataire du ticket ' + ticket.CaseNumber + '.',
                        obtenirCodeBorne(ticket),
                        null,
                        null
                    );
                    continue;
                }
                envoyer(destinataire, message, ticket, journaux);
            }
        }

        JournalIntegration.enregistrer(journaux);
        if (indexFin < idsTickets.size()) {
            System.enqueueJob(new NotificationTelegram(idsTickets, typesNotifications, indexFin));
        }
    }

    private static Id obtenirIdTechnicien(
        Case ticket,
        String typeNotification,
        Set<Id> idsTechniciens
    ) {
        if (typeNotification == TYPE_REAFFECTATION) {
            return ticket.OwnerId != null
                && idsTechniciens.contains(ticket.OwnerId)
                && ticket.OwnerId.getSObjectType() == User.SObjectType
                ? ticket.OwnerId
                : null;
        }
        if (ticket.OwnerId != null
            && ticket.OwnerId.getSObjectType() == User.SObjectType
            && idsTechniciens.contains(ticket.OwnerId)) {
            return ticket.OwnerId;
        }
        return ticket.Borne__r != null && ticket.Borne__r.Station__r != null
            ? ticket.Borne__r.Station__r.Technicien__c
            : null;
    }

    private static List<User> obtenirResponsables(
        User technicien,
        Case ticket,
        Map<Id, List<User>> responsablesParRole,
        List<User> tousLesResponsables
    ) {
        Id roleResponsable = technicien == null || technicien.UserRole == null
            ? null
            : technicien.UserRole.ParentRoleId;

        if (roleResponsable == null
            && ticket.OwnerId != null
            && ticket.OwnerId.getSObjectType() == User.SObjectType) {
            User proprietaire = [
                SELECT UserRole.ParentRoleId
                FROM User
                WHERE Id = :ticket.OwnerId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            roleResponsable = proprietaire.UserRole == null
                ? null
                : proprietaire.UserRole.ParentRoleId;
        }

        if (roleResponsable != null && responsablesParRole.containsKey(roleResponsable)) {
            return responsablesParRole.get(roleResponsable);
        }
        return tousLesResponsables;
    }

    private static String construireMessage(
        Case ticket,
        String typeNotification,
        User technicien,
        Boolean qualification
    ) {
        String codeBorne = obtenirCodeBorne(ticket);
        String cause = ticket.Code_Erreur__c;
        if (String.isBlank(cause)) {
            cause = ticket.Type_Probleme_Client__c;
        }
        if (String.isBlank(cause)
            && ticket.Borne__r != null
            && ticket.Borne__r.Dernier_Code_Erreur__c != 'NoError') {
            cause = ticket.Borne__r.Dernier_Code_Erreur__c;
        }
        if (String.isBlank(cause)) {
            cause = 'Non précisée';
        }

        String prefixe = qualification
            ? 'Ticket à qualifier'
            : typeNotification == TYPE_REAFFECTATION
                ? 'Ticket réaffecté'
                : 'Nouveau ticket';
        String message = prefixe + ' ' + ticket.CaseNumber
            + ' — ' + codeBorne + ' — ' + cause;
        if (!qualification && technicien != null) {
            message += ' — Technicien : ' + technicien.Name;
        }
        return message;
    }

    private static String obtenirCodeBorne(Case ticket) {
        return ticket.Borne__r == null || String.isBlank(ticket.Borne__r.Code_Borne__c)
            ? 'Borne inconnue'
            : ticket.Borne__r.Code_Borne__c;
    }

    private static void envoyer(
        User destinataire,
        String message,
        Case ticket,
        List<Integration_Log__c> journaux
    ) {
        if (Test.isRunningTest() && !envoiSimuleEnTest) {
            return;
        }

        HttpRequest requete = new HttpRequest();
        requete.setEndpoint('callout:Telegram_Legacy/sendMessage');
        requete.setMethod('POST');
        requete.setHeader('Content-Type', 'application/json; charset=UTF-8');
        requete.setTimeout(10000);
        requete.setBody(JSON.serialize(new Map<String, Object>{
            'chat_id' => destinataire.Telegram_Chat_Id__c,
            'text' => message
        }));

        HttpResponse reponse;
        try {
            reponse = new Http().send(requete);
        } catch (CalloutException erreur) {
            ajouterJournal(
                journaux,
                'Échec de l’appel Telegram pour le ticket ' + ticket.CaseNumber + '.',
                erreur.getTypeName(),
                obtenirCodeBorne(ticket),
                null
            );
            return;
        }

        if (reponse.getStatusCode() < 200 || reponse.getStatusCode() >= 300) {
            ajouterJournal(
                journaux,
                'Telegram a répondu HTTP ' + reponse.getStatusCode()
                    + ' pour le ticket ' + ticket.CaseNumber + '.',
                reponse.getBody(),
                obtenirCodeBorne(ticket),
                reponse.getStatusCode()
            );
            return;
        }

        Map<String, Object> resultat;
        try {
            resultat = (Map<String, Object>) JSON.deserializeUntyped(reponse.getBody());
        } catch (JSONException erreurJson) {
            ajouterJournal(
                journaux,
                'Réponse Telegram illisible pour le ticket ' + ticket.CaseNumber + '.',
                reponse.getBody(),
                obtenirCodeBorne(ticket),
                reponse.getStatusCode()
            );
            return;
        }

        if (resultat == null || String.valueOf(resultat.get('ok')) != 'true') {
            ajouterJournal(
                journaux,
                'Telegram a refusé le message du ticket ' + ticket.CaseNumber + '.',
                reponse.getBody(),
                obtenirCodeBorne(ticket),
                reponse.getStatusCode()
            );
        }
    }

    private static void ajouterJournal(
        List<Integration_Log__c> journaux,
        String message,
        String contenu,
        String codeBorne,
        Integer codeHttp
    ) {
        journaux.add(JournalIntegration.creer(
            'TELEGRAM',
            'ERREUR',
            message,
            contenu,
            codeBorne,
            TYPE_JOURNAL,
            codeHttp
        ));
    }
}
