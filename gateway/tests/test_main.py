import json
import logging

from gateway.main import GatewayProcessor


def test_message_invalide_est_journalise_et_ignore(caplog):
    passerelle = GatewayProcessor()

    with caplog.at_level(logging.WARNING):
        resultat = passerelle.traiter(
            "voltcare/bornes/MRK-001/status", b'{"message_id":'
        )

    assert resultat is None
    assert "invalide, ignoré" in caplog.text
    assert passerelle.file_evenements.empty()


def test_doublon_est_ignore(exemples_contrat):
    passerelle = GatewayProcessor()
    message = exemples_contrat["status"]
    payload = json.dumps(message).encode()
    topic = "voltcare/bornes/MRK-001/status"

    premier = passerelle.traiter(topic, payload)
    doublon = passerelle.traiter(topic, payload)

    assert premier is not None
    assert doublon is None
    assert passerelle.file_evenements.qsize() == 1


def test_meter_et_heartbeat_valides_ne_sont_pas_envoyes_directement(
    exemples_contrat,
):
    passerelle = GatewayProcessor()
    heartbeat = {
        "version": "1.0",
        "message_id": "e1f2a3b4-c5d6-4e7f-8a9b-0c1d2e3f4a5b",
        "code_borne": "CAS-004",
        "horodatage": "2026-11-29T15:15:44Z",
    }

    assert passerelle.traiter(
        "voltcare/bornes/MRK-001/meter",
        json.dumps(exemples_contrat["meter"]),
    ) is None
    assert passerelle.traiter(
        "voltcare/bornes/CAS-004/heartbeat",
        json.dumps(heartbeat),
    ) is None
    assert passerelle.file_evenements.empty()


def test_message_invalide_est_republie_sur_voltcare_erreurs():
    republies = []
    passerelle = GatewayProcessor(
        sur_message_invalide=lambda topic, payload: republies.append((topic, payload))
    )

    payload = b'{"message_id":'
    passerelle.traiter("voltcare/bornes/MRK-001/status", payload)

    assert republies == [("voltcare/bornes/MRK-001/status", payload)]


def test_message_valide_non_republie(exemples_contrat):
    republies = []
    passerelle = GatewayProcessor(sur_message_invalide=lambda *a: republies.append(a))
    passerelle.traiter(
        "voltcare/bornes/MRK-001/status", json.dumps(exemples_contrat["status"])
    )
    assert republies == []
