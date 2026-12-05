"""Tests du générateur d'historique déterministe (VC-89).

Tests purement locaux : aucun réseau, broker MQTT ni serveur OCPP. Les fenêtres
sont réduites à 1-2 jours pour rester rapides tout en couvrant sessions,
surchauffes, pannes et réparations.
"""

import csv
import filecmp
import sys

from collections import Counter
from datetime import date, datetime
from pathlib import Path

import pytest

import generer_historique as g
import historique
from config import build_bornes

# Réutilise le validateur de contrat existant (VC-79) sans en réimplémenter un.
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "contracts"))
from valider import analyser_topic, erreurs as erreurs_contrat  # noqa: E402


SEED = 42
JOURS = 2


def _ts(valeur):
    return datetime.fromisoformat(valeur.replace("Z", "+00:00"))


def _lire_tout(sortie):
    """Lit tous les CSV quotidiens dans l'ordre chronologique des fichiers."""
    lignes = []
    for chemin in sorted(sortie.glob("historique_*.csv")):
        with chemin.open(encoding="utf-8", newline="") as fichier:
            lignes.extend(csv.DictReader(fichier))
    return lignes


@pytest.fixture(scope="module")
def dataset(tmp_path_factory):
    sortie = tmp_path_factory.mktemp("dataset")
    stats = g.generer(sortie, seed=SEED, nb_jours=JOURS)
    return sortie, stats


def test_quinze_bornes_sur_la_fenetre(dataset):
    sortie, stats = dataset
    assert stats["bornes"] == 15

    fichiers = sorted(sortie.glob("historique_*.csv"))
    assert len(fichiers) == JOURS

    lignes = _lire_tout(sortie)
    codes = {ligne["code_borne"] for ligne in lignes}
    assert codes == {b.code for b in build_bornes()}


def test_colonnes_strictement_conformes(dataset):
    sortie, _ = dataset
    fichier = sorted(sortie.glob("historique_*.csv"))[0]
    with fichier.open(encoding="utf-8", newline="") as fh:
        entete = next(csv.reader(fh))
    assert entete == historique.COLONNES


def test_tous_les_types_et_episodes_presents(dataset):
    sortie, stats = dataset
    types = Counter(ligne["type"] for ligne in _lire_tout(sortie))

    for attendu in ("boot", "status", "session/start", "session/stop", "meter"):
        assert types[attendu] > 0, f"type absent : {attendu}"

    # Épisodes exploitables par VC-90.
    assert stats["surchauffes"] > 0
    assert stats["pannes"] > 0
    assert stats["reparations"] > 0


def test_episodes_surchauffe_et_reparation_dans_le_csv(dataset):
    sortie, _ = dataset
    statuts = [
        (ligne["statut"], ligne["code_erreur"])
        for ligne in _lire_tout(sortie)
        if ligne["type"] == "status"
    ]
    assert ("Faulted", "HighTemperature") in statuts
    assert ("Available", "NoError") in statuts


def test_ordre_chronologique_global_par_fichier(dataset):
    sortie, _ = dataset
    for chemin in sorted(sortie.glob("historique_*.csv")):
        with chemin.open(encoding="utf-8", newline="") as fh:
            horodatages = [ligne["horodatage"] for ligne in csv.DictReader(fh)]
        # Format ISO 8601 UTC : l'ordre lexicographique est l'ordre temporel.
        assert horodatages == sorted(horodatages)


def test_compteur_energie_jamais_decroissant_par_borne(dataset):
    sortie, _ = dataset
    dernier = {}
    for ligne in _lire_tout(sortie):
        if ligne["type"] != "meter":
            continue
        code = ligne["code_borne"]
        energie = int(ligne["energie_wh"])
        assert energie >= dernier.get(code, 0)
        dernier[code] = energie


def test_transaction_coherente_start_stop(dataset):
    sortie, _ = dataset
    lignes = _lire_tout(sortie)
    debuts = {
        ligne["transaction_id"]: ligne
        for ligne in lignes if ligne["type"] == "session/start"
    }
    for ligne in lignes:
        if ligne["type"] != "session/stop":
            continue
        tid = ligne["transaction_id"]
        assert tid in debuts
        assert ligne["id_tag"] == debuts[tid]["id_tag"]
        assert int(ligne["compteur_wh"]) >= int(debuts[tid]["compteur_wh"])


def test_deterministe_meme_seed(tmp_path):
    a = tmp_path / "a"
    b = tmp_path / "b"
    g.generer(a, seed=SEED, nb_jours=1)
    g.generer(b, seed=SEED, nb_jours=1)

    fichiers_a = sorted(a.glob("historique_*.csv"))
    fichiers_b = sorted(b.glob("historique_*.csv"))
    assert [p.name for p in fichiers_a] == [p.name for p in fichiers_b]
    for fa, fb in zip(fichiers_a, fichiers_b):
        assert filecmp.cmp(fa, fb, shallow=False), f"{fa.name} diffère"


def test_seed_different_donne_un_resultat_different(tmp_path):
    a = tmp_path / "a"
    b = tmp_path / "b"
    g.generer(a, seed=SEED, nb_jours=1)
    g.generer(b, seed=SEED + 1, nb_jours=1)

    identiques = all(
        filecmp.cmp(fa, fb, shallow=False)
        for fa, fb in zip(sorted(a.glob("*.csv")), sorted(b.glob("*.csv")))
    )
    assert not identiques


def test_date_de_reference_fixe(tmp_path):
    stats = g.generer(tmp_path, seed=SEED, nb_jours=JOURS)
    # Indépendant du jour d'exécution : ancré sur DATE_FIN_DEFAUT.
    fin_attendue = (g.DATE_FIN_DEFAUT).isoformat()
    debut_attendu = date(2026, 11, 29).isoformat()
    assert stats["debut"] == debut_attendu
    assert stats["fin"] == date(2026, 11, 30).isoformat()
    assert g.DATE_FIN_DEFAUT == date(2026, 12, 1)


def test_refuse_sortie_contenant_un_historique(tmp_path):
    (tmp_path / "historique_2026-11-30.csv").write_text("deja la\n", encoding="utf-8")
    with pytest.raises(SystemExit):
        g.generer(tmp_path, seed=SEED, nb_jours=1)


def test_sessions_jamais_de_duree_nulle(dataset):
    """Après le report de la panne aléatoire, aucun couple start/stop ne partage
    le même horodatage (pas de session de durée nulle avec énergie transférée)."""
    sortie, _ = dataset
    lignes = _lire_tout(sortie)
    debuts = {
        ligne["transaction_id"]: ligne
        for ligne in lignes if ligne["type"] == "session/start"
    }
    nb_verifies = 0
    for ligne in lignes:
        if ligne["type"] != "session/stop":
            continue
        debut = debuts[ligne["transaction_id"]]
        assert _ts(ligne["horodatage"]) > _ts(debut["horodatage"]), (
            f"session {ligne['transaction_id']} : stop au même horodatage que start"
        )
        nb_verifies += 1
    assert nb_verifies > 0


def test_echec_ecriture_csv_fait_echouer_la_generation(tmp_path, monkeypatch):
    """Une erreur d'écriture (perte de ligne) doit faire échouer la génération
    au lieu d'annoncer un succès, et conserver les fichiers partiels."""
    original = historique._ecrire_message
    etat = {"n": 0}

    def ecriture_capricieuse(topic, message):
        etat["n"] += 1
        if etat["n"] == 10:          # on sabote une seule écriture
            raise OSError("disque plein simulé")
        return original(topic, message)

    monkeypatch.setattr(historique, "_ecrire_message", ecriture_capricieuse)

    with pytest.raises(RuntimeError, match="Dataset incomplet"):
        g.generer(tmp_path, seed=SEED, nb_jours=1)

    # Les fichiers partiels sont conservés pour diagnostic (pas de suppression).
    assert list(tmp_path.glob("historique_*.csv"))


def test_messages_conformes_aux_schemas_contractuels(tmp_path, monkeypatch):
    """Les messages construits respectent les schémas JSON de contracts/mqtt/.

    On capture les messages réellement passés à historique.enregistrer et on les
    valide avec le validateur de contrat existant (VC-79)."""
    captures = []
    vrai_enregistrer = historique.enregistrer

    def capturer(topic, message):
        captures.append((topic, dict(message)))
        return vrai_enregistrer(topic, message)

    monkeypatch.setattr(historique, "enregistrer", capturer)
    g.generer(tmp_path, seed=SEED, nb_jours=1)

    types_vus = set()
    problemes = []
    for topic, message in captures:
        _, type_message = analyser_topic(topic)
        types_vus.add(type_message)
        erreurs_msg = erreurs_contrat(type_message, message)
        if erreurs_msg:
            problemes.append((type_message, erreurs_msg[:3]))
            if len(problemes) >= 5:
                break

    assert not problemes, f"messages non conformes : {problemes}"
    # Tous les types produits par le générateur sont couverts et validés.
    assert types_vus == {"boot", "status", "session/start", "session/stop", "meter"}


def test_frequence_des_pannes_reglable(tmp_path):
    # Probabilités nulles : plus de surchauffe brutale ni de panne aléatoire ;
    # seules restent les pannes dues à l'usure, toutes en HighTemperature.
    sans = g.generer(tmp_path / "sans", seed=SEED, nb_jours=1,
                     proba_surchauffe=0.0, proba_panne=0.0)
    assert sans["sessions"] > 0
    assert sans["pannes"] == sans["surchauffes"]

    # Probabilités élevées : beaucoup plus de pannes qu'avec les valeurs par défaut.
    beaucoup = g.generer(tmp_path / "beaucoup", seed=SEED, nb_jours=1,
                         proba_surchauffe=0.5, proba_panne=0.001)
    defaut = g.generer(tmp_path / "defaut", seed=SEED, nb_jours=1)
    assert beaucoup["pannes"] > defaut["pannes"]


def test_options_de_ligne_de_commande():
    args = g._parser().parse_args(
        ["--proba-surchauffe", "0.01", "--proba-panne", "0.00005"]
    )
    assert args.proba_surchauffe == 0.01
    assert args.proba_panne == 0.00005
    defaut = g._parser().parse_args([])
    assert defaut.proba_surchauffe == g.PROBA_SURCHAUFFE_SESSION
    assert defaut.proba_panne == g.PROBA_PANNE_TICK


# --- Usure : les pannes doivent être prévisibles (VC-91) ----------------------

def _simuler_borne(jours: int, seed: int = SEED):
    """Simule une borne seule et relève l'usure à chaque pas et à chaque panne."""
    import random
    from datetime import timedelta, timezone

    config = build_bornes()[4]   # borne la plus ancienne de MRK
    debut = datetime(2026, 11, 1, tzinfo=timezone.utc)
    borne = g._BorneSimulee(config, random.Random(seed), debut)
    usures, usures_panne, temperatures = [], [], []
    for _ in range(int(jours * 86400 / g.PAS_S)):
        usure_avant = borne.usure
        for type_, donnees in borne.pas():
            if type_ == "status" and donnees["statut"] == "Faulted":
                usures_panne.append(usure_avant)
            if type_ == "meter" and borne.phase == g._CHARGE:
                temperatures.append((usure_avant, donnees["temperature_c"]))
        usures.append(borne.usure)
    return borne, usures, usures_panne, temperatures


def test_les_pannes_surviennent_quand_la_borne_est_usee():
    _, usures, usures_panne, _ = _simuler_borne(jours=20)
    assert len(usures_panne) >= 3
    moyenne = sum(usures) / len(usures)
    moyenne_panne = sum(usures_panne) / len(usures_panne)
    assert moyenne_panne > moyenne + 0.15


def test_une_borne_usee_chauffe_davantage_en_charge():
    _, _, _, temperatures = _simuler_borne(jours=20)
    usees = [t for u, t in temperatures if u > 0.45]
    neuves = [t for u, t in temperatures if u < 0.15]
    assert usees and neuves
    assert sum(usees) / len(usees) > sum(neuves) / len(neuves) + 2.0


def test_la_reparation_remet_la_borne_presque_a_neuf():
    borne, _, _, _ = _simuler_borne(jours=20)
    borne._usure = 1.2
    borne._reparer()
    assert borne.usure <= 0.15


def test_usure_sans_effet_sur_le_simulateur_temps_reel():
    from mesures import ModeleMesures

    config = build_bornes()[0]
    sain = ModeleMesures(config, seed=1, maintenant=datetime(2026, 11, 1))
    temoin = ModeleMesures(config, seed=1, maintenant=datetime(2026, 11, 1))
    temoin.regler_usure(0.0, 0.0)
    for modele in (sain, temoin):
        modele.demarrer_session()
    assert [sain.pas() for _ in range(50)] == [temoin.pas() for _ in range(50)]
