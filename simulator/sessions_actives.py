"""Persistance locale des sessions actives des bornes (VC-82 — reprise après
arrêt complet du simulateur).

Problème traité : si une borne a une transaction active, que le CSMS devient
indisponible et que `main.py` est arrêté, l'état mémoire de la borne est perdu.
Au redémarrage, une nouvelle instance ne connaît plus la transaction et
n'enverrait jamais son StopTransaction → session fantôme côté Salesforce.

Ce module conserve sur disque le minimum nécessaire pour qu'au redémarrage une
nouvelle instance retrouve la transaction et la clôture (StopTransaction Other),
en s'appuyant sur `_reconcilier_session_interrompue()` et le registre persistant
du CSMS (qui reconnaît le StopTransaction).

Un fichier JSON par borne (écriture atomique : fichier temporaire puis
remplacement) dans `simulator/data/`. Les défaillances disque ne sont pas
ignorées : elles remontent à l'appelant.
"""

import json
import logging
import threading
from pathlib import Path

LOGGER = logging.getLogger(__name__)


class SessionsActives:
    """Stockage fichier des transactions actives, une entrée par code borne."""

    def __init__(self, dossier) -> None:
        self._dossier = Path(dossier)
        self._dossier.mkdir(parents=True, exist_ok=True)   # échec = remonté
        self._verrou = threading.Lock()

    def _chemin(self, code: str) -> Path:
        return self._dossier / f"session_active_{code}.json"

    def enregistrer(self, code: str, transaction_id: int, id_tag: str | None,
                    compteur_debut_wh: int, compteur_wh: int) -> None:
        """Écrit (atomiquement) l'état d'une session active. Lève en cas d'échec."""
        enreg = {
            "code_borne": code,
            "transaction_id": transaction_id,
            "id_tag": id_tag,
            "compteur_debut_wh": compteur_debut_wh,
            "compteur_wh": compteur_wh,
        }
        chemin = self._chemin(code)
        temporaire = chemin.with_name(chemin.name + ".tmp")
        with self._verrou:
            temporaire.write_text(json.dumps(enreg), encoding="utf-8")
            temporaire.replace(chemin)      # remplacement atomique

    def lire(self, code: str) -> dict | None:
        """Relit l'état persisté d'une borne, ou None. Une corruption remonte."""
        try:
            contenu = self._chemin(code).read_text(encoding="utf-8")
        except FileNotFoundError:
            return None
        return json.loads(contenu)

    def supprimer(self, code: str) -> None:
        with self._verrou:
            self._chemin(code).unlink(missing_ok=True)


class _SessionsNulles:
    """Pas de persistance : comportement inchangé (défaut, tests existants)."""

    def enregistrer(self, *args, **kwargs) -> None:
        pass

    def lire(self, code: str) -> dict | None:
        return None

    def supprimer(self, code: str) -> None:
        pass


# Instance par défaut injectée dans Borne quand aucune persistance n'est fournie.
SESSIONS_NULLES = _SessionsNulles()
