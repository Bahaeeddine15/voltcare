"""Générateur d'historique déterministe pour l'IA VoltCare (VC-89).

Produit 30 jours d'historique pour les 15 bornes de `config.py` sous la forme
de fichiers CSV quotidiens (`historique_AAAA-MM-JJ.csv`), au format exact
consommé par VC-90.

Contrairement au simulateur temps réel (`main.py`), ce module ne touche ni au
réseau, ni au CSMS, ni à MQTT : il avance une horloge *virtuelle* par pas de
30 s et réutilise directement le modèle physique (`mesures.ModeleMesures`) et la
couche d'écriture CSV (`historique.py`). Toute l'aléa provient d'un générateur
unique ensemencé par `--seed` : à seed identique, et grâce à une date de
référence fixe, les fichiers produits sont identiques quel que soit le jour
d'exécution.

Usage :
    python generer_historique.py --sortie data/dataset_vc89 --seed 42
"""

import argparse
import random
import sys
import uuid

from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import historique

from config import build_bornes
from mesures import ModeleMesures, _age_mois
from pannes import (
    CODES_PANNES_ALEATOIRES,
    INTENSITE_SURCHAUFFE_C,
    SEUIL_TEMPERATURE_C,
)


# ============================================================
# PARAMÈTRES DE GÉNÉRATION (déterministes, indépendants du .env)
# ============================================================

# Date de fin FIXE de la fenêtre : garantit des noms de fichiers et des mesures
# reproductibles quel que soit le jour d'exécution (exigence VC-89).
DATE_FIN_DEFAUT = date(2026, 12, 1)
NB_JOURS_DEFAUT = 30

# Pas de la simulation : cadence des MeterValues du contrat MQTT (§3).
PAS_S = 30.0

# Cycle de session (en secondes), repris des valeurs par défaut de borne.py mais
# figées ici pour ne pas dépendre du .env (déterminisme).
PAUSE_MIN_S = 120
PAUSE_MAX_S = 900
SESSION_MIN_S = 600
SESSION_MAX_S = 2700

# Réparation d'une borne en panne : entre 30 min et 4 h.
REPARATION_MIN_S = 1800
REPARATION_MAX_S = 14400

# Badges clients de démo (donnees-demo.apex) et probabilité d'un badge inconnu.
BADGES_CLIENTS = ("CLI-0001", "CLI-0002", "CLI-0003")
PROBA_BADGE_INCONNU = 0.1

# Fréquence des pannes (réglable avec --proba-surchauffe / --proba-panne).
# Valeurs par défaut : environ une panne par borne tous les 4 jours, soit
# ~24 % de lignes « panne dans les 24 h » dans le dataset de VC-90 (30 jours,
# seed 42). Les anciennes valeurs (0.08 / 0.0002) donnaient 2 à 3 pannes par
# borne et par jour et un dataset positif à 96,7 %, inutilisable pour
# l'entraînement (VC-91).
PROBA_SURCHAUFFE_SESSION = 0.006   # part des sessions démarrant en surchauffe
PROBA_PANNE_TICK = 0.000016        # panne aléatoire directe, par pas de 30 s en charge

# Usure (VC-91) : sans elle, les pannes tombaient au hasard et aucun indicateur
# ne permettait de les anticiper (ROC AUC ≈ 0,5). Chaque borne s'use avec le
# temps, plus vite si elle est ancienne et quand elle charge ; la réparation la
# remet presque à neuf. Une borne usée :
#   - chauffe davantage (jusqu'à +DEGRADATION_MAX_C °C) : en charge, elle finit
#     par dépasser SEUIL_TEMPERATURE_C et tombe en panne HighTemperature, après
#     plusieurs jours de températures en hausse (signe avant-coureur) ;
#   - a une tension plus instable et plus basse (jusqu'à ±INSTABILITE_MAX_V V) ;
#   - a plus de risques de surchauffe brutale et de panne aléatoire.
USURE_JOURS_REFERENCE = 8.0    # jours pour qu'une borne de 2 ans passe de 0 à 1
DEGRADATION_MAX_C = 12.0       # supplément thermique à usure = 1
INSTABILITE_MAX_V = 6.0        # tension : sigma +6 V et moyenne -3 V à usure = 1
#
# Réglage retenu après comparaison (30 jours, modèle de VC-91 inchangé) :
# ROC AUC sur la période de test 0,81 (seed 42), 0,83 (seed 7), 0,87 (seed 123),
# contre 0,44 sans usure ; ~120 pannes en 30 jours, ~26 % de lignes positives.
USURE_MAX = 1.5

# Raisons d'arrêt normales d'une session.
RAISONS_NORMALES = ("Local", "EVDisconnected")


# Phases internes d'une borne simulée.
_REPOS = "repos"
_CHARGE = "charge"
_PANNE = "panne"

# Types dont le schéma contractuel exige `connecteur_id` (contrat §5 ; session/stop
# ne le porte pas). Ajouté à l'émission pour rester conforme aux schémas MQTT.
_TYPES_AVEC_CONNECTEUR = frozenset({"status", "session/start", "meter"})
CONNECTEUR = 1


def _horodatage(instant: datetime) -> str:
    """Formate un instant UTC comme le simulateur (ISO 8601, suffixe Z)."""
    return (
        instant.astimezone(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


def _uuid4(rng: random.Random) -> str:
    """UUID v4 déterministe tiré d'un RNG dédié (conforme au contrat message_id).

    Le flux est séparé de l'aléa métier : il n'influence ni la physique ni les
    transitions, donc le contenu des CSV reste identique à seed fixe.
    """
    return str(uuid.UUID(int=rng.getrandbits(128), version=4))


def _compter_lignes_donnees(sortie: Path) -> int:
    """Compte les lignes de données écrites (hors en-tête) dans tous les CSV."""
    total = 0
    for chemin in sorted(sortie.glob("historique_*.csv")):
        with chemin.open(encoding="utf-8", newline="") as fichier:
            nb_lignes = sum(1 for _ in fichier)
        total += max(0, nb_lignes - 1)  # retire la ligne d'en-tête
    return total


class _BorneSimulee:
    """État et logique métier d'une borne sur la fenêtre simulée.

    Reproduit les transitions de `borne.py` (sessions, surchauffe, panne,
    réparation) de façon synchrone et déterministe, sur une grille de 30 s.
    """

    def __init__(self, config, rng: random.Random, debut: datetime, *,
                 proba_surchauffe: float = PROBA_SURCHAUFFE_SESSION,
                 proba_panne: float = PROBA_PANNE_TICK) -> None:
        self.config = config
        self.code = config.code
        self._rng = rng
        self._proba_surchauffe = proba_surchauffe
        self._proba_panne = proba_panne
        # ModeleMesures raisonne en datetime naïf (comme datetime.now()) ; on lui
        # fournit l'ancre sans fuseau pour rester cohérent avec son modèle.
        self.mesures = ModeleMesures(config, seed=rng.randint(0, 2**31 - 1),
                                     maintenant=debut.replace(tzinfo=None))

        # Usure initiale et vitesse d'usure propres à la borne : les bornes
        # anciennes s'usent plus vite (l'âge devient un indicateur utile).
        age_mois = _age_mois(config.date_mise_en_service, debut.date())
        self._vitesse_usure = (
            (age_mois / 24.0) * rng.uniform(0.7, 1.3)
            / (USURE_JOURS_REFERENCE * 86400.0)
        )
        self._usure = rng.uniform(0.0, 0.6)
        self._appliquer_usure()

        self.phase = _REPOS
        self.transaction_id: int | None = None
        self.id_tag: str | None = None
        self._surchauffe = False

        # Compteur de transaction propre à la borne, globalement unique.
        self._prochain_tid = (int(config.code[-3:]) + 1) * 1_000_000
        self._ville_offset = {"MRK": 0, "CAS": 300_000, "RBT": 600_000}.get(
            config.ville, 0
        )
        self._prochain_tid += self._ville_offset

        # Temps restant (en secondes) avant la prochaine transition.
        self._pause_restante = rng.uniform(PAUSE_MIN_S, PAUSE_MAX_S)
        self._session_restante = 0.0
        self._reparation_restante = 0.0

        # Compteurs de statistiques (pour le compte rendu et les tests).
        self.stats = {
            "sessions": 0,
            "surchauffes": 0,
            "pannes": 0,
            "reparations": 0,
        }

    # --------------------------------------------------------
    # Usure
    # --------------------------------------------------------

    @property
    def usure(self) -> float:
        return self._usure

    def _appliquer_usure(self) -> None:
        self.mesures.regler_usure(
            DEGRADATION_MAX_C * self._usure ** 2,
            INSTABILITE_MAX_V * self._usure,
        )

    def _facteur_risque(self) -> float:
        """Multiplie les probabilités de panne : quasi nul si neuve, élevé si usée."""
        return 4.0 * self._usure ** 2

    def _user(self) -> None:
        en_charge = self.phase == _CHARGE
        self._usure = min(
            USURE_MAX,
            self._usure + self._vitesse_usure * PAS_S * (1.5 if en_charge else 0.5),
        )
        self._appliquer_usure()

    # --------------------------------------------------------
    # Transitions métier
    # --------------------------------------------------------

    def _choisir_badge(self) -> str:
        if self._rng.random() < PROBA_BADGE_INCONNU:
            return f"INCONNU-{self._rng.randint(1000, 9999)}"
        return self._rng.choice(BADGES_CLIENTS)

    def _demarrer_session(self) -> list[tuple[str, dict]]:
        self.transaction_id = self._prochain_tid
        self._prochain_tid += 1
        self.id_tag = self._choisir_badge()
        compteur_debut = self.mesures.index_energie_wh
        self.mesures.demarrer_session()

        # Certaines sessions démarrent en surchauffe : la température grimpe
        # jusqu'au seuil critique et déclenchera HighTemperature.
        if self._rng.random() < self._proba_surchauffe * self._facteur_risque():
            self.mesures.injecter_surchauffe(INTENSITE_SURCHAUFFE_C)
            self._surchauffe = True

        self._session_restante = self._rng.uniform(SESSION_MIN_S, SESSION_MAX_S)
        self.phase = _CHARGE
        self.stats["sessions"] += 1

        return [
            ("status", {"statut": "Preparing", "code_erreur": "NoError"}),
            ("session/start", {
                "transaction_id": self.transaction_id,
                "id_tag": self.id_tag,
                "compteur_debut_wh": compteur_debut,
            }),
            ("status", {"statut": "Charging", "code_erreur": "NoError"}),
        ]

    def _arreter_session_normale(self) -> list[tuple[str, dict]]:
        self.mesures.arreter_session()
        # Une surchauffe n'ayant pas atteint le seuil est levée à l'arrêt pour
        # ne pas laisser la borne « chaude » au repos.
        self.mesures.arreter_surchauffe()
        self._surchauffe = False
        compteur_fin = self.mesures.index_energie_wh
        raison = self._rng.choice(RAISONS_NORMALES)
        tid, id_tag = self.transaction_id, self.id_tag
        self.transaction_id = None
        self.id_tag = None

        self.phase = _REPOS
        self._pause_restante = self._rng.uniform(PAUSE_MIN_S, PAUSE_MAX_S)

        return [
            ("session/stop", {
                "transaction_id": tid,
                "id_tag": id_tag,
                "compteur_fin_wh": compteur_fin,
                "raison": raison,
            }),
            ("status", {"statut": "Finishing", "code_erreur": "NoError"}),
            ("status", {"statut": "Available", "code_erreur": "NoError"}),
        ]

    def _passer_en_panne(self, code_erreur: str) -> list[tuple[str, dict]]:
        evenements: list[tuple[str, dict]] = []

        if self.transaction_id is not None:
            self.mesures.arreter_session()
            compteur_fin = self.mesures.index_energie_wh
            evenements.append(("session/stop", {
                "transaction_id": self.transaction_id,
                "id_tag": self.id_tag,
                "compteur_fin_wh": compteur_fin,
                "raison": "EmergencyStop",
            }))
            self.transaction_id = None
            self.id_tag = None

        # Même logique que le correctif de passer_en_panne (VC-89) : la source
        # de surchauffe est coupée au basculement.
        self.mesures.arreter_surchauffe()
        self._surchauffe = False

        self.phase = _PANNE
        self._reparation_restante = self._rng.uniform(
            REPARATION_MIN_S, REPARATION_MAX_S
        )
        self.stats["pannes"] += 1
        if code_erreur == "HighTemperature":
            self.stats["surchauffes"] += 1

        evenements.append(
            ("status", {"statut": "Faulted", "code_erreur": code_erreur})
        )
        return evenements

    def _reparer(self) -> list[tuple[str, dict]]:
        # La réparation tient lieu de maintenance : la borne repart presque neuve.
        self._usure = self._rng.uniform(0.0, 0.15)
        self._appliquer_usure()
        self.phase = _REPOS
        self._pause_restante = self._rng.uniform(PAUSE_MIN_S, PAUSE_MAX_S)
        self.stats["reparations"] += 1
        return [("status", {"statut": "Available", "code_erreur": "NoError"})]

    # --------------------------------------------------------
    # Avance d'un pas de 30 s
    # --------------------------------------------------------

    def demarrage(self) -> list[tuple[str, dict]]:
        """Événements initiaux (boot + statut) au début de la fenêtre."""
        boot = {
            "code_station": self.config.station_code,
            "fabricant": self.config.fabricant,
            "modele": self.config.modele,
            "puissance_max_kw": self.config.puissance_kw,
        }
        if self.config.firmware is not None:
            boot["firmware"] = self.config.firmware
        return [
            ("boot", boot),
            ("status", {"statut": "Available", "code_erreur": "NoError"}),
        ]

    def pas(self) -> list[tuple[str, dict]]:
        """Avance la borne d'un pas et renvoie les événements de ce pas."""
        evenements: list[tuple[str, dict]] = []
        if self.phase != _PANNE:
            self._user()

        # 1) Progression des phases « sans mesure » (repos et panne).
        demarree_ce_pas = False
        if self.phase == _REPOS:
            self._pause_restante -= PAS_S
            if self._pause_restante <= 0:
                evenements += self._demarrer_session()
                demarree_ce_pas = True
        elif self.phase == _PANNE:
            self._reparation_restante -= PAS_S
            if self._reparation_restante <= 0:
                evenements += self._reparer()

        # 2) MeterValues à chaque pas (y compris au repos et en panne), comme la
        #    boucle de mesures du simulateur réel. `transaction_id` est toujours
        #    présent (null hors session) et `courant_a` fourni, conformément au
        #    schéma contractuel meter.
        mesure = self.mesures.pas(PAS_S)
        donnees_meter = {
            "transaction_id": self.transaction_id,
            "energie_wh": mesure.energie_wh,
            "puissance_w": mesure.puissance_w,
            "tension_v": mesure.tension_v,
            "courant_a": mesure.courant_a,
            "temperature_c": mesure.temperature_c,
        }
        evenements.append(("meter", donnees_meter))

        # 3) Conséquences en charge, évaluées après la mesure (comme
        #    surveiller_temperature dans la boucle réelle). La panne aléatoire
        #    n'est pas évaluée au pas de démarrage : une session interrompue
        #    porte ainsi toujours un start et un stop à des horodatages distincts
        #    (évite les sessions de durée nulle avec énergie transférée).
        if self.phase == _CHARGE:
            # Seuil franchi par surchauffe brutale OU par l'usure progressive.
            if mesure.temperature_c >= SEUIL_TEMPERATURE_C:
                evenements += self._passer_en_panne("HighTemperature")
            elif (not demarree_ce_pas
                  and self._rng.random() < self._proba_panne * self._facteur_risque()):
                evenements += self._passer_en_panne(
                    self._rng.choice(CODES_PANNES_ALEATOIRES)
                )
            else:
                self._session_restante -= PAS_S
                if self._session_restante <= 0:
                    evenements += self._arreter_session_normale()

        return evenements


def _preparer_sortie(sortie: Path) -> None:
    """Crée le répertoire de sortie et refuse d'écraser un historique existant."""
    if sortie.exists() and not sortie.is_dir():
        raise SystemExit(f"--sortie doit être un répertoire : {sortie}")

    existants = sorted(sortie.glob("historique_*.csv")) if sortie.exists() else []
    if existants:
        raise SystemExit(
            f"Le répertoire {sortie} contient déjà "
            f"{len(existants)} fichier(s) historique_*.csv. "
            "Choisissez un répertoire vide pour ne pas écraser de données."
        )

    sortie.mkdir(parents=True, exist_ok=True)


def generer(sortie, seed: int, *, nb_jours: int = NB_JOURS_DEFAUT,
            date_fin: date = DATE_FIN_DEFAUT,
            proba_surchauffe: float = PROBA_SURCHAUFFE_SESSION,
            proba_panne: float = PROBA_PANNE_TICK) -> dict:
    """Génère l'historique et renvoie des statistiques agrégées.

    `sortie` est un répertoire de fichiers CSV quotidiens. L'horloge virtuelle
    couvre `[date_fin - nb_jours, date_fin[`. La date de référence étant fixe,
    la sortie ne dépend que de `seed`, `nb_jours` et `date_fin`.
    """
    sortie = Path(sortie)
    _preparer_sortie(sortie)

    debut = datetime.combine(date_fin - timedelta(days=nb_jours),
                             datetime.min.time(), tzinfo=timezone.utc)
    fin = datetime.combine(date_fin, datetime.min.time(), tzinfo=timezone.utc)

    # Bornes ancrées sur une date de référence fixe (dates de mise en service et
    # physique reproductibles).
    bornes_config = build_bornes(reference=debut.date())

    rng_maitre = random.Random(seed)
    bornes = [
        _BorneSimulee(cfg, random.Random(rng_maitre.randint(0, 2**31 - 1)), debut,
                      proba_surchauffe=proba_surchauffe, proba_panne=proba_panne)
        for cfg in sorted(bornes_config, key=lambda b: b.code)
    ]

    # Flux d'aléa dédié aux message_id : séparé de l'aléa métier pour ne pas
    # altérer la physique ni les transitions (donc les CSV restent identiques à
    # seed fixe), tout en restant reproductible.
    rng_messages = random.Random(seed + 777)

    # Redirige l'écriture CSV vers le répertoire de sortie et aligne les
    # métadonnées (code_station, date_mise_en_service) sur les bornes ancrées.
    data_dir_prec = historique.DATA_DIR
    bornes_prec = historique.BORNES_PAR_CODE
    historique.DATA_DIR = sortie
    historique.BORNES_PAR_CODE = {b.code: b for b in bornes_config}

    compteur_message = 0

    def emettre(instant: datetime, borne: _BorneSimulee,
                evenements: list[tuple[str, dict]]) -> None:
        nonlocal compteur_message
        horodatage = _horodatage(instant)
        for type_message, donnees in evenements:
            message = {
                "version": "1.0",
                "message_id": _uuid4(rng_messages),
                "code_borne": borne.code,
                "horodatage": horodatage,
                **donnees,
            }
            if type_message in _TYPES_AVEC_CONNECTEUR:
                message["connecteur_id"] = CONNECTEUR
            compteur_message += 1
            topic = f"voltcare/bornes/{borne.code}/{type_message}"
            historique.enregistrer(topic, message)

    try:
        # Événements initiaux (boot + Available) au début de la fenêtre.
        for borne in bornes:
            emettre(debut, borne, borne.demarrage())

        instant = debut
        jour_courant = instant.date()
        while instant < fin:
            for borne in bornes:
                emettre(instant, borne, borne.pas())

            instant += timedelta(seconds=PAS_S)

            # Vide la file en fin de journée pour borner la mémoire ; l'ordre
            # chronologique global est garanti par l'itération croissante.
            if instant.date() != jour_courant:
                historique.attendre_ecriture()
                jour_courant = instant.date()

        historique.attendre_ecriture()
    finally:
        historique.fermer()
        historique.DATA_DIR = data_dir_prec
        historique.BORNES_PAR_CODE = bornes_prec

    # Garantie de complétude : le nombre de lignes réellement écrites doit égaler
    # le nombre d'événements générés. Le thread d'écriture de historique.py
    # journalise et ignore une écriture en échec ; sans ce contrôle, un dataset
    # tronqué pourrait être annoncé comme un succès. Les fichiers partiels sont
    # conservés pour diagnostic (aucune suppression).
    lignes_ecrites = _compter_lignes_donnees(sortie)
    if lignes_ecrites != compteur_message:
        raise RuntimeError(
            f"Dataset incomplet : {lignes_ecrites} lignes écrites pour "
            f"{compteur_message} événements générés "
            f"({compteur_message - lignes_ecrites} perdue(s)). "
            f"Fichiers partiels conservés dans {sortie} pour diagnostic."
        )

    stats = {
        "bornes": len(bornes),
        "jours": nb_jours,
        "debut": debut.date().isoformat(),
        "fin": (fin.date() - timedelta(days=1)).isoformat(),
        "messages": compteur_message,
        "sessions": sum(b.stats["sessions"] for b in bornes),
        "surchauffes": sum(b.stats["surchauffes"] for b in bornes),
        "pannes": sum(b.stats["pannes"] for b in bornes),
        "reparations": sum(b.stats["reparations"] for b in bornes),
    }
    return stats


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Génère un historique CSV déterministe (15 bornes, 30 jours)."
    )
    parser.add_argument(
        "--sortie", default="data/dataset_vc89",
        help="Répertoire des CSV quotidiens (doit être vide d'historique_*.csv).",
    )
    parser.add_argument(
        "--seed", type=int, default=42,
        help="Graine du générateur aléatoire (reproductibilité).",
    )
    parser.add_argument(
        "--jours", type=int, default=NB_JOURS_DEFAUT,
        help=f"Nombre de jours à générer (défaut {NB_JOURS_DEFAUT}).",
    )
    parser.add_argument(
        "--proba-surchauffe", type=float, default=PROBA_SURCHAUFFE_SESSION,
        help="Part des sessions qui démarrent en surchauffe "
             f"(défaut {PROBA_SURCHAUFFE_SESSION}).",
    )
    parser.add_argument(
        "--proba-panne", type=float, default=PROBA_PANNE_TICK,
        help="Probabilité d'une panne aléatoire par pas de 30 s en charge "
             f"(défaut {PROBA_PANNE_TICK}).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        stats = generer(args.sortie, args.seed, nb_jours=args.jours,
                        proba_surchauffe=args.proba_surchauffe,
                        proba_panne=args.proba_panne)
    except RuntimeError as erreur:
        print(f"ÉCHEC : {erreur}", file=sys.stderr)
        return 1

    print(f"Historique généré dans {args.sortie} (seed={args.seed}) :")
    print(f"  bornes        : {stats['bornes']}")
    print(f"  période       : {stats['debut']} → {stats['fin']} "
          f"({stats['jours']} jours)")
    print(f"  messages      : {stats['messages']:,}")
    print(f"  sessions      : {stats['sessions']:,}")
    print(f"  surchauffes   : {stats['surchauffes']:,}")
    print(f"  pannes        : {stats['pannes']:,}")
    print(f"  réparations   : {stats['reparations']:,}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
