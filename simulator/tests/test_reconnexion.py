"""Reconnexion automatique OCPP après coupure/redémarrage du CSMS (VC-82).

Le serveur central (csms.py) est démarré dans le test sur un port libre, avec
la publication MQTT remplacée par une liste : pas besoin de Mosquitto. Le
serveur peut être arrêté puis relancé sur le même port pour simuler un
redémarrage du CSMS.
"""

import asyncio

import pytest
from websockets.asyncio.server import serve

import borne as module_borne
import csms
from borne import Borne, lancer_borne
from config import BORNES
from csms import CompteurTransactions, RegistreTransactions

CODE = BORNES[0].code   # "MRK-001"


@pytest.fixture
def publies(monkeypatch):
    messages = []
    monkeypatch.setattr(csms, "publier", lambda t, c, d: messages.append((t, c, dict(d))))
    return messages


@pytest.fixture
def rapide(monkeypatch):
    # Mesures/heartbeat fréquents, reconnexion quasi immédiate, mais pas de
    # session automatique (PAUSE/SESSION longues) pour piloter l'état à la main.
    for nom, valeur in {
        "INTERVALLE_MESURES_S": 0.1,
        "INTERVALLE_HEARTBEAT_S": 0.1,
        "PAUSE_MIN_S": 100,
        "PAUSE_MAX_S": 100,
        "SESSION_MIN_S": 100,
        "SESSION_MAX_S": 100,
        "PREPARATION_S": 0.01,
        "FIN_S": 0.01,
        "RECONNEXION_DELAI_INITIAL_S": 0.05,
        "RECONNEXION_DELAI_MAX_S": 0.1,
    }.items():
        monkeypatch.setattr(module_borne, nom, valeur)


@pytest.fixture
def isole(monkeypatch, tmp_path):
    """Isole le compteur d'identifiants et le registre des transactions actives
    du CSMS sur des fichiers temporaires (pas de pollution de data/)."""
    fichiers = {
        "tx": tmp_path / "transactions_actives.json",
        "cpt": tmp_path / "dernier_transaction_id.txt",
    }
    monkeypatch.setattr(csms, "COMPTEUR_TRANSACTIONS", CompteurTransactions(fichiers["cpt"]))
    monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS", RegistreTransactions(fichiers["tx"]))
    return fichiers


class ServeurCSMS:
    """Serveur central que l'on peut arrêter puis relancer sur le même port."""

    def __init__(self):
        self._serveur = None
        self.port = None

    async def demarrer(self):
        self._serveur = await serve(
            csms.connexion_borne, "127.0.0.1", self.port or 0, subprotocols=["ocpp1.6"]
        )
        self.port = self._serveur.sockets[0].getsockname()[1]
        return self.port

    async def arreter(self):
        self._serveur.close()
        await self._serveur.wait_closed()
        self._serveur = None


async def _attendre(condition, timeout=3.0, pas=0.02):
    """Attend qu'une condition devienne vraie, sinon lève TimeoutError."""
    ecoule = 0.0
    while ecoule < timeout:
        if condition():
            return
        await asyncio.sleep(pas)
        ecoule += pas
    raise asyncio.TimeoutError("condition non atteinte")


def _compter(publies, type_message, code=CODE):
    return sum(1 for t, c, _ in publies if t == type_message and c == code)


def _taches_boucles():
    return [t for t in asyncio.all_tasks() if "_boucle_" in t.get_coro().__qualname__]


def _taches_ecoute():
    return [t for t in asyncio.all_tasks() if t.get_coro().__qualname__.endswith("start")]


async def _stopper(taches):
    for tache in taches:
        tache.cancel()
    await asyncio.gather(*taches, return_exceptions=True)


async def _couper_connexion(borne):
    """Coupe la connexion WebSocket de la borne sans arrêter le CSMS."""
    await borne._connection.close()


@pytest.mark.asyncio
async def test_connexion_initiale_indisponible_puis_retablie(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()         # on capture un port libre…
    await serveur.arreter()                 # …puis on l'éteint : rien n'écoute

    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        # Connexion initiale impossible : la borne réessaie sans planter.
        await asyncio.sleep(0.3)
        assert CODE not in bornes
        assert not tache.done()

        # Le CSMS devient disponible : la borne finit par se connecter.
        await serveur.demarrer()
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        assert CODE in bornes
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_coupure_csms_puis_reconnexion(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]
        index_avant = borne.mesures.index_energie_wh

        # Coupure du CSMS puis redémarrage sur le même port.
        await serveur.arreter()
        await asyncio.sleep(0.2)
        await serveur.demarrer()

        await _attendre(lambda: _compter(publies, "boot") >= 2)
        # Même instance réutilisée (référence stable pour la console VC-76).
        assert bornes[CODE] is borne
        # Compteur d'énergie (VC-75) jamais remis à zéro.
        assert borne.mesures.index_energie_wh >= index_avant
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_boot_et_statut_apres_reconnexion(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)

        marqueur = len(publies)
        await serveur.arreter()
        await asyncio.sleep(0.2)
        await serveur.demarrer()
        # Le statut part juste après le boot : attendre les deux (sinon le test
        # dépend de la vitesse de la machine, il échouait parfois sous Windows).
        await _attendre(lambda: _compter(publies, "boot") >= 2
                        and any(t == "status" for t, _, _ in publies[marqueur:]))

        apres = publies[marqueur:]
        types = [t for t, c, _ in apres if c == CODE]
        assert "boot" in types                       # nouveau BootNotification
        statuts = [d["statut"] for t, c, d in apres if t == "status"]
        # Borne au repos : le statut ré-annoncé est Available.
        assert "Available" in statuts
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_plusieurs_coupures_sans_duplication_de_taches(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)

        for n in range(2, 5):   # 3 reconnexions
            await serveur.arreter()
            await asyncio.sleep(0.2)
            await serveur.demarrer()
            await _attendre(lambda: _compter(publies, "boot") >= n)

        # Après plusieurs reconnexions : exactement une borne active, donc
        # 3 boucles et 1 écoute OCPP — pas de tâches orphelines dupliquées.
        await _attendre(lambda: len(_taches_boucles()) == 3)
        assert len(_taches_boucles()) == 3
        assert len(_taches_ecoute()) == 1
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_panne_active_conservee_sans_retour_available(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]

        await borne.passer_en_panne("GroundFailure", "Défaut de terre simulé")
        assert borne.en_panne and borne.statut == "Faulted"

        marqueur = len(publies)
        await serveur.arreter()
        await asyncio.sleep(0.2)
        await serveur.demarrer()
        await _attendre(lambda: _compter(publies, "boot") >= 2)
        await asyncio.sleep(0.2)   # laisse passer d'éventuels statuts

        # La panne est conservée : pas de retour abusif à Available.
        assert borne.en_panne and borne.statut == "Faulted"
        apres = publies[marqueur:]
        statuts = [(d["statut"], d["code_erreur"]) for t, c, d in apres if t == "status"]
        assert ("Faulted", "GroundFailure") in statuts
        assert all(statut != "Available" for statut, _ in statuts)
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_session_active_cloturee_apres_redemarrage_csms(publies, rapide, isole, monkeypatch):
    """Transaction active avant ET après un redémarrage du CSMS (A + C).

    Le CSMS « redémarre » : on recharge le registre depuis le fichier, prouvant
    la persistance. La borne clôt l'ancienne session par StopTransaction(Other),
    reconnue via le registre → un `session/stop` est publié (pas de fantôme).
    """
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]

        tx = await borne.demarrer_session("CLI-0001")
        assert tx is not None and borne.transaction_id == tx
        index_avant = borne.mesures.index_energie_wh
        marqueur = len(publies)

        # Redémarrage du CSMS : le registre est rechargé depuis le disque.
        await serveur.arreter()
        monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS", RegistreTransactions(isole["tx"]))
        await asyncio.sleep(0.2)
        await serveur.demarrer()

        await _attendre(lambda: borne.transaction_id is None)

        apres = publies[marqueur:]
        fins = [d for t, c, d in apres if t == "session/stop"]
        assert len(fins) == 1
        assert fins[0]["transaction_id"] == tx          # on clôt la bonne transaction
        assert fins[0]["raison"] == "Other"
        # Pas de session fantôme : la fin a bien été publiée. Pas de doublon d' id.
        debuts = [d["transaction_id"] for t, c, d in publies if t == "session/start"]
        assert debuts == [tx]
        assert borne.session_interrompue_par_reconnexion is False
        assert borne.mesures.index_energie_wh >= index_avant
        assert borne.statut == "Available"
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_session_active_cloturee_apres_coupure_websocket(publies, rapide, isole, monkeypatch):
    """Coupure WebSocket SANS redémarrage du CSMS (exigence 7).

    Le CSMS reste en vie mais la nouvelle connexion repart avec un état mémoire
    vide ; le registre (même objet) permet quand même de reconnaître et clôturer
    la transaction. Aucune nouvelle session n'est ouverte avant la réconciliation.
    """
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]

        tx = await borne.demarrer_session("CLI-0001")
        assert tx is not None
        marqueur = len(publies)

        await _couper_connexion(borne)                  # drop WS, CSMS toujours debout
        await _attendre(lambda: borne.transaction_id is None)

        apres = publies[marqueur:]
        fins = [d for t, c, d in apres if t == "session/stop"]
        assert len(fins) == 1 and fins[0]["raison"] == "Other"
        assert fins[0]["transaction_id"] == tx
        debuts = [d["transaction_id"] for t, c, d in publies if t == "session/start"]
        assert debuts == [tx]                           # aucune nouvelle session créée
        assert borne.session_interrompue_par_reconnexion is False
    finally:
        await _stopper([tache])
        await serveur.arreter()


@pytest.mark.asyncio
async def test_reconnexions_successives_sans_double_fin(publies, rapide, isole, monkeypatch):
    """Une fois la session réconciliée, les reconnexions suivantes ne republient
    pas d'événement de fin (pas de doublon de session/stop)."""
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")

    bornes: dict[str, Borne] = {}
    tache = asyncio.create_task(lancer_borne(BORNES[0], bornes, seed=0))
    try:
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]

        tx = await borne.demarrer_session("CLI-0001")
        assert tx is not None

        # 1re coupure : réconciliation (un seul session/stop).
        await _couper_connexion(borne)
        # Attendre la reconnexion complète (2e boot) en plus de la clôture :
        # sinon la 2e coupure peut viser l'ancienne connexion déjà fermée et
        # n'avoir aucun effet (le test dépendait de la vitesse de la machine).
        await _attendre(lambda: borne.transaction_id is None
                        and _compter(publies, "boot") >= 2)
        # 2e coupure : plus de transaction active → pas de nouvelle fin.
        await _couper_connexion(borne)
        await _attendre(lambda: _compter(publies, "boot") >= 3)
        await asyncio.sleep(0.2)

        fins = [d for t, c, d in publies if t == "session/stop" and d["transaction_id"] == tx]
        assert len(fins) == 1                           # exactement une fin, pas de doublon
    finally:
        await _stopper([tache])
        await serveur.arreter()
