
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


# --- Performance et lot (contrat §6 : réponse visée < 2 s) ---------------------

def _borne_variee(i, nb_mesures=24):
    borne = creer_borne(code=f"MRK-{i:03d}", nb_mesures=nb_mesures)
    borne["temperature_max_1h"] = 50 + (i % 20)
    borne["tension_moy_24h"] = 222 + (i % 15)
    borne["jours_depuis_maintenance"] = i % 30
    return borne


def test_50_bornes_en_moins_de_2_secondes():
    import time

    requete = creer_requete([_borne_variee(i) for i in range(1, 51)])
    debut = time.perf_counter()
    response = client.post(
        "/v1/predict", json=requete, headers={"X-API-Key": TEST_API_KEY}
    )
    duree = time.perf_counter() - debut

    assert response.status_code == 200
    assert len(response.json()["resultats"]) == 50
    assert duree < 2.0, f"{duree:.2f} s pour 50 bornes"


def test_lot_identique_a_un_appel_par_borne():
    """Le calcul groupé donne exactement le résultat d'un appel par borne."""
    bornes = [_borne_variee(i) for i in range(1, 9)]
    groupe = client.post(
        "/v1/predict", json=creer_requete(bornes), headers={"X-API-Key": TEST_API_KEY}
    ).json()["resultats"]
    un_par_un = [
        client.post(
            "/v1/predict", json=creer_requete([b]), headers={"X-API-Key": TEST_API_KEY}
        ).json()["resultats"][0]
        for b in bornes
    ]
    assert groupe == un_par_un


def test_ordre_conserve_avec_bornes_indeterminees_au_milieu():
    bornes = [
        _borne_variee(1),
        _borne_variee(2, nb_mesures=3),
        _borne_variee(3),
        _borne_variee(4, nb_mesures=0),
        _borne_variee(5),
    ]
    resultats = client.post(
        "/v1/predict", json=creer_requete(bornes), headers={"X-API-Key": TEST_API_KEY}
    ).json()["resultats"]

    assert [r["code_borne"] for r in resultats] == [b["code_borne"] for b in bornes]
    assert [r["niveau"] == "INDETERMINE" for r in resultats] == [
        False, True, False, True, False,
    ]
    assert all(r["score_risque"] is not None for r in resultats if r["niveau"] != "INDETERMINE")


def test_facteurs_sont_des_indicateurs_du_modele():
    resultats = client.post(
        "/v1/predict",
        json=creer_requete([_borne_variee(i) for i in range(1, 11)]),
        headers={"X-API-Key": TEST_API_KEY},
    ).json()["resultats"]
    for resultat in resultats:
        assert set(resultat["facteurs"]) <= set(main.FEATURES)


def test_modele_reel_charge():
    response = client.get("/v1/health").json()
    assert response["modele_charge"] is True
    assert response["version_modele"] != "mock-1.0"
