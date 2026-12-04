
from datetime import timedelta
from typing import Literal

from pydantic import (
    AwareDatetime,
    BaseModel,
    Field,
    field_validator,
    model_validator,
)
# ============================================================
# schemas.py définit la structure et la validation des données entrantes ET sortantes de l'API.
# ============================================================


# ============================================================
# 1. Données d'entrée : une borne
# ============================================================

class BorneInput(BaseModel):
    code_borne: str

    age_mois: int = Field(strict=True, ge=0, le=240)

    temperature_moy_24h: float = Field(ge=-20, le=120)
    temperature_max_24h: float = Field(ge=-20, le=120)
    temperature_max_1h: float = Field(ge=-20, le=120)

    tension_moy_24h: float = Field(ge=0, le=300)

    energie_24h_kwh: float = Field(ge=0)

    nb_sessions_24h: int = Field(strict=True, ge=0)
    nb_pannes_30j: int = Field(strict=True, ge=0)
    jours_depuis_maintenance: int = Field(strict=True, ge=0)

    nb_mesures_24h: int = Field(strict=True, ge=0, le=24)


# ============================================================
# 2. Requête POST /v1/predict
# ============================================================

class PredictRequest(BaseModel):
    date_calcul: AwareDatetime

    bornes: list[BorneInput] = Field(
        min_length=1,
        max_length=50,
    )

    @field_validator("date_calcul")
    @classmethod
    def verifier_date_utc(cls, value):
        if value.utcoffset() != timedelta(0):
            raise ValueError("date_calcul doit être en UTC")

        return value


# ============================================================
# 3. Résultat de prédiction pour une borne
# ============================================================

class BorneResult(BaseModel):
    code_borne: str

    score_risque: int | None = Field(
        default=None,
        strict=True,
        ge=0,
        le=100,
    )

    niveau: Literal[
        "FAIBLE",
        "MOYEN",
        "ELEVE",
        "INDETERMINE",
    ]

    facteurs: list[str] = Field(max_length=3)

    avertissement: str | None = None

    @model_validator(mode="after")
    def verifier_coherence_resultat(self):
        # Cas où la borne n'a pas pu être évaluée
        if self.score_risque is None:
            if self.niveau != "INDETERMINE":
                raise ValueError(
                    "Un score null doit avoir le niveau INDETERMINE"
                )

            if not self.avertissement:
                raise ValueError(
                    "Un avertissement est obligatoire si le score est null"
                )

            if self.facteurs:
                raise ValueError(
                    "Aucun facteur ne doit être retourné sans score"
                )

            return self

        # Cas où la borne a été évaluée
        if self.avertissement is not None:
            raise ValueError(
                "Une borne évaluée ne doit pas avoir d'avertissement"
            )

        if not 1 <= len(self.facteurs) <= 3:
            raise ValueError(
                "Une borne évaluée doit avoir entre 1 et 3 facteurs"
            )

        score = self.score_risque

        if score < 40:
            niveau_attendu = "FAIBLE"
        elif score <= 70:
            niveau_attendu = "MOYEN"
        else:
            niveau_attendu = "ELEVE"

        if self.niveau != niveau_attendu:
            raise ValueError(
                f"Le niveau doit être {niveau_attendu} "
                f"pour un score de {score}"
            )

        return self


# ============================================================
# 4. Réponse POST /v1/predict
# ============================================================

class PredictResponse(BaseModel):
    version_modele: str

    resultats: list[BorneResult] = Field(
        min_length=1,
        max_length=50,
    )


# ============================================================
# 5. Réponse GET /v1/health
# ============================================================

class HealthResponse(BaseModel):
    statut: Literal["ok"]
    version_modele: str
    modele_charge: bool
    
