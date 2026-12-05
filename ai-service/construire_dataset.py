"""VC-90 : construire un dataset d'indicateurs horaires a partir du simulateur.

Usage (depuis la racine de VoltCare) :
    python ai-service/construire_dataset.py \
        --entree simulator/data/dataset_vc89 \
        --sortie ai-service/data/dataset_vc90.csv

Ne necessite aucune dependance en plus de la bibliotheque standard.
Les 10 indicateurs sont calcules par indicateurs.py (une seule logique metier).
"""

from __future__ import annotations

import argparse
import csv
from bisect import bisect_right
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

from indicateurs import calculer_indicateurs


COLONNES = [
    "code_borne", "date_calcul",
    "age_mois", "temperature_moy_24h", "temperature_max_24h",
    "temperature_max_1h", "tension_moy_24h", "energie_24h_kwh",
    "nb_sessions_24h", "nb_pannes_30j", "jours_depuis_maintenance",
    "nb_mesures_24h", "panne_24h",
]
HEURE = timedelta(hours=1)
HORIZON = timedelta(hours=24)


def date_utc(texte: str) -> datetime:
    instant = datetime.fromisoformat(texte.replace("Z", "+00:00"))
    if instant.tzinfo is None:
        raise ValueError(f"Horodatage sans fuseau horaire : {texte}")
    return instant.astimezone(timezone.utc)


def iso_utc(instant: datetime) -> str:
    return instant.isoformat(timespec="seconds").replace("+00:00", "Z")


@dataclass
class Agregat:
    nb: int = 0
    somme_temperature: float = 0.0
    temperature_max: float = float("-inf")
    somme_tension: float = 0.0
    somme_puissance: float = 0.0
    dernier_instant: datetime | None = None
    dernier_compteur_wh: float | None = None

    def ajouter(self, instant: datetime, temperature: float,
                tension: float, puissance: float, compteur_wh: float) -> None:
        self.nb += 1
        self.somme_temperature += temperature
        self.temperature_max = max(self.temperature_max, temperature)
        self.somme_tension += tension
        self.somme_puissance += puissance
        # Le gateway utilise le dernier compteur recu de la periode.
        if self.dernier_instant is None or instant >= self.dernier_instant:
            self.dernier_instant = instant
            self.dernier_compteur_wh = compteur_wh

    def convertir(self, code: str, debut: datetime) -> dict:
        fin = debut + HEURE
        return {
            "Code_Borne__c": code,
            "Periode_Debut__c": iso_utc(debut),
            "Periode_Fin__c": iso_utc(fin),
            "Horodatage__c": iso_utc(fin),
            "Nb_Mesures__c": self.nb,
            "Energie_Wh__c": round(self.dernier_compteur_wh),
            "Puissance_Moy_W__c": round(self.somme_puissance / self.nb, 1),
            "Temperature_Moy_C__c": round(self.somme_temperature / self.nb, 1),
            "Temperature_Max_C__c": round(self.temperature_max, 1),
            "Tension_Moy_V__c": round(self.somme_tension / self.nb, 1),
        }


def lire_historique(repertoire: Path):
    fichiers = sorted(repertoire.glob("historique_*.csv"))
    if not fichiers:
        raise FileNotFoundError(f"Aucun historique_*.csv dans {repertoire}")

    agregats: dict[tuple[str, datetime], Agregat] = {}
    evenements = defaultdict(list)
    mises_en_service: dict[str, str] = {}
    dernier_evenement: datetime | None = None
    lignes = 0
    mesures_ignorees = 0

    print(f"Lecture de {len(fichiers)} fichiers CSV...")
    for chemin in fichiers:
        with chemin.open("r", newline="", encoding="utf-8-sig") as fichier:
            lecteur = csv.DictReader(fichier)
            for ligne in lecteur:
                lignes += 1
                code = ligne["code_borne"].strip()
                instant = date_utc(ligne["horodatage"].strip())
                if dernier_evenement is None or instant > dernier_evenement:
                    dernier_evenement = instant

                mise_en_service = ligne.get("date_mise_en_service", "").strip()
                if mise_en_service:
                    if code in mises_en_service and mises_en_service[code] != mise_en_service:
                        raise ValueError(f"Date de mise en service incoherente pour {code}")
                    mises_en_service[code] = mise_en_service

                type_message = ligne["type"].strip()
                if type_message == "status":
                    evenements[code].append({
                        "code_borne": code,
                        "type": "status",
                        "statut": ligne["statut"].strip(),
                        "horodatage": iso_utc(instant),
                        "_date": instant,
                    })
                elif type_message == "session/stop":
                    evenements[code].append({
                        "code_borne": code,
                        "type": "session/stop",
                        "horodatage": iso_utc(instant),
                        "_date": instant,
                    })
                elif type_message == "meter":
                    # compteur_wh : compteur cumulatif du simulateur.
                    # energie_wh : repli pour d'autres exports compatibles.
                    compteur = ligne.get("compteur_wh") or ligne.get("energie_wh")
                    temperature = ligne.get("temperature_c")
                    tension = ligne.get("tension_v")
                    puissance = ligne.get("puissance_w")
                    if not all(v is not None and v != "" for v in
                               (compteur, temperature, tension, puissance)):
                        mesures_ignorees += 1
                        continue
                    debut = instant.replace(minute=0, second=0, microsecond=0)
                    cle = (code, debut)
                    if cle not in agregats:
                        agregats[cle] = Agregat()
                    agregats[cle].ajouter(
                        instant, float(temperature), float(tension),
                        float(puissance), float(compteur),
                    )

        print(f"  {chemin.name} lu")

    print(f"{lignes:,} messages lus ; {len(agregats):,} periodes horaires")
    if mesures_ignorees:
        print(f"Attention : {mesures_ignorees} mesures incompletes ignorees")
    if dernier_evenement is None:
        raise ValueError("Historique vide")
    return agregats, evenements, mises_en_service, dernier_evenement


def preparer_evenements(evenements: dict):
    """Trier les evenements et dedupliquer les entrees en panne."""
    dates_evenements = {}
    dates_pannes = {}
    for code, liste in evenements.items():
        liste.sort(key=lambda e: e["_date"])
        dates_evenements[code] = [e["_date"] for e in liste]
        pannes = []
        en_panne = False
        for evenement in liste:
            if evenement["type"] != "status":
                continue
            statut = evenement["statut"]
            if statut == "Faulted" and not en_panne:
                en_panne = True
                pannes.append(evenement["_date"])
            elif statut == "Available" and en_panne:
                en_panne = False
        dates_pannes[code] = pannes
    return dates_evenements, dates_pannes


def construire_tickets_simules(evenements):
    """Emule des Case sur l'historique VC-89 : Faulted cree, Available cloture.

    Hypothese de simulation, PAS une equivalence certifiee avec les Case reels.
    Les statuts successifs Faulted ne creent pas plusieurs tickets.
    """
    par_borne = {}
    for code, liste in evenements.items():
        tickets = []
        ouvert = None
        for evenement in sorted(liste, key=lambda e: e["_date"]):
            if evenement["type"] != "status":
                continue
            statut = evenement["statut"]
            if statut == "Faulted" and ouvert is None:
                ouvert = {"code_borne": code, "type": "Panne",
                          "date_creation": evenement["horodatage"],
                          "date_cloture": None}
                tickets.append(ouvert)
            elif statut == "Available" and ouvert is not None:
                ouvert["date_cloture"] = evenement["horodatage"]
                ouvert = None
        par_borne[code] = tickets
    return par_borne


def construire(agregats, evenements, mises_en_service,
               dernier_evenement: datetime, destination: Path) -> None:
    mesures_par_borne = defaultdict(list)
    for (code, debut), agregat in agregats.items():
        mesures_par_borne[code].append((debut + HEURE, agregat.convertir(code, debut)))
    for mesures in mesures_par_borne.values():
        mesures.sort(key=lambda entree: entree[0])

    dates_evenements, dates_pannes = preparer_evenements(evenements)
    tickets_par_borne = construire_tickets_simules(evenements)
    destination.parent.mkdir(parents=True, exist_ok=True)
    total = 0
    positifs = 0
    heures_incompletes = 0
    fin_non_observable = 0

    with destination.open("w", newline="", encoding="utf-8") as fichier:
        writer = csv.DictWriter(fichier, fieldnames=COLONNES)
        writer.writeheader()

        for code in sorted(mesures_par_borne):
            if code not in mises_en_service:
                raise ValueError(f"Date de mise en service absente pour {code}")
            mesures = mesures_par_borne[code]
            ev = evenements.get(code, [])
            tickets = tickets_par_borne.get(code, [])
            instants_ev = dates_evenements.get(code, [])
            pannes = dates_pannes.get(code, [])
            nb_borne = 0

            for i in range(24, len(mesures)):
                fenetre = mesures[i-24:i+1]  # 25 compteurs: t-24 h ... t
                if any(fenetre[j + 1][0] - fenetre[j][0] != HEURE
                       for j in range(24)):
                    heures_incompletes += 1
                    continue

                fin = fenetre[-1][0]
                date_calcul = fin + timedelta(minutes=5)  # Apex HH:05
                if date_calcul + HORIZON > dernier_evenement:
                    fin_non_observable += 1
                    continue

                # Les evenements futurs sont exclus des indicateurs.
                nb_passe = bisect_right(instants_ev, date_calcul)
                ev_passe = ev[:nb_passe]
                mesures_horaires = [element[1] for element in fenetre]
                try:
                    valeurs = calculer_indicateurs(
                        code_borne=code,
                        date_calcul=iso_utc(date_calcul),
                        date_mise_en_service=mises_en_service[code],
                        mesures_horaires=mesures_horaires,
                        evenements=ev_passe,
                        tickets=tickets,
                    )
                except ValueError as erreur:
                    raise ValueError(
                        f"Indicateurs impossibles pour {code} a {iso_utc(date_calcul)}: "
                        f"{erreur}"
                    ) from erreur

                # Etiquette separee: au moins une NOUVELLE panne dans (t, t+24 h].
                debut_futur = bisect_right(pannes, date_calcul)
                prochaine_panne = pannes[debut_futur] if debut_futur < len(pannes) else None
                label = int(prochaine_panne is not None and
                            prochaine_panne <= date_calcul + HORIZON)
                writer.writerow({**valeurs, "date_calcul": iso_utc(date_calcul),
                                 "panne_24h": label})
                total += 1
                positifs += label
                nb_borne += 1

            print(f"  {code} : {nb_borne} lignes")

    print(f"\nDataset genere : {destination}")
    print(f"Lignes : {total:,} ; panne_24h=1 : {positifs:,} ; "
          f"panne_24h=0 : {total - positifs:,}")
    print(f"Heures avec historique incomplet exclues : {heures_incompletes}")
    print(f"Heures exclues (24 h futures non observables) : {fin_non_observable}")
    if total == 0:
        raise ValueError("Aucune ligne produite : verifier l'historique")


def main():
    racine = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description="Construire le dataset VC-90")
    parser.add_argument("--entree", default="simulator/data/dataset_vc89")
    parser.add_argument("--sortie", default="ai-service/data/dataset_vc90.csv")
    args = parser.parse_args()

    entree = Path(args.entree)
    sortie = Path(args.sortie)
    if not entree.is_absolute():
        entree = racine / entree
    if not sortie.is_absolute():
        sortie = racine / sortie

    agregats, evenements, mises_en_service, dernier_evenement = lire_historique(entree)
    construire(agregats, evenements, mises_en_service, dernier_evenement, sortie)


if __name__ == "__main__":
    main()
