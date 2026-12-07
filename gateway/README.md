# Passerelle MQTT -> Salesforce

La passerelle écoute Mosquitto, valide chaque message selon
`contracts/valider.py`, ignore les messages invalides et les doublons, convertit
les messages en événements `Borne_Event__e` puis les envoie à Salesforce par lots
toutes les 2 secondes.

Références : `docs/contrat-mqtt.md` §7, `docs/contrat-platform-event.md` §5.

| Fichier | Rôle |
|---|---|
| `main.py` | Abonnement MQTT, validation, anti-doublon, file d'envoi (VC-83) |
| `conversion.py` | Message MQTT → `Borne_Event__e` (contrat Platform Event §3) |
| `salesforce.py` | Jeton OAuth Client Credentials, envoi par lots, nouveaux essais, fichiers d'échec (VC-84) |
| `config.py` | Lecture de la configuration Salesforce dans `gateway/.env` |
| `renvoyer_echecs.py` | Renvoie à la main un fichier de `gateway/echecs/` |

## Ce que fait la passerelle

- `boot`, `status`, `session/start` et `session/stop` deviennent des événements
  `BOOT`, `STATUT`, `SESSION_DEBUT` et `SESSION_FIN`. `meter` et `heartbeat` sont
  validés mais pas transmis tels quels (agrégation horaire et détection des
  bornes injoignables : VC-87, VC-88).
- **Message invalide** : journalisé, ignoré et republié tel quel sur
  `voltcare/erreurs` (contrat MQTT §7 règle 1).
- **Doublon** (`message_id` déjà vu) : ignoré.
- **Session MQTT persistante** (`client_id` fixe `voltcare-passerelle`) :
  Mosquitto garde les messages QoS 1 (boot, statut, sessions) reçus pendant un
  arrêt de la passerelle et les livre à sa reconnexion. Ne lancer qu'une seule
  passerelle à la fois avec ce `client_id`.
- **Envoi à Salesforce** toutes les 2 s, par lots de 200 au plus (API
  *sObject Collections*, `allOrNone: false`) :
  - jeton expiré (401) → nouveau jeton puis nouvel envoi ;
  - erreur réseau ou 5xx → 3 nouveaux essais après 2 s, 4 s puis 8 s ;
  - toujours en échec → lot écrit dans `gateway/echecs/AAAA-MM-JJ.jsonl` ;
  - événement refusé par Salesforce (`success: false`) → journalisé, pas de
    nouvel essai (l'erreur vient des données).
- `Ctrl+C` arrête la passerelle **après** avoir envoyé ce qui reste dans la file.

## Mise en place Salesforce (une fois par org, par l'intégrateur)

Depuis `salesforce/`, avec l'alias de l'org (ici `voltcare-demo`) :

**1. Déployer le Permission Set et le Platform Event**

```powershell
sf project deploy start --source-dir force-app/main/default/permissionsets/VoltCare_Passerelle.permissionset-meta.xml force-app/main/default/objects/Borne_Event__e --target-org voltcare-demo
```

**2. Créer l'utilisateur « Passerelle VoltCare »** (licence Salesforce
Integration, accès API uniquement, Permission Set `VoltCare_Passerelle`) :

```powershell
sf apex run --file scripts/apex/creer-utilisateur-passerelle.apex --target-org voltcare-demo
```

Noter le nom d'utilisateur affiché à la fin (`passerelle.voltcare.<id org>@example.com`).

**3. Créer l'External Client App** (Setup → *External Client App Manager* →
*New External Client App*) :

| Écran | Réglage |
|---|---|
| Basic Information | Nom : `VoltCare Passerelle` ; e-mail de contact : le vôtre ; Distribution State : **Local** |
| API (Enable OAuth Settings) | Cocher *Enable OAuth* ; Callback URL : `https://localhost` (non utilisée) ; OAuth Scope : **Manage user data via APIs (api)** uniquement |
| Flow Enablement | Cocher **Enable Client Credentials Flow** |

Enregistrer, puis onglet **Policies** → *Edit* → *OAuth Policies* :

- cocher **Enable Client Credentials Flow** ;
- **Run As (Username)** : l'utilisateur créé à l'étape 2, **en minuscules** (Salesforce enregistre le nom en minuscules et refuse sinon l'enregistrement).

Enregistrer. Onglet **Settings** → *OAuth Settings* → **Consumer Key and
Secret** (code de vérification envoyé par e-mail) : copier la clé et le secret.

> Si l'org ne propose pas encore les External Client Apps, une Connected App
> fait la même chose (App Manager → New Connected App, mêmes réglages ; le
> « Run As » se règle dans *Manage* → *Edit Policies* → *Client Credentials Flow*).
> L'activation peut prendre quelques minutes.

**4. Renseigner `gateway/.env`** (jamais sur GitHub) :

```ini
SF_DOMAINE=https://<votre-domaine>.develop.my.salesforce.com   # Setup → My Domain
SF_CLIENT_ID=<Consumer Key>
SF_CLIENT_SECRET=<Consumer Secret>
```

**5. Vérifier la connexion** (obtient un jeton, ne publie rien) :

```powershell
python gateway/main.py --verifier-salesforce
```

Réponse attendue : `Connexion Salesforce OK : https://...`. Une erreur
`invalid_client` ou `invalid_grant` signifie une clé/un secret erronés, un
« Run As » manquant ou une app pas encore active (attendre quelques minutes).

Chaque membre de l'équipe peut utiliser la même app : l'intégrateur lui transmet
la clé et le secret **en privé** (jamais dans le dépôt ni dans le groupe).

## Qui utilise quelles valeurs ?

`SF_DOMAINE`, `SF_CLIENT_ID` et `SF_CLIENT_SECRET` appartiennent à **une org**, pas à une personne :

| Objectif | Valeurs dans `gateway/.env` |
|---|---|
| Envoyer vers **l'org de démo** | Les trois valeurs de l'app « VoltCare Passerelle » de l'org de démo, transmises **en privé** par l'intégrateur. Aucune configuration Salesforce à faire. **Une seule personne à la fois** envoie vers l'org de démo (les 15 bornes sont les mêmes enregistrements pour tout le monde). |
| Envoyer vers **sa propre org** | Ses propres valeurs : suivre la *Mise en place Salesforce* ci-dessus dans son org. |
| **Développer** sans Salesforce | Laisser les trois vides : mode affichage seul. |

Pour retirer l'accès à quelqu'un : régénérer le secret de l'app (*Settings → OAuth Settings → Consumer Key and Secret*) et ne transmettre le nouveau qu'aux bonnes personnes.

## Lancement avec le simulateur

`simulator/demarrer.ps1` (Windows) et `simulator/demarrer.sh` démarrent la passerelle automatiquement, avant les bornes, si `gateway/.env` existe :

- Windows : la passerelle s'ouvre **dans sa propre fenêtre** ;
- Linux / macOS : journaux dans `gateway/passerelle.log` (`tail -f gateway/passerelle.log`) ;
- `-SansPasserelle` / `--sans-passerelle` : simulateur seul.

À l'arrêt (`quitter`), le script attend 3 s pour que les derniers statuts partent, puis arrête la passerelle. Arrêter la passerelle avec `Ctrl+C` ou `SIGTERM` envoie aussi ce qui reste dans sa file.

## Problèmes fréquents

| Erreur | Cause et solution |
|---|---|
| « Enter a valid execution user for the OAuth client credentials flow » en enregistrant l'app | Le *Run As* contient des majuscules : le saisir **en minuscules**, tel que renvoyé par `sf data query --query "SELECT Username FROM User WHERE Alias = 'passvc'"`. |
| `invalid_client` / `invalid_grant` au `--verifier-salesforce` | Clé ou secret erronés, *Run As* manquant, ou app pas encore active (attendre 2 à 5 min). |
| `ModuleNotFoundError: No module named 'requests'` | `python -m pip install -r gateway/requirements.txt` |
| `does not contain a valid Salesforce DX project` | Lancer les commandes `sf` depuis `salesforce/`. |

## Configuration et lancement

Copier `gateway/.env.example` vers `gateway/.env`, puis :

- remplacer `change_me` par le mot de passe du compte Mosquitto `passerelle`
  (voir `mosquitto/README.md`) ;
- renseigner `SF_DOMAINE`, `SF_CLIENT_ID` et `SF_CLIENT_SECRET` pour envoyer à
  Salesforce. **Si les trois sont vides**, la passerelle tourne en *mode
  affichage seul* : elle affiche les événements en JSON sans rien envoyer ;
- `AGREGATION_INTERVALLE_MINUTES` : durée d'une période de mesures agrégées
  (VC-87). Laisser **60** : une `Mesure_Borne__c` par heure, comme l'attend
  l'API IA (24 mesures au plus sur 24 h). Mettre `1` uniquement pour voir
  rapidement des mesures arriver pendant un test, puis revenir à 60.

Depuis la racine du dépôt :

```powershell
docker compose up -d mosquitto
python -m pip install -r gateway/requirements.txt
python gateway/main.py
```

Puis lancer le simulateur (`simulator/demarrer.ps1` ou `python simulator/main.py`).
Avec le trigger VC-85 déployé, le statut des bornes change dans Salesforce en
quelques secondes : par exemple `panne MRK-001 GroundFailure` dans la console du
simulateur → borne MRK-001 « Hors service ».

## Fichiers d'échec

Un lot qui n'a pas pu être envoyé après 3 essais est ajouté à
`gateway/echecs/AAAA-MM-JJ.jsonl` (une ligne par événement, avec la raison).
Ce dossier est ignoré par Git. Pour le renvoyer une fois le problème réglé :

```powershell
python gateway/renvoyer_echecs.py gateway/echecs/2026-12-03.jsonl
```

Le fichier est renommé en `.renvoye` si tout est passé.

## Tests

Depuis la racine du dépôt (aucun accès réseau, Salesforce est simulé) :

```powershell
python -m pytest -q gateway/tests
```
