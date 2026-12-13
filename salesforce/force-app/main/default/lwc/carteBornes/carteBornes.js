import { LightningElement } from 'lwc';
import { loadScript, loadStyle } from 'lightning/platformResourceLoader';
import LEAFLET from '@salesforce/resourceUrl/leaflet';
import getBornes from '@salesforce/apex/CarteBornesController.getBornes';

const REFRESH_INTERVAL_MS = 5000;
const DEFAULT_CENTER = [31.63, -7.98];
const STATUS_COLORS = {
    Disponible: '#248447',
    'En charge': '#0875d1',
    'Hors service': '#c00020'
};

export default class CarteBornes extends LightningElement {
    bornes = [];
    selectedId;
    cityFilter = '';
    availableOnly = true;
    dataError = '';
    mapError = '';
    map;
    markerLayer;
    refreshTimer;
    mapReady = false;
    hasInitialMapBounds = false;
    leafletLoading = false;
    isRefreshing = false;

    connectedCallback() {
        this.refreshBornes();
        // Polling also works on mobile Experience Cloud, where EMP API is unavailable.
        // eslint-disable-next-line @lwc/lwc/no-async-operation -- Required for mobile refresh support.
        this.refreshTimer = window.setInterval(() => this.refreshBornes(), REFRESH_INTERVAL_MS);
    }

    renderedCallback() {
        if (this.leafletLoading) {
            return;
        }
        this.leafletLoading = true;
        Promise.all([
            loadScript(this, `${LEAFLET}/leaflet.js`),
            loadStyle(this, `${LEAFLET}/leaflet.css`)
        ])
            .then(() => this.createMap())
            .catch((error) => {
                this.mapError = `La carte n’a pas pu être chargée : ${this.getErrorMessage(error)}`;
            });
    }

    disconnectedCallback() {
        if (this.refreshTimer) {
            window.clearInterval(this.refreshTimer);
        }
        if (this.map) {
            this.map.remove();
            this.map = undefined;
        }
    }

    get filteredBornes() {
        return this.bornes.filter((borne) => {
            const matchesCity = !this.cityFilter || borne.ville === this.cityFilter;
            const matchesAvailability = !this.availableOnly || borne.statut === 'Disponible';
            return matchesCity && matchesAvailability;
        }).map((borne) => ({ ...borne, isSelected: borne.id === this.selectedId }));
    }

    get errorMessage() {
        return this.mapError || this.dataError;
    }

    get filteredCount() {
        return this.filteredBornes.length;
    }

    get hasFilteredBornes() {
        return this.filteredCount > 0;
    }

    get cities() {
        return [...new Set(this.bornes.map((borne) => borne.ville).filter(Boolean))].sort();
    }

    get selectedBorne() {
        return this.bornes.find((borne) => borne.id === this.selectedId);
    }

    get directionsUrl() {
        const borne = this.selectedBorne;
        if (
            !borne ||
            borne.latitude === null ||
            borne.latitude === undefined ||
            borne.longitude === null ||
            borne.longitude === undefined
        ) {
            return '';
        }
        return `https://www.google.com/maps/dir/?api=1&destination=${borne.latitude},${borne.longitude}`;
    }

    get reportUrl() {
        const borne = this.selectedBorne;
        if (!borne) {
            return '';
        }
        const path = window.location.pathname;
        const sitePath = path.includes('/s/')
            ? path.slice(0, path.indexOf('/s/'))
            : path.slice(0, path.lastIndexOf('/')) || '/portail';
        return `${sitePath}/signaler?borneId=${encodeURIComponent(borne.id)}`;
    }

    async refreshBornes() {
        if (this.isRefreshing) {
            return;
        }
        this.isRefreshing = true;
        try {
            const bornes = await getBornes();
            this.bornes = bornes.map((borne) => ({
                ...borne,
                statusClass: this.getStatusClass(borne.statut),
                lastUpdated: borne.dernierStatut
                    ? new Intl.DateTimeFormat('fr-FR', { dateStyle: 'short', timeStyle: 'short' }).format(
                          new Date(borne.dernierStatut)
                      )
                    : 'Non communiqué'
            }));
            if (!this.bornes.some((borne) => borne.id === this.selectedId)) {
                this.selectedId = undefined;
            }
            this.dataError = '';
            this.updateMarkers();
        } catch (error) {
            this.dataError = `Les bornes n’ont pas pu être actualisées : ${this.getErrorMessage(error)}`;
        } finally {
            this.isRefreshing = false;
        }
    }

    createMap() {
        if (this.mapReady) {
            return;
        }
        const mapElement = this.template.querySelector('.map');
        if (!mapElement || !window.L) {
            throw new Error('Leaflet ou son conteneur de carte est indisponible.');
        }
        // Sur téléphone, un doigt fait défiler la page (pas la carte) : sinon la carte
        // « capture » le défilement et on ne peut plus atteindre la liste des bornes.
        // Zoom et déplacement restent possibles avec deux doigts et les boutons + / −.
        const mobile = Boolean(window.L.Browser && window.L.Browser.mobile);
        this.map = window.L.map(mapElement, { dragging: !mobile, tap: !mobile }).setView(DEFAULT_CENTER, 12);
        window.L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png', {
            maxZoom: 19,
            attribution: '&copy; OpenStreetMap contributors'
        }).addTo(this.map);
        this.markerLayer = window.L.layerGroup().addTo(this.map);
        this.mapReady = true;
        this.updateMarkers();
        this.map.invalidateSize();
    }

    updateMarkers() {
        if (!this.markerLayer) {
            return;
        }
        this.markerLayer.clearLayers();
        const visibleBornes = this.bornes
            .filter((borne) => !this.cityFilter || borne.ville === this.cityFilter)
            .filter((borne) => borne.latitude !== null && borne.longitude !== null)
            .filter((borne) => Number.isFinite(Number(borne.latitude)) && Number.isFinite(Number(borne.longitude)));
        visibleBornes.forEach((borne) => {
            const color = STATUS_COLORS[borne.statut] || '#687078';
            const icon = window.L.divIcon({
                className: '',
                html: `<span style="display:flex;align-items:center;justify-content:center;width:30px;height:30px;background:${color};border:2px solid white;border-radius:50% 50% 50% 0;box-shadow:0 1px 5px #3338;transform:rotate(-45deg);color:white;font-size:16px"><span style="transform:rotate(45deg)">⚡</span></span>`,
                iconSize: [30, 38],
                iconAnchor: [15, 36]
            });
            window.L.marker([borne.latitude, borne.longitude], { icon })
                .bindPopup(`<strong>${this.escapeHtml(borne.code)}</strong> · ${this.escapeHtml(borne.statut)}`)
                .on('click', () => this.selectBorne(borne.id))
                .addTo(this.markerLayer);
        });
        if (!this.hasInitialMapBounds && visibleBornes.length) {
            this.fitMapToVisibleBornes();
            this.hasInitialMapBounds = true;
        }
    }

    handleCityChange(event) {
        this.cityFilter = event.target.value;
        this.updateMarkers();
        this.fitMapToVisibleBornes();
    }

    handleAvailableOnlyChange(event) {
        this.availableOnly = event.target.checked;
    }

    handleSelectBorne(event) {
        this.selectBorne(event.currentTarget.dataset.id);
    }

    selectBorne(id) {
        this.selectedId = id;
    }

    fitMapToVisibleBornes() {
        const markers = this.markerLayer?.getLayers() || [];
        if (markers.length) {
            this.map.fitBounds(window.L.latLngBounds(markers.map((marker) => marker.getLatLng())), {
                padding: [24, 24],
                maxZoom: 12
            });
        }
    }

    getStatusClass(status) {
        const normalized = status === 'En charge' ? 'charging' : status === 'Hors service' ? 'offline' : 'available';
        return `status status--${normalized}`;
    }

    getErrorMessage(error) {
        return error?.body?.message || error?.message || 'Erreur inconnue';
    }

    escapeHtml(value) {
        return String(value || '').replace(/[&<>"']/g, (character) => ({
            '&': '&amp;',
            '<': '&lt;',
            '>': '&gt;',
            '"': '&quot;',
            "'": '&#39;'
        })[character]);
    }
}
