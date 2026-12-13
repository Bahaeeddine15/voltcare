import { createElement } from 'lwc';
import LogoPortail from 'c/logoPortail';

const mockNavigate = jest.fn();

jest.mock('@salesforce/resourceUrl/voltcare_logo', () => ({ default: '/resource/voltcare_logo' }), { virtual: true });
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

        const img = element.shadowRoot.querySelector('img');
        expect(img.getAttribute('src')).toBe('/resource/voltcare_logo');
        expect(img.alt).toBe('VoltCare');

        element.shadowRoot.querySelector('a').click();
        expect(mockNavigate).toHaveBeenCalledWith({ type: 'comm__namedPage', attributes: { name: 'Home' } });
    });
});
