"""File durable des événements MQTT QoS 1 (VC-82, phase 2).

Rôle : qu'une coupure de Mosquitto ou un redémarrage du processus ne fasse
perdre aucun message QoS 1 (boot, status, session/start, session/stop). Les
messages sont écrits dans une base SQLite *avant* toute tentative de
publication, puis supprimés uniquement à réception du PUBACK. Au rétablissement
de la connexion, les messages restants sont rejoués dans l'ordre.

Conception (protections VC-82) :
  - un UNIQUE thread worker possède la connexion SQLite et effectue toutes les
    opérations disque et les appels publish(). Les callbacks réseau paho
    (on_publish, on_connect) ne font que déposer une commande dans une file
    mémoire : aucune I/O disque dans un callback (protection 8) ;
  - la sérialisation par ce worker supprime la course `on_publish` avant
    l'enregistrement de `pending[mid]` (protection 1), garantit l'ordre FIFO et
    interdit les rejeux concurrents (protections 3 et 6) ;
  - une erreur SQLite n'efface jamais la base : elle est journalisée et
    propagée pour empêcher une confirmation métier (protection 4) ;
  - la saturation lève une erreur explicite, sans suppression silencieuse
    (protection 5).

Les QoS 0 (meter, heartbeat) ne passent pas par ce module.
"""

import logging
import queue
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

LOGGER = logging.getLogger(__name__)


class FileQoS1Erreur(Exception):
    """Persistance QoS 1 impossible (disque, base indisponible)."""


class FileQoS1Pleine(FileQoS1Erreur):
    """La file a atteint sa capacité maximale."""


_SCHEMA = """
CREATE TABLE IF NOT EXISTS file_qos1 (
    seq        INTEGER PRIMARY KEY AUTOINCREMENT,
    message_id TEXT UNIQUE NOT NULL,
    topic      TEXT NOT NULL,
    payload    TEXT NOT NULL,
    qos        INTEGER NOT NULL,
    retain     INTEGER NOT NULL,
    cree_le    TEXT NOT NULL
)
"""

# Fonction de publication injectée : (topic, payload, qos, retain) -> mid | None.
# Renvoie le `mid` paho si la publication a été acceptée (connecté), sinon None
# (le message reste en file et sera rejoué).
PublierFn = Callable[[str, str, int, bool], int | None]


def _maintenant() -> str:
    return datetime.now(timezone.utc).isoformat()


class FileQoS1:
    def __init__(self, chemin, publier_fn: PublierFn, *, capacite: int = 10000):
        self._chemin = Path(chemin)
        self._publier_fn = publier_fn
        self._capacite = capacite

        self._commandes: queue.Queue = queue.Queue()
        self._pending: dict[int, int] = {}      # mid paho -> seq (connexion courante)
        self._erreur_demarrage: Exception | None = None
        self._ARRET = object()

        self._chemin.parent.mkdir(parents=True, exist_ok=True)
        self._thread = threading.Thread(target=self._boucle, name="file-qos1", daemon=True)
        self._thread.start()

    # ------------------------------------------------------------
    # API publique (appelée depuis d'autres threads)
    # ------------------------------------------------------------

    def enqueuer_durable(self, message_id, topic, payload, qos, retain, *, timeout=5.0) -> None:
        """Persiste un message QoS 1 et ne rend la main qu'après le COMMIT.

        Lève FileQoS1Erreur / FileQoS1Pleine si la persistance échoue, afin que
        l'appelant n'effectue pas de confirmation métier (protections 4 et 5).
        """
        resultat: dict = {}
        fini = threading.Event()
        self._commandes.put(("enqueue", (message_id, topic, payload, qos, retain), resultat, fini))
        if not fini.wait(timeout):
            raise FileQoS1Erreur("délai dépassé pour la persistance QoS 1")
        if resultat.get("erreur") is not None:
            raise resultat["erreur"]

    def confirmer(self, mid: int) -> None:
        """PUBACK reçu (depuis on_publish). Non bloquant, aucune I/O ici."""
        self._commandes.put(("ack", mid, None, None))

    def rejouer(self) -> None:
        """Reconnexion établie (depuis on_connect). Non bloquant."""
        self._commandes.put(("replay", None, None, None))

    def compter(self, *, timeout=5.0) -> int:
        resultat: dict = {}
        fini = threading.Event()
        self._commandes.put(("count", None, resultat, fini))
        fini.wait(timeout)
        return resultat.get("valeur", 0)

    def fermer(self) -> None:
        self._commandes.put((self._ARRET, None, None, None))
        self._thread.join(timeout=5.0)

    # ------------------------------------------------------------
    # Worker : seul propriétaire de la connexion SQLite
    # ------------------------------------------------------------

    def _boucle(self) -> None:
        conn = self._ouvrir()
        try:
            while True:
                op, arg, resultat, fini = self._commandes.get()
                try:
                    if op is self._ARRET:
                        return
                    if conn is None:
                        # Base indisponible : on refuse l'enqueue sans rien effacer.
                        if resultat is not None:
                            resultat["erreur"] = self._erreur_demarrage
                        continue
                    if op == "enqueue":
                        self._enqueue(conn, arg, resultat)
                    elif op == "ack":
                        self._ack(conn, arg)
                    elif op == "replay":
                        self._replay(conn)
                    elif op == "count":
                        resultat["valeur"] = conn.execute(
                            "SELECT COUNT(*) FROM file_qos1"
                        ).fetchone()[0]
                finally:
                    if fini is not None:
                        fini.set()
                    self._commandes.task_done()
        finally:
            if conn is not None:
                conn.close()

    def _ouvrir(self) -> sqlite3.Connection | None:
        try:
            conn = sqlite3.connect(self._chemin)
            conn.execute("PRAGMA journal_mode=WAL")
            conn.execute(_SCHEMA)
            conn.commit()
            return conn
        except sqlite3.Error as erreur:
            # Ne jamais effacer/recréer : on signale l'indisponibilité (protection 4).
            LOGGER.exception("Ouverture SQLite impossible : persistance QoS 1 indisponible")
            self._erreur_demarrage = FileQoS1Erreur(str(erreur))
            return None

    def _enqueue(self, conn, arg, resultat) -> None:
        message_id, topic, payload, qos, retain = arg
        try:
            nb = conn.execute("SELECT COUNT(*) FROM file_qos1").fetchone()[0]
            if nb >= self._capacite:
                resultat["erreur"] = FileQoS1Pleine(
                    f"file QoS 1 saturée ({nb} >= {self._capacite})"
                )
                LOGGER.error("File QoS 1 saturée : message %s refusé (non perdu, non livré).",
                             message_id)
                return
            try:
                curseur = conn.execute(
                    "INSERT INTO file_qos1(message_id, topic, payload, qos, retain, cree_le) "
                    "VALUES (?, ?, ?, ?, ?, ?)",
                    (message_id, topic, payload, qos, int(retain), _maintenant()),
                )
                conn.commit()
                seq = curseur.lastrowid
            except sqlite3.IntegrityError:
                # message_id déjà présent : déjà durable, on ne republie pas (idempotent).
                conn.rollback()
                return
        except sqlite3.Error as erreur:
            conn.rollback()
            LOGGER.exception("Erreur SQLite à l'enregistrement QoS 1")
            resultat["erreur"] = FileQoS1Erreur(str(erreur))
            return

        # COMMIT réussi => message durable. Tentative de publication best-effort.
        self._publier_ligne(seq, topic, payload, qos, bool(retain))

    def _publier_ligne(self, seq, topic, payload, qos, retain) -> None:
        try:
            mid = self._publier_fn(topic, payload, qos, retain)
        except Exception:
            LOGGER.exception("Publication QoS 1 échouée ; message conservé en file")
            mid = None
        if mid is not None:
            # Enregistré AVANT de traiter le moindre ack : pas de course (protection 1).
            self._pending[mid] = seq

    def _ack(self, conn, mid) -> None:
        seq = self._pending.pop(mid, None)
        if seq is None:
            return
        try:
            conn.execute("DELETE FROM file_qos1 WHERE seq = ?", (seq,))
            conn.commit()
        except sqlite3.Error:
            conn.rollback()
            LOGGER.exception("Erreur SQLite à la suppression après PUBACK")

    def _replay(self, conn) -> None:
        # Nouvelle connexion MQTT : les anciens mid ne sont plus valides.
        self._pending.clear()
        lignes = conn.execute(
            "SELECT seq, topic, payload, qos, retain FROM file_qos1 ORDER BY seq ASC"
        ).fetchall()
        for seq, topic, payload, qos, retain in lignes:
            self._publier_ligne(seq, topic, payload, qos, bool(retain))
