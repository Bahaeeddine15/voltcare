"""Passerelle MQTT : valide, convertit et met en file les événements."""

from __future__ import annotations

import json
import logging
import os
import sys
from collections import OrderedDict
from collections.abc import Callable
from pathlib import Path
from queue import Empty, Queue
from typing import Any

import signal
import threading

import paho.mqtt.client as mqtt
from dotenv import load_dotenv

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

# Les imports du projet viennent APRÈS l'ajout de PROJECT_ROOT au chemin :
# sinon `python gateway/main.py` échoue (No module named 'gateway'), même si
# les tests (lancés par pytest depuis la racine) passent.
from contracts.valider import MessageInvalide, valider_depuis_topic  # noqa: E402
from gateway.agregation import AgregateurMesures  # noqa: E402
from gateway.config import client_salesforce_depuis_env  # noqa: E402
from gateway.conversion import convertir_evenement  # noqa: E402
from gateway.salesforce import EnvoyeurLots  # noqa: E402
from gateway.surveillance import SurveillanceBornes  # noqa: E402


LOGGER = logging.getLogger(__name__)
ENV_FILE = Path(__file__).resolve().parent / ".env"
TOPIC = "voltcare/bornes/#"
TOPIC_ERREURS = "voltcare/erreurs"          # contrat MQTT §7 règle 1
CLIENT_ID = "voltcare-passerelle"           # fixe : session persistante chez Mosquitto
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
        sur_message_invalide: Callable[[str, str | bytes], None] | None = None,
        intervalle_agregation_minutes: int = 60,
    ) -> None:
        self.file_evenements: Queue[dict[str, Any]] = Queue()
        self._recents = RecentMessageIds(capacite_dedoublons)
        self._sur_message_invalide = sur_message_invalide
        self._agregateur = AgregateurMesures(intervalle_agregation_minutes)
        self._surveillance = SurveillanceBornes()
    def traiter(
        self, topic: str, payload: str | bytes
    ) -> dict[str, Any] | None:
        try:
            type_message = valider_depuis_topic(topic, payload)
        except MessageInvalide as erreur:
            LOGGER.warning("Message MQTT invalide, ignoré (topic=%s) : %s", topic, erreur)
            if self._sur_message_invalide is not None:
                # Contrat MQTT §7 règle 1 : republié tel quel pour analyse.
                self._sur_message_invalide(topic, payload)
            return None

        message = json.loads(payload)
        if not isinstance(message, dict):
            raise RuntimeError("Le validateur a accepté un message qui n'est pas un objet JSON.")

        message_id = message["message_id"]
        if self._recents.contient(message_id):
            LOGGER.info("Message MQTT en double ignoré (message_id=%s).", message_id)
            return None
        # VC-88 : chaque message valide est un signe de vie.
        reprise = self._surveillance.enregistrer_message(
        message["code_borne"],
        type_message,
         )

        if reprise is not None:
          self.file_evenements.put(reprise)
          LOGGER.info("Borne %s de nouveau joignable.", message["code_borne"])

        if type_message == "meter":
            self._agregateur.ajouter(message)
            self._recents.ajouter(message_id)
            LOGGER.debug(
                "Mesure reçue et ajoutée à l'agrégation (borne=%s).",
                message["code_borne"],
            )
            return None

        if type_message not in TYPES_PLATFORM_EVENT:
            self._recents.ajouter(message_id)
            LOGGER.debug("Message MQTT %s validé mais non transmis directement.", type_message)
            return None

        evenement = convertir_evenement(type_message, message)
        self.file_evenements.put(evenement)
        self._recents.ajouter(message_id)
        return evenement

    def finaliser_periodes_terminees(
        self, maintenant=None
    ) -> list[dict[str, Any]]:
        """Finalize completed periods and add their events to the outgoing queue."""
        evenements = self._agregateur.finaliser_periodes_terminees(maintenant)

        for evenement in evenements:
            self.file_evenements.put(evenement)

            LOGGER.info(
                "Agrégation terminée : borne=%s, mesures=%s.",
                evenement["Code_Borne__c"],
                evenement["Nb_Mesures__c"],
            )

        return evenements
    def verifier_inactivite(self, maintenant=None):
        """Détecte les bornes injoignables et prépare les événements Salesforce."""
        evenements = self._surveillance.verifier_inactivite(maintenant)

        for evenement in evenements:
            self.file_evenements.put(evenement)
            LOGGER.warning(
            "Borne %s injoignable.",
            evenement["Code_Borne__c"],
        )
        return evenements


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    load_dotenv(ENV_FILE)
    client_sf = client_salesforce_depuis_env()

    # SIGTERM (arrêt par un script : kill, docker stop…) = Ctrl+C : la file
    # restante est envoyée à Salesforce avant de quitter.
    def arret_sur_signal(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, arret_sur_signal)

    if "--verifier-salesforce" in sys.argv:
        if client_sf is None:
            raise SystemExit(f"Configuration Salesforce absente de {ENV_FILE}.")
        print(f"Connexion Salesforce OK : {client_sf.verifier_connexion()}")
        return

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

    # Session persistante (client_id fixe + clean_session=False) : Mosquitto
    # garde les messages QoS 1 reçus pendant un arrêt de la passerelle.
    client = mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=os.getenv("MQTT_CLIENT_ID", CLIENT_ID),
        clean_session=False,
    )

    def republier_invalide(_topic: str, payload: str | bytes) -> None:
        client.publish(TOPIC_ERREURS, payload, qos=1)

    try:
        intervalle_agregation = int(
            os.getenv("AGREGATION_INTERVALLE_MINUTES", "60")
        )
    except ValueError as erreur:
        raise RuntimeError(
            "AGREGATION_INTERVALLE_MINUTES doit être un entier."
        ) from erreur

    if intervalle_agregation < 1:
        raise RuntimeError(
            "AGREGATION_INTERVALLE_MINUTES doit être supérieur ou égal à 1."
        )
    
    passerelle = GatewayProcessor(sur_message_invalide=republier_invalide, intervalle_agregation_minutes=intervalle_agregation)
    envoyeur: EnvoyeurLots | None = None
    if client_sf is None:
        LOGGER.warning(
            "SF_DOMAINE / SF_CLIENT_ID / SF_CLIENT_SECRET absents de %s : "
            "mode affichage seul, rien n'est envoyé à Salesforce.", ENV_FILE,
        )
    else:
        envoyeur = EnvoyeurLots(passerelle.file_evenements, client_sf)

    def afficher_evenements_en_attente() -> None:
        """Affiche tous les événements en mode sans Salesforce."""
        if envoyeur is not None:
            return

        while True:
            try:
                evenement = passerelle.file_evenements.get_nowait()
            except Empty:
                break

            print(json.dumps(evenement, ensure_ascii=False), flush=True)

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
        # Une erreur inattendue sur un message ne doit pas arrêter la boucle MQTT.
        try:
            passerelle.traiter(message.topic, message.payload)
        except Exception:
            LOGGER.exception("Erreur inattendue sur le message du topic %s.", message.topic)
            return
        afficher_evenements_en_attente()

    client.on_connect = on_connect
    client.on_message = on_message
    client.connect(hote, port, keepalive=60)
    if envoyeur is not None:
        envoyeur.demarrer()
        LOGGER.info("Envoi à Salesforce toutes les %s s.", envoyeur.intervalle_s)

    arret_agregation = threading.Event()

    def boucle_agregation() -> None:
        while not arret_agregation.wait(1):
            try:
                # VC-87 : finalisation des mesures horaires
                passerelle.finaliser_periodes_terminees()

                # VC-88 : détection après 3 minutes d'inactivité
                passerelle.verifier_inactivite()

                # Affichage si Salesforce n'est pas connecté
                afficher_evenements_en_attente()
            except Exception:
                LOGGER.exception(
                    "Erreur pendant l'agregation ou la surveillance."
                )

    thread_agregation = threading.Thread(
        target=boucle_agregation,
        name="agregation-mesures",
        daemon=True,
    )
    thread_agregation.start()
    
    try:
        client.loop_forever()
    except KeyboardInterrupt:
        LOGGER.info("Arrêt demandé.")
    finally:
        arret_agregation.set()
        thread_agregation.join(timeout=5)
        client.disconnect()
        if envoyeur is not None:
            envoyeur.arreter()  # envoie ce qui reste dans la file


if __name__ == "__main__":
    main()
