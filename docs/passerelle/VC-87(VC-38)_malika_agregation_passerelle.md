# Documentation – Passerelle MQTT VoltCare

## Objectif

La passerelle assure l'intermédiaire entre les bornes de recharge qui publient leurs événements sur MQTT et le traitement côté VoltCare / Salesforce.

## Fonctionnement général

1. Les bornes publient leurs messages sur les topics MQTT du projet, selon la convention :
   `voltcare/bornes/{code_borne}/...`
2. La passerelle reçoit les messages et vérifie leur format et les informations nécessaires.
3. Les messages sont convertis vers le format interne attendu par le projet.
4. Les événements sont placés dans une file de traitement afin d'éviter de bloquer la réception MQTT pendant le traitement.
5. Les mesures sont agrégées à l'aide du composant `AgregateurMesures` avant leur transmission sous forme d'événements agrégés.
6. Les événements sont ensuite transmis au flux d'intégration Salesforce selon le contrat du projet.

## Historique CSV

Le mécanisme d'historisation conserve les messages MQTT bruts dans des fichiers CSV journaliers, afin de garder une trace des données reçues et de permettre leur exploitation ultérieure.

Convention de fichier :
`data/historique_AAAA-MM-JJ.csv`

Le répertoire de données générées doit rester local et ne pas être versionné si le `.gitignore` du projet l'exclut déjà.

## Configuration et lancement

- Vérifier les variables de configuration MQTT dans le fichier `.env` (hôte, port et, si nécessaire, identifiants).
- Vérifier que le broker Mosquitto est démarré et accessible.
- Activer l'environnement virtuel Python du simulateur / de la passerelle.
- Installer les dépendances à partir du fichier de dépendances du projet.
- Lancer le composant selon le point d'entrée prévu dans le dépôt.

Exemple de vérification de l'environnement :

```powershell
python --version
pip list
```

## Vérifications à effectuer

- Le broker MQTT est accessible.
- Les messages publiés sur `voltcare/bornes/{code_borne}/...` sont reçus.
- Un message invalide est rejeté ou journalisé sans arrêter la passerelle.
- La file de traitement permet de continuer à recevoir des messages.
- Les mesures agrégées contiennent les champs attendus par le contrat Salesforce.
- Les fichiers CSV journaliers sont créés et contiennent une ligne par message brut reçu.
- Les fichiers de données générées ne sont pas ajoutés au dépôt Git.

## À retenir

La passerelle sépare la réception MQTT, la validation / conversion, le traitement asynchrone et l'agrégation. L'historique CSV conserve les données brutes pour faciliter le diagnostic et les analyses ultérieures.

> Adapter les commandes de lancement à l'arborescence et au point d'entrée réellement présents dans le dépôt.
