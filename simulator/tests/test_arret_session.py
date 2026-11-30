"""Arrêt de session robuste côté borne (VC-82, revue corrective).

La borne ne doit considérer une session clôturée que si le CSMS répond
`Accepted`. En cas de refus ou d'erreur de communication, elle conserve
transaction_id / id_tag pour pouvoir retenter l'arrêt, sans ouvrir de nouvelle
session entre-temps, tout en préservant le passage en panne (VC-76).
"""

from types import SimpleNamespace

import pytest
from ocpp.v16.enums import ChargePointStatus, Reason

import borne as module_borne
from borne import Borne
from config import BORNES


def faire_borne() -> Borne:
    return Borne(BORNES[0], None, seed=0)


class Appels:
    """Faux canal OCPP : pilote la réponse au StopTransaction."""

    def __init__(self, statut="Accepted", exc=None):
        self.statut = statut
        self.exc = exc
        self.stops = []

    async def __call__(self, message):
        if type(message).__name__ == "StopTransaction":
            self.stops.append(message)
            if self.exc is not None:
                raise self.exc
            return SimpleNamespace(id_tag_info={"status": self.statut})
        # StatusNotification et autres : réponse neutre.
        return SimpleNamespace(id_tag_info={"status": "Accepted"})


@pytest.fixture(autouse=True)
def fin_rapide(monkeypatch):
    monkeypatch.setattr(module_borne, "FIN_S", 0)


@pytest.mark.asyncio
async def test_stop_accepte_cloture_la_session():
    b = faire_borne()
    b.call = Appels(statut="Accepted")
    b.transaction_id = 5
    b.id_tag = "CLI-0001"
    b.mesures.demarrer_session()

    assert await b._arreter_session_sans_verrou(Reason.local) is True
    assert b.transaction_id is None and b.id_tag is None
    assert b.statut == ChargePointStatus.available


@pytest.mark.asyncio
async def test_stop_refuse_conserve_la_session():
    b = faire_borne()
    b.call = Appels(statut="Invalid")
    b.transaction_id = 5
    b.id_tag = "CLI-0001"
    b.mesures.demarrer_session()

    assert await b._arreter_session_sans_verrou(Reason.local) is False
    assert b.transaction_id == 5 and b.id_tag == "CLI-0001"   # conservé pour réessai


@pytest.mark.asyncio
async def test_stop_interrompu_conserve_la_session():
    b = faire_borne()
    b.call = Appels(exc=ConnectionError("lien coupé"))
    b.transaction_id = 5
    b.id_tag = "CLI-0001"
    b.mesures.demarrer_session()

    with pytest.raises(ConnectionError):
        await b._arreter_session_sans_verrou(Reason.local)
    assert b.transaction_id == 5 and b.id_tag == "CLI-0001"   # non effacé


@pytest.mark.asyncio
async def test_pas_de_double_arret():
    b = faire_borne()
    appels = Appels()
    b.call = appels
    b.transaction_id = None

    assert await b._arreter_session_sans_verrou(Reason.local) is True
    assert appels.stops == []                                 # aucun StopTransaction


@pytest.mark.asyncio
async def test_pas_de_nouvelle_session_tant_que_non_reconciliee():
    b = faire_borne()
    b.call = Appels(statut="Accepted")
    b.transaction_id = 5                                      # session non clôturée
    assert await b.demarrer_session("CLI-0001") is None       # démarrage bloqué


@pytest.mark.asyncio
async def test_panne_va_en_faulted_meme_si_stop_refuse():
    b = faire_borne()
    b.call = Appels(statut="Invalid")
    b.transaction_id = 5
    b.id_tag = "CLI-0001"
    b.mesures.demarrer_session()

    await b.passer_en_panne("GroundFailure", "défaut simulé")
    assert b.en_panne is True
    assert b.statut == ChargePointStatus.faulted
    assert b.transaction_id == 5                              # conservé (réconciliation ultérieure)
