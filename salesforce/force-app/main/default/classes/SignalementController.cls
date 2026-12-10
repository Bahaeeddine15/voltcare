public with sharing class SignalementController {

    private static final String TYPE_CASE = 'Signalement';
    private static final String ORIGINE = 'Portail client';
    private static final String STATUT_NOUVEAU = 'Nouveau';
    private static final String STATUT_QUALIFICATION = 'À qualifier';
    private static final String QUEUE_QUALIFICATION = 'Qualification_des_signalements';
    private static final String PREFIXE_COMMENTAIRE = 'Signalement client : ';

    private static final Integer LIMITE_SIGNALEMENTS = 3;
    private static final Integer DUREE_HEURES = 24;
    private static final Integer TAILLE_MAX_PHOTO = 5 * 1024 * 1024;

    public static final String MESSAGE_SUCCES =
        'Votre signalement a bien été enregistré. Vous pouvez suivre son traitement depuis votre espace client.';

    public class BorneOption {
        @AuraEnabled public Id value;
        @AuraEnabled public String label;

        public BorneOption(Id borneId, String borneLabel) {
            value = borneId;
            label = borneLabel;
        }
    }

    public class Resultat {
        @AuraEnabled public Id caseId;
        @AuraEnabled public Boolean ticketExistant;
        @AuraEnabled public String message;

        public Resultat(Id idCase, Boolean existant) {
            caseId = idCase;
            ticketExistant = existant;
            message = MESSAGE_SUCCES;
        }
    }

    // Récupération des bornes disponibles.
    @AuraEnabled(cacheable=true)
    public static List<BorneOption> getBornes() {
        Id contactId = contactConnecte();

        if (contactId == null) {
            throw erreur(
                'Cette fonctionnalité est réservée aux clients connectés.'
            );
        }

        return new Service().getBornes();
    }

    // Soumission d'un signalement.
    @AuraEnabled
    public static Resultat soumettre(
        Id borneId,
        String typeProbleme,
        String description,
        Boolean notifier
    ) {
        Id contactId = contactConnecte();

        if (contactId == null) {
            throw erreur(
                'Cette fonctionnalité est réservée aux clients connectés.'
            );
        }

        return new Service().soumettre(
            borneId,
            typeProbleme,
            description,
            notifier == true,
            contactId,
            UserInfo.getUserId()
        );
    }

    // Ajout sécurisé d'une photo au ticket.
    @AuraEnabled
    public static void ajouterPhoto(
        Id caseId,
        String fileName,
        String base64Data
    ) {
        Id contactId = contactConnecte();

        if (contactId == null) {
            throw erreur(
                'Cette fonctionnalité est réservée aux clients connectés.'
            );
        }

        new Service().ajouterPhoto(
            caseId,
            fileName,
            base64Data,
            contactId
        );
    }

    // Le Contact est toujours récupéré côté serveur.
    private static Id contactConnecte() {
        User utilisateur = [
            SELECT ContactId
            FROM User
            WHERE Id = :UserInfo.getUserId()
            LIMIT 1
        ];

        return utilisateur.ContactId;
    }

    private static AuraHandledException erreur(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /*
     * Les opérations système sont isolées dans cette classe.
     * Le Contact est toujours obtenu côté serveur.
     * Aucun ContactId transmis par le navigateur n'est accepté.
     * Toutes les requêtes et DML sont explicitement en mode système.
     */
    private without sharing class Service {

        public List<BorneOption> getBornes() {
            List<BorneOption> options = new List<BorneOption>();

            for (Borne__c borne : [
                SELECT Id, Name, Code_Borne__c
                FROM Borne__c
                WITH SYSTEM_MODE
                ORDER BY Name
            ]) {
                String libelle = String.isBlank(borne.Code_Borne__c)
                    ? borne.Name
                    : borne.Code_Borne__c;

                options.add(new BorneOption(borne.Id, libelle));
            }

            return options;
        }

        public Resultat soumettre(
            Id borneId,
            String typeProbleme,
            String description,
            Boolean notifier,
            Id contactId,
            Id userId
        ) {
            validerEntree(borneId, typeProbleme, description);

            // Verrouillage du Contact pour éviter les soumissions simultanées.
            Contact client = [
                SELECT Id, Nb_Signalements_Non_Fondes__c,
                    Client_A_Verifier__c
                FROM Contact
                WHERE Id = :contactId
                WITH SYSTEM_MODE
                LIMIT 1
                FOR UPDATE
            ];

            Borne__c borne = [
                SELECT Id, Name, Joignable__c, Dernier_Code_Erreur__c,
                       Date_Dernier_Statut__c, Niveau_Risque__c
                FROM Borne__c
                WHERE Id = :borneId
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            Datetime depuis = Datetime.now().addHours(-DUREE_HEURES);

            // Anti-abus : maximum trois signalements sur 24 heures.
            Integer nombreCases = [
                SELECT COUNT()
                FROM Case
                WHERE ContactId = :contactId
                AND Type = :TYPE_CASE
                AND CreatedDate >= :depuis
                WITH SYSTEM_MODE
            ];

            Integer nombreCommentaires = compterCommentaires(
                userId,
                depuis
            );

            if (nombreCases + nombreCommentaires >= LIMITE_SIGNALEMENTS) {
                throw erreur(
                    'Vous avez atteint la limite de trois signalements sur 24 heures. Réessayez ultérieurement.'
                );
            }

            // Un seul signalement ouvert par client et par borne.
            List<Case> signalementsExistants = [
                SELECT Id
                FROM Case
                WHERE ContactId = :contactId
                AND Borne__c = :borneId
                AND Type = :TYPE_CASE
                AND IsClosed = false
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (!signalementsExistants.isEmpty()) {
                throw erreur(
                    'Vous avez déjà un signalement en cours pour cette borne.'
                );
            }

            // Si un ticket est déjà ouvert sur la borne,
            // le signalement est ajouté sous forme de commentaire.
            List<Case> ticketsOuverts = [
                SELECT Id
                FROM Case
                WHERE Borne__c = :borneId
                AND IsClosed = false
                WITH SYSTEM_MODE
                ORDER BY CreatedDate ASC
                LIMIT 1
            ];

            if (!ticketsOuverts.isEmpty()) {
                CaseComment commentaire = new CaseComment(
                    ParentId = ticketsOuverts[0].Id,
                    CommentBody = construireCommentaire(
                        typeProbleme,
                        description
                    ),
                    IsPublished = true
                );

                insert as system commentaire;

                return new Resultat(ticketsOuverts[0].Id, true);
            }

            // Évaluation de la crédibilité du signalement.
            Boolean credible = estCredible(
                client,
                borne,
                contactId,
                depuis
            );

            Case nouveauTicket = new Case(
                Subject = 'Signalement - ' + borne.Name,
                Description = description.trim(),
                Type = TYPE_CASE,
                Origin = ORIGINE,
                Status = credible
                    ? STATUT_NOUVEAU
                    : STATUT_QUALIFICATION,
                Priority = credible ? 'Medium' : 'Low',
                ContactId = contactId,
                Borne__c = borneId,
                Type_Probleme_Client__c = typeProbleme,
                Notifier_Client__c = notifier
            );

            // Les signalements non crédibles vont dans la file
            // de qualification plutôt que chez un technicien.
            if (!credible) {
                nouveauTicket.OwnerId = obtenirQueueQualification();
            }

            insert as system nouveauTicket;

            return new Resultat(nouveauTicket.Id, false);
        }

        // Enregistrement de la photo dans Salesforce Files.
        public void ajouterPhoto(
            Id caseId,
            String fileName,
            String base64Data,
            Id contactId
        ) {
            if (caseId == null) {
                throw erreur('Le ticket est introuvable.');
            }

            if (String.isBlank(fileName) || String.isBlank(base64Data)) {
                throw erreur('Veuillez sélectionner une photo valide.');
            }

            if (
                fileName.contains('/') ||
                fileName.contains('\\') ||
                fileName.length() > 255
            ) {
                throw erreur('Le nom du fichier est invalide.');
            }

            // Seules les images sont acceptées.
            Integer positionPoint = fileName.lastIndexOf('.');
            if (positionPoint <= 0 || positionPoint == fileName.length() - 1) {
                throw erreur('Le nom du fichier est invalide.');
            }

            String extension = fileName.substring(positionPoint + 1)
                .toLowerCase();

            Set<String> extensionsAutorisees = new Set<String>{
                'jpg', 'jpeg', 'png', 'gif', 'webp'
            };

            if (!extensionsAutorisees.contains(extension)) {
                throw erreur(
                    'Format non autorisé. Utilisez JPG, PNG, GIF ou WEBP.'
                );
            }

            // Vérification de la taille avant décodage.
            if (
                base64Data.length() >
                ((TAILLE_MAX_PHOTO * 4 / 3) + 4)
            ) {
                throw erreur('La photo ne doit pas dépasser 5 Mo.');
            }

            // Le client doit être propriétaire du ticket.
            List<Case> tickets = [
                SELECT Id, ContactId
                FROM Case
                WHERE Id = :caseId
                AND ContactId = :contactId
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (tickets.isEmpty()) {
                throw erreur(
                    'Vous ne pouvez pas joindre une photo à ce ticket.'
                );
            }

            try {
                Blob contenu = EncodingUtil.base64Decode(base64Data);

                if (contenu.size() > TAILLE_MAX_PHOTO) {
                    throw erreur('La photo ne doit pas dépasser 5 Mo.');
                }

                String titre = fileName.substring(0, positionPoint);

                ContentVersion fichier = new ContentVersion(
                    Title = titre,
                    PathOnClient = fileName,
                    VersionData = contenu,
                    FirstPublishLocationId = caseId
                );

                insert as system fichier;

            } catch (AuraHandledException e) {
                throw e;
            } catch (Exception e) {
                throw erreur(
                    'Une erreur est survenue lors de l’enregistrement de la photo.'
                );
            }
        }

        private void validerEntree(
            Id borneId,
            String typeProbleme,
            String description
        ) {
            if (borneId == null) {
                throw erreur('Veuillez sélectionner une borne.');
            }

            if (String.isBlank(typeProbleme)) {
                throw erreur('Veuillez sélectionner le type de problème.');
            }

            if (String.isBlank(description)) {
                throw erreur('Veuillez décrire le problème rencontré.');
            }

            if (description.trim().length() > 32000) {
                throw erreur('La description est trop longue.');
            }

            Boolean valeurAutorisee = false;

            for (
                Schema.PicklistEntry valeur :
                Case.Type_Probleme_Client__c.getDescribe().getPicklistValues()
            ) {
                if (
                    valeur.isActive() &&
                    valeur.getValue() == typeProbleme
                ) {
                    valeurAutorisee = true;
                    break;
                }
            }

            if (!valeurAutorisee) {
                throw erreur(
                    'Le type de problème sélectionné est invalide.'
                );
            }
        }

        private Integer compterCommentaires(
            Id userId,
            Datetime depuis
        ) {
            Integer total = 0;

            for (CaseComment commentaire : [
                SELECT CommentBody
                FROM CaseComment
                WHERE CreatedById = :userId
                AND CreatedDate >= :depuis
                WITH SYSTEM_MODE
            ]) {
                if (
                    commentaire.CommentBody != null &&
                    commentaire.CommentBody.startsWith(PREFIXE_COMMENTAIRE)
                ) {
                    total++;
                }
            }

            return total;
        }

        private String construireCommentaire(
            String typeProbleme,
            String description
        ) {
            return PREFIXE_COMMENTAIRE +
                typeProbleme +
                '\nDescription : ' +
                description.trim();
        }

        private Boolean estCredible(
            Contact client,
            Borne__c borne,
            Id contactId,
            Datetime depuis
        ) {
            // Un client marqué à vérifier ne peut pas être classé crédible.
            if (client.Client_A_Verifier__c == true) {
                return false;
            }

            Boolean sessionRecente = [
                SELECT COUNT()
                FROM Session_Recharge__c
                WHERE Client__c = :contactId
                AND Borne__c = :borne.Id
                AND Date_Debut__c >= :depuis
                WITH SYSTEM_MODE
            ] > 0;

            Boolean erreurRecente =
                !String.isBlank(borne.Dernier_Code_Erreur__c) &&
                borne.Dernier_Code_Erreur__c != 'NoError' &&
                borne.Date_Dernier_Statut__c != null &&
                borne.Date_Dernier_Statut__c >= depuis;

            Boolean borneInjoignable = borne.Joignable__c == false;

            Boolean risqueEleve =
                borne.Niveau_Risque__c == 'Moyen' ||
                borne.Niveau_Risque__c == 'Élevé';

            return sessionRecente ||
                   erreurRecente ||
                   borneInjoignable ||
                   risqueEleve;
        }

        private Id obtenirQueueQualification() {
            List<Group> queues = [
                SELECT Id
                FROM Group
                WHERE Type = 'Queue'
                AND DeveloperName = :QUEUE_QUALIFICATION
                WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (queues.isEmpty()) {
                throw erreur(
                    'La file de qualification des signalements est introuvable.'
                );
            }

            return queues[0].Id;
        }
    }
}