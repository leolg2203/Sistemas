# Script de Menu General - Windows Server
# ─────────────────────────────────────────────

function Mostrar-Menu {
    Clear-Host
    Write-Host "========================================="
    Write-Host "       GESTION DE SERVICIOS DE RED"
    Write-Host "========================================="
    Write-Host " 1. Administracion DNS"
    Write-Host " 2. Administracion DHCP"
    Write-Host " 3. Administracion SSH"
    Write-Host " 4. Salir"
    Write-Host "========================================="
}

do {
    Mostrar-Menu
    $OPC = (Read-Host "Selecciona una opcion").Trim()

    switch ($OPC) {
        "1" {
            if (Test-Path ".\menu_dns.ps1") {
                & ".\menu_dns.ps1"
            } else {
                Write-Host "Error: menu_dns.ps1 no encontrado." -ForegroundColor Red
                Read-Host "Presiona ENTER para continuar"
            }
        }
        "2" {
            if (Test-Path ".\menu_dhcp.ps1") {
                & ".\menu_dhcp.ps1"
            } else {
                Write-Host "Error: menu_dhcp.ps1 no encontrado." -ForegroundColor Red
                Read-Host "Presiona ENTER para continuar"
            }
        }
        "3" {
            if (Test-Path ".\menu_ssh.ps1") {
                & ".\menu_ssh.ps1"
            } else {
                Write-Host "Error: menu_ssh.ps1 no encontrado." -ForegroundColor Red
                Read-Host "Presiona ENTER para continuar"
            }
        }
        "4" {
            Write-Host "Saliendo..."
            break
        }
        default {
            Write-Host "Opcion no valida." -ForegroundColor Yellow
            Start-Sleep -Seconds 1
        }
    }
} while ($OPC -ne "3")
