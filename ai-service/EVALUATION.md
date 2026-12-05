# Évaluation du modèle de prédiction des pannes VoltCare

- **Version du modèle :** `rf-2026-12-05`
- **Modèle sélectionné :** Random Forest
- **Dataset :** `dataset_vc90.csv`
- **Date de génération :** 2026-12-05

## 1. Méthode

Les données sont séparées chronologiquement afin de préserver l'ordre temporel. Une période d'exclusion de 24 heures est appliquée entre les ensembles pour limiter le chevauchement des horizons de prédiction.

| Ensemble | Observations | Début | Fin |
|---|---:|---|---|
| Entraînement | 5670 | 2026-11-02 01:05:00+00:00 | 2026-11-17 18:05:00+00:00 |
| Validation | 930 | 2026-11-18 19:05:00+00:00 | 2026-11-21 08:05:00+00:00 |
| Test | 1305 | 2026-11-22 09:05:00+00:00 | 2026-11-25 23:05:00+00:00 |

## 2. Comparaison sur validation

| Modèle | Accuracy | Précision | Rappel | F1 | ROC AUC |
|---|---:|---:|---:|---:|---:|
| Random Forest | 0.6323 | 0.2634 | 0.1929 | 0.2227 | 0.3911 |
| Logistic Regression | 0.2570 | 0.1091 | 0.2402 | 0.1501 | 0.2267 |
| Extra Trees | 0.5667 | 0.1058 | 0.0787 | 0.0903 | 0.3496 |

## 3. Résultats finaux sur le test

- **Seuil de classification :** 0.5
- **Accuracy :** 0.5816
- **Précision :** 0.3015
- **Rappel :** 0.3829
- **F1-score :** 0.3374
- **ROC AUC :** 0.4446

### Matrice de confusion

Ordre des classes : `Sans panne`, `Panne`.

```text
[[620 322]
 [224 139]]
```

### Rapport de classification

```text
              precision    recall  f1-score   support

  Sans panne       0.73      0.66      0.69       942
       Panne       0.30      0.38      0.34       363

    accuracy                           0.58      1305
   macro avg       0.52      0.52      0.52      1305
weighted avg       0.61      0.58      0.60      1305

```

## 4. Niveaux de risque de l'API

| Score sur 100 | Niveau |
|---:|---|
| 0 à 39 | FAIBLE |
| 40 à 70 | MOYEN |
| 71 à 100 | ELEVE |

Le score de risque est calculé à partir de la probabilité prédite par le modèle, multipliée par 100. Ces seuils de risque sont distincts du seuil de classification utilisé pour les métriques binaires ci-dessus.

## 5. Facteurs explicatifs

Les facteurs d'une prédiction sont estimés localement en remplaçant chaque indicateur, individuellement, par sa médiane d'entraînement et en mesurant la variation de probabilité. Les trois indicateurs ayant la plus grande variation sont retournés. Cette méthode mesure une sensibilité locale et n'établit pas de lien de causalité.

## 6. Limites

Les résultats dépendent de la qualité, du volume et de la représentativité des données simulées. Un rappel faible signifie qu'une partie des pannes n'est pas détectée. Les performances doivent être discutées avec l'équipe et réévaluées sur un historique plus représentatif avant toute utilisation réelle.
