List<User> utilisateurs = [
    SELECT Name, Telegram_Chat_Id__c
    FROM User
    WHERE Id = :UserInfo.getUserId()
    LIMIT 1
];

if (utilisateurs.isEmpty() || String.isBlank(utilisateurs[0].Telegram_Chat_Id__c)) {
    throw new IllegalArgumentException(
        'Renseigner Telegram_Chat_Id__c sur l’utilisateur qui exécute ce test.'
    );
}

HttpRequest requete = new HttpRequest();
requete.setEndpoint('callout:Telegram_Legacy/sendMessage');
requete.setMethod('POST');
requete.setHeader('Content-Type', 'application/json; charset=UTF-8');
requete.setBody(JSON.serialize(new Map<String, String>{
    'chat_id' => utilisateurs[0].Telegram_Chat_Id__c,
    'text' => 'VoltCare — test manuel de connexion Telegram.'
}));

HttpResponse reponse = new Http().send(requete);
if (reponse.getStatusCode() < 200 || reponse.getStatusCode() >= 300) {
    throw new CalloutException(
        'Échec Telegram HTTP ' + reponse.getStatusCode() + '.'
    );
}

Map<String, Object> resultat =
    (Map<String, Object>) JSON.deserializeUntyped(reponse.getBody());
if (String.valueOf(resultat.get('ok')) != 'true') {
    throw new CalloutException('Telegram a refusé le message de test.');
}

System.debug('Message Telegram de test envoyé à ' + utilisateurs[0].Name + '.');