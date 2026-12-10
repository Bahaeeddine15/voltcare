# VC-101 (US-21 / VC-49) — Portail client : site, inscription, « Mon compte » et badge

**Auteur :** Bahae · **Sprint :** S6 (piste B) · **Débloque :** VC-102 (carte), VC-103 (mes recharges), VC-104 (signalement), VC-105 (qualification)

Un client crée son compte sur le portail, reçoit un code par email, se connecte et enregistre le numéro de son
badge RFID. À partir de là, chaque recharge faite avec ce badge lui est rattachée (`Session_Recharge__c.Client__c`,
par `BorneEventHandler`).

## Ce qui est dans le dépôt

| Fichier | Rôle |
|---|---|
| `classes/VoltCareSelfRegHandler` | Inscription : crée un Contact du compte « Clients VoltCare », un utilisateur avec le profil **VoltCare Client**, puis lui attribue le permission set `VoltCare_Client` |
| `classes/MonCompteController` | Page « Mon compte » : lit le client connecté, enregistre son badge (format vérifié, badge unique, uniquement **son** Contact) |
| `lwc/monCompte` | Composant de la page « Mon compte » |
| `lwc/accueilPortail` | Page d'accueil (Home) : bienvenue, état du badge (avec un bouton vers « Mon compte » s'il manque), raccourcis Carte / Mes recharges / Signaler |
| `lwc/pageAVenir` | Contenu provisoire des pages Carte, Mes recharges, Signaler (titre et texte réglables dans Experience Builder) : chaque sous-tâche le remplace par son composant |
| `permissionsets/VoltCare_Client` | + accès à `MonCompteController` |
| Tests | `MonCompteControllerTest` (7), `VoltCareSelfRegHandlerTest` (7), Jest `monCompte` (6), `accueilPortail` (4) et `pageAVenir` (2) |
| `simulator/` | Commande console `recharge CODE BADGE [MINUTES]` : session immédiate avec un badge choisi |

Le **contenu du site** (pages, en-tête, mise en page) est dans **`salesforce/portail/`**, un dossier de package à
part (déclaré dans `sfdx-project.json`) : `sf project deploy start --source-dir force-app` ne le déploie **pas**, pour
ne pas casser les déploiements vers les orgs perso, qui n'ont pas de portail. Seul l'intégrateur le déploie, vers
l'org de démo.

| Dossier `portail/main/default/` | Contenu |
|---|---|
| `digitalExperiences/site/Portail_VoltCare1/sfdc_cms__route/` | Une route (adresse) par page : `Mon_compte__c`, `Carte__c`, `Mes_recharges__c`, `Signaler__c` |
| `digitalExperiences/site/Portail_VoltCare1/sfdc_cms__view/` | Le contenu de chaque page (`home` → `c:accueilPortail`, `Mon_compte` → `c:monCompte`, les 3 autres → `c:pageAVenir`) |
| `digitalExperiences/.../sfdc_cms__themeLayout/scopedHeaderAndFooter` | En-tête commun à toutes les pages : la barre de navigation (et rien d'autre) |
| `navigationMenus/` | Le menu : Mon compte, Carte, Mes recharges, Signaler (+ lien Accueil) |
| `digitalExperienceConfigs/` | Lien entre le site et son adresse `/portail` |

Les réglages du site (*Network* : membres, inscription ; *CustomSite* : administrateur) ne sont **pas** versionnés :
ils contiennent l'email et le nom d'utilisateur de l'administrateur de l'org. Ils se règlent à la main (étape 5).

**Sécurité** (`docs/conception/securite.md` §8) : toutes les pages exigent une connexion, sauf l'inscription et la
connexion ; le client n'a aucun droit sur les scores ni les codes d'erreur (permission set `VoltCare_Client`) ;
le contrôleur prend le Contact de l'utilisateur connecté côté serveur et n'écrit que `Badge_RFID__c` ; un badge déjà
pris renvoie un message neutre, sans dire à qui il appartient.

## Mise en place dans l'org (intégrateur)

Commandes depuis `salesforce\`. **Ordre important** : le handler doit être déployé avant de créer le site.

**1. Déployer**

```powershell
sf project deploy start --source-dir force-app --target-org voltcare-demo --dry-run --test-level RunLocalTests
sf project deploy start --source-dir force-app --target-org voltcare-demo --test-level RunLocalTests
```

**2. Autoriser l'envoi d'emails** (sinon le code de vérification ne part pas)

Setup → *Deliverability* → *Access level* : **All email** → Save.

**3. Activer Digital Experiences** (une seule fois par org)

Setup → *Digital Experiences* → *Settings* → cocher **Enable Digital Experiences** → Save.
Pas de nom de domaine à choisir : il vient du *My Domain* de l'org (domaines améliorés), par exemple
`orgfarm-…-dev-ed.develop.my.site.com`. Ne pas modifier *My Domain* : l'adresse de l'org changerait
(connexion `sf` et valeurs `SF_` de la passerelle à refaire).

**3 bis. Donner un rôle au propriétaire du compte « Clients VoltCare »**

Salesforce ne crée un utilisateur du portail que si le propriétaire du compte a un **rôle**. Vérifier :

```powershell
sf data query --target-org voltcare-demo --query "SELECT Name, Owner.Name, Owner.UserRole.Name FROM Account WHERE Name = 'Clients VoltCare'"
```

Si `OWNER.USERROLE.NAME` est vide : Setup → *Users* → ce propriétaire → *Edit* → *Role* : **Responsable réseau** → Save.

**4. Créer le site**

Setup → *All Sites* → **New** → modèle **Build Your Own (LWR)** → Name `Portail VoltCare`, URL `portail` → Create.

**5. Réglages du site** (Experience Builder → menu ☰ → *Administration*, ou Setup → *All Sites* → *Workspaces*)

- *Members* : ajouter le profil **VoltCare Client** (et votre profil d'administrateur pour tester) → Save.
- *Members* : la liste des profils est filtrée sur « Internal » : choisir **External** puis *Find* pour voir
  VoltCare Client. Garder aussi le permission set **VoltCare_Client**.
- *Login & Registration* :
  - cocher **Allow customers and partners to self-register** ;
  - *Registration Page Type* : **Configurable Self-Reg Page** (disponible sur un site LWR) ;
  - *User Fields* : Last Name, First Name, Email ;
  - *Configurable Self-Reg Handler* : **VoltCareSelfRegHandler** (ne pas en générer un autre) ;
  - *Execute Registration As* : l'administrateur (son rôle et ses droits servent à créer le client) ;
  - *Verification Method* : **Email** ; cocher **Include Password** ;
  - *Profile* : **VoltCare Client** ; *Account* : **Clients VoltCare** → Save.
- *Settings* (Experience Builder → ⚙ *Settings* → *General*) : **décocher** « Public can access the site » →
  toutes les pages exigent une connexion, sauf connexion et inscription.

Si *Configurable Self-Reg Page* n'est pas proposé pour un site LWR, recréer le site avec le modèle
**Customer Account Portal** (étapes identiques).

**6. Pages** : déployer le contenu du site depuis le dépôt (les 4 pages et leurs composants)

```powershell
sf project deploy start --source-dir portail --target-org voltcare-demo
```

Puis recharger Experience Builder : les pages *Mon compte*, *Carte*, *Mes recharges*, *Signaler* y apparaissent.
⚠️ Un composant glissé dans la zone du haut va dans l'**en-tête du site** (affiché sur toutes les pages), pas dans
la page : toujours le déposer dans *Column 1*.

**7. Menu, accès et publication** (Experience Builder)

- Menu de navigation : ajouter les 4 pages (*Site Pages*) ;
- ⚙ *Settings* → *General* : **décocher** « Public can access the site » ;
- **Publish**, puis *Administration* → *Settings* → **Activate**.

Ou en ligne de commande : `sf community publish --name "Portail VoltCare" --target-org voltcare-demo`.

**8. Après une modification dans Experience Builder** : la récupérer dans le dépôt, puis vérifier le diff.
Le menu (`NavigationMenu`) est récupéré dans `force-app/` : le **déplacer dans `portail/main/default/navigationMenus/`**
(sinon les déploiements vers les orgs sans portail échouent)

```powershell
sf project retrieve start --metadata DigitalExperienceBundle:site/Portail_VoltCare1 NavigationMenu --target-org voltcare-demo
```

## Vérifier (« fini quand »)

1. Ouvrir l'adresse du site dans une **fenêtre privée** (Setup → *All Sites* → *URL*) → **Sign up** :
   prénom, nom, une vraie adresse email.
2. Saisir le code reçu par email, choisir un mot de passe → on arrive connecté sur le portail.
3. Menu **Mon compte** → badge `CLI-0042` → **Enregistrer le badge** → « Badge CLI-0042 enregistré. »
4. Simulateur et passerelle lancés, dans la console du simulateur : `recharge MRK-002 CLI-0042 2`.
5. Dans Salesforce (depuis `salesforce\`) :

```powershell
sf data query --target-org voltcare-demo --query "SELECT Name, Borne__r.Code_Borne__c, Id_Tag__c, Client__r.Name, Statut__c, Energie_kWh__c FROM Session_Recharge__c WHERE Id_Tag__c = 'CLI-0042' ORDER BY Date_Debut__c DESC LIMIT 3"
```

La session de MRK-002 a pour client le nouveau Contact.

## Connexion avec l'adresse email

La page de connexion Salesforce demande un **nom d'utilisateur**. Le handler d'inscription
utilise donc l'**adresse email telle quelle** comme nom d'utilisateur : le client se connecte
avec son email, et le champ s'appelle « Adresse email » sur les pages *Login* et *Forgot Password*.

Un nom d'utilisateur est unique sur tout Salesforce : si l'email est déjà pris (dans l'org ou
dans une autre org Salesforce), l'inscription affiche « Un compte existe déjà avec cette adresse
email… ». Le client utilise alors une autre adresse.

Clients inscrits avant ce changement (nom d'utilisateur `email.voltcare`) : remettre l'email
comme nom d'utilisateur.

```powershell
sf data update record --target-org voltcare-demo --sobject User --where "Username='<email>.voltcare'" --values "Username='<email>'"
```

## Erreurs fréquentes

| Symptôme | Cause | Correction |
|---|---|---|
| Pas d'email de code | Deliverability en « System email only » | Étape 2 |
| Inscription : « Insufficient privileges » | Le profil invité du site n'a pas accès au handler | Experience Builder → *Settings* → *General* → profil invité → *Apex Class Access* : ajouter `VoltCareSelfRegHandler` |
| Inscription : erreur sur le propriétaire du compte / « portal account owner must have a role » | Le propriétaire de « Clients VoltCare » n'a pas de rôle | Étape 3 bis |
| Inscription : limite de licences | 5 utilisateurs *Customer Community Login* au plus sur l'org | Désactiver un client de test (Setup → *Users*) |
| « Mon compte » : « Cette page est réservée aux clients… » | Connecté avec un utilisateur interne | Tester avec un compte client du portail |
| « Mon compte » ne s'affiche pas (erreur Apex) | Permission set `VoltCare_Client` non attribué (client créé avant ce ticket) | `sf org assign permset --name VoltCare_Client --on-behalf-of <username du client> --target-org voltcare-demo` |
| Inscription : « Un compte existe déjà avec cette adresse email » | L'email sert déjà de nom d'utilisateur (dans l'org ou une autre org Salesforce) | Se connecter avec cet email, ou s'inscrire avec une autre adresse |
| La session n'a pas de client | Badge saisi différent de celui de la recharge, ou recharge lancée **avant** d'enregistrer le badge | Le rattachement se fait au début de la session |
