"""Conversion des messages MQTT en Platform Events Salesforce."""

from collections.abc import Mapping
from typing import Any


_CHAMPS_COMMUNS = {
    "message_id": "Message_Id__c",
    "code_borne": "Code_Borne__c",
    "horodatage": "Horodatage__c",
}

_CHAMPS_PAR_TYPE = {
    "boot": (
        "BOOT",
        {
            "code_station": "Code_Station__c",
            "fabricant": "Fabricant__c",
            "modele": "Modele__c",
            "puissance_max_kw": "Puissance_Max_kW__c",
        },
    ),
    "status": (
        "STATUT",
        {
            "statut": "Statut_OCPP__c",
            "code_erreur": "Code_Erreur__c",
            "info": "Info__c",
        },
    ),
    "session/start": (
        "SESSION_DEBUT",
        {
            "transaction_id": "Transaction_Id__c",
            "id_tag": "Id_Tag__c",
            "compteur_debut_wh": "Compteur_Debut_Wh__c",
        },
    ),
    "session/stop": (
        "SESSION_FIN",
        {
            "transaction_id": "Transaction_Id__c",
            "id_tag": "Id_Tag__c",
            "compteur_fin_wh": "Compteur_Fin_Wh__c",
            "raison": "Raison_Arret__c",
        },
    ),
}


def convertir_evenement(
    type_message: str, message: Mapping[str, Any]
) -> dict[str, Any]:
    """Convertit un message MQTT validé en événement `Borne_Event__e`."""
    try:
        type_evenement, champs_specifiques = _CHAMPS_PAR_TYPE[type_message]
    except KeyError as erreur:
        raise ValueError(
            f"Le type MQTT {type_message!r} ne produit pas d'événement direct."
        ) from erreur

    evenement: dict[str, Any] = {
        "attributes": {"type": "Borne_Event__e"},
        "Type__c": type_evenement,
    }

    for source, destination in _CHAMPS_COMMUNS.items():
        evenement[destination] = message[source]

    for source, destination in champs_specifiques.items():
        if source in message:
            evenement[destination] = message[source]

    return evenement
