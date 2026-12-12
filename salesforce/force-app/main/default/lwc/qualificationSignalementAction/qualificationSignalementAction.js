import { api, LightningElement } from 'lwc';
import confirmer from '@salesforce/apex/QualificationSignalementService.confirmer';
import rejeter from '@salesforce/apex/QualificationSignalementService.rejeter';
import canQualifySignalements from '@salesforce/customPermission/Qualifier_Signalements';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { RefreshEvent } from 'lightning/refresh';

export default class QualificationSignalementAction extends LightningElement {
    @api recordId;

    isLoading = false;
    errorMessage = '';

    get canQualify() {
        return canQualifySignalements;
    }

    handleConfirm() {
        this.executeAction(
            confirmer,
            'Le signalement a été confirmé et transmis au technicien.'
        );
    }

    handleReject() {
        this.executeAction(
            rejeter,
            'Le signalement a été rejeté et le compteur client mis à jour.'
        );
    }

    async executeAction(action, successMessage) {
        this.isLoading = true;
        this.errorMessage = '';

        try {
            await action({ caseId: this.recordId });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Succès',
                    message: successMessage,
                    variant: 'success'
                })
            );
            this.dispatchEvent(new RefreshEvent());
            this.dispatchEvent(new CloseActionScreenEvent());
        } catch (error) {
            this.errorMessage =
                error?.body?.message ||
                error?.message ||
                'La qualification du signalement a échoué.';
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Erreur',
                    message: this.errorMessage,
                    variant: 'error'
                })
            );
        } finally {
            this.isLoading = false;
        }
    }
}
