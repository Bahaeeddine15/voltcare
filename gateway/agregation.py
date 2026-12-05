
"""Agrégation des mesures MQTT par borne et par période."""

from __future__ import annotations

from collections import defaultdict
import threading
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from statistics import fmean
from typing import Any
from uuid import uuid4


@dataclass
class PeriodeMesures:
    """Measurements collected for one charging station and one period."""

    debut: datetime
    fin: datetime
    horodatages: list[datetime] = field(default_factory=list)
    energies: list[tuple[datetime, float]] = field(default_factory=list)
    puissances: list[float] = field(default_factory=list)
    temperatures: list[float] = field(default_factory=list)
    tensions: list[float] = field(default_factory=list)

    def ajouter(self, message: dict[str, Any]) -> None:
        """Add one validated meter message to the period."""
        horodatage = datetime.fromisoformat(
            message["horodatage"].replace("Z", "+00:00")
        ).astimezone(timezone.utc)

        self.horodatages.append(horodatage)
        self.energies.append((horodatage, float(message["energie_wh"])))
        self.puissances.append(float(message["puissance_w"]))
        self.temperatures.append(float(message["temperature_c"]))
        self.tensions.append(float(message["tension_v"]))

    def convertir(self, code_borne: str) -> dict[str, Any]:
        """Build the MESURE_AGREGEE Platform Event."""
        derniere_energie = max(self.energies, key=lambda item: item[0])[1]

        return {
            "attributes": {"type": "Borne_Event__e"},
            "Type__c": "MESURE_AGREGEE",
            "Message_Id__c": str(uuid4()),
            "Code_Borne__c": code_borne,
            "Horodatage__c": self.fin.isoformat().replace("+00:00", "Z"),
            "Periode_Debut__c": self.debut.isoformat().replace("+00:00", "Z"),
            "Periode_Fin__c": self.fin.isoformat().replace("+00:00", "Z"),
            "Nb_Mesures__c": len(self.horodatages),
            "Energie_Wh__c": round(derniere_energie),
            "Puissance_Moy_W__c": round(fmean(self.puissances), 1),
            "Temperature_Moy_C__c": round(fmean(self.temperatures), 1),
            "Temperature_Max_C__c": round(max(self.temperatures), 1),
            "Tension_Moy_V__c": round(fmean(self.tensions), 1),
        }


class AgregateurMesures:
    """Group meter messages by station and UTC time period."""

    def __init__(self, intervalle_minutes: int = 60) -> None:
        if intervalle_minutes < 1:
            raise ValueError("L'intervalle doit être supérieur ou égal à 1 minute.")

        self.intervalle = timedelta(minutes=intervalle_minutes)
        self.intervalle_secondes = intervalle_minutes * 60
        self._periodes: dict[
            tuple[str, datetime], PeriodeMesures
        ] = {}
        # ajouter() est appelé par le thread MQTT, finaliser_periodes_terminees()
        # par le thread d'agrégation : le verrou évite qu'une mesure arrivant à
        # la fin d'une période soit ajoutée à une période déjà envoyée (perdue).
        self._verrou = threading.Lock()

    def _debut_periode(self, horodatage: datetime) -> datetime:
        """Return the UTC start of the period containing the timestamp."""
        secondes = int(horodatage.timestamp())
        debut_secondes = (
            secondes // self.intervalle_secondes
        ) * self.intervalle_secondes

        return datetime.fromtimestamp(debut_secondes, tz=timezone.utc)

    def ajouter(self, message: dict[str, Any]) -> None:
        """Add a meter message to its station and time period."""
        horodatage = datetime.fromisoformat(
            message["horodatage"].replace("Z", "+00:00")
        ).astimezone(timezone.utc)

        code_borne = message["code_borne"]
        debut = self._debut_periode(horodatage)
        cle = (code_borne, debut)

        with self._verrou:
            if cle not in self._periodes:
                self._periodes[cle] = PeriodeMesures(
                    debut=debut,
                    fin=debut + self.intervalle,
                )

            self._periodes[cle].ajouter(message)

    def finaliser_periodes_terminees(
        self, maintenant: datetime | None = None
    ) -> list[dict[str, Any]]:
        """Return events for periods whose end time has been reached."""
        maintenant = maintenant or datetime.now(timezone.utc)
        maintenant = maintenant.astimezone(timezone.utc)

        with self._verrou:
            terminees = [
                (cle, self._periodes.pop(cle))
                for cle, periode in list(self._periodes.items())
                if periode.fin <= maintenant
            ]

        # La conversion se fait hors du verrou : les périodes retirées ne sont
        # plus visibles par ajouter().
        return [periode.convertir(code_borne) for (code_borne, _), periode in terminees]
