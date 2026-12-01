# VoltCare — Scénario de démonstration du simulateur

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

**Durée indicative : 5 à 7 minutes**, selon le temps nécessaire à l'apparition des événements.

> Ce scénario valide la partie simulateur et MQTT. La création du ticket Salesforce, son affectation, la notification Telegram et la mise à jour du tableau de bord doivent être vérifiées séparément dans le test E2E-1.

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
- Le serveur CSMS s'arrête proprement.
- Mosquitto est arrêté s'il a été démarré par le script.

Le terminal affiche :

```text
Arret du serveur CSMS...
CSMS arrete proprement.

Arret de Mosquitto...
Mosquitto est arrete.

Demonstration terminee.
```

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

**Limite de validation :** ce test confirme le fonctionnement local du simulateur et de son flux MQTT. Il ne constitue pas à lui seul une validation complète du critère E2E-1 dans Salesforce.

## 6. Remarque sur Linux et macOS

Le script `simulator/demarrer.sh` a passé une vérification syntaxique avec Git Bash sous Windows.

Son exécution complète sous Linux ou macOS reste à tester.