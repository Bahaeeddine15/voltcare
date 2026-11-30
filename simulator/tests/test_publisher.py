import json
import time
from datetime import datetime
from types import SimpleNamespace

import paho.mqtt.client as mqtt
import pytest

import publisher
from file_qos1 import FileQoS1Erreur


class FakeClient:
    """Faux client paho : publish() renvoie un mid, PUBACK simulé via ack()."""

    def __init__(self):
        self.published = []            # (topic, message, qos, retain, mid)
        self.username = None
        self.reconnect_delays = None
        self.connected_to = None
        self.loop_started = False
        self.on_connect = None
        self.on_disconnect = None
        self.on_publish = None
        self._mid = 0
        self.connecte = True           # False => publish NO_CONN, pas de on_connect

    def username_pw_set(self, username, password):
        self.username = (username, password)

    def reconnect_delay_set(self, min_delay, max_delay):
        self.reconnect_delays = (min_delay, max_delay)

    def connect_async(self, host, port, keepalive):
        self.connected_to = (host, port, keepalive)

    def loop_start(self):
        self.loop_started = True
        if self.connecte:
            self.on_connect(self, None, {}, mqtt.MQTT_ERR_SUCCESS)

    def publish(self, topic, payload, qos, retain):
        self._mid += 1
        mid = self._mid
        self.published.append((topic, json.loads(payload), qos, retain, mid))
        rc = mqtt.MQTT_ERR_SUCCESS if self.connecte else mqtt.MQTT_ERR_NO_CONN
        return SimpleNamespace(mid=mid, rc=rc)

    def ack(self, mid):
        self.on_publish(self, None, mid)


@pytest.fixture
def fake_mqtt(monkeypatch, tmp_path):
    client = FakeClient()
    monkeypatch.setattr(publisher.mqtt, "Client", lambda *a, **k: client)
    monkeypatch.setattr(publisher, "MQTT_USERNAME", "simulateur")
    monkeypatch.setattr(publisher, "MQTT_PASSWORD", "secret")
    monkeypatch.setattr(publisher, "MQTT_HOST", "localhost")
    monkeypatch.setattr(publisher, "MQTT_PORT", 1883)
    client.historique = []         # messages transmis à historique.enregistrer
    monkeypatch.setattr(publisher, "enregistrer",
                        lambda topic, message: client.historique.append((topic, message)))
    monkeypatch.setattr(publisher, "FILE_QOS1_PATH", tmp_path / "file_qos1.sqlite")
    monkeypatch.setattr(publisher, "_client", None)
    monkeypatch.setattr(publisher, "_file", None)
    publisher._connected.clear()
    yield client
    if publisher._file is not None:
        publisher._file.fermer()


def _flush():
    """Barrière : attend que le worker de la file ait traité les commandes."""
    if publisher._file is not None:
        publisher._file.compter()


@pytest.mark.parametrize(
    ("message_type", "data", "expected_qos", "expected_retain"),
    [
        ("boot", {"code_station": "ST-MRK-01", "fabricant": "VoltSim",
                  "modele": "VS-22", "puissance_max_kw": 22, "firmware": "1.4.2"}, 1, False),
        ("status", {"connecteur_id": 1, "statut": "Available", "code_erreur": "NoError"}, 1, True),
        ("session/start", {"connecteur_id": 1, "transaction_id": 1287,
                           "id_tag": "CLI-0042", "compteur_debut_wh": 1534200}, 1, False),
        ("session/stop", {"transaction_id": 1287, "id_tag": "CLI-0042",
                          "compteur_fin_wh": 1552600, "raison": "EVDisconnected"}, 1, False),
        ("meter", {"connecteur_id": 1, "transaction_id": None, "energie_wh": 1539800,
                   "puissance_w": 0, "tension_v": 230.4, "courant_a": 0,
                   "temperature_c": 47.2}, 0, False),
        ("heartbeat", {}, 0, False),
    ],
)
def test_publier_envelope_topics_qos_retain_and_historique(
    fake_mqtt, message_type, data, expected_qos, expected_retain
):
    message = publisher.publier(message_type, "MRK-001", data)
    _flush()

    topic, published_message, qos, retain, _mid = fake_mqtt.published[0]
    assert topic == f"voltcare/bornes/MRK-001/{message_type}"
    assert published_message == message
    assert qos == expected_qos
    assert retain is expected_retain
    assert message["version"] == "1.0"
    assert message["code_borne"] == "MRK-001"
    assert message["message_id"]
    assert set(message) == {"version", "message_id", "code_borne", "horodatage", *data.keys()}
    assert datetime.fromisoformat(message["horodatage"].replace("Z", "+00:00"))

    # Un seul historique : celui de historique.py, plus de messages.csv.
    assert fake_mqtt.historique == [(topic, message)]
    assert not hasattr(publisher, "CSV_LOG_PATH")


def test_qos1_supprime_seulement_apres_puback(fake_mqtt):
    publisher.publier("status", "MRK-001",
                      {"connecteur_id": 1, "statut": "Available", "code_erreur": "NoError"})
    _flush()
    assert publisher._file.compter() == 1          # persisté, pas encore acké
    mid = fake_mqtt.published[-1][4]
    fake_mqtt.ack(mid)
    assert publisher._file.compter() == 0          # supprimé après PUBACK


def test_qos0_best_effort_non_persiste(fake_mqtt):
    publisher.publier("heartbeat", "MRK-001", {})
    assert any(t.endswith("/heartbeat") for t, *_ in fake_mqtt.published)
    # La file est initialisée avant le client (I1) mais le QoS 0 n'y écrit rien.
    assert publisher._file is not None
    assert publisher._file.compter() == 0


def test_file_initialisee_avant_demarrage_client(fake_mqtt, monkeypatch):
    # Régression I1 : _get_file() doit précéder loop_start() (qui peut déclencher
    # on_connect, donc le rejeu) pour que `_file` existe déjà.
    ordre = []
    vrai_get_file = publisher._get_file
    vrai_loop_start = fake_mqtt.loop_start

    def trace_get_file():
        ordre.append("file")
        return vrai_get_file()

    def trace_loop_start():
        ordre.append("loop_start")
        return vrai_loop_start()

    monkeypatch.setattr(publisher, "_get_file", trace_get_file)
    monkeypatch.setattr(fake_mqtt, "loop_start", trace_loop_start)

    publisher.publier("heartbeat", "MRK-001", {})
    assert "file" in ordre and "loop_start" in ordre
    assert ordre.index("file") < ordre.index("loop_start")


def test_rejeu_des_messages_persistes_au_nouveau_demarrage(fake_mqtt):
    # Un run précédent a laissé un QoS 1 non acké en base ; au nouveau démarrage
    # du publisher, on_connect (déclenché par loop_start) doit le rejouer, ce qui
    # exige que la file soit initialisée AVANT le client (I1).
    from file_qos1 import FileQoS1

    ancienne = FileQoS1(publisher.FILE_QOS1_PATH, lambda *a: None)   # hors ligne
    ancienne.enqueuer_durable(
        "UUID-ANCIEN", "voltcare/bornes/MRK-001/status",
        '{"message_id":"UUID-ANCIEN"}', 1, True,
    )
    ancienne.fermer()

    # Nouveau démarrage : premier message QoS 0, qui déclenche _get_file + client.
    publisher.publier("heartbeat", "MRK-001", {})
    _flush()

    topics = [t for t, *_ in fake_mqtt.published]
    assert "voltcare/bornes/MRK-001/status" in topics      # l'ancien QoS 1 a été rejoué


def test_qos1_hors_ligne_persiste_sans_bloquer_puis_rejoue(fake_mqtt):
    fake_mqtt.connecte = False                      # Mosquitto indisponible

    debut = time.monotonic()
    message = publisher.publier("status", "MRK-001",
                                {"connecteur_id": 1, "statut": "Faulted",
                                 "code_erreur": "HighTemperature"})
    assert time.monotonic() - debut < 1.0           # aucune attente 10 s
    _flush()

    assert fake_mqtt.published == []                # non publié (déconnecté)
    assert publisher._file.compter() == 1           # mais bien persisté

    # Rétablissement : on_connect déclenche le rejeu dans l'ordre.
    fake_mqtt.connecte = True
    fake_mqtt.on_connect(fake_mqtt, None, {}, mqtt.MQTT_ERR_SUCCESS)
    _flush()
    assert len(fake_mqtt.published) == 1
    topic, publie, qos, retain, mid = fake_mqtt.published[0]
    assert publie == message                        # message_id préservé au rejeu
    assert qos == 1 and retain is True
    fake_mqtt.ack(mid)
    assert publisher._file.compter() == 0


def test_publier_rejects_fields_outside_contract(fake_mqtt):
    with pytest.raises(ValueError, match="champs inconnus"):
        publisher.publier("heartbeat", "MRK-001", {"extra": True})
    assert not fake_mqtt.published


def test_boot_uses_existing_borne_configuration(fake_mqtt):
    message = publisher.publier("boot", "MRK-001", {})
    _flush()
    borne = next(b for b in publisher.BORNES if b.code == "MRK-001")
    assert message["code_station"] == borne.station_code
    assert message["fabricant"] == borne.fabricant
    assert message["modele"] == borne.modele
    assert message["puissance_max_kw"] == borne.puissance_kw


def test_qos1_erreur_disque_remonte(fake_mqtt, tmp_path, monkeypatch):
    # Base impossible à ouvrir (un répertoire) : la persistance échoue et
    # l'erreur remonte pour empêcher toute confirmation métier.
    repertoire = tmp_path / "db_dir"
    repertoire.mkdir()
    monkeypatch.setattr(publisher, "FILE_QOS1_PATH", repertoire)
    monkeypatch.setattr(publisher, "_file", None)

    with pytest.raises(FileQoS1Erreur):
        publisher.publier("status", "MRK-001",
                          {"connecteur_id": 1, "statut": "Available", "code_erreur": "NoError"})


def test_client_uses_credentials_and_reconnects(fake_mqtt):
    publisher.publier("heartbeat", "MRK-001", {})
    assert fake_mqtt.username == ("simulateur", "secret")
    assert fake_mqtt.reconnect_delays == (1, 120)
    assert fake_mqtt.connected_to == ("localhost", 1883, 60)
    assert fake_mqtt.loop_started
