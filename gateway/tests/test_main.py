import json
import logging

from gateway.main import GatewayProcessor

from datetime import datetime, timezone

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

def test_meter_est_agrege_puis_ajoute_a_la_file(exemples_contrat):
    passerelle = GatewayProcessor(intervalle_agregation_minutes=1)

    message = dict(exemples_contrat["meter"])
    message["horodatage"] = "2026-12-04T10:00:10Z"

    resultat = passerelle.traiter(
        f"voltcare/bornes/{message['code_borne']}/meter",
        json.dumps(message),
    )

    # A raw meter message must not be sent directly.
    assert resultat is None
    assert passerelle.file_evenements.empty()

    # Finalize the period after its end.
    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)
    evenements = passerelle.finaliser_periodes_terminees(maintenant)

    assert len(evenements) == 1
    assert evenements[0]["Type__c"] == "MESURE_AGREGEE"
    assert passerelle.file_evenements.qsize() == 1


def test_meter_doublon_n_est_compte_qu_une_fois(exemples_contrat):
    passerelle = GatewayProcessor(intervalle_agregation_minutes=1)

    message = dict(exemples_contrat["meter"])
    message["horodatage"] = "2026-12-04T10:00:10Z"
    payload = json.dumps(message)
    topic = f"voltcare/bornes/{message['code_borne']}/meter"

    passerelle.traiter(topic, payload)
    passerelle.traiter(topic, payload)

    maintenant = datetime(2026, 12, 4, 10, 1, tzinfo=timezone.utc)
    evenements = passerelle.finaliser_periodes_terminees(maintenant)

    assert len(evenements) == 1
    assert evenements[0]["Nb_Mesures__c"] == 1


def test_main_se_lance_en_script_depuis_n_importe_quel_dossier(tmp_path):
    """`python gateway/main.py` doit démarrer, pas seulement s'importer sous pytest.

    Régression : des imports `from gateway...` placés avant l'ajout de la racine
    au chemin faisaient échouer le script (No module named 'gateway') alors que
    tous les tests passaient.
    """
    import os
    import subprocess
    import sys
    from pathlib import Path

    script = Path(__file__).resolve().parents[1] / "main.py"
    env = {k: v for k, v in os.environ.items() if not k.startswith("SF_")}
    env.pop("PYTHONPATH", None)
    resultat = subprocess.run(
        [sys.executable, str(script), "--verifier-salesforce"],
        cwd=tmp_path, env=env, capture_output=True, text=True, timeout=60,
    )
    sortie = resultat.stdout + resultat.stderr
    assert "ModuleNotFoundError" not in sortie, sortie
    assert "Traceback" not in sortie or "Configuration Salesforce" in sortie, sortie
