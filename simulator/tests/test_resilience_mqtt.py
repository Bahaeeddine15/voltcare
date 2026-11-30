"""Intégration CSMS ↔ publisher pendant une coupure Mosquitto (VC-82 phase 2).

Le vrai `publisher` est utilisé avec un client paho factice hors ligne : les
session/start et session/stop doivent être persistés (durables) et confirmés
malgré la coupure, puis rejoués dans l'ordre à la reconnexion, sans perte.
"""

import json
from types import SimpleNamespace

import paho.mqtt.client as mqtt
import pytest

import csms
import publisher
from csms import BorneOCPP, CompteurTransactions, RegistreTransactions


class FauxClient:
    def __init__(self):
        self.on_connect = self.on_disconnect = self.on_publish = None
        self.published = []
        self._mid = 0
        self.connecte = False          # Mosquitto indisponible au départ

    def username_pw_set(self, *a): pass
    def reconnect_delay_set(self, **k): pass
    def connect_async(self, *a, **k): pass

    def loop_start(self):
        if self.connecte:
            self.on_connect(self, None, {}, mqtt.MQTT_ERR_SUCCESS)

    def publish(self, topic, payload, qos, retain):
        self._mid += 1
        self.published.append((topic, json.loads(payload), qos, retain, self._mid))
        rc = mqtt.MQTT_ERR_SUCCESS if self.connecte else mqtt.MQTT_ERR_NO_CONN
        return SimpleNamespace(mid=self._mid, rc=rc)

    def ack(self, mid):
        self.on_publish(self, None, mid)


@pytest.fixture
def hors_ligne(monkeypatch, tmp_path):
    client = FauxClient()
    monkeypatch.setattr(publisher.mqtt, "Client", lambda *a, **k: client)
    monkeypatch.setattr(publisher, "MQTT_USERNAME", "u")
    monkeypatch.setattr(publisher, "MQTT_PASSWORD", "p")
    monkeypatch.setattr(publisher, "CSV_LOG_PATH", tmp_path / "messages.csv")
    monkeypatch.setattr(publisher, "FILE_QOS1_PATH", tmp_path / "file_qos1.sqlite")
    monkeypatch.setattr(publisher, "_client", None)
    monkeypatch.setattr(publisher, "_file", None)
    publisher._connected.clear()
    monkeypatch.setattr(csms, "COMPTEUR_TRANSACTIONS", CompteurTransactions(tmp_path / "c.txt"))
    monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS", RegistreTransactions(tmp_path / "r.json"))
    yield client
    if publisher._file is not None:
        publisher._file.fermer()


@pytest.mark.asyncio
async def test_sessions_pendant_coupure_persistees_confirmees_puis_rejouees(hors_ligne):
    borne = BorneOCPP("MRK-001", None)

    # StartTransaction pendant la coupure : confirmé (durabilité locale), persisté.
    debut = await borne.start_transaction(
        connector_id=1, id_tag="CLI-0001", meter_start=1000, timestamp="2026-11-29T12:00:00Z"
    )
    assert debut.id_tag_info["status"] == "Accepted"
    tx = debut.transaction_id
    assert csms.REGISTRE_TRANSACTIONS.get(tx) is not None
    assert publisher._file.compter() == 1
    assert hors_ligne.published == []              # rien publié (hors ligne)

    # StopTransaction pendant la coupure : confirmé, registre fermé APRÈS persistance.
    fin = await borne.stop_transaction(
        meter_stop=4000, timestamp="2026-11-29T12:30:00Z",
        transaction_id=tx, reason="Local", id_tag="CLI-0001",
    )
    assert fin.id_tag_info["status"] == "Accepted"
    assert csms.REGISTRE_TRANSACTIONS.get(tx) is None
    assert publisher._file.compter() == 2          # start + stop en file, rien perdu

    # Reconnexion : rejeu dans l'ordre (start avant stop), puis PUBACK → file vidée.
    hors_ligne.connecte = True
    publisher._connected.set()
    publisher._file.rejouer()
    publisher._file.compter()

    topics = [t for t, *_ in hors_ligne.published]
    assert topics == [
        "voltcare/bornes/MRK-001/session/start",
        "voltcare/bornes/MRK-001/session/stop",
    ]
    for *_, mid in hors_ligne.published:
        hors_ligne.ack(mid)
    assert publisher._file.compter() == 0


@pytest.mark.asyncio
async def test_stop_non_persiste_ne_ferme_pas_le_registre(hors_ligne, monkeypatch):
    # Si la persistance du session/stop échoue, la transaction n'est pas fermée.
    borne = BorneOCPP("MRK-001", None)
    debut = await borne.start_transaction(
        connector_id=1, id_tag="CLI-0001", meter_start=1000, timestamp="2026-11-29T12:00:00Z"
    )
    tx = debut.transaction_id

    def publier_ko(*a, **k):
        raise RuntimeError("disque indisponible")

    monkeypatch.setattr(csms, "publier", publier_ko)
    fin = await borne.stop_transaction(
        meter_stop=4000, timestamp="2026-11-29T12:30:00Z",
        transaction_id=tx, reason="Local", id_tag="CLI-0001",
    )
    assert fin.id_tag_info["status"] == "Invalid"           # clôture refusée
    assert csms.REGISTRE_TRANSACTIONS.get(tx) is not None    # transaction conservée
