"""Validation des messages MQTT VoltCare contre le contrat v1.0 (VC-79).

Module partagé : utilisé par les tests du simulateur (VC-78) et, au Sprint 5,
par la passerelle MQTT → Salesforce avant tout appel à Salesforce.

Les schémas JSON (draft 2020-12) sont dans `contracts/mqtt/`, un par type de
message, avec les définitions communes dans `commun.schema.json`.

Utilisation :

    from valider import valider, valider_depuis_topic, MessageInvalide

    valider("status", message)                     # lève MessageInvalide
    type_message = valider_depuis_topic(topic, payload_json)

Dépendance : jsonschema >= 4.18.
"""

from __future__ import annotations

import json
import re
from functools import lru_cache
from pathlib import Path
from typing import Any, Mapping

from jsonschema import Draft202012Validator, FormatChecker
from referencing import Registry, Resource


DOSSIER_SCHEMAS = Path(__file__).resolve().parent / "mqtt"
VERSION_CONTRAT = "1.0"

# Contrat §3 : type de message → (fichier de schéma, QoS, retain).
TYPES: dict[str, tuple[str, int, bool]] = {
    "boot": ("boot.schema.json", 1, False),
    "status": ("status.schema.json", 1, True),
    "session/start": ("session-start.schema.json", 1, False),
    "session/stop": ("session-stop.schema.json", 1, False),
    "meter": ("meter.schema.json", 0, False),
    "heartbeat": ("heartbeat.schema.json", 0, False),
}

# voltcare/bornes/{code_borne}/{type}, où type peut contenir un « / ».
_TOPIC = re.compile(r"^voltcare/bornes/(?P<code>[^/]+)/(?P<type>.+)$")


class MessageInvalide(ValueError):
    """Le message ne respecte pas le contrat MQTT v1.0.

    `erreurs` contient une ligne lisible par problème, avec le chemin du champ.
    """

    def __init__(self, type_message: str, erreurs: list[str]):
        self.type_message = type_message
        self.erreurs = erreurs
        super().__init__(
            f"Message {type_message!r} invalide : " + " ; ".join(erreurs)
        )


# ------------------------------------------------------------------
# Chargement des schémas
# ------------------------------------------------------------------

@lru_cache(maxsize=1)
def _registre() -> Registry:
    ressources = []
    for fichier in DOSSIER_SCHEMAS.glob("*.schema.json"):
        contenu = json.loads(fichier.read_text(encoding="utf-8"))
        ressource = Resource.from_contents(contenu)
        # Enregistré sous son $id et sous son nom de fichier (références relatives).
        ressources.append((contenu["$id"], ressource))
        ressources.append((fichier.name, ressource))
    return Registry().with_resources(ressources)


@lru_cache(maxsize=None)
def _validateur(type_message: str) -> Draft202012Validator:
    if type_message not in TYPES:
        raise MessageInvalide(
            type_message, [f"type inconnu, attendu : {', '.join(TYPES)}"]
        )
    fichier = TYPES[type_message][0]
    schema = json.loads((DOSSIER_SCHEMAS / fichier).read_text(encoding="utf-8"))
    return Draft202012Validator(
        schema, registry=_registre(), format_checker=FormatChecker()
    )


def schema(type_message: str) -> dict[str, Any]:
    """Renvoie le schéma JSON d'un type de message (ex. pour la documentation)."""
    return _validateur(type_message).schema


# ------------------------------------------------------------------
# API publique
# ------------------------------------------------------------------

def erreurs(type_message: str, message: Mapping[str, Any]) -> list[str]:
    """Liste des violations du contrat (vide si le message est valide)."""
    validateur = _validateur(type_message)
    resultat = []
    for erreur in sorted(validateur.iter_errors(message), key=lambda e: list(e.absolute_path)):
        chemin = ".".join(str(p) for p in erreur.absolute_path) or "(message)"
        resultat.append(f"{chemin} : {erreur.message}")
    return resultat


def valider(type_message: str, message: Mapping[str, Any]) -> None:
    """Lève MessageInvalide si le message ne respecte pas le contrat."""
    problemes = erreurs(type_message, message)
    if problemes:
        raise MessageInvalide(type_message, problemes)


def est_valide(type_message: str, message: Mapping[str, Any]) -> bool:
    return not erreurs(type_message, message)


def analyser_topic(topic: str) -> tuple[str, str]:
    """`voltcare/bornes/MRK-001/session/start` → ("MRK-001", "session/start")."""
    correspondance = _TOPIC.match(topic)
    if not correspondance or correspondance["type"] not in TYPES:
        raise MessageInvalide(
            "?", [f"topic hors contrat : {topic!r} (attendu voltcare/bornes/{{code}}/{{type}})"]
        )
    return correspondance["code"], correspondance["type"]


def valider_depuis_topic(topic: str, payload: str | bytes | Mapping[str, Any]) -> str:
    """Valide un message tel que reçu par la passerelle et renvoie son type.

    Vérifie aussi la règle du contrat §4 : `code_borne` doit être identique au
    `{code}` du topic.
    """
    code_topic, type_message = analyser_topic(topic)

    if isinstance(payload, (str, bytes)):
        try:
            message = json.loads(payload)
        except (ValueError, UnicodeDecodeError) as erreur:
            raise MessageInvalide(type_message, [f"(message) : JSON illisible ({erreur})"])
    else:
        message = payload

    if not isinstance(message, Mapping):
        raise MessageInvalide(type_message, ["(message) : un objet JSON est attendu"])

    problemes = erreurs(type_message, message)
    if message.get("code_borne") not in (None, code_topic):
        problemes.append(
            f"code_borne : {message.get('code_borne')!r} différent du topic ({code_topic!r})"
        )
    if problemes:
        raise MessageInvalide(type_message, problemes)
    return type_message


def qos_retain(type_message: str) -> tuple[int, bool]:
    """QoS et retain attendus pour un type de message (contrat §3)."""
    if type_message not in TYPES:
        raise MessageInvalide(type_message, ["type inconnu"])
    _, qos, retain = TYPES[type_message]
    return qos, retain
