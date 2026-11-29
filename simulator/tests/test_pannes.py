from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest
import pannes


def creer_borne(en_panne=False, surchauffe=False):
    return SimpleNamespace(
        code="MRK-001",
        en_panne=en_panne,
        _surchauffe_en_cours=surchauffe,
        mesures=SimpleNamespace(
            injecter_surchauffe=Mock(),
        ),
        passer_en_panne=AsyncMock(),
        _rng=SimpleNamespace(
            random=Mock(return_value=1.0),
            choice=Mock(return_value="GroundFailure"),
        ),
    )


@pytest.mark.parametrize(
    "code",
    [
        "HighTemperature",
        "GroundFailure",
        "OverCurrentFailure",
        "OverVoltage",
        "UnderVoltage",
        "ConnectorLockFailure",
        "PowerMeterFailure",
        "EVCommunicationError",
        "InternalError",
        "OtherError",
    ],
)
def test_valider_code_erreur_accepte_codes_valides(code):
    pannes.valider_code_erreur(code)


@pytest.mark.parametrize("code", ["UnknownError", "NoError", ""])
def test_valider_code_erreur_refuse_codes_invalides(code):
    with pytest.raises(ValueError):
        pannes.valider_code_erreur(code)


@pytest.mark.asyncio
async def test_injecter_surchauffe_progressive():
    borne = creer_borne()

    await pannes.injecter_panne(borne, "surchauffe")

    assert borne._surchauffe_en_cours is True
    borne.mesures.injecter_surchauffe.assert_called_once_with(
        pannes.INTENSITE_SURCHAUFFE_C
    )
    borne.passer_en_panne.assert_not_called()


@pytest.mark.asyncio
async def test_injecter_panne_directe():
    borne = creer_borne()

    await pannes.injecter_panne(borne, "GroundFailure")

    borne.passer_en_panne.assert_awaited_once_with("GroundFailure")


@pytest.mark.asyncio
async def test_surchauffe_ne_declenche_pas_sous_le_seuil():
    borne = creer_borne(surchauffe=True)

    resultat = await pannes.surveiller_temperature(
        borne,
        pannes.SEUIL_TEMPERATURE_C - 1,
    )

    assert resultat is False
    borne.passer_en_panne.assert_not_called()


@pytest.mark.asyncio
async def test_surchauffe_declenche_high_temperature():
    borne = creer_borne(surchauffe=True)

    resultat = await pannes.surveiller_temperature(
        borne,
        pannes.SEUIL_TEMPERATURE_C,
    )

    assert resultat is True
    assert borne._surchauffe_en_cours is False
    borne.passer_en_panne.assert_awaited_once()
    assert borne.passer_en_panne.await_args.args[0] == "HighTemperature"


@pytest.mark.asyncio
async def test_panne_aleatoire_desactivee(monkeypatch):
    borne = creer_borne()
    monkeypatch.setattr(pannes, "PROBA_PANNE", 0.0)

    resultat = await pannes.declencher_panne_aleatoire(borne)

    assert resultat is False
    borne.passer_en_panne.assert_not_called()


@pytest.mark.asyncio
async def test_panne_aleatoire_declenchee(monkeypatch):
    borne = creer_borne()
    borne._rng.random.return_value = 0.0
    monkeypatch.setattr(pannes, "PROBA_PANNE", 1.0)

    resultat = await pannes.declencher_panne_aleatoire(borne)

    assert resultat is True
    borne.passer_en_panne.assert_awaited_once_with(
        "GroundFailure",
        "Panne aléatoire simulée",
    )