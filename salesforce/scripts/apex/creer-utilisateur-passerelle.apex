// VC-84 — Utilisateur d'intégration « Passerelle VoltCare »
// (docs/conception/securite.md, docs/contrat-platform-event.md §5.1)
//
// Crée l'utilisateur API seulement (licence Salesforce Integration, profil
// « Minimum Access - API Only Integrations »), lui attribue la licence
// « Salesforce API Integration » puis le Permission Set VoltCare_Passerelle.
// Le script peut être relancé sans risque : il ne crée rien qui existe déjà.
//
// Lancement (depuis salesforce/) :
//   sf apex run --file scripts/apex/creer-utilisateur-passerelle.apex --target-org <alias>

final String ALIAS_UTILISATEUR = 'passvc';
final String PROFIL = 'Minimum Access - API Only Integrations';

List<User> existants = [
    SELECT Id, Username FROM User
    WHERE Alias = :ALIAS_UTILISATEUR AND LastName = 'VoltCare'
    LIMIT 1
];

User passerelle;
if (existants.isEmpty()) {
    Profile profil = [SELECT Id FROM Profile WHERE Name = :PROFIL LIMIT 1];
    passerelle = new User(
        FirstName = 'Passerelle',
        LastName = 'VoltCare',
        Alias = ALIAS_UTILISATEUR,
        Email = UserInfo.getUserEmail(),
        // Le nom d'utilisateur doit être unique dans tout Salesforce.
        Username = 'passerelle.voltcare.' + UserInfo.getOrganizationId() + '@example.com',
        ProfileId = profil.Id,
        TimeZoneSidKey = 'Africa/Casablanca',
        LocaleSidKey = 'fr_FR',
        LanguageLocaleKey = 'fr',
        EmailEncodingKey = 'UTF-8'
    );
    insert passerelle;
    System.debug('Utilisateur créé : ' + passerelle.Username);
} else {
    passerelle = existants[0];
    System.debug('Utilisateur déjà présent : ' + passerelle.Username);
}

// Licence de Permission Set « Salesforce API Integration »
List<PermissionSetLicense> licences = [
    SELECT Id FROM PermissionSetLicense
    WHERE DeveloperName = 'SalesforceAPIIntegrationPsl'
    LIMIT 1
];
if (licences.isEmpty()) {
    System.debug('ATTENTION : licence SalesforceAPIIntegrationPsl introuvable dans cette org.');
} else if ([
    SELECT COUNT() FROM PermissionSetLicenseAssign
    WHERE AssigneeId = :passerelle.Id AND PermissionSetLicenseId = :licences[0].Id
] == 0) {
    insert new PermissionSetLicenseAssign(
        AssigneeId = passerelle.Id,
        PermissionSetLicenseId = licences[0].Id
    );
}

// Permission Set VoltCare_Passerelle : créer des Borne_Event__e + API Enabled
PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'VoltCare_Passerelle' LIMIT 1];
if ([
    SELECT COUNT() FROM PermissionSetAssignment
    WHERE AssigneeId = :passerelle.Id AND PermissionSetId = :ps.Id
] == 0) {
    insert new PermissionSetAssignment(AssigneeId = passerelle.Id, PermissionSetId = ps.Id);
}

System.debug('À utiliser comme « Run As » de l\'External Client App : ' + passerelle.Username);
