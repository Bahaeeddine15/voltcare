"""Tests de la file durable QoS 1 (VC-82 phase 2). Aucun broker ni paho réel."""

import pytest

from file_qos1 import FileQoS1, FileQoS1Erreur, FileQoS1Pleine


class FauxPublieur:
    """publier_fn configurable : renvoie un mid incrémental ou None (déconnecté).

    `ack` permet de simuler un PUBACK qui arrive AVANT que publish() ne rende la
    main (course paho, protection 1).
    """

    def __init__(self, connecte=True, ack=None):
        self.connecte = connecte
        self.appels = []
        self._mid = 0
        self._ack = ack

    def __call__(self, topic, payload, qos, retain):
        self.appels.append((topic, payload, qos, retain))
        if not self.connecte:
            return None
        self._mid += 1
        mid = self._mid
        if self._ack is not None:
            self._ack(mid)
        return mid


@pytest.fixture
def chemin(tmp_path):
    return tmp_path / "file_qos1.sqlite"


def test_persistance_apres_reouverture(chemin):
    pub = FauxPublieur(connecte=False)                 # rien n'est acké
    f = FileQoS1(chemin, pub)
    for i in range(3):
        f.enqueuer_durable(f"id-{i}", f"t/{i}", f"p{i}", 1, False)
    assert f.compter() == 3
    f.fermer()

    # Réouverture = redémarrage du processus : les 3 messages sont toujours là.
    pub2 = FauxPublieur(connecte=True)
    f2 = FileQoS1(chemin, pub2)
    assert f2.compter() == 3
    f2.rejouer()
    f2.compter()
    assert [t for t, *_ in pub2.appels] == ["t/0", "t/1", "t/2"]   # ordre FIFO
    f2.fermer()


def test_suppression_seulement_apres_puback(chemin):
    pub = FauxPublieur(connecte=True)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("id-1", "t/1", "p", 1, False)
    assert f.compter() == 1                             # publié, pas encore acké
    f.confirmer(pub._mid)
    assert f.compter() == 0                             # supprimé après PUBACK
    f.fermer()


def test_preservation_message_id_et_retain(chemin):
    pub = FauxPublieur(connecte=False)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable(
        "UUID-XYZ", "voltcare/bornes/MRK-001/status", '{"message_id":"UUID-XYZ"}', 1, True
    )
    f.fermer()

    pub2 = FauxPublieur(connecte=True)
    f2 = FileQoS1(chemin, pub2)
    f2.rejouer()
    f2.compter()
    topic, payload, qos, retain = pub2.appels[0]
    assert topic == "voltcare/bornes/MRK-001/status"
    assert payload == '{"message_id":"UUID-XYZ"}'       # message_id intact
    assert qos == 1 and retain is True                  # retain préservé
    f2.fermer()


def test_ordre_start_avant_stop(chemin):
    pub = FauxPublieur(connecte=True)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("s1", "voltcare/bornes/MRK-001/session/start", "start", 1, False)
    f.enqueuer_durable("s2", "voltcare/bornes/MRK-001/session/stop", "stop", 1, False)
    f.compter()
    assert [t for t, *_ in pub.appels] == [
        "voltcare/bornes/MRK-001/session/start",
        "voltcare/bornes/MRK-001/session/stop",
    ]
    f.fermer()


def test_course_puback_avant_enregistrement_pending(chemin):
    # Le PUBACK est signalé AVANT que publish() ne renvoie le mid (course paho).
    f = None

    def ack_immediat(mid):
        f.confirmer(mid)

    pub = FauxPublieur(connecte=True, ack=ack_immediat)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("id-1", "t/1", "p", 1, False)
    # Malgré la course, le message est bien supprimé (ni perdu, ni bloqué).
    assert f.compter() == 0
    f.fermer()


def test_doublon_message_id_ignore(chemin):
    pub = FauxPublieur(connecte=False)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("dup", "t", "p", 1, False)
    f.enqueuer_durable("dup", "t", "p", 1, False)       # même message_id
    assert f.compter() == 1
    f.fermer()


def test_saturation_explicite_sans_suppression(chemin):
    pub = FauxPublieur(connecte=False)
    f = FileQoS1(chemin, pub, capacite=2)
    f.enqueuer_durable("a", "t", "p", 1, False)
    f.enqueuer_durable("b", "t", "p", 1, False)
    with pytest.raises(FileQoS1Pleine):
        f.enqueuer_durable("c", "t", "p", 1, False)
    assert f.compter() == 2                             # le 3e refusé, 2 intacts
    f.fermer()


def test_erreur_disque_ne_vide_pas(tmp_path):
    repertoire = tmp_path / "db_dir"
    repertoire.mkdir()                                  # un répertoire n'est pas une base
    pub = FauxPublieur()
    f = FileQoS1(repertoire, pub)
    with pytest.raises(FileQoS1Erreur):
        f.enqueuer_durable("id-1", "t", "p", 1, False)
    assert repertoire.exists() and repertoire.is_dir()  # rien n'a été effacé
    f.fermer()


def test_ack_tardif_ancienne_connexion_ne_supprime_pas(chemin):
    # Un PUBACK d'une ancienne connexion (ancien mid) ne doit pas supprimer une
    # ligne : le rejeu vide `pending`, donc l'ancien mid ne correspond plus.
    pub = FauxPublieur(connecte=True)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("id-1", "t/1", "p", 1, False)   # publié mid=1, pending={1:seq}
    mid_ancien = pub._mid

    f.rejouer()                                        # reconnexion : republié mid=2
    f.compter()
    mid_courant = pub._mid
    assert mid_courant != mid_ancien

    f.confirmer(mid_ancien)                            # ACK tardif de l'ancienne connexion
    assert f.compter() == 1                            # ligne NON supprimée
    f.confirmer(mid_courant)                           # ACK de la connexion courante
    assert f.compter() == 0
    f.fermer()


def test_rejeu_start_avant_stop_depuis_la_file(chemin):
    pub = FauxPublieur(connecte=False)                 # tout reste en file
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("s1", "voltcare/bornes/MRK-001/session/start", "s", 1, False)
    f.enqueuer_durable("s2", "voltcare/bornes/MRK-001/session/stop", "s", 1, False)
    f.fermer()

    pub2 = FauxPublieur(connecte=True)
    f2 = FileQoS1(chemin, pub2)
    f2.rejouer()
    f2.compter()
    assert [t for t, *_ in pub2.appels] == [
        "voltcare/bornes/MRK-001/session/start",
        "voltcare/bornes/MRK-001/session/stop",
    ]
    f2.fermer()


def test_statuts_retained_rejoues_dans_l_ordre(chemin):
    pub = FauxPublieur(connecte=False)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("a", "voltcare/bornes/MRK-001/status", '{"statut":"Available"}', 1, True)
    f.enqueuer_durable("b", "voltcare/bornes/MRK-001/status", '{"statut":"Faulted"}', 1, True)
    f.fermer()

    pub2 = FauxPublieur(connecte=True)
    f2 = FileQoS1(chemin, pub2)
    f2.rejouer()
    f2.compter()
    # Ordre préservé => le dernier statut retained est bien "Faulted".
    assert [p for _, p, _, _ in pub2.appels] == ['{"statut":"Available"}', '{"statut":"Faulted"}']
    assert all(retain is True for _, _, _, retain in pub2.appels)
    f2.fermer()


def test_reconnexions_successives_restent_coherentes(chemin):
    pub = FauxPublieur(connecte=True)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("a", "t", "p", 1, False)
    f.rejouer()                                        # reconnexion 1
    f.rejouer()                                        # reconnexion 2
    assert f.compter() == 1                            # pas de corruption/doublon en base
    f.confirmer(pub._mid)                              # ACK du dernier rejeu
    assert f.compter() == 0
    f.enqueuer_durable("b", "t", "p", 1, False)        # la file fonctionne toujours
    assert f.compter() == 1
    f.fermer()


def test_fermer_ne_supprime_pas_les_messages(chemin):
    # L'arrêt du processus (fermer) ne doit jamais vider la file persistée.
    pub = FauxPublieur(connecte=False)
    f = FileQoS1(chemin, pub)
    f.enqueuer_durable("id-1", "t/1", "p", 1, False)
    f.enqueuer_durable("id-2", "t/2", "p", 1, False)
    f.fermer()                                         # extinction du simulateur

    f2 = FileQoS1(chemin, FauxPublieur(connecte=False))
    assert f2.compter() == 2                           # messages toujours présents
    f2.fermer()


def test_redemarrage_pendant_rejeu(chemin):
    pub = FauxPublieur(connecte=True)                   # publie mais on n'acke jamais
    f = FileQoS1(chemin, pub)
    for i in range(3):
        f.enqueuer_durable(f"id-{i}", f"t/{i}", "p", 1, False)
    f.rejouer()
    f.compter()
    f.fermer()                                          # interruption avant tout PUBACK

    pub2 = FauxPublieur(connecte=True)
    f2 = FileQoS1(chemin, pub2)
    assert f2.compter() == 3                            # aucune perte
    f2.rejouer()
    f2.compter()
    assert len(pub2.appels) == 3                        # rejoués de nouveau
    f2.fermer()
