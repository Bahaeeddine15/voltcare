import { createElement } from 'lwc';
import MesRecharges, { INTERVALLE_ACTUALISATION_MS } from 'c/mesRecharges';
import getMesRecharges from '@salesforce/apex/MesRechargesController.getMesRecharges';

jest.mock(
    '@salesforce/apex/MesRechargesController.getMesRecharges',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

const PAYLOAD = {
    mois: '2026-12',
    ville: null,
    villesDisponibles: ['Casablanca', 'Marrakech'],
    resume: {
        energieTotaleKwh: 44.4,
        nombreRecharges: 3,
        dureeMoyenneMinutes: 41,
        derniereRecharge: '2026-12-05T08:00:00.000Z'
    },
    sessions: [
        {
            id: '1', borneId: 'b1', codeBorne: 'MRK-001', ville: 'Marrakech', adresse: 'av. Mohammed V',
            dateDebut: '2026-12-05T08:00:00.000Z', dateFin: '2026-12-05T08:47:00.000Z',
            dureeMinutes: 47, energieKwh: 18.4, statut: 'Terminée'
        },
        {
            id: '2', borneId: 'b2', codeBorne: 'CAS-003', ville: 'Casablanca', adresse: 'Maârif',
            dateDebut: '2026-12-03T08:00:00.000Z', dateFin: '2026-12-03T08:12:00.000Z',
            dureeMinutes: 12, energieKwh: 3.1, statut: 'Interrompue'
        }
    ]
};

async function flushPromises() {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
}

function creer() {
    const element = createElement('c-mes-recharges', { is: MesRecharges });
    document.body.appendChild(element);
    return element;
}

function comboboxVille(element) {
    const combos = element.shadowRoot.querySelectorAll('lightning-combobox');
    return [...combos].find((c) => (c.options || []).some((o) => o.value === ''));
}

describe('c-mes-recharges', () => {
    afterEach(() => {
        while (document.body.firstChild) {
            document.body.removeChild(document.body.firstChild);
        }
        jest.clearAllMocks();
    });

    it('affiche les sessions et les indicateurs renvoyés par Apex', async () => {
        getMesRecharges.mockResolvedValue(PAYLOAD);
        const element = creer();
        await flushPromises();

        const lignes = element.shadowRoot.querySelectorAll('tbody tr');
        expect(lignes.length).toBe(2);

        const kpis = element.shadowRoot.querySelector('.kpis').textContent;
        expect(kpis).toContain('kWh');
        expect(kpis).toContain('3'); // nombre de recharges
        expect(kpis).toContain('41 min'); // durée moyenne
    });

    it('propose toutes les villes du mois même quand une ville est filtrée', async () => {
        getMesRecharges.mockImplementation(({ mois, ville }) =>
            Promise.resolve({ ...PAYLOAD, mois, ville: ville || null })
        );
        const element = creer();
        await flushPromises();

        // Toutes les villes + les 2 villes du mois.
        expect(comboboxVille(element).options).toHaveLength(3);

        // Après sélection d'une ville, la liste reste complète (villesDisponibles d'Apex).
        comboboxVille(element).dispatchEvent(new CustomEvent('change', { detail: { value: 'Casablanca' } }));
        await flushPromises();

        expect(getMesRecharges).toHaveBeenLastCalledWith({ mois: '2026-12', ville: 'Casablanca' });
        expect(comboboxVille(element).options).toHaveLength(3);
    });

    it('affiche un message orienté badge quand le client n’a aucune recharge', async () => {
        getMesRecharges.mockImplementation(({ mois }) =>
            Promise.resolve({
                mois, ville: null, villesDisponibles: [],
                resume: { energieTotaleKwh: 0, nombreRecharges: 0, dureeMoyenneMinutes: null, derniereRecharge: null },
                sessions: []
            })
        );
        const element = creer();
        await flushPromises();

        const vide = element.shadowRoot.querySelector('.vide');
        expect(vide).not.toBeNull();
        expect(vide.textContent).toContain('badge');
        expect(element.shadowRoot.querySelector('.vide lightning-button')).not.toBeNull();
    });

    it('se rafraîchit seul toutes les 15 s et affiche une nouvelle recharge', async () => {
        jest.useFakeTimers();
        try {
            getMesRecharges.mockResolvedValueOnce({ ...PAYLOAD, sessions: [PAYLOAD.sessions[0]] });
            const element = creer();
            await flushPromises();
            expect(element.shadowRoot.querySelectorAll('tbody tr')).toHaveLength(1);

            getMesRecharges.mockResolvedValueOnce(PAYLOAD);
            jest.advanceTimersByTime(INTERVALLE_ACTUALISATION_MS);
            await flushPromises();

            expect(getMesRecharges).toHaveBeenCalledTimes(2);
            expect(element.shadowRoot.querySelectorAll('tbody tr')).toHaveLength(2);

            // Une erreur passagère pendant le rafraîchissement ne vide pas l'écran.
            getMesRecharges.mockRejectedValueOnce({ body: { message: 'Réseau' } });
            jest.advanceTimersByTime(INTERVALLE_ACTUALISATION_MS);
            await flushPromises();
            expect(element.shadowRoot.querySelectorAll('tbody tr')).toHaveLength(2);

            // Page quittée : plus d'appel.
            document.body.removeChild(element);
            jest.advanceTimersByTime(INTERVALLE_ACTUALISATION_MS * 3);
            expect(getMesRecharges).toHaveBeenCalledTimes(3);
        } finally {
            jest.useRealTimers();
        }
    });
});
