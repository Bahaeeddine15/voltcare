import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import LOGO from '@salesforce/resourceUrl/voltcare_logo';
import ICONE from '@salesforce/resourceUrl/voltcare_icone';

/**
 * VC-107 — Logo VoltCare dans l'en-tête du portail ; un clic ramène à l'accueil.
 * VC-108 — Sur téléphone, seule l'icône est affichée : elle tient sur la même ligne que le menu.
 */
export default class LogoPortail extends NavigationMixin(LightningElement) {
    logoUrl = LOGO;
    iconeUrl = ICONE;

    allerAccueil(event) {
        event.preventDefault();
        this[NavigationMixin.Navigate]({
            type: 'comm__namedPage',
            attributes: { name: 'Home' }
        });
    }
}
