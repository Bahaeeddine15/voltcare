# Passerelle MQTT -> Salesforce

La passerelle écoute Mosquitto, valide chaque message selon
`contracts/valider.py`, ignore les messages invalides et les doublons, puis
place les événements `Borne_Event__e` dans une file en mémoire. Elle affiche
chaque événement prêt à envoyer. L'envoi à Salesforce est traité par une tâche
distincte.

Cette première version convertit `boot`, `status`, `session/start` et
`session/stop`. Les messages `meter` et `heartbeat` sont validés, mais ne sont
pas transmis comme événements directs.

## Configuration et lancement

Depuis la racine du dépôt, copier `gateway/.env.example` vers `gateway/.env`,
puis remplacer `change_me` par le mot de passe choisi pour le compte Mosquitto
`passerelle` (voir `mosquitto/README.md`). Si le broker était déjà démarré lors
de l'ajout du compte, le redémarrer pour qu'il recharge son fichier de mots de
passe. Installer les dépendances dans l'environnement Python utilisé pour la
passerelle :

```powershell
docker compose restart mosquitto
python -m pip install -r gateway/requirements.txt
python gateway/main.py
```

Le broker doit être démarré (`docker compose up -d`) et le simulateur lancé.
Les événements sont affichés en JSON sur la sortie standard et restent dans la
file en mémoire en attendant la future tâche d'envoi Salesforce. `Ctrl+C` arrête
la passerelle.

## Tests

Depuis la racine du dépôt :

```powershell
python -m pytest -q gateway/tests
```
