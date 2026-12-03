"""Renvoie à Salesforce les événements écrits dans gateway/echecs/ (contrat §5.4).

Usage (depuis la racine du dépôt) :

    python gateway/renvoyer_echecs.py gateway/echecs/2026-12-03.jsonl

Le fichier est renommé en *.renvoye une fois tous ses événements acceptés par
l'API ; sinon il est laissé tel quel et les nouveaux échecs sont ajoutés au
fichier du jour.
"""

from __future__ import annotations

import json
import logging
import sys
from pathlib import Path
from queue import Queue

PROJECT_ROOT = Path(__file__).resolve().parents[1]
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))

from gateway.config import client_salesforce_depuis_env  # noqa: E402
from gateway.salesforce import EnvoyeurLots  # noqa: E402


def renvoyer(chemin: Path, envoyeur: EnvoyeurLots, file: Queue) -> int:
    for ligne in chemin.read_text(encoding="utf-8").splitlines():
        if ligne.strip():
            file.put(json.loads(ligne)["evenement"])
    total = file.qsize()
    envoyes = envoyeur.vider()
    return total - envoyes


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    if len(sys.argv) != 2:
        print(__doc__)
        return 2

    chemin = Path(sys.argv[1])
    client = client_salesforce_depuis_env()
    if client is None:
        print("Configuration Salesforce absente de gateway/.env.")
        return 1

    file: Queue = Queue()
    restants = renvoyer(chemin, EnvoyeurLots(file, client), file)
    if restants == 0:
        chemin.rename(chemin.with_suffix(chemin.suffix + ".renvoye"))
        print(f"Tous les événements de {chemin.name} ont été renvoyés.")
        return 0
    print(f"{restants} événement(s) toujours en échec : voir les journaux.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
