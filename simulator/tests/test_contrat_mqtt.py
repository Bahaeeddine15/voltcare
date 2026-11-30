"""Les messages réellement produits par le simulateur respectent le contrat
MQTT v1.0 (schémas JSON de contracts/, VC-79).

Chaîne testée : borne.py → csms.py → publisher.publier() (le vrai, avec
enveloppe, QoS et retain), seul le transport MQTT / SQLite / CSV est remplacé.
"""

import asyncio
import sys
from pathlib import Path

import pytest
from websockets.asyncio.server import serve

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "contracts"))

import borne as module_borne  # noqa: E402
import csms  # noqa: E402
import publisher  # noqa: E402
from borne import Borne, lancer_borne  # noqa: E402
from config import BORNES  # noqa: E402
from valider import erreurs, qos_retain, valider_depuis_topic  # noqa: E402


class _FileFactice:
    def __init__(self, envois):
        self._envois = envois

    def enqueuer_durable(self, message_id, topic, payload, qos, retain):
        self._envois.append((topic, payload, qos, retain))


@pytest.fixture
def envois(monkeypatch, tmp_path):
    """Remplace uniquement le transport : publier() construit les vrais messages."""
    liste = []
    monkeypatch.setattr(publisher, "_get_client", lambda: None)
    monkeypatch.setattr(publisher, "_get_file", lambda: _FileFactice(liste))
    monkeypatch.setattr(
        publisher, "_publier_vers_paho",
        lambda topic, payload, qos, retain: liste.append((topic, payload, qos, retain)),
    )
    monkeypatch.setattr(publisher, "enregistrer", lambda topic, message: None)
    return liste


@pytest.fixture
def rapide(monkeypatch):
    for nom, valeur in {
        "INTERVALLE_MESURES_S": 0.2, "INTERVALLE_HEARTBEAT_S": 0.3,
        "PAUSE_MIN_S": 0.1, "PAUSE_MAX_S": 0.2,
        "SESSION_MIN_S": 0.6, "SESSION_MAX_S": 0.8,
        "PREPARATION_S": 0.05, "FIN_S": 0.05,
    }.items():
        monkeypatch.setattr(module_borne, nom, valeur)


def _verifier(envois):
    assert envois, "aucun message publié"
    for topic, payload, qos, retain in envois:
        type_message = valider_depuis_topic(topic, payload)
        assert (qos, retain) == qos_retain(type_message), topic
    return {valider_depuis_topic(t, p) for t, p, _, _ in envois}


@pytest.mark.parametrize("type_message, donnees", [
    ("boot", {}),   # le publisher complète avec la configuration de la borne
    ("status", {"connecteur_id": 1, "statut": "Faulted", "code_erreur": "HighTemperature",
                "info": "Température module 82 °C"}),
    ("session/start", {"connecteur_id": 1, "transaction_id": 1795965282, "id_tag": "CLI-0002",
                       "compteur_debut_wh": 225263407}),
    ("session/stop", {"transaction_id": 1795965282, "id_tag": "CLI-0002",
                      "compteur_fin_wh": 225290000, "raison": "EmergencyStop"}),
    ("meter", {"connecteur_id": 1, "transaction_id": None, "energie_wh": 225260890,
               "puissance_w": 0.0, "tension_v": 227.8, "courant_a": 0.0, "temperature_c": 26.4}),
    ("heartbeat", {}),
])
def test_publier_produit_des_messages_conformes(envois, type_message, donnees):
    message = publisher.publier(type_message, "MRK-001", donnees)
    assert erreurs(type_message, message) == []
    _verifier(envois)


@pytest.mark.asyncio
async def test_simulation_complete_conforme_au_contrat(envois, rapide, monkeypatch):
    """Démarrage, sessions, panne, réparation : chaque message publié est conforme."""
    monkeypatch.setattr(module_borne, "SESSION_MIN_S", 30)
    monkeypatch.setattr(module_borne, "SESSION_MAX_S", 30)

    async with serve(csms.connexion_borne, "127.0.0.1", 0, subprotocols=["ocpp1.6"]) as serveur:
        monkeypatch.setattr(module_borne, "OCPP_PORT", serveur.sockets[0].getsockname()[1])
        monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

        bornes: dict[str, Borne] = {}
        taches = [asyncio.create_task(lancer_borne(c, bornes, seed=i))
                  for i, c in enumerate(BORNES[:2])]
        await asyncio.sleep(1.0)

        await bornes["MRK-001"].passer_en_panne("HighTemperature", "Température module 82 °C")
        await asyncio.sleep(0.3)
        await bornes["MRK-001"].reparer()
        await asyncio.sleep(0.5)

        for tache in taches:
            tache.cancel()
        await asyncio.gather(*taches, return_exceptions=True)
        await asyncio.sleep(0.2)

    types_vus = _verifier(envois)
    assert {"boot", "status", "session/start", "session/stop", "meter", "heartbeat"} <= types_vus
