# VC-79 (VC-33) — Schémas JSON du contrat MQTT v1.0 et validateur partagé

## Objectif

Transformer le contrat MQTT v1.0 (`docs/contrat-mqtt.md`) en règles vérifiables par la machine, utilisables par le simulateur aujourd'hui et par la passerelle MQTT → Salesforce au sprint 5. Un message qui ne respecte pas le contrat doit être refusé avec une erreur claire, au lieu d'arriver mal formé dans Salesforce.

Références : `docs/contrat-mqtt.md` (§3 topics, §4 enveloppe, §5 messages, §6 énumérations), `docs/contrat-platform-event.md`.

## Ce qui a été fait

### 1. Schémas JSON (`contracts/mqtt/`)

Un schéma JSON Schema (draft 2020-12) par type de message, plus un fichier commun :

| Fichier | Contenu |
|---|---|
| `commun.schema.json` | Définitions partagées : `version` (`"1.0"`), `message_id` (UUID v4), `code_borne` (`MRK/CAS/RBT-000`), `code_station` (`ST-MRK-01`), `horodatage` (UTC, terminé par `Z`), `connecteur_id` (1), `transaction_id`, `id_tag` (1 à 20 caractères), `compteur_wh`, les 9 `statut`, les 11 `code_erreur` (§6.2), les 6 `raison` |
| `boot.schema.json` | Démarrage d'une borne |
| `status.schema.json` | Changement de statut OCPP |
| `session-start.schema.json` | Début de recharge |
| `session-stop.schema.json` | Fin de recharge (sans `connecteur_id`, comme le contrat) |
| `meter.schema.json` | Mesures toutes les 30 s (`transaction_id` entier ou `null` hors session) |
| `heartbeat.schema.json` | Battement de cœur |

Tous les schémas utilisent `additionalProperties: false` : un champ qui n'est pas dans le contrat est refusé.

### 2. Validateur partagé (`contracts/valider.py`)

| Fonction | Rôle |
|---|---|
| `valider(type, message)` | Lève `MessageInvalide` avec la liste des erreurs |
| `est_valide(type, message)` / `erreurs(type, message)` | Version booléenne / liste des erreurs |
| `analyser_topic(topic)` | `voltcare/bornes/MRK-001/status` → `("MRK-001", "status")` |
| `valider_depuis_topic(topic, payload)` | Ce que fera la passerelle : décode le JSON, trouve le type depuis le topic, valide, et vérifie que `code_borne` du message = code du topic |
| `qos_retain(type)` | QoS et retain attendus (§3) : QoS 1 pour boot/status/session, QoS 0 pour meter/heartbeat, retain uniquement sur `status` |

### 3. Tests

- `contracts/tests/test_valider.py` : **79 tests**. Les exemples JSON du contrat (§5.1 à §5.5) sont lus directement dans `docs/contrat-mqtt.md` : si quelqu'un modifie le contrat sans modifier les schémas, les tests échouent.
- `simulator/tests/test_contrat_mqtt.py` : **7 tests**. Le vrai `publisher.publier()` est appelé (seul le réseau est remplacé), puis une simulation complète CSMS + borne vérifie que les 6 types de messages réellement produits passent les schémas, avec le bon QoS et le bon retain.

### 4. Stabilité des tests du simulateur

En faisant tourner toute la suite de tests en boucle, trois tests échouaient de temps en temps (environ 1 fois sur 8). Corrections :

- `simulator/borne.py` : le démarrage (boot, statut, reprise de session) tourne maintenant en parallèle de l'écoute de la connexion. Si la connexion se coupe pendant le démarrage, la borne le voit tout de suite au lieu d'attendre le délai OCPP de 30 s.
- `simulator/tests/test_reconnexion.py` : deux attentes rendues plus précises (attendre le 2ᵉ boot **et** le statut qui suit).
- `simulator/mesures.py` : l'index d'énergie initial est arrondi à la seconde, donc deux bornes créées avec la même graine donnent exactement les mêmes valeurs.

Résultat : 0 échec sur 40 exécutions de la suite complète.

### 5. Nettoyage suite à la revue de conformité

- **Doublon CSV supprimé** : `publisher.py` écrivait chaque message dans `simulator/messages.csv` (colonnes `topic`, `payload`) en plus de l'historique officiel de `historique.py` (VC-77). Le simulateur a maintenant **un seul** historique, celui du dossier `data/` utilisé pour l'IA. `CSV_LOG_PATH` n'existe plus ; `test_publisher.py` vérifie maintenant que chaque message est bien transmis à `historique.enregistrer`.
- **Fiches de conception déplacées** : les fiches `VC-72` à `VC-79` sont passées de `simulator/` à `docs/simulateur/`, avec le reste de la documentation. Le lien dans `mesures.py` et les notes VC-73 / VC-77 ont été mis à jour.

## Ce qu'il faut pour que ça marche

Une seule dépendance ajoutée, déjà dans `simulator/requirements.txt` :

```powershell
cd simulator
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt      # installe jsonschema>=4.18
```

Utilisation (exemple pour la future passerelle) :

```python
import sys
sys.path.insert(0, "../contracts")          # chemin vers le dossier contracts

from valider import valider_depuis_topic, MessageInvalide

try:
    type_message = valider_depuis_topic(msg.topic, msg.payload)   # "status", "session/start", …
except MessageInvalide as e:
    print(e.type_message, e.erreurs)   # message refusé, on ne l'envoie pas à Salesforce
```

Détails complets dans `contracts/README.md`.

### Tests

```powershell
# depuis la racine du dépôt
python -m pytest contracts/tests -q            # 79 passed

# depuis simulator/ (lancer d'abord "python csms.py" dans un autre terminal pour test_csms.py)
python -m pytest -q
```

Docker et Mosquitto ne sont **pas** nécessaires pour ces tests. Seuls les 7 tests de `test_csms.py` demandent que `csms.py` tourne.

## Validation

- `contracts/tests` : 79/79.
- `simulator` : 164/164 (hors `test_csms.py`, qui demande le serveur lancé, 7/7 avec le serveur).
- Plus aucun fichier `messages.csv` créé pendant les tests ou la simulation.

## Pour la suite (sprint 5)

- La passerelle (MQTT → `Borne_Event__e`) doit appeler `valider_depuis_topic()` sur chaque message reçu et ignorer (avec un log) les messages invalides.
- Si le contrat MQTT évolue (v1.1), modifier `docs/contrat-mqtt.md` **et** les schémas dans le même PR : les tests qui lisent les exemples du contrat le rappelleront.
- `simulator/messages.csv` reste dans `.gitignore` pour que les anciens fichiers locaux ne soient pas poussés par erreur ; on peut le supprimer de son PC.
