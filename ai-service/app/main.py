
import os
import secrets
from pathlib import Path

from dotenv import load_dotenv
from fastapi import FastAPI, Header, HTTPException, Depends

from app.schemas import (
    HealthResponse,
    PredictRequest,
    PredictResponse,
    BorneResult,
)

# Charger le fichier .env
ENV_PATH = Path(__file__).resolve().parents[1] / ".env"
load_dotenv(ENV_PATH)

API_KEY = os.getenv("API_KEY")

# Application FastAPI
app = FastAPI(
    title="VoltCare AI Service",
    description="API de prédiction des risques de panne des bornes",
    version="1.0.0",
)

MODEL_VERSION = os.getenv("MODEL_VERSION", "mock-1.0")

# Faux modèle disponible pour les tests
modele_charge = True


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


# Faux calcul de prédiction (temporaire)
def predire_risque(borne):
    contributions = {
        "temperature_max_1h": min(
            max(0, (borne.temperature_max_1h - 60) * 1.5), 35
        ),
        "temperature_max_24h": min(
            max(0, (borne.temperature_max_24h - 50) * 0.5), 20
        ),
        "nb_pannes_30j": min(borne.nb_pannes_30j * 8, 24),
        "age_mois": borne.age_mois / 240 * 10,
        "jours_depuis_maintenance": min(
            borne.jours_depuis_maintenance / 30, 10
        ),
        "tension_moy_24h": min(
            abs(borne.tension_moy_24h - 230) * 0.3, 10
        ),
    }

    score = min(100, round(sum(contributions.values())))

    if score < 40:
        niveau = "FAIBLE"
    elif score <= 70:
        niveau = "MOYEN"
    else:
        niveau = "ELEVE"

    facteurs = [
        nom
        for nom, valeur in sorted(
            contributions.items(),
            key=lambda item: item[1],
            reverse=True,
        )
        if valeur > 0
    ][:3]

    if not facteurs:
        facteurs = ["age_mois"]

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
    resultats = []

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
