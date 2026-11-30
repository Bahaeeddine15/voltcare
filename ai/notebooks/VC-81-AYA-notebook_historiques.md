# VC-81 — Exploration des données historiques pour l'IA

## Objectif

Explorer les données historiques générées par le simulateur VoltCare afin de préparer les indicateurs nécessaires à l'entraînement du modèle de prédiction des pannes.

Le livrable principal de ce ticket est `ai/notebooks/01-exploration-historique.ipynb`.

L'analyse utilise les fichiers CSV produits par le module d'historique VC-77 et s'appuie sur `docs/contrat-api-ia.md`, sections 5.1 et 7.

L'entraînement du modèle IA et la génération des données physiques relèvent de tickets distincts.

## Chargement et préparation des données

Le notebook utilise `pandas` pour charger les fichiers `historique_*.csv` présents dans `simulator/data/`.

Les fichiers disponibles sont sélectionnés automatiquement puis regroupés dans un DataFrame unique.

Les traitements réalisés comprennent :

- La conversion des horodatages au format UTC.
- La conversion des mesures en valeurs numériques.
- La conversion des dates de mise en service.
- Le filtrage des événements par type et par borne.
- Le regroupement des mesures par heure pour préparer les indicateurs horaires.

Les fichiers CSV d'origine ne sont pas modifiés.

## Calcul des indicateurs

Le notebook produit un tableau contenant les 15 bornes configurées et les neuf indicateurs demandés dans le ticket.

| Indicateur | Méthode utilisée |
|---|---|
| `age_mois` | Nombre de mois complets depuis la mise en service |
| `temperature_moy_24h` | Moyenne des températures moyennes des tranches horaires disponibles sur les dernières 24 h |
| `temperature_max_24h` | Température maximale observée sur les dernières 24 h |
| `temperature_max_1h` | Maximum de la dernière tranche horaire antérieure à l'heure en cours contenant des mesures, même si elle est incomplète |
| `tension_moy_24h` | Moyenne des tensions brutes disponibles sur les dernières 24 h |
| `energie_24h_kwh` | Différence entre le dernier et le premier compteur d'énergie disponible, convertie en kWh |
| `nb_sessions_24h` | Nombre d'événements `session/stop` sur les dernières 24 h |
| `nb_pannes_30j` | Nombre d'événements `Faulted` sur les derniers 30 jours |
| `nb_mesures_24h` | Nombre d'heures distinctes contenant des mesures brutes sur les dernières 24 h |

**Précision sur `temperature_max_1h` :** le calcul actuel sélectionne la dernière heure calendaire antérieure à l'heure en cours pour laquelle des mesures existent. Cette tranche peut être partielle et ne correspond pas nécessairement à une heure complète d'agrégation. Si aucune mesure n'est disponible dans l'heure précédente, une heure plus ancienne peut être sélectionnée.

Ces méthodes permettent une première exploration, mais ne reproduisent pas encore exactement tous les calculs prévus à partir des données horaires Salesforce.

## Visualisation des données

Deux graphiques ont été réalisés pour la borne `MRK-001`, sur laquelle une surchauffe a été injectée :

- **Température :** évolution avant et après le déclenchement de la panne, avec visualisation du seuil critique de 65 °C.
- **Énergie :** évolution du compteur d'énergie avant et après la panne.

La simulation a montré une température maximale de **106 °C** sur `MRK-001`, tandis que son compteur d'énergie restait constant.

## Contrôles de cohérence

Des vérifications ont été ajoutées pour identifier les valeurs hors des plages attendues.

| Contrôle | Anomalies détectées |
|---|---:|
| Température supérieure à 120 °C | 0 |
| Température inférieure à −20 °C | 0 |
| Tension négative | 0 |
| Tension supérieure à 300 V | 0 |
| Énergie cumulée négative | 0 |
| Mesures sans température | 0 |

Ces contrôles vérifient la cohérence numérique des mesures, mais ne garantissent pas leur réalisme physique.

## Limites rencontrées

### 1. Couverture temporelle insuffisante

Lors de la dernière vérification enregistrée, l'historique couvrait **1 h 15 min 34 s**.

Cette durée reste insuffisante pour calculer des indicateurs représentatifs sur 24 heures ou 30 jours.

Les valeurs calculées correspondent donc à la période effectivement observée, et non aux fenêtres temporelles complètes définies dans le contrat IA.

### 2. Agrégation horaire et qualité des données

Le simulateur produit normalement une mesure brute toutes les 30 secondes, soit environ 120 mesures par heure et par borne.

Le contrôle de couverture a montré :

- 15 bornes analysées ;
- 2 heures calendaires contenant des mesures par borne lors du contrôle ;
- aucune heure complète estimée selon le seuil de 120 mesures brutes ;
- une couverture de 24 heures insuffisante pour toutes les bornes.

Le champ `nb_mesures_24h` est actuellement calculé à partir des heures contenant des mesures brutes. Il ne représente donc pas encore le nombre réel d'agrégats `Mesure_Borne__c` disponibles dans Salesforce.

### 3. Seuil minimal pour la prédiction

Selon le contrat API IA §5.3, lorsqu'une borne possède moins de **6 mesures horaires disponibles sur 24 heures**, l'API ne calcule pas de score.

Elle doit alors retourner :

- `score_risque: null`
- `niveau: "INDETERMINE"`
- un avertissement concernant l'insuffisance des données.

Avec seulement deux heures contenant des mesures brutes par borne lors du contrôle, aucune borne ne satisfait actuellement ce seuil minimal.

Cette conclusion repose sur l'estimation de couverture du notebook. Les véritables agrégats horaires devront être vérifiés avant l'utilisation du modèle.

### 4. Différences avec le contrat IA

L'indicateur `nb_pannes_30j` compte provisoirement les événements `Faulted`, alors que le contrat attend le nombre de tickets de panne créés dans Salesforce.

L'indicateur `jours_depuis_maintenance`, présent dans le §5.1, ne figure pas parmi les neuf indicateurs demandés dans le ticket. Les données actuelles ne permettent pas de le calculer, faute d'historique des interventions.

Les indicateurs calculés dans Python devront être harmonisés avec ceux utilisés par Salesforce avant leur utilisation pour l'entraînement et la prédiction.

### 5. Cohérence physique des mesures

La température de `MRK-001` continue d'augmenter après le passage de la borne à l'état `Faulted`, jusqu'à atteindre 106 °C.

Ce comportement peut s'expliquer par l'injection de surchauffe du ticket VC-76, mais son réalisme doit être vérifié avec l'équipe responsable du modèle physique VC-75.

Le calcul de l'énergie repose également sur l'hypothèse d'un compteur cumulatif continu, sans réinitialisation.

## Exécution du notebook

### 1. Prérequis

- Python 3 installé.
- Visual Studio Code avec les extensions Python et Jupyter.
- Un environnement virtuel Python `.venv` à la racine du projet.
- Des fichiers `historique_*.csv` disponibles dans `simulator/data/`.

Si l'environnement virtuel n'existe pas encore, le créer depuis la racine du projet :

```powershell
python -m venv .venv
```

### 2. Installation des bibliothèques

Depuis un terminal PowerShell ouvert à la racine de `voltcare`, exécuter :

```powershell
.\.venv\Scripts\python.exe -m pip install pandas matplotlib ipykernel
```

Bibliothèques utilisées :

| Bibliothèque | Utilisation |
|---|---|
| `pandas` | Chargement des CSV, traitement des données et calcul des indicateurs |
| `matplotlib` | Création des graphiques de température et d'énergie |
| `ipykernel` | Exécution des cellules Python dans le notebook Jupyter |

Il n'est pas nécessaire d'activer manuellement l'environnement virtuel : les commandes utilisent directement son interpréteur Python.

Pour vérifier l'installation :

```powershell
.\.venv\Scripts\python.exe -c "import pandas, matplotlib, ipykernel; print('Bibliotheques OK')"
```

### 3. Lancement du notebook

Dans VS Code, ouvrir :

```text
ai/notebooks/01-exploration-historique.ipynb
```

Sélectionner le kernel Python correspondant à `.venv`, puis cliquer sur **Run All** pour exécuter les cellules dans l'ordre.

Le notebook affiche :

- Le tableau des neuf indicateurs pour les 15 bornes.
- Les graphiques de température et d'énergie.
- Les contrôles de cohérence.
- La couverture temporelle des historiques.
- Une estimation de la complétude des mesures horaires.

### 4. Actualisation des résultats

Après une nouvelle collecte, utiliser **Restart Kernel**, puis **Run All** afin de recharger les fichiers CSV et de recalculer les indicateurs.

Les résultats dépendent de la période couverte par les fichiers historiques présents dans `simulator/data/`.

## Bilan

Le notebook permet de charger les historiques disponibles, de calculer les neuf indicateurs demandés pour les 15 bornes et de visualiser un scénario de panne.

Les contrôles numériques réalisés n'ont pas révélé d'anomalies dans les plages vérifiées.

Cependant, **les données actuellement disponibles ne satisfont pas les exigences temporelles et de qualité nécessaires à une prédiction fiable**.

Les prochaines étapes à coordonner avec l'équipe concernent l'allongement de la collecte, la validation du modèle physique VC-75, la disponibilité des agrégats horaires et l'harmonisation des indicateurs avec le contrat API IA.

Le notebook constitue donc un livrable d'exploration et de préparation des données, mais pas encore un jeu d'entraînement validé pour le Sprint 6.