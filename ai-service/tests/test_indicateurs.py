from datetime import datetime, timedelta, timezone
from pathlib import Path
import sys
import json
import pytest

# Permet d'importer indicateurs.py depuis le dossier ai-service
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from indicateurs import calculer_indicateurs


def test_calcul_des_10_indicateurs():
    """Vérifie les 10 indicateurs sur une borne fictive."""

    date_calcul = "2026-12-01T00:05:00Z"
    debut = datetime(2026, 11, 30, tzinfo=timezone.utc)

    # 25 compteurs horaires pour couvrir exactement 24 heures
    mesures_horaires = []

    for i in range(25):
        fin = debut + timedelta(hours=i)

        mesures_horaires.append({
            "Code_Borne__c": "MRK-001",
            "Periode_Fin__c": fin.isoformat(),
            "Temperature_Moy_C__c": 40.0,
            "Temperature_Max_C__c": 50.0,
            "Tension_Moy_V__c": 230.0,
            "Energie_Wh__c": 1000 + i * 100,
        })

    # Deux pannes, deux réparations et deux sessions terminées
    evenements = [
        {
            "code_borne": "MRK-001",
            "type": "status",
            "statut": "Faulted",
            "horodatage": "2026-11-10T10:00:00Z",
        },
        {
            "code_borne": "MRK-001",
            "type": "status",
            "statut": "Available",
            "horodatage": "2026-11-10T12:00:00Z",
        },
        {
            "code_borne": "MRK-001",
            "type": "status",
            "statut": "Faulted",
            "horodatage": "2026-11-20T11:00:00Z",
        },
        {
            "code_borne": "MRK-001",
            "type": "status",
            "statut": "Available",
            "horodatage": "2026-11-21T13:00:00Z",
        },
        {
            "code_borne": "MRK-001",
            "type": "session/stop",
            "horodatage": "2026-11-30T12:00:00Z",
        },
        {
            "code_borne": "MRK-001",
            "type": "session/stop",
            "horodatage": "2026-11-30T18:00:00Z",
        },
    ]

    tickets = [

        {"code_borne": "MRK-001", "type": "Panne",

         "date_creation": "2026-11-10T10:00:00Z", "date_cloture": "2026-11-10T12:00:00Z"},

        {"code_borne": "MRK-001", "type": "Panne",

         "date_creation": "2026-11-20T11:00:00Z", "date_cloture": "2026-11-21T13:00:00Z"},

    ]

    resultat = calculer_indicateurs(
        code_borne="MRK-001",
        date_calcul=date_calcul,
        date_mise_en_service="2026-06-01",
        mesures_horaires=mesures_horaires,
        evenements=evenements, tickets=tickets,
    )

    attendu = {
        "code_borne": "MRK-001",
        "age_mois": 6,
        "temperature_moy_24h": 40.0,
        "temperature_max_24h": 50.0,
        "temperature_max_1h": 50.0,
        "tension_moy_24h": 230.0,
        "energie_24h_kwh": 2.4,
        "nb_sessions_24h": 2,
        "nb_pannes_30j": 2,
        "jours_depuis_maintenance": 10,
        "nb_mesures_24h": 24,
    }

    assert resultat == attendu
# Charger les cas de référence depuis le fichier JSON
CHEMIN_JSON = Path(__file__).with_name(
    "exemples_indicateurs.json"
)

with open(CHEMIN_JSON, encoding="utf-8") as fichier:
    CAS_REFERENCE = json.load(fichier)["cas"]


@pytest.mark.parametrize(
    "cas",
    CAS_REFERENCE,
    ids=lambda cas: cas["nom"]
)
def test_indicateurs_depuis_json(cas):
    """Compare les indicateurs calculés aux valeurs attendues."""

    resultat = calculer_indicateurs(
        code_borne=cas["code_borne"],
        date_calcul=cas["date_calcul"],
        date_mise_en_service=cas["date_mise_en_service"],
        mesures_horaires=cas["mesures_horaires"],
        evenements=cas["evenements"], tickets=cas["tickets"],)

    assert resultat == cas["attendu"]