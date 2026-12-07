
#!/usr/bin/env bash

set -Eeuo pipefail

# Usage : ./simulator/demarrer.sh                    (simulateur + passerelle)
#         ./simulator/demarrer.sh --sans-passerelle  (simulateur seul, sans Salesforce)
SANS_PASSERELLE=false
if [[ "${1:-}" == "--sans-passerelle" ]]; then
    SANS_PASSERELLE=true
fi

# Chemins du projet
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIMULATOR_DIR="$PROJECT_ROOT/simulator"
PYTHON="$SIMULATOR_DIR/.venv/bin/python"

# Variables de suivi
CSMS_PID=""
PASSERELLE_PID=""
DOCKER_DEMARRE=false

echo "=== VoltCare - Demarrage de la demonstration ==="

# Arret propre
cleanup() {
    local code=$?

    trap - EXIT INT TERM

    echo ""
    echo "=== Arret de la demonstration ==="

    # Arreter la passerelle en premier, apres un court delai : les derniers
    # statuts des bornes partent vers Salesforce (envoi par lots toutes les 2 s).
    # SIGTERM = Ctrl+C pour la passerelle : elle envoie sa file avant de quitter.
    if [[ -n "$PASSERELLE_PID" ]] && kill -0 "$PASSERELLE_PID" 2>/dev/null; then
        echo "Envoi des derniers evenements a Salesforce..."
        sleep 3
        kill -TERM "$PASSERELLE_PID" 2>/dev/null || true
        wait "$PASSERELLE_PID" 2>/dev/null || true
        echo "Passerelle arretee."
    fi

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
echo "[1/5] Verification de Python..."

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
echo "[2/5] Demarrage de Mosquitto..."

cd "$PROJECT_ROOT"

BROKER_ETAT="$(docker inspect -f '{{.State.Running}}' voltcare-mosquitto 2>/dev/null || true)"

docker compose up -d

if [[ "$BROKER_ETAT" != "true" ]]; then
    DOCKER_DEMARRE=true
fi

echo "Mosquitto est demarre."

# 3b. Demarrer la passerelle MQTT -> Salesforce (VC-94)
# Elle demarre AVANT les bornes pour recevoir leurs BootNotifications.
# Journaux : gateway/passerelle.log (tail -f gateway/passerelle.log).
echo ""
echo "[3/5] Demarrage de la passerelle MQTT -> Salesforce..."

if [[ "$SANS_PASSERELLE" == true ]]; then
    echo "Passerelle ignoree (--sans-passerelle)."
elif [[ ! -f "$PROJECT_ROOT/gateway/.env" ]]; then
    echo "Attention : gateway/.env introuvable, passerelle non demarree."
    echo "Copier gateway/.env.example vers gateway/.env (voir gateway/README.md)."
else
    if ! "$PYTHON" -c "import requests, dotenv, paho.mqtt, jsonschema" 2>/dev/null; then
        echo "Erreur : dependances de la passerelle manquantes."
        echo "Lancer : $PYTHON -m pip install -r gateway/requirements.txt"
        exit 1
    fi

    "$PYTHON" "$PROJECT_ROOT/gateway/main.py" > "$PROJECT_ROOT/gateway/passerelle.log" 2>&1 &
    PASSERELLE_PID=$!

    sleep 3
    if ! kill -0 "$PASSERELLE_PID" 2>/dev/null; then
        echo "Erreur : la passerelle s'est arretee au demarrage :"
        tail -5 "$PROJECT_ROOT/gateway/passerelle.log"
        PASSERELLE_PID=""
        exit 1
    fi

    echo "Passerelle demarree (journaux : gateway/passerelle.log)."
fi

# 4. Verifier la configuration
echo ""
echo "[4/5] Verification de la configuration..."

cd "$SIMULATOR_DIR"

"$PYTHON" config.py

echo "Configuration valide."

# 5. Demarrer le serveur central CSMS
echo ""
echo "[5/5] Demarrage du serveur central (CSMS)..."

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
