import { LightningElement } from 'lwc';
import getMonCompte from '@salesforce/apex/MonCompteController.getMonCompte';
import enregistrerBadge from '@salesforce/apex/MonCompteController.enregistrerBadge';

/**
 * VC-101 — Page « Mon compte » du portail client : affiche le client connecté
 * et lui permet d'enregistrer ou de changer son badge RFID. Les contrôles
 * (format, badge déjà pris, client connecté) sont faits côté serveur.
 */
export default class MonCompte extends LightningElement {
    compte;
    saisie = '';
    chargement = true;
    enregistrement = false;
    erreurChargement;
    erreur;
    message;

    connectedCallback() {
        this.charger();
    }

    async charger() {
        this.chargement = true;
        try {
            this.compte = await getMonCompte();
            this.saisie = this.compte.badge || '';
        } catch (e) {
            this.erreurChargement = messageDe(e);
        } finally {
            this.chargement = false;
        }
    }

    get aUnBadge() {
        return Boolean(this.compte && this.compte.badge);
    }

    get libelleSaisie() {
        return this.aUnBadge ? 'Changer de badge' : 'Numéro de badge';
    }

    get boutonDesactive() {
        const valeur = this.saisie.trim().toUpperCase();
        return this.enregistrement || valeur.length === 0 || valeur === (this.compte && this.compte.badge);
    }

    changerSaisie(event) {
        this.saisie = event.target.value || '';
        this.erreur = undefined;
        this.message = undefined;
    }

    async enregistrer() {
        this.enregistrement = true;
        this.erreur = undefined;
        this.message = undefined;
        try {
            this.compte = await enregistrerBadge({ badge: this.saisie });
            this.saisie = this.compte.badge;
            this.message = `Badge ${this.compte.badge} enregistré.`;
        } catch (e) {
            this.erreur = messageDe(e);
        } finally {
            this.enregistrement = false;
        }
    }
}

function messageDe(erreur) {
    return (erreur && erreur.body && erreur.body.message) || 'Une erreur est survenue. Réessayez dans un instant.';
}
