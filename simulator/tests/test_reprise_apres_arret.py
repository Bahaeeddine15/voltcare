"""Reprise après arrêt complet du simulateur (VC-82 — option B).

Une transaction active est persistée sur disque par la borne ; au redémarrage,
une NOUVELLE instance la restaure et la clôture (StopTransaction Other), reconnue
par le registre persistant du CSMS → pas de session fantôme.

On distingue explicitement :
  - les tests qui recréent seulement une **instance** Python (même process) ;
  - un test de **redémarrage inter-processus réel** (subprocess), sans Mosquitto.
"""

import asyncio
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest
from websockets.asyncio.server import serve

import borne as module_borne
import csms
import main
from borne import Borne, lancer_borne
from config import BORNES
from csms import CompteurTransactions, RegistreTransactions
from sessions_actives import SessionsActives

CODE = BORNES[0].code
SIM_DIR = Path(__file__).resolve().parent.parent


# ============================================================
# Stockage SessionsActives (unitaire)
# ============================================================

def test_enregistrer_lire_supprimer(tmp_path):
    s = SessionsActives(tmp_path)
    assert s.lire("MRK-001") is None
    s.enregistrer("MRK-001", 42, "CLI-0001", 1000, 1500)
    enreg = s.lire("MRK-001")
    assert enreg["transaction_id"] == 42
    assert enreg["id_tag"] == "CLI-0001"
    assert enreg["compteur_debut_wh"] == 1000 and enreg["compteur_wh"] == 1500
    s.supprimer("MRK-001")
    assert s.lire("MRK-001") is None


def test_sessions_plusieurs_bornes_independantes(tmp_path):
    s = SessionsActives(tmp_path)
    s.enregistrer("MRK-001", 1, "A", 0, 0)
    s.enregistrer("CAS-002", 2, "B", 0, 0)
    assert s.lire("MRK-001")["transaction_id"] == 1
    assert s.lire("CAS-002")["transaction_id"] == 2
    s.supprimer("MRK-001")
    assert s.lire("MRK-001") is None and s.lire("CAS-002") is not None


def test_ecriture_atomique_sans_fichier_temporaire(tmp_path):
    s = SessionsActives(tmp_path)
    s.enregistrer("MRK-001", 1, "A", 0, 0)
    assert list(tmp_path.glob("*.tmp")) == []


def test_defaillance_stockage_detectee(tmp_path):
    fichier = tmp_path / "pas_un_dossier"
    fichier.write_text("x", encoding="utf-8")
    with pytest.raises(OSError):
        SessionsActives(fichier)          # mkdir sur un fichier existant → remonte


def test_lecture_corrompue_remonte(tmp_path):
    s = SessionsActives(tmp_path)
    (tmp_path / "session_active_MRK-001.json").write_text("pas du json", encoding="utf-8")
    with pytest.raises(ValueError):
        s.lire("MRK-001")


# ============================================================
# Redémarrage INTER-PROCESSUS réel (subprocess), sans Mosquitto
# ============================================================

def test_persistance_inter_processus(tmp_path):
    """Un processus Python distinct écrit la session ; le process courant la relit."""
    script = (
        "import sys\n"
        f"sys.path.insert(0, {str(SIM_DIR)!r})\n"
        "from sessions_actives import SessionsActives\n"
        f"SessionsActives({str(tmp_path)!r}).enregistrer('MRK-001', 777, 'CLI-0001', 1000, 1234)\n"
    )
    subprocess.run([sys.executable, "-c", script], check=True)

    enreg = SessionsActives(tmp_path).lire("MRK-001")      # nouveau processus (le test)
    assert enreg is not None
    assert enreg["transaction_id"] == 777 and enreg["compteur_wh"] == 1234


# ============================================================
# Réconciliation : meter_stop restauré (pas d'énergie de l'arrêt) — unitaire
# ============================================================

@pytest.mark.asyncio
async def test_reconciliation_restauree_utilise_le_compteur_persiste(monkeypatch):
    monkeypatch.setattr(module_borne, "FIN_S", 0)
    borne = Borne(BORNES[0], None, seed=0)
    borne.restaurer_session(
        {"transaction_id": 5, "id_tag": "CLI-0001", "compteur_debut_wh": 1000, "compteur_wh": 1500}
    )
    # Index courant « gonflé » par le temps (bien supérieur au dernier index connu).
    borne.mesures._energie_wh_float = 9_000_000.0
    assert borne.mesures.index_energie_wh > 1500

    stops = []

    async def faux_call(message):
        if type(message).__name__ == "StopTransaction":
            stops.append(message)
        return SimpleNamespace(id_tag_info={"status": "Accepted"})

    borne.call = faux_call
    await borne._reconcilier_session_interrompue()

    assert len(stops) == 1
    assert stops[0].meter_stop == 1500            # dernier index persisté, pas l'index gonflé
    assert stops[0].reason == "Other"
    assert borne.transaction_id is None


# ============================================================
# Persistance qui échoue au démarrage de session → pas d'état non récupérable
# ============================================================

@pytest.mark.asyncio
async def test_persistance_echoue_au_demarrage_cloture_la_session(monkeypatch):
    monkeypatch.setattr(module_borne, "PREPARATION_S", 0)
    monkeypatch.setattr(module_borne, "FIN_S", 0)

    class StoreQuiEchoue:
        def enregistrer(self, *a, **k):
            raise OSError("disque plein")
        def lire(self, code):
            return None
        def supprimer(self, code):
            pass

    borne = Borne(BORNES[0], None, seed=0, sessions=StoreQuiEchoue())
    stops = []

    async def faux_call(message):
        nom = type(message).__name__
        if nom == "StartTransaction":
            return SimpleNamespace(transaction_id=5, id_tag_info={"status": "Accepted"})
        if nom == "StopTransaction":
            stops.append(message)
            return SimpleNamespace(id_tag_info={"status": "Accepted"})
        return SimpleNamespace(id_tag_info={"status": "Accepted"})

    borne.call = faux_call
    resultat = await borne.demarrer_session("CLI-0001")

    assert resultat is None                       # pas de session opérationnelle
    assert borne.transaction_id is None           # état non récupérable évité
    assert len(stops) == 1                         # la session ouverte a été refermée


# ============================================================
# Harnais CSMS en processus (instance recréée)
# ============================================================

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


@pytest.fixture
def isole_csms(monkeypatch, tmp_path):
    monkeypatch.setattr(csms, "COMPTEUR_TRANSACTIONS", CompteurTransactions(tmp_path / "c.txt"))
    monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS", RegistreTransactions(tmp_path / "r.json"))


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


async def _stopper(taches):
    for t in taches:
        t.cancel()
    await asyncio.gather(*taches, return_exceptions=True)


@pytest.mark.asyncio
async def test_nouvelle_instance_restaure_et_reconcilie(publies, rapide, isole_csms,
                                                        monkeypatch, tmp_path):
    """Une instance meurt (sans arrêt propre) ; une NOUVELLE instance restaure la
    session depuis le disque et la clôture (une seule session/stop Other)."""
    sessions = SessionsActives(tmp_path)
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")
    try:
        # Instance 1 : démarre une session, puis « meurt » (annulation brutale).
        bornes1: dict[str, Borne] = {}
        t1 = asyncio.create_task(lancer_borne(BORNES[0], bornes1, seed=0, sessions=sessions))
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        borne1 = bornes1[CODE]
        tx = await borne1.demarrer_session("CLI-0001")
        assert tx is not None
        assert sessions.lire(CODE)["transaction_id"] == tx
        await _stopper([t1])                       # perte de l'instance, sans StopTransaction

        marqueur = len(publies)

        # Instance 2 : nouveau process simulé (nouveau dict, nouvelle Borne), même store.
        bornes2: dict[str, Borne] = {}
        t2 = asyncio.create_task(lancer_borne(BORNES[0], bornes2, seed=0, sessions=sessions))
        await _attendre(lambda: CODE in bornes2 and bornes2[CODE].transaction_id is None)
        borne2 = bornes2[CODE]

        apres = publies[marqueur:]
        fins = [d for t, c, d in apres if t == "session/stop"]
        assert len(fins) == 1 and fins[0]["raison"] == "Other"
        assert fins[0]["transaction_id"] == tx
        assert sessions.lire(CODE) is None          # persistance nettoyée après Accepted
        assert borne2 is not borne1                 # bien une nouvelle instance
        await _stopper([t2])
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_csms_refuse_conserve_les_donnees_et_bloque_nouvelle_session(
        publies, rapide, isole_csms, monkeypatch, tmp_path):
    """Si le CSMS ne reconnaît pas la transaction restaurée (registre perdu), la
    clôture est refusée : les données persistées sont conservées et aucune
    nouvelle session ne démarre."""
    sessions = SessionsActives(tmp_path)
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")
    # Pause courte : sans blocage, une nouvelle session démarrerait vite.
    monkeypatch.setattr(module_borne, "PAUSE_MIN_S", 0.05)
    monkeypatch.setattr(module_borne, "PAUSE_MAX_S", 0.1)
    try:
        bornes1: dict[str, Borne] = {}
        t1 = asyncio.create_task(lancer_borne(BORNES[0], bornes1, seed=0, sessions=sessions))
        await _attendre(lambda: _compter(publies, "boot") >= 1)
        tx = await bornes1[CODE].demarrer_session("CLI-0001")
        assert tx is not None
        await _stopper([t1])

        # Le CSMS « oublie » la transaction (registre vidé) → StopTransaction refusé.
        monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS",
                            RegistreTransactions(tmp_path / "registre_vide.json"))
        marqueur = len(publies)

        bornes2: dict[str, Borne] = {}
        t2 = asyncio.create_task(lancer_borne(BORNES[0], bornes2, seed=0, sessions=sessions))
        await _attendre(lambda: CODE in bornes2)
        await asyncio.sleep(0.4)

        apres = publies[marqueur:]
        assert [d for t, c, d in apres if t == "session/stop"] == []   # clôture refusée
        assert [d for t, c, d in apres if t == "session/start"] == []  # pas de nouvelle session
        assert sessions.lire(CODE) is not None                          # données conservées
        assert bornes2[CODE].transaction_id == tx                       # transaction conservée
        await _stopper([t2])
    finally:
        await serveur.arreter()


@pytest.mark.asyncio
async def test_plusieurs_bornes_restaurees_independamment(publies, rapide, isole_csms,
                                                          monkeypatch, tmp_path):
    sessions = SessionsActives(tmp_path)
    serveur = ServeurCSMS()
    port = await serveur.demarrer()
    monkeypatch.setattr(module_borne, "OCPP_PORT", port)
    monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")
    configs = BORNES[:2]
    try:
        bornes1: dict[str, Borne] = {}
        taches1 = [
            asyncio.create_task(lancer_borne(c, bornes1, seed=i, sessions=sessions))
            for i, c in enumerate(configs)
        ]
        for c in configs:
            await _attendre(lambda c=c: _compter(publies, "boot", c.code) >= 1)
        txs = {}
        for c in configs:
            txs[c.code] = await bornes1[c.code].demarrer_session("CLI-0001")
            assert txs[c.code] is not None
        await _stopper(taches1)

        marqueur = len(publies)
        bornes2: dict[str, Borne] = {}
        taches2 = [
            asyncio.create_task(lancer_borne(c, bornes2, seed=i, sessions=sessions))
            for i, c in enumerate(configs)
        ]
        for c in configs:
            await _attendre(lambda c=c: c.code in bornes2 and bornes2[c.code].transaction_id is None)

        apres = publies[marqueur:]
        for c in configs:
            fins = [d for t, code, d in apres if t == "session/stop" and code == c.code]
            assert len(fins) == 1 and fins[0]["transaction_id"] == txs[c.code]
            assert sessions.lire(c.code) is None
        await _stopper(taches2)
    finally:
        await serveur.arreter()
