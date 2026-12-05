from datetime import datetime, timedelta, timezone
from statistics import fmean
from datetime import date


def convertir_date_utc(valeur):
    """Convertit une date ISO 8601 en datetime UTC."""
    if isinstance(valeur, datetime):
        date = valeur
    else:
        date = datetime.fromisoformat(
            valeur.replace("Z", "+00:00")
        )

    if date.tzinfo is None:
        raise ValueError("Un horodatage avec fuseau horaire est requis.")

    return date.astimezone(timezone.utc)


def selectionner_mesures_24h(
    code_borne,
    date_calcul,
    mesures_horaires
):
    """Sélectionne les agrégats des 24 dernières heures clôturées."""

    date_calcul = convertir_date_utc(date_calcul)

    # Exemple : calcul à 13:05 -> dernière heure terminée à 13:00
    fin = date_calcul.replace(
        minute=0,
        second=0,
        microsecond=0
    )

    debut = fin - timedelta(hours=24)

    mesures = [
        mesure
        for mesure in mesures_horaires
        if mesure["Code_Borne__c"] == code_borne
        and debut < convertir_date_utc(mesure["Periode_Fin__c"]) <= fin
    ]

    mesures.sort(
        key=lambda mesure: convertir_date_utc(
            mesure["Periode_Fin__c"]
        )
    )

    return mesures


def calculer_indicateurs_horaires(
    code_borne,
    date_calcul,
    mesures_horaires
):
    """Calcule les indicateurs liés aux mesures horaires."""

    mesures = selectionner_mesures_24h(
        code_borne,
        date_calcul,
        mesures_horaires
    )

    if not mesures:
        raise ValueError(
            f"Aucune mesure horaire disponible pour {code_borne}"
        )

    temperatures_moy = [
        float(m["Temperature_Moy_C__c"])
        for m in mesures
    ]

    temperatures_max = [
        float(m["Temperature_Max_C__c"])
        for m in mesures
    ]

    tensions_moy = [
        float(m["Tension_Moy_V__c"])
        for m in mesures
    ]

    return {
        "temperature_moy_24h": round(fmean(temperatures_moy), 1),
        "temperature_max_24h": max(temperatures_max),
        "temperature_max_1h": temperatures_max[-1],
        "tension_moy_24h": round(fmean(tensions_moy), 1),
        "nb_mesures_24h": len(mesures),
    }
    
def calculer_age_mois(date_mise_en_service, date_calcul):
    """Calcule l'ancienneté de la borne en mois complets."""

    mise_en_service = date.fromisoformat(date_mise_en_service)
    calcul = convertir_date_utc(date_calcul).date()

    if mise_en_service > calcul:
        raise ValueError(
            "La date de mise en service est dans le futur."
        )

    mois = (
        (calcul.year - mise_en_service.year) * 12
        + calcul.month - mise_en_service.month
    )

    if calcul.day < mise_en_service.day:
        mois -= 1

    return mois


def compter_sessions_24h(code_borne, date_calcul, evenements):
    """Compte les sessions terminées durant les dernières 24 heures."""

    fin = convertir_date_utc(date_calcul)
    debut = fin - timedelta(hours=24)

    return sum(
        1
        for evenement in evenements
        if evenement.get("code_borne") == code_borne
        and evenement.get("type") == "session/stop"
        and debut < convertir_date_utc(
            evenement["horodatage"]
        ) <= fin
    )
def calculer_energie_24h_kwh(
    code_borne,
    date_calcul,
    mesures_horaires
):
    """Calcule l'énergie délivrée sur 24 heures à partir du compteur cumulatif."""

    calcul = convertir_date_utc(date_calcul)

    # Dernière heure clôturée
    fin = calcul.replace(
        minute=0,
        second=0,
        microsecond=0
    )

    debut = fin - timedelta(hours=24)

    compteurs = {}

    for mesure in mesures_horaires:
        if mesure["Code_Borne__c"] != code_borne:
            continue

        periode_fin = convertir_date_utc(
            mesure["Periode_Fin__c"]
        )

        if periode_fin in (debut, fin):
            compteurs[periode_fin] = float(
                mesure["Energie_Wh__c"]
            )

    # Vérification de la disponibilité des deux compteurs
    if debut not in compteurs or fin not in compteurs:
        raise ValueError(
            f"Compteurs insuffisants pour calculer "
            f"24 h d'énergie : {code_borne}"
        )

    difference_wh = compteurs[fin] - compteurs[debut]

    if difference_wh < 0:
        raise ValueError(
            f"Réinitialisation ou incohérence du compteur : {code_borne}"
        )

    return round(difference_wh / 1000, 3)
def calculer_pannes_et_maintenance(code_borne, date_calcul, date_mise_en_service, tickets):
    """Indicateurs issus des tickets (equivalent logique des Case Salesforce).

    Chaque ticket : code_borne, type (Panne / Maintenance préventive / ...),
    date_creation (CreatedDate UTC), date_cloture (ClosedDate UTC ou None).

    Seuls les tickets crees et les clotures survenues AU PLUS TARD a date_calcul
    sont visibles. On compte les tickets Type=Panne crees dans (t-30j, t].
    Toute derniere cloture de ticket sur la borne compte pour la maintenance,
    comme defini par le contrat API IA §5.1.
    """
    calcul = convertir_date_utc(date_calcul)
    debut_30j = calcul - timedelta(days=30)
    nb_pannes = 0
    derniere_cloture = None

    for ticket in tickets:
        if ticket.get("code_borne") != code_borne:
            continue
        creation = convertir_date_utc(ticket["date_creation"])
        if creation > calcul:
            continue
        if ticket.get("type") == "Panne" and debut_30j < creation <= calcul:
            nb_pannes += 1

        cloture_brute = ticket.get("date_cloture")
        if cloture_brute:
            cloture = convertir_date_utc(cloture_brute)
            if creation <= cloture <= calcul:
                if derniere_cloture is None or cloture > derniere_cloture:
                    derniere_cloture = cloture

    reference = (derniere_cloture.date() if derniere_cloture
                 else date.fromisoformat(date_mise_en_service))
    jours = (calcul.date() - reference).days
    if jours < 0:
        raise ValueError("Date de mise en service ou de clôture future")
    return {"nb_pannes_30j": nb_pannes, "jours_depuis_maintenance": jours}

def calculer_indicateurs(
    code_borne,
    date_calcul,
    date_mise_en_service,
    mesures_horaires,
    evenements
, tickets):
    """Calcule les 10 indicateurs IA pour une borne."""

    # Indicateurs calculés à partir des mesures horaires
    indicateurs_horaires = calculer_indicateurs_horaires(
        code_borne,
        date_calcul,
        mesures_horaires
    )

    # Pannes et maintenance
    maintenance=calculer_pannes_et_maintenance(code_borne,date_calcul,date_mise_en_service,tickets)

    # Résultat conforme à la structure du contrat API IA
    return {
        "code_borne": code_borne,

        "age_mois": calculer_age_mois(
            date_mise_en_service,
            date_calcul
        ),

        "temperature_moy_24h": indicateurs_horaires[
            "temperature_moy_24h"
        ],

        "temperature_max_24h": indicateurs_horaires[
            "temperature_max_24h"
        ],

        "temperature_max_1h": indicateurs_horaires[
            "temperature_max_1h"
        ],

        "tension_moy_24h": indicateurs_horaires[
            "tension_moy_24h"
        ],

        "energie_24h_kwh": calculer_energie_24h_kwh(
            code_borne,
            date_calcul,
            mesures_horaires
        ),

        "nb_sessions_24h": compter_sessions_24h(
            code_borne,
            date_calcul,
            evenements
        ),

        "nb_pannes_30j": maintenance["nb_pannes_30j"],

        "jours_depuis_maintenance": maintenance[
            "jours_depuis_maintenance"
        ],

        "nb_mesures_24h": indicateurs_horaires[
            "nb_mesures_24h"
        ],
    }