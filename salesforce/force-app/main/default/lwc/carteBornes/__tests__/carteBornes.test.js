import { createElement } from 'lwc';
import CarteBornes from 'c/carteBornes';
import getBornes from '@salesforce/apex/CarteBornesController.getBornes';

jest.mock('@salesforce/apex/CarteBornesController.getBornes', () => ({ default: jest.fn() }), {
    virtual: true
});
jest.mock('lightning/platformResourceLoader', () => ({
    loadScript: jest.fn(() => Promise.resolve()),
    loadStyle: jest.fn(() => Promise.resolve())
}));

const BORNES = [
    {
        id: 'borne-1',
        code: 'MRK-001',
        statut: 'Disponible',
        ville: 'Marrakech',
        latitude: 31.6295,
        longitude: -7.9811
    },
    {
        id: 'borne-2',
        code: 'MRK-002',
        statut: 'Hors service',
        ville: 'Marrakech',
        latitude: 31.6295,
        longitude: -7.9811
    }
];

const flushPromises = () => Promise.resolve().then(() => Promise.resolve()).then(() => Promise.resolve());

describe('c-carte-bornes', () => {
    let markers;

    beforeEach(() => {
        markers = [];
        const map = {
            setView: jest.fn().mockReturnThis(),
            invalidateSize: jest.fn(),
            fitBounds: jest.fn(),
            remove: jest.fn()
        };
        const layer = {
            clearLayers: jest.fn(() => {
                markers = [];
            }),
            addTo: jest.fn().mockReturnThis(),
            getLayers: jest.fn(() => markers.map((marker) => ({ getLatLng: () => marker.coordinates })))
        };
        window.L = {
            map: jest.fn(() => map),
            tileLayer: jest.fn(() => ({ addTo: jest.fn() })),
            layerGroup: jest.fn(() => layer),
            divIcon: jest.fn((options) => options),
            marker: jest.fn((coordinates, options) => {
                const marker = {
                    coordinates,
                    icon: options.icon,
                    bindPopup: jest.fn().mockReturnThis(),
                    on: jest.fn().mockReturnThis(),
                    addTo: jest.fn(() => {
                        markers.push(marker);
                    })
                };
                return marker;
            }),
            latLngBounds: jest.fn()
        };
    });

    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        delete window.L;
        jest.useRealTimers();
        jest.clearAllMocks();
    });

    it('filtre les bornes disponibles et permet de réafficher tous les statuts', async () => {
        getBornes.mockResolvedValue(BORNES);
        const element = createElement('c-carte-bornes', { is: CarteBornes });
        document.body.appendChild(element);
        await flushPromises();

        expect(element.shadowRoot.querySelectorAll('.borne-item')).toHaveLength(1);
        expect(element.shadowRoot.textContent).toContain('MRK-001');
        expect(element.shadowRoot.textContent).not.toContain('MRK-002');
        expect(markers).toHaveLength(2);
        expect(markers[1].icon.html).toContain('background:#c00020');

        const filter = element.shadowRoot.querySelector('input[type="checkbox"]');
        filter.click();
        await flushPromises();

        expect(element.shadowRoot.querySelectorAll('.borne-item')).toHaveLength(2);
        expect(element.shadowRoot.textContent).toContain('MRK-002');
    });

    it('crée le lien de signalement avec la route LWR et la borne sélectionnée', async () => {
        window.history.replaceState({}, '', '/portail/carte');
        getBornes.mockResolvedValue([BORNES[0]]);
        const element = createElement('c-carte-bornes', { is: CarteBornes });
        document.body.appendChild(element);
        await flushPromises();

        element.shadowRoot.querySelector('.borne-item').click();
        await flushPromises();

        expect(element.shadowRoot.querySelector('.secondary-action').getAttribute('href')).toBe(
            '/portail/signaler?borneId=borne-1'
        );
    });

    it('actualise le marqueur de MRK-001 après une panne sans recharger le composant', async () => {
        jest.useFakeTimers();
        getBornes
            .mockResolvedValueOnce([BORNES[0]])
            .mockResolvedValueOnce([{ ...BORNES[0], statut: 'Hors service' }]);
        const element = createElement('c-carte-bornes', { is: CarteBornes });
        document.body.appendChild(element);
        await flushPromises();

        expect(markers[0].icon.html).toContain('background:#248447');

        await jest.advanceTimersByTimeAsync(5000);
        await flushPromises();

        expect(markers[0].icon.html).toContain('background:#c00020');
        expect(element.shadowRoot.textContent).toContain('Hors service');
    });
});
