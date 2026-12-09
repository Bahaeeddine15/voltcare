import { createElement } from 'lwc';
import PageAVenir from 'c/pageAVenir';

describe('c-page-a-venir', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
    });

    it('affiche le texte par défaut', () => {
        const element = createElement('c-page-a-venir', { is: PageAVenir });
        document.body.appendChild(element);

        expect(element.shadowRoot.querySelector('lightning-card').title).toBe('Bientôt disponible');
        expect(element.shadowRoot.querySelector('.description').textContent).toContain('portail VoltCare');
    });

    it('affiche le titre et la description configurés', async () => {
        const element = createElement('c-page-a-venir', { is: PageAVenir });
        element.titre = 'Carte des bornes';
        element.description = 'La carte arrive avec VC-102.';
        document.body.appendChild(element);
        await Promise.resolve();

        expect(element.shadowRoot.querySelector('lightning-card').title).toBe('Carte des bornes');
        expect(element.shadowRoot.querySelector('.description').textContent).toBe('La carte arrive avec VC-102.');
    });
});
