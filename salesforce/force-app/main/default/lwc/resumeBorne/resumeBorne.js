import { api, LightningElement } from 'lwc';
import resumer from '@salesforce/apex/ResumeBorneController.resumer';

/**
 * VC-56 — Résumé IA de la borne, sur le ticket et sur la fiche de la borne.
 *
 * Le résumé n'est généré qu'au clic : chaque génération consomme une requête
 * Einstein, dont le nombre est limité sur l'org de démo.
 */
export default class ResumeBorne extends LightningElement {
    @api recordId;

    resultat;
    erreur;
    chargement = false;
    donneesVisibles = false;

    async generer() {
        this.chargement = true;
        this.erreur = undefined;
        try {
            this.resultat = await resumer({ recordId: this.recordId });
            // Sans résumé, les données de la borne sont montrées directement.
            this.donneesVisibles = !this.resultat.resume;
        } catch (e) {
            this.resultat = undefined;
            this.erreur = e?.body?.message || 'Le résumé n’a pas pu être généré. Réessayez dans un instant.';
        } finally {
            this.chargement = false;
        }
    }

    basculerDonnees() {
        this.donneesVisibles = !this.donneesVisibles;
    }

    get libelleBouton() {
        return this.resultat ? 'Régénérer' : 'Générer le résumé';
    }

    get libelleDonnees() {
        return this.donneesVisibles ? 'Masquer les données utilisées' : 'Voir les données utilisées';
    }

    get afficherInvitation() {
        return !this.resultat && !this.erreur && !this.chargement;
    }

    /** « Température : … » → rubrique en gras + texte. */
    get lignesResume() {
        return (this.resultat?.resume || '')
            .split('\n')
            .map((ligne) => ligne.trim())
            .filter(Boolean)
            .map((ligne, index) => {
                const rubrique = /^([^:.\d]{3,30}?)\s?:\s*(.*)$/.exec(ligne);
                return {
                    cle: index,
                    rubrique: rubrique ? `${rubrique[1]} : ` : '',
                    texte: rubrique ? rubrique[2] : ligne
                };
            });
    }

    get lignesDonnees() {
        return (this.resultat?.faits || []).map((texte, cle) => ({ cle, texte }));
    }
}
