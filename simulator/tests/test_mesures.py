"""Tests unitaires du modèle physique des mesures (VC-75).

Ces tests sont purement locaux : aucun broker MQTT ni serveur OCPP n'est requis.
"""

import math

import pytest

import config
from config import BORNES, BorneConfig
from mesures import (
    DT_MAX_S,
    COEFF_VIEILLISSEMENT_C_PAR_MOIS,
    K_ECHAUFFEMENT_C,
    NB_PHASES,
    SURCHAUFFE_DEFAUT_C,
    TENSION_MAX_V,
    TENSION_MIN_V,
    TENSION_NOMINALE_V,
    T_AMBIANT_C,
    USURE_DEMO_PLAFOND_C,
    USURE_DEMO_REPOS_C,
    Mesure,
    ModeleMesures,
)


def faire_borne(puissance_kw: float = 22, age_mois: int = 12) -> BorneConfig:
    """Construit une BorneConfig de test en réutilisant le helper de config."""
    return BorneConfig(
        code="TEST-001",
        ville="MRK",
        station_code="ST-MRK-01",
        fabricant="VoltSim",
        modele="VS-TEST",
        puissance_kw=puissance_kw,
        date_mise_en_service=config.mois_avant(age_mois),
    )


def tolerance_electrique(tension_v: float) -> float:
    """Tolérance couvrant l'arrondi du courant (2 décimales) sur P = 3·U·I."""
    return NB_PHASES * tension_v * 0.005 + 0.05


# ------------------------------------------------------------
# Reproductibilité et indépendance
# ------------------------------------------------------------

def test_determinisme_seed_identique():
    a = ModeleMesures(faire_borne(), seed=42)
    b = ModeleMesures(faire_borne(), seed=42)
    a.demarrer_session()
    b.demarrer_session()

    suite_a = [a.pas(30) for _ in range(30)]
    suite_b = [b.pas(30) for _ in range(30)]

    assert suite_a == suite_b


def test_independance_seeds_differents():
    a = ModeleMesures(faire_borne(), seed=1)
    b = ModeleMesures(faire_borne(), seed=2)
    a.demarrer_session()
    b.demarrer_session()

    suite_a = [a.pas(30) for _ in range(30)]
    suite_b = [b.pas(30) for _ in range(30)]

    assert suite_a != suite_b


def test_instances_independantes_meme_scenario():
    # Deux instances distinctes de même seed ne partagent pas leur RNG.
    a = ModeleMesures(faire_borne(), seed=7)
    b = ModeleMesures(faire_borne(), seed=7)
    a.demarrer_session()

    a.pas(30)  # avance seulement a
    m_a = a.pas(30)
    m_b0 = b.pas(30)  # b n'a jamais avancé : premier pas, au repos

    assert m_b0.puissance_w == 0.0
    assert m_a.puissance_w > 0.0


# ------------------------------------------------------------
# Repos, charge, compteur
# ------------------------------------------------------------

def test_repos_puissance_courant_nuls_et_compteur_fige():
    modele = ModeleMesures(faire_borne(), seed=0)
    index_initial = modele.index_energie_wh

    for _ in range(10):
        m = modele.pas(30)
        assert m.puissance_w == 0.0
        assert m.courant_a == 0.0

    assert modele.index_energie_wh == index_initial
    assert modele.en_charge is False


def test_charge_puissance_bornee_et_compteur_croit():
    borne = faire_borne(puissance_kw=22)
    modele = ModeleMesures(borne, seed=3)
    modele.demarrer_session()
    assert modele.en_charge is True

    puissance_max = borne.puissance_kw * 1000
    index_avant = modele.index_energie_wh

    for _ in range(20):
        m = modele.pas(30)
        assert 0.0 < m.puissance_w <= puissance_max
        assert m.courant_a > 0.0

    assert modele.index_energie_wh > index_avant


def test_compteur_jamais_decroissant_repos_et_charge():
    modele = ModeleMesures(faire_borne(), seed=5)
    precedent = modele.index_energie_wh

    for i in range(60):
        if i == 10:
            modele.demarrer_session()
        if i == 40:
            modele.arreter_session()
        m = modele.pas(30)
        assert m.energie_wh >= precedent
        precedent = m.energie_wh


def test_energie_entier_et_coherente_avec_index():
    modele = ModeleMesures(faire_borne(), seed=9)
    modele.demarrer_session()
    for _ in range(15):
        m = modele.pas(30)
        assert isinstance(m.energie_wh, int)
        assert m.energie_wh == modele.index_energie_wh


# ------------------------------------------------------------
# Cohérence électrique et tension
# ------------------------------------------------------------

def test_coherence_electrique_en_charge():
    modele = ModeleMesures(faire_borne(), seed=11)
    modele.demarrer_session()

    for _ in range(20):
        m = modele.pas(30)
        reconstruit = NB_PHASES * m.tension_v * m.courant_a
        assert abs(m.puissance_w - reconstruit) <= tolerance_electrique(m.tension_v)


def test_tension_dans_les_bornes():
    modele = ModeleMesures(faire_borne(), seed=13)
    modele.demarrer_session()
    for _ in range(50):
        m = modele.pas(30)
        assert TENSION_MIN_V <= m.tension_v <= TENSION_MAX_V


def test_energie_coherente_avec_puissance_rapportee():
    # L'énergie délivrée sur une session ≈ somme des puissances rapportées.
    modele = ModeleMesures(faire_borne(), seed=17)
    modele.demarrer_session()
    debut = modele.index_energie_wh

    puissances = []
    for _ in range(40):
        m = modele.pas(30)
        puissances.append(m.puissance_w)

    fin = modele.index_energie_wh
    attendu = sum(p * 30 / 3600 for p in puissances)
    # Écart borné par la troncature de l'index (< 1 Wh de chaque côté).
    assert abs((fin - debut) - attendu) <= 1.5


# ------------------------------------------------------------
# Thermique : équilibre, refroidissement, surchauffe
# ------------------------------------------------------------

def temperature_stable(modele: ModeleMesures, nb_pas: int = 80) -> float:
    for _ in range(nb_pas):
        m = modele.pas(30)
    return m.temperature_c


def test_temperature_tend_vers_equilibre_en_charge():
    modele = ModeleMesures(faire_borne(), seed=19)
    modele.demarrer_session()

    temp_50 = None
    for i in range(80):
        m = modele.pas(30)
        if i == 49:
            temp_50 = m.temperature_c

    # Après convergence, la température est haute et quasi stationnaire.
    assert m.temperature_c > 45.0
    assert abs(m.temperature_c - temp_50) < 1.0


def test_refroidissement_progressif_apres_arret():
    modele = ModeleMesures(faire_borne(), seed=23)
    modele.demarrer_session()
    pic = temperature_stable(modele, 80)

    modele.arreter_session()
    final = temperature_stable(modele, 120)

    assert final < pic
    # Retour proche de l'ambiant + vieillissement (≈ 26 °C pour 12 mois).
    assert abs(final - (T_AMBIANT_C + 12 * 0.1)) < 2.0


def test_injection_surchauffe_progressive():
    modele = ModeleMesures(faire_borne(), seed=29)
    modele.demarrer_session()
    equilibre = temperature_stable(modele, 80)

    modele.injecter_surchauffe(SURCHAUFFE_DEFAUT_C)
    m_apres_un_pas = modele.pas(30)

    # La montée est progressive : pas un saut instantané de 35 °C.
    assert (m_apres_un_pas.temperature_c - equilibre) < SURCHAUFFE_DEFAUT_C * 0.5

    surchauffe = temperature_stable(modele, 80)
    # À terme, la température d'équilibre a bien monté d'environ 35 °C.
    assert 30.0 <= (surchauffe - equilibre) <= 38.0


def test_temperature_reste_bornee_a_l_equilibre_thermique():
    modele = ModeleMesures(faire_borne(age_mois=12), seed=29)
    modele.demarrer_session()
    modele.injecter_surchauffe(SURCHAUFFE_DEFAUT_C)
    borne_superieure = (
        T_AMBIANT_C
        + K_ECHAUFFEMENT_C
        + 12 * COEFF_VIEILLISSEMENT_C_PAR_MOIS
        + SURCHAUFFE_DEFAUT_C
    )

    for _ in range(500):
        mesure = modele.pas(30)
        assert T_AMBIANT_C <= mesure.temperature_c <= borne_superieure


def test_arret_surchauffe_fait_redescendre():
    modele = ModeleMesures(faire_borne(), seed=31)
    modele.demarrer_session()
    temperature_stable(modele, 80)

    modele.injecter_surchauffe(35.0)
    chaud = temperature_stable(modele, 80)

    modele.arreter_surchauffe()
    refroidi = temperature_stable(modele, 80)

    assert refroidi < chaud


def test_vieillissement_augmente_la_temperature():
    jeune = ModeleMesures(faire_borne(age_mois=0), seed=2)
    vieille = ModeleMesures(faire_borne(age_mois=120), seed=2)

    jeune.demarrer_session()
    vieille.demarrer_session()

    t_jeune = temperature_stable(jeune, 80)
    t_vieille = temperature_stable(vieille, 80)

    assert t_vieille > t_jeune


# ------------------------------------------------------------
# Usure de démonstration (commande « usure CODE »)
# ------------------------------------------------------------

def test_usure_au_repos_chauffe_juste_sous_le_seuil_de_panne():
    modele = ModeleMesures(faire_borne(), seed=41)
    modele.demarrer_usure_demo()
    assert modele.usure_demo_active

    temperature = temperature_stable(modele, 120)

    assert 63.0 <= temperature <= USURE_DEMO_PLAFOND_C
    assert temperature == pytest.approx(USURE_DEMO_REPOS_C, abs=0.5)


def test_usure_en_charge_ne_depasse_jamais_le_plafond():
    modele = ModeleMesures(faire_borne(puissance_kw=50), seed=42)
    modele.demarrer_usure_demo()
    modele.demarrer_session()

    temperatures = [modele.pas(30).temperature_c for _ in range(500)]

    assert max(temperatures) <= USURE_DEMO_PLAFOND_C
    assert temperatures[-1] >= USURE_DEMO_PLAFOND_C - 0.3


def test_usure_une_heure_de_sessions_reste_dans_la_zone_a_risque():
    """Sur une heure qui alterne charge et repos, le maximum horaire reste entre 63 et
    65 °C : la zone où le modèle d'IA donne un score élevé, sans panne thermique."""
    modele = ModeleMesures(faire_borne(), seed=43)
    modele.demarrer_usure_demo()
    temperature_stable(modele, 120)

    temperatures = []
    for minute in range(0, 60, 15):
        if minute % 30 == 0:
            modele.demarrer_session()
        else:
            modele.arreter_session()
        temperatures += [modele.pas(30).temperature_c for _ in range(30)]

    assert 63.0 <= max(temperatures) <= USURE_DEMO_PLAFOND_C
    assert min(temperatures) >= 62.5


@pytest.mark.parametrize("age_mois", [0, 60, 240])
def test_usure_independante_de_l_age(age_mois):
    modele = ModeleMesures(faire_borne(age_mois=age_mois), seed=44)
    modele.demarrer_usure_demo()

    assert 63.0 <= temperature_stable(modele, 120) <= USURE_DEMO_PLAFOND_C


def test_usure_rend_la_tension_instable_et_plus_basse():
    saine = ModeleMesures(faire_borne(), seed=45)
    usee = ModeleMesures(faire_borne(), seed=45)
    usee.demarrer_usure_demo()

    tensions_saines = [saine.pas(30).tension_v for _ in range(400)]
    tensions_usees = [usee.pas(30).tension_v for _ in range(400)]

    assert sum(tensions_usees) / 400 < sum(tensions_saines) / 400 < TENSION_NOMINALE_V + 1
    assert all(TENSION_MIN_V <= t <= TENSION_MAX_V for t in tensions_usees)


def test_arret_usure_fait_redescendre_la_temperature():
    modele = ModeleMesures(faire_borne(), seed=46)
    modele.demarrer_usure_demo()
    chaud = temperature_stable(modele, 120)

    modele.arreter_usure_demo()

    assert not modele.usure_demo_active
    assert temperature_stable(modele, 120) < chaud - 25


def test_surchauffe_depasse_le_plafond_de_l_usure():
    """Le plafond ne bloque pas une surchauffe injectée : une borne usée peut
    toujours passer en panne thermique (« panne CODE surchauffe »)."""
    modele = ModeleMesures(faire_borne(), seed=47)
    modele.demarrer_usure_demo()
    modele.injecter_surchauffe(SURCHAUFFE_DEFAUT_C)

    assert temperature_stable(modele, 120) > 90.0


# ------------------------------------------------------------
# Sessions successives et compteur
# ------------------------------------------------------------

def test_sessions_successives_sans_remise_a_zero():
    modele = ModeleMesures(faire_borne(), seed=37)

    # Session 1
    modele.demarrer_session()
    start1 = modele.index_energie_wh
    for _ in range(20):
        modele.pas(30)
    stop1 = modele.index_energie_wh
    modele.arreter_session()

    # Repos : le compteur reste figé
    for _ in range(10):
        modele.pas(30)
    assert modele.index_energie_wh == stop1

    # Session 2 : repart de l'index courant, sans réinitialisation
    modele.demarrer_session()
    start2 = modele.index_energie_wh
    for _ in range(20):
        modele.pas(30)
    stop2 = modele.index_energie_wh

    assert start1 > 0   # index réel : le compteur ne part pas de 0 (voir test_redemarrage.py)
    assert stop1 > start1
    assert start2 == stop1
    assert stop2 > start2


# ------------------------------------------------------------
# Validation des paramètres numériques
# ------------------------------------------------------------

@pytest.mark.parametrize("valeur", [0, -5, -0.1])
def test_pas_refuse_duree_non_positive(valeur):
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(ValueError):
        modele.pas(valeur)


@pytest.mark.parametrize("valeur", [float("nan"), float("inf"), float("-inf")])
def test_pas_refuse_duree_non_finie(valeur):
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(ValueError):
        modele.pas(valeur)


def test_pas_refuse_type_non_numerique():
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(TypeError):
        modele.pas("30")


@pytest.mark.parametrize("valeur", [-1, -0.5])
def test_surchauffe_refuse_valeur_negative(valeur):
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(ValueError):
        modele.injecter_surchauffe(valeur)


@pytest.mark.parametrize("valeur", [float("nan"), float("inf")])
def test_surchauffe_refuse_valeur_non_finie(valeur):
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(ValueError):
        modele.injecter_surchauffe(valeur)


def test_surchauffe_refuse_type_non_numerique():
    modele = ModeleMesures(faire_borne(), seed=1)
    with pytest.raises(TypeError):
        modele.injecter_surchauffe("35")


@pytest.mark.parametrize("valeur", [0, -11, float("nan"), float("inf")])
def test_puissance_kw_invalide_refusee(valeur):
    with pytest.raises(ValueError):
        ModeleMesures(faire_borne(puissance_kw=valeur), seed=1)


def test_puissance_kw_type_non_numerique():
    with pytest.raises(TypeError):
        ModeleMesures(faire_borne(puissance_kw="22"), seed=1)


@pytest.mark.parametrize("valeur", [DT_MAX_S + 1, 1e9, 1e300])
def test_pas_refuse_duree_extreme_sans_modifier_l_etat(valeur):
    modele = ModeleMesures(faire_borne(), seed=1)
    modele.demarrer_session()
    modele.pas(30)  # un pas valide pour obtenir un état non trivial

    index_avant = modele.index_energie_wh
    temperature_avant = modele.temperature_c

    with pytest.raises(ValueError):
        modele.pas(valeur)

    # L'état interne doit être strictement inchangé après le rejet.
    assert modele.index_energie_wh == index_avant
    assert modele.temperature_c == temperature_avant
    assert math.isfinite(modele.temperature_c)


def test_dt_max_accepte_a_la_limite():
    modele = ModeleMesures(faire_borne(), seed=1)
    modele.demarrer_session()
    m = modele.pas(DT_MAX_S)  # exactement la borne : accepté
    assert math.isfinite(m.energie_wh)
    assert math.isfinite(m.temperature_c)


# ------------------------------------------------------------
# Puissances 11 et 22 kW, et les 15 bornes réelles
# ------------------------------------------------------------

@pytest.mark.parametrize("puissance_kw", [11, 22])
def test_charge_coherente_selon_puissance(puissance_kw):
    borne = faire_borne(puissance_kw=puissance_kw)
    modele = ModeleMesures(borne, seed=51)
    modele.demarrer_session()

    puissance_max = puissance_kw * 1000
    for _ in range(20):
        m = modele.pas(30)
        assert 0.0 < m.puissance_w <= puissance_max
        assert m.courant_a > 0.0
        reconstruit = NB_PHASES * m.tension_v * m.courant_a
        assert abs(m.puissance_w - reconstruit) <= tolerance_electrique(m.tension_v)

    # La puissance de charge reflète l'ordre de grandeur de la borne.
    assert m.puissance_w > puissance_max * 0.5


def test_toutes_les_bornes_de_config():
    assert len(BORNES) == 15
    for borne in BORNES:
        modele = ModeleMesures(borne, seed=hash(borne.code) & 0xFFFF)
        puissance_max = borne.puissance_kw * 1000

        modele.demarrer_session()
        precedent = modele.index_energie_wh
        for _ in range(20):  # 10 min de charge
            m = modele.pas(30)
            assert 0.0 < m.puissance_w <= puissance_max
            assert m.energie_wh >= precedent
            precedent = m.energie_wh
            assert TENSION_MIN_V <= m.tension_v <= TENSION_MAX_V
            reconstruit = NB_PHASES * m.tension_v * m.courant_a
            assert abs(m.puissance_w - reconstruit) <= tolerance_electrique(m.tension_v)


# ------------------------------------------------------------
# Cohérence globale sur 10 minutes (20 pas de 30 s)
# ------------------------------------------------------------

def test_coherence_sur_dix_minutes():
    borne = faire_borne(puissance_kw=22)
    modele = ModeleMesures(borne, seed=43)
    modele.demarrer_session()

    puissance_max = borne.puissance_kw * 1000
    precedent = modele.index_energie_wh

    for _ in range(20):  # 20 × 30 s = 10 min
        m = modele.pas(30)

        assert isinstance(m.energie_wh, int)
        assert m.energie_wh >= precedent
        precedent = m.energie_wh

        assert 0.0 < m.puissance_w <= puissance_max
        assert m.courant_a > 0.0
        assert TENSION_MIN_V <= m.tension_v <= TENSION_MAX_V

        reconstruit = NB_PHASES * m.tension_v * m.courant_a
        assert abs(m.puissance_w - reconstruit) <= tolerance_electrique(m.tension_v)

        assert math.isfinite(m.temperature_c)
        assert m.temperature_c > T_AMBIANT_C
