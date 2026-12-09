"""Tests de la console du simulateur (commande « usure », démonstration du score IA)."""

import asyncio
from types import SimpleNamespace
from unittest.mock import Mock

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
