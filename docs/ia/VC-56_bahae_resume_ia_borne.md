# VC-56 (US-28) — Résumé IA de la borne (Agentforce)

**Auteur :** Bahae · **Exigence :** BF-11 (bonus)

Depuis le ticket ou la fiche de la borne, le technicien clique sur **Générer le résumé** et obtient : pannes
récentes, tendance de température, score de risque et facteurs, points à vérifier sur place.

## Fonctionnement

1. `ResumeBorneController` vérifie que l'utilisateur a accès au ticket (ou à la borne).
2. Apex **calcule les faits** : état, score et facteurs, pannes des 90 derniers jours, température des 24 dernières
   heures mesurées comparée aux jours précédents (écart de 2 °C ou plus = hausse ou baisse).
3. Le modèle de prompt `Resume_Borne` (Prompt Builder) **rédige** le résumé à partir de ces seuls faits.
4. Le composant `resumeBorne` affiche le résumé ; « Voir les données utilisées » permet de le vérifier.

Si Agentforce ne répond pas (quota, droit manquant), les données de la borne sont affichées à la place et l'erreur
est écrite dans `Integration_Log__c` (source `AGENTFORCE`).

**Données envoyées à l'IA** : dates, codes d'erreur, statuts, mesures, score. Jamais de nom de client ou de
technicien, ni de texte libre (objet, description du ticket).

**Quota** : une génération = une requête Einstein. Rien n'est généré à l'ouverture de la page, seulement au clic.

## Fichiers

| Fichier | Rôle |
|---|---|
| `classes/ResumeBorneController` (+ Test) | Accès, calcul des faits, appel au modèle |
| `lwc/resumeBorne` | Carte sur les pages du ticket et de la borne |
| `salesforce/agentforce/…/Resume_Borne` | Modèle de prompt, dans un dossier à part : une org sans Einstein refuserait le déploiement de `force-app` |
| `classes/JournalIntegration` | Écrit désormais en mode système (un technicien n'a aucun droit sur le journal) |

## Mise en place (org de démo, une seule fois)

1. Setup → **Einstein Setup** → *Turn on Einstein*.
2. Attribuer **Prompt Template Manager** à l'intégrateur et **Prompt Template User** aux techniciens et responsables.
3. Déployer `force-app`, puis `agentforce`.
