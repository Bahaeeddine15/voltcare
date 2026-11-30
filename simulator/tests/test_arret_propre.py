"""Arrêt propre du simulateur (VC-82 phase 3).

Harnais : CSMS lancé en processus sur port libre, publication MQTT remplacée par
une liste. L'arrêt est déclenché via un asyncio.Event partagé (comme le fait le
gestionnaire de signal / la commande « quitter » dans main.py).
"""

import asyncio

import pytest
from websockets.asyncio.server import serve

import borne as module_borne
import csms
import main
from borne import Borne, lancer_borne
from config import BORNES

CODE = BORNES[0].code


@pytest.fixture
def publies(monkeypatch):
    messages = []
    monkeypatch.setattr(csms, "publier", lambda t, c, d: messages.append((t, c, dict(d))))
    return messages


@pytest.fixture
def rapide(monkeypatch):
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
        "ARRET_BORNE_TIMEOUT_S": 2.0,
    }.items():
        monkeypatch.setattr(module_borne, nom, valeur)


class ServeurCSMS:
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


async def _lancer(configs, arret, monkeypatch, port):
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")
    bornes: dict[str, Borne] = {}
    taches = [
        asyncio.create_task(lancer_borne(c, bornes, seed=i, arret=arret))
        for i, c in enumerate(configs)
    ]
    return bornes, taches


async def _finir(taches, timeout=3.0):
    await asyncio.wait_for(asyncio.gather(*taches, return_exceptions=True), timeout=timeout)


@pytest.mark.asyncio
async def test_arret_pendant_session_active(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]
        tx = await borne.demarrer_session("CLI-0001")
        assert tx is not None

        marqueur = len(publies)
        arret.set()
        await _finir(taches)

        apres = publies[marqueur:]
        fins = [d for t, c, d in apres if t == "session/stop"]
        assert len(fins) == 1 and fins[0]["raison"] == "Other"
        statuts = [d["statut"] for t, c, d in apres if t == "status"]
        assert statuts[-1] == "Unavailable"
        assert borne.transaction_id is None
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_arret_sans_session(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)

        marqueur = len(publies)
        arret.set()
        await _finir(taches)

        apres = publies[marqueur:]
        assert [d for t, c, d in apres if t == "session/stop"] == []    # pas de session
        statuts = [d["statut"] for t, c, d in apres if t == "status"]
        assert statuts[-1] == "Unavailable"
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_arret_plusieurs_bornes(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    configs = BORNES[:3]
    try:
        bornes, taches = await _lancer(configs, arret, monkeypatch, port)
        for c in configs:
            await _attendre(lambda c=c: _compter(publies, "boot", c.code) >= 1)

        arret.set()
        await _finir(taches)

        for c in configs:
            statuts = [d["statut"] for t, code, d in publies if t == "status" and code == c.code]
            assert statuts[-1] == "Unavailable"
        assert all(t.done() for t in taches)
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_pas_de_tache_orpheline_ni_reconnexion(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)

        arret.set()
        await _finir(taches)
        boots_avant = _compter(publies, "boot")

        # Aucune boucle résiduelle, et plus aucune reconnexion même si on coupe/relance.
        assert _taches_boucles() == []
        await serveur.arreter()
        await serveur.demarrer()
        await asyncio.sleep(0.4)
        assert _compter(publies, "boot") == boots_avant     # pas de nouveau boot
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_pas_de_nouvelle_session_pendant_arret(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    # Pause courte : sans l'arrêt, une session démarrerait vite.
    monkeypatch.setattr(module_borne, "PAUSE_MIN_S", 0.05)
    monkeypatch.setattr(module_borne, "PAUSE_MAX_S", 0.1)
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)

        arret.set()
        marqueur = len(publies)
        await _finir(taches)

        apres = publies[marqueur:]
        assert [d for t, c, d in apres if t == "session/start"] == []   # aucune nouvelle session
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_csms_indisponible_a_l_arret(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne = bornes[CODE]
        tx = await borne.demarrer_session("CLI-0001")
        assert tx is not None

        # CSMS indisponible : la borne passe en reconnexion, puis on demande l'arrêt.
        await serveur.arreter()
        await asyncio.sleep(0.2)
        arret.set()
        await _finir(taches)

        # Pas de prétention de clôture : la transaction est conservée (récupérable).
        assert all(t.done() for t in taches)
        assert borne.transaction_id == tx
    finally:
        if serveur._serveur is not None:
            await serveur.arreter()


@pytest.mark.asyncio
async def test_arret_borne_en_panne_preserve_faulted(publies, rapide, monkeypatch):
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    arret = asyncio.Event()
    try:
        bornes, taches = await _lancer([BORNES[0]], arret, monkeypatch, port)
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        await _attendre(lambda: _compter(publies, "status") >= 1)
        borne = bornes[CODE]
        await borne.passer_en_panne("GroundFailure", "défaut simulé")
        assert borne.statut == "Faulted"

        marqueur = len(publies)
        arret.set()
        await _finir(taches)

        apres = publies[marqueur:]
        statuts = [d["statut"] for t, c, d in apres if t == "status"]
        assert "Unavailable" not in statuts          # on ne clobbere pas la panne
        assert borne.en_panne and borne.statut == "Faulted"
    finally:
        await serveur.arreter()


# ------------------------------------------------------------
# Console VC-76 (commande « quitter »)
# ------------------------------------------------------------

@pytest.mark.asyncio
async def test_executer_commande_quitter_declenche_arret():
    arret = asyncio.Event()
    await main._executer_commande({}, ["quitter"], arret)
    assert arret.is_set()


@pytest.mark.asyncio
async def test_executer_commande_etat_ne_declenche_pas_arret():
    arret = asyncio.Event()
    await main._executer_commande({}, ["etat"], arret)
    assert not arret.is_set()


@pytest.mark.asyncio
async def test_console_quitter_termine_la_console(monkeypatch):
    arret = asyncio.Event()
    monkeypatch.setattr("builtins.input", lambda prompt="": "quitter")
    await asyncio.wait_for(main.console_commandes({}, arret), timeout=2.0)
    assert arret.is_set()
    await asyncio.sleep(0.05)   # laisse le thread daemon observer l'arrêt
