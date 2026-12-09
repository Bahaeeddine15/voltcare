# VC-96 (US-15 / VC-43) — Score de risque horaire

**Auteur :** Bahae · **Sprint :** S6 · **Dépend de :** VC-95 (indicateurs Apex), VC-93 (API sur Azure)

Chaque heure à **HH:05**, Salesforce calcule les 10 indicateurs de chaque borne, appelle l'API IA
**une seule fois** pour toutes les bornes et enregistre le score sur `Borne__c`.

```
ScoreRisqueScheduler (HH:05)
  → ScoreRisqueQueueable
       → IndicateursBorne.calculer()          (VC-95, 4 requêtes pour tout le lot)
       → POST callout:VoltCare_IA/v1/predict   (1 appel pour ≤ 50 bornes, délai 120 s)
       → Borne__c : Score_Risque__c, Niveau_Risque__c, Facteurs_Risque__c, Date_Score__c, Version_Modele__c
       → Integration_Log__c (source API_IA, type SCORE_RISQUE) : 1 ligne par exécution
```

## Fichiers

| Fichier | Rôle |
|---|---|
| `externalCredentials/VoltCare_IA` | Ajoute l'en-tête `X-API-Key` à chaque appel. La clé est saisie dans l'org, **jamais dans le dépôt** |
| `namedCredentials/VoltCare_IA` | URL de l'API Azure |
| `permissionsets/VoltCare_Integrations` | Donne accès à la clé (principal `Appel_IA`) |
| `classes/ScoreRisqueQueueable` | Calcul + appel + mise à jour |
| `classes/ScoreRisqueScheduler` | Planification à HH:05 |
| `classes/ScoreRisqueTest` | 12 tests avec `HttpCalloutMock` : succès, INDETERMINE, 401, 500, délai, réponse illisible, borne sans mesures, > 50 bornes, planification |
| `scripts/apex/programmerScoreRisque.apex` | Planifie la tâche (relançable sans doublon) |
| `scripts/apex/lancerScoreRisque.apex` | Lance un calcul tout de suite (test, démo) |
| `scripts/apex/historique-mesures-demo.apex` | Complète 24 h de mesures fictives pour la démo |

## Règles appliquées (contrat `docs/contrat-api-ia.md` §8)

| Cas | Résultat |
|---|---|
| Réponse 200 | Score, niveau (Faible / Moyen / Élevé), facteurs, date et version mis à jour |
| `score_risque: null` (INDETERMINE, moins de 6 mesures) | **Ancien score conservé**, niveau « Indéterminé » |
| 401, 422, 500, 503, délai dépassé, réponse illisible | **Aucune borne modifiée**, ligne `ERREUR` avec le code HTTP et la réponse |
| Borne sans mesures sur 24 h, compteur d'énergie manquant, valeur hors des plages du contrat | Borne **non envoyée** (elle ferait échouer tout le lot en 422), niveau « Indéterminé », raison dans le journal |

La création du ticket préventif quand le score dépasse 70 n'est **pas** ici : c'est VC-98, déclenché par
la mise à jour de `Score_Risque__c`.

## Mise en place sur une org (à faire par l'intégrateur)

Toutes les commandes se lancent depuis `salesforce\`. Remplacer `voltcare-demo` par `voltcare-perso` pour
l'org perso.

**1. Déployer**

```powershell
sf project deploy start --source-dir force-app --target-org voltcare-demo --test-level RunLocalTests
```

**2. Saisir la clé de l'API** (une seule fois par org)

Setup → *Named Credentials* → onglet **External Credentials** → **VoltCare IA** →
section *Principals* → ligne **Appel_IA** → *Edit* → *Authentication Parameters* → **Add** :

- Name : `ApiKey` (exactement, c'est le nom utilisé par l'en-tête)
- Value : la clé de l'API (la même que `API_KEY` sur Azure ; la demander à Aymane en privé)

→ *Save*.

**3. Donner l'accès à la clé à l'utilisateur qui planifie**

La tâche planifiée tourne avec l'utilisateur qui lance le script : il doit avoir le permission set.

```powershell
sf org assign permset --name VoltCare_Integrations --target-org voltcare-demo
```

**4. Données de démo (si les bornes n'ont pas 24 h de mesures)**

Une borne n'a un score qu'avec le compteur d'énergie à t-24 h **et** à t. Lancer le simulateur et la
passerelle (`.\simulator\demarrer.ps1`), attendre la première mesure agrégée (HH:00), puis :

```powershell
sf apex run --file scripts/apex/historique-mesures-demo.apex --target-org voltcare-demo
```

Le script garde les vraies mesures, complète les heures manquantes et donne des profils vérifiés avec le
modèle pour montrer les 3 niveaux : **Élevé** (≈ 85) pour MRK-001 et RBT-003, **Moyen** (≈ 55) pour CAS-001
et MRK-004, Faible pour les autres.

Le modèle a appris que le risque est maximal **juste avant** la panne thermique (65 °C) : maximum entre 63 et
65 °C, moyenne ≥ 53 °C. L'indicateur qui pèse le plus est `temperature_max_1h` (dernière heure) : quand la
passerelle tourne, la dernière heure est une vraie mesure du simulateur, à température normale, et le score
de ces bornes redescend. Les profils servent donc quand la dernière heure vient du script (répétition sans
simulateur).

Lancé trop tôt (aucune vraie mesure), il invente des compteurs d'énergie qui ne correspondent pas à ceux
du simulateur. Il suffit de le **relancer après la première vraie mesure** : ses lignes `demo-` sont
recalculées sur le vrai compteur, et supprimées quand une vraie mesure couvre la même heure.

**5. Tester tout de suite, puis planifier**

```powershell
sf apex run --file scripts/apex/lancerScoreRisque.apex --target-org voltcare-demo
sf apex run --file scripts/apex/programmerScoreRisque.apex --target-org voltcare-demo
```

## Vérifier

```powershell
sf data query --target-org voltcare-demo --query "SELECT Code_Borne__c, Score_Risque__c, Niveau_Risque__c, Facteurs_Risque__c, Date_Score__c, Version_Modele__c FROM Borne__c ORDER BY Code_Borne__c"

sf data query --target-org voltcare-demo --query "SELECT CreatedDate, Niveau__c, Code_HTTP__c, Message__c FROM Integration_Log__c WHERE Source__c = 'API_IA' ORDER BY CreatedDate DESC LIMIT 5"

sf data query --target-org voltcare-demo --query "SELECT CronJobDetail.Name, NextFireTime, State FROM CronTrigger WHERE CronJobDetail.Name LIKE 'VoltCare - Score%'"
```

Fini quand : les 15 bornes ont un score et un niveau, `Date_Score__c` avance chaque heure, et le journal a
une ligne `INFO` par heure.

## Erreurs fréquentes

| Symptôme (journal `API_IA`) | Cause | Correction |
|---|---|---|
| `ERREUR` 401 « clé refusée » | `ApiKey` absente ou différente de celle d'Azure, ou formule de l'en-tête envoyée telle quelle | Étape 2 ; vérifier que le Named Credential **VoltCare IA** a « Allow Formulas in HTTP Header » coché |
| `ERREUR` sans code, message « We couldn't access the credential(s) » | L'utilisateur qui a planifié n'a pas `VoltCare_Integrations` | Étape 3, puis relancer `programmerScoreRisque.apex` |
| `INFO` « 0 évaluée(s), 15 sans données suffisantes » | Pas 24 h de mesures | Étape 4 |
| `ERREUR` sans code, « délai dépassé » | API Azure arrêtée ou en redémarrage | Tester `GET /v1/health` dans le navigateur |
| `ERREUR` 422 | Indicateur hors format du contrat (ne devrait pas arriver : filtré avant l'envoi) | Regarder le contenu du journal |

### Si le déploiement refuse l'External Credential ou le Named Credential

Les créer à la main dans Setup (mêmes noms), puis récupérer les fichiers :

1. *External Credential* : Label `VoltCare IA`, Name `VoltCare_IA`, Protocol **Custom** ;
   *Principal* : Name `Appel_IA`, type Named Principal, paramètre `ApiKey` = la clé ;
   *Custom Headers* : Name `X-API-Key`, Value `{!$Credential.VoltCare_IA.ApiKey}`.
2. *Named Credential* : Label `VoltCare IA`, Name `VoltCare_IA`, URL de l'API Azure, External Credential
   `VoltCare IA`, *Generate Authorization Header* décoché, **Allow Formulas in HTTP Header coché** (sinon
   l'en-tête contient le texte de la formule au lieu de la clé : 401).
3. Permission set `VoltCare_Integrations` → *External Credential Principal Access* → ajouter `VoltCare_IA - Appel_IA`.
4. `sf project retrieve start --metadata ExternalCredential:VoltCare_IA NamedCredential:VoltCare_IA PermissionSet:VoltCare_Integrations --target-org voltcare-demo`
   et vérifier qu'aucune clé n'apparaît dans les fichiers avant de committer.
