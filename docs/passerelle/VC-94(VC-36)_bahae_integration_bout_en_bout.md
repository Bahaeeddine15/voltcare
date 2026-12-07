# VC-94 (VC-36) — Intégration de bout en bout : simulateur → Mosquitto → passerelle → org de démo

## Objectif

Montrer, sur l'org de démo, qu'une panne du simulateur fait passer la borne « Hors service » dans Salesforce **en moins de 10 secondes** (US-08, contrat Platform Event §7), et vérifier tout le flux du sprint 5 : statuts, sessions, mesures horaires, borne injoignable, journal d'intégration.

Références : `docs/scenario-demo.md` (partie 3 bis), `gateway/README.md`, `docs/contrat-platform-event.md` §7.

## Ce qui a été fait

### 1. Correction bloquante : la passerelle ne démarrait plus

En lançant la passerelle comme un utilisateur (`python gateway/main.py`), elle échouait immédiatement :

```text
ModuleNotFoundError: No module named 'gateway'
```

**Cause :** les imports `from gateway.agregation ...` (VC-87) et `from gateway.surveillance ...` (VC-88) étaient placés **avant** la ligne qui ajoute la racine du dépôt au chemin Python. Les tests passaient quand même, car pytest, lancé depuis la racine, ajoute ce chemin lui-même.

**Correction :** imports déplacés après l'ajout du chemin, avec un commentaire. **Nouveau test** `test_main_se_lance_en_script_depuis_n_importe_quel_dossier` : il lance vraiment `python gateway/main.py` dans un autre dossier ; il échoue sur l'ancien code et passe sur le nouveau.

### 2. Arrêt propre par signal

La passerelle traite maintenant `SIGTERM` comme `Ctrl+C` : elle envoie ce qui reste dans sa file à Salesforce avant de quitter (nécessaire pour l'arrêt par `demarrer.sh`).

### 3. Passerelle dans les scripts de démarrage

| | `simulator/demarrer.ps1` (Windows) | `simulator/demarrer.sh` (Linux / macOS) |
|---|---|---|
| Démarrage | Étape `[3/5]`, **avant les bornes** (pour recevoir leurs BOOT), **dans sa propre fenêtre** | Étape `[3/5]`, en arrière-plan, journaux dans `gateway/passerelle.log` |
| Vérifications | `gateway/.env` présent (sinon avertissement, simulateur lancé sans passerelle), dépendances installées, passerelle toujours active après 3 s | Idem |
| Option | `-SansPasserelle` | `--sans-passerelle` |
| Arrêt | Pause de 3 s (dernier lot envoyé), puis arrêt de la passerelle, avant le CSMS | Pause de 3 s, puis `SIGTERM` (envoi de la file restante) |

`gateway/passerelle.log` est ignoré par Git.

### 4. Documentation

- `docs/scenario-demo.md` : nouvelle **partie 3 bis « Partie Salesforce »** (préparation, bornes visibles dans Salesforce, panne « Hors service » et **mesure du délai**, sessions, réparation, borne injoignable, mesures horaires, journal) et tableau de résultats à remplir.
- `gateway/README.md` : qui utilise quelles valeurs `SF_*` (org de démo partagée, sa propre org, développement), lancement avec le simulateur, *Run As* **en minuscules**, problèmes fréquents.

## Validation

- Tests passerelle : **47** (dont le nouveau test de lancement en script).
- `demarrer.sh` exécuté de bout en bout sous Linux (passerelle en mode affichage seul, broker MQTT local) :
  - étapes `[1/5]` à `[5/5]` dans l'ordre, passerelle démarrée avant les bornes ;
  - **15 BOOT** et les statuts reçus par la passerelle ;
  - `panne MRK-001 GroundFailure` → statut `Faulted` reçu ;
  - `quitter` → les **14 `Unavailable`** finaux reçus (MRK-001 reste `Faulted`) avant l'arrêt de la passerelle, puis arrêt du CSMS.
- `demarrer.ps1` : validé sous Windows le 07/12/2026 sur l'org de démo (voir ci-dessous).

## Mesure du délai sur l'org de démo

Méthode (aucun chronomètre nécessaire) : après chaque panne ou réparation, depuis `salesforce/` :

```powershell
sf data query --query "SELECT Code_Borne__c, Statut__c, Date_Dernier_Statut__c, LastModifiedDate FROM Borne__c WHERE Code_Borne__c = 'MRK-001'" --target-org voltcare-demo
```

Délai = `LastModifiedDate` (traitement par le trigger) − `Date_Dernier_Statut__c` (horodatage envoyé par la borne).

Résultats du 07/12/2026 (Windows, `demarrer.ps1`, org de démo) :

| Essai | Action | `Date_Dernier_Statut__c` (borne) | `LastModifiedDate` (Salesforce) | Délai mesuré |
|---|---|---|---|---|
| 1 | `panne MRK-001 GroundFailure` | 23:30:51 | 23:30:52 | **1 s** |
| 2 | `reparer MRK-001` | 23:32:00 | 23:32:01 | **1 s** |
| 3 | `panne MRK-001 GroundFailure` | 23:32:30 | 23:32:32 | **2 s** |

**Objectif atteint** : < 10 s à chaque essai (environ 1 à 2 s ; horodatages à la seconde).

## Vérifications sur l'org de démo

Détail dans `docs/scenario-demo.md` §5 (« Partie Salesforce (VC-94) »).

- **Validé :** passerelle lancée par `demarrer.ps1` dans sa propre fenêtre, jeton obtenu, 15 BOOT reçus (34 événements, 0 refusé), messages gardés par Mosquitto livrés au démarrage, doublons ignorés, panne → « Hors service », réparation → « Disponible », arrêt propre.
- **`demarrer.ps1` validé sous Windows** (il n'avait été vérifié que sous Linux avec `demarrer.sh`).
- **Pas encore testé sur l'org :** sessions (« Terminée » avec kWh et durée, « Interrompue »), borne injoignable puis joignable, `Mesure_Borne__c`, vue « Erreurs des dernières 24 h ». À vérifier lors de la répétition de la démonstration.

## Pour la suite (sprint 6)

- Score de risque IA horaire sur chaque borne (VC-43) : appel de l'API Azure depuis Salesforce.
- Création automatique du ticket de panne et affectation (VC-44) : à ajouter au scénario de démonstration.
