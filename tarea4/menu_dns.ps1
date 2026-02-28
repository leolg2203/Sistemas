# Script de Gestion DNS - Windows Server
# ─────────────────────────────────────────────

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
        Write-Host "ERROR: Ejecuta PowerShell COMO ADMINISTRADOR." -ForegroundColor Red
        exit 1
    }
}

Set-StrictMode -Version Latest
$ErrorActionPreference = "SilentlyContinue"

# ─────────────────────────────────────────────
# FUNCIONES AUXILIARES
# ─────────────────────────────────────────────

function Obtener-IP ($iface) {
    $result = Get-NetIPAddress -InterfaceAlias $iface -AddressFamily IPv4 -ErrorAction SilentlyContinue |
              Where-Object { $_.IPAddress -notlike "169.*" }
    if ($result) { return $result.IPAddress } else { return $null }
}

function Validar-IP ($ip) {
    return [ipaddress]::TryParse($ip, [ref]$null)
}

function Leer-IP-Opcional ($mensaje) {
    while ($true) {
        $v = (Read-Host $mensaje).Trim()
        if ($v -eq "") { return "" }
        if (Validar-IP $v) { return $v }
        Write-Host "IP invalida. Intenta de nuevo o presiona ENTER para omitir." -ForegroundColor Yellow
    }
}

# ─────────────────────────────────────────────
# MENUS
# ─────────────────────────────────────────────

function Menu-Principal {
    Write-Host "`n========================================="
    Write-Host "          ADMINISTRACION DNS"
    Write-Host "========================================="
    Write-Host " 1. Verificar instalacion"
    Write-Host " 2. Instalar DNS"
    Write-Host " 3. Configurar DNS (Forwarder)"
    Write-Host " 4. ABC Dominios"
    Write-Host " 5. Salir"
    Write-Host "========================================="
}

function Menu-ABC {
    Write-Host "`n========================================="
    Write-Host "           ABC DOMINIOS"
    Write-Host "========================================="
    Write-Host " 1. Listar dominios"
    Write-Host " 2. Agregar dominio"
    Write-Host " 3. Eliminar dominio"
    Write-Host " 4. Consultar dominio"
    Write-Host " 5. Volver al menu principal"
    Write-Host "========================================="
}

# ─────────────────────────────────────────────
# OPCION 1 - VERIFICAR
# ─────────────────────────────────────────────

function Verificar-DNS {
    Write-Host "`nVerificando instalacion..."
    $feat = Get-WindowsFeature -Name DNS -ErrorAction SilentlyContinue
    if ($feat -and $feat.Installed) {
        Write-Host "Estado  : Instalado" -ForegroundColor Green
        $svc = Get-Service -Name DNS -ErrorAction SilentlyContinue
        if ($svc) {
            Write-Host "Servicio: $($svc.Status)"
        } else {
            Write-Host "Servicio: No encontrado (puede requerir reinicio)" -ForegroundColor Yellow
        }
    } else {
        Write-Host "Estado  : NO instalado" -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────
# OPCION 2 - INSTALAR
# ─────────────────────────────────────────────

function Instalar-DNS {
    Write-Host "`nInstalando DNS..."
    Install-WindowsFeature -Name DNS -IncludeManagementTools | Out-Null
    Start-Service DNS -ErrorAction SilentlyContinue
    Write-Host "DNS instalado correctamente." -ForegroundColor Green
}

# ─────────────────────────────────────────────
# OPCION 3 - CONFIGURAR FORWARDER
# ─────────────────────────────────────────────

function Configurar-DNS {
    $forward = Leer-IP-Opcional "IP Forwarder (ej: 8.8.8.8, ENTER para omitir)"
    if ($forward -eq "") { Write-Host "Configuracion de forwarder omitida."; return }

    # Reemplazar forwarders directamente via registro para evitar el error
    # "Failed to reset forwarders" que lanza Set/Remove-DnsServerForwarder en algunos entornos
    $configurado = $false

    try {
        # Metodo 1: Registro de Windows (mas confiable)
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\DNS\Parameters"
        Set-ItemProperty -Path $regPath -Name "Forwarders" -Value @($forward) -Type MultiString -ErrorAction Stop
        $configurado = $true
        Write-Host "Forwarder configurado via registro: $forward" -ForegroundColor Green
    } catch {}

    if (-not $configurado) {
        try {
            # Metodo 2: WMI directo
            $dnsServer = Get-WmiObject -Namespace "root\MicrosoftDNS" -Class "MicrosoftDNS_Server" -ErrorAction Stop
            $dnsServer.Forwarders = @($forward)
            $dnsServer.Put() | Out-Null
            $configurado = $true
            Write-Host "Forwarder configurado via WMI: $forward" -ForegroundColor Green
        } catch {}
    }

    if (-not $configurado) {
        try {
            # Metodo 3: Add directo sin intentar limpiar primero
            Add-DnsServerForwarder -IPAddress $forward -ErrorAction Stop
            $configurado = $true
            Write-Host "Forwarder configurado: $forward" -ForegroundColor Green
        } catch {
            Write-Host "ERROR al configurar forwarder: $($_.Exception.Message)" -ForegroundColor Red
            return
        }
    }

    Restart-Service DNS -ErrorAction SilentlyContinue
    Write-Host "Servicio DNS reiniciado."
}

# ─────────────────────────────────────────────
# ABC - 1. LISTAR
# ─────────────────────────────────────────────

function Listar-Dominios {
    Write-Host "`n========================================="
    Write-Host " DOMINIOS CONFIGURADOS"
    Write-Host "========================================="
    $zonas = @(Get-DnsServerZone -ErrorAction SilentlyContinue |
               Where-Object { -not $_.IsAutoCreated })

    if ($zonas.Count -eq 0) {
        Write-Host " (No hay dominios configurados)"
    } else {
        $zonas | Select-Object ZoneName, ZoneType | Format-Table -AutoSize
    }
}

# ─────────────────────────────────────────────
# ABC - 2. AGREGAR
# ─────────────────────────────────────────────

function Agregar-Dominio {
    # Nombre del dominio
    $dom = (Read-Host "Nombre del dominio (ej: midominio.local)").Trim()
    if ([string]::IsNullOrWhiteSpace($dom)) {
        Write-Host "Nombre de dominio invalido." -ForegroundColor Red
        return
    }

    # Verificar si ya existe
    $zonaExiste = Get-DnsServerZone -Name $dom -ErrorAction SilentlyContinue
    if ($zonaExiste) {
        Write-Host "El dominio '$dom' ya existe." -ForegroundColor Yellow
        $sobrescribir = (Read-Host "¿Deseas sobreescribir los registros? (s/n)").Trim().ToLower()
        if ($sobrescribir -ne "s") { return }
    }

    # Seleccion de IP
    Write-Host "`n¿Como deseas asignar la IP al dominio?"
    Write-Host " 1. Ingresar IP manualmente"
    Write-Host " 2. Detectar automaticamente desde interfaz de red"
    $modoIP = (Read-Host "Opcion").Trim()

    $ip = $null

    if ($modoIP -eq "1") {
        while ($true) {
            $ipInput = (Read-Host "Ingresa la IP para el dominio").Trim()
            if (Validar-IP $ipInput) { $ip = $ipInput; break }
            Write-Host "IP invalida. Intenta de nuevo." -ForegroundColor Yellow
        }

    } elseif ($modoIP -eq "2") {
        $adapters = @(Get-NetAdapter | Where-Object { $_.Status -eq "Up" })
        if ($adapters.Count -eq 0) {
            Write-Host "No se encontraron interfaces activas." -ForegroundColor Red
            return
        }
        Write-Host "`nInterfaces disponibles:"
        for ($i = 0; $i -lt $adapters.Count; $i++) {
            Write-Host "  $($i+1). $($adapters[$i].Name)"
        }
        do {
            $sel = Read-Host "Selecciona una interfaz (numero)"
            [int]$idx = 0
        } until ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $adapters.Count)

        $ip = Obtener-IP $adapters[$idx - 1].Name
        if (-not $ip) {
            Write-Host "No se pudo obtener IP de la interfaz seleccionada." -ForegroundColor Red
            return
        }
        Write-Host "IP detectada: $ip" -ForegroundColor Cyan

    } else {
        Write-Host "Opcion invalida." -ForegroundColor Red
        return
    }

    # Registros adicionales opcionales
    $www  = (Read-Host "¿Agregar registro www?  (s/n)").Trim().ToLower()
    $ftp  = (Read-Host "¿Agregar registro ftp?  (s/n)").Trim().ToLower()
    $mail = (Read-Host "¿Agregar registro mail? (s/n)").Trim().ToLower()

    # Crear zona si no existia
    if (-not $zonaExiste) {
        try {
            Add-DnsServerPrimaryZone -Name $dom -ZoneFile "$dom.dns" -ErrorAction Stop
        } catch {
            Write-Host "ERROR al crear la zona: $($_.Exception.Message)" -ForegroundColor Red
            return
        }
    }

    # Helper: elimina registro existente antes de agregar para evitar duplicados
    function Add-RegistroA ($nombre, $zona, $ipAddr) {
        $existe = Get-DnsServerResourceRecord -ZoneName $zona -Name $nombre -RRType A -ErrorAction SilentlyContinue
        if ($existe) {
            Remove-DnsServerResourceRecord -ZoneName $zona -Name $nombre -RRType A -Force -ErrorAction SilentlyContinue
        }
        Add-DnsServerResourceRecordA -Name $nombre -ZoneName $zona -IPv4Address $ipAddr -ErrorAction SilentlyContinue
    }

    Add-RegistroA "@"  $dom $ip
    Add-RegistroA "ns" $dom $ip
    if ($www  -eq "s") { Add-RegistroA "www"  $dom $ip }
    if ($ftp  -eq "s") { Add-RegistroA "ftp"  $dom $ip }
    if ($mail -eq "s") { Add-RegistroA "mail" $dom $ip }

    Restart-Service DNS -ErrorAction SilentlyContinue

    $registros = "@ , ns"
    if ($www  -eq "s") { $registros += " , www" }
    if ($ftp  -eq "s") { $registros += " , ftp" }
    if ($mail -eq "s") { $registros += " , mail" }

    Write-Host "`n=========================================" -ForegroundColor Green
    Write-Host " Dominio configurado exitosamente"
    Write-Host "-----------------------------------------"
    Write-Host " Dominio   : $dom"
    Write-Host " IP        : $ip"
    Write-Host " Registros : $registros"
    Write-Host "=========================================" -ForegroundColor Green
}

# ─────────────────────────────────────────────
# ABC - 3. ELIMINAR
# ─────────────────────────────────────────────

function Borrar-Dominio {
    $zonas = @(Get-DnsServerZone -ErrorAction SilentlyContinue |
               Where-Object { -not $_.IsAutoCreated })

    if ($zonas.Count -eq 0) {
        Write-Host "No hay dominios configurados para eliminar." -ForegroundColor Yellow
        return
    }

    Write-Host "`nDominios disponibles:"
    for ($i = 0; $i -lt $zonas.Count; $i++) {
        Write-Host "  $($i+1). $($zonas[$i].ZoneName)"
    }

    $dom = (Read-Host "Escribe el nombre exacto del dominio a eliminar").Trim()
    if ([string]::IsNullOrWhiteSpace($dom)) { Write-Host "Nombre invalido."; return }

    $zonaExiste = Get-DnsServerZone -Name $dom -ErrorAction SilentlyContinue
    if (-not $zonaExiste) {
        Write-Host "ERROR: El dominio '$dom' no existe en este servidor DNS." -ForegroundColor Red
        return
    }

    $confirm = (Read-Host "¿Confirmas eliminar '$dom'? (s/n)").Trim().ToLower()
    if ($confirm -ne "s") { Write-Host "Operacion cancelada."; return }

    try {
        Remove-DnsServerZone -Name $dom -Force -ErrorAction Stop
        Restart-Service DNS -ErrorAction SilentlyContinue
        Write-Host "Dominio '$dom' eliminado correctamente." -ForegroundColor Green
    } catch {
        Write-Host "ERROR al eliminar: $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────
# ABC - 4. CONSULTAR
# ─────────────────────────────────────────────

function Consultar-DNS {
    $dom = (Read-Host "Dominio o IP a consultar").Trim()
    if ([string]::IsNullOrWhiteSpace($dom)) { Write-Host "Entrada invalida."; return }

    try {
        $result = Resolve-DnsName $dom -ErrorAction Stop
        $result | Format-Table -AutoSize
    } catch {
        Write-Host "No se pudo resolver '$dom': $($_.Exception.Message)" -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────
# GESTION SUB-MENU ABC
# ─────────────────────────────────────────────

function Gestionar-ABC {
    $salirABC = $false
    while (-not $salirABC) {
        Menu-ABC
        $sub = (Read-Host "Opcion").Trim()
        try {
            switch ($sub) {
                "1" { Listar-Dominios }
                "2" { Agregar-Dominio }
                "3" { Borrar-Dominio }
                "4" { Consultar-DNS }
                "5" { $salirABC = $true }
                default { Write-Host "Opcion no valida." -ForegroundColor Yellow }
            }
        } catch {
            Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        }
        if (-not $salirABC) { Read-Host "`nENTER para continuar..." }
    }
}

# ─────────────────────────────────────────────
# PUNTO DE ENTRADA
# ─────────────────────────────────────────────

function Main {
    Assert-Admin

    while ($true) {
        Menu-Principal
        $op = (Read-Host "Seleccione").Trim()

        try {
            switch ($op) {
                "1" { Verificar-DNS }
                "2" { Instalar-DNS }
                "3" { Configurar-DNS }
                "4" { Gestionar-ABC }
                "5" { exit }
                default { Write-Host "Opcion no valida." -ForegroundColor Yellow }
            }
        } catch {
            Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        }

        Read-Host "`nENTER para continuar..."
    }
}

# Ejecutar programa
Main