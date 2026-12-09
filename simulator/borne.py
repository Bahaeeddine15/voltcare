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
from websockets.exceptions import WebSocketException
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
from sessions_actives import SESSIONS_NULLES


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

# Reconnexion automatique au CSMS (VC-82) : attente progressive + jitter, pour
# qu'une coupure ou un redémarrage du serveur central ne tue pas la borne et que
# les 15 bornes ne se reconnectent pas toutes au même instant.
RECONNEXION_DELAI_INITIAL_S = _env_float("RECONNEXION_DELAI_INITIAL_S", 1.0)
RECONNEXION_DELAI_MAX_S = _env_float("RECONNEXION_DELAI_MAX_S", 30.0)

# Arrêt propre (VC-82 phase 3) : délai maximal de la séquence d'extinction d'une
# borne, pour ne jamais rester bloqué si le CSMS ne répond plus.
ARRET_BORNE_TIMEOUT_S = _env_float("ARRET_BORNE_TIMEOUT_S", 5.0)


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

    def __init__(self, config: BorneConfig, connexion, *, seed: int | None = None,
                 sessions=None):
        super().__init__(config.code, connexion)
        self.config = config
        self.code = config.code
        self.mesures = ModeleMesures(config, seed=seed)
        self._rng = random.Random(seed)

        # Persistance locale des sessions actives (VC-82 reprise après arrêt).
        # Par défaut aucune persistance : comportement inchangé pour les appels
        # directs et les tests existants ; main.py injecte un vrai stockage.
        self._sessions = sessions or SESSIONS_NULLES

        self.statut: str = ChargePointStatus.unavailable
        self.code_erreur: str = ChargePointErrorCode.no_error
        self.transaction_id: int | None = None
        self.id_tag: str | None = None
        self._compteur_debut_wh: int | None = None
        # Fixé lors d'une restauration après redémarrage complet : index à
        # utiliser comme meter_stop pour clôturer l'ancienne session, afin de ne
        # PAS compter l'énergie « produite » par le temps écoulé pendant l'arrêt.
        self._compteur_reconciliation_wh: int | None = None

        self._en_panne = asyncio.Event()     # posé pendant une panne
        self._reparee = asyncio.Event()      # posé quand la borne fonctionne
        self._reparee.set()
        self._session_annulee = asyncio.Event()
        self._verrou = asyncio.Lock()        # un seul message OCPP « métier » à la fois
        self._heartbeat_s = INTERVALLE_HEARTBEAT_S
        self._surchauffe_en_cours = False

        # Arrêt propre (VC-82 phase 3). Partagé par lancer_borne/main quand on
        # demande l'extinction ; par défaut un Event jamais posé (comportement
        # inchangé pour les appels directs et les tests existants).
        self._arret = asyncio.Event()

        # VC-82 : posé si une reconnexion survient alors qu'une transaction est
        # active. Le CSMS a pu perdre ce transaction_id (voir limite documentée).
        self.session_interrompue_par_reconnexion = False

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

        # Met à jour le dernier index connu de la session active (VC-82 reprise) :
        # un redémarrage clôturera la session avec cette valeur réelle, et non
        # l'index « gonflé » par le temps écoulé pendant l'arrêt.
        if self.transaction_id is not None and self.mesures.en_charge:
            try:
                self._sessions.enregistrer(
                    self.code, self.transaction_id, self.id_tag,
                    self._compteur_debut_wh, mesure.energie_wh,
                )
            except Exception:
                LOG.warning("[%s] Mise à jour de la session persistée échouée", self.code)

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

            compteur_debut = self.mesures.index_energie_wh
            reponse = await self.call(
                call.StartTransaction(
                    connector_id=self.CONNECTEUR,
                    id_tag=id_tag,
                    meter_start=compteur_debut,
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

            # Persistance locale AVANT de considérer la recharge opérationnelle
            # (VC-82 reprise) : permet de clôturer la session après un arrêt
            # complet du simulateur. Si elle échoue, on clôture immédiatement la
            # session qu'on vient d'ouvrir pour ne pas laisser d'état non
            # récupérable (la défaillance n'est pas ignorée).
            try:
                self._sessions.enregistrer(
                    self.code, self.transaction_id, id_tag, compteur_debut, compteur_debut
                )
            except Exception:
                LOG.exception("[%s] Persistance de session impossible : clôture immédiate",
                              self.code)
                await self._arreter_session_sans_verrou(Reason.other)
                return None

            self._compteur_debut_wh = compteur_debut
            self.mesures.demarrer_session()
            await self.envoyer_statut(ChargePointStatus.charging)
            LOG.info("[%s] Session %s démarrée (badge %s)", self.code, self.transaction_id, id_tag)
            return self.transaction_id

    async def recharger_avec_badge(self, id_tag: str, duree_s: float) -> bool:
        """Commande console « recharge » : session immédiate avec un badge donné
        (démo du portail client : la recharge d'un nouveau client lui est rattachée).

        Renvoie False si la borne est occupée ou en panne (aucune session ouverte).
        La session s'arrête seule après duree_s, ou plus tôt en cas de panne.
        """
        if await self.demarrer_session(id_tag) is None:
            return False
        if await self._attendre(duree_s):
            await self.arreter_session(Reason.local)
        return True

    async def arreter_session(self, raison: str = Reason.local) -> None:
        """StopTransaction → Finishing → Available (sauf en panne)."""
        async with self._verrou:
            await self._arreter_session_sans_verrou(raison)

    async def _arreter_session_sans_verrou(self, raison: str) -> bool:
        """Envoie StopTransaction et ne clôt l'état local QUE si le CSMS confirme.

        Renvoie True si la session est clôturée (CSMS `Accepted`), False si le
        CSMS refuse : dans ce cas `transaction_id`/`id_tag` sont CONSERVÉS pour
        pouvoir retenter l'arrêt (à la réparation ou à la prochaine reconnexion),
        et aucune nouvelle session ne peut démarrer entre-temps (garde de
        `demarrer_session`). Une erreur de communication (`self.call` qui lève)
        se propage sans effacer l'état non plus.
        """
        if self.transaction_id is None:
            return True  # déjà clôturée : anti double-arrêt
        self.mesures.arreter_session()
        reponse = await self.call(
            call.StopTransaction(
                meter_stop=self.mesures.index_energie_wh,
                timestamp=maintenant_iso(),
                transaction_id=self.transaction_id,
                id_tag=self.id_tag,
                reason=raison,
            )
        )
        if reponse.id_tag_info.get("status") != "Accepted":
            LOG.warning(
                "[%s] StopTransaction refusé : session %s conservée pour réessai (%s)",
                self.code, self.transaction_id, reponse.id_tag_info,
            )
            return False

        LOG.info("[%s] Session %s terminée (%s)", self.code, self.transaction_id, raison)
        self.transaction_id = None
        self.id_tag = None
        self._compteur_debut_wh = None
        self._session_annulee.set()
        self._sessions.supprimer(self.code)   # clôture confirmée : plus rien à reprendre

        if not self._en_panne.is_set():
            await self.envoyer_statut(ChargePointStatus.finishing)
            await asyncio.sleep(FIN_S)
            await self.envoyer_statut(ChargePointStatus.available)
        return True

    # --------------------------------------------------------
    # Pannes (utilisé par VC-76)
    # --------------------------------------------------------

    async def passer_en_panne(self, code_erreur: str, info: str | None = None) -> None:
        """Arrête la session en cours (EmergencyStop) puis passe Faulted."""
        async with self._verrou:
            self._en_panne.set()
            self._reparee.clear()
            # Coupe la source artificielle de surchauffe au basculement : sans ce
            # reset, le supplément thermique resterait actif pendant l'état
            # Faulted et la température continuerait de monter au lieu de
            # redescendre. Le refroidissement progressif du modèle physique
            # reprend ensuite normalement (VC-89).
            self.mesures.arreter_surchauffe()
            self._surchauffe_en_cours = False
            await self._arreter_session_sans_verrou(Reason.emergency_stop)
            await self.envoyer_statut(ChargePointStatus.faulted, code_erreur, info)

    async def reparer(self) -> None:
        """Commande « reparer » : Available / NoError, température normale, plus d'usure."""
        async with self._verrou:
            self.mesures.arreter_surchauffe()
            self.mesures.arreter_usure_demo()   # le technicien a remplacé la pièce usée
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

    async def _reconcilier_session_interrompue(self) -> None:
        """Clôt par StopTransaction(Other) une session restée active après une
        reconnexion (VC-82, option C).

        Le CSMS reconnaît cette transaction via son registre persistant. On
        n'efface le transaction_id local qu'après confirmation `Accepted` : en
        cas d'échec ou de refus, l'état est conservé (pas de nouvelle session
        possible) pour un réessai à la prochaine reconnexion.
        """
        async with self._verrou:
            if self.transaction_id is None:
                self.session_interrompue_par_reconnexion = False
                return

            if self._compteur_reconciliation_wh is not None:
                # Restauration après redémarrage complet : on utilise le dernier
                # index persisté (pas l'index courant « gonflé » par l'arrêt).
                meter_stop = self._compteur_reconciliation_wh
            else:
                # Reconnexion dans le même process : index courant fiable.
                self.mesures.arreter_session()
                meter_stop = self.mesures.index_energie_wh

            try:
                reponse = await self.call(
                    call.StopTransaction(
                        meter_stop=meter_stop,
                        timestamp=maintenant_iso(),
                        transaction_id=self.transaction_id,
                        id_tag=self.id_tag,
                        reason=Reason.other,
                    )
                )
            except Exception as erreur:
                LOG.warning("[%s] Réconciliation : StopTransaction échoué (%s), "
                            "réessai à la prochaine reconnexion", self.code, erreur)
                return

            if reponse.id_tag_info.get("status") != "Accepted":
                LOG.warning("[%s] Réconciliation refusée par le CSMS : %s",
                            self.code, reponse.id_tag_info)
                return

            LOG.info("[%s] Session interrompue %s clôturée (Other)",
                     self.code, self.transaction_id)
            self.transaction_id = None
            self.id_tag = None
            self._compteur_debut_wh = None
            self._compteur_reconciliation_wh = None
            self.session_interrompue_par_reconnexion = False
            self._sessions.supprimer(self.code)   # clôture confirmée

            # Retour à un statut cohérent, sauf si une panne est active (VC-76).
            if not self._en_panne.is_set():
                await self.envoyer_statut(ChargePointStatus.available)

    def restaurer_session(self, enreg: dict) -> None:
        """Restaure une transaction active persistée par une instance précédente
        (redémarrage complet du simulateur). La clôture se fera via
        `_reconcilier_session_interrompue()` au démarrage, avant les boucles.
        """
        self.transaction_id = enreg["transaction_id"]
        self.id_tag = enreg.get("id_tag")
        self._compteur_debut_wh = enreg.get("compteur_debut_wh")
        self._compteur_reconciliation_wh = enreg.get("compteur_wh")
        self.session_interrompue_par_reconnexion = True

    async def _arreter_pour_extinction(self) -> None:
        """Séquence d'arrêt propre d'UNE borne (VC-82 phase 3).

        Exécutée pendant que la connexion est encore ouverte :
          - si une transaction est active, StopTransaction(Other) et on n'efface
            l'état QUE sur confirmation `Accepted` (sinon on conserve pour trace) ;
          - puis StatusNotification(Unavailable/NoError), SAUF si la borne est en
            panne (on préserve alors le statut Faulted, VC-76).

        Aucun échec (CSMS indisponible) n'est présenté comme une confirmation :
        tout est journalisé et l'état récupérable est conservé.
        """
        async with self._verrou:
            if self.transaction_id is not None:
                self.mesures.arreter_session()
                try:
                    reponse = await self.call(
                        call.StopTransaction(
                            meter_stop=self.mesures.index_energie_wh,
                            timestamp=maintenant_iso(),
                            transaction_id=self.transaction_id,
                            id_tag=self.id_tag,
                            reason=Reason.other,
                        )
                    )
                except Exception as erreur:
                    LOG.warning("[%s] Arrêt : StopTransaction impossible (%s) ; "
                                "session %s conservée", self.code, erreur, self.transaction_id)
                    return
                if reponse.id_tag_info.get("status") != "Accepted":
                    LOG.warning("[%s] Arrêt : StopTransaction non confirmé ; "
                                "session %s conservée : %s",
                                self.code, self.transaction_id, reponse.id_tag_info)
                    return
                LOG.info("[%s] Arrêt : session %s clôturée (Other)",
                         self.code, self.transaction_id)
                self.transaction_id = None
                self.id_tag = None
                self._compteur_debut_wh = None
                self._sessions.supprimer(self.code)   # clôture confirmée

            if self._en_panne.is_set():
                LOG.info("[%s] Arrêt : borne en panne, statut Faulted conservé", self.code)
                return

            await self.envoyer_statut(ChargePointStatus.unavailable)

    def rebind(self, connexion) -> None:
        """Associe une nouvelle connexion WebSocket après une reconnexion (VC-82).

        La même instance est réutilisée : le compteur d'énergie (VC-75), l'état
        de panne (VC-76) et le transaction_id en cours sont conservés. On repart
        en revanche avec une file de réponses et un verrou neufs pour ne pas
        hériter d'un état lié à la connexion morte.
        """
        self._connection = connexion
        self._response_queue = asyncio.Queue()
        self._call_lock = asyncio.Lock()
        if self.transaction_id is not None:
            self.session_interrompue_par_reconnexion = True

    async def _initialiser(self, reprise: bool) -> None:
        """BootNotification puis statut (et clôture d'une session interrompue)."""
        await self.envoyer_boot()
        if self.session_interrompue_par_reconnexion:
            # Session à clôturer AVANT de démarrer la boucle de sessions :
            #  - reprise=True  : reconnexion même process (statut mémoire fiable) ;
            #  - reprise=False : restauration après redémarrage complet.
            if reprise:
                await self.envoyer_statut(self.statut, self.code_erreur)
            await self._reconcilier_session_interrompue()
        elif reprise:
            await self.envoyer_statut(self.statut, self.code_erreur)
        else:
            await self.envoyer_statut(ChargePointStatus.available)

    async def demarrer(self, *, reprise: bool = False) -> None:
        """Démarre la borne : écoute OCPP, boot, statut, puis les 3 boucles.

        `reprise=True` (reconnexion VC-82) : après le BootNotification, on
        ré-annonce le statut RÉEL de la borne (Charging, Faulted…) au lieu de
        supposer Available, afin de refléter son état d'avant la coupure.

        Toutes les tâches (écoute OCPP + 3 boucles) sont annulées et attendues à
        la sortie : aucune boucle heartbeat/mesures ne survit à une déconnexion,
        donc aucune duplication après plusieurs reconnexions.
        """
        ecoute = asyncio.create_task(self.start())
        taches: list[asyncio.Task] = [ecoute]
        try:
            # Le démarrage (boot, statut, réconciliation) tourne en parallèle de
            # l'écoute OCPP : si la connexion tombe pendant ces appels, l'écoute
            # se termine et on abandonne tout de suite, au lieu d'attendre la
            # réponse jusqu'au timeout OCPP (30 s) avant de se reconnecter.
            initialisation = asyncio.create_task(self._initialiser(reprise))
            try:
                await asyncio.wait({ecoute, initialisation}, return_when=asyncio.FIRST_COMPLETED)
            finally:
                if not initialisation.done():
                    initialisation.cancel()
                    await asyncio.gather(initialisation, return_exceptions=True)
            if initialisation.cancelled():
                ecoute.result()          # propage la déconnexion (ConnectionClosed…)
                raise ConnectionError(f"{self.code} : écoute OCPP terminée pendant le démarrage")
            initialisation.result()      # propage une éventuelle erreur de démarrage

            boucles = [
                asyncio.create_task(self._boucle_heartbeat()),
                asyncio.create_task(self._boucle_mesures()),
                asyncio.create_task(self._boucle_sessions()),
            ]
            arret_task = asyncio.create_task(self._arret.wait())
            taches += boucles + [arret_task]
            fini, _ = await asyncio.wait(taches, return_when=asyncio.FIRST_COMPLETED)

            if self._arret.is_set():
                # Arrêt propre demandé : stopper les boucles métier (plus de
                # nouvelle session), garder l'écoute OCPP vivante, puis éteindre.
                for tache in boucles:
                    tache.cancel()
                await asyncio.gather(*boucles, return_exceptions=True)
                try:
                    await asyncio.wait_for(
                        self._arreter_pour_extinction(), timeout=ARRET_BORNE_TIMEOUT_S
                    )
                except asyncio.TimeoutError:
                    LOG.warning("[%s] Arrêt : délai dépassé, fermeture forcée", self.code)
        finally:
            for tache in taches:
                tache.cancel()
            await asyncio.gather(*taches, return_exceptions=True)

        # Hors arrêt propre : une tâche terminée avant les autres = déconnexion.
        # On propage son erreur éventuelle pour que lancer_borne reconnecte.
        if not self._arret.is_set():
            for tache in fini:
                if not tache.cancelled() and tache.exception() is not None:
                    raise tache.exception()


# ============================================================
# CONNEXION AU SERVEUR CENTRAL
# ============================================================

async def lancer_borne(config: BorneConfig, bornes: dict[str, "Borne"],
                       *, seed: int | None = None,
                       arret: asyncio.Event | None = None,
                       sessions=None) -> None:
    """Connecte une borne au CSMS et la maintient connectée (VC-82).

    En cas d'échec de la connexion initiale ou de coupure/redémarrage du CSMS,
    la borne se reconnecte automatiquement avec une attente progressive et du
    jitter. La même instance `Borne` est réutilisée d'une connexion à l'autre :
    le compteur d'énergie (VC-75), l'état de panne (VC-76) et le transaction_id
    en cours sont préservés, et l'entrée du dictionnaire `bornes` (console
    VC-76) pointe toujours vers cette instance.

    `arret` (VC-82 phase 3) : quand il est posé, la borne exécute sa séquence
    d'arrêt propre dans `demarrer`, puis la boucle ne reconnecte plus.
    """
    url = f"ws://{CSMS_HOTE}:{OCPP_PORT}/{config.code}"
    borne: Borne | None = None
    delai = RECONNEXION_DELAI_INITIAL_S

    while not (arret is not None and arret.is_set()):
        try:
            async with websockets.connect(url, subprotocols=["ocpp1.6"]) as connexion:
                if borne is None:
                    borne = Borne(config, connexion, seed=seed, sessions=sessions)
                    reprise = False
                    # Reprise après redémarrage complet : restaurer une éventuelle
                    # transaction persistée pour la clôturer (pas de fantôme).
                    if sessions is not None:
                        enreg = sessions.lire(config.code)
                        if enreg is not None:
                            borne.restaurer_session(enreg)
                            LOG.info("[%s] Session active %s restaurée depuis le disque",
                                     config.code, enreg.get("transaction_id"))
                else:
                    borne.rebind(connexion)
                    reprise = True
                if arret is not None:
                    borne._arret = arret        # partage l'événement d'arrêt global
                bornes[config.code] = borne
                delai = RECONNEXION_DELAI_INITIAL_S     # connexion réussie : on repart du minimum
                LOG.info("[%s] Connectée à %s%s", config.code, url,
                         " (reconnexion)" if reprise else "")
                await borne.demarrer(reprise=reprise)
            # demarrer revenu sans exception : arrêt propre, ou fermeture serveur.
            if arret is not None and arret.is_set():
                LOG.info("[%s] Arrêt propre terminé, plus de reconnexion", config.code)
                return
            LOG.warning("[%s] Connexion fermée par le CSMS, reconnexion…", config.code)
        except (OSError, WebSocketException) as erreur:
            if arret is not None and arret.is_set():
                return
            LOG.warning("[%s] Connexion indisponible (%s), nouvelle tentative…",
                        config.code, erreur)

        # Attente progressive bornée, avec jitter complet pour décorréler les
        # bornes. Interruptible par l'arrêt pour réagir vite si on est en backoff.
        attente = random.uniform(0, delai)
        if arret is None:
            await asyncio.sleep(attente)
        else:
            try:
                await asyncio.wait_for(arret.wait(), timeout=attente)
            except asyncio.TimeoutError:
                pass
        delai = min(delai * 2, RECONNEXION_DELAI_MAX_S)
