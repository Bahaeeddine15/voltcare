import { LightningElement } from 'lwc';
import getBornes from '@salesforce/apex/SignalementController.getBornes';
import soumettre from '@salesforce/apex/SignalementController.soumettre';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';

export default class Signalement extends LightningElement {
    borneOptions = [];
    borneId = '';
    typeProbleme = '';
    description = '';
    notifierClient = false;
    photoFile = null;
    isLoading = false;

    typeProblemeOptions = [
        { label: 'La recharge ne démarre pas', value: 'La recharge ne démarre pas' },
        { label: "La recharge s'est arrêtée", value: "La recharge s'est arrêtée" },
        { label: 'Câble ou prise endommagé', value: 'Câble ou prise endommagé' },
        { label: 'Écran ou badge', value: 'Écran ou badge' },
        { label: 'Autre', value: 'Autre' }
    ];

    connectedCallback() {
        this.chargerBornes();
    }

    async chargerBornes() {
        try {
            this.borneOptions = await getBornes();
        } catch (error) {
            this.afficherMessage(
                'Erreur',
                this.getErrorMessage(error),
                'error'
            );
        }
    }

    handleBorneChange(event) {
        this.borneId = event.detail.value;
    }

    handleTypeChange(event) {
        this.typeProbleme = event.detail.value;
    }

    handleDescriptionChange(event) {
        this.description = event.target.value;
    }

    handleNotifierChange(event) {
        this.notifierClient = event.target.checked;
    }

    handlePhotoChange(event) {
        this.photoFile = event.target.files?.[0] || null;
    }

    async handleSubmit() {
        const champs = [
            ...this.template.querySelectorAll(
                'lightning-combobox, lightning-textarea'
            )
        ];

        const formulaireValide = champs.reduce((valide, champ) => {
            champ.reportValidity();
            return champ.checkValidity() && valide;
        }, true);

        if (!formulaireValide) {
            return;
        }

        this.isLoading = true;

        try {
            const resultat = await soumettre({
                borneId: this.borneId,
                typeProbleme: this.typeProbleme,
                description: this.description,
                notifier: this.notifierClient
            });

            this.afficherMessage(
                'Succès',
                resultat.message,
                'success'
            );

            if (this.photoFile) {
                this.afficherMessage(
                    'Photo non jointe',
                    'Le signalement est enregistré, mais l’envoi de la photo reste à implémenter.',
                    'warning'
                );
            }

            this.reinitialiserFormulaire();

        } catch (error) {
            this.afficherMessage(
                'Impossible d’envoyer le signalement',
                this.getErrorMessage(error),
                'error'
            );
        } finally {
            this.isLoading = false;
        }
    }

    reinitialiserFormulaire() {
        this.borneId = '';
        this.typeProbleme = '';
        this.description = '';
        this.notifierClient = false;
        this.photoFile = null;
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'Une erreur est survenue.';
    }

    afficherMessage(title, message, variant) {
        this.dispatchEvent(
            new ShowToastEvent({
                title,
                message,
                variant
            })
        );
    }
}
