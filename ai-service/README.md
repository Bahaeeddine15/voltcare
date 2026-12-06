# Service IA de prédiction des pannes (FastAPI)

API qui reçoit les indicateurs des bornes envoyés par Salesforce et renvoie
pour chacune un **score de risque de panne dans les 24 h** (0 à 100), un niveau
(`FAIBLE`, `MOYEN`, `ELEVE` ou `INDETERMINE`) et les 3 indicateurs qui pèsent le
plus.

Référence : `docs/contrat-api-ia.md`. Modèle : `docs/ia/VC-91(VC-41)_malika_entrainement_modele.md`.

| Élément | Rôle |
|---|---|
| `app/main.py` | API : `/v1/predict`, `/v1/health`, clé API, chargement du modèle |
| `app/schemas.py` | Format exact des requêtes et réponses (contrat §5) |
| `modele/modele_pannes.joblib` | Modèle Random Forest entraîné (ROC AUC 0,81 sur le test) |
| `indicateurs.py`, `construire_dataset.py` | Calcul des 10 indicateurs, dataset d'entraînement (VC-90) |
| `entrainer.py`, `EVALUATION.md` | Entraînement et rapport d'évaluation (VC-91) |

## Installation

Depuis `ai-service/`, avec Python 3.12 ou plus :

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
copy .env.example .env      # puis renseigner API_KEY
```

Les versions de `requirements.txt` sont fixées : le modèle doit être chargé
avec **la même version de scikit-learn** que celle qui l'a entraîné.

## Lancement

Depuis `ai-service/` :

```powershell
uvicorn app.main:app --reload --port 8000
```

- Documentation interactive : http://127.0.0.1:8000/docs
- Santé (sans clé) : http://127.0.0.1:8000/v1/health → `"modele_charge": true`

Exemple d'appel :

```powershell
$cle = "<la valeur de API_KEY>"
$corps = @'
{"date_calcul": "2026-12-06T10:00:00Z",
 "bornes": [{"code_borne": "MRK-001", "age_mois": 22,
   "temperature_moy_24h": 41.5, "temperature_max_24h": 63.0, "temperature_max_1h": 62.0,
   "tension_moy_24h": 226.0, "energie_24h_kwh": 95.0, "nb_sessions_24h": 30,
   "nb_pannes_30j": 3, "jours_depuis_maintenance": 5, "nb_mesures_24h": 24}]}
'@
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:8000/v1/predict -Headers @{"X-API-Key"=$cle} -ContentType "application/json" -Body $corps
```

| Cas | Réponse |
|---|---|
| Clé absente ou fausse | 401 `{"detail": "Clé API invalide"}` |
| Corps invalide | 422 |
| Moins de 6 mesures sur 24 h | 200, `score_risque: null`, `INDETERMINE` + avertissement |
| `API_KEY` non configurée sur le serveur | 500 |
| Modèle introuvable ou illisible | 503 `Modèle indisponible` |

## Performances

Toutes les bornes d'une requête sont évaluées en **un seul appel** au modèle
(score + calcul des facteurs) : environ 0,1 s pour 50 bornes, pour un objectif
de moins de 2 s (contrat §6). Un test le vérifie (`test_50_bornes_en_moins_de_2_secondes`).

## Tests

Depuis `ai-service/` :

```powershell
python -m pytest -q tests
```

## Réentraîner le modèle

Depuis la racine du dépôt (environ 4 minutes) :

```powershell
cd simulator
python generer_historique.py --jours 30 --seed 42 --sortie data/dataset_vc89
cd ..
python ai-service/construire_dataset.py --entree simulator/data/dataset_vc89 --sortie ai-service/data/dataset_vc90.csv
python ai-service/entrainer.py
```

Le dossier `simulator/data/dataset_vc89` doit être absent avant de régénérer.
Redémarrer ensuite l'API pour charger le nouveau modèle.
