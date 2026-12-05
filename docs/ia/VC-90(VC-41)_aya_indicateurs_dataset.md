# VC-90 — Calcul des indicateurs et construction du dataset IA

## 1. Objectif

L'objectif de cette tâche est de préparer les données nécessaires à l'entraînement du modèle IA de prédiction des pannes des bornes de recharge électrique de VoltCare.

À partir des historiques générés par le simulateur VC-89, nous calculons les 10 indicateurs définis dans `docs/contrat-api-ia.md`, puis construisons un dataset étiqueté permettant de prédire l'apparition d'une panne dans les prochaines 24 heures.

## 2. Fichiers réalisés

| Fichier | Description |
|---|---|
| `indicateurs.py` | Calcul des 10 indicateurs à partir des mesures horaires et des événements métier |
| `construire_dataset.py` | Lecture des historiques, agrégation horaire et génération du dataset |
| `tests/exemples_indicateurs.json` | 10 scénarios de référence avec résultats attendus |
| `tests/test_indicateurs.py` | Tests automatiques des calculs avec Pytest |

## 3. Indicateurs calculés

Les indicateurs suivants sont implémentés conformément aux définitions du contrat API IA :

| Indicateur | Description |
|---|---|
| `age_mois` | Ancienneté de la borne en mois |
| `temperature_moy_24h` | Température moyenne des dernières 24 heures |
| `temperature_max_24h` | Température maximale des dernières 24 heures |
| `temperature_max_1h` | Température maximale de la dernière heure |
| `tension_moy_24h` | Tension moyenne des dernières 24 heures |
| `energie_24h_kwh` | Énergie délivrée sur 24 heures, en kWh |
| `nb_sessions_24h` | Nombre de sessions terminées sur 24 heures |
| `nb_pannes_30j` | Nombre de tickets de panne créés durant les 30 derniers jours |
| `jours_depuis_maintenance` | Nombre de jours depuis la dernière clôture de ticket, ou depuis la mise en service |
| `nb_mesures_24h` | Nombre de mesures horaires disponibles sur 24 heures |

### Gestion des pannes et des maintenances

Les indicateurs `nb_pannes_30j` et `jours_depuis_maintenance` sont calculés à partir des informations de tickets et de leurs dates de création et de clôture.

Comme les historiques VC-89 ne contiennent pas de véritables objets Salesforce `Case`, des tickets simulés sont reconstruits à partir des événements du simulateur :

- `Faulted` : événement utilisé pour représenter la création d'un ticket de panne.
- Retour à `Available` : événement utilisé pour représenter sa clôture.

Cette adaptation permet de construire le dataset à partir des CSV disponibles. L'équivalence exacte avec les calculs Apex devra être vérifiée à l'aide des mêmes cas de référence.

## 4. Construction du dataset

### Données utilisées

Les données proviennent du générateur d'historique VC-89, avec ses valeurs par défaut (seed 42) :

```powershell
cd simulator
python generer_historique.py --jours 30 --seed 42 --sortie data/dataset_vc89
cd ..
python ai-service/construire_dataset.py --entree simulator/data/dataset_vc89 --sortie ai-service/data/dataset_vc90.csv
```

| Élément | Valeur |
|---|---|
| Période | 1er au 30 novembre 2026 |
| Durée | 30 jours |
| Nombre de bornes | 15 |
| Messages générés | 1 401 009 |
| Sessions | 17 503 |
| Pannes | 118 |
| Réparations | 118 |

Le script `construire_dataset.py` traite les fichiers CSV et réalise les opérations suivantes :

1. Lecture des historiques générés par le simulateur.
2. Regroupement des mesures par borne et par heure.
3. Calcul des indicateurs à partir des données disponibles.
4. Construction de la variable cible `panne_24h`.
5. Export du dataset final au format CSV.

### Variable cible

La colonne `panne_24h` indique si une nouvelle panne survient dans les 24 heures suivant le moment du calcul :

- **1** : au moins une nouvelle panne survient dans les 24 prochaines heures.
- **0** : aucune nouvelle panne n'est observée durant cette période.

Les événements futurs sont utilisés uniquement pour déterminer cette étiquette, jamais pour calculer les indicateurs.

Les observations pour lesquelles les 24 heures futures ne sont pas entièrement disponibles sont exclues.

## 5. Résultats obtenus

Le dataset final est généré dans :

`ai-service/data/dataset_vc90.csv`

| Élément | Résultat |
|---|---|
| Lignes générées | 10 065 |
| Bornes représentées | 15 |
| Observations par borne | 671 |
| `panne_24h = 1` | 2 594 (25,8 %) |
| `panne_24h = 0` | 7 471 (74,2 %) |
| Heures avec historique incomplet exclues | 0 |
| Heures finales exclues faute de données futures | 375 |

**Mise à jour (05/12) :** la première version du générateur produisait 2 à 3 pannes par borne et par jour (1 211 pannes en 30 jours), ce qui donnait 96,7 % de lignes `panne_24h = 1` : un modèle aurait appris à toujours répondre « panne ». La fréquence est maintenant réglable (`--proba-surchauffe`, `--proba-panne`) et, par défaut, d'environ une panne par borne tous les 4 jours, soit **24 % de lignes positives**.

**Mise à jour (05/12, soir) :** les pannes dépendent maintenant de l'usure de la borne (température et tension se dégradent avant une panne), pour que les indicateurs permettent de les anticiper. Chiffres ci-dessus avec cette version : 25,8 % de lignes positives ; détails dans `VC-91(VC-41)_malika_entrainement_modele.md`.

Ce léger déséquilibre reste à prendre en compte dans VC-91 (par exemple `class_weight="balanced"` et une évaluation par rappel / précision plutôt que par exactitude).

## 6. Tests et validation

Les calculs sont vérifiés à l'aide de Pytest et du fichier `exemples_indicateurs.json`.

Les 10 scénarios JSON couvrent différents cas : absence de panne, absence de maintenance, pic de température, panne non réparée, événements anciens ou futurs, répétition des statuts, énergie constante, isolation des bornes et statut `Faulted` sans ticket.

**Résultat de l'exécution : 11 tests réussis (`11 passed`).**

Les tests Python valident les résultats attendus. La comparaison avec une implémentation Apex reste une étape d'intégration à réaliser.

## 7. Exécution

Toutes les commandes suivantes sont exécutées depuis la racine du dépôt `voltcare`.

### Générer l'historique VC-89

`python simulator/generer_historique.py --sortie simulator/data/dataset_vc89 --seed 42`

Cette étape est nécessaire uniquement si les fichiers historiques n'existent pas encore.

### Générer le dataset VC-90

`python ai-service/construire_dataset.py --entree simulator/data/dataset_vc89 --sortie ai-service/data/dataset_vc90.csv`

### Exécuter les tests

`python -m pytest ai-service/tests/test_indicateurs.py -v`

Le dataset CSV est un fichier généré localement. Il peut être reconstruit avec les scripts ci-dessus.

## 8. Points d'attention et suite

- Les tickets utilisés pour les historiques VC-89 sont simulés, et non récupérés directement depuis Salesforce.
- Le calcul de `nb_pannes_30j` dépend de l'historique disponible : les premières observations ne disposent pas de 30 jours complets d'antécédents.
- Les indicateurs Python devront être comparés aux calculs Apex sur les mêmes scénarios JSON, conformément à la règle d'or du contrat API IA.
- Le déséquilibre des classes devra être traité ou pris en compte dans l'évaluation du modèle pendant VC-91.

## 9. Conclusion

Le ticket VC-90 a permis d'implémenter les 10 indicateurs métier, de mettre en place les tests de référence et de générer un dataset de 10 065 observations à partir des historiques VC-89.

Ce dataset constitue la base de travail pour VC-91, consacré à l'entraînement et à l'évaluation du modèle de prédiction des pannes. La vérification de la parité Python/Apex reste à finaliser lors de l'intégration Salesforce.