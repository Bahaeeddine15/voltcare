/**
 * Données publiques nécessaires à la carte client.
 * La projection explicite évite d'exposer les scores et les codes d'erreur.
 */
public with sharing class CarteBornesController {

    public class BorneCarteDTO {
        @AuraEnabled public Id id { get; private set; }
        @AuraEnabled public String code { get; private set; }
        @AuraEnabled public String statut { get; private set; }
        @AuraEnabled public Decimal puissanceKw { get; private set; }
        @AuraEnabled public String station { get; private set; }
        @AuraEnabled public String adresse { get; private set; }
        @AuraEnabled public String ville { get; private set; }
        @AuraEnabled public Decimal latitude { get; private set; }
        @AuraEnabled public Decimal longitude { get; private set; }
        @AuraEnabled public Datetime dernierStatut { get; private set; }

        private BorneCarteDTO(Borne__c borne) {
            id = borne.Id;
            code = borne.Code_Borne__c;
            statut = borne.Statut__c;
            puissanceKw = borne.Puissance_Max_kW__c;
            station = borne.Station__r.Name;
            adresse = borne.Station__r.Adresse__c;
            ville = borne.Station__r.Ville__c;
            latitude = borne.Station__r.Localisation__Latitude__s;
            longitude = borne.Station__r.Localisation__Longitude__s;
            dernierStatut = borne.Date_Dernier_Statut__c;
        }
    }

    @AuraEnabled
    public static List<BorneCarteDTO> getBornes() {
        List<BorneCarteDTO> result = new List<BorneCarteDTO>();
        for (Borne__c borne : [
            SELECT Id, Code_Borne__c, Statut__c, Puissance_Max_kW__c,
                   Date_Dernier_Statut__c, Station__r.Name, Station__r.Adresse__c,
                   Station__r.Ville__c, Station__r.Localisation__Latitude__s,
                   Station__r.Localisation__Longitude__s
            FROM Borne__c
            WITH SYSTEM_MODE
            ORDER BY Station__r.Ville__c, Code_Borne__c
            LIMIT 2000
        ]) {
            result.add(new BorneCarteDTO(borne));
        }
        return result;
    }
}
