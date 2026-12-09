"""Tests de la console du simulateur (commande « usure », démonstration du score IA)."""

import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

import main


def creer_bornes():
    mesures = SimpleNamespace(demarrer_usure_demo=Mock(), arreter_usure_demo=Mock())
    return {"MRK-001": SimpleNamespace(mesures=mesures)}, mesures


@pytest.mark.asyncio
async def test_usure_active_l_usure_de_la_borne(capsys):
    bornes, mesures = creer_bornes()

    await main._executer_commande(bornes, ["usure", "MRK-001"], asyncio.Event())

    mesures.demarrer_usure_demo.assert_called_once_with()
    mesures.arreter_usure_demo.assert_not_called()
    assert "Usure activée sur MRK-001" in capsys.readouterr().out


@pytest.mark.asyncio
async def test_usure_stop_arrete_l_usure(capsys):
    bornes, mesures = creer_bornes()

    await main._executer_commande(bornes, ["usure", "MRK-001", "STOP"], asyncio.Event())

    mesures.arreter_usure_demo.assert_called_once_with()
    mesures.demarrer_usure_demo.assert_not_called()
    assert "Usure arrêtée sur MRK-001" in capsys.readouterr().out


@pytest.mark.asyncio
@pytest.mark.parametrize("elements", [["usure"], ["usure", "MRK-001", "fort"], ["usure", "A", "stop", "x"]])
async def test_usure_mauvais_usage(elements, capsys):
    bornes, mesures = creer_bornes()

    await main._executer_commande(bornes, elements, asyncio.Event())

    mesures.demarrer_usure_demo.assert_not_called()
    mesures.arreter_usure_demo.assert_not_called()
    assert "Usage : usure CODE" in capsys.readouterr().out


@pytest.mark.asyncio
async def test_usure_borne_non_connectee(capsys):
    bornes, _ = creer_bornes()

    await main._executer_commande(bornes, ["usure", "CAS-009"], asyncio.Event())

    assert "Borne CAS-009 non connectée." in capsys.readouterr().out


# ------------------------------------------------------------
# Commande « recharge » (VC-101 : session avec le badge d'un nouveau client)
# ------------------------------------------------------------

def creer_borne_libre(transaction_id=None, en_panne=False):
    borne = SimpleNamespace(transaction_id=transaction_id, en_panne=en_panne)
    borne.recharger_avec_badge = AsyncMock(return_value=True)
    return borne


@pytest.mark.asyncio
async def test_recharge_lance_une_session_avec_le_badge(capsys):
    borne = creer_borne_libre()

    await main._executer_commande({"MRK-002": borne}, ["recharge", "MRK-002", "cli-0042"], asyncio.Event())
    await asyncio.sleep(0)   # laisse démarrer la tâche de fond

    borne.recharger_avec_badge.assert_awaited_once_with("CLI-0042", main.DUREE_RECHARGE_CONSOLE_MIN * 60)
    assert "Recharge lancée sur MRK-002 avec le badge CLI-0042 pendant 2 min." in capsys.readouterr().out


@pytest.mark.asyncio
async def test_recharge_duree_personnalisee():
    borne = creer_borne_libre()

    await main._executer_commande({"MRK-002": borne}, ["recharge", "MRK-002", "CLI-0042", "0.5"], asyncio.Event())
    await asyncio.sleep(0)

    borne.recharger_avec_badge.assert_awaited_once_with("CLI-0042", 30.0)


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "elements, attendu",
    [
        (["recharge", "MRK-002"], "Usage : recharge CODE BADGE"),
        (["recharge", "MRK-002", "CLI-0042", "2", "x"], "Usage : recharge CODE BADGE"),
        (["recharge", "MRK-002", "C!"], "Badge invalide"),
        (["recharge", "MRK-002", "CLI-0042", "abc"], "Durée invalide"),
        (["recharge", "MRK-002", "CLI-0042", "500"], "Durée invalide"),
        (["recharge", "CAS-009", "CLI-0042"], "Borne CAS-009 non connectée."),
    ],
)
async def test_recharge_refusee(elements, attendu, capsys):
    borne = creer_borne_libre()

    await main._executer_commande({"MRK-002": borne}, elements, asyncio.Event())

    borne.recharger_avec_badge.assert_not_called()
    assert attendu in capsys.readouterr().out


@pytest.mark.asyncio
@pytest.mark.parametrize("etat", [{"transaction_id": 17}, {"en_panne": True}])
async def test_recharge_borne_occupee_ou_en_panne(etat, capsys):
    borne = creer_borne_libre(**etat)

    await main._executer_commande({"MRK-002": borne}, ["recharge", "MRK-002", "CLI-0042"], asyncio.Event())

    borne.recharger_avec_badge.assert_not_called()
    assert "occupée ou en panne" in capsys.readouterr().out
