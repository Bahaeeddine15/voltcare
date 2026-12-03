"""Envoi des événements Borne_Event__e à Salesforce (VC-84).

Référence : docs/contrat-platform-event.md §5.

- Authentification OAuth 2.0 Client Credentials (External Client App ou
  Connected App « VoltCare Passerelle », exécutée en tant qu'utilisateur
  Passerelle VoltCare).
- Envoi par lots de 200 au plus via l'API sObject Collections, toutes les 2 s.
- 401 : nouveau jeton puis nouvel envoi.
- Erreur réseau ou 5xx : 3 nouveaux essais (après 2 s, 4 s puis 8 s), puis le
  lot est écrit dans gateway/echecs/AAAA-MM-JJ.jsonl.
- Événement refusé (success: false) : journalisé, pas de nouvel essai.
"""

from __future__ import annotations

import json
import logging
import threading
import time
from collections.abc import Callable, Sequence
from datetime import datetime, timezone
from pathlib import Path
from queue import Empty, Queue
from typing import Any

import requests

LOGGER = logging.getLogger(__name__)

PROJECT_ROOT = Path(__file__).resolve().parents[1]
SFDX_PROJECT = PROJECT_ROOT / "salesforce" / "sfdx-project.json"
DOSSIER_ECHECS = Path(__file__).resolve().parent / "echecs"

TAILLE_LOT_MAX = 200          # limite de l'API sObject Collections
INTERVALLE_ENVOI_S = 2.0      # contrat §5.3
DELAIS_ESSAIS_S = (2, 4, 8)   # contrat §5.4
DELAI_HTTP_S = 15


class ErreurSalesforce(Exception):
    """Erreur définitive : un nouvel essai donnerait le même résultat."""


class ErreurTemporaire(Exception):
    """Erreur réseau ou 5xx : un nouvel essai peut réussir."""


def lire_version_api(chemin: Path = SFDX_PROJECT) -> str:
    """Version d'API = sourceApiVersion de salesforce/sfdx-project.json (§5.2)."""
    donnees = json.loads(chemin.read_text(encoding="utf-8-sig"))
    return str(donnees["sourceApiVersion"])


class ClientSalesforce:
    """Client minimal : jeton OAuth Client Credentials + sObject Collections."""

    def __init__(
        self,
        domaine: str,
        client_id: str,
        client_secret: str,
        version_api: str,
        session: requests.Session | None = None,
        delai_http_s: float = DELAI_HTTP_S,
    ) -> None:
        if not domaine.startswith("https://"):
            raise ValueError("SF_DOMAINE doit être l'URL My Domain en https://.")
        self._domaine = domaine.rstrip("/")
        self._client_id = client_id
        self._client_secret = client_secret
        self._version_api = version_api
        self._session = session or requests.Session()
        self._delai_http_s = delai_http_s
        self._jeton: str | None = None
        self._instance_url: str | None = None

    def _obtenir_jeton(self) -> None:
        try:
            reponse = self._session.post(
                f"{self._domaine}/services/oauth2/token",
                data={
                    "grant_type": "client_credentials",
                    "client_id": self._client_id,
                    "client_secret": self._client_secret,
                },
                timeout=self._delai_http_s,
            )
        except requests.RequestException as erreur:
            raise ErreurTemporaire(f"Jeton OAuth : erreur réseau ({erreur}).") from erreur

        if reponse.status_code >= 500:
            raise ErreurTemporaire(f"Jeton OAuth : HTTP {reponse.status_code}.")
        if reponse.status_code != 200:
            # 400 invalid_client / invalid_grant : mauvaise configuration de l'app.
            raise ErreurSalesforce(
                f"Jeton OAuth refusé (HTTP {reponse.status_code}) : {reponse.text[:300]}"
            )

        donnees = reponse.json()
        self._jeton = donnees["access_token"]
        self._instance_url = donnees.get("instance_url", self._domaine).rstrip("/")
        LOGGER.info("Jeton Salesforce obtenu (%s).", self._instance_url)

    def verifier_connexion(self) -> str:
        """Obtient un jeton sans rien publier. Retourne l'instance_url."""
        self._obtenir_jeton()
        return self._instance_url or self._domaine

    def publier(self, evenements: Sequence[dict[str, Any]]) -> list[dict[str, Any]]:
        """Publie au plus 200 événements. Retourne un résultat par événement."""
        if len(evenements) > TAILLE_LOT_MAX:
            raise ValueError(f"Un lot contient au plus {TAILLE_LOT_MAX} événements.")
        if self._jeton is None:
            self._obtenir_jeton()

        reponse = self._envoyer(evenements)
        if reponse.status_code == 401:
            LOGGER.info("Jeton Salesforce expiré : nouveau jeton.")
            self._obtenir_jeton()
            reponse = self._envoyer(evenements)

        if reponse.status_code >= 500:
            raise ErreurTemporaire(f"sObject Collections : HTTP {reponse.status_code}.")
        if reponse.status_code != 200:
            raise ErreurSalesforce(
                f"sObject Collections refusé (HTTP {reponse.status_code}) : {reponse.text[:300]}"
            )
        return reponse.json()

    def _envoyer(self, evenements: Sequence[dict[str, Any]]) -> requests.Response:
        try:
            return self._session.post(
                f"{self._instance_url}/services/data/v{self._version_api}/composite/sobjects",
                headers={"Authorization": f"Bearer {self._jeton}"},
                json={"allOrNone": False, "records": list(evenements)},
                timeout=self._delai_http_s,
            )
        except requests.RequestException as erreur:
            raise ErreurTemporaire(f"sObject Collections : erreur réseau ({erreur}).") from erreur


class EnvoyeurLots:
    """Vide la file de la passerelle vers Salesforce toutes les 2 secondes."""

    def __init__(
        self,
        file_evenements: Queue,
        client: ClientSalesforce,
        dossier_echecs: Path = DOSSIER_ECHECS,
        intervalle_s: float = INTERVALLE_ENVOI_S,
        delais_essais_s: Sequence[float] = DELAIS_ESSAIS_S,
        dormir: Callable[[float], None] = time.sleep,
    ) -> None:
        self._file = file_evenements
        self._client = client
        self.intervalle_s = intervalle_s
        self._dossier_echecs = dossier_echecs
        self._intervalle_s = intervalle_s
        self._delais_essais_s = tuple(delais_essais_s)
        self._dormir = dormir
        self._arret = threading.Event()
        self._thread: threading.Thread | None = None
        self._verrou = threading.Lock()   # un seul envoi à la fois (boucle / arrêt)

    # --- cycle de vie -------------------------------------------------------

    def demarrer(self) -> None:
        self._thread = threading.Thread(
            target=self._boucle, name="envoi-salesforce", daemon=True
        )
        self._thread.start()

    def arreter(self) -> None:
        """Arrête la boucle puis envoie ce qui reste dans la file."""
        self._arret.set()
        if self._thread is not None:
            self._thread.join(timeout=30)
        self.vider()

    def _boucle(self) -> None:
        while not self._arret.wait(self._intervalle_s):
            try:
                self.vider()
            except Exception:  # la boucle ne doit jamais s'arrêter
                LOGGER.exception("Erreur inattendue pendant l'envoi à Salesforce.")

    # --- envoi --------------------------------------------------------------

    def vider(self) -> int:
        """Envoie tout le contenu de la file, par lots de 200. Retourne le nombre envoyé."""
        with self._verrou:
            envoyes = 0
            while True:
                lot = self._prendre_lot()
                if not lot:
                    return envoyes
                if self.envoyer_lot(lot):
                    envoyes += len(lot)

    def _prendre_lot(self) -> list[dict[str, Any]]:
        lot: list[dict[str, Any]] = []
        while len(lot) < TAILLE_LOT_MAX:
            try:
                lot.append(self._file.get_nowait())
            except Empty:
                break
        return lot

    def envoyer_lot(self, lot: list[dict[str, Any]]) -> bool:
        """Envoie un lot avec les nouveaux essais du contrat. False = écrit dans echecs/."""
        for essai in range(len(self._delais_essais_s) + 1):
            try:
                resultats = self._client.publier(lot)
            except ErreurTemporaire as erreur:
                if essai < len(self._delais_essais_s):
                    delai = self._delais_essais_s[essai]
                    LOGGER.warning(
                        "%s Nouvel essai %d/%d dans %s s.",
                        erreur, essai + 1, len(self._delais_essais_s), delai,
                    )
                    self._dormir(delai)
                    continue
                self._ecrire_echec(lot, str(erreur))
                return False
            except ErreurSalesforce as erreur:
                LOGGER.error("%s", erreur)
                self._ecrire_echec(lot, str(erreur))
                return False

            self._journaliser_resultats(lot, resultats)
            return True
        return False  # pragma: no cover - la boucle retourne toujours avant

    def _journaliser_resultats(
        self, lot: list[dict[str, Any]], resultats: list[dict[str, Any]]
    ) -> None:
        refuses = 0
        for evenement, resultat in zip(lot, resultats):
            if not resultat.get("success"):
                refuses += 1
                messages = "; ".join(
                    f"{e.get('statusCode')}: {e.get('message')}"
                    for e in resultat.get("errors", [])
                )
                LOGGER.error(
                    "Événement refusé par Salesforce (type=%s, borne=%s, message_id=%s) : %s",
                    evenement.get("Type__c"),
                    evenement.get("Code_Borne__c"),
                    evenement.get("Message_Id__c"),
                    messages,
                )
        LOGGER.info(
            "Lot envoyé à Salesforce : %d événement(s), %d refusé(s).",
            len(lot), refuses,
        )

    def _ecrire_echec(self, lot: list[dict[str, Any]], raison: str) -> None:
        maintenant = datetime.now(timezone.utc)
        chemin = self._dossier_echecs / f"{maintenant:%Y-%m-%d}.jsonl"
        chemin.parent.mkdir(parents=True, exist_ok=True)
        with chemin.open("a", encoding="utf-8") as fichier:
            for evenement in lot:
                ligne = {
                    "date_echec": maintenant.isoformat(timespec="seconds"),
                    "raison": raison,
                    "evenement": evenement,
                }
                fichier.write(json.dumps(ligne, ensure_ascii=False) + "\n")
        LOGGER.error(
            "Échec définitif : %d événement(s) écrits dans %s (à renvoyer avec "
            "python gateway/renvoyer_echecs.py).",
            len(lot), chemin,
        )
