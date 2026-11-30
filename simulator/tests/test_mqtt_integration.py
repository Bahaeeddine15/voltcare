"""Integration réelle avec Mosquitto pour trois bornes simulées."""

import asyncio
import json
import queue
import socket
import sys
import threading
import uuid
from pathlib import Path

import paho.mqtt.client as mqtt
import pytest
from websockets.asyncio.server import serve

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "contracts"))

import borne as module_borne  # noqa: E402
import csms  # noqa: E402
import publisher  # noqa: E402
from borne import Borne, lancer_borne  # noqa: E402
from config import BORNES  # noqa: E402
from valider import valider_depuis_topic  # noqa: E402


def _broker_accessible() -> bool:
    try:
        with socket.create_connection(
            (publisher.MQTT_HOST, publisher.MQTT_PORT), timeout=1
        ):
            return True
    except OSError:
        return False


@pytest.mark.asyncio
async def test_mosquitto_recoit_boot_status_meter_des_trois_bornes(
    monkeypatch, tmp_path
):
    if not _broker_accessible():
        pytest.skip(
            "Mosquitto inaccessible; démarrez-le avec `docker compose up -d mosquitto`."
        )
    if not publisher.MQTT_USERNAME or not publisher.MQTT_PASSWORD:
        pytest.fail("Renseignez MQTT_USERNAME et MQTT_PASSWORD dans simulator/.env.")

    messages = queue.Queue()
    abonnement_actif = threading.Event()
    erreur_connexion = []

    def on_connect(client, userdata, flags, reason_code, properties):
        if reason_code != mqtt.MQTT_ERR_SUCCESS:
            erreur_connexion.append(reason_code)
            return
        client.subscribe(
            [
                ("voltcare/bornes/+/boot", 1),
                ("voltcare/bornes/+/status", 1),
                ("voltcare/bornes/+/meter", 0),
            ]
        )

    def on_subscribe(client, userdata, mid, reason_codes, properties):
        abonnement_actif.set()

    def on_message(client, userdata, message):
        messages.put((message.topic, message.payload))

    subscriber = mqtt.Client(
        mqtt.CallbackAPIVersion.VERSION2,
        client_id=f"voltcare-tests-{uuid.uuid4()}",
    )
    subscriber.username_pw_set(publisher.MQTT_USERNAME, publisher.MQTT_PASSWORD)
    subscriber.on_connect = on_connect
    subscriber.on_subscribe = on_subscribe
    subscriber.on_message = on_message

    monkeypatch.setattr(publisher, "_client", None)
    monkeypatch.setattr(publisher, "_file", None)
    monkeypatch.setattr(publisher, "FILE_QOS1_PATH", tmp_path / "file_qos1.sqlite")
    monkeypatch.setattr(publisher, "enregistrer", lambda topic, message: None)
    publisher._connected.clear()

    subscriber.connect(publisher.MQTT_HOST, publisher.MQTT_PORT, keepalive=30)
    subscriber.loop_start()
    tasks = []
    try:
        assert abonnement_actif.wait(5), (
            f"Abonnement MQTT refusé ou expiré: {erreur_connexion}"
        )

        for attribute, value in {
            "INTERVALLE_MESURES_S": 0.2,
            "INTERVALLE_HEARTBEAT_S": 60,
            "PAUSE_MIN_S": 30,
            "PAUSE_MAX_S": 30,
            "SESSION_MIN_S": 30,
            "SESSION_MAX_S": 30,
        }.items():
            monkeypatch.setattr(module_borne, attribute, value)

        async with serve(
            csms.connexion_borne, "127.0.0.1", 0, subprotocols=["ocpp1.6"]
        ) as server:
            monkeypatch.setattr(
                module_borne, "OCPP_PORT", server.sockets[0].getsockname()[1]
            )
            monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

            bornes: dict[str, Borne] = {}
            tasks = [
                asyncio.create_task(lancer_borne(config, bornes, seed=index))
                for index, config in enumerate(BORNES[:3])
            ]

            codes = {config.code for config in BORNES[:3]}
            types_recus = {code: set() for code in codes}
            deadline = asyncio.get_running_loop().time() + 20
            while asyncio.get_running_loop().time() < deadline:
                try:
                    topic, payload = messages.get_nowait()
                except queue.Empty:
                    await asyncio.sleep(0.05)
                    continue
                type_message = valider_depuis_topic(topic, payload)
                code = json.loads(payload)["code_borne"]
                if code in types_recus:
                    types_recus[code].add(type_message)
                if all(
                    {"boot", "status", "meter"} <= types
                    for types in types_recus.values()
                ):
                    break

            assert all(
                {"boot", "status", "meter"} <= types
                for types in types_recus.values()
            ), f"Messages reçus par borne: {types_recus}"
    finally:
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)
        subscriber.disconnect()
        subscriber.loop_stop()
        if publisher._client is not None:
            publisher._client.disconnect()
            publisher._client.loop_stop()
        if publisher._file is not None:
            publisher._file.fermer()
        publisher._connected.clear()
