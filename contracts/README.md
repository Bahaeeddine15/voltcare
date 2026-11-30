# Contrats VoltCare — schémas JSON et validateur (VC-79)

Traduction exécutable de [`docs/contrat-mqtt.md`](../docs/contrat-mqtt.md) (contrat MQTT v1.0) :

- **`mqtt/*.schema.json`** : un schéma JSON (draft 2020-12) par type de message ;
- **`valider.py`** : module de validation partagé par le **simulateur** (tests, VC-78) et la future **passerelle** MQTT → Salesforce (Sprint 5).

Si le contrat change, on modifie le document **et** les schémas : les tests relisent les exemples JSON du contrat et échouent s'ils ne sont plus conformes.

## Contenu

| Fichier | Contrat | Topic | QoS | Retain |
|---|---|---|---|---|
| `mqtt/commun.schema.json` | §2, §4, §6 | Identifiants, enveloppe commune, valeurs OCPP autorisées | | |
| `mqtt/boot.schema.json` | §5.1 | `voltcare/bornes/{code}/boot` | 1 | non |
| `mqtt/status.schema.json` | §5.2 | `voltcare/bornes/{code}/status` | 1 | **oui** |
| `mqtt/session-start.schema.json` | §5.3 | `voltcare/bornes/{code}/session/start` | 1 | non |
| `mqtt/session-stop.schema.json` | §5.4 | `voltcare/bornes/{code}/session/stop` | 1 | non |
| `mqtt/meter.schema.json` | §5.5 | `voltcare/bornes/{code}/meter` | 0 | non |
| `mqtt/heartbeat.schema.json` | §5.6 | `voltcare/bornes/{code}/heartbeat` | 0 | non |
| `valider.py` | | Validateur | | |
| `tests/test_valider.py` | | Tests du validateur | | |

### Règles vérifiées

- **Enveloppe** (§4) : `version` = `"1.0"`, `message_id` = UUID v4, `code_borne` au format `MRK|CAS|RBT-NNN`, `horodatage` ISO 8601 **en UTC** (`…Z`).
- **Identifiants** (§2) : `code_station` au format `ST-MRK-01`.
- **Champs obligatoires / optionnels** de chaque message (§5), **aucun champ inconnu** accepté.
- **Types** : entiers pour `transaction_id` et les compteurs (Wh), nombres ≥ 0 pour puissance, tension et courant ; `transaction_id` de `meter` = entier ou `null`.
- **Valeurs OCPP** (§6) : 9 statuts, 11 codes d'erreur, 6 raisons d'arrêt.
- `connecteur_id` = 1, `info` ≤ 50 caractères, `id_tag` de 1 à 20 caractères (OCPP).
- **Topic** : `voltcare/bornes/{code}/{type}`, et `code_borne` du message = `{code}` du topic (§4).

## Utilisation

Dépendance : `jsonschema >= 4.18` (déjà dans `simulator/requirements.txt`).

```python
import sys
sys.path.insert(0, "../contracts")          # chemin vers ce dossier

from valider import valider, valider_depuis_topic, erreurs, qos_retain, MessageInvalide

# Un message déjà décodé
valider("status", message)                  # lève MessageInvalide si non conforme
erreurs("meter", message)                   # [] si conforme, sinon la liste des problèmes

# Côté passerelle : directement ce qui arrive de Mosquitto
try:
    type_message = valider_depuis_topic(msg.topic, msg.payload)   # "session/start", …
except MessageInvalide as erreur:
    journaliser(erreur.erreurs)             # -> Integration_Log__c, sans appeler Salesforce

qos_retain("status")                        # (1, True)
```

Exemple d'erreur :

```text
Message 'status' invalide : statut : 'EnPanne' is not one of ['Available', 'Reserved', …]
```

## Tests

Depuis la racine `voltcare` :

```powershell
python -m pytest -q contracts/tests
```

Le simulateur a aussi un test de bout en bout, `simulator/tests/test_contrat_mqtt.py` : il fait tourner le serveur central et deux bornes (démarrage, sessions, panne, réparation) avec le vrai `publisher.publier()`, et vérifie que **chaque message publié** respecte les schémas, le QoS et le retain du contrat.
