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

Les résultats du dernier entraînement sont documentés dans `EVALUATION.md`.

Les performances obtenues sur le test sont :

- Accuracy : 58,16 %
- Précision : 30,15 %
- Rappel : 38,29 %
- F1-score : 33,74 %
- ROC AUC : 0,445

Ces résultats restent perfectibles et doivent être discutés avec l'équipe, notamment concernant la qualité et la représentativité des données simulées.

## 8. Exécution

Depuis la racine du projet, avec l'environnement Python activé :

```powershell
python ai-service/construire_dataset.py --entree simulator/data/dataset_vc89 --sortie ai-service/data/dataset_vc90.csv
```

Puis :

```powershell
python ai-service/entrainer.py
```

Le script génère automatiquement :

- `modele/modele_pannes.joblib`
- `EVALUATION.md`

## 9. Dépendances principales

- Python
- Pandas
- Scikit-learn
- Joblib

