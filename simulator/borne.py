"""Borne de recharge simulée — client OCPP 1.6J (VC-74).

Une instance de `Borne` :
  1. se connecte au serveur central (csms.py) sur ws://{hote}:{port}/{code_borne}
  2. envoie BootNotification puis StatusNotification Available / NoError
  3. envoie un Heartbeat toutes les 60 s (intervalle renvoyé par le CSMS)
  4. envoie des MeterValues toutes les 30 s (valeurs issues de mesures.py, VC-75)
  5. enchaîne des sessions de recharge aléatoires avec des badges clients

Les pannes (VC-76) passent par `passer_en_panne()` et `reparer()`.

Toutes les durées sont réglables dans le .env (voir .env.example), ce qui
permet un « mode démo » avec des sessions courtes.
"""

import asyncio
import logging
import os
import random
from datetime import datetime, timezone

import websockets
from ocpp.v16 import ChargePoint, call
from ocpp.v16.enums import (
    ChargePointErrorCode,
    ChargePointStatus,
    Measurand,
    Reason,
    UnitOfMeasure,
)

from config import OCPP_PORT, BorneConfig
from mesures import ModeleMesures


LOG = logging.getLogger("voltcare.borne")


# ============================================================
# PARAMÈTRES DE SIMULATION (surchargeables dans le .env)
# ============================================================

def _env_float(nom: str, defaut: float) -> float:
    valeur = os.getenv(nom)
    return float(valeur) if valeur not in (None, "") else defaut


# 127.0.0.1 plutôt que localhost : sous Windows, localhost essaie d'abord IPv6
# (::1) alors que le CSMS n'écoute qu'en IPv4, ce qui ajoute ~2 s par connexion.
CSMS_HOTE = os.getenv("CSMS_HOTE", "127.0.0.1")

# Contrat MQTT §3 : mesures toutes les 30 s, heartbeat toutes les 60 s.
INTERVALLE_MESURES_S = _env_float("INTERVALLE_MESURES_S", 30)
INTERVALLE_HEARTBEAT_S = _env_float("INTERVALLE_HEARTBEAT_S", 60)

# Cycle de session (en secondes).
PAUSE_MIN_S = _env_float("PAUSE_MIN_S", 120)        # borne libre entre deux sessions
PAUSE_MAX_S = _env_float("PAUSE_MAX_S", 900)
SESSION_MIN_S = _env_float("SESSION_MIN_S", 600)     # durée d'une recharge
SESSION_MAX_S = _env_float("SESSION_MAX_S", 2700)
PREPARATION_S = _env_float("PREPARATION_S", 5)      # câble branché avant la charge
FIN_S = _env_float("FIN_S", 5)                      # câble encore branché après

# Badges : les 3 clients de démo (donnees-demo.apex) + parfois un badge inconnu.
BADGES_CLIENTS = ("CLI-0001", "CLI-0002", "CLI-0003")
PROBA_BADGE_INCONNU = _env_float("PROBA_BADGE_INCONNU", 0.1)


def maintenant_iso() -> str:
    return (
        datetime.now(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


# ============================================================
# BORNE
# ============================================================

class Borne(ChargePoint):
    """Borne simulée. Un seul connecteur (connecteur_id = 1, contrat §1)."""

    CONNECTEUR = 1

    def __init__(self, config: BorneConfig, connexion, *, seed: int | None = None):
        super().__init__(config.code, connexion)
        self.config = config
        self.code = config.code
        self.mesures = ModeleMesures(config, seed=seed)
        self._rng = random.Random(seed)

        self.statut: str = ChargePointStatus.unavailable
        self.code_erreur: str = ChargePointErrorCode.no_error
        self.transaction_id: int | None = None
        self.id_tag: str | None = None

        self._en_panne = asyncio.Event()     # posé pendant une panne
        self._reparee = asyncio.Event()      # posé quand la borne fonctionne
        self._reparee.set()
        self._session_annulee = asyncio.Event()
        self._verrou = asyncio.Lock()        # un seul message OCPP « métier » à la fois
        self._heartbeat_s = INTERVALLE_HEARTBEAT_S
        self._surchauffe_en_cours = False

    # --------------------------------------------------------
    # Envoi des messages OCPP
    # --------------------------------------------------------

    async def envoyer_boot(self) -> None:
        reponse = await self.call(
            call.BootNotification(
                charge_point_vendor=self.config.fabricant,
                charge_point_model=self.config.modele,
                firmware_version=self.config.firmware,
            )
        )
        if reponse.status != "Accepted":
            raise RuntimeError(f"{self.code} : BootNotification refusé ({reponse.status}).")
        if reponse.interval:
            # Intervalle imposé par le CSMS (60 s), sauf si le .env en demande un plus court.
            self._heartbeat_s = min(float(reponse.interval), INTERVALLE_HEARTBEAT_S)
        LOG.info("[%s] Boot accepté (heartbeat %ss)", self.code, self._heartbeat_s)

    async def envoyer_statut(self, statut: str, code_erreur: str = ChargePointErrorCode.no_error,
                             info: str | None = None) -> None:
        self.statut = statut
        self.code_erreur = code_erreur
        await self.call(
            call.StatusNotification(
                connector_id=self.CONNECTEUR,
                error_code=code_erreur,
                status=statut,
                info=info[:50] if info else None,
                timestamp=maintenant_iso(),
            )
        )
        LOG.info("[%s] Statut %s / %s", self.code, statut, code_erreur)

    async def envoyer_mesures(self) -> None:
        mesure = self.mesures.pas(INTERVALLE_MESURES_S)
        valeurs = [
            (mesure.energie_wh, Measurand.energy_active_import_register, UnitOfMeasure.wh),
            (mesure.puissance_w, Measurand.power_active_import, UnitOfMeasure.w),
            (mesure.tension_v, Measurand.voltage, UnitOfMeasure.v),
            (mesure.courant_a, Measurand.current_import, UnitOfMeasure.a),
            (mesure.temperature_c, Measurand.temperature, UnitOfMeasure.celsius),
        ]
        await self.call(
            call.MeterValues(
                connector_id=self.CONNECTEUR,
                transaction_id=self.transaction_id,
                meter_value=[{
                    "timestamp": maintenant_iso(),
                    "sampled_value": [
                        {"value": str(valeur), "measurand": measurand, "unit": unite}
                        for valeur, measurand, unite in valeurs
                    ],
                }],
            )
        )

    # --------------------------------------------------------
    # Sessions de recharge
    # --------------------------------------------------------

    def _choisir_badge(self) -> str:
        if self._rng.random() < PROBA_BADGE_INCONNU:
            return f"INCONNU-{self._rng.randint(1000, 9999)}"
        return self._rng.choice(BADGES_CLIENTS)

    async def demarrer_session(self, id_tag: str | None = None) -> int | None:
        """Preparing → StartTransaction → Charging. Renvoie le transaction_id."""
        async with self._verrou:
            if self.transaction_id is not None or self._en_panne.is_set():
                return None
            id_tag = id_tag or self._choisir_badge()
            await self.envoyer_statut(ChargePointStatus.preparing)
            await asyncio.sleep(PREPARATION_S)

            reponse = await self.call(
                call.StartTransaction(
                    connector_id=self.CONNECTEUR,
                    id_tag=id_tag,
                    meter_start=self.mesures.index_energie_wh,
                    timestamp=maintenant_iso(),
                )
            )
            if reponse.id_tag_info.get("status") != "Accepted" or not reponse.transaction_id:
                LOG.warning("[%s] Session refusée par le CSMS : %s", self.code, reponse.id_tag_info)
                await self.envoyer_statut(ChargePointStatus.available)
                return None

            # On garde exactement le transaction_id renvoyé par le serveur central.
            self.transaction_id = reponse.transaction_id
            self.id_tag = id_tag
            self.mesures.demarrer_session()
            await self.envoyer_statut(ChargePointStatus.charging)
            LOG.info("[%s] Session %s démarrée (badge %s)", self.code, self.transaction_id, id_tag)
            return self.transaction_id

    async def arreter_session(self, raison: str = Reason.local) -> None:
        """StopTransaction → Finishing → Available (sauf en panne)."""
        async with self._verrou:
            await self._arreter_session_sans_verrou(raison)

    async def _arreter_session_sans_verrou(self, raison: str) -> None:
        if self.transaction_id is None:
            return
        self.mesures.arreter_session()
        await self.call(
            call.StopTransaction(
                meter_stop=self.mesures.index_energie_wh,
                timestamp=maintenant_iso(),
                transaction_id=self.transaction_id,
                id_tag=self.id_tag,
                reason=raison,
            )
        )
        LOG.info("[%s] Session %s terminée (%s)", self.code, self.transaction_id, raison)
        self.transaction_id = None
        self.id_tag = None
        self._session_annulee.set()

        if not self._en_panne.is_set():
            await self.envoyer_statut(ChargePointStatus.finishing)
            await asyncio.sleep(FIN_S)
            await self.envoyer_statut(ChargePointStatus.available)

    # --------------------------------------------------------
    # Pannes (utilisé par VC-76)
    # --------------------------------------------------------

    async def passer_en_panne(self, code_erreur: str, info: str | None = None) -> None:
        """Arrête la session en cours (EmergencyStop) puis passe Faulted."""
        async with self._verrou:
            self._en_panne.set()
            self._reparee.clear()
            await self._arreter_session_sans_verrou(Reason.emergency_stop)
            await self.envoyer_statut(ChargePointStatus.faulted, code_erreur, info)

    async def reparer(self) -> None:
        """Commande « reparer » : Available / NoError, température normale."""
        async with self._verrou:
            self.mesures.arreter_surchauffe()
            self._surchauffe_en_cours = False
            self._en_panne.clear()
            await self.envoyer_statut(ChargePointStatus.available)
            self._reparee.set()
            

    @property
    def en_panne(self) -> bool:
        return self._en_panne.is_set()

    # --------------------------------------------------------
    # Boucles
    # --------------------------------------------------------

    async def _boucle_heartbeat(self) -> None:
        while True:
            await asyncio.sleep(self._heartbeat_s)
            await self.call(call.Heartbeat())

    async def _boucle_mesures(self) -> None:
        while True:
            await asyncio.sleep(INTERVALLE_MESURES_S)
            await self.envoyer_mesures()

            from pannes import (
                surveiller_temperature,
                declencher_panne_aleatoire,
            )

            # Vérifier si une surchauffe a atteint le seuil critique.
            panne_temperature = await surveiller_temperature(
                self,
                self.mesures.temperature_c,
            )

            # Si aucune panne thermique, tenter une panne aléatoire.
            if not panne_temperature:
                await declencher_panne_aleatoire(self)
                
    async def _attendre(self, duree_s: float) -> bool:
        """Attend duree_s ; renvoie False si la session est interrompue (panne)."""
        self._session_annulee.clear()
        try:
            await asyncio.wait_for(self._session_annulee.wait(), timeout=duree_s)
            return False
        except asyncio.TimeoutError:
            return True

    async def _boucle_sessions(self) -> None:
        while True:
            await self._reparee.wait()
            await asyncio.sleep(self._rng.uniform(PAUSE_MIN_S, PAUSE_MAX_S))
            if self.en_panne:
                continue
            if await self.demarrer_session() is None:
                continue
            if await self._attendre(self._rng.uniform(SESSION_MIN_S, SESSION_MAX_S)):
                await self.arreter_session(
                    self._rng.choice([Reason.local, Reason.ev_disconnected])
                )

    async def demarrer(self) -> None:
        """Démarre la borne : écoute OCPP, boot, statut, puis les 3 boucles."""
        ecoute = asyncio.create_task(self.start())
        try:
            await self.envoyer_boot()
            await self.envoyer_statut(ChargePointStatus.available)
            await asyncio.gather(
                ecoute,
                self._boucle_heartbeat(),
                self._boucle_mesures(),
                self._boucle_sessions(),
            )
        finally:
            ecoute.cancel()


# ============================================================
# CONNEXION AU SERVEUR CENTRAL
# ============================================================

async def lancer_borne(config: BorneConfig, bornes: dict[str, "Borne"],
                       *, seed: int | None = None) -> None:
    """Connecte une borne au CSMS et la fait tourner jusqu'à l'arrêt.

    La borne est ajoutée au dictionnaire `bornes` (utilisé par la console de
    commandes de VC-76 : panne / reparer / etat).
    """
    url = f"ws://{CSMS_HOTE}:{OCPP_PORT}/{config.code}"
    async with websockets.connect(url, subprotocols=["ocpp1.6"]) as connexion:
        borne = Borne(config, connexion, seed=seed)
        bornes[config.code] = borne
        LOG.info("[%s] Connectée à %s", config.code, url)
        await borne.demarrer()
