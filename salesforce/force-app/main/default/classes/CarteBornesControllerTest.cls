@IsTest
private class CarteBornesControllerTest {

    private static void assignerPermissionClient() {
        PermissionSet permissionClient = [
            SELECT Id FROM PermissionSet WHERE Name = 'VoltCare_Client' LIMIT 1
        ];
        List<PermissionSetAssignment> existing = [
            SELECT Id FROM PermissionSetAssignment
            WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSetId = :permissionClient.Id
        ];
        if (existing.isEmpty()) {
            System.runAs(new User(Id = UserInfo.getUserId())) {
                insert new PermissionSetAssignment(
                    AssigneeId = UserInfo.getUserId(),
                    PermissionSetId = permissionClient.Id
                );
            }
        }
    }

    @IsTest
    static void retourneUniquementLesDonneesDeCarteEtCoordonneesStation() {
        assignerPermissionClient();

        Station__c station = new Station__c(
            Name = 'Station ST-CARTE-01',
            Code_Station__c = 'ST-CARTE-01',
            Ville__c = 'Marrakech',
            Adresse__c = '1 rue du Test',
            Localisation__Latitude__s = 31.6295,
            Localisation__Longitude__s = -7.9811
        );
        Database.insert(station, AccessLevel.SYSTEM_MODE);

        Borne__c borne = new Borne__c(
            Name = 'MRK-001',
            Code_Borne__c = 'MRK-001',
            Station__c = station.Id,
            Statut__c = 'Disponible',
            Date_Mise_En_Service__c = Date.today().addMonths(-12)
        );
        Database.insert(borne, AccessLevel.SYSTEM_MODE);
        Database.update(new Borne__c(
            Id = borne.Id,
            Statut__c = 'Hors service',
            Puissance_Max_kW__c = 22,
            Date_Dernier_Statut__c = Datetime.newInstance(2026, 12, 12, 12, 0, 0)
        ), AccessLevel.SYSTEM_MODE);

        Test.startTest();
        List<CarteBornesController.BorneCarteDTO> result = CarteBornesController.getBornes();
        Test.stopTest();

        System.assertEquals(1, result.size());
        CarteBornesController.BorneCarteDTO dto = result[0];
        System.assertEquals(borne.Id, dto.id);
        System.assertEquals('MRK-001', dto.code);
        System.assertEquals('Hors service', dto.statut);
        System.assertEquals(22, dto.puissanceKw);
        System.assertEquals('Station ST-CARTE-01', dto.station);
        System.assertEquals('Marrakech', dto.ville);
        System.assertEquals(31.6295, dto.latitude);
        System.assertEquals(-7.9811, dto.longitude);

        String payload = JSON.serialize(result);
        System.assert(!payload.contains('Score_Risque'), 'Le score ne doit pas être sérialisé');
        System.assert(!payload.contains('HighTemperature'), 'Le code d’erreur ne doit pas être sérialisé');
        System.assert(!payload.contains('Dernier_Code_Erreur'), 'Le champ code d’erreur ne doit pas être sérialisé');
    }
}
