import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getMonCompte from '@salesforce/apex/MonCompteController.getMonCompte';

/**
 * VC-101 — Page d'accueil du portail client : bienvenue, état du badge et
 * raccourcis. Les raccourcis mènent aux pages du site (routes de portail/) :
 * quand VC-102 / VC-103 / VC-104 remplacent leur page provisoire, l'accueil
 * ne change pas.
 */
export const RACCOURCIS = [
    { page: 'Carte__c', titre: 'Carte des bornes', texte: 'Trouver une borne disponible', icone: 'standard:location' },
    { page: 'Mes_recharges__c', titre: 'Mes recharges', texte: 'Historique et énergie consommée', icone: 'standard:product_consumed' },
    { page: 'Signaler__c', titre: 'Signaler un problème', texte: 'Une borne ne fonctionne pas ?', icone: 'standard:case' }
];

export default class AccueilPortail extends NavigationMixin(LightningElement) {
    compte;
    chargement = true;
    erreur;
    raccourcis = RACCOURCIS;

    async connectedCallback() {
        try {
            this.compte = await getMonCompte();
        } catch (e) {
            this.erreur = (e && e.body && e.body.message) || 'Une erreur est survenue. Réessayez dans un instant.';
        } finally {
            this.chargement = false;
        }
    }

    get aUnBadge() {
        return Boolean(this.compte && this.compte.badge);
    }

    ouvrir(event) {
        this[NavigationMixin.Navigate]({
            type: 'comm__namedPage',
            attributes: { name: event.currentTarget.dataset.page }
        });
    }
}
