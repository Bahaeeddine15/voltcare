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

## Déploiement Azure App Service

L'API est déployée sur Azure App Service Linux avec Python 3.13 :

| Paramètre | Valeur |
|---|---|
| Application | `voltcare-ai-gi5` |
| Groupe de ressources | `rg-voltcare-ai` |
| Région | Belgium Central |
| Plan | Basic B1 |
| Always On | Activé |
| URL de base | https://voltcare-ai-gi5-dthed0d8ambjdwa8.belgiumcentral-01.azurewebsites.net |

Cette URL est la base à utiliser pour le Named Credential `VoltCare_IA`
(ou la Remote Site Setting si elle est encore utilisée) au sprint 6. Le chemin
de santé est `/v1/health` et le chemin de prédiction est `/v1/predict`.

### Paramètres de l'App Service

Dans **Configuration → Paramètres de l'application**, configurer `API_KEY`
avec une clé générée pour l'environnement Azure. Ne jamais mettre cette clé
dans Git, dans le ZIP de déploiement, dans une commande ou dans ce README.
`SCM_DO_BUILD_DURING_DEPLOYMENT` doit être défini à `1` afin qu'Oryx installe
les dépendances de `requirements.txt` pendant le déploiement.

La commande de démarrage configurée dans **Configuration → Paramètres
généraux** est :

```text
python startup.py
```

La version du modèle retournée par l'API est lue depuis l'artefact entraîné
`modele/modele_pannes.joblib`. Un paramètre d'application `MODEL_VERSION`
n'est pas nécessaire pour cette version du code.

### Construire et déployer

Prérequis : Azure CLI installée, accès à l'abonnement Azure for Students et
connexion avec `az login`. Depuis PowerShell, exécuter :

```powershell
cd ai-service
python .\make_deploy_zip.py
az webapp deploy `
  --resource-group rg-voltcare-ai `
  --name voltcare-ai-gi5 `
  --src-path ..\ai-service-deploy.zip `
  --type zip
```

Le script crée `ai-service-deploy.zip` à la racine du dépôt. Il place
`app/`, `modele/`, `requirements.txt` et `startup.py` directement à la racine
de l'archive, sans inclure l'environnement virtuel ni les caches Python.
Le déploiement ZIP utilise le build Oryx activé dans les paramètres de
l'App Service.

Après le déploiement, vérifier
`https://voltcare-ai-gi5-dthed0d8ambjdwa8.belgiumcentral-01.azurewebsites.net/v1/health`.
L'endpoint doit répondre HTTP 200 avec `statut: "ok"` et `modele_charge: true`.

### Vérification Postman

Importer `postman/VoltCare-IA.postman_collection.json`, puis sélectionner ou
créer un environnement Postman avec les variables :

| Variable | Valeur |
|---|---|
| `base_url` | `https://voltcare-ai-gi5-dthed0d8ambjdwa8.belgiumcentral-01.azurewebsites.net` |
| `api_key` | La valeur de `API_KEY` définie dans les paramètres Azure |

Exécuter les cinq requêtes de la collection : health (200), prédiction
nominale (200), prédiction sans clé (401), corps invalide (422) et données
insuffisantes (200, niveau `INDETERMINE`). Garder la clé dans les valeurs
locales de Postman et ne pas exporter ni partager un environnement qui la
contient.
