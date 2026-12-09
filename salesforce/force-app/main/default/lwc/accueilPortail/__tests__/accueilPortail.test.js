import { createElement } from 'lwc';
import AccueilPortail, { RACCOURCIS } from 'c/accueilPortail';
import getMonCompte from '@salesforce/apex/MonCompteController.getMonCompte';

const mockNavigate = jest.fn();

jest.mock('@salesforce/apex/MonCompteController.getMonCompte', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('lightning/navigation', () => {
    const Navigate = Symbol('Navigate');
    const NavigationMixin = (Base) =>
        class extends Base {
            [Navigate](reference) {
                mockNavigate(reference);
            }
        };
    NavigationMixin.Navigate = Navigate;
    return { __esModule: true, NavigationMixin };
});

// eslint-disable-next-line @lwc/lwc/no-async-operation -- test : laisse la promesse Apex simulée se résoudre
const attendre = () => new Promise((resolve) => setTimeout(resolve, 0));

async function creer(reponse, echec = false) {
    if (echec) {
        getMonCompte.mockRejectedValue(reponse);
    } else {
        getMonCompte.mockResolvedValue(reponse);
    }
    const element = createElement('c-accueil-portail', { is: AccueilPortail });
    document.body.appendChild(element);
    await attendre();
    return element;
}

const SANS_BADGE = { prenom: 'Nadia', nom: 'Client', email: 'nadia@example.com', badge: null };

describe('c-accueil-portail', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('accueille le client et l\'invite à enregistrer son badge', async () => {
        const element = await creer(SANS_BADGE);

        expect(element.shadowRoot.querySelector('.salutation').textContent).toBe('Bonjour Nadia');
        expect(element.shadowRoot.querySelector('.sans-badge')).not.toBeNull();
        expect(element.shadowRoot.querySelector('.badge-ok')).toBeNull();

        element.shadowRoot.querySelector('.sans-badge lightning-button').click();
        expect(mockNavigate).toHaveBeenCalledWith({ type: 'comm__namedPage', attributes: { name: 'Mon_compte__c' } });
    });

    it('confirme le badge déjà enregistré', async () => {
        const element = await creer({ ...SANS_BADGE, badge: 'CLI-0042' });

        expect(element.shadowRoot.querySelector('.badge-ok').textContent).toContain('CLI-0042');
        expect(element.shadowRoot.querySelector('.sans-badge')).toBeNull();
    });

    it('propose les raccourcis vers les pages du portail', async () => {
        const element = await creer(SANS_BADGE);
        const tuiles = [...element.shadowRoot.querySelectorAll('.tuile')];

        expect(tuiles.map((t) => t.querySelector('.tuile-titre').textContent)).toEqual([
            'Carte des bornes', 'Mes recharges', 'Signaler un problème'
        ]);
        expect(RACCOURCIS.map((r) => r.page)).toEqual(['Carte__c', 'Mes_recharges__c', 'Signaler__c']);

        tuiles[2].click();
        expect(mockNavigate).toHaveBeenCalledWith({ type: 'comm__namedPage', attributes: { name: 'Signaler__c' } });
    });

    it('affiche le message du serveur si le compte ne peut pas être lu', async () => {
        const element = await creer({ body: { message: 'Cette page est réservée aux clients connectés au portail VoltCare.' } }, true);

        expect(element.shadowRoot.querySelector('.erreur').textContent).toContain('réservée aux clients');
        expect(element.shadowRoot.querySelector('.raccourcis')).toBeNull();
    });
});
