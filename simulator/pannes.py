
"""Gestion des pannes du simulateur VoltCare (VC-76)."""

import os

# Codes d'erreur autorisés par le contrat MQTT §6.2.
CODES_ERREUR = {
    "NoError",
    "HighTemperature",
    "GroundFailure",
    "OverCurrentFailure",
    "OverVoltage",
    "UnderVoltage",
    "ConnectorLockFailure",
    "PowerMeterFailure",
    "EVCommunicationError",
    "InternalError",
    "OtherError",
}

# Paramètres de simulation thermique.
SEUIL_TEMPERATURE_C = 65.0
INTENSITE_SURCHAUFFE_C = 80.0

# Probabilité de panne aléatoire à chaque mesure.
# 0.0 = désactivée ; 0.001 = 0.1 % par mesure.
PROBA_PANNE = float(os.getenv("PROBA_PANNE", "0.0"))

if not 0.0 <= PROBA_PANNE <= 1.0:
    raise ValueError("PROBA_PANNE doit être comprise entre 0.0 et 1.0")

# Pannes pouvant être déclenchées aléatoirement.
CODES_PANNES_ALEATOIRES = tuple(
    code for code in CODES_ERREUR
    if code not in ("NoError", "HighTemperature")
)


def valider_code_erreur(code: str) -> None:
    """Refuse les codes d'erreur absents du contrat MQTT."""
    if code not in CODES_ERREUR or code == "NoError":
        raise ValueError(f"Code de panne invalide : {code}")


async def injecter_panne(borne, type_panne: str) -> None:
    """Injecte une surchauffe progressive ou une panne directe."""
    if borne.en_panne:
        raise ValueError(f"La borne {borne.code} est déjà en panne.")

    if type_panne.lower() == "surchauffe":
        if getattr(borne, "_surchauffe_en_cours", False):
            raise ValueError(
                f"Une surchauffe est déjà en cours sur {borne.code}."
            )

        borne._surchauffe_en_cours = True
        borne.mesures.injecter_surchauffe(INTENSITE_SURCHAUFFE_C)
        return

    valider_code_erreur(type_panne)
    await borne.passer_en_panne(type_panne)


async def surveiller_temperature(borne, temperature_c: float) -> bool:
    """Déclenche HighTemperature lorsque le seuil critique est atteint."""
    if borne.en_panne:
        borne._surchauffe_en_cours = False
        return False

    if not getattr(borne, "_surchauffe_en_cours", False):
        return False

    if temperature_c < SEUIL_TEMPERATURE_C:
        return False

    borne._surchauffe_en_cours = False

    await borne.passer_en_panne(
        "HighTemperature",
        f"Température critique : {temperature_c:.1f} °C",
    )
    return True


async def declencher_panne_aleatoire(borne) -> bool:
    """Déclenche une panne aléatoire selon PROBA_PANNE."""
    if PROBA_PANNE == 0.0:
        return False

    if borne.en_panne or getattr(borne, "_surchauffe_en_cours", False):
        return False

    # Tirage selon le générateur propre à chaque borne.
    if borne._rng.random() >= PROBA_PANNE:
        return False

    code = borne._rng.choice(CODES_PANNES_ALEATOIRES)

    await borne.passer_en_panne(
        code,
        "Panne aléatoire simulée",
    )
    return True
