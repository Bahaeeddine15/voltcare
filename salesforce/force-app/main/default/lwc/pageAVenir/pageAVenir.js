import { LightningElement, api } from 'lwc';

/** VC-101 — Contenu provisoire d'une page du portail, configurable dans Experience Builder. */
export default class PageAVenir extends LightningElement {
    @api titre = 'Bientôt disponible';
    @api description = 'Cette page arrive très bientôt sur le portail VoltCare.';
}
