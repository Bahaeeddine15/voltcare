
# Usage : .\simulator\demarrer.ps1                  (simulateur + passerelle)
#         .\simulator\demarrer.ps1 -SansPasserelle  (simulateur seul, sans Salesforce)
param(
    [switch]$SansPasserelle
)

$ErrorActionPreference = "Stop"

# Chemins du projet
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$SimulatorDir = $PSScriptRoot
$Python = Join-Path $SimulatorDir ".venv\Scripts\python.exe"

# Variables de suivi
$Csms = $null
$Passerelle = $null
$DockerDemarre = $false
$LocationPushed = $false

Write-Host "=== VoltCare - Demarrage de la demonstration ===" -ForegroundColor Cyan

try {
    # 1. Verifier l'environnement Python
    Write-Host "`n[1/5] Verification de Python..."

    if (-not (Test-Path $Python)) {
        throw "Python introuvable : $Python. Verifie que le venv existe."
    }

    Write-Host "Environnement Python trouve." -ForegroundColor Green

    # 2. Parametres temporaires de demonstration
    # Ces variables sont definies avant le lancement des processus Python.
    $env:PAUSE_MIN_S = "20"
    $env:PAUSE_MAX_S = "60"
    $env:SESSION_MIN_S = "60"
    $env:SESSION_MAX_S = "120"
    $env:PROBA_PANNE = "0.0"

    # 3. Demarrer Mosquitto
    Write-Host "`n[2/5] Demarrage de Mosquitto..."

    Push-Location $ProjectRoot
    $LocationPushed = $true

    # Verifier si le broker fonctionne deja
    $EtatBroker = docker inspect -f "{{.State.Running}}" voltcare-mosquitto 2>$null
    $BrokerDejaActif = ($LASTEXITCODE -eq 0 -and "$EtatBroker".Trim() -eq "true")

    docker compose up -d

    if ($LASTEXITCODE -ne 0) {
        throw "Impossible de demarrer Mosquitto."
    }

    if (-not $BrokerDejaActif) {
        $DockerDemarre = $true
    }

    Write-Host "Mosquitto est demarre." -ForegroundColor Green

    # 3. Demarrer la passerelle MQTT -> Salesforce (VC-94)
    # Elle demarre AVANT les bornes pour recevoir leurs BootNotifications.
    # Elle s'ouvre dans sa propre fenetre : ses journaux montrent les lots
    # envoyes a Salesforce pendant la demonstration.
    Write-Host "`n[3/5] Demarrage de la passerelle MQTT -> Salesforce..."

    if ($SansPasserelle) {
        Write-Host "Passerelle ignoree (-SansPasserelle)." -ForegroundColor Yellow
    }
    elseif (-not (Test-Path (Join-Path $ProjectRoot "gateway\.env"))) {
        Write-Warning "gateway\.env introuvable : passerelle non demarree. Copier gateway\.env.example vers gateway\.env (voir gateway\README.md)."
    }
    else {
        # Sous Windows PowerShell 5.1, avec ErrorActionPreference = Stop, la
        # sortie d'erreur d'un programme externe peut interrompre le script :
        # on verifie donc les dependances en mode Continue.
        $AnciennePreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        & $Python -c "import requests, dotenv, paho.mqtt, jsonschema" 2>&1 | Out-Null
        $DependancesOk = ($LASTEXITCODE -eq 0)
        $ErrorActionPreference = $AnciennePreference

        if (-not $DependancesOk) {
            throw "Dependances de la passerelle manquantes. Lancer : $Python -m pip install -r gateway\requirements.txt"
        }

        $Passerelle = Start-Process `
            -FilePath $Python `
            -ArgumentList "gateway\main.py" `
            -WorkingDirectory $ProjectRoot `
            -PassThru

        Start-Sleep -Seconds 3
        $Passerelle.Refresh()
        if ($Passerelle.HasExited) {
            throw "La passerelle s'est arretee au demarrage (code $($Passerelle.ExitCode)). La lancer a la main pour voir l'erreur : $Python gateway\main.py"
        }

        Write-Host "Passerelle demarree (fenetre separee)." -ForegroundColor Green
    }

    # 4. Verifier la configuration du simulateur
    Write-Host "`n[4/5] Verification de la configuration..."

    Push-Location $SimulatorDir
    try {
        & $Python config.py

        if ($LASTEXITCODE -ne 0) {
            throw "La configuration du simulateur est invalide."
        }

        Write-Host "Configuration valide." -ForegroundColor Green

        # 5. Demarrer le serveur central CSMS
        Write-Host "`n[5/5] Demarrage du serveur central (CSMS)..."

        $Csms = Start-Process `
            -FilePath $Python `
            -ArgumentList "csms.py" `
            -WorkingDirectory $SimulatorDir `
            -PassThru

        # Attendre que le port OCPP 9000 soit disponible
        Write-Host "Attente de la disponibilite du serveur OCPP..."

        $Pret = $false

        for ($i = 0; $i -lt 30; $i++) {
            $Csms.Refresh()

            if ($Csms.HasExited) {
                throw "Le CSMS s'est arrete avant de demarrer."
            }

            $Client = New-Object System.Net.Sockets.TcpClient

            try {
                $Client.Connect("127.0.0.1", 9000)
                $Pret = $true
                break
            }
            catch {
                Start-Sleep -Seconds 1
            }
            finally {
                $Client.Dispose()
            }
        }

        if (-not $Pret) {
            throw "Le CSMS n'est pas disponible sur le port 9000."
        }

        Write-Host "CSMS disponible sur le port 9000." -ForegroundColor Green

        # 6. Lancer les 15 bornes
        Write-Host "`nLancement des 15 bornes VoltCare..." -ForegroundColor Cyan

        Write-Host "`nCommandes disponibles :" -ForegroundColor Yellow
        Write-Host "  panne MRK-001 surchauffe"
        Write-Host "  panne MRK-001 GroundFailure"
        Write-Host "  reparer MRK-001"
        Write-Host "  etat"
        Write-Host "  quitter"
        Write-Host "`nPour arreter le simulateur, tape : quitter"

        & $Python main.py

        if ($LASTEXITCODE -ne 0) {
            throw "Le simulateur s'est termine avec une erreur."
        }
    }
    finally {
        Pop-Location
    }
}
finally {
    Write-Host "`n=== Arret de la demonstration ===" -ForegroundColor Yellow

    if ($LocationPushed) {
        Pop-Location
        $LocationPushed = $false
    }

    # Arreter la passerelle en premier, apres un court delai : les derniers
    # statuts des bornes (Unavailable) ont le temps de partir vers Salesforce
    # (envoi par lots toutes les 2 s).
    if ($null -ne $Passerelle) {
        $Passerelle.Refresh()

        if (-not $Passerelle.HasExited) {
            Write-Host "Envoi des derniers evenements a Salesforce..."
            Start-Sleep -Seconds 3
            Stop-Process -Id $Passerelle.Id -ErrorAction SilentlyContinue
            Write-Host "Passerelle arretee." -ForegroundColor Green
        }
    }
    # Arreter proprement le CSMS via le port de controle
    if ($null -ne $Csms) {
        $Csms.Refresh()

        if (-not $Csms.HasExited) {
            Write-Host "Arret du serveur CSMS..."

            try {
                $Client = New-Object System.Net.Sockets.TcpClient
                $Client.Connect("127.0.0.1", 9001)

                $Stream = $Client.GetStream()
                $Bytes = [System.Text.Encoding]::ASCII.GetBytes("STOP`n")
                $Stream.Write($Bytes, 0, $Bytes.Length)

                $Stream.Dispose()
                $Client.Dispose()

                if (-not $Csms.WaitForExit(10000)) {
                    Write-Warning "Le CSMS ne s'est pas arrete dans les delais."
                }
                else {
                    Write-Host "CSMS arrete proprement." -ForegroundColor Green
                }
            }
            catch {
                Write-Warning "Impossible d'envoyer la commande STOP au CSMS : $_"
            }
        }
    }

    # Arreter Mosquitto uniquement si ce script l'a demarre
    if ($DockerDemarre) {
        Write-Host "`nArret de Mosquitto..."

        Push-Location $ProjectRoot
        try {
            docker compose stop

            if ($LASTEXITCODE -ne 0) {
                Write-Warning "Impossible d'arreter Mosquitto automatiquement."
            }
            else {
                Write-Host "Mosquitto est arrete." -ForegroundColor Green
            }
        }
        finally {
            Pop-Location
        }
    }
    else {
        Write-Host "Mosquitto n'a pas ete arrete car il fonctionnait deja avant le lancement."
    }

    Write-Host "`nDemonstration terminee." -ForegroundColor Green
}
