import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import LOGO from '@salesforce/resourceUrl/voltcare_logo';

/** VC-107 — Logo VoltCare dans l'en-tête du portail ; un clic ramène à l'accueil. */
export default class LogoPortail extends NavigationMixin(LightningElement) {
    logoUrl = LOGO;

    allerAccueil(event) {
        event.preventDefault();
        this[NavigationMixin.Navigate]({
            type: 'comm__namedPage',
            attributes: { name: 'Home' }
        });
    }
}
