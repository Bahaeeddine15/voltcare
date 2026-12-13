import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getMesRecharges from '@salesforce/apex/MesRechargesController.getMesRecharges';

/** Rafraîchissement automatique : nouvelles recharges et sessions en cours sans recharger la page. */
export const INTERVALLE_ACTUALISATION_MS = 15000;

/**
 * VC-103 — Page « Mes recharges » du portail client.
 *
 * Affiche le résumé mensuel (énergie, nombre, durée moyenne, dernière recharge)
 * et l'historique des sessions du client connecté, avec filtres mois / ville.
 * Toutes les données viennent de MesRechargesController.getMesRecharges(mois, ville) ;
 * le composant ne fabrique aucune donnée de session. Le ContactId n'est jamais
 * manipulé côté client : il est dérivé de l'utilisateur connecté côté serveur.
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

    minuterie;
    numeroRequete = 0;
    surVisibilite = () => {
        if (document.visibilityState === 'visible') {
            this.charger(true);
        }
    };

    connectedCallback() {
        this.selectedMois = moisCourant();
        this.moisOptions = genererMoisOptions();
        this.charger();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.minuterie = setInterval(() => {
            if (document.visibilityState !== 'hidden') {
                this.charger(true);
            }
        }, INTERVALLE_ACTUALISATION_MS);
        document.addEventListener('visibilitychange', this.surVisibilite);
    }

    disconnectedCallback() {
        clearInterval(this.minuterie);
        document.removeEventListener('visibilitychange', this.surVisibilite);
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
        statutClasse: classeStatut(session.statut)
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
