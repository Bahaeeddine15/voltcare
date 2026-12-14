# Notifications Telegram — US-26

Ce document décrit l’implémentation, la configuration, les tests et l’état de
validation des notifications Telegram VoltCare.

## Fonctionnement

1. La passerelle MQTT transmet à Salesforce les statuts de borne.
2. Le Flow `Ticket_de_panne` crée un `Case` quand une borne passe en panne, à
   condition qu’aucun ticket ouvert n’existe déjà pour cette borne.
3. `CaseNotificationTrigger` appelle `NotificationTicketHandler`, qui publie
   `Notification_Ticket__e` pour :
   - la création d’un ticket lié à une borne (`CREATION`), ou
     (`QUALIFICATION`) si le ticket est créé « À qualifier » ;
   - le passage d’un ticket existant au statut « À qualifier »
     (`QUALIFICATION`) ;
   - la réaffectation à un utilisateur actif ayant
     `VoltCare_Technicien` (`REAFFECTATION`).
4. `NotificationTicketEventTrigger` reçoit l’événement et lance
   `NotificationTelegram` en asynchrone.
5. La classe construit le message avec le numéro de ticket, le code de borne et
   la cause, puis appelle l’API Telegram via le Named Credential.

Les messages sont envoyés en conversations privées : le technicien et le
responsable sont notifiés pour un ticket normal ou réaffecté. Un ticket « À
qualifier » ne notifie que le responsable. Le champ
`User.Telegram_Chat_Id__c` doit être rempli pour chaque destinataire.

Un échec de publication ou d’envoi est journalisé dans `Integration_Log__c`
(source `TELEGRAM`). Un échec Telegram ne bloque pas la création ou la mise à
jour du ticket.

## Configuration par org

### Telegram

- Créer le bot dans BotFather et créer les conversations privées de démonstration.
- Renseigner les chat IDs du technicien et du responsable dans
  `User.Telegram_Chat_Id__c`.
- Le jeton du bot est un secret : le configurer uniquement dans les paramètres
  du Named Credential Salesforce. Ne jamais le mettre dans Git, un script Apex,
  ce README ou un message d’équipe.
- Le nom API du Named Credential appelé par le code doit être
  `Telegram_Legacy` (`callout:Telegram_Legacy/sendMessage`).

Configurer le Named Credential `Telegram_Legacy` directement dans chaque org
avec **No Authentication** et une URL Telegram contenant le jeton. L’External
Credential Telegram n’est pas utilisée par le code. Ne pas déployer ni
versionner de métadonnée Named Credential contenant le jeton.

**Sécurité :** un jeton a été présent dans un fichier de métadonnées local
pendant l’intégration. Ce fichier a été retiré du workspace; révoquer l’ancien
jeton dans BotFather et en configurer un nouveau dans Salesforce avant de
continuer les essais. Ne pas ajouter de copie de la configuration secrète à Git.

### Subscriber Platform Event

`NotificationTicketEventTrigger` doit être configuré avec un
`PlatformEventSubscriberConfig` qui utilise un administrateur actif et un
`batchSize` de `40`. Chaque membre de l’équipe doit remplacer la valeur de
`<user>` par le username de l’administrateur de **son org Salesforce**, puis
déployer sa configuration locale :

```xml
<?xml version="1.0" encoding="UTF-8"?>
<PlatformEventSubscriberConfig xmlns="http://soap.sforce.com/2006/04/metadata">
    <batchSize>40</batchSize>
    <isProtected>false</isProtected>
    <masterLabel>Notification Ticket Telegram</masterLabel>
    <platformEventConsumer>NotificationTicketEventTrigger</platformEventConsumer>
    <user>REMPLACER_PAR_LE_USERNAME_ADMIN_DE_L_ORG</user>
</PlatformEventSubscriberConfig>
```

Le fichier est `force-app/main/default/platformEventSubscriberConfigs/NotificationTicketEventTrigger.platformEventSubscriberConfig-meta.xml`.
Le username étant propre à chaque org, ne pas committer ce fichier ni partager
sa valeur. Déployer depuis `salesforce/` avec :

```powershell
sf project deploy start --source-dir force-app/main/default/platformEventSubscriberConfigs/NotificationTicketEventTrigger.platformEventSubscriberConfig-meta.xml --target-org <alias>
```

### Passerelle et simulateur

La passerelle doit avoir les identifiants Salesforce nécessaires dans
`gateway/.env` (voir [`gateway/README.md`](../gateway/README.md)). Ne jamais
committer ce fichier ni partager ses valeurs.

Depuis la racine du dépôt, démarrer la démo :

```powershell
.\simulator\demarrer.ps1
```

Dans le terminal du simulateur, attendre l’invite `VoltCare>`. Pour reproduire
une panne :

```text
panne MRK-001 GroundFailure
```

Pour générer un nouveau ticket de panne, la borne doit d’abord être réparée et
aucun ticket ouvert ne doit rester pour cette borne. Le Flow évite les doublons.

Vérifier ensuite le ticket dans Salesforce :

```powershell
sf data query --query "SELECT CaseNumber, Status, Code_Erreur__c, CreatedDate FROM Case WHERE Borne__r.Code_Borne__c = 'MRK-001' ORDER BY CreatedDate DESC LIMIT 5" --target-org <alias>
```

## Tests

Les tests Apex utilisent `HttpCalloutMock`; ils ne contactent pas réellement
Telegram. Depuis `salesforce/`, lancer :

```powershell
sf apex run test --class-names NotificationTelegramTest,TicketAutomatisationTest --target-org <alias> --wait 120 --result-format human
```

La dernière exécution de ces deux classes a réussi : **20 tests sur 20**.
Les cas couverts incluent la création, la réaffectation, le passage à « À
qualifier », le routage vers le responsable uniquement et les erreurs Telegram.

## Bilan Track B

| Exigence | État |
|---|---|
| Bot/envoi Telegram et notifications réelles de démonstration | Vérifiés : un message de panne et un message « À qualifier » ont été reçus |
| Publication à la création et à la réaffectation | Implémentée et couverte par les tests |
| Publication lors du passage vers « À qualifier » | Implémentée, déployée et testée |
| Subscriber exécuté en tant qu’administrateur | Configuré dans l’org de démonstration |
| Technicien + responsable pour un ticket normal; responsable seul pour « À qualifier » | Implémenté et couvert par les tests; notifications technicien également confirmées en démo |
| Échec journalisé sans blocage | Implémenté et couvert par les tests |
| Tests avec `HttpCalloutMock` | Réussis : 20/20 à la dernière exécution |
| Secret absent du dépôt et configuration reproductible | **À finaliser** : révoquer l’ancien jeton exposé et configurer le Named Credential `Telegram_Legacy` dans chaque org sans versionner son URL secrète |

Le parcours fonctionnel a été démontré dans l’org : `MRK-001` en panne
`GroundFailure` a produit le ticket `00001027` et un message Telegram. Pour
retester une nouvelle création, réparer la borne et clôturer le ticket ouvert
avant de relancer la panne.
