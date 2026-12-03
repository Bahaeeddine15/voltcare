"""Passerelle MQTT : valide, convertit et met en file les événements."""

from __future__ import annotations

import json
import logging
import os
import sys
from collections import OrderedDict
from pathlib import Path
from queue import Queue
from typing import Any

import paho.mqtt.client as mqtt
from dotenv import load_dotenv

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from contracts.valider import MessageInvalide, valider_depuis_topic  # noqa: E402
from gateway.conversion import convertir_evenement  # noqa: E402


LOGGER = logging.getLogger(__name__)
ENV_FILE = Path(__file__).resolve().parent / ".env"
TOPIC = "voltcare/bornes/#"
TAILLE_MEMOIRE_DEDOUBLONS = 10_000
TYPES_PLATFORM_EVENT = {"boot", "status", "session/start", "session/stop"}


class RecentMessageIds:
    """Garde en mémoire les identifiants les plus récemment traités."""

    def __init__(self, capacite: int = TAILLE_MEMOIRE_DEDOUBLONS) -> None:
        if capacite < 1:
            raise ValueError("La capacité de dédoublonnage doit être positive.")
        self._capacite = capacite
        self._identifiants: OrderedDict[str, None] = OrderedDict()

    def contient(self, message_id: str) -> bool:
        return message_id in self._identifiants

    def ajouter(self, message_id: str) -> None:
        self._identifiants[message_id] = None
        if len(self._identifiants) > self._capacite:
            self._identifiants.popitem(last=False)


class GatewayProcessor:
    """Valide les messages, filtre les doublons et alimente la file sortante."""

    def __init__(
        self,
        capacite_dedoublons: int = TAILLE_MEMOIRE_DEDOUBLONS,
    ) -> None:
        self.file_evenements: Queue[dict[str, Any]] = Queue()
        self._recents = RecentMessageIds(capacite_dedoublons)

    def traiter(
        self, topic: str, payload: str | bytes
    ) -> dict[str, Any] | None:
        try:
            type_message = valider_depuis_topic(topic, payload)
        except MessageInvalide as erreur:
            LOGGER.warning("Message MQTT invalide, ignoré (topic=%s) : %s", topic, erreur)
            return None

        message = json.loads(payload)
        if not isinstance(message, dict):
            raise RuntimeError("Le validateur a accepté un message qui n'est pas un objet JSON.")

        message_id = message["message_id"]
        if self._recents.contient(message_id):
            LOGGER.info("Message MQTT en double ignoré (message_id=%s).", message_id)
            return None

        if type_message not in TYPES_PLATFORM_EVENT:
            self._recents.ajouter(message_id)
            LOGGER.debug("Message MQTT %s validé mais non transmis directement.", type_message)
            return None

        evenement = convertir_evenement(type_message, message)
        self.file_evenements.put(evenement)
        self._recents.ajouter(message_id)
        return evenement


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    load_dotenv(ENV_FILE)

    hote = os.getenv("MQTT_HOST", "localhost")
    try:
        port = int(os.getenv("MQTT_PORT", "1883"))
    except ValueError as erreur:
        raise RuntimeError("MQTT_PORT doit être un nombre entier.") from erreur

    utilisateur = os.getenv("MQTT_USERNAME", "")
    mot_de_passe = os.getenv("MQTT_PASSWORD", "")
    if not utilisateur or not mot_de_passe:
        raise RuntimeError(
            f"Définissez MQTT_USERNAME et MQTT_PASSWORD dans {ENV_FILE}."
        )

    passerelle = GatewayProcessor()
    client = mqtt.Client(callback_api_version=mqtt.CallbackAPIVersion.VERSION2)
    client.username_pw_set(utilisateur, mot_de_passe)
    client.reconnect_delay_set(min_delay=1, max_delay=120)

    def on_connect(
        client, _userdata, _flags, reason_code, _properties
    ) -> None:
        if reason_code.is_failure:
            LOGGER.error(
                "Connexion MQTT refusée (%s). Vérifiez les identifiants MQTT.",
                reason_code,
            )
            return

        resultat, _ = client.subscribe(TOPIC, qos=1)
        if resultat != mqtt.MQTT_ERR_SUCCESS:
            LOGGER.error("Échec de l'abonnement MQTT au topic %s.", TOPIC)
            return
        LOGGER.info("Abonné à %s.", TOPIC)

    def on_message(_client, _userdata, message) -> None:
        evenement = passerelle.traiter(message.topic, message.payload)
        if evenement is not None:
            print(json.dumps(evenement, ensure_ascii=False), flush=True)

    client.on_connect = on_connect
    client.on_message = on_message
    client.connect(hote, port, keepalive=60)
    client.loop_forever()


if __name__ == "__main__":
    main()
