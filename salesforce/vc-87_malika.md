# Documentation – Intégration des mesures et purge Salesforce (VoltCare)

## Objectif

Cette partie traite les événements reçus des bornes dans Salesforce, enregistre les mesures agrégées et nettoie automatiquement les anciennes données.

## 1. Traitement des Platform Events

Classe principale : `BorneEventHandler`

Types pris en charge dans le périmètre actuel :
- `BOOT`
- `STATUT`
- `INJOIGNABLE`
- `JOIGNABLE`
- `MESURE_AGREGEE`

Les événements `SESSION_DEBUT` et `SESSION_FIN` restent hors périmètre et sont ignorés conformément au comportement prévu.

### Traitement de `MESURE_AGREGEE`

- Vérifier que le code de la borne est présent et correspond à une borne Salesforce.
- Vérifier la présence de l'identifiant de message.
- Construire un enregistrement `Mesure_Borne__c` à partir des valeurs agrégées reçues.
- Enregistrer les mesures avec un `upsert` basé sur `Message_Id__c`, qui est une External ID unique.
- Journaliser les événements invalides et les erreurs d'enregistrement dans `Integration_Log__c`.

L'utilisation de `Message_Id__c` rend le traitement idempotent : rejouer le même message ne doit pas créer de doublon.

## 2. Purge automatique

Trois classes Apex sont utilisées :

- `PurgeHistorique` : classe `Schedulable` qui lance les deux traitements Batch.
- `PurgeMesuresBatch` : supprime les enregistrements `Mesure_Borne__c` dont `Periode_Fin__c` date de plus de 72 heures.
- `PurgeLogsBatch` : supprime les enregistrements `Integration_Log__c` créés depuis plus de 7 jours.

Les suppressions utilisent `Database.delete(scope, false)` pour permettre une suppression partielle si certains enregistrements ne peuvent pas être supprimés.

## 3. Déploiement

Depuis le dossier `salesforce` :

```powershell
sf project deploy start --source-dir force-app/main/default/classes --target-org voltcare-perso
```

Déployer également les autres composants modifiés dans le ticket, s'ils ne se trouvent pas dans le dossier `classes` (par exemple les triggers, métadonnées ou objets concernés).

## 4. Tests

Lancer les tests ciblés :

```powershell
sf apex run test --class-names PurgeHistoriqueTest BorneEventHandlerTest --result-format human --wait 10 --target-org voltcare-perso
```

Résultats du dernier lancement communiqué :
- `PurgeHistoriqueTest` : 3 tests réussis.
- Les tests de création, déduplication et journalisation de `MESURE_AGREGEE` : réussis.
- Un test de statut échoue : `statutFaultedViaTriggerPasseHorsService` (attendu : `Hors service`, obtenu : `Disponible`).

Cet échec concerne le comportement du statut `Faulted` via le trigger. Il ne concerne pas directement les deux tests de purge ni les tests spécifiques à `MESURE_AGREGEE`. Il faut toutefois comparer avec la version précédente ou vérifier avec l'équipe avant de conclure qu'il est préexistant.

## 5. Programmer la purge quotidienne

Le fichier de script local peut être conservé dans :

`scripts/apex/programmerPurge.apex`

Contenu :

```apex
System.schedule(
    'Purge Historique VoltCare - Quotidienne',
    '0 0 2 * * ?',
    new PurgeHistorique()
);
```

Depuis le dossier `salesforce`, vérifier d'abord qu'aucune tâche du même nom n'existe déjà :

```powershell
sf data query --query "SELECT Id, State, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = 'Purge Historique VoltCare - Quotidienne'" --target-org voltcare-perso
```

Si la requête ne retourne aucun résultat, exécuter le script :

```powershell
sf apex run --file scripts/apex/programmerPurge.apex --target-org voltcare-perso
```

Puis relancer la requête et vérifier que la tâche apparaît avec l'expression cron `0 0 2 * * ?`.

L'horaire est interprété selon le fuseau horaire de l'utilisateur qui programme la tâche.
