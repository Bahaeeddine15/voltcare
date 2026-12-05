# Évaluation du modèle de prédiction des pannes VoltCare

- **Version du modèle :** `rf-2026-12-05`
- **Modèle sélectionné :** Random Forest
- **Dataset :** `dataset_vc90.csv`
- **Date de génération :** 2026-12-05

## 1. Méthode

Les données sont séparées chronologiquement afin de préserver l'ordre temporel. Une période d'exclusion de 24 heures est appliquée entre les ensembles pour limiter le chevauchement des horizons de prédiction.

| Ensemble | Observations | Début | Fin |
|---|---:|---|---|
| Entraînement | 6675 | 2026-11-02 01:05:00+00:00 | 2026-11-20 13:05:00+00:00 |
| Validation | 1155 | 2026-11-21 14:05:00+00:00 | 2026-11-24 18:05:00+00:00 |
| Test | 1515 | 2026-11-25 19:05:00+00:00 | 2026-11-29 23:05:00+00:00 |

## 2. Comparaison sur validation

| Modèle | Accuracy | Précision | Rappel | F1 | ROC AUC |
|---|---:|---:|---:|---:|---:|
| Random Forest | 0.8242 | 0.7467 | 0.5411 | 0.6275 | 0.7624 |
| Extra Trees | 0.8087 | 0.6766 | 0.5759 | 0.6222 | 0.7824 |
| Logistic Regression | 0.7203 | 0.4919 | 0.6709 | 0.5676 | 0.7911 |

## 3. Résultats finaux sur le test

- **Seuil de classification :** 0.5
- **Accuracy :** 0.8119
- **Précision :** 0.6759
- **Rappel :** 0.5922
- **F1-score :** 0.6313
- **ROC AUC :** 0.8116

### Matrice de confusion

Ordre des classes : `Sans panne`, `Panne`.

```text
[[986 117]
 [168 244]]
```

### Rapport de classification

```text
              precision    recall  f1-score   support

  Sans panne       0.85      0.89      0.87      1103
       Panne       0.68      0.59      0.63       412

    accuracy                           0.81      1515
   macro avg       0.77      0.74      0.75      1515
weighted avg       0.81      0.81      0.81      1515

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
