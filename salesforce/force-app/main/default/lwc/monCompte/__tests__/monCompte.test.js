import { createElement } from 'lwc';
import MonCompte from 'c/monCompte';
import getMonCompte from '@salesforce/apex/MonCompteController.getMonCompte';
import enregistrerBadge from '@salesforce/apex/MonCompteController.enregistrerBadge';

jest.mock('@salesforce/apex/MonCompteController.getMonCompte', () => ({ default: jest.fn() }), { virtual: true });
jest.mock('@salesforce/apex/MonCompteController.enregistrerBadge', () => ({ default: jest.fn() }), { virtual: true });

const SANS_BADGE = { prenom: 'Nadia', nom: 'Client', email: 'nadia@example.com', badge: null };
const AVEC_BADGE = { ...SANS_BADGE, badge: 'CLI-0042' };

// eslint-disable-next-line @lwc/lwc/no-async-operation -- test : laisse les promesses Apex simulées se résoudre
const attendre = () => new Promise((resolve) => setTimeout(resolve, 0));

async function creer(compte) {
    getMonCompte.mockResolvedValue(compte);
    const element = createElement('c-mon-compte', { is: MonCompte });
    document.body.appendChild(element);
    await attendre();
    return element;
}

function saisir(element, valeur) {
    const champ = element.shadowRoot.querySelector('lightning-input');
    champ.value = valeur;
    champ.dispatchEvent(new CustomEvent('change'));
}

const bouton = (element) => element.shadowRoot.querySelector('lightning-button');
const texte = (element, selecteur) => {
    const noeud = element.shadowRoot.querySelector(selecteur);
    return noeud ? noeud.textContent : null;
};

describe('c-mon-compte', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('affiche le client connecté et prévient qu\'il n\'a pas de badge', async () => {
        const element = await creer(SANS_BADGE);

        expect(texte(element, '.salutation')).toBe('Bonjour Nadia');
        expect(texte(element, '.email')).toBe('nadia@example.com');
        expect(element.shadowRoot.querySelector('.sans-badge')).not.toBeNull();
        expect(element.shadowRoot.querySelector('.badge-actuel')).toBeNull();
        expect(element.shadowRoot.querySelector('lightning-input').label).toBe('Numéro de badge');
        expect(bouton(element).disabled).toBe(true);
    });

    it('affiche le badge déjà enregistré', async () => {
        const element = await creer(AVEC_BADGE);

        expect(texte(element, '.badge-actuel')).toContain('CLI-0042');
        expect(element.shadowRoot.querySelector('lightning-input').label).toBe('Changer de badge');
        expect(bouton(element).disabled).toBe(true);
    });

    it('enregistre le badge saisi et confirme', async () => {
        const element = await creer(SANS_BADGE);
        enregistrerBadge.mockResolvedValue(AVEC_BADGE);

        saisir(element, 'cli-0042');
        await attendre();
        expect(bouton(element).disabled).toBe(false);

        bouton(element).click();
        await attendre();

        expect(enregistrerBadge).toHaveBeenCalledWith({ badge: 'cli-0042' });
        expect(texte(element, '.message')).toBe('Badge CLI-0042 enregistré.');
        expect(texte(element, '.badge-actuel')).toContain('CLI-0042');
    });

    it('affiche le message d\'erreur du serveur', async () => {
        const element = await creer(SANS_BADGE);
        enregistrerBadge.mockRejectedValue({ body: { message: 'Ce badge est déjà associé à un autre compte.' } });

        saisir(element, 'CLI-0001');
        await attendre();
        bouton(element).click();
        await attendre();

        expect(texte(element, '.erreur')).toBe('Ce badge est déjà associé à un autre compte.');
        expect(element.shadowRoot.querySelector('.message')).toBeNull();
        expect(element.shadowRoot.querySelector('.sans-badge')).not.toBeNull();
    });

    it('affiche une erreur si le compte ne peut pas être chargé', async () => {
        getMonCompte.mockRejectedValue({ body: { message: 'Cette page est réservée aux clients connectés au portail VoltCare.' } });
        const element = createElement('c-mon-compte', { is: MonCompte });
        document.body.appendChild(element);
        await attendre();

        expect(texte(element, '.erreur-chargement')).toContain('réservée aux clients');
        expect(element.shadowRoot.querySelector('lightning-input')).toBeNull();
    });

    it('message générique quand l\'erreur n\'a pas de texte', async () => {
        const element = await creer(SANS_BADGE);
        enregistrerBadge.mockRejectedValue(new Error('réseau'));

        saisir(element, 'CLI-0042');
        await attendre();
        bouton(element).click();
        await attendre();

        expect(texte(element, '.erreur')).toBe('Une erreur est survenue. Réessayez dans un instant.');
    });
});
