"""Tests du validateur du contrat MQTT v1.0 (VC-79).

Les exemples « valides » sont lus directement dans docs/contrat-mqtt.md :
si quelqu'un modifie le contrat, les schémas doivent suivre.
"""

import copy
import json
import re
import sys
from pathlib import Path

import pytest

RACINE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(RACINE / "contracts"))

from valider import (  # noqa: E402
    TYPES,
    MessageInvalide,
    analyser_topic,
    erreurs,
    est_valide,
    qos_retain,
    schema,
    valider,
    valider_depuis_topic,
)

CONTRAT = RACINE / "docs" / "contrat-mqtt.md"

# Titre de section du contrat → type de message.
_SECTIONS = {
    "5.1": "boot",
    "5.2": "status",
    "5.3": "session/start",
    "5.4": "session/stop",
    "5.5": "meter",
}


def _exemples_du_contrat() -> dict[str, dict]:
    texte = CONTRAT.read_text(encoding="utf-8")
    exemples = {}
    for numero, type_message in _SECTIONS.items():
        section = re.search(rf"### {re.escape(numero)} .*?```json\n(.*?)```", texte, re.S)
        assert section, f"exemple JSON introuvable dans le contrat §{numero}"
        exemples[type_message] = json.loads(section.group(1))
    return exemples


EXEMPLES = _exemples_du_contrat()
HEARTBEAT = {
    "version": "1.0",
    "message_id": "e1f2a3b4-c5d6-4e7f-8a9b-0c1d2e3f4a5b",
    "code_borne": "CAS-004",
    "horodatage": "2026-11-29T15:15:44Z",
}


def _modifie(type_message, **changements):
    message = copy.deepcopy(EXEMPLES[type_message])
    for champ, valeur in changements.items():
        if valeur is _SUPPRIMER:
            message.pop(champ)
        else:
            message[champ] = valeur
    return message


_SUPPRIMER = object()


# ------------------------------------------------------------------
# Les exemples du contrat sont valides
# ------------------------------------------------------------------

@pytest.mark.parametrize("type_message", list(_SECTIONS.values()))
def test_exemple_du_contrat_valide(type_message):
    assert erreurs(type_message, EXEMPLES[type_message]) == []


def test_heartbeat_enveloppe_seule_valide():
    valider("heartbeat", HEARTBEAT)


def test_tous_les_types_ont_un_schema():
    assert set(TYPES) == {"boot", "status", "session/start", "session/stop", "meter", "heartbeat"}
    for type_message in TYPES:
        assert schema(type_message)["additionalProperties"] is False


# ------------------------------------------------------------------
# Enveloppe commune (§4) et identifiants (§2)
# ------------------------------------------------------------------

@pytest.mark.parametrize("champ", ["version", "message_id", "code_borne", "horodatage"])
def test_champ_enveloppe_obligatoire(champ):
    assert not est_valide("status", _modifie("status", **{champ: _SUPPRIMER}))


@pytest.mark.parametrize("champ, valeur", [
    ("version", "2.0"),
    ("message_id", "pas-un-uuid"),
    ("message_id", "6f1c2a9e-3b4d-1e8a-9c1f-2d7b8e5a0c11"),   # UUID v1, pas v4
    ("code_borne", "MRK-1"),
    ("code_borne", "PAR-001"),                               # ville hors contrat
    ("horodatage", "2026-10-15 12:40:00"),
    ("horodatage", "2026-10-15T12:40:00+01:00"),             # pas en UTC
])
def test_enveloppe_invalide(champ, valeur):
    assert not est_valide("status", _modifie("status", **{champ: valeur}))


def test_horodatage_avec_millisecondes_accepte():
    assert est_valide("status", _modifie("status", horodatage="2026-10-15T12:40:00.123Z"))


def test_champ_inconnu_refuse():
    assert not est_valide("meter", _modifie("meter", vitesse_vent=12))


# ------------------------------------------------------------------
# Valeurs autorisées (§6)
# ------------------------------------------------------------------

@pytest.mark.parametrize("statut", [
    "Available", "Reserved", "Preparing", "Charging", "SuspendedEV",
    "SuspendedEVSE", "Finishing", "Unavailable", "Faulted",
])
def test_tous_les_statuts_ocpp_acceptes(statut):
    assert est_valide("status", _modifie("status", statut=statut))


@pytest.mark.parametrize("code", [
    "NoError", "HighTemperature", "GroundFailure", "OverCurrentFailure", "OverVoltage",
    "UnderVoltage", "ConnectorLockFailure", "PowerMeterFailure", "EVCommunicationError",
    "InternalError", "OtherError",
])
def test_tous_les_codes_erreur_acceptes(code):
    assert est_valide("status", _modifie("status", code_erreur=code))


@pytest.mark.parametrize("raison", ["Local", "EVDisconnected", "Remote", "EmergencyStop", "PowerLoss", "Other"])
def test_toutes_les_raisons_acceptees(raison):
    assert est_valide("session/stop", _modifie("session/stop", raison=raison))


@pytest.mark.parametrize("type_message, champ, valeur", [
    ("status", "statut", "EnPanne"),                  # statut inventé
    ("status", "code_erreur", "Overheat"),
    ("status", "connecteur_id", 2),
    ("status", "info", "x" * 51),                     # info > 50 caractères
    ("session/stop", "raison", "Batterie pleine"),
    ("session/start", "transaction_id", "1287"),      # chaîne au lieu d'un entier
    ("session/start", "transaction_id", 0),
    ("session/start", "compteur_debut_wh", 1534200.5),
    ("session/start", "id_tag", ""),
    ("boot", "code_station", "MRK-01"),
    ("boot", "puissance_max_kw", 0),
    ("meter", "puissance_w", -5),
    ("meter", "energie_wh", "1539800"),
])
def test_valeur_hors_contrat_refusee(type_message, champ, valeur):
    assert not est_valide(type_message, _modifie(type_message, **{champ: valeur}))


@pytest.mark.parametrize("type_message, champ", [
    ("boot", "puissance_max_kw"),
    ("status", "code_erreur"),
    ("session/start", "id_tag"),
    ("session/stop", "compteur_fin_wh"),
    ("meter", "transaction_id"),       # obligatoire, même s'il vaut null
    ("meter", "temperature_c"),
])
def test_champ_obligatoire_absent_refuse(type_message, champ):
    assert not est_valide(type_message, _modifie(type_message, **{champ: _SUPPRIMER}))


def test_champs_optionnels():
    assert est_valide("boot", _modifie("boot", firmware=_SUPPRIMER))
    assert est_valide("status", _modifie("status", info=_SUPPRIMER))


def test_meter_borne_libre_transaction_null():
    libre = _modifie("meter", transaction_id=None, puissance_w=0, courant_a=0)
    assert est_valide("meter", libre)


def test_session_stop_sans_connecteur_id():
    # Le contrat §5.4 ne prévoit pas connecteur_id pour session/stop.
    assert not est_valide("session/stop", _modifie("session/stop", connecteur_id=1))


# ------------------------------------------------------------------
# Messages d'erreur, topics et règle code_borne = topic
# ------------------------------------------------------------------

def test_erreur_lisible():
    with pytest.raises(MessageInvalide) as info:
        valider("status", _modifie("status", statut="EnPanne"))
    assert info.value.type_message == "status"
    assert any(e.startswith("statut :") for e in info.value.erreurs)


@pytest.mark.parametrize("topic, attendu", [
    ("voltcare/bornes/MRK-001/boot", ("MRK-001", "boot")),
    ("voltcare/bornes/CAS-002/session/start", ("CAS-002", "session/start")),
    ("voltcare/bornes/RBT-005/session/stop", ("RBT-005", "session/stop")),
])
def test_analyser_topic(topic, attendu):
    assert analyser_topic(topic) == attendu


@pytest.mark.parametrize("topic", [
    "voltcare/bornes/MRK-001/inconnu",
    "voltcare/MRK-001/status",
    "autre/bornes/MRK-001/status",
])
def test_topic_hors_contrat(topic):
    with pytest.raises(MessageInvalide):
        analyser_topic(topic)


def test_valider_depuis_topic_payload_json():
    payload = json.dumps(EXEMPLES["session/start"])
    assert valider_depuis_topic("voltcare/bornes/MRK-001/session/start", payload) == "session/start"
    assert valider_depuis_topic("voltcare/bornes/MRK-001/session/start", payload.encode()) == "session/start"


def test_code_borne_different_du_topic_refuse():
    with pytest.raises(MessageInvalide, match="différent du topic"):
        valider_depuis_topic("voltcare/bornes/CAS-001/status", json.dumps(EXEMPLES["status"]))


def test_json_illisible_refuse():
    with pytest.raises(MessageInvalide, match="JSON illisible"):
        valider_depuis_topic("voltcare/bornes/MRK-001/status", "{pas du json")


def test_qos_retain_du_contrat():
    assert qos_retain("status") == (1, True)
    assert qos_retain("boot") == (1, False)
    assert qos_retain("session/start") == (1, False)
    assert qos_retain("session/stop") == (1, False)
    assert qos_retain("meter") == (0, False)
    assert qos_retain("heartbeat") == (0, False)
