"""Lance les bornes simulées VoltCare contre le serveur central (VC-74).

Prérequis : Mosquitto démarré (docker compose up -d) et le serveur central
lancé dans un autre terminal (python csms.py).

Exemples, depuis le dossier simulator :
    python main.py                      # les 15 bornes
    python main.py --bornes 3           # MRK-001, MRK-002, MRK-003
    python main.py --codes MRK-001 CAS-002
"""

import argparse
import asyncio
import logging
import os
import re
import signal
import threading
from pathlib import Path

from borne import Borne, lancer_borne
from config import BORNES, validate_configuration
from sessions_actives import SessionsActives

DATA_DIR = Path(__file__).resolve().parent / "data"

LOG = logging.getLogger("voltcare")

# Délai maximal global de l'arrêt propre (VC-82 phase 3) : évite de rester
# bloqué indéfiniment si le CSMS ne répond plus.
ARRET_TIMEOUT_S = float(os.getenv("ARRET_TIMEOUT_S", "8"))

# Commande « recharge » (VC-101, démo du portail client).
FORMAT_BADGE = re.compile(r"[A-Z0-9][A-Z0-9-]{2,19}")   # même règle que la page « Mon compte »
DUREE_RECHARGE_CONSOLE_MIN = 2.0
_TACHES_CONSOLE: set[asyncio.Task] = set()   # garde une référence aux recharges lancées


def choisir_bornes(nombre: int | None, codes: list[str] | None):
    if codes:
        inconnus = set(codes) - {b.code for b in BORNES}
        if inconnus:
            raise SystemExit(f"Codes inconnus : {', '.join(sorted(inconnus))}")
        return [b for b in BORNES if b.code in codes]
    return BORNES[:nombre] if nombre else list(BORNES)

async def _executer_commande(bornes: dict[str, Borne], elements: list[str],
                             arret: asyncio.Event) -> None:
    """Exécute une commande de la console VC-76. `quitter` déclenche l'arrêt propre."""
    from pannes import injecter_panne

    action = elements[0].lower()

    if action == "quitter":
        print("Arrêt du simulateur…")
        arret.set()
        return

    if action == "etat":
        print("\n--- État des 15 bornes ---")
        for config in BORNES:
            borne = bornes.get(config.code)
            if borne is None:
                print(f"{config.code} : Non connectée")
            else:
                print(f"{config.code} : {borne.statut} / {borne.code_erreur}")
        print()
        return

    if action == "panne":
        if len(elements) != 3:
            print("Usage : panne CODE surchauffe|CODE_ERREUR")
            return
        code, type_panne = elements[1], elements[2]
        borne = bornes.get(code)
        if borne is None:
            print(f"Borne {code} non connectée.")
            return
        try:
            await injecter_panne(borne, type_panne)
            print(f"Panne demandée sur {code} : {type_panne}")
        except ValueError as erreur:
            print(f"Erreur : {erreur}")
        return

    if action == "reparer":
        if len(elements) != 2:
            print("Usage : reparer CODE")
            return
        code = elements[1]
        borne = bornes.get(code)
        if borne is None:
            print(f"Borne {code} non connectée.")
            return
        await borne.reparer()
        print(f"Réparation demandée sur {code}.")
        return

    if action == "recharge":
        if len(elements) not in (3, 4):
            print("Usage : recharge CODE BADGE [MINUTES]   (ex. recharge MRK-002 CLI-0042 2)")
            return
        code, badge = elements[1], elements[2].upper()
        if not FORMAT_BADGE.fullmatch(badge):
            print("Badge invalide : 3 à 20 caractères, lettres, chiffres et tirets (ex. CLI-0042).")
            return
        try:
            minutes = float(elements[3]) if len(elements) == 4 else DUREE_RECHARGE_CONSOLE_MIN
        except ValueError:
            minutes = -1.0
        if not 0.5 <= minutes <= 120:
            print("Durée invalide : entre 0.5 et 120 minutes.")
            return
        borne = bornes.get(code)
        if borne is None:
            print(f"Borne {code} non connectée.")
            return
        if borne.transaction_id is not None or borne.en_panne:
            print(f"Borne {code} occupée ou en panne : choisir une autre borne (commande « etat »).")
            return
        tache = asyncio.create_task(borne.recharger_avec_badge(badge, minutes * 60))
        _TACHES_CONSOLE.add(tache)
        tache.add_done_callback(_TACHES_CONSOLE.discard)
        print(f"Recharge lancée sur {code} avec le badge {badge} pendant {minutes:g} min.")
        return

    if action == "usure":
        arret_usure = len(elements) == 3 and elements[2].lower() == "stop"
        if len(elements) not in (2, 3) or (len(elements) == 3 and not arret_usure):
            print("Usage : usure CODE  |  usure CODE stop")
            return
        code = elements[1]
        borne = bornes.get(code)
        if borne is None:
            print(f"Borne {code} non connectée.")
            return
        if arret_usure:
            borne.mesures.arreter_usure_demo()
            print(f"Usure arrêtée sur {code} : la température redescend.")
        else:
            borne.mesures.demarrer_usure_demo()
            print(
                f"Usure activée sur {code} : température maintenue vers 63-64 °C, sans panne. "
                f"Le score de risque monte au calcul de HH:05 qui suit la prochaine heure pleine. "
                f"Arrêt : « reparer {code} » ou « usure {code} stop »."
            )
        return

    print("Commande inconnue. Utilise : panne, recharge, usure, reparer, etat ou quitter.")


async def console_commandes(bornes: dict[str, Borne], arret: asyncio.Event) -> None:
    """Console interactive de gestion des pannes (VC-76).

    La lecture clavier se fait dans un thread *daemon* (pour ne jamais bloquer la
    sortie du processus) et est mise en concurrence avec `arret` : un Ctrl+C
    (signal) comme la commande `quitter` terminent la console proprement.
    """
    print("\n=== Console VoltCare — VC-76 ===")
    print("Commandes disponibles :")
    print("  panne CODE surchauffe")
    print("  panne CODE CODE_ERREUR")
    print("  recharge CODE BADGE [MINUTES]  (session immédiate avec ce badge, 2 min par défaut)")
    print("  usure CODE        (chauffe sous le seuil de panne : le score de risque monte)")
    print("  usure CODE stop")
    print("  reparer CODE")
    print("  etat")
    print("  quitter\n")

    lignes: asyncio.Queue[str] = asyncio.Queue()
    boucle = asyncio.get_running_loop()

    def lecteur() -> None:
        while not arret.is_set():
            try:
                ligne = input("VoltCare> ")
            except (EOFError, OSError):
                boucle.call_soon_threadsafe(arret.set)
                return
            boucle.call_soon_threadsafe(lignes.put_nowait, ligne)

    threading.Thread(target=lecteur, name="console-input", daemon=True).start()

    tache_arret = asyncio.create_task(arret.wait())
    try:
        while not arret.is_set():
            tache_ligne = asyncio.create_task(lignes.get())
            await asyncio.wait({tache_ligne, tache_arret}, return_when=asyncio.FIRST_COMPLETED)
            if arret.is_set():
                tache_ligne.cancel()
                return
            elements = tache_ligne.result().split()
            if elements:
                await _executer_commande(bornes, elements, arret)
    finally:
        tache_arret.cancel()


async def lancer(configs, bornes: dict[str, Borne], seed: int | None = None) -> None:
    arret = asyncio.Event()

    boucle = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            boucle.add_signal_handler(sig, arret.set)
        except (NotImplementedError, RuntimeError):
            pass  # plateformes sans add_signal_handler : repli sur KeyboardInterrupt

    sessions = SessionsActives(DATA_DIR)   # reprise des sessions après arrêt complet

    taches = [
        asyncio.create_task(
            lancer_borne(
                config, bornes,
                seed=None if seed is None else seed + i,
                arret=arret,
                sessions=sessions,
            )
        )
        for i, config in enumerate(configs)
    ]
    tache_console = asyncio.create_task(console_commandes(bornes, arret))

    try:
        await arret.wait()  # Ctrl+C (signal) ou commande « quitter »
    finally:
        arret.set()
        LOG.info("Arrêt propre : clôture des sessions actives et passage Unavailable…")
        # Les bornes exécutent leur extinction dans demarrer ; l'attente est bornée.
        _, pendantes = await asyncio.wait(taches, timeout=ARRET_TIMEOUT_S)
        for tache in pendantes:
            LOG.warning("Arrêt : une borne n'a pas terminé dans les %ss, annulation", ARRET_TIMEOUT_S)
            tache.cancel()
        tache_console.cancel()
        await asyncio.gather(*taches, tache_console, return_exceptions=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Simulateur de bornes VoltCare (OCPP 1.6)")
    parser.add_argument("--bornes", type=int, help="nombre de bornes à lancer (dans l'ordre)")
    parser.add_argument("--codes", nargs="+", help="codes précis, ex. MRK-001 CAS-002")
    parser.add_argument("--seed", type=int, help="graine aléatoire (simulation reproductible)")
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("ocpp").setLevel(logging.WARNING)   # la bibliothèque logge chaque trame
    validate_configuration()

    configs = choisir_bornes(args.bornes, args.codes)
    bornes: dict[str, Borne] = {}
    logging.getLogger("voltcare").info("Lancement de %d bornes", len(configs))

    try:
        asyncio.run(lancer(configs, bornes, args.seed))
    except KeyboardInterrupt:
        logging.getLogger("voltcare").info("Arrêt du simulateur")


if __name__ == "__main__":
    main()
