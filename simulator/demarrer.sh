
#!/usr/bin/env bash

set -Eeuo pipefail

# Chemins du projet
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIMULATOR_DIR="$PROJECT_ROOT/simulator"
PYTHON="$SIMULATOR_DIR/.venv/bin/python"

# Variables de suivi
CSMS_PID=""
DOCKER_DEMARRE=false

echo "=== VoltCare - Demarrage de la demonstration ==="

# Arret propre
cleanup() {
    local code=$?

    trap - EXIT INT TERM

    echo ""
    echo "=== Arret de la demonstration ==="

    # Arreter proprement le CSMS via le port de controle
    if [[ -n "$CSMS_PID" ]] && kill -0 "$CSMS_PID" 2>/dev/null; then
        echo "Arret du serveur CSMS..."

        "$PYTHON" -c '
import socket
s = socket.create_connection(("127.0.0.1", 9001), timeout=3)
s.sendall(b"STOP\n")
s.close()
' 2>/dev/null || true

        # Attendre la fermeture du CSMS
        for i in {1..10}; do
            ETAT_PID="$(ps -o stat= -p "$CSMS_PID" 2>/dev/null || true)"

            if [[ -z "$ETAT_PID" || "$ETAT_PID" == Z* ]]; then
                break
            fi

            sleep 1
        done

        # Forcer l'arret si necessaire
        ETAT_PID="$(ps -o stat= -p "$CSMS_PID" 2>/dev/null || true)"

        if [[ -n "$ETAT_PID" && "$ETAT_PID" != Z* ]]; then
            echo "Delai depasse : arret du CSMS..."
            kill "$CSMS_PID" 2>/dev/null || true
        fi

        wait "$CSMS_PID" 2>/dev/null || true
        echo "CSMS arrete proprement."
    fi

    # Arreter Mosquitto uniquement si ce script l'a demarre
    if [[ "$DOCKER_DEMARRE" == true ]]; then
        echo "Arret de Mosquitto..."
        (
            cd "$PROJECT_ROOT"
            docker compose stop
        ) || echo "Attention : impossible d'arreter Mosquitto."
    else
        echo "Mosquitto n'a pas ete arrete car il fonctionnait deja avant le lancement."
    fi

    echo "Demonstration terminee."
    exit "$code"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 1. Verifier l'environnement Python
echo ""
echo "[1/4] Verification de Python..."

if [[ ! -x "$PYTHON" ]]; then
    echo "Erreur : environnement Python introuvable : $PYTHON"
    exit 1
fi

echo "Environnement Python trouve."

# 2. Parametres du mode demonstration
export PAUSE_MIN_S="20"
export PAUSE_MAX_S="60"
export SESSION_MIN_S="60"
export SESSION_MAX_S="120"
export PROBA_PANNE="0.0"

# 3. Demarrer Mosquitto
echo ""
echo "[2/4] Demarrage de Mosquitto..."

cd "$PROJECT_ROOT"

BROKER_ETAT="$(docker inspect -f '{{.State.Running}}' voltcare-mosquitto 2>/dev/null || true)"

docker compose up -d

if [[ "$BROKER_ETAT" != "true" ]]; then
    DOCKER_DEMARRE=true
fi

echo "Mosquitto est demarre."

# 4. Verifier la configuration
echo ""
echo "[3/4] Verification de la configuration..."

cd "$SIMULATOR_DIR"

"$PYTHON" config.py

echo "Configuration valide."

# 5. Demarrer le serveur central CSMS
echo ""
echo "[4/4] Demarrage du serveur central (CSMS)..."

"$PYTHON" csms.py &
CSMS_PID=$!

echo "Attente de la disponibilite du serveur OCPP..."

PRET=false

for i in {1..30}; do
    if ! kill -0 "$CSMS_PID" 2>/dev/null; then
        echo "Erreur : le CSMS s'est arrete avant de demarrer."
        exit 1
    fi

    if "$PYTHON" -c '
import socket
s = socket.socket()
s.settimeout(1)
s.connect(("127.0.0.1", 9000))
s.close()
' >/dev/null 2>&1; then
        PRET=true
        break
    fi

    sleep 1
done

if [[ "$PRET" != true ]]; then
    echo "Erreur : le CSMS n'est pas disponible sur le port 9000."
    exit 1
fi

echo "CSMS disponible sur le port 9000."

# 6. Lancer les 15 bornes
echo ""
echo "Lancement des 15 bornes VoltCare..."

echo ""
echo "Commandes disponibles :"
echo "  panne MRK-001 surchauffe"
echo "  panne MRK-001 GroundFailure"
echo "  reparer MRK-001"
echo "  etat"
echo "  quitter"
echo ""
echo "Pour arreter le simulateur, tape : quitter ou utilise Ctrl+C."

"$PYTHON" main.py
