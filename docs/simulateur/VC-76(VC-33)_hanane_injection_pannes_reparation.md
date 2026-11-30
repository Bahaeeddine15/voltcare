# VC-76 — Injection de pannes et réparation

## Objectif

Permettre de simuler des pannes sur les bornes VoltCare pendant l'exécution du simulateur, puis de les réparer manuellement.

La fonctionnalité permet de :
- déclencher une surchauffe progressive sur une borne ;
- déclencher directement une panne à partir d'un code d'erreur OCPP 1.6 ;
- arrêter une session de recharge en cours avec la raison `EmergencyStop` lorsqu'une panne survient ;
- remettre une borne en service avec le statut `Available` et le code d'erreur `NoError` ;
- consulter l'état des 15 bornes depuis la console ;
- simuler, si elle est activée, une probabilité de panne aléatoire à chaque mesure.

Références : `docs/contrat-mqtt.md` (§6.1, §6.2, §6.3 et §9).

---

## Ce qui a été fait

| Fichier | Rôle |
|---|---|
| `pannes.py` | Validation des codes d'erreur, injection de surchauffe, surveillance de la température et déclenchement des pannes aléatoires |
| `main.py` | Console interactive : injection d'une panne, réparation, consultation des états et sortie du simulateur |
| `mesures.py` | Modèle thermique : montée progressive de la température pendant une surchauffe et refroidissement après son arrêt |
| `tests/test_pannes.py` | Tests unitaires des codes d'erreur, de l'injection, du seuil de température et des pannes aléatoires |
| `tests/test_borne.py` | Vérification de l'intégration panne/réparation avec le cycle de vie d'une borne |

La fonctionnalité s'appuie sur les opérations de panne et de réparation de la classe `Borne` et sur la publication des changements de statut via le serveur central et MQTT.

---

## Commandes de la console

Les commandes sont saisies dans le terminal où le simulateur affiche l'invite `VoltCare>`.

### 1. Injecter une surchauffe

```text
panne MRK-001 surchauffe
```

La température de la borne augmente progressivement au fil des mesures. Lorsque la température atteint le seuil configuré, la borne passe à :

```text
Faulted / HighTemperature
```

Si une session de recharge est en cours, elle est arrêtée avec la raison OCPP `EmergencyStop`. Le nouveau statut est ensuite publié sur MQTT.

### 2. Injecter une panne directe

Exemple :

```text
panne CAS-002 GroundFailure
```

Le statut passe directement à `Faulted / GroundFailure`. Une session en cours est arrêtée avec `EmergencyStop`.

Autre exemple :

```text
panne CAS-003 OverCurrentFailure
```

### 3. Réparer une borne

```text
reparer MRK-001
```

La réparation arrête l'injection de surchauffe, remet le statut à `Available`, remet le code d'erreur à `NoError` et publie le nouveau statut sur MQTT. La borne peut ensuite reprendre son fonctionnement normal.

### 4. Consulter l'état des bornes

```text
etat
```

La commande affiche l'état des 15 bornes, y compris celles qui ne sont pas connectées au simulateur.

Exemple :

```text
--- État des 15 bornes ---
MRK-001 : Available / NoError
MRK-002 : Available / NoError
...
CAS-002 : Faulted / GroundFailure
...
RBT-005 : Available / NoError
```

### 5. Quitter le simulateur

```text
quitter
```

---

## Codes d'erreur pris en charge

Les valeurs suivent le contrat MQTT, §6.2.

| Code OCPP | Signification / scénario |
|---|---|
| `HighTemperature` | Surchauffe |
| `GroundFailure` | Défaut de terre |
| `OverCurrentFailure` | Surintensité |
| `OverVoltage` | Surtension réseau |
| `UnderVoltage` | Sous-tension réseau |
| `ConnectorLockFailure` | Défaillance du verrouillage du câble |
| `PowerMeterFailure` | Défaillance du compteur d'énergie |
| `EVCommunicationError` | Problème de communication avec le véhicule |
| `InternalError` | Erreur interne |
| `OtherError` | Autre erreur |

`NoError` correspond au fonctionnement normal. Ce n'est pas un code de panne à injecter.

---

## Fonctionnement de la surchauffe

La surchauffe est simulée progressivement à l'aide du modèle thermique de `mesures.py`.

Paramètres utilisés dans `pannes.py` :

| Paramètre | Valeur |
|---|---:|
| Seuil de déclenchement (`SEUIL_TEMPERATURE_C`) | 65 °C |
| Intensité ajoutée pour la surchauffe (`INTENSITE_SURCHAUFFE_C`) | 80 °C |

Le modèle thermique fait évoluer la température à chaque mesure. Lorsque la température atteint le seuil, la surveillance déclenche `HighTemperature`.

Lors de la réparation, l'injection de surchauffe est arrêtée. La température redescend progressivement selon le modèle thermique ; elle n'est pas remise instantanément à la température ambiante.

---

## Pannes aléatoires

La probabilité de panne aléatoire est configurable dans `.env` :

```env
# 0.0 = désactivé
PROBA_PANNE=0.0
```

- `0.0` : aucune panne aléatoire ; valeur utilisée pour la démonstration contrôlée.
- Une valeur supérieure à `0.0` et inférieure ou égale à `1.0` active les pannes aléatoires.
- La probabilité est évaluée à chaque mesure.
- Aucune panne aléatoire n'est déclenchée si la borne est déjà en panne ou si une surchauffe est en cours.
- Les valeurs hors de l'intervalle `[0.0, 1.0]` sont refusées.

Après une modification de `.env`, redémarrer le simulateur pour relire la configuration.

Ne jamais ajouter de mot de passe MQTT réel dans ce fichier de documentation ni dans Git.

---

## Publication MQTT

Les changements de statut sont publiés conformément au contrat MQTT sur le topic :

```text
voltcare/bornes/{code_borne}/status
```

Exemples :
- pendant une panne : `statut = Faulted` et `code_erreur = HighTemperature` ;
- après réparation : `statut = Available` et `code_erreur = NoError`.

Le message contient l'enveloppe commune du contrat (`version`, `message_id`, `code_borne`, `horodatage`) ainsi que les champs de statut.

Pour observer les messages, depuis la racine du projet `voltcare`, avec Mosquitto démarré :

```powershell
docker compose exec mosquitto mosquitto_sub -h localhost -p 1883 -u voltcare -P "<mot_de_passe>" -t "voltcare/bornes/MRK-001/status" -v
```

Remplacer `<mot_de_passe>` par le mot de passe local du broker. Ne pas enregistrer ce secret dans le dépôt.

---

## Tests automatisés

### Tests généraux du simulateur

Depuis le dossier `simulator`, avec l'environnement virtuel activé :

```powershell
python -m pytest -v --ignore=tests/test_csms.py
```

Résultat obtenu :

```text
94 passed in 8.98s
```

Ces tests couvrent notamment les mesures, le cycle de vie des bornes, la validation des codes d'erreur, l'injection de surchauffe, les pannes directes, les pannes aléatoires et la publication MQTT.

### Tests du serveur central CSMS

Le serveur CSMS doit être démarré dans un autre terminal avant de lancer :

```powershell
python -m pytest -v tests/test_csms.py
```

Résultat obtenu :

```text
7 passed in 14.60s
```

Les tests vérifient `BootNotification`, `StatusNotification`, `Heartbeat`, `StartTransaction`, `MeterValues`, `StopTransaction` et une session complète.

**Bilan : 101 tests réussis** (94 tests généraux et 7 tests CSMS exécutés séparément).

Un avertissement `PytestDeprecationWarning` concernant la configuration de `pytest-asyncio` apparaît pendant l'exécution. Il ne correspond pas à un échec de test.

---

## Validation manuelle réalisée

Les scénarios suivants ont été exécutés avec le simulateur, le CSMS et Mosquitto.

| Scénario | Résultat observé |
|---|---|
| Surchauffe sur `MRK-001` | `Faulted / HighTemperature` |
| Arrêt d'une session pendant la panne | `Reason.emergency_stop` dans les logs |
| Réparation de `MRK-001` | `Available / NoError` |
| Panne directe `GroundFailure` sur `CAS-002` | `Faulted / GroundFailure` |
| Réparation de `CAS-002` | `Available / NoError` |
| Panne directe `OverCurrentFailure` sur `CAS-003` | `Faulted / OverCurrentFailure` |
| Réparation de `CAS-003` | `Available / NoError` |
| Publication MQTT | Messages de panne et de réparation observés sur le topic `status` |

Exemple simplifié du statut MQTT observé après réparation :

```json
{
  "version": "1.0",
  "code_borne": "MRK-001",
  "statut": "Available",
  "code_erreur": "NoError"
}
```

Le message réel contient également son `message_id`, son `horodatage` et son `connecteur_id`, conformément au contrat.

### Délai de déclenchement de la surchauffe

Le critère de démonstration vise une détection de la surchauffe en moins de 2 minutes.

La panne a bien été déclenchée et la session a été arrêtée, mais le dernier essai ne permet pas de confirmer précisément le délai : l'heure de saisie de la commande `panne ... surchauffe` n'était pas enregistrée dans les logs. Il reste donc à refaire une mesure chronométrée ou à ajouter un horodatage au démarrage de l'injection pour valider formellement ce critère.

---

## Procédure de démonstration

1. Vérifier que Mosquitto et le serveur CSMS sont démarrés.
2. Démarrer le simulateur avec les bornes souhaitées.
3. Vérifier que `PROBA_PANNE=0.0` dans `.env` pour éviter les pannes aléatoires pendant la démonstration.
4. S'abonner au topic MQTT de statut de la borne à observer.
5. Dans le terminal du simulateur, saisir :

   ```text
   panne MRK-001 surchauffe
   ```

6. Attendre le passage à `Faulted / HighTemperature` et vérifier l'arrêt d'une éventuelle session avec `EmergencyStop`.
7. Saisir :

   ```text
   reparer MRK-001
   ```

8. Vérifier le retour à `Available / NoError` dans la console et sur MQTT.
9. Utiliser `etat` pour consulter l'état des 15 bornes.

---

## Limites et améliorations possibles

- Mesurer et documenter précisément le délai entre la commande de surchauffe et le passage à `Faulted`, afin de confirmer le critère des moins de 2 minutes.
- Ajouter un horodatage explicite au lancement de l'injection de panne pour faciliter cette mesure.
- Réaliser, si nécessaire, une démonstration supplémentaire de chaque code d'erreur pris en charge.
- Conserver `PROBA_PANNE=0.0` pour les démonstrations reproductibles et n'activer les pannes aléatoires que pour les essais dédiés.

---

## Historique

| Version | Date | Modification |
|---|---|---|
| 1.0 | 29/11/2026 | Documentation de VC-76 : injection de pannes, surchauffe progressive, réparation, console interactive, publication MQTT et validation par tests |
