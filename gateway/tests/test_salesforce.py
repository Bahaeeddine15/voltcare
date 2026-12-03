import json
import logging
from queue import Queue

import pytest
import requests

from gateway.salesforce import (
    TAILLE_LOT_MAX,
    ClientSalesforce,
    EnvoyeurLots,
    ErreurSalesforce,
    ErreurTemporaire,
    lire_version_api,
)

DOMAINE = "https://voltcare-dev-ed.develop.my.salesforce.com"
INSTANCE = "https://voltcare-dev-ed.develop.my.salesforce.com"


class Reponse:
    def __init__(self, status_code, donnees=None, texte=""):
        self.status_code = status_code
        self._donnees = donnees
        self.text = texte or json.dumps(donnees)

    def json(self):
        return self._donnees


class FausseSession:
    """Rejoue une liste de réponses (ou d'exceptions) et garde les appels."""

    def __init__(self, reponses):
        self._reponses = list(reponses)
        self.appels = []

    def post(self, url, **kwargs):
        self.appels.append((url, kwargs))
        reponse = self._reponses.pop(0)
        if isinstance(reponse, Exception):
            raise reponse
        return reponse


def jeton(valeur="JETON-1"):
    return Reponse(200, {"access_token": valeur, "instance_url": INSTANCE})


def succes(n):
    return Reponse(200, [{"id": f"e0{i}", "success": True, "errors": []} for i in range(n)])


def evenement(i=0, type_="STATUT"):
    return {
        "attributes": {"type": "Borne_Event__e"},
        "Type__c": type_,
        "Message_Id__c": f"id-{i}",
        "Code_Borne__c": "MRK-001",
        "Horodatage__c": "2026-12-03T10:00:00Z",
    }


def client(session):
    return ClientSalesforce(DOMAINE, "cle", "secret", "67.0", session=session)


# --- ClientSalesforce ---------------------------------------------------------

def test_jeton_client_credentials_puis_sobject_collections():
    session = FausseSession([jeton(), succes(1)])

    resultats = client(session).publier([evenement()])

    assert resultats[0]["success"] is True
    url_jeton, args_jeton = session.appels[0]
    assert url_jeton == f"{DOMAINE}/services/oauth2/token"
    assert args_jeton["data"] == {
        "grant_type": "client_credentials", "client_id": "cle", "client_secret": "secret",
    }
    url, args = session.appels[1]
    assert url == f"{INSTANCE}/services/data/v67.0/composite/sobjects"
    assert args["headers"]["Authorization"] == "Bearer JETON-1"
    assert args["json"] == {"allOrNone": False, "records": [evenement()]}


def test_jeton_reutilise_entre_deux_lots():
    session = FausseSession([jeton(), succes(1), succes(1)])
    c = client(session)
    c.publier([evenement(1)])
    c.publier([evenement(2)])
    assert [url.endswith("/token") for url, _ in session.appels] == [True, False, False]


def test_401_redemande_un_jeton_et_renvoie():
    session = FausseSession([
        jeton("ANCIEN"), Reponse(401, [{"errorCode": "INVALID_SESSION_ID"}]),
        jeton("NOUVEAU"), succes(1),
    ])

    client(session).publier([evenement()])

    assert session.appels[3][1]["headers"]["Authorization"] == "Bearer NOUVEAU"


def test_5xx_et_reseau_sont_temporaires():
    with pytest.raises(ErreurTemporaire):
        client(FausseSession([jeton(), Reponse(503, texte="indisponible")])).publier([evenement()])
    with pytest.raises(ErreurTemporaire):
        client(FausseSession([jeton(), requests.ConnectionError("hors ligne")])).publier([evenement()])
    with pytest.raises(ErreurTemporaire):
        client(FausseSession([requests.Timeout("lent")])).publier([evenement()])


def test_jeton_refuse_est_definitif():
    session = FausseSession([Reponse(400, {"error": "invalid_client"})])
    with pytest.raises(ErreurSalesforce, match="invalid_client"):
        client(session).publier([evenement()])


def test_lot_de_plus_de_200_refuse():
    with pytest.raises(ValueError):
        client(FausseSession([])).publier([evenement(i) for i in range(TAILLE_LOT_MAX + 1)])


def test_domaine_doit_etre_en_https():
    with pytest.raises(ValueError):
        ClientSalesforce("http://exemple.com", "cle", "secret", "67.0")


def test_version_api_lue_dans_sfdx_project():
    assert lire_version_api() == json.loads(
        (lire_version_api.__globals__["SFDX_PROJECT"]).read_text(encoding="utf-8-sig")
    )["sourceApiVersion"]


# --- EnvoyeurLots ---------------------------------------------------------------

class FauxClient:
    def __init__(self, comportements):
        self._comportements = list(comportements)
        self.lots = []

    def publier(self, lot):
        self.lots.append(list(lot))
        comportement = self._comportements.pop(0)
        if isinstance(comportement, Exception):
            raise comportement
        return comportement


def envoyeur(file, faux, tmp_path, attentes):
    return EnvoyeurLots(file, faux, dossier_echecs=tmp_path, dormir=attentes.append)


def test_vider_envoie_par_lots_de_200(tmp_path):
    file = Queue()
    for i in range(450):
        file.put(evenement(i))
    faux = FauxClient([
        [{"success": True}] * 200, [{"success": True}] * 200, [{"success": True}] * 50,
    ])

    envoyes = envoyeur(file, faux, tmp_path, []).vider()

    assert envoyes == 450
    assert [len(lot) for lot in faux.lots] == [200, 200, 50]
    assert file.empty()


def test_file_vide_aucun_appel(tmp_path):
    faux = FauxClient([])
    assert envoyeur(Queue(), faux, tmp_path, []).vider() == 0
    assert faux.lots == []


def test_trois_essais_apres_2_4_8_s_puis_fichier_echecs(tmp_path):
    file = Queue()
    file.put(evenement(1))
    file.put(evenement(2))
    attentes = []
    faux = FauxClient([ErreurTemporaire("HTTP 503")] * 4)

    envoyes = envoyeur(file, faux, tmp_path, attentes).vider()

    assert envoyes == 0
    assert attentes == [2, 4, 8]
    assert len(faux.lots) == 4                       # 1 envoi + 3 nouveaux essais
    fichiers = list(tmp_path.glob("*.jsonl"))
    assert len(fichiers) == 1 and len(fichiers[0].stem) == len("2026-12-03")
    lignes = [json.loads(l) for l in fichiers[0].read_text(encoding="utf-8").splitlines()]
    assert [l["evenement"]["Message_Id__c"] for l in lignes] == ["id-1", "id-2"]
    assert "503" in lignes[0]["raison"]


def test_reussite_au_deuxieme_essai(tmp_path):
    file = Queue()
    file.put(evenement())
    attentes = []
    faux = FauxClient([ErreurTemporaire("réseau"), [{"success": True}]])

    assert envoyeur(file, faux, tmp_path, attentes).vider() == 1
    assert attentes == [2]
    assert not list(tmp_path.glob("*.jsonl"))


def test_erreur_definitive_sans_nouvel_essai(tmp_path):
    file = Queue()
    file.put(evenement())
    attentes = []
    faux = FauxClient([ErreurSalesforce("invalid_client")])

    envoyeur(file, faux, tmp_path, attentes).vider()

    assert attentes == []
    assert len(faux.lots) == 1
    assert len(list(tmp_path.glob("*.jsonl"))) == 1


def test_evenement_refuse_journalise_sans_nouvel_essai(tmp_path, caplog):
    file = Queue()
    file.put(evenement(1))
    file.put(evenement(2, "BOOT"))
    faux = FauxClient([[
        {"id": "e01", "success": True, "errors": []},
        {"success": False, "errors": [{"statusCode": "REQUIRED_FIELD_MISSING",
                                        "message": "Code_Station__c"}]},
    ]])

    with caplog.at_level(logging.ERROR):
        envoyeur(file, faux, tmp_path, []).vider()

    assert len(faux.lots) == 1
    assert "REQUIRED_FIELD_MISSING" in caplog.text and "id-2" in caplog.text
    assert not list(tmp_path.glob("*.jsonl"))


def test_arreter_envoie_le_reste_de_la_file(tmp_path):
    file = Queue()
    faux = FauxClient([[{"success": True}]])
    e = EnvoyeurLots(file, faux, dossier_echecs=tmp_path, intervalle_s=3600)
    e.demarrer()
    file.put(evenement())
    e.arreter()
    assert len(faux.lots) == 1 and file.empty()


def test_boucle_envoie_toutes_les_n_secondes(tmp_path):
    import time
    file = Queue()
    faux = FauxClient([[{"success": True}]] * 10)
    e = EnvoyeurLots(file, faux, dossier_echecs=tmp_path, intervalle_s=0.05)
    e.demarrer()
    file.put(evenement())
    time.sleep(0.3)
    try:
        assert len(faux.lots) == 1 and file.empty()
    finally:
        e.arreter()


def test_verifier_connexion_ne_publie_rien():
    session = FausseSession([jeton()])
    assert client(session).verifier_connexion() == INSTANCE
    assert len(session.appels) == 1
