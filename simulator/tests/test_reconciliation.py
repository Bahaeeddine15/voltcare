"""Réconciliation des sessions interrompues côté CSMS (VC-82, option A).

Deux niveaux :
  - le registre persistant des transactions actives ;
  - la décision du handler StopTransaction (reconnaître sans tout accepter).

Aucun broker MQTT ni serveur réel : la publication est remplacée par une liste.
"""

import threading

import pytest

import csms
from csms import BorneOCPP, RegistreTransactions


# ============================================================
# Registre persistant
# ============================================================

def test_registre_persiste_et_recharge(tmp_path):
    fichier = tmp_path / "transactions_actives.json"

    r1 = RegistreTransactions(fichier)
    r1.ouvrir(100, "MRK-001", "CLI-0001")
    r1.ouvrir(101, "CAS-002", "CLI-0002")

    r2 = RegistreTransactions(fichier)              # redémarrage du processus
    assert r2.get(100) == {"code_borne": "MRK-001", "id_tag": "CLI-0001"}
    assert r2.get(101) == {"code_borne": "CAS-002", "id_tag": "CLI-0002"}
    assert r2.get(999) is None

    r2.fermer(100)
    r3 = RegistreTransactions(fichier)
    assert r3.get(100) is None
    assert r3.get(101) is not None


def test_registre_coherent_avec_plusieurs_bornes(tmp_path):
    fichier = tmp_path / "transactions_actives.json"
    registre = RegistreTransactions(fichier)

    threads = [
        threading.Thread(target=registre.ouvrir, args=(n, f"B-{n}", f"CLI-{n}"))
        for n in range(1, 21)
    ]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    recharge = RegistreTransactions(fichier)
    for n in range(1, 21):
        assert recharge.get(n) == {"code_borne": f"B-{n}", "id_tag": f"CLI-{n}"}


def test_registre_fichier_illisible(tmp_path):
    fichier = tmp_path / "transactions_actives.json"
    fichier.write_text("pas du json", encoding="utf-8")
    registre = RegistreTransactions(fichier)        # ne doit pas planter
    assert registre.get(1) is None


# ============================================================
# Décision de réconciliation (handler StopTransaction)
# ============================================================

@pytest.fixture
def publies(monkeypatch):
    # stop_transaction persiste via publier_durable -> publier (synchrone),
    # exécuté dans un thread par asyncio.to_thread.
    messages = []

    def faux_publier(type_message, code, donnees):
        messages.append((type_message, code, dict(donnees)))

    monkeypatch.setattr(csms, "publier", faux_publier)
    return messages


@pytest.fixture
def registre(monkeypatch, tmp_path):
    r = RegistreTransactions(tmp_path / "transactions_actives.json")
    monkeypatch.setattr(csms, "REGISTRE_TRANSACTIONS", r)
    return r


def _stop(borne, **kwargs):
    params = dict(
        meter_stop=5000,
        timestamp="2026-11-29T12:00:00Z",
        transaction_id=42,
        reason="Other",
        id_tag="CLI-0001",
    )
    params.update(kwargs)
    return borne.stop_transaction(**params)


@pytest.mark.asyncio
async def test_stop_inconnu_refuse(publies, registre):
    # Transaction absente de la mémoire ET du registre : refus (pas d'acceptation
    # aveugle des StopTransaction inconnus).
    borne = BorneOCPP("MRK-001", None)
    reponse = await _stop(borne)
    assert reponse.id_tag_info["status"] == "Invalid"
    assert publies == []


@pytest.mark.asyncio
async def test_stop_autre_borne_refuse(publies, registre):
    registre.ouvrir(42, "MRK-002", "CLI-0001")      # transaction d'une AUTRE borne
    borne = BorneOCPP("MRK-001", None)
    reponse = await _stop(borne)
    assert reponse.id_tag_info["status"] == "Invalid"
    assert publies == []
    assert registre.get(42) is not None             # non consommée


@pytest.mark.asyncio
async def test_stop_badge_incoherent_refuse(publies, registre):
    registre.ouvrir(42, "MRK-001", "CLI-0001")
    borne = BorneOCPP("MRK-001", None)
    reponse = await _stop(borne, id_tag="CLI-9999")
    assert reponse.id_tag_info["status"] == "Invalid"
    assert publies == []
    assert registre.get(42) is not None


@pytest.mark.asyncio
async def test_stop_reconcilie_accepte(publies, registre):
    registre.ouvrir(42, "MRK-001", "CLI-0001")
    borne = BorneOCPP("MRK-001", None)
    reponse = await _stop(borne)
    assert reponse.id_tag_info["status"] == "Accepted"

    fins = [d for t, c, d in publies if t == "session/stop"]
    assert len(fins) == 1
    assert fins[0]["transaction_id"] == 42
    assert fins[0]["raison"] == "Other"
    assert registre.get(42) is None                 # consommée après clôture
