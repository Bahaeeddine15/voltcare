import pytest

from gateway.conversion import convertir_evenement


@pytest.mark.parametrize(
    ("type_message", "type_evenement", "champs_attendus"),
    [
        (
            "boot",
            "BOOT",
            {
                "Code_Station__c": "ST-MRK-01",
                "Fabricant__c": "VoltSim",
                "Modele__c": "VS-22",
                "Puissance_Max_kW__c": 22,
            },
        ),
        (
            "status",
            "STATUT",
            {
                "Statut_OCPP__c": "Faulted",
                "Code_Erreur__c": "HighTemperature",
                "Info__c": "Température module 82 °C",
            },
        ),
        (
            "session/start",
            "SESSION_DEBUT",
            {
                "Transaction_Id__c": 1287,
                "Id_Tag__c": "CLI-0042",
                "Compteur_Debut_Wh__c": 1534200,
            },
        ),
        (
            "session/stop",
            "SESSION_FIN",
            {
                "Transaction_Id__c": 1287,
                "Id_Tag__c": "CLI-0042",
                "Compteur_Fin_Wh__c": 1552600,
                "Raison_Arret__c": "EVDisconnected",
            },
        ),
    ],
)
def test_conversion_des_exemples_du_contrat(
    exemples_contrat, type_message, type_evenement, champs_attendus
):
    evenement = convertir_evenement(type_message, exemples_contrat[type_message])
    message = exemples_contrat[type_message]

    assert evenement == {
        "attributes": {"type": "Borne_Event__e"},
        "Type__c": type_evenement,
        "Message_Id__c": message["message_id"],
        "Code_Borne__c": message["code_borne"],
        "Horodatage__c": message["horodatage"],
        **champs_attendus,
    }


def test_conversion_omet_info_optionnel_absent(exemples_contrat):
    message = dict(exemples_contrat["status"])
    message.pop("info")

    evenement = convertir_evenement("status", message)

    assert "Info__c" not in evenement


@pytest.mark.parametrize("type_message", ["meter", "heartbeat"])
def test_types_sans_evenement_direct(type_message, exemples_contrat):
    with pytest.raises(ValueError, match="ne produit pas d'événement direct"):
        convertir_evenement(type_message, exemples_contrat.get(type_message, {}))
