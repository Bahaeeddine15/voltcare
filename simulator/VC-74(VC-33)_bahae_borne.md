# VC-74 (VC-33) — Borne simulée (client OCPP 1.6)

## Objectif

Simuler les 15 bornes VoltCare (`MRK/CAS/RBT-001` à `005`) comme de vraies bornes OCPP 1.6 : chaque borne se connecte au serveur central (`csms.py`, VC-72), démarre, envoie ses heartbeats et ses mesures, et enchaîne des sessions de recharge aléatoires avec des badges clients.

Le serveur central republie ensuite chaque message sur Mosquitto au format du contrat MQTT (`publisher.py`, VC-73) et l'historique est écrit en CSV (`historique.py`, VC-77).

Références : `docs/contrat-mqtt.md` (§1, §3, §5, §6, §9), `docs/conception/etats-borne.puml`, `docs/conception/seq-1-remontee-statut.puml`, `docs/conception/user-stories.md` US-05.

## Ce qui a été fait

| Fichier | Contenu |
|---|---|
| `borne.py` | Classe `Borne` (client OCPP 1.6) et fonction `lancer_borne()` |
| `main.py` | Lancement de 1 à 15 bornes en parallèle (`--bornes`, `--codes`, `--seed`) |
| `tests/test_borne.py` | 5 tests : démarrage, session complète, compteur, panne/réparation, bornes en parallèle |
| `tests/test_redemarrage.py` | 5 tests : pas de `transaction_id` en double ni de compteur qui recule après un redémarrage |
| `csms.py` | `transaction_id` unique même après un redémarrage du serveur central |
| `mesures.py` | Le compteur d'énergie part d'un index réaliste et ne recule jamais |
| `README.md` §10 | Procédure « Lancer la simulation » |
| `.env.example` | Réglages de la simulation (durées, mode démo) |

### Cycle de vie d'une borne

```
Connexion ws://127.0.0.1:9000/{code_borne}  (sous-protocole ocpp1.6)
  └─ BootNotification (fabricant, modèle)  →  Accepted, intervalle heartbeat
  └─ StatusNotification Available / NoError
  └─ en parallèle :
       • Heartbeat toutes les 60 s
       • MeterValues toutes les 30 s (valeurs de mesures.py)
       • boucle de sessions :
           pause aléatoire
           → Preparing → StartTransaction (badge) → Charging
           → durée aléatoire
           → StopTransaction (Local ou EVDisconnected) → Finishing → Available
```

- **Badges** : `CLI-0001` à `CLI-0003` (les 3 clients de `donnees-demo.apex`), et 10 % du temps un badge inconnu `INCONNU-xxxx` pour tester le cas « client introuvable » côté Salesforce.
- **`transaction_id`** : la borne garde **exactement** l'identifiant renvoyé par le serveur central.
- **Ordre des messages** : tous les messages d'une borne partent un par un (verrou), dans l'ordre logique.
- **MeterValues au repos** : `transaction_id` absent (→ `null` sur MQTT), puissance et courant à 0 (contrat §5.5).

### Interface pour VC-76 (pannes) et VC-80 (scénario de démo)

```python
borne = bornes["MRK-001"]                    # dictionnaire rempli par lancer_borne()

await borne.passer_en_panne("HighTemperature", "Température module 82 °C")
#   → StopTransaction (EmergencyStop) si une session est en cours
#   → StatusNotification Faulted / HighTemperature (info ≤ 50 caractères)
#   → plus aucune session tant que la borne n'est pas réparée

await borne.reparer()
#   → arrête la surchauffe (mesures.arreter_surchauffe())
#   → StatusNotification Available / NoError, les sessions reprennent

borne.statut, borne.code_erreur, borne.en_panne, borne.transaction_id   # pour la commande « etat »
borne.mesures.injecter_surchauffe(80)      # faire monter la température avant la panne
```

### Redémarrages sans incohérence

- **`transaction_id` (`csms.py`)** : Salesforce identifie une session par `Cle_Session__c = {code_borne}-{transaction_id}` (upsert). Le compteur repart donc du plus grand entre le dernier identifiant sauvegardé dans `data/dernier_transaction_id.txt` et l'heure actuelle en secondes. Exemple : `1795965282`, puis toujours plus grand, même après un redémarrage ou si le fichier est supprimé.
- **Compteur d'énergie (`mesures.py`)** : un vrai compteur ne revient jamais à zéro. L'index de départ est l'énergie que la borne aurait délivrée à puissance maximale depuis sa mise en service. La simulation ne dépassant jamais la puissance maximale, l'index repart toujours au-dessus de sa dernière valeur. L'énergie d'une session (fin − début) n'est pas modifiée.

### Conformité au contrat et à la conception

| Référence | Exigence | |
|---|---|---|
| Contrat §1 | OCPP 1.6, un seul connecteur (`connecteur_id = 1`), dates UTC ISO 8601 | ✅ |
| Contrat §3 | MeterValues toutes les 30 s, Heartbeat toutes les 60 s | ✅ valeurs par défaut |
| Contrat §5.3 | `transaction_id` unique par borne | ✅ unique tout court, même après redémarrage |
| Contrat §6.1 | Statuts OCPP | ✅ Available, Preparing, Charging, Finishing, Faulted |
| Contrat §6.2 | Codes d'erreur, `info` ≤ 50 caractères | ✅ |
| Contrat §6.3 | Raisons d'arrêt | ✅ Local, EVDisconnected, EmergencyStop |
| Contrat §9 | Réparation manuelle → Available / NoError | ✅ `reparer()` |
| Diagramme d'états | Preparing/Charging → En charge, Faulted → Hors service, retour Available | ✅ |
| Injoignable | Aucun heartbeat pendant 3 min | ✅ heartbeat toutes les 60 s |

## Ce qu'il faut pour que ça marche

### Prérequis (une fois)

1. **Python** : depuis `simulator`

   ```powershell
   python -m venv .venv
   .\.venv\Scripts\Activate.ps1
   pip install -r requirements.txt
   ```

2. **Mot de passe Mosquitto** : **depuis la racine `voltcare`** (pas depuis `simulator`), Docker Desktop démarré, **avant** le premier `docker compose up`

   ```powershell
   docker run --rm -it -v "${PWD}/mosquitto:/mosquitto/config" eclipse-mosquitto:2 mosquitto_passwd -c /mosquitto/config/passwd voltcare
   docker run --rm --user root -v "${PWD}/mosquitto:/mosquitto/config" --entrypoint sh eclipse-mosquitto:2 -c "chmod 644 /mosquitto/config/passwd"
   docker compose up -d
   docker compose ps          # voltcare-mosquitto doit être « Up »
   ```

3. **`.env`** : `copy simulator\.env.example simulator\.env`, puis mettre le mot de passe Mosquitto dans `MQTT_PASSWORD`.

### Lancer (3 terminaux, `.venv` activé, dossier `simulator`)

```powershell
python csms.py                    # terminal 1 : serveur central
python main.py --bornes 3         # terminal 2 : bornes (sans option : les 15)
docker exec -it voltcare-mosquitto mosquitto_sub -u voltcare -P <mot_de_passe> -t "voltcare/bornes/#" -v   # terminal 3
```

**Mode démo** (dans `.env`) pour voir des sessions en moins d'une minute :

```text
MQTT_HOST=127.0.0.1
INTERVALLE_MESURES_S=10
PAUSE_MIN_S=10
PAUSE_MAX_S=30
SESSION_MIN_S=60
SESSION_MAX_S=90
```

L'historique est écrit dans `data/historique_<date>.csv`.

### Tests

```powershell
python -m pytest -q --ignore=tests/test_csms.py      # 75 tests, sans Mosquitto
```

`tests/test_csms.py` (VC-72) a besoin du serveur central déjà lancé.

### Problèmes rencontrés et solutions

| Symptôme | Cause | Solution |
|---|---|---|
| Mosquitto « Restarting », `docker exec` refusé | `mosquitto/passwd` est un **dossier** (créé par Docker car le fichier n'existait pas au `compose up`) | `docker compose down`, supprimer le dossier, refaire l'étape 2 |
| Logs Mosquitto : `Unable to open pwfile` | Le fichier `passwd` n'est lisible que par root | Commande `chmod 644` de l'étape 2 |
| `Connexion MQTT impossible sur localhost:1883` dans `csms.py` | Mosquitto arrêté ou en erreur | Vérifier `docker compose ps` ; le serveur reprend seul quand Mosquitto revient |
| Connexions lentes (~2 s par borne) sous Windows | `localhost` essaie d'abord IPv6 (`::1`) alors que le CSMS écoute en IPv4 | `CSMS_HOTE=127.0.0.1` (par défaut) et `MQTT_HOST=127.0.0.1` |
| Aucune session pendant plusieurs minutes | Durées par défaut du contrat (pause de 2 à 15 min) | Mode démo ci-dessus |

## Validation

- Tests : **75/75** (`pytest --ignore=tests/test_csms.py`), et les 7 tests de `test_csms.py` avec le serveur lancé.
- Essai réel sous Windows avec Mosquitto, 3 bornes : boot, Available, Preparing, Charging, sessions avec `transaction_id` `1795965282…284`, badges `CLI-0001`, `CLI-0002` et `INCONNU-3607`, mesures cohérentes (≈ 20,5 kW sur les bornes 22 kW, ≈ 10,6 kW sur la Wallbox 11 kW, courant = P / (3 × U), température qui monte en charge), heartbeat toutes les 60 s, fin de session et redémarrage sans `transaction_id` en double.

## Limites et suite

- **Console de commandes** `panne` / `reparer` / `etat` : à brancher par **VC-76** sur `passer_en_panne()` / `reparer()` et le dictionnaire `bornes`.
- **Reste de VC-82 (robustesse)** : reconnexion automatique des bornes si le serveur central redémarre, Mosquitto coupé (aujourd'hui le message est abandonné après 10 s d'attente), arrêt propre sur `Ctrl+C` (sessions fermées avec `Other`, puis `Unavailable`).
- **`horodatage`** des messages MQTT : heure de publication (moins d'une seconde d'écart avec l'heure de la borne), acceptable pour la démo.
