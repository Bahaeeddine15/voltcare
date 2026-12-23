import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getMesRecharges from '@salesforce/apex/MesRechargesController.getMesRecharges';
import demarrerPaiement from '@salesforce/apex/PaiementStripeController.demarrerPaiement';
import verifierPaiement from '@salesforce/apex/PaiementStripeController.verifierPaiement';
import { ouvrirPage } from 'c/redirection';

/** Rafraîchissement automatique : nouvelles recharges et sessions en cours sans recharger la page. */
export const INTERVALLE_ACTUALISATION_MS = 15000;

const PAYEE = 'Payée';
const EN_ATTENTE = 'En attente';

/**
 * VC-103 — Page « Mes recharges » du portail client.
 *
 * Affiche le résumé mensuel (énergie, nombre, durée moyenne, dernière recharge)
 * et l'historique des sessions du client connecté, avec filtres mois / ville.
 * Toutes les données viennent de MesRechargesController.getMesRecharges(mois, ville) ;
 * le composant ne fabrique aucune donnée de session. Le ContactId n'est jamais
 * manipulé côté client : il est dérivé de l'utilisateur connecté côté serveur.
 *
 * VC-55 — Le bouton « Payer » ouvre la page de paiement Stripe (mode test). Au retour,
 * l'adresse contient ?session=…&paiement=retour : Apex demande alors à Stripe si la
 * session est payée ; ce que dit l'adresse n'est jamais pris pour une preuve.
 */
export default class MesRecharges extends NavigationMixin(LightningElement) {
    resultat;
    sessionsDecorees = [];
    moisOptions = [];
    villeOptions = [{ label: 'Toutes les villes', value: '' }];
    selectedMois;
    selectedVille = '';
    chargement = true;
    erreur;
    message;
    messageType;
    paiementEnCours = false;
    /** Paiements en attente déjà vérifiés auprès de Stripe : une seule fois par ouverture de page. */
    paiementsVerifies = new Set();

    minuterie;
    numeroRequete = 0;
    surVisibilite = () => {
        if (document.visibilityState === 'visible') {
            this.charger(true);
        }
    };

    /** Bouton « Précédent » depuis Stripe : le navigateur réaffiche la page figée, boutons désactivés. */
    surRetourNavigateur = (event) => {
        if (event.persisted) {
            this.paiementEnCours = false;
            this.afficherMessage(undefined);
            this.paiementsVerifies.clear();
            this.charger(true);
        }
    };

    connectedCallback() {
        this.selectedMois = moisCourant();
        this.moisOptions = genererMoisOptions();
        this.charger();
        this.traiterRetourPaiement();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.minuterie = setInterval(() => {
            if (document.visibilityState !== 'hidden') {
                this.charger(true);
            }
        }, INTERVALLE_ACTUALISATION_MS);
        document.addEventListener('visibilitychange', this.surVisibilite);
        window.addEventListener('pageshow', this.surRetourNavigateur);
    }

    disconnectedCallback() {
        clearInterval(this.minuterie);
        document.removeEventListener('visibilitychange', this.surVisibilite);
        window.removeEventListener('pageshow', this.surRetourNavigateur);
    }

    /**
     * @param silencieux true pour le rafraîchissement automatique : pas d'indicateur
     *        de chargement, et une erreur passagère ne vide pas l'écran.
     */
    async charger(silencieux = false) {
        const numero = ++this.numeroRequete;
        if (!silencieux) {
            this.chargement = true;
            this.erreur = undefined;
        }
        try {
            const res = await getMesRecharges({ mois: this.selectedMois, ville: this.selectedVille });
            // Une réponse plus ancienne (ex. avant un changement de filtre) est ignorée.
            if (numero !== this.numeroRequete) {
                return;
            }
            this.erreur = undefined;
            this.resultat = res;
            this.selectedMois = res.mois;
            this.sessionsDecorees = (res.sessions || []).map(decorer);
            // Les villes proposées viennent de `villesDisponibles`, calculé par Apex sur
            // tout le mois AVANT le filtre ville : la liste reste complète et une autre
            // ville reste sélectionnable même quand une ville est déjà filtrée.
            this.villeOptions = construireVilleOptions(res.villesDisponibles);
            this.verifierPaiementsEnAttente();
        } catch (e) {
            if (numero !== this.numeroRequete || silencieux) {
                return;
            }
            this.erreur = messageDe(e);
            this.resultat = undefined;
            this.sessionsDecorees = [];
        } finally {
            if (numero === this.numeroRequete) {
                this.chargement = false;
            }
        }
    }

    changerMois(event) {
        this.selectedMois = event.detail.value;
        this.selectedVille = '';   // nouveau mois : on réaffiche toutes les villes
        this.charger();
    }

    changerVille(event) {
        this.selectedVille = event.detail.value;
        this.charger();
    }

    async payer(event) {
        const sessionId = event.target.dataset.id;
        this.paiementEnCours = true;
        this.afficherMessage('Ouverture de la page de paiement sécurisée…');
        try {
            const paiement = await demarrerPaiement({ sessionId, cheminRetour: window.location.pathname });
            if (paiement.url && !paiement.erreur) {
                // Le bouton reste désactivé : le navigateur quitte la page.
                ouvrirPage(paiement.url);
                return;
            }
            this.afficherResultatPaiement(paiement);
            this.charger(true);
        } catch (e) {
            this.afficherMessage(messageDe(e), 'alerte');
        }
        this.paiementEnCours = false;
    }

    /** Retour de Stripe : le client a payé (« retour ») ou renoncé (« annule »). */
    async traiterRetourPaiement() {
        const parametres = new URLSearchParams(window.location.search);
        const issue = parametres.get('paiement');
        const sessionId = parametres.get('session');
        if (!issue || !sessionId) {
            return;
        }
        // Adresse nettoyée : recharger la page ne doit pas rejouer le message.
        window.history.replaceState(window.history.state, '', window.location.pathname);
        this.paiementsVerifies.add(sessionId);
        if (issue !== 'retour') {
            this.afficherMessage('Paiement annulé. Vous pouvez le reprendre quand vous voulez.');
            return;
        }
        this.afficherMessage('Vérification du paiement…');
        try {
            this.afficherResultatPaiement(await verifierPaiement({ sessionId }));
            this.charger(true);
        } catch (e) {
            this.afficherMessage(messageDe(e), 'alerte');
        }
    }

    /**
     * Le client a pu payer puis fermer l'onglet avant de revenir : la session est restée
     * « En attente ». On le vérifie en silence ; seul un paiement confirmé est annoncé.
     */
    async verifierPaiementsEnAttente() {
        if (this.paiementEnCours) {
            return;
        }
        const aVerifier = this.sessionsDecorees.filter(
            (s) => s.statutPaiement === EN_ATTENTE && !this.paiementsVerifies.has(s.id)
        );
        aVerifier.forEach((s) => this.paiementsVerifies.add(s.id));
        const resultats = await Promise.all(
            aVerifier.map((s) => verifierPaiement({ sessionId: s.id }).catch(() => null))
        );
        const confirme = resultats.find((r) => r && r.statut === PAYEE);
        if (confirme) {
            this.afficherResultatPaiement(confirme);
            this.charger(true);
        }
    }

    afficherResultatPaiement(paiement) {
        if (paiement.erreur) {
            this.afficherMessage(paiement.erreur, 'alerte');
        } else if (paiement.statut === PAYEE) {
            this.afficherMessage('Paiement confirmé. Merci, votre recharge est réglée.', 'succes');
        } else {
            this.afficherMessage('Le paiement n’est pas encore confirmé. Vous pouvez le reprendre ci-dessous.', 'alerte');
        }
    }

    afficherMessage(texte, type) {
        this.message = texte;
        this.messageType = type;
    }

    get messageClasse() {
        return this.messageType ? `message message_${this.messageType}` : 'message';
    }

    ouvrirMonCompte() {
        this[NavigationMixin.Navigate]({
            type: 'comm__namedPage',
            attributes: { name: 'Mon_compte__c' }
        });
    }

    get resume() {
        return this.resultat && this.resultat.resume;
    }

    get aDesSessions() {
        return this.sessionsDecorees.length > 0;
    }

    get aUneDureeMoyenne() {
        return Boolean(this.resume) && this.resume.dureeMoyenneMinutes !== null && this.resume.dureeMoyenneMinutes !== undefined;
    }

    get aDerniereRecharge() {
        return Boolean(this.resume) && Boolean(this.resume.derniereRecharge);
    }

    get nombreSessionsTexte() {
        const n = this.sessionsDecorees.length;
        return `${n} session${n > 1 ? 's' : ''}`;
    }

    /** Vrai si l'absence de sessions résulte d'un filtre (mois autre que le mois courant, ou ville choisie). */
    get filtreActif() {
        return Boolean(this.selectedVille) || this.selectedMois !== moisCourant();
    }
}

// ----------------------------------------------------------------------------
//  Fonctions utilitaires (présentation des données Apex, sans état)
// ----------------------------------------------------------------------------

function decorer(session) {
    return {
        ...session,
        station: [session.ville, session.adresse].filter(Boolean).join(' · '),
        dureeAffichee: formatDuree(session.dureeMinutes),
        statutClasse: classeStatut(session.statut),
        payee: session.statutPaiement === PAYEE,
        libellePayer: session.statutPaiement === EN_ATTENTE ? 'Reprendre' : 'Payer'
    };
}

function formatDuree(minutes) {
    if (minutes === null || minutes === undefined) {
        return '—';
    }
    if (minutes < 60) {
        return `${minutes} min`;
    }
    const heures = Math.floor(minutes / 60);
    const reste = minutes % 60;
    return `${heures} h ${String(reste).padStart(2, '0')}`;
}

function classeStatut(statut) {
    switch (statut) {
        case 'Terminée':
            return 'statut statut_succes';
        case 'Interrompue':
            return 'statut statut_alerte';
        case 'En cours':
            return 'statut statut_cours';
        default:
            return 'statut';
    }
}

function moisCourant() {
    const d = new Date();
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
}

function genererMoisOptions() {
    const options = [];
    const maintenant = new Date();
    for (let i = 0; i < 12; i++) {
        const d = new Date(maintenant.getFullYear(), maintenant.getMonth() - i, 1);
        const valeur = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
        const libelle = d.toLocaleDateString('fr-FR', { month: 'long', year: 'numeric' });
        options.push({ label: libelle.charAt(0).toUpperCase() + libelle.slice(1), value: valeur });
    }
    return options;
}

function construireVilleOptions(villesDisponibles) {
    const villes = (villesDisponibles || []).filter(Boolean);
    return [{ label: 'Toutes les villes', value: '' }, ...villes.map((v) => ({ label: v, value: v }))];
}

function messageDe(erreur) {
    return (erreur && erreur.body && erreur.body.message) || 'Une erreur est survenue. Réessayez dans un instant.';
}
