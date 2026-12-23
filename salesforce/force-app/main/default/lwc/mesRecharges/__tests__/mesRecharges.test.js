import { createElement } from 'lwc';
import MesRecharges, { INTERVALLE_ACTUALISATION_MS } from 'c/mesRecharges';
import getMesRecharges from '@salesforce/apex/MesRechargesController.getMesRecharges';

jest.mock(
    '@salesforce/apex/MesRechargesController.getMesRecharges',
    () => ({ default: jest.fn() }),
    { virtual: true }
);

import demarrerPaiement from '@salesforce/apex/PaiementStripeController.demarrerPaiement';
import verifierPaiement from '@salesforce/apex/PaiementStripeController.verifierPaiement';
import { ouvrirPage } from 'c/redirection';

jest.mock(
    '@salesforce/apex/PaiementStripeController.demarrerPaiement',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock(
    '@salesforce/apex/PaiementStripeController.verifierPaiement',
    () => ({ default: jest.fn() }),
    { virtual: true }
);
jest.mock('c/redirection', () => ({ ouvrirPage: jest.fn() }));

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
            dureeMinutes: 47, energieKwh: 18.4, statut: 'Terminée',
            statutPaiement: null, montantMad: 73.6, payable: true
        },
        {
            id: '2', borneId: 'b2', codeBorne: 'CAS-003', ville: 'Casablanca', adresse: 'Maârif',
            dateDebut: '2026-12-03T08:00:00.000Z', dateFin: '2026-12-03T08:12:00.000Z',
            dureeMinutes: 12, energieKwh: 3.1, statut: 'Interrompue',
            statutPaiement: null, montantMad: null, payable: false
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
        window.history.replaceState(null, '', '/');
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

    describe('paiement (VC-55)', () => {
        const URL_STRIPE = 'https://checkout.stripe.com/c/pay/cs_test_1';

        it('propose « Payer » seulement sur une session payable, et ouvre la page Stripe', async () => {
            getMesRecharges.mockResolvedValue(PAYLOAD);
            demarrerPaiement.mockResolvedValue({ statut: 'En attente', url: URL_STRIPE });
            const element = creer();
            await flushPromises();

            const boutons = element.shadowRoot.querySelectorAll('.payer');
            expect(boutons).toHaveLength(1);
            expect(boutons[0].label).toBe('Payer');

            boutons[0].click();
            await flushPromises();
            expect(demarrerPaiement).toHaveBeenCalledWith({ sessionId: '1', cheminRetour: '/' });
            expect(ouvrirPage).toHaveBeenCalledWith(URL_STRIPE);
        });

        it('affiche l’erreur et réactive le bouton quand Stripe est indisponible', async () => {
            getMesRecharges.mockResolvedValue(PAYLOAD);
            demarrerPaiement.mockResolvedValue({ statut: null, url: null, erreur: 'Paiement indisponible.' });
            const element = creer();
            await flushPromises();
            element.shadowRoot.querySelector('.payer').click();
            await flushPromises();
            await flushPromises();

            expect(ouvrirPage).not.toHaveBeenCalled();
            expect(element.shadowRoot.querySelector('.message_alerte').textContent).toContain('indisponible');
            expect(element.shadowRoot.querySelector('.payer').disabled).toBe(false);
        });

        it('au retour de Stripe, vérifie le paiement côté serveur et nettoie l’adresse', async () => {
            window.history.replaceState(null, '', '/portail/mes-recharges?session=1&paiement=retour');
            getMesRecharges.mockResolvedValue({
                ...PAYLOAD,
                sessions: [{ ...PAYLOAD.sessions[0], statutPaiement: 'Payée', payable: false }]
            });
            verifierPaiement.mockResolvedValue({ statut: 'Payée' });
            const element = creer();
            await flushPromises();
            await flushPromises();

            expect(verifierPaiement).toHaveBeenCalledWith({ sessionId: '1' });
            expect(element.shadowRoot.querySelector('.message_succes')).not.toBeNull();
            expect(element.shadowRoot.querySelector('.payer')).toBeNull();
            expect(element.shadowRoot.querySelector('.paiement').textContent).toContain('Payée');
            expect(window.location.search).toBe('');
        });

        it('à l’ouverture, confirme un paiement resté en attente, une seule fois', async () => {
            const enAttente = { ...PAYLOAD, sessions: [{ ...PAYLOAD.sessions[0], statutPaiement: 'En attente' }] };
            const payee = {
                ...PAYLOAD,
                sessions: [{ ...PAYLOAD.sessions[0], statutPaiement: 'Payée', payable: false }]
            };
            getMesRecharges.mockResolvedValueOnce(enAttente).mockResolvedValue(payee);
            verifierPaiement.mockResolvedValue({ statut: 'Payée' });
            const element = creer();
            for (let i = 0; i < 5; i++) {
                // eslint-disable-next-line no-await-in-loop
                await flushPromises();
            }

            expect(verifierPaiement).toHaveBeenCalledTimes(1);
            expect(element.shadowRoot.querySelector('.message_succes')).not.toBeNull();
            expect(element.shadowRoot.querySelector('.payer')).toBeNull();
        });

        it('réactive les boutons quand le client revient avec « Précédent »', async () => {
            getMesRecharges.mockResolvedValue(PAYLOAD);
            demarrerPaiement.mockResolvedValue({ statut: 'En attente', url: URL_STRIPE });
            const element = creer();
            await flushPromises();
            element.shadowRoot.querySelector('.payer').click();
            await flushPromises();
            expect(element.shadowRoot.querySelector('.payer').disabled).toBe(true);

            const retour = new CustomEvent('pageshow');
            Object.defineProperty(retour, 'persisted', { value: true });
            window.dispatchEvent(retour);
            await flushPromises();
            expect(element.shadowRoot.querySelector('.payer').disabled).toBe(false);
            expect(element.shadowRoot.querySelector('.message')).toBeNull();
        });

        it('ne vérifie rien et n’annonce aucun paiement si le client a annulé', async () => {
            window.history.replaceState(null, '', '/portail/mes-recharges?session=1&paiement=annule');
            getMesRecharges.mockResolvedValue({
                ...PAYLOAD,
                sessions: [{ ...PAYLOAD.sessions[0], statutPaiement: 'En attente' }]
            });
            const element = creer();
            await flushPromises();

            expect(verifierPaiement).not.toHaveBeenCalled();
            expect(element.shadowRoot.querySelector('.message').textContent).toContain('annulé');
            expect(element.shadowRoot.querySelector('.payer').label).toBe('Reprendre');
        });
    });
});
