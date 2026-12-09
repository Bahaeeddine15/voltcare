"""Tests de la borne simulée (VC-74).

Le serveur central (csms.py) est démarré dans le test sur un port libre, avec
la publication MQTT remplacée par une liste : pas besoin de Mosquitto.
Les durées sont réduites à quelques dixièmes de seconde.
"""

import asyncio
from unittest.mock import AsyncMock

import pytest
from websockets.asyncio.server import serve

import borne as module_borne
import csms
import pannes
from borne import Borne, lancer_borne
from config import BORNES


@pytest.fixture
def publies(monkeypatch):
    messages = []
    monkeypatch.setattr(csms, "publier", lambda t, c, d: messages.append((t, c, dict(d))))
    return messages


@pytest.fixture
def rapide(monkeypatch):
    for nom, valeur in {
        "INTERVALLE_MESURES_S": 0.2,
        "INTERVALLE_HEARTBEAT_S": 0.3,
        "PAUSE_MIN_S": 0.1,
        "PAUSE_MAX_S": 0.2,
        "SESSION_MIN_S": 0.6,
        "SESSION_MAX_S": 0.8,
        "PREPARATION_S": 0.05,
        "FIN_S": 0.05,
    }.items():
        monkeypatch.setattr(module_borne, nom, valeur)


async def _avec_csms(scenario, monkeypatch):
    async with serve(csms.connexion_borne, "127.0.0.1", 0, subprotocols=["ocpp1.6"]) as serveur:
        port = serveur.sockets[0].getsockname()[1]
        monkeypatch.setattr(module_borne, "OCPP_PORT", port)
        monkeypatch.setattr(module_borne, "CSMS_HOTE", "127.0.0.1")
        await scenario()


async def _lancer(configs, duree_s):
    bornes: dict[str, Borne] = {}
    taches = [asyncio.create_task(lancer_borne(c, bornes, seed=i)) for i, c in enumerate(configs)]
    await asyncio.sleep(duree_s)
    return bornes, taches


async def _arreter(taches):
    for tache in taches:
        tache.cancel()
    await asyncio.gather(*taches, return_exceptions=True)
    await asyncio.sleep(0.1)   # laisse partir les dernières publications


def _types(messages, code):
    return [t for t, c, _ in messages if c == code]


@pytest.mark.asyncio
async def test_demarrage_boot_puis_disponible(publies, rapide, monkeypatch):
    async def scenario():
        _, taches = await _lancer([BORNES[0]], 0.5)
        await _arreter(taches)

    await _avec_csms(scenario, monkeypatch)

    types = _types(publies, "MRK-001")
    assert types[0] == "boot"
    assert ("status", "MRK-001", {"connecteur_id": 1, "statut": "Available",
                                  "code_erreur": "NoError"}) in publies
    assert "meter" in types and "heartbeat" in types


@pytest.mark.asyncio
async def test_session_complete_coherente(publies, rapide, monkeypatch):
    async def scenario():
        _, taches = await _lancer([BORNES[0]], 2.5)
        await _arreter(taches)

    await _avec_csms(scenario, monkeypatch)

    debuts = [d for t, c, d in publies if t == "session/start"]
    fins = [d for t, c, d in publies if t == "session/stop"]
    assert debuts and fins

    debut, fin = debuts[0], fins[0]
    assert fin["transaction_id"] == debut["transaction_id"]
    assert fin["id_tag"] == debut["id_tag"]
    assert fin["compteur_fin_wh"] > debut["compteur_debut_wh"]
    assert fin["raison"] in ("Local", "EVDisconnected")

    statuts = [d["statut"] for t, c, d in publies if t == "status"]
    for attendu in ("Preparing", "Charging", "Finishing"):
        assert attendu in statuts

    mesures_en_charge = [d for t, c, d in publies
                         if t == "meter" and d["transaction_id"] == debut["transaction_id"]]
    assert mesures_en_charge and all(m["puissance_w"] > 0 for m in mesures_en_charge)


@pytest.mark.asyncio
async def test_compteur_energie_jamais_decroissant(publies, rapide, monkeypatch):
    async def scenario():
        _, taches = await _lancer([BORNES[0]], 2.5)
        await _arreter(taches)

    await _avec_csms(scenario, monkeypatch)

    index = [d["energie_wh"] for t, c, d in publies if t == "meter"]
    assert index == sorted(index)


@pytest.mark.asyncio
async def test_panne_pendant_une_session_puis_reparation(publies, rapide, monkeypatch):
    monkeypatch.setattr(module_borne, "SESSION_MIN_S", 30)
    monkeypatch.setattr(module_borne, "SESSION_MAX_S", 30)

    async def scenario():
        bornes, taches = await _lancer([BORNES[0]], 0.6)
        borne = bornes["MRK-001"]
        assert borne.transaction_id is not None          # en charge

        await borne.passer_en_panne("HighTemperature", "Température module 82 °C")
        assert borne.en_panne and borne.statut == "Faulted"
        await asyncio.sleep(0.5)                         # aucune session pendant la panne
        assert borne.transaction_id is None

        await borne.reparer()
        assert not borne.en_panne and borne.statut == "Available"
        await _arreter(taches)

    await _avec_csms(scenario, monkeypatch)

    arrets = [d for t, c, d in publies if t == "session/stop"]
    assert arrets[0]["raison"] == "EmergencyStop"
    statuts = [(d["statut"], d["code_erreur"]) for t, c, d in publies if t == "status"]
    assert ("Faulted", "HighTemperature") in statuts
    assert statuts[-1] == ("Available", "NoError")


@pytest.mark.asyncio
async def test_passer_en_panne_coupe_la_surchauffe(monkeypatch):
    """Régression VC-89 : une panne arrête la surchauffe artificielle et laisse
    la température redescendre au lieu de continuer à monter."""
    borne = Borne(BORNES[0], object(), seed=0)
    monkeypatch.setattr(borne, "call", AsyncMock())

    # Surchauffe artificielle active, température montée bien au-dessus du repos.
    borne._surchauffe_en_cours = True
    borne.mesures.injecter_surchauffe(pannes.INTENSITE_SURCHAUFFE_C)
    for _ in range(80):
        borne.mesures.pas(30.0)
    temperature_avant = borne.mesures.temperature_c

    await borne.passer_en_panne("HighTemperature", "Température module 82 °C")

    assert borne.en_panne and borne.statut == "Faulted"
    assert borne._surchauffe_en_cours is False
    assert borne.mesures._surchauffe_c == 0.0

    # Le modèle physique reprend son refroidissement progressif.
    for _ in range(20):
        borne.mesures.pas(30.0)
    assert borne.mesures.temperature_c < temperature_avant


@pytest.mark.asyncio
async def test_reparer_arrete_l_usure(monkeypatch):
    """Après « reparer », une borne usée retrouve une température normale."""
    borne = Borne(BORNES[0], object(), seed=0)
    monkeypatch.setattr(borne, "call", AsyncMock())
    borne.mesures.demarrer_usure_demo()
    for _ in range(120):
        borne.mesures.pas(30.0)
    temperature_usee = borne.mesures.temperature_c

    await borne.reparer()

    assert not borne.mesures.usure_demo_active
    for _ in range(120):
        borne.mesures.pas(30.0)
    assert borne.mesures.temperature_c < temperature_usee - 25


@pytest.mark.asyncio
async def test_recharger_avec_badge_ouvre_puis_ferme_la_session(monkeypatch):
    """Commande « recharge » (VC-101) : session avec le badge demandé, arrêtée seule."""
    borne = Borne(BORNES[0], object(), seed=0)
    appels = []

    async def demarrer(id_tag=None):
        appels.append(("start", id_tag))
        return 42

    async def arreter(raison="Local"):
        appels.append(("stop", raison))

    monkeypatch.setattr(borne, "demarrer_session", demarrer)
    monkeypatch.setattr(borne, "arreter_session", arreter)

    assert await borne.recharger_avec_badge("CLI-0042", 0.01) is True
    assert appels == [("start", "CLI-0042"), ("stop", "Local")]


@pytest.mark.asyncio
async def test_recharger_avec_badge_borne_occupee(monkeypatch):
    borne = Borne(BORNES[0], object(), seed=0)
    monkeypatch.setattr(borne, "demarrer_session", AsyncMock(return_value=None))
    arreter = AsyncMock()
    monkeypatch.setattr(borne, "arreter_session", arreter)

    assert await borne.recharger_avec_badge("CLI-0042", 0.01) is False
    arreter.assert_not_called()


@pytest.mark.asyncio
async def test_plusieurs_bornes_en_parallele(publies, rapide, monkeypatch):
    configs = BORNES[:3]

    async def scenario():
        bornes, taches = await _lancer(configs, 0.8)
        assert set(bornes) == {"MRK-001", "MRK-002", "MRK-003"}
        await _arreter(taches)

    await _avec_csms(scenario, monkeypatch)

    for config in configs:
        assert _types(publies, config.code)[0] == "boot"
