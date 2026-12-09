"""Modèle physique des mesures d'une borne (VC-75).

Ce module est purement physique : il ne contient aucune logique MQTT, OCPP,
session réseau ni statut de panne. Il produit, pas de temps après pas de temps,
des mesures cohérentes (énergie, puissance, tension, courant, température) que
`borne.py` (VC-74) transforme en MeterValues OCPP.

Voir la fiche de conception : docs/simulateur/VC-75(VC-33)_safia_mesures.md
"""

import math
import random
from dataclasses import dataclass
from datetime import date, datetime

from config import BorneConfig


# ============================================================
# HYPOTHÈSES DE SIMULATION (paramètres centralisés)
# ============================================================

# Réseau triphasé, cos phi supposé égal à 1.
TENSION_NOMINALE_V = 230.0
TENSION_SIGMA_V = 2.0
TENSION_MIN_V = 220.0
TENSION_MAX_V = 240.0
NB_PHASES = 3
FACTEUR_PUISSANCE = 1.0

# Thermique : modèle du premier ordre vers une température d'équilibre.
T_AMBIANT_C = 25.0
TAU_THERMIQUE_S = 240.0
K_ECHAUFFEMENT_C = 35.0
COEFF_VIEILLISSEMENT_C_PAR_MOIS = 0.1

# Charge : fraction de la puissance max visée, avec un léger bruit relatif.
FACTEUR_CHARGE = 0.95
CHARGE_SIGMA = 0.02

# Surchauffe injectable (supplément de température d'équilibre, en °C).
SURCHAUFFE_DEFAUT_C = 35.0

# Usure de démonstration (commande console « usure CODE ») : la borne chauffe
# juste SOUS le seuil de panne thermique (65 °C, pannes.SEUIL_TEMPERATURE_C),
# comme dans les heures qui précèdent une vraie panne. C'est la zone que le
# modèle d'IA a appris à reconnaître : maximum horaire entre 63 et 65 °C.
#  - au repos, la température d'équilibre est portée à USURE_DEMO_REPOS_C ;
#  - en charge, une borne usée réduit d'elle-même son échauffement (protection
#    thermique) : l'équilibre est plafonné à USURE_DEMO_PLAFOND_C ;
#  - la tension devient instable (USURE_DEMO_INSTABILITE_V).
# Le plafond ne s'applique pas à la surchauffe injectée (« panne CODE
# surchauffe ») : une borne usée peut toujours tomber en panne thermique.
USURE_DEMO_REPOS_C = 63.5
USURE_DEMO_PLAFOND_C = 64.5
USURE_DEMO_INSTABILITE_V = 8.0

# Durée maximale d'un pas : garde-fou contre les débordements de l'énergie
# accumulée pour des durées extrêmes (24 h, largement au-delà des 30 s nominales).
DT_MAX_S = 86400.0


# ============================================================
# MESURE
# ============================================================

@dataclass(frozen=True)
class Mesure:
    """Cinq valeurs physiques d'un instant, sans métadonnée réseau.

    L'horodatage, le connecteur et le transaction_id sont ajoutés par borne.py.
    """

    energie_wh: int        # index compteur cumulatif (troncature de la valeur interne)
    puissance_w: float     # 1 décimale ; 0.0 au repos
    tension_v: float       # 1 décimale
    courant_a: float       # 2 décimales ; 0.0 au repos
    temperature_c: float   # 1 décimale


# ============================================================
# OUTILS INTERNES
# ============================================================

def _borner(valeur: float, minimum: float, maximum: float) -> float:
    return max(minimum, min(maximum, valeur))


def _valider_nombre(valeur, nom: str, *, positif_strict: bool) -> float:
    """Valide un paramètre numérique (type, finitude, signe)."""
    if isinstance(valeur, bool) or not isinstance(valeur, (int, float)):
        raise TypeError(f"{nom} doit être un nombre, reçu {type(valeur).__name__}.")
    if not math.isfinite(valeur):
        raise ValueError(f"{nom} doit être fini (reçu {valeur!r}).")
    if positif_strict and valeur <= 0:
        raise ValueError(f"{nom} doit être strictement positif (reçu {valeur!r}).")
    if not positif_strict and valeur < 0:
        raise ValueError(f"{nom} doit être positif ou nul (reçu {valeur!r}).")
    return float(valeur)


def _index_initial_wh(puissance_max_w: float, mise_en_service: date,
                      maintenant: datetime | None = None) -> float:
    """Index de départ du compteur d'énergie (Wh).

    Un vrai compteur ne revient jamais à zéro. On part de l'énergie que la
    borne aurait délivrée à puissance maximale depuis sa mise en service :
    la simulation ne peut jamais dépasser la puissance maximale, donc après
    un redémarrage l'index repart toujours au-dessus de sa dernière valeur.
    """
    # Arrondi à la seconde : deux modèles créés au même instant (ex. même seed)
    # partent exactement du même index, sinon les microseconnes d'écart
    # donnent parfois 1 Wh de différence après arrondi.
    maintenant = (maintenant or datetime.now()).replace(microsecond=0)
    debut = datetime.combine(mise_en_service, datetime.min.time())
    heures = max(0.0, (maintenant - debut).total_seconds() / 3600.0)
    return puissance_max_w * heures


def _age_mois(mise_en_service: date, reference: date | None = None) -> int:
    """Nombre de mois écoulés depuis la mise en service (borné à 0).

    `reference` permet d'ancrer le calcul sur une date fixe (générateur
    d'historique déterministe, VC-89) ; par défaut la date du jour est utilisée.
    """
    today = reference or date.today()
    mois = (today.year - mise_en_service.year) * 12 + (today.month - mise_en_service.month)
    return max(0, mois)


# ============================================================
# MODÈLE PHYSIQUE
# ============================================================

class ModeleMesures:
    """Moteur de simulation physique d'une borne.

    Chaque instance possède son propre générateur aléatoire : à seed identique,
    la suite de mesures est reproductible et indépendante des autres instances.
    """

    def __init__(self, borne: BorneConfig, *, seed: int | None = None,
                 maintenant: datetime | None = None) -> None:
        self._borne = borne
        self._rng = random.Random(seed)

        puissance_kw = _valider_nombre(
            borne.puissance_kw, "borne.puissance_kw", positif_strict=True
        )
        self._puissance_max_w = puissance_kw * 1000.0

        # Horloge de référence : par défaut l'instant réel, mais le générateur
        # d'historique (VC-89) injecte une date fixe pour garantir des mesures
        # reproductibles indépendamment du jour d'exécution.
        reference = maintenant.date() if maintenant else None

        # Supplément thermique dû au vieillissement, fixé à la création.
        self._vieillissement_c = (
            _age_mois(borne.date_mise_en_service, reference) * COEFF_VIEILLISSEMENT_C_PAR_MOIS
        )

        # Compteur d'énergie cumulatif : conservé en float pour éviter la dérive
        # due à la troncature, exposé en entier Wh. Il ne part pas de 0 pour
        # ne jamais « reculer » après un redémarrage du simulateur.
        self._energie_wh_float = _index_initial_wh(
            self._puissance_max_w, borne.date_mise_en_service, maintenant
        )

        self._en_charge = False
        self._surchauffe_c = 0.0

        # Effets de l'usure (générateur d'historique VC-89/VC-91 uniquement) :
        # nuls par défaut, le simulateur temps réel n'est donc pas modifié.
        self._degradation_c = 0.0
        self._instabilite_v = 0.0
        # Plafond de la température d'équilibre (hors surchauffe) : None = aucun.
        self._plafond_c: float | None = None

        # Au repos, la température d'équilibre est l'ambiant + vieillissement.
        self._temperature_c = T_AMBIANT_C + self._vieillissement_c

    # --------------------------------------------------------
    # Lecture d'état (sans faire avancer le temps)
    # --------------------------------------------------------

    @property
    def index_energie_wh(self) -> int:
        """Valeur courante du compteur cumulatif, en entier Wh (troncature)."""
        return int(self._energie_wh_float)

    @property
    def en_charge(self) -> bool:
        return self._en_charge

    @property
    def temperature_c(self) -> float:
        return round(self._temperature_c, 1)

    # --------------------------------------------------------
    # Cycle de session (piloté par borne.py)
    # --------------------------------------------------------

    def demarrer_session(self) -> None:
        """Passe du repos à la charge. Ne remet jamais le compteur à zéro."""
        self._en_charge = True

    def arreter_session(self) -> None:
        """Repasse au repos : puissance et courant retombent à 0 au pas suivant."""
        self._en_charge = False

    # --------------------------------------------------------
    # Surchauffe (levier pour VC-76)
    # --------------------------------------------------------

    def injecter_surchauffe(self, intensite_c: float = SURCHAUFFE_DEFAUT_C) -> None:
        """Ajoute un supplément de température d'équilibre (montée progressive)."""
        self._surchauffe_c = _valider_nombre(
            intensite_c, "intensite_c", positif_strict=False
        )

    def arreter_surchauffe(self) -> None:
        """Annule le supplément : la température redescend progressivement."""
        self._surchauffe_c = 0.0

    # --------------------------------------------------------
    # Usure (utilisée par le générateur d'historique)
    # --------------------------------------------------------

    def regler_usure(self, degradation_c: float, instabilite_v: float) -> None:
        """Applique les signes avant-coureurs d'une panne.

        `degradation_c` : supplément de température d'équilibre (°C), qui monte
        progressivement avec l'usure ; `instabilite_v` : dispersion et baisse
        supplémentaires de la tension (V). Mettre 0 et 0 pour une borne saine.
        """
        self._degradation_c = _valider_nombre(
            degradation_c, "degradation_c", positif_strict=False
        )
        self._instabilite_v = _valider_nombre(
            instabilite_v, "instabilite_v", positif_strict=False
        )

    def demarrer_usure_demo(self) -> None:
        """Usure de démonstration : chauffe juste sous le seuil de panne (voir USURE_DEMO_*)."""
        degradation_c = max(0.0, USURE_DEMO_REPOS_C - (T_AMBIANT_C + self._vieillissement_c))
        self.regler_usure(degradation_c, USURE_DEMO_INSTABILITE_V)
        self._plafond_c = USURE_DEMO_PLAFOND_C

    def arreter_usure_demo(self) -> None:
        """Fin de l'usure (réparation) : la température redescend progressivement."""
        self.regler_usure(0.0, 0.0)
        self._plafond_c = None

    @property
    def usure_demo_active(self) -> bool:
        return self._plafond_c is not None

    # --------------------------------------------------------
    # Avance du temps (déterministe)
    # --------------------------------------------------------

    def pas(self, dt_s: float = 30.0) -> Mesure:
        """Avance la simulation de dt_s secondes et renvoie l'état physique.

        La validation est faite avant toute mutation : une entrée invalide
        (nulle, négative, non finie ou au-delà de DT_MAX_S) laisse l'état
        interne inchangé.
        """
        dt_s = _valider_nombre(dt_s, "dt_s", positif_strict=True)
        if dt_s > DT_MAX_S:
            raise ValueError(
                f"dt_s dépasse la durée maximale autorisée ({DT_MAX_S} s)."
            )

        tension_v = round(
            _borner(
                self._rng.gauss(
                    TENSION_NOMINALE_V - 0.5 * self._instabilite_v,
                    TENSION_SIGMA_V + self._instabilite_v,
                ),
                TENSION_MIN_V,
                TENSION_MAX_V,
            ),
            1,
        )

        if self._en_charge:
            cible = self._puissance_max_w * FACTEUR_CHARGE
            puissance_brute = cible * (1.0 + self._rng.gauss(0.0, CHARGE_SIGMA))
            puissance_w = round(_borner(puissance_brute, 0.0, self._puissance_max_w), 1)
        else:
            puissance_w = 0.0

        # Le courant est dérivé de la puissance et de la tension rapportées, pour
        # préserver la cohérence P ≈ NB_PHASES × U × I malgré les arrondis.
        if puissance_w > 0.0:
            courant_a = round(
                puissance_w / (NB_PHASES * tension_v * FACTEUR_PUISSANCE), 2
            )
        else:
            courant_a = 0.0

        # Énergie : accumulation en float à partir de la puissance rapportée.
        self._energie_wh_float += puissance_w * dt_s / 3600.0

        # Température : relaxation du premier ordre vers l'équilibre.
        ratio_charge = puissance_w / self._puissance_max_w
        t_eq = (
            T_AMBIANT_C
            + K_ECHAUFFEMENT_C * ratio_charge
            + self._vieillissement_c
            + self._degradation_c
        )
        if self._plafond_c is not None:
            t_eq = min(t_eq, self._plafond_c)
        t_eq += self._surchauffe_c
        alpha = 1.0 - math.exp(-dt_s / TAU_THERMIQUE_S)
        self._temperature_c += (t_eq - self._temperature_c) * alpha

        return Mesure(
            energie_wh=int(self._energie_wh_float),
            puissance_w=puissance_w,
            tension_v=tension_v,
            courant_a=courant_a,
            temperature_c=round(self._temperature_c, 1),
        )
