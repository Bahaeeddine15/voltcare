
import pytest
from fastapi.testclient import TestClient

from app import main

client = TestClient(main.app)

TEST_API_KEY = "test-api-key"


@pytest.fixture(autouse=True)
def configurer_cle_api(monkeypatch):
    # Utiliser une clé réservée aux tests
    monkeypatch.setattr(main, "API_KEY", TEST_API_KEY)


def creer_borne(code="BORNE-001", nb_mesures=24):
    return {
        "code_borne": code,
        "age_mois": 24,
        "temperature_moy_24h": 35,
        "temperature_max_24h": 55,
        "temperature_max_1h": 65,
        "tension_moy_24h": 230,
        "energie_24h_kwh": 45,
        "nb_sessions_24h": 12,
        "nb_pannes_30j": 2,
        "jours_depuis_maintenance": 60,
        "nb_mesures_24h": nb_mesures,
    }


def creer_requete(bornes):
    return {
        "date_calcul": "2026-12-04T10:00:00Z",
        "bornes": bornes,
    }


def test_predict_nominal():
    response = client.post(
        "/v1/predict",
        json=creer_requete([creer_borne()]),
        headers={"X-API-Key": TEST_API_KEY},
    )

    assert response.status_code == 200

    resultat = response.json()["resultats"][0]

    assert resultat["code_borne"] == "BORNE-001"
    assert isinstance(resultat["score_risque"], int)
    assert 0 <= resultat["score_risque"] <= 100
    assert resultat["niveau"] in ["FAIBLE", "MOYEN", "ELEVE"]
    assert 1 <= len(resultat["facteurs"]) <= 3
    assert resultat["avertissement"] is None


def test_api_key_absente():
    response = client.post(
        "/v1/predict",
        json=creer_requete([creer_borne()]),
    )

    assert response.status_code == 401
    assert response.json() == {"detail": "Clé API invalide"}


def test_api_key_invalide():
    response = client.post(
        "/v1/predict",
        json=creer_requete([creer_borne()]),
        headers={"X-API-Key": "mauvaise-cle"},
    )

    assert response.status_code == 401
    assert response.json() == {"detail": "Clé API invalide"}


def test_requete_invalide():
    borne = creer_borne()
    borne["nb_mesures_24h"] = 25

    response = client.post(
        "/v1/predict",
        json=creer_requete([borne]),
        headers={"X-API-Key": TEST_API_KEY},
    )

    assert response.status_code == 422


def test_donnees_insuffisantes():
    response = client.post(
        "/v1/predict",
        json=creer_requete([creer_borne(nb_mesures=5)]),
        headers={"X-API-Key": TEST_API_KEY},
    )

    assert response.status_code == 200

    resultat = response.json()["resultats"][0]

    assert resultat["score_risque"] is None
    assert resultat["niveau"] == "INDETERMINE"
    assert resultat["facteurs"] == []
    assert resultat["avertissement"] == (
        "Données incomplètes : 5 mesures sur 24"
    )


def test_plusieurs_bornes():
    bornes = [
        creer_borne("BORNE-001", 24),
        creer_borne("BORNE-002", 5),
    ]

    response = client.post(
        "/v1/predict",
        json=creer_requete(bornes),
        headers={"X-API-Key": TEST_API_KEY},
    )

    assert response.status_code == 200

    resultats = response.json()["resultats"]

    assert len(resultats) == 2
    assert resultats[0]["code_borne"] == "BORNE-001"
    assert resultats[0]["score_risque"] is not None
    assert resultats[1]["code_borne"] == "BORNE-002"
    assert resultats[1]["niveau"] == "INDETERMINE"


def test_health_sans_cle_api():
    response = client.get("/v1/health")

    assert response.status_code == 200
    assert response.json()["statut"] == "ok"
    assert response.json()["modele_charge"] is True
