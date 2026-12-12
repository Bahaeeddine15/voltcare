
public with sharing class QualificationSignalementService {

    private static void verifierPermission() {
        if (!FeatureManagement.checkPermission('Qualifier_Signalements')) {
            throw new AuraHandledException(
                'Action réservée aux responsables autorisés.'
            );
        }
    }


    @AuraEnabled
    public static void confirmer(Id caseId) {
        verifierPermission();
        if (caseId == null) {
            throw new AuraHandledException('Ticket obligatoire.');
        }

        List<Case> tickets = [
            SELECT Id, Type, Status, Borne__c,
                   Borne__r.Station__r.Technicien__c
            FROM Case
            WHERE Id = :caseId
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        if (tickets.isEmpty()) {
            throw new AuraHandledException('Ticket introuvable.');
        }

        Case ticket = tickets[0];

        if (ticket.Type != 'Signalement' ||
            ticket.Status != 'À qualifier') {
            throw new AuraHandledException(
                'Ce ticket ne peut pas être confirmé.'
            );
        }

        if (ticket.Borne__c == null ||
            ticket.Borne__r.Station__r == null ||
            ticket.Borne__r.Station__r.Technicien__c == null) {
            throw new AuraHandledException(
                'Aucun technicien associé à la station.'
            );
        }

        Case ticketModifie = new Case(
            Id = ticket.Id,
            Status = 'Nouveau'
        );
        update as user ticketModifie;
    }

    @AuraEnabled
    public static void rejeter(Id caseId) {
        verifierPermission();

        if (caseId == null) {
            throw new AuraHandledException('Ticket obligatoire.');
        }

        List<Case> tickets = [
            SELECT Id, Type, Status, ContactId
            FROM Case
            WHERE Id = :caseId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];

        if (tickets.isEmpty()) {
            throw new AuraHandledException('Ticket introuvable.');
        }

        Case ticket = tickets[0];

        if (ticket.Type != 'Signalement' ||
            ticket.Status != 'À qualifier') {
            throw new AuraHandledException(
                'Ce signalement ne peut pas être rejeté.'
            );
        }

        if (ticket.ContactId == null) {
            throw new AuraHandledException(
                'Aucun client associé au signalement.'
            );
        }

        Contact client = [
            SELECT Id, Nb_Signalements_Non_Fondes__c
            FROM Contact
            WHERE Id = :ticket.ContactId
            WITH SYSTEM_MODE
            LIMIT 1
            FOR UPDATE
        ];

        Decimal compteur =
            client.Nb_Signalements_Non_Fondes__c == null
            ? 0
            : client.Nb_Signalements_Non_Fondes__c;

        Case ticketModifie = new Case(
            Id = ticket.Id,
            Status = 'Clôturé',
            Resolution__c = 'Non reproduit'
        );
        update as user ticketModifie;

        client.Nb_Signalements_Non_Fondes__c = compteur + 1;
        update as system client;
    }

}
