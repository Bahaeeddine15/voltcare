# VoltCare — Scénario de démonstration (simulateur et Salesforce)

## 1. Objectif

Ce scénario permet de démontrer le fonctionnement du simulateur VoltCare avec 15 bornes, Mosquitto et le serveur central CSMS.

La démonstration couvre :
- Le lancement de l'environnement en une commande.
- La connexion des 15 bornes.
- La réception des messages MQTT.
- La simulation d'une surchauffe sur `MRK-001`.
- La réparation manuelle de la borne.
- La reprise de son fonctionnement.
- L'arrêt propre de l'environnement.
- Dans Salesforce (partie 3 bis) : bornes à jour en temps réel, panne « Hors service » en moins de 10 s, sessions, réparation, borne injoignable, mesures horaires et journal d'intégration.

**Durée indicative : 5 à 7 minutes**, selon le temps nécessaire à l'apparition des événements.

- Résumé IA de la borne (Agentforce) et paiement d'une recharge (Stripe, mode test) : partie 3 ter.

> Prévoir environ 3 minutes de plus pour la partie 3 ter.

## 2. Préparation

Avant de commencer :

- Se placer à la racine du projet `voltcare`.
- Vérifier que Docker Desktop est démarré.
- Vérifier que le fichier `mosquitto/README.md` est disponible pour consulter les informations de connexion locales.
- Préparer deux terminaux PowerShell.

**Terminal 1 :** lancement et contrôle du simulateur.

**Terminal 2 :** observation des messages MQTT.

## 3. Déroulement minute par minute

### 0:00 — Lancement de l'environnement

Dans le terminal 1, depuis la racine du projet :

```powershell
.\simulator\demarrer.ps1
```

Le script démarre automatiquement :
- Mosquitto avec Docker Compose, s'il n'est pas déjà actif.
- La passerelle MQTT → Salesforce, dans sa propre fenêtre (sauf avec `-SansPasserelle` ou sans `gateway/.env`).
- Le serveur central CSMS.
- Les 15 bornes simulées.

**Résultat attendu :**
- Le serveur CSMS démarre sur le port 9000.
- Les 15 bornes se connectent.
- Les BootNotifications sont acceptées.
- Les bornes sont initialement disponibles (`Available / NoError`).
- L'invite de commande `VoltCare>` apparaît.

Le mode démo désactive les pannes aléatoires et réduit la durée des sessions pour rendre les événements plus visibles.

### 1:00 — Observation des messages MQTT

Ouvrir le terminal 2.

Pour observer les messages de `MRK-001`, exécuter :

```powershell
docker compose exec mosquitto mosquitto_sub -h localhost -p 1883 -u voltcare -P "<MOT_DE_PASSE_LOCAL>" -t "voltcare/bornes/MRK-001/#" -v
```

Remplacer `<MOT_DE_PASSE_LOCAL>` par le mot de passe configuré localement. Le consulter dans les informations locales de Mosquitto. Ne jamais inscrire le vrai mot de passe dans ce document ou dans Git.

**Résultat attendu :**

Plusieurs types de messages peuvent apparaître :

| Topic | Événement |
|---|---|
| `.../boot` | Démarrage de la borne |
| `.../status` | Changement de statut |
| `.../heartbeat` | Signal de vie |
| `.../meter` | Mesures périodiques |
| `.../session/start` | Début d'une recharge |
| `.../session/stop` | Fin d'une recharge |

Les mesures sont publiées toutes les 30 secondes et les heartbeats toutes les 60 secondes, conformément au contrat MQTT.

### 2:00 — Simulation de la surchauffe

Dans le terminal 1, à l'invite `VoltCare>`, exécuter :

```text
panne MRK-001
```

**Résultat attendu dans le terminal du simulateur :**
- Une panne de surchauffe est déclenchée sur `MRK-001`.
- La session éventuellement active est interrompue.
- Le statut de la borne passe à `Faulted`.
- Le code d'erreur devient `HighTemperature`.

**Résultat attendu dans le terminal MQTT :**

Un message apparaît sur :

```text
voltcare/bornes/MRK-001/status
```

Avec notamment :

```json
{
  "code_borne": "MRK-001",
  "statut": "Faulted",
  "code_erreur": "HighTemperature"
}
```

Une mesure MQTT peut également montrer l'augmentation de la température (`temperature_c`).

### 4:00 — Réparation de la borne

Dans le terminal 1, exécuter :

```text
reparer MRK-001
```

**Résultat attendu dans le terminal du simulateur :**

La réparation est prise en compte et le statut de la borne revient à :

```text
Available / NoError
```

**Résultat attendu dans le terminal MQTT :**

Un nouveau message est publié sur :

```text
voltcare/bornes/MRK-001/status
```

Avec les valeurs :

```json
{
  "code_borne": "MRK-001",
  "statut": "Available",
  "code_erreur": "NoError"
}
```

La remise en service est manuelle dans le simulateur en version 1.0 : aucun topic de commande Salesforce vers la borne n'est utilisé.

### 5:00 — Vérification de l'état

Dans le terminal 1, exécuter :

```text
etat
```

**Résultat attendu :**

La borne `MRK-001` doit être affichée comme disponible, sans erreur.

Selon l'activité du simulateur, une nouvelle session peut ensuite démarrer automatiquement. On peut alors observer les messages `Preparing`, `session/start` et `Charging` dans le terminal MQTT.

### 6:00 — Arrêt propre

Dans le terminal 1, exécuter :

```text
quitter
```

**Résultat attendu :**
- Les sessions actives sont clôturées.
- Les bornes passent à `Unavailable`.
- Les connexions des bornes sont arrêtées.
- La passerelle envoie ses derniers événements puis s'arrête.
- Le serveur CSMS s'arrête proprement.
- Mosquitto est arrêté s'il a été démarré par le script.

Le terminal affiche :

```text
Envoi des derniers evenements a Salesforce...
Passerelle arretee.
Arret du serveur CSMS...
CSMS arrete proprement.

Arret de Mosquitto...
Mosquitto est arrete.

Demonstration terminee.
```

## 3 bis. Partie Salesforce (VC-94) — de la borne à l'org de démo

Cette partie montre la chaîne complète : **simulateur → Mosquitto → passerelle → Salesforce**. Elle se déroule en même temps que la partie 3, avec l'org de démo ouverte à côté.

### Préparation supplémentaire

- `gateway/.env` rempli avec les valeurs de l'**org de démo** (voir `gateway/README.md`), puis vérifié :

  ```powershell
  python gateway/main.py --verifier-salesforce
  ```

  Réponse attendue : `Connexion Salesforce OK : https://...`.
- Trigger, handlers et purge déployés sur l'org de démo (`salesforce/README.md`).
- Une seule personne envoie vers l'org de démo pendant la démonstration.
- Dans le navigateur : l'application **VoltCare** ouverte sur la fiche de la borne **MRK-001**.

Au lancement (`.\simulator\demarrer.ps1`), la passerelle démarre automatiquement **dans sa propre fenêtre** (étape `[3/5]`), avant les bornes. Pour lancer le simulateur sans Salesforce : `.\simulator\demarrer.ps1 -SansPasserelle`.

### 0:30 — Les bornes apparaissent dans Salesforce

**Fenêtre de la passerelle :** `Lot envoyé à Salesforce : 15 événement(s), 0 refusé(s)` (les 15 BOOT), puis les statuts.

**Salesforce :** fiche MRK-001 → *Statut* « Disponible », *Statut OCPP* `Available`, *Joignable* coché, *Date dernier contact* à l'heure actuelle.

### 2:00 — Panne → « Hors service » en quelques secondes

Dans le terminal du simulateur :

```text
panne MRK-001 GroundFailure
```

> `GroundFailure` est immédiat. `panne MRK-001` (surchauffe) met environ 2 minutes à dépasser 65 °C : à réserver pour montrer la montée en température.

**Salesforce (actualiser la fiche) :** *Statut* « Hors service », *Statut OCPP* `Faulted`, *Dernier code d'erreur* `GroundFailure`.

**Mesurer le délai** (objectif contrat Platform Event §7 : moins de 10 s). Depuis `salesforce/` :

```powershell
sf data query --query "SELECT Code_Borne__c, Statut__c, Date_Dernier_Statut__c, LastModifiedDate FROM Borne__c WHERE Code_Borne__c = 'MRK-001'" --target-org voltcare-demo
```

Délai = `LastModifiedDate` (traitement dans Salesforce) − `Date_Dernier_Statut__c` (envoi par la borne). Répéter 3 fois (panne / réparation) et noter les résultats dans la partie 5.

### 3:00 — Sessions de recharge

Fiche MRK-001 → liste associée des **sessions** : une session « En cours » apparaît au démarrage d'une charge, puis « Terminée » avec l'énergie (kWh) et la durée. Une session coupée par la panne passe « Interrompue ».

### 4:00 — Réparation

```text
reparer MRK-001
```

**Salesforce :** retour à « Disponible » / `Available`.

**Clôture du ticket (VC-99) — toujours dans cet ordre :**

1. `reparer MRK-001` dans le simulateur **d'abord** : la borne renvoie `Available`.
2. **Puis** clôturer le ticket « Panne » dans Salesforce (Statut « Clôturé », Résolution « Réparé » obligatoire) : le flow `Cloture_Intervention` remet la borne « Disponible ».

Dans l'ordre inverse, Salesforce affiche la borne « Disponible » alors que le simulateur la garde en `Faulted` (`Statut_OCPP__c` reste « Faulted » jusqu'au prochain statut envoyé).

### 5:00 — Borne injoignable (facultatif, 3 minutes)

Arrêter une seule borne n'est pas possible depuis la console ; pour le montrer, arrêter le simulateur (`quitter`) sans arrêter la passerelle, attendre 3 minutes : les bornes passent *Joignable* = faux (leur statut ne change pas). Au redémarrage du simulateur, elles redeviennent joignables.

### Mesures horaires et journal

- **Mesures :** une `Mesure_Borne__c` par borne et par heure. Pour en voir pendant la démonstration, mettre `AGREGATION_INTERVALLE_MINUTES=1` dans `gateway/.env` **avant** le lancement, puis remettre `60` après.
- **Journal :** onglet *Integration Logs* → vue « Erreurs des dernières 24 h ». Elle doit rester vide pendant une démonstration normale.

### Score de risque IA (sprint 6, VC-96)

Le score est recalculé chaque heure à HH:05 par Salesforce (`docs/ia/VC-96(VC-43)_bahae_score_risque_horaire.md`). Il ne lit que des heures pleines : préparer la scène à l'avance.

**Avant la démonstration (au moins 1 h avant) :** simulateur et passerelle lancés, puis depuis `salesforce\` :
`sf apex run --file scripts/apex/historique-mesures-demo.apex --target-org voltcare-demo` (24 h d'historique ; MRK-001 et RBT-003 ont un historique « chaud »).

**Pendant la démonstration :**

1. Au moins 20 minutes avant une heure pleine, dans la console du simulateur : `usure MRK-001`. La borne chauffe vers 63-64 °C sans tomber en panne.
2. Après l'heure pleine (mesure agrégée reçue à HH:00), attendre le calcul planifié de HH:05, ou le lancer tout de suite : `sf apex run --file scripts/apex/lancerScoreRisque.apex --target-org voltcare-demo`.
3. **Salesforce :** sur la fiche de MRK-001, *Score de risque* ≈ 85, niveau « Élevé », facteurs (`temperature_max_1h`, …). Avec VC-98, un ticket de maintenance préventive est créé et affecté au technicien.
4. `reparer MRK-001` : la borne refroidit ; son score redescend au calcul de l'heure suivante.

Sans le script d'historique, une borne mise en usure monte à ≈ 55 « Moyen » après une heure, puis grimpe à mesure que les heures chaudes s'accumulent.

## 3 ter. Résumé IA et paiement (VC-56 et VC-55)

### À faire le jour même, avant la démonstration

Depuis `salesforce\`, **dans cet ordre** (les mesures fictives doivent dater du jour) :

```powershell
sf apex run --file scripts/apex/historique-mesures-demo.apex --target-org voltcare-demo
sf apex run --file scripts/apex/tendance-temperature-demo.apex --target-org voltcare-demo
sf apex run --file scripts/apex/lancerScoreRisque.apex --target-org voltcare-demo
```

- Attendre environ 30 secondes, puis vérifier que MRK-001 a un score élevé (≈ 85).
- Ces scripts font passer MRK-001 et RBT-003 au-dessus de 70 : si aucun ticket n'est ouvert, un ticket préventif est créé et une **vraie alerte Telegram** part.
- Portail : se connecter avec le compte client de démo dans une fenêtre privée, ouvrir « Mes recharges » (le premier chargement est lent) et vérifier qu'il reste **au moins une session « Terminée » non payée**.
- Chaque clic sur « Générer le résumé » consomme une requête Einstein, en nombre limité : ne pas multiplier les essais.

### Résumé IA de la borne (≈ 1 min 30)

1. Connecté en technicien, ouvrir un ticket affecté, par exemple celui de MRK-001.
2. Carte **« Résumé IA de la borne »** → **Générer le résumé**.
3. **À montrer :** pannes récentes, température « en hausse », score et facteurs en clair, points à vérifier sur place.
4. Cliquer sur **« Voir les données utilisées »** : l'IA ne fait que rédiger, les chiffres sont calculés par Apex.

**Plan B :** si Agentforce ne répond pas, la carte affiche quand même les données de la borne. C'est un comportement prévu, à expliquer au jury.

### Paiement d'une recharge (≈ 1 min 30)

1. Portail → « Mes recharges » → **Payer** sur une session « Terminée ».
2. Page Stripe : carte `4242 4242 4242 4242`, date future, CVC et nom quelconques.
3. Retour sur le portail : message vert, session **« Payée »**.
4. **À dire :** la carte est saisie chez Stripe ; Salesforce interroge ensuite Stripe avant d'enregistrer le paiement. Aucun argent réel : une clé de production est refusée.

**Plan B :** si le retour vers le portail est long, rouvrir « Mes recharges » dans un nouvel onglet : la page vérifie elle-même le paiement en attente. Ne pas payer une seconde fois.

## 4. Vérification finale

Après l'arrêt, depuis la racine du projet, exécuter :

```powershell
docker compose ps
```

**Résultat attendu :** aucun conteneur actif si le script a lui-même démarré Mosquitto.

## 5. Résultats du test réalisé

Le scénario a été exécuté le 01/12/2026 sur Windows avec PowerShell.

| Vérification | Résultat |
|---|---|
| Démarrage de Mosquitto | Réussi |
| Démarrage du serveur CSMS | Réussi |
| Connexion des 15 bornes | Réussie |
| Réception des messages MQTT | Réussie |
| Déclenchement de la surchauffe de `MRK-001` | Réussi |
| Publication de `Faulted / HighTemperature` | Réussie |
| Réparation de `MRK-001` | Réussie |
| Publication de `Available / NoError` | Réussie |
| Reprise d'une session de recharge | Observée |
| Arrêt propre des bornes et des sessions | Réussi |
| Arrêt du serveur CSMS | Réussi |
| Arrêt de Mosquitto | Réussi |
| Vérification avec `docker compose ps` | Aucun conteneur actif |

**Limite de validation :** ce test confirme le fonctionnement local du simulateur et de son flux MQTT.

### Partie Salesforce (VC-94) — test du 07/12/2026 sur l'org de démo

Exécuté sous Windows avec `.\simulator\demarrer.ps1`, passerelle connectée à l'org de démo.

| Vérification | Résultat |
|---|---|
| Passerelle démarrée par `demarrer.ps1` (fenêtre séparée, avant les bornes) | Réussi |
| Jeton Salesforce obtenu | Réussi |
| 15 BOOT reçus dans Salesforce | Réussi (premier lot : 34 événements, 0 refusé) |
| Messages gardés par Mosquitto pendant l'arrêt de la passerelle, livrés au démarrage | Observé (3 événements) |
| Doublons MQTT ignorés | Observé (12 messages rejoués par les bornes) |
| Panne `GroundFailure` → « Hors service » | Réussi |
| Délai mesuré n° 1 / 2 / 3 (objectif < 10 s) | **1 s / 1 s / 2 s** |
| Réparation → « Disponible » | Réussi |
| Arrêt : derniers statuts reçus, passerelle arrêtée | Réussi |
| Session « En cours » puis « Terminée » (kWh, durée) | Réussi (constaté dans l'org le 30/12 sur les sessions du 09 au 14/12) |
| Session « Interrompue » par une panne | Non vérifié dans Salesforce (4 sessions clôturées `Other` au démarrage) |
| Borne injoignable après 3 min, puis joignable | Injoignable : réussi (15 bornes, après l'arrêt du 14/12). Retour joignable : vérifié côté passerelle seulement (voir ci-dessous) |
| `Mesure_Borne__c` créées (intervalle 1 min) | Événements vérifiés côté passerelle (voir ci-dessous) ; création dans Salesforce non vérifiée |
| Vue « Erreurs des dernières 24 h » vide | Non vérifié |

Délais mesurés avec `LastModifiedDate − Date_Dernier_Statut__c` sur `MRK-001` (horodatages à la seconde, soit environ 1 à 2 s) :

| Essai | Action | `Date_Dernier_Statut__c` (borne) | `LastModifiedDate` (Salesforce) | Délai |
|---|---|---|---|---|
| 1 | `panne MRK-001 GroundFailure` | 23:30:51 | 23:30:52 | 1 s |
| 2 | `reparer MRK-001` | 23:32:00 | 23:32:01 | 1 s |
| 3 | `panne MRK-001 GroundFailure` | 23:32:30 | 23:32:32 | 2 s |

Remarque : au démarrage, la fenêtre du CSMS affiche une trace `opening handshake failed` : elle vient de la vérification du port 9000 par le script (connexion ouverte puis fermée sans requête WebSocket) et est sans conséquence.

### Passerelle en mode affichage seul — test du 30/12/2026 (Linux, sans Salesforce)

`MRK-001` et `MRK-002`, `AGREGATION_INTERVALLE_MINUTES=1`, mesures toutes les 10 s, heartbeat toutes les 30 s.

| Vérification | Résultat |
|---|---|
| `SESSION_DEBUT` puis `SESSION_FIN` avec compteurs | Réussi (7 sessions) |
| `MESURE_AGREGEE` chaque minute (température, tension, puissance, énergie) | Réussi (9 événements) |
| `MRK-002` coupée à 22:54:39 → `INJOIGNABLE` | Réussi à 22:57:32 (dernier message environ 3 min avant) |
| `MRK-002` relancée à 22:58:14 → `JOIGNABLE` | Réussi à 22:58:14 |

### Résumé IA et paiement — test du 23/12/2026 sur l'org de démo

| Vérification | Résultat |
|---|---|
| Résumé généré par l'administrateur, puis par le technicien depuis son ticket (CAS-002) | Réussi |
| Résumé de MRK-001 : température en hausse, score 87, niveau Élevé | Réussi |
| Paiement de 10,00 MAD avec la carte de test, session « Payée » | Réussi (retour vers le portail lent) |

## 6. Remarque sur Linux et macOS

Le script `simulator/demarrer.sh` a passé une vérification syntaxique avec Git Bash sous Windows. Le 07/12/2026, il a été exécuté de bout en bout sous Linux (avec la passerelle en mode affichage seul) : 15 BOOT et les statuts reçus par la passerelle, `MRK-001` en `Faulted` après `panne MRK-001 GroundFailure`, puis arrêt propre (passerelle, CSMS). Avec `demarrer.sh`, les journaux de la passerelle sont dans `gateway/passerelle.log` (`tail -f gateway/passerelle.log`).
