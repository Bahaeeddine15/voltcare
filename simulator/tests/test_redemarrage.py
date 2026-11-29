"""Pas d'incohérence après un redémarrage du simulateur ou du serveur central.

1. Les transaction_id ne se répètent jamais (Salesforce : Cle_Session__c =
   {code_borne}-{transaction_id}, en upsert).
2. Le compteur d'énergie d'une borne ne recule jamais.
"""

from datetime import date, datetime, timedelta

from config import BORNES
from csms import CompteurTransactions
from mesures import ModeleMesures, _index_initial_wh


def test_transaction_id_ne_se_repete_pas_apres_redemarrage(tmp_path):
    fichier = tmp_path / "dernier_transaction_id.txt"

    premier_lancement = CompteurTransactions(fichier)
    ids_avant = [next(premier_lancement) for _ in range(50)]

    second_lancement = CompteurTransactions(fichier)      # redémarrage du CSMS
    ids_apres = [next(second_lancement) for _ in range(50)]

    assert len(set(ids_avant + ids_apres)) == 100
    assert min(ids_apres) > max(ids_avant)


def test_transaction_id_unique_meme_si_le_fichier_est_supprime(tmp_path):
    fichier = tmp_path / "dernier_transaction_id.txt"
    compteur = CompteurTransactions(fichier)
    premier = next(compteur)

    fichier.unlink()                                       # fichier perdu
    assert next(CompteurTransactions(fichier)) >= premier   # repart de l'heure actuelle


def test_transaction_id_reste_un_entier_positif(tmp_path):
    identifiant = next(CompteurTransactions(tmp_path / "f.txt"))
    assert isinstance(identifiant, int) and 0 < identifiant < 2**31


def test_compteur_energie_ne_recule_pas_apres_redemarrage():
    """Pendant 100 min de charge à pleine puissance, l'index de départ calculé
    au redémarrage avance au moins autant que l'énergie réellement délivrée."""
    borne = BORNES[0]
    modele = ModeleMesures(borne, seed=1)
    modele.demarrer_session()
    debut = modele.index_energie_wh
    for _ in range(200):                                   # 200 x 30 s = 100 min
        modele.pas(30)
    energie_delivree = modele.index_energie_wh - debut

    t0 = datetime(2026, 11, 29, 12, 0)
    puissance_w = borne.puissance_kw * 1000
    avance_index = (
        _index_initial_wh(puissance_w, borne.date_mise_en_service, t0 + timedelta(minutes=100))
        - _index_initial_wh(puissance_w, borne.date_mise_en_service, t0)
    )
    assert avance_index >= energie_delivree


def test_index_initial_croit_avec_le_temps():
    mise_en_service = date(2025, 1, 1)
    t1 = datetime(2026, 1, 1, 12, 0)
    t2 = t1 + timedelta(minutes=30)
    assert _index_initial_wh(22000, mise_en_service, t2) > _index_initial_wh(22000, mise_en_service, t1)
    assert _index_initial_wh(22000, mise_en_service, datetime(2024, 1, 1)) == 0
