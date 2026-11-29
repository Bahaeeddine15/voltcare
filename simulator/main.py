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

from borne import Borne, lancer_borne
from config import BORNES, validate_configuration

def choisir_bornes(nombre: int | None, codes: list[str] | None):
    if codes:
        inconnus = set(codes) - {b.code for b in BORNES}
        if inconnus:
            raise SystemExit(f"Codes inconnus : {', '.join(sorted(inconnus))}")
        return [b for b in BORNES if b.code in codes]
    return BORNES[:nombre] if nombre else list(BORNES)

async def console_commandes(bornes: dict[str, Borne]) -> None:
    """Console interactive de gestion des pannes (VC-76)."""
    from pannes import injecter_panne

    print("\n=== Console VoltCare — VC-76 ===")
    print("Commandes disponibles :")
    print("  panne CODE surchauffe")
    print("  panne CODE CODE_ERREUR")
    print("  reparer CODE")
    print("  etat")
    print("  quitter\n")

    while True:
        commande = (await asyncio.to_thread(input, "VoltCare> ")).strip()
        elements = commande.split()

        if not elements:
            continue

        action = elements[0].lower()

        if action == "quitter":
            print("Arrêt de la console.")
            return

        if action == "etat":
            print("\n--- État des 15 bornes ---")

            for config in BORNES:
                borne = bornes.get(config.code)

                if borne is None:
                    print(f"{config.code} : Non connectée")
                else:
                    print(
                        f"{config.code} : "
                        f"{borne.statut} / {borne.code_erreur}"
                    )

            print()
            continue

        if action == "panne":
            if len(elements) != 3:
                print("Usage : panne CODE surchauffe|CODE_ERREUR")
                continue

            code, type_panne = elements[1], elements[2]
            borne = bornes.get(code)

            if borne is None:
                print(f"Borne {code} non connectée.")
                continue

            try:
                await injecter_panne(borne, type_panne)
                print(f"Panne demandée sur {code} : {type_panne}")
            except ValueError as erreur:
                print(f"Erreur : {erreur}")

            continue

        if action == "reparer":
            if len(elements) != 2:
                print("Usage : reparer CODE")
                continue

            code = elements[1]
            borne = bornes.get(code)

            if borne is None:
                print(f"Borne {code} non connectée.")
                continue

            await borne.reparer()
            print(f"Réparation demandée sur {code}.")
            continue

        print("Commande inconnue. Utilise : panne, reparer, etat ou quitter.")


async def lancer(configs, bornes: dict[str, Borne], seed: int | None = None) -> None:
    taches = [
        asyncio.create_task(
            lancer_borne(
                config,
                bornes,
                seed=None if seed is None else seed + i,
            )
        )
        for i, config in enumerate(configs)
    ]

    tache_console = asyncio.create_task(console_commandes(bornes))

    try:
        await tache_console
    finally:
        for tache in taches:
            tache.cancel()

        await asyncio.gather(*taches, return_exceptions=True)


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
