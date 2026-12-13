Borne__c b = [SELECT Id, Code_Borne__c FROM Borne__c
    WHERE Statut__c != 'Hors service' AND Statut_OCPP__c != 'Faulted'
    AND Id NOT IN (SELECT Borne__c FROM Case WHERE IsClosed = false)
    LIMIT 1];
b.Statut__c = 'Hors service';
b.Statut_OCPP__c = 'Faulted';
b.Dernier_Code_Erreur__c = 'GroundFailure';
update b;
System.debug('Panne simulee sur ' + b.Code_Borne__c);