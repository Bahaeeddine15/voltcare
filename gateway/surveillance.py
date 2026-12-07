"""Surveillance de la joignabilité des bornes VoltCare."""

from datetime import datetime, timedelta, timezone
from threading import Lock
from uuid import uuid4


class SurveillanceBornes:
    def __init__(self, delai_secondes=180):
        self.delai = timedelta(seconds=delai_secondes)
        self.derniers_contacts = {}
        self.derniers_heartbeats = {}
        self.injoignables = set()
        self.verrou = Lock()

    @staticmethod
    def _utc(instant):
        instant = instant or datetime.now(timezone.utc)
        if instant.tzinfo is None:
            raise ValueError("Un horodatage avec fuseau horaire est requis")
        return instant.astimezone(timezone.utc)

    @staticmethod
    def _evenement(code_borne, type_evenement, instant, dernier_heartbeat=None):
        evenement = {
            "attributes": {"type": "Borne_Event__e"},
            "Type__c": type_evenement,
            "Message_Id__c": str(uuid4()),
            "Code_Borne__c": code_borne,
            "Horodatage__c": instant.isoformat().replace("+00:00", "Z"),
        }

        if type_evenement == "INJOIGNABLE":
            evenement["Dernier_Heartbeat__c"] = (
                dernier_heartbeat.isoformat().replace("+00:00", "Z")
            )

        return evenement

    def enregistrer_message(self, code_borne, type_message=None, maintenant=None):
        """Enregistre un message reçu et détecte le retour d'une borne."""
        instant = self._utc(maintenant)

        with self.verrou:
            precedent = self.derniers_contacts.get(code_borne)
            if precedent is not None and instant < precedent:
                return None

            self.derniers_contacts[code_borne] = instant

            if type_message == "heartbeat":
                self.derniers_heartbeats[code_borne] = instant

            if code_borne in self.injoignables:
                self.injoignables.remove(code_borne)
                return self._evenement(code_borne, "JOIGNABLE", instant)

        return None

    def verifier_inactivite(self, maintenant=None):
        """Détecte les bornes sans aucun message depuis 3 minutes."""
        instant = self._utc(maintenant)
        evenements = []

        with self.verrou:
            for code_borne, dernier_contact in self.derniers_contacts.items():
                if code_borne in self.injoignables:
                    continue

                if instant - dernier_contact >= self.delai:
                    self.injoignables.add(code_borne)

                    dernier_heartbeat = self.derniers_heartbeats.get(
                        code_borne, dernier_contact
                    )

                    evenements.append(
                        self._evenement(
                            code_borne,
                            "INJOIGNABLE",
                            instant,
                            dernier_heartbeat,
                        )
                    )

        return evenements