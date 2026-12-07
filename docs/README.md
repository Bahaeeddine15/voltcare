# Documentation et conception

## Simulateur (sprint 4)

Fiches de réalisation des sous-tâches du simulateur, dans `simulateur/` :

| Fiche | Sujet |
|---|---|
| `VC-72(VC-33)_aya_csms.md` | Serveur central OCPP 1.6 (CSMS) |
| `VC-73(VC-33)_aymane_publisher.md` | Republication MQTT au format du contrat |
| `VC-74(VC-33)_bahae_borne.md` | Borne simulée (client OCPP) |
| `VC-75(VC-33)_safia_mesures.md` | Modèle physique des mesures |
| `VC-76(VC-33)_hanane_injection_pannes_reparation.md` | Injection de pannes et réparation |
| `VC-77(VC-35)_malika_historique.md` | Historique brut en CSV |
| `VC-79(VC-33)_bahae_contrat_mqtt.md` | Schémas JSON du contrat MQTT et validateur |

## Passerelle (sprint 5)

Fiches de réalisation des sous-tâches de la passerelle MQTT → Salesforce, dans `passerelle/` :

| Fiche | Sujet |
|---|---|
| `VC-84(VC-36)_bahae_connexion_salesforce.md` | Connexion Salesforce : OAuth Client Credentials, envoi par lots, essais, fichiers d'échec |
| `VC-87(VC-38)_malika_agregation_passerelle.md` | Agrégation horaire des mesures dans la passerelle |
| `VC-87(VC-38)_malika_mesures_purge_salesforce.md` | `Mesure_Borne__c` et purge planifiée côté Salesforce |
| `VC-94(VC-36)_bahae_integration_bout_en_bout.md` | Intégration de bout en bout sur l'org de démo, passerelle dans les scripts de démarrage |

## IA (sprint 5)

Fiches de réalisation des sous-tâches IA, dans `ia/` :

| Fiche | Sujet |
|---|---|
| `VC-90(VC-41)_aya_indicateurs_dataset.md` | Calcul des 10 indicateurs du contrat IA et dataset étiqueté |
| `VC-91(VC-41)_malika_entrainement_modele.md` | Entraînement et évaluation du modèle de prédiction (ROC AUC 0,81) |
