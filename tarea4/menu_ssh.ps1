# Script de Gestion SSH - Windows Server
# ─────────────────────────────────────────────

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
        Write-Host "ERROR: Ejecuta PowerShell COMO ADMINISTRADOR." -ForegroundColor Red
        exit 1
    }
}

function Menu-Principal {
    Clear-Host
    Write-Host "========================================="
    Write-Host "           ADMINISTRACION SSH"
    Write-Host "========================================="
    Write-Host " 1. Verificar instalacion y estado"
    Write-Host " 2. Instalar OpenSSH Server"
    Write-Host " 3. Cambiar puerto SSH"
    Write-Host " 4. Monitoreo de conexiones activas"
    Write-Host " 5. Desinstalar OpenSSH Server"
    Write-Host " 6. Salir"
    Write-Host "========================================="
}

function Verificar-SSH {
    Write-Host "`nVerificando..."
    $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if ($svc) {
        Write-Host "Estado  : Instalado"
        Write-Host "Servicio: $($svc.Status)"
        
        # Obtener puerto desde el registro o config
        # Por defecto suele ser 22 si no hay registro
        $port = (Get-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name "DefaultPort" -ErrorAction SilentlyContinue).DefaultPort
        if (-not $port) { $port = 22 }
        Write-Host "Puerto  : $port"
    } else {
        Write-Host "Estado  : No instalado" -ForegroundColor Red
    }
}

function Instalar-SSH {
    Write-Host "`nInstalando OpenSSH Server..."
    Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
    Start-Service sshd
    Set-Service -Name sshd -StartupType Automatic
    New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -ErrorAction SilentlyContinue | Out-Null
    Write-Host "Instalacion finalizada." -ForegroundColor Green
}

function Configurar-Puerto {
    $puerto = (Read-Host "`nNuevo puerto (ej: 2222)").Trim()
    if ($puerto -match "^\d+$") {
        # Actualizar puerto en registro (OpenSSH Windows lo lee de aqui si se configura)
        # Opcionalmente se puede editar el archivo de texto, pero el registro es mas directo para scripts
        Set-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name "DefaultPort" -Value $puerto -Type DWord -ErrorAction SilentlyContinue
        
        # Actualizar Firewall
        Remove-NetFirewallRule -DisplayName "OpenSSH Server (sshd)" -ErrorAction SilentlyContinue | Out-Null
        New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -LocalPort $puerto -Action Allow | Out-Null
        
        Restart-Service sshd
        Write-Host "Puerto cambiado a $puerto y firewall actualizado." -ForegroundColor Green
    } else {
        Write-Host "Puerto invalido." -ForegroundColor Red
    }
}

function Monitoreo-Conexiones {
    Write-Host "`n--- Conexiones TCP en puertos SSH ---"
    Get-NetTCPConnection | Where-Object { $_.LocalPort -eq 22 -or $_.LocalPort -gt 2000 } | Select-Object LocalAddress, LocalPort, RemoteAddress, RemotePort, State | Format-Table -AutoSize
}

function Desinstalar-SSH {
    $confirm = (Read-Host "¿Desinstalar OpenSSH? (s/n)").Trim().ToLower()
    if ($confirm -eq "s") {
        Stop-Service sshd -ErrorAction SilentlyContinue
        Remove-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
        Write-Host "Desinstalado." -ForegroundColor Green
    }
}

function Main {
    Assert-Admin
    do {
        Menu-Principal
        $op = (Read-Host "Opcion").Trim()
        switch ($op) {
            "1" { Verificar-SSH }
            "2" { Instalar-SSH }
            "3" { Configurar-Puerto }
            "4" { Monitoreo-Conexiones }
            "5" { Desinstalar-SSH }
            "6" { break }
        }
        if ($op -ne "6") { Read-Host "`nENTER para continuar..." }
    } while ($op -ne "6")
}

Main
