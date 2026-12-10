import { LightningElement } from 'lwc';
import getBornes from '@salesforce/apex/SignalementController.getBornes';
import getMesSignalements from '@salesforce/apex/SignalementController.getMesSignalements';
import soumettre from '@salesforce/apex/SignalementController.soumettre';
import ajouterPhoto from '@salesforce/apex/SignalementController.ajouterPhoto';

const TAILLE_MAX_OCTETS = 5 * 1024 * 1024; // 5 Mo
const TYPES_MIME_AUTORISES = ['image/jpeg', 'image/png'];
const EXTENSIONS_AUTORISEES = ['.jpg', '.jpeg', '.png'];

const TYPES_PROBLEME = [
    'La recharge ne démarre pas',
    "La recharge s'est arrêtée",
    'Câble ou prise endommagé',
    'Écran ou badge',
    'Autre'
];

export default class Signalement extends LightningElement {
    borneOptions = [];
    borneId = '';
    typeProbleme = '';
    description = '';
    notifierClient = false;

    photoFile = null;
    photoFileName = '';
    isDragOver = false;

    isLoading = false;
    messageBandeau = '';
    typeBandeau = ''; // 'success' | 'error'
    erreurType = '';
    erreurPhoto = '';

    mesSignalements = [];

    connectedCallback() {
        this.chargerDonneesInitiales();
    }

    async chargerDonneesInitiales() {
        await Promise.all([
            this.chargerBornes(),
            this.chargerMesSignalements()
        ]);
    }

    async chargerBornes() {
        try {
            this.borneOptions = await getBornes();
        } catch (error) {
            this.afficherMessage(this.extraireErreur(error), 'error');
        }
    }

    async chargerMesSignalements() {
        try {
            const liste = await getMesSignalements();
            this.mesSignalements = (liste || []).map((item) => ({
                ...item,
                badgeClass:
                    item.statut === 'Résolu'
                        ? 'status-badge status-resolu'
                        : item.statut === 'Clôturé'
                        ? 'status-badge status-cloture'
                        : 'status-badge status-encours'
            }));
        } catch (error) {
            // Échec silencieux sur l'historique secondaire
            this.mesSignalements = [];
        }
    }

    get typeOptionsAvecEtat() {
        return TYPES_PROBLEME.map((val) => {
            const checked = this.typeProbleme === val;
            return {
                label: val,
                value: val,
                checked,
                pillClass: checked ? 'radio-pill radio-pill-selected' : 'radio-pill'
            };
        });
    }

    get codeBorneSelectionnee() {
        const trouvée = this.borneOptions.find((b) => b.value === this.borneId);
        return trouvée ? trouvée.code : 'concernée';
    }

    get dropzoneClass() {
        return this.isDragOver ? 'dropzone dropzone-active' : 'dropzone';
    }

    get classeBandeau() {
        return this.typeBandeau === 'success'
            ? 'alert-banner alert-success'
            : 'alert-banner alert-error';
    }

    get nombreSignalements() {
        return this.mesSignalements.length;
    }

    get aDesSignalements() {
        return this.mesSignalements.length > 0;
    }

    handleBorneChange(event) {
        this.borneId = event.detail.value;
    }

    handleTypeChange(event) {
        this.typeProbleme = event.target.value;
        this.erreurType = '';
    }

    handleDescriptionChange(event) {
        this.description = event.target.value;
    }

    handleNotifierChange(event) {
        this.notifierClient = event.target.checked;
    }

    // --- Gestion de la photo (clic & glisser-déposer) ---

    ouvrirSelecteurFichier() {
        const input = this.template.querySelector('.hidden-file-input');
        if (input) {
            input.click();
        }
    }

    handleDragOver(event) {
        event.preventDefault();
        this.isDragOver = true;
    }

    handleDragLeave() {
        this.isDragOver = false;
    }

    handleDrop(event) {
        event.preventDefault();
        this.isDragOver = false;
        const fichier = event.dataTransfer?.files?.[0];
        if (fichier) {
            this.validerEtDefinirPhoto(fichier);
        }
    }

    handlePhotoChange(event) {
        const fichier = event.target.files?.[0];
        if (fichier) {
            this.validerEtDefinirPhoto(fichier);
        }
    }

    validerEtDefinirPhoto(fichier) {
        this.erreurPhoto = '';
        const nomMinuscule = fichier.name.toLowerCase();
        const extensionValide = EXTENSIONS_AUTORISEES.some((ext) =>
            nomMinuscule.endsWith(ext)
        );
        const mimeValide = TYPES_MIME_AUTORISES.includes(fichier.type);

        if (!extensionValide && !mimeValide) {
            this.erreurPhoto = 'Format non autorisé. Utilisez une photo JPG ou PNG.';
            this.photoFile = null;
            this.photoFileName = '';
            return;
        }

        if (fichier.size > TAILLE_MAX_OCTETS) {
            this.erreurPhoto = 'La photo ne doit pas dépasser 5 Mo.';
            this.photoFile = null;
            this.photoFileName = '';
            return;
        }

        this.photoFile = fichier;
        this.photoFileName = fichier.name;
    }

    supprimerPhoto(event) {
        event.stopPropagation();
        this.photoFile = null;
        this.photoFileName = '';
        this.erreurPhoto = '';
        const input = this.template.querySelector('.hidden-file-input');
        if (input) {
            input.value = '';
        }
    }

    lireFichierBase64(fichier) {
        return new Promise((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => {
                const resultat = reader.result;
                const base64 = resultat.split(',')[1];
                resolve(base64);
            };
            reader.onerror = () => reject(new Error('Impossible de lire le fichier photo.'));
            reader.readAsDataURL(fichier);
        });
    }

    // --- Soumission et annulation ---

    handleAnnuler() {
        this.reinitialiserFormulaire();
        this.fermerMessage();
    }

    async handleSubmit() {
        this.fermerMessage();

        const champsLightning = [
            ...this.template.querySelectorAll('lightning-combobox, lightning-textarea')
        ];

        const champsValides = champsLightning.reduce((acc, champ) => {
            champ.reportValidity();
            return champ.checkValidity() && acc;
        }, true);

        if (!this.typeProbleme) {
            this.erreurType = 'Veuillez sélectionner un type de problème.';
        } else {
            this.erreurType = '';
        }

        if (!champsValides || !this.typeProbleme || this.erreurPhoto) {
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

            // Rattacher la photo uniquement si un nouveau ticket a été créé
            if (this.photoFile && !resultat.ticketExistant && resultat.caseId) {
                const base64Data = await this.lireFichierBase64(this.photoFile);
                await ajouterPhoto({
                    caseId: resultat.caseId,
                    fileName: this.photoFile.name,
                    base64Data
                });
            }

            this.afficherMessage(resultat.message, 'success');
            this.reinitialiserFormulaire();
            await this.chargerMesSignalements();
        } catch (error) {
            this.afficherMessage(this.extraireErreur(error), 'error');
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
        this.photoFileName = '';
        this.erreurType = '';
        this.erreurPhoto = '';

        const input = this.template.querySelector('.hidden-file-input');
        if (input) {
            input.value = '';
        }
    }

    afficherMessage(texte, type) {
        this.messageBandeau = texte;
        this.typeBandeau = type;
    }

    fermerMessage() {
        this.messageBandeau = '';
        this.typeBandeau = '';
    }

    extraireErreur(error) {
        return error?.body?.message || error?.message || 'Une erreur est survenue.';
    }
}