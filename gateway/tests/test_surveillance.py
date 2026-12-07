"""Tests de surveillance des bornes — VC-88."""

from datetime import datetime, timedelta, timezone

from gateway.surveillance import SurveillanceBornes


T0 = datetime(2026, 12, 7, 12, 0, tzinfo=timezone.utc)


def test_injoignable_apres_3_minutes():
    surveillance = SurveillanceBornes()

    surveillance.enregistrer_message("MRK-001", "heartbeat", T0)

    # Après 179 secondes : borne encore joignable
    assert surveillance.verifier_inactivite(
        T0 + timedelta(seconds=179)
    ) == []

    # Après 180 secondes : borne injoignable
    evenements = surveillance.verifier_inactivite(
        T0 + timedelta(seconds=180)
    )

    assert len(evenements) == 1
    assert evenements[0]["Type__c"] == "INJOIGNABLE"
    assert evenements[0]["Code_Borne__c"] == "MRK-001"
    assert evenements[0]["Dernier_Heartbeat__c"] == (
        "2026-12-07T12:00:00Z"
    )


def test_pas_de_notifications_repetees():
    surveillance = SurveillanceBornes()

    surveillance.enregistrer_message("MRK-001", "heartbeat", T0)

    surveillance.verifier_inactivite(
        T0 + timedelta(seconds=180)
    )

    # Ne pas renvoyer INJOIGNABLE
    assert surveillance.verifier_inactivite(
        T0 + timedelta(seconds=300)
    ) == []


def test_retour_joignable():
    surveillance = SurveillanceBornes()

    surveillance.enregistrer_message("MRK-001", "heartbeat", T0)
    surveillance.verifier_inactivite(
        T0 + timedelta(seconds=180)
    )

    retour = surveillance.enregistrer_message(
        "MRK-001",
        "heartbeat",
        T0 + timedelta(seconds=200),
    )

    assert retour is not None
    assert retour["Type__c"] == "JOIGNABLE"
    assert retour["Code_Borne__c"] == "MRK-001"

    # Pas de notification supplémentaire
    assert surveillance.enregistrer_message(
        "MRK-001",
        "heartbeat",
        T0 + timedelta(seconds=220),
    ) is None


def test_tout_message_actualise_le_contact():
    surveillance = SurveillanceBornes()

    surveillance.enregistrer_message("MRK-001", "heartbeat", T0)

    # Un message status arrive après 100 secondes
    surveillance.enregistrer_message(
        "MRK-001",
        "status",
        T0 + timedelta(seconds=100),
    )

    # 181 s après le heartbeat, mais seulement
    # 81 s après le dernier message
    assert surveillance.verifier_inactivite(
        T0 + timedelta(seconds=181)
    ) == []

    # 180 s après le dernier message
    evenements = surveillance.verifier_inactivite(
        T0 + timedelta(seconds=280)
    )

    assert len(evenements) == 1
    assert evenements[0]["Type__c"] == "INJOIGNABLE"


def test_surveillance_independante_des_bornes():
    surveillance = SurveillanceBornes()

    surveillance.enregistrer_message("MRK-001", "heartbeat", T0)

    surveillance.enregistrer_message(
        "CAS-001",
        "heartbeat",
        T0 + timedelta(seconds=120),
    )

    evenements = surveillance.verifier_inactivite(
        T0 + timedelta(seconds=180)
    )

    # Seule MRK-001 est injoignable
    assert len(evenements) == 1
    assert evenements[0]["Code_Borne__c"] == "MRK-001"