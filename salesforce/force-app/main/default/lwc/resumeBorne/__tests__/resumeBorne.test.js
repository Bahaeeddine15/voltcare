import { createElement } from 'lwc';
import ResumeBorne from 'c/resumeBorne';
import resumer from '@salesforce/apex/ResumeBorneController.resumer';

jest.mock('@salesforce/apex/ResumeBorneController.resumer', () => ({ default: jest.fn() }), { virtual: true });

const RESULTAT = {
    codeBorne: 'MRK-001',
    genereLe: '2026-12-23T10:00:00.000Z',
    resume: 'Pannes récentes : 2 pannes HighTemperature.\nTempérature : en hausse.',
    avertissement: null,
    faits: ['Borne MRK-001 : statut Disponible.', 'Score de risque : 82 sur 100.']
};

async function flushPromises() {
    for (let i = 0; i < 4; i++) {
        // eslint-disable-next-line no-await-in-loop
        await Promise.resolve();
    }
}

function creer() {
    const element = createElement('c-resume-borne', { is: ResumeBorne });
    element.recordId = '500000000000001AAA';
    document.body.appendChild(element);
    return element;
}

async function generer(element) {
    element.shadowRoot.querySelector('lightning-button').click();
    await flushPromises();
}

describe('c-resume-borne', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('n’appelle l’IA qu’au clic, puis affiche le résumé par rubrique', async () => {
        resumer.mockResolvedValue(RESULTAT);
        const element = creer();
        await flushPromises();
        expect(resumer).not.toHaveBeenCalled();

        await generer(element);
        expect(resumer).toHaveBeenCalledWith({ recordId: '500000000000001AAA' });
        const rubriques = [...element.shadowRoot.querySelectorAll('.resume strong')].map((s) => s.textContent);
        expect(rubriques).toEqual(['Pannes récentes : ', 'Température : ']);
        expect(element.shadowRoot.querySelector('.donnees')).toBeNull();

        element.shadowRoot.querySelector('.bascule').click();
        await flushPromises();
        expect(element.shadowRoot.querySelectorAll('.donnees p')).toHaveLength(2);
    });

    it('montre les données de la borne quand Agentforce est indisponible', async () => {
        resumer.mockResolvedValue({ ...RESULTAT, resume: null, avertissement: 'Agentforce indisponible.' });
        const element = creer();
        await generer(element);

        expect(element.shadowRoot.querySelector('.resume')).toBeNull();
        expect(element.shadowRoot.querySelector('.avertissement').textContent).toContain('indisponible');
        expect(element.shadowRoot.querySelectorAll('.donnees p')).toHaveLength(2);
    });

    it('affiche le message d’Apex pour un ticket sans borne', async () => {
        resumer.mockRejectedValue({ body: { message: 'Ce ticket n’est rattaché à aucune borne.' } });
        const element = creer();
        await generer(element);

        expect(element.shadowRoot.querySelector('.erreur').textContent).toContain('aucune borne');
    });
});
