# VC-55 (US-27) — Payer une recharge (Stripe, mode test)

**Auteur :** Bahae · **Exigence :** BF-10 (bonus)

Dans « Mes recharges », le client paie une session **terminée** sur la page de paiement hébergée par Stripe.
Aucun argent réel : seules les clés de **test** sont acceptées.

## Fonctionnement

1. **Payer** → `PaiementStripeController.demarrerPaiement` calcule le montant et crée une page Stripe Checkout.
   La session passe à « En attente ».
2. Le client saisit sa carte **chez Stripe** : VoltCare ne la voit jamais.
3. Stripe renvoie vers « Mes recharges ». `verifierPaiement` demande à Stripe si la page est payée, vérifie la
   session, le montant et la devise, puis enregistre « Payée ». L'adresse de retour n'est pas une preuve.

Si le client paie puis ferme l'onglet, la session reste « En attente ». À la prochaine ouverture de « Mes recharges »,
la page interroge Stripe et la marque « Payée ». **Reprendre** fait la même vérification avant de rouvrir le paiement :
le client ne paie jamais deux fois.

**Tarif** : 4,00 MAD/kWh, minimum 10,00 MAD (Stripe refuse les très petits montants). Constantes `PRIX_KWH_MAD` et
`MONTANT_MINIMUM_MAD` de `PaiementStripeController`.

**Limite connue** : pas de webhook. Un paiement dont le client ne revient pas n'est enregistré qu'à sa prochaine
visite de « Mes recharges ».

## Champs ajoutés à `Session_Recharge__c`

`Statut_Paiement__c` (vide, En attente, Payée), `Montant_MAD__c`, `Date_Paiement__c`, `Reference_Paiement__c`
(`pi_…`), `Stripe_Session_Id__c` (`cs_test_…`).

## Sécurité

- Clé secrète dans l'External Credential `VoltCare_Stripe` (chiffrée), jamais dans le dépôt ni dans le journal.
- Le client est l'utilisateur connecté ; il ne peut payer que ses sessions. Montant calculé côté serveur.
- L'appel part au nom du client : `VoltCare_Client` donne l'accès au principal `Appel_Stripe`. Il peut l'utiliser à
  travers Apex, pas lire la clé.
- Une réponse `livemode = true` (clé de production) est refusée.

## Mise en place (org de démo, une seule fois)

1. Compte Stripe en mode test → *Developers* → *API keys* → copier la **Secret key** `sk_test_…`.
2. Déployer `force-app`, publier le site.
3. Setup → **Named Credentials** → onglet *External Credentials* → **VoltCare Stripe** → *Principals* →
   `Appel_Stripe` → *Edit* → ajouter le paramètre `CleSecrete` avec la clé comme valeur → Save.

## Cartes de test

| Carte | Résultat |
|---|---|
| `4242 4242 4242 4242` | Paiement accepté |
| `4000 0000 0000 0002` | Carte refusée |

Date future quelconque, CVC quelconque.
