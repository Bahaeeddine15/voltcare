
from datetime import datetime, timezone

import pytest

from gateway.agregation import AgregateurMesures


def mesure(horodatage, energie, puissance, temperature, tension):
    return {
        "version": "1.0",
        "message_id": "id-" + horodatage,
        "code_borne": "MRK-001",
        "horodatage": horodatage,
        "connecteur_id": 1,
        "transaction_id": 123,
        "energie_wh": energie,
        "puissance_w": puissance,
        "tension_v": tension,
        "courant_a": 10,
        "temperature_c": temperature,
    }


def test_agregation_calculs_corrects():
    agregateur = AgregateurMesures(intervalle_minutes=1)

    agregateur.ajouter(
        mesure("2026-12-04T10:00:10Z", 1000, 100, 30, 220)
    )
    agregateur.ajouter(
        mesure("2026-12-04T10:00:20Z", 1100, 200, 40, 230)
    )
    agregateur.ajouter(
        mesure("2026-12-04T10:00:30Z", 1200, 300, 50, 240)
    )

    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)
    evenements = agregateur.finaliser_periodes_terminees(maintenant)

    assert len(evenements) == 1

    evenement = evenements[0]

    assert evenement["Type__c"] == "MESURE_AGREGEE"
    assert evenement["Code_Borne__c"] == "MRK-001"
    assert evenement["Nb_Mesures__c"] == 3
    assert evenement["Energie_Wh__c"] == 1200
    assert evenement["Puissance_Moy_W__c"] == 200
    assert evenement["Temperature_Moy_C__c"] == 40
    assert evenement["Temperature_Max_C__c"] == 50
    assert evenement["Tension_Moy_V__c"] == 230
    assert evenement["Message_Id__c"]


def test_energie_derniere_valeur_chronologique():
    agregateur = AgregateurMesures(intervalle_minutes=1)

    # Messages intentionally arrive out of chronological order.
    agregateur.ajouter(
        mesure("2026-12-04T10:00:40Z", 1200, 200, 30, 220)
    )
    agregateur.ajouter(
        mesure("2026-12-04T10:00:10Z", 1000, 100, 20, 210)
    )

    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)
    evenement = agregateur.finaliser_periodes_terminees(maintenant)[0]

    assert evenement["Energie_Wh__c"] == 1200


def test_periodes_independantes_par_borne():
    agregateur = AgregateurMesures(intervalle_minutes=1)

    message_1 = mesure("2026-12-04T10:00:10Z", 1000, 100, 30, 220)
    message_2 = mesure("2026-12-04T10:00:20Z", 2000, 200, 40, 230)
    message_2["code_borne"] = "CAS-001"

    agregateur.ajouter(message_1)
    agregateur.ajouter(message_2)

    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)
    evenements = agregateur.finaliser_periodes_terminees(maintenant)

    assert len(evenements) == 2
    assert {e["Code_Borne__c"] for e in evenements} == {
        "MRK-001",
        "CAS-001",
    }


def test_periode_non_terminee_non_finalisee():
    agregateur = AgregateurMesures(intervalle_minutes=1)

    agregateur.ajouter(
        mesure("2026-12-04T10:00:10Z", 1000, 100, 30, 220)
    )

    maintenant = datetime(2026, 12, 4, 10, 0, 30, tzinfo=timezone.utc)

    assert agregateur.finaliser_periodes_terminees(maintenant) == []


def test_periode_finalisee_une_seule_fois():
    agregateur = AgregateurMesures(intervalle_minutes=1)

    agregateur.ajouter(
        mesure("2026-12-04T10:00:10Z", 1000, 100, 30, 220)
    )

    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)

    assert len(agregateur.finaliser_periodes_terminees(maintenant)) == 1
    assert agregateur.finaliser_periodes_terminees(maintenant) == []


def test_intervalle_invalide():
    with pytest.raises(ValueError):
        AgregateurMesures(intervalle_minutes=0)


def test_ajouts_et_finalisations_en_parallele_sans_perte():
    """Le thread MQTT ajoute pendant que le thread d'agrégation finalise."""
    import threading
    from datetime import datetime, timedelta, timezone

    from gateway.agregation import AgregateurMesures

    agregateur = AgregateurMesures(intervalle_minutes=1)
    debut = datetime(2026, 12, 5, 10, 0, tzinfo=timezone.utc)
    nb_messages = 3000
    envoyes = []
    termine = threading.Event()

    def finaliser_en_boucle():
        while not termine.is_set():
            envoyes.extend(agregateur.finaliser_periodes_terminees(debut + timedelta(hours=2)))
        envoyes.extend(agregateur.finaliser_periodes_terminees(debut + timedelta(hours=2)))

    thread = threading.Thread(target=finaliser_en_boucle)
    thread.start()
    for i in range(nb_messages):
        horodatage = (debut + timedelta(seconds=i % 3600)).isoformat().replace("+00:00", "Z")
        agregateur.ajouter({
            "code_borne": f"MRK-00{1 + i % 3}", "horodatage": horodatage,
            "energie_wh": 1000 + i, "puissance_w": 7000.0,
            "temperature_c": 40.0, "tension_v": 230.0,
        })
    termine.set()
    thread.join()

    assert sum(e["Nb_Mesures__c"] for e in envoyes) == nb_messages
