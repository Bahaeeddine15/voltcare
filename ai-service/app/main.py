import logging
import os
import secrets
from pathlib import Path

import joblib
import pandas as pd
from dotenv import load_dotenv
from fastapi import FastAPI, Header, HTTPException, Depends

from app.schemas import (
    HealthResponse,
    PredictRequest,
    PredictResponse,
    BorneResult,
)

# Configuration du journal
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

# Chargement du fichier .env
ENV_PATH = Path(__file__).resolve().parents[1] / ".env"
load_dotenv(ENV_PATH)

API_KEY = os.getenv("API_KEY")

# Application FastAPI
app = FastAPI(
    title="VoltCare AI Service",
    description="API de prédiction des risques de panne des bornes",
    version="1.0.0",
)

# Chemin du modèle entraîné
MODEL_PATH = (
    Path(__file__).resolve().parents[1]
    / "modele"
    / "modele_pannes.joblib"
)

# Variables du modèle
artefact_modele = None
modele = None
FEATURES = []
BASELINE = {}
RISK_THRESHOLDS = {}
POSITIVE_CLASS_INDEX = None

MODEL_VERSION = "indisponible"
modele_charge = False


# Chargement du modèle au démarrage du service
def charger_modele():
    global artefact_modele
    global modele
    global FEATURES
    global BASELINE
    global RISK_THRESHOLDS
    global POSITIVE_CLASS_INDEX
    global MODEL_VERSION
    global modele_charge

    try:
        artefact = joblib.load(MODEL_PATH)

        if not isinstance(artefact, dict):
            raise ValueError("Format d'artefact invalide")

        modele_local = artefact["model"]
        features_local = artefact["features"]
        baseline_local = artefact["baseline"]
        seuils_locaux = artefact["risk_thresholds"]
        version_locale = artefact["version_modele"]

        if not features_local or not isinstance(features_local, list):
            raise ValueError("Liste de features invalide")

        if not all(feature in baseline_local for feature in features_local):
            raise ValueError("Baseline incomplète")

        if "faible_max" not in seuils_locaux:
            raise ValueError("Seuil faible manquant")

        if "moyen_max" not in seuils_locaux:
            raise ValueError("Seuil moyen manquant")

        classes = list(modele_local.classes_)

        if 1 not in classes:
            raise ValueError("Classe positive 1 absente du modèle")

        artefact_modele = artefact
        modele = modele_local
        FEATURES = features_local
        BASELINE = baseline_local
        RISK_THRESHOLDS = seuils_locaux
        POSITIVE_CLASS_INDEX = classes.index(1)
        MODEL_VERSION = version_locale
        modele_charge = True

        logger.info(
            "Modèle chargé avec succès : %s",
            MODEL_VERSION,
        )

    except Exception:
        artefact_modele = None
        modele = None
        FEATURES = []
        BASELINE = {}
        RISK_THRESHOLDS = {}
        POSITIVE_CLASS_INDEX = None
        MODEL_VERSION = "indisponible"
        modele_charge = False

        logger.exception("Impossible de charger le modèle IA")


# Chargement à l'import du module
charger_modele()


# Vérification de la clé API
def verifier_cle_api(
    x_api_key: str | None = Header(default=None, alias="X-API-Key")
):
    if not API_KEY:
        raise HTTPException(
            status_code=500,
            detail="Erreur interne",
        )

    if not x_api_key or not secrets.compare_digest(x_api_key, API_KEY):
        raise HTTPException(
            status_code=401,
            detail="Clé API invalide",
        )


# Calcul des facteurs d'influence locale
def calculer_facteurs(observation, probabilite_initiale):
    influences = []

    for feature in FEATURES:
        observation_modifiee = observation.copy()
        observation_modifiee[feature] = BASELINE[feature]

        df_modifie = pd.DataFrame(
            [observation_modifiee],
            columns=FEATURES,
        )

        probabilite_modifiee = modele.predict_proba(
            df_modifie
        )[0, POSITIVE_CLASS_INDEX]

        influence = abs(
            probabilite_initiale - probabilite_modifiee
        )

        influences.append((feature, influence))

    influences.sort(
        key=lambda item: item[1],
        reverse=True,
    )

    # On conserve les influences non nulles, comme à l'entraînement.
    facteurs = [
        feature
        for feature, influence in influences[:3]
        if influence > 0
    ]

    # Le schéma API exige au moins un facteur pour un score calculé.
    # Si toutes les influences sont nulles, on retourne le facteur
    # ayant la sensibilité la plus élevée (même si elle vaut zéro).
    if not facteurs and influences:
        facteurs = [influences[0][0]]

    return facteurs


# Prédiction avec le véritable modèle Random Forest
def predire_risque(borne):
    observation = borne.model_dump(exclude={"code_borne"})

    df = pd.DataFrame(
        [observation],
        columns=FEATURES,
    )

    probabilite = modele.predict_proba(
        df
    )[0, POSITIVE_CLASS_INDEX]

    score = max(
        0,
        min(100, round(probabilite * 100)),
    )

    if score <= RISK_THRESHOLDS["faible_max"]:
        niveau = "FAIBLE"
    elif score <= RISK_THRESHOLDS["moyen_max"]:
        niveau = "MOYEN"
    else:
        niveau = "ELEVE"

    facteurs = calculer_facteurs(
        observation,
        probabilite,
    )

    return BorneResult(
        code_borne=borne.code_borne,
        score_risque=score,
        niveau=niveau,
        facteurs=facteurs,
        avertissement=None,
    )


# Endpoint Health
@app.get("/v1/health", response_model=HealthResponse)
def health():
    return HealthResponse(
        statut="ok",
        version_modele=MODEL_VERSION,
        modele_charge=modele_charge,
    )


# Endpoint de prédiction
@app.post(
    "/v1/predict",
    response_model=PredictResponse,
)
def predict(
    request: PredictRequest,
    _: None = Depends(verifier_cle_api),
):
    if not modele_charge:
        raise HTTPException(
            status_code=503,
            detail="Modèle indisponible",
        )

    resultats = []

    try:
        for borne in request.bornes:

            # Données insuffisantes : moins de 6 mesures
            if borne.nb_mesures_24h < 6:
                resultat = BorneResult(
                    code_borne=borne.code_borne,
                    score_risque=None,
                    niveau="INDETERMINE",
                    facteurs=[],
                    avertissement=(
                        f"Données incomplètes : "
                        f"{borne.nb_mesures_24h} mesures sur 24"
                    ),
                )

            else:
                resultat = predire_risque(borne)

            resultats.append(resultat)

        return PredictResponse(
            version_modele=MODEL_VERSION,
            resultats=resultats,
        )

    except Exception:
        logger.exception("Erreur pendant la prédiction IA")
        raise HTTPException(
            status_code=500,
            detail="Erreur interne",
        )
