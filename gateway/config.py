"""Lecture de la configuration Salesforce depuis gateway/.env."""

from __future__ import annotations

import logging
import os
from pathlib import Path

from dotenv import load_dotenv

from gateway.salesforce import ClientSalesforce, lire_version_api

LOGGER = logging.getLogger(__name__)
ENV_FILE = Path(__file__).resolve().parent / ".env"


def client_salesforce_depuis_env() -> ClientSalesforce | None:
    """Client Salesforce si SF_DOMAINE, SF_CLIENT_ID et SF_CLIENT_SECRET sont définis.

    Retourne None si aucun des trois n'est défini (mode affichage seul) ; lève
    une erreur si la configuration est incomplète, pour ne pas démarrer à moitié.
    """
    load_dotenv(ENV_FILE)
    domaine = os.getenv("SF_DOMAINE", "").strip()
    client_id = os.getenv("SF_CLIENT_ID", "").strip()
    client_secret = os.getenv("SF_CLIENT_SECRET", "").strip()

    renseignes = [bool(domaine), bool(client_id), bool(client_secret)]
    if not any(renseignes):
        return None
    if not all(renseignes):
        raise RuntimeError(
            f"Configuration Salesforce incomplète dans {ENV_FILE} : "
            "SF_DOMAINE, SF_CLIENT_ID et SF_CLIENT_SECRET sont tous nécessaires."
        )

    version_api = os.getenv("SF_API_VERSION", "").strip() or lire_version_api()
    return ClientSalesforce(domaine, client_id, client_secret, version_api)
