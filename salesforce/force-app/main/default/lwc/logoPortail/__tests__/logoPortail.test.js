import { createElement } from 'lwc';
import LogoPortail from 'c/logoPortail';

const mockNavigate = jest.fn();

jest.mock('@salesforce/resourceUrl/voltcare_logo', () => ({ default: '/resource/voltcare_logo' }), { virtual: true });
jest.mock('@salesforce/resourceUrl/voltcare_icone', () => ({ default: '/resource/voltcare_icone' }), { virtual: true });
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

describe('c-logo-portail', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('affiche le logo et ramène à l’accueil au clic', () => {
        const element = createElement('c-logo-portail', { is: LogoPortail });
        document.body.appendChild(element);

        const complet = element.shadowRoot.querySelector('.logo-complet');
        const icone = element.shadowRoot.querySelector('.logo-icone');
        expect(complet.getAttribute('src')).toBe('/resource/voltcare_logo');
        expect(icone.getAttribute('src')).toBe('/resource/voltcare_icone');
        expect(complet.alt).toBe('VoltCare');

        element.shadowRoot.querySelector('a').click();
        expect(mockNavigate).toHaveBeenCalledWith({ type: 'comm__namedPage', attributes: { name: 'Home' } });
    });
});
