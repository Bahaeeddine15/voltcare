# VC-84 (VC-36) — Connexion Salesforce de la passerelle

## Objectif

Envoyer à Salesforce les événements `Borne_Event__e` préparés par la passerelle (VC-83), de façon sûre et robuste, pour qu'un changement de statut du simulateur arrive dans l'org en moins de 10 secondes (US-08).

Références : `docs/contrat-platform-event.md` §5 (authentification, requête, rythme, erreurs), `docs/conception/securite.md`, `gateway/README.md`.

## Ce qui a été fait

### 1. Envoi vers Salesforce (`gateway/salesforce.py`)

| Élément | Comportement (contrat §5) |
|---|---|
| Authentification | OAuth 2.0 **Client Credentials** : `POST {My Domain}/services/oauth2/token` avec la clé et le secret de l'External Client App. Le jeton est gardé en mémoire et réutilisé |
| Requête | API *sObject Collections* : `POST {instance_url}/services/data/v67.0/composite/sobjects`, `allOrNone: false`, **200 événements au plus** par appel. La version d'API est lue dans `salesforce/sfdx-project.json` |
| Rythme | La file est vidée **toutes les 2 s** (thread `EnvoyeurLots`) |
| Jeton expiré (401) | Nouveau jeton puis nouvel envoi du même lot |
| Erreur réseau ou 5xx | **3 nouveaux essais** après 2 s, 4 s puis 8 s |
| Échec après 3 essais | Lot écrit dans `gateway/echecs/AAAA-MM-JJ.jsonl` (une ligne par événement + la raison), à renvoyer avec `python gateway/renvoyer_echecs.py <fichier>` |
| Événement refusé (`success: false`) | Journalisé avec le message de Salesforce, **pas** de nouvel essai (l'erreur vient des données) |
| Arrêt (`Ctrl+C`) | Ce qui reste dans la file est envoyé avant de quitter |

### 2. Configuration (`gateway/config.py`, `gateway/.env`)

- `SF_DOMAINE`, `SF_CLIENT_ID`, `SF_CLIENT_SECRET` dans `gateway/.env` (**jamais sur GitHub**, `.env` est ignoré par Git).
- Les trois vides → **mode affichage seul** : la passerelle affiche les événements sans rien envoyer (utile pour travailler sans org).
- Configuration incomplète → la passerelle refuse de démarrer, avec un message clair.
- `python gateway/main.py --verifier-salesforce` : obtient un jeton sans rien publier, pour tester la configuration.

### 3. Côté Salesforce

| Élément | Détail |
|---|---|
| Utilisateur « Passerelle VoltCare » | Créé par `salesforce/scripts/apex/creer-utilisateur-passerelle.apex` : licence **Salesforce Integration**, profil *Minimum Access - API Only Integrations* (pas de connexion à l'interface) |
| Permission Set `VoltCare_Passerelle` | Déjà présent : uniquement **créer** des `Borne_Event__e` + *API Enabled*. Si les identifiants fuitaient, ils ne permettraient ni de lire ni de modifier les données |
| External Client App « VoltCare Passerelle » | Créée à la main dans Setup (étapes ci-dessous) : portée `api`, flux Client Credentials, **Run As** = l'utilisateur Passerelle |
| `Borne_Event__e` | Correction du libellé pluriel (« Brones Event » → « Bornes Event ») |

### 4. Corrections de la passerelle (suite à la revue de VC-83)

- **Message invalide** : republié tel quel sur `voltcare/erreurs` (contrat MQTT §7 règle 1).
- **Session MQTT persistante** (`client_id` fixe `voltcare-passerelle`, `clean_session=False`) : les messages QoS 1 envoyés pendant un arrêt de la passerelle ne sont plus perdus.
- **Une erreur inattendue sur un message** est journalisée et n'arrête plus la passerelle.

### 5. Tests

- `gateway/tests/test_salesforce.py` (17 tests) : jeton, réutilisation du jeton, 401, 5xx, erreur réseau, lots de 200, essais après 2/4/8 s, fichier d'échec, événement refusé, envoi à l'arrêt, boucle toutes les N s. Salesforce est simulé : aucun accès réseau.
- `gateway/tests/test_config.py` (3 tests) et 2 tests ajoutés dans `test_main.py` (republication sur `voltcare/erreurs`).
- Total passerelle : **32 tests**.
- Vérifié de bout en bout sur l'org de démo : `panne MRK-001 GroundFailure` dans le simulateur → MRK-001 « Hors service » dans Salesforce en quelques secondes, puis `reparer MRK-001` → « Disponible ».

## Ce qu'il faut pour que ça marche

### Une fois par org (intégrateur)

Depuis `salesforce/`, avec l'alias de l'org (`voltcare-demo` ou `voltcare-perso`) :

```powershell
# 1. Permission Set, Platform Event et trigger VC-85 (si pas déjà déployés)
sf project deploy start --source-dir force-app --target-org voltcare-demo

# 2. Utilisateur « Passerelle VoltCare »
sf apex run --file scripts/apex/creer-utilisateur-passerelle.apex --target-org voltcare-demo
```

Noter le nom d'utilisateur affiché, puis le vérifier **en minuscules** (Salesforce enregistre le nom en minuscules, et le champ *Run As* y est sensible) :

```powershell
sf data query --query "SELECT Username, IsActive FROM User WHERE Alias = 'passvc'" --target-org voltcare-demo
```

3. **Setup → External Client App Manager → New External Client App**
   - Nom `VoltCare Passerelle`, Distribution State **Local**
   - *Enable OAuth* : Callback URL `https://localhost`, scope **Manage user data via APIs (api)** uniquement
   - *Flow Enablement* : **Enable Client Credentials Flow**
4. Onglet **Policies** → *Edit* → *OAuth Policies* : **Enable Client Credentials Flow** et **Run As (Username)** = le nom d'utilisateur **en minuscules** de l'étape 2.
5. Onglet **Settings** → *OAuth Settings* → **Consumer Key and Secret** (code reçu par e-mail).

### Sur chaque PC

```powershell
python -m pip install -r gateway/requirements.txt
copy gateway\.env.example gateway\.env      # puis remplir MQTT_PASSWORD et SF_*
python gateway/main.py --verifier-salesforce
```

`SF_DOMAINE` = *Setup → My Domain → Current My Domain URL*. La clé et le secret sont transmis **en privé** par l'intégrateur (jamais dans le dépôt ni dans le groupe).

### Lancer la chaîne complète

```powershell
docker compose up -d mosquitto
python gateway/main.py                      # terminal 1
cd simulator; python csms.py                # terminal 2
cd simulator; python main.py                # terminal 3, puis : panne MRK-001 GroundFailure
```

## Problèmes rencontrés

| Problème | Cause | Solution |
|---|---|---|
| « Enter a valid execution user for the OAuth client credentials flow » | Nom d'utilisateur saisi avec des majuscules (`00Dfj…ATEAY`) | Le saisir en minuscules, tel que renvoyé par la requête `SELECT Username …` |
| `ModuleNotFoundError: No module named 'requests'` | Nouvelle dépendance | `python -m pip install -r gateway/requirements.txt` |
| `invalid_client` / `invalid_grant` au `--verifier-salesforce` | Clé/secret erronés, *Run As* manquant ou app pas encore active | Vérifier `gateway/.env`, attendre 2 à 5 min après la création de l'app |

## Pour la suite

- **VC-87** (Malika) : les `MESURE_AGREGEE` passent par la même file ; rien à changer côté envoi.
- **VC-88** (Aya) : les `INJOIGNABLE` / `JOIGNABLE` aussi.
- **VC-94** (intégration de bout en bout) : mesurer le délai panne → « Hors service » (objectif < 10 s, contrat §7) et l'ajouter au scénario de démo.
