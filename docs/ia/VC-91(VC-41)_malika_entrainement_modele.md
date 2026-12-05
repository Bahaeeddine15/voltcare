# VoltCare – Service IA de prédiction des pannes

## 1. Présentation

Le service IA de VoltCare permet d'estimer le risque de panne des bornes de recharge électrique à partir des indicateurs collectés.

Il utilise un modèle de Machine Learning entraîné avec Python et Scikit-learn.

## 2. Préparation des données

Le dataset d'entraînement est construit à partir de l'historique CSV du simulateur.

Le fichier généré est :

`data/dataset_vc90.csv`

Les indicateurs utilisés sont notamment :
- Âge de la borne
- Températures moyennes et maximales
- Tension moyenne
- Énergie délivrée
- Nombre de sessions
- Nombre de pannes récentes
- Jours depuis la dernière maintenance
- Nombre de mesures disponibles

La variable cible est `panne_24h`, qui indique si une panne survient dans les 24 heures suivantes.

## 3. Entraînement du modèle

Le script `entrainer.py` :
- Charge le dataset.
- Sépare les données chronologiquement en ensembles d'entraînement, de validation et de test.
- Compare trois algorithmes : Logistic Regression, Random Forest et Extra Trees.
- Sélectionne le modèle selon son F1-score sur la validation.
- Évalue le modèle sélectionné sur le test.
- Calcule les facteurs explicatifs locaux d'une prédiction.
- Sauvegarde le modèle et génère automatiquement le rapport d'évaluation.

## 4. Modèle entraîné

Le modèle sélectionné lors du dernier entraînement est une **Random Forest**.

Fichier :

`modele/modele_pannes.joblib`

Version :

`rf-2026-12-05`

Le modèle sauvegardé contient :
- Le modèle Scikit-learn.
- La liste des indicateurs utilisés.
- La version du modèle.
- Les seuils de risque.
- Les informations de référence pour le calcul des facteurs.

## 5. Niveaux de risque

Conformément au contrat API :

| Score | Niveau |
|---|---|
| 0 à 39 | FAIBLE |
| 40 à 70 | MOYEN |
| 71 à 100 | ELEVE |

Le score est calculé à partir de la probabilité de panne prédite par le modèle, multipliée par 100.

## 6. Facteurs explicatifs

Pour chaque prédiction, une méthode de sensibilité locale identifie jusqu'à trois indicateurs ayant le plus influencé la variation du score.

Ces facteurs permettent de donner des indications compréhensibles au technicien.

## 7. Évaluation

Les résultats du dernier entraînement sont documentés dans `ai-service/EVALUATION.md`.

Performances sur la période de test (25 au 29 novembre, jamais vue pendant l'entraînement) :

| Mesure | Premier entraînement | Après correction des données (05/12) |
|---|---:|---:|
| Accuracy | 58,16 % | **81,19 %** |
| Précision (panne) | 30,15 % | **67,59 %** |
| Rappel (panne) | 38,29 % | **59,22 %** |
| F1-score | 33,74 % | **63,13 %** |
| ROC AUC | 0,445 | **0,812** |

**Pourquoi le premier modèle ne marchait pas.** Dans le générateur (VC-89), une panne arrivait avec une probabilité fixe, quels que soient l'âge, la température, la tension ou l'entretien de la borne : aucun indicateur ne pouvait l'annoncer (chaque indicateur seul avait une ROC AUC entre 0,48 et 0,54, soit le hasard). Le modèle n'était pas en cause.

**Correction.** Le générateur simule maintenant l'**usure** de chaque borne : elle augmente avec le temps (plus vite pour les bornes anciennes et pendant les charges) et revient presque à zéro à chaque réparation. Une borne usée chauffe davantage, a une tension plus instable et tombe plus souvent en panne ; en charge, elle finit par dépasser 65 °C et passe en panne `HighTemperature`, après plusieurs jours de hausse de température. Le script `entrainer.py` n'a pas été modifié (seule la sauvegarde est désormais compressée).

Indicateurs les plus utiles (ROC AUC seul) : température maximale sur 1 h (0,76), température moyenne sur 24 h (0,74), tension moyenne sur 24 h (0,71, une tension basse annonce une panne), jours depuis la maintenance (0,65), âge (0,61).

Le résultat est stable : ROC AUC 0,81 (seed 42), 0,83 (seed 7) et 0,87 (seed 123).

## 8. Exécution

Depuis la racine du projet, avec l'environnement Python activé :

```powershell
cd simulator
python generer_historique.py --jours 30 --seed 42 --sortie data/dataset_vc89
cd ..
python ai-service/construire_dataset.py --entree simulator/data/dataset_vc89 --sortie ai-service/data/dataset_vc90.csv
```

Puis :

```powershell
python ai-service/entrainer.py
```

Le script génère automatiquement :

- `ai-service/modele/modele_pannes.joblib` (compressé, environ 4 Mo)
- `ai-service/EVALUATION.md`

Le dossier `simulator/data/` doit être **vide** (ou absent) : le générateur refuse d'écraser un historique existant. Supprimer l'ancien dossier avant de régénérer.

## 9. Dépendances principales

- Python
- Pandas, NumPy, Scikit-learn et Joblib, aux versions fixées dans `ai-service/requirements.txt` : le serveur de l'API doit charger le modèle avec **la même version de scikit-learn** que celle utilisée pour l'entraîner.

