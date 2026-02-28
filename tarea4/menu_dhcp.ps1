# Script de Gestion DHCP - Windows Server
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
$ConfirmPreference = "None"
$ErrorActionPreference = "SilentlyContinue"

# ─────────────────────────────────────────────
# FUNCIONES DE VALIDACION
# ─────────────────────────────────────────────

function Validar-IP-Host ($ip) {
    $obj = $null
    if (-not [ipaddress]::TryParse($ip, [ref]$obj)) { return $false }
    $b = $obj.GetAddressBytes()
    if (($b[0] -eq 0) -or ($b[0] -eq 127) -or ($b[0] -ge 224)) { return $false }
    return $true
}

function Validar-Formato-IP ($ip) {
    return [ipaddress]::TryParse($ip, [ref]$null)
}

# Calcula prefijo a partir de máscara
function Get-Prefix ($m) {
    try {
        $bits = ""
        [ipaddress]::Parse($m).GetAddressBytes() | ForEach-Object {
            $bits += [System.Convert]::ToString($_, 2).PadLeft(8, '0')
        }
        return ($bits.ToCharArray() | Where-Object { $_ -eq '1' }).Count
    } catch { return 24 }
}

# Calcula máscara y clase automáticamente a partir de la IP del servidor
function Calcular-Mascara ($ip) {
    $b = ([ipaddress]$ip).GetAddressBytes()
    $primerOcteto = $b[0]

    if ($primerOcteto -ge 1 -and $primerOcteto -le 126) {
        # Clase A
        return @{ Mascara = "255.0.0.0"; Prefijo = 8; Clase = "A" }
    } elseif ($primerOcteto -ge 128 -and $primerOcteto -le 191) {
        # Clase B
        return @{ Mascara = "255.255.0.0"; Prefijo = 16; Clase = "B" }
    } else {
        # Clase C (192-223)
        return @{ Mascara = "255.255.255.0"; Prefijo = 24; Clase = "C" }
    }
}

# Calcula ScopeId (dirección de red) aplicando la máscara a la IP
function Calcular-ScopeId ($ip, $mascara) {
    $ipBytes   = ([ipaddress]$ip).GetAddressBytes()
    $maskBytes = ([ipaddress]$mascara).GetAddressBytes()
    $net = for ($i = 0; $i -lt 4; $i++) { $ipBytes[$i] -band $maskBytes[$i] }
    return ($net -join ".")
}

# ─────────────────────────────────────────────
# MENUS
# ─────────────────────────────────────────────

function Menu-Principal {
    Write-Host "`n========================================="
    Write-Host "       ADMINISTRACION DHCP"
    Write-Host "========================================="
    Write-Host " 1. Verificar instalacion"
    Write-Host " 2. Instalar DHCP"
    Write-Host " 3. Configurar ambito (Scope)"
    Write-Host " 4. Gestionar ambitos existentes"
    Write-Host " 5. Monitoreo de clientes"
    Write-Host " 6. Desinstalar DHCP"
    Write-Host " 7. Salir"
    Write-Host "========================================="
}

# ─────────────────────────────────────────────
# OPCION 1 – VERIFICAR
# ─────────────────────────────────────────────

function Verificar-DHCP {
    if (Test-Path "C:\Windows\System32\dhcpssvc.dll") {
        Write-Host "`nEstado : Instalado"
        $serv = Get-Service -Name DHCPServer -ErrorAction SilentlyContinue
        if ($serv) {
            Write-Host "Servicio: $($serv.Status)"
        } else {
            Write-Host "Servicio: No encontrado"
        }
    } else {
        Write-Host "`nEstado: No instalado"
    }
}

# ─────────────────────────────────────────────
# OPCION 2 – INSTALAR
# ─────────────────────────────────────────────

function Instalar-DHCP {
    Write-Host "`nInstalando componentes..."
    dism /online /enable-feature /featurename:DHCPServer /all /norestart | Out-Null
    Install-WindowsFeature DHCP -IncludeManagementTools | Out-Null
    Set-Service -Name DHCPServer -StartupType Automatic
    Start-Service DHCPServer
    Write-Host "Proceso finalizado."
}

# ─────────────────────────────────────────────
# OPCION 3 – CONFIGURAR SCOPE
# ─────────────────────────────────────────────

function Configurar-Scope {
    $Adapter = @(Get-NetAdapter | Where-Object Status -eq "Up")
    if ($Adapter.Count -eq 0) { Write-Host "Error: No hay interfaces de red activas."; return }

    # Seleccionar interfaz
    Write-Host "`nInterfaces disponibles:"
    for ($i = 0; $i -lt $Adapter.Count; $i++) {
        Write-Host "  $($i+1). $($Adapter[$i].Name)"
    }
    do {
        $sel = Read-Host "Selecciona interfaz (numero)"
        [int]$idx = 0
    } until ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $Adapter.Count)
    $AdapterElegido = $Adapter[$idx - 1]

    # Nombre del ámbito
    $NombreScope = (Read-Host "Nombre del ambito (ej: Red_Oficina)").Trim()
    if ([string]::IsNullOrWhiteSpace($NombreScope)) { $NombreScope = "DHCP_Scope" }

    # IP Servidor (inicio de rango)
    do { $IP_SRV = (Read-Host "IP Servidor (inicio de rango)").Trim() } until (Validar-IP-Host $IP_SRV)

    # Calcular máscara automáticamente
    $infoMask = Calcular-Mascara $IP_SRV
    Write-Host "Clase $($infoMask.Clase) detectada -> Mascara: $($infoMask.Mascara) (/$($infoMask.Prefijo))"
    $confirmar = (Read-Host "¿Usar esta mascara? (s/n)").Trim().ToLower()
    if ($confirmar -ne "s") {
        do { $MASK = (Read-Host "Ingresa mascara manualmente").Trim() } until (Validar-Formato-IP $MASK)
        $Prefijo = Get-Prefix $MASK
    } else {
        $MASK    = $infoMask.Mascara
        $Prefijo = $infoMask.Prefijo
    }

    # IP Final del rango
    do { $IP_FIN = (Read-Host "IP Final del rango").Trim() } until (Validar-IP-Host $IP_FIN)

    # Opcionales
    $GW   = (Read-Host "Puerta de Enlace (ENTER para omitir)").Trim()
    $DNS1 = (Read-Host "DNS 1           (ENTER para omitir)").Trim()
    $DNS2 = (Read-Host "DNS 2           (ENTER para omitir)").Trim()

    do {
        $TIEMPO = (Read-Host "Segundos de concesion (ej: 86400)").Trim()
        [int]$seg = 0
    } until ([int]::TryParse($TIEMPO, [ref]$seg) -and $seg -gt 0)

    # Calcular ScopeId y primer host del pool
    $ScopeID  = Calcular-ScopeId $IP_SRV $MASK
    $Bytes    = ([ipaddress]$IP_SRV).GetAddressBytes()
    $IP_START = "$($Bytes[0]).$($Bytes[1]).$($Bytes[2]).$($Bytes[3] + 1)"

    # Asignar IP estática al servidor
    $AdapterElegido | Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

    if ($GW -and (Validar-IP-Host $GW)) {
        New-NetIPAddress -InterfaceAlias $AdapterElegido.Name -IPAddress $IP_SRV `
            -PrefixLength $Prefijo -DefaultGateway $GW -Confirm:$false | Out-Null
    } else {
        New-NetIPAddress -InterfaceAlias $AdapterElegido.Name -IPAddress $IP_SRV `
            -PrefixLength $Prefijo -Confirm:$false | Out-Null
    }

    # Eliminar scopes anteriores y crear nuevo
    @(Get-DhcpServerv4Scope -ErrorAction SilentlyContinue) | ForEach-Object {
        Remove-DhcpServerv4Scope -ScopeId $_.ScopeId -Force -ErrorAction SilentlyContinue
    }

    $TS = New-TimeSpan -Seconds $seg
    Add-DhcpServerv4Scope -Name $NombreScope -StartRange $IP_START -EndRange $IP_FIN `
        -SubnetMask $MASK -LeaseDuration $TS -State Active

    # Opciones de scope
    if ($GW -and (Validar-IP-Host $GW)) {
        Set-DhcpServerv4OptionValue -ScopeId $ScopeID -Router $GW -Force
    }

    $listaDNS = @()
    if ($DNS1 -and (Validar-IP-Host $DNS1)) { $listaDNS += $DNS1 }
    if ($DNS2 -and (Validar-IP-Host $DNS2)) { $listaDNS += $DNS2 }
    if ($listaDNS.Count -gt 0) {
        Set-DhcpServerv4OptionValue -ScopeId $ScopeID -DnsServer $listaDNS -Force
    }

    # Registro, binding y firewall
    Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\DHCPServer\Parameters" `
        -Name "DisableRogueDetection" -Value 1 -Type DWord -ErrorAction SilentlyContinue
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12" `
        -Name "ConfigurationState" -Value 2 -Type DWord -ErrorAction SilentlyContinue
    Set-DhcpServerv4Binding -InterfaceAlias $AdapterElegido.Name -BindingState $true -ErrorAction SilentlyContinue
    Set-NetFirewallProfile -Profile Domain,Public,Private -Enabled False -ErrorAction SilentlyContinue

    Restart-Service DHCPServer -ErrorAction SilentlyContinue

    Write-Host "`n========================================="
    Write-Host " Scope creado exitosamente"
    Write-Host "-----------------------------------------"
    Write-Host " Nombre    : $NombreScope"
    Write-Host " ScopeId   : $ScopeID"
    Write-Host " IP Srv    : $IP_SRV"
    Write-Host " Pool      : $IP_START  -  $IP_FIN"
    Write-Host " Mascara   : $MASK (/$Prefijo)"
    Write-Host " Lease     : $seg segundos"
    if ($GW)   { Write-Host " Gateway   : $GW" }
    if ($DNS1) { Write-Host " DNS1      : $DNS1" }
    if ($DNS2) { Write-Host " DNS2      : $DNS2" }
    Write-Host "========================================="
}

# ─────────────────────────────────────────────
# OPCION 4 – GESTIONAR SCOPES EXISTENTES
# ─────────────────────────────────────────────

function Gestionar-Scopes {
    $scopes = @(Get-DhcpServerv4Scope -ErrorAction SilentlyContinue)

    if ($scopes.Count -eq 0) {
        Write-Host "`nNo hay ambitos configurados en este servidor."
        return
    }

    Write-Host "`n========================================="
    Write-Host " AMBITOS EXISTENTES"
    Write-Host "========================================="
    for ($i = 0; $i -lt $scopes.Count; $i++) {
        $s = $scopes[$i]
        Write-Host ("  {0}. [{1}] {2}  |  {3} - {4}  |  Mascara: {5}  |  Estado: {6}" -f `
            ($i+1), $s.ScopeId, $s.Name, $s.StartRange, $s.EndRange, $s.SubnetMask, $s.State)
    }
    Write-Host "-----------------------------------------"
    Write-Host " E. Eliminar un ambito"
    Write-Host " T. Eliminar TODOS los ambitos"
    Write-Host " V. Volver al menu principal"
    Write-Host "========================================="

    $sub = (Read-Host "Opcion").Trim().ToUpper()

    switch ($sub) {

        "E" {
            do {
                $sel = Read-Host "Numero de ambito a eliminar"
                [int]$idx = 0
            } until ([int]::TryParse($sel, [ref]$idx) -and $idx -ge 1 -and $idx -le $scopes.Count)

            $scopeElegido = $scopes[$idx - 1]
            $confirm = (Read-Host "¿Eliminar '$($scopeElegido.Name)' ($($scopeElegido.ScopeId))? (s/n)").Trim().ToLower()
            if ($confirm -eq "s") {
                Remove-DhcpServerv4Scope -ScopeId $scopeElegido.ScopeId -Force -ErrorAction Stop
                Write-Host "Ambito '$($scopeElegido.Name)' eliminado."
                Restart-Service DHCPServer -ErrorAction SilentlyContinue
            } else {
                Write-Host "Operacion cancelada."
            }
        }

        "T" {
            $confirm = (Read-Host "¿Eliminar TODOS los ambitos? (s/n)").Trim().ToLower()
            if ($confirm -eq "s") {
                foreach ($s in $scopes) {
                    Remove-DhcpServerv4Scope -ScopeId $s.ScopeId -Force -ErrorAction SilentlyContinue
                    Write-Host "Eliminado: $($s.Name) ($($s.ScopeId))"
                }
                Restart-Service DHCPServer -ErrorAction SilentlyContinue
                Write-Host "Todos los ambitos eliminados."
            } else {
                Write-Host "Operacion cancelada."
            }
        }

        "V" { return }

        default { Write-Host "Opcion no valida." }
    }
}

# ─────────────────────────────────────────────
# OPCION 5 – MONITOREO
# ─────────────────────────────────────────────

function Monitoreo-Clientes {
    $scopes = @(Get-DhcpServerv4Scope -ErrorAction SilentlyContinue)
    if ($scopes.Count -eq 0) { Write-Host "`nNo hay ambitos configurados."; return }

    Write-Host "`n--- Concesiones activas ---"
    foreach ($s in $scopes) {
        Write-Host "`nScope: $($s.Name) ($($s.ScopeId))"
        $leases = @(Get-DhcpServerv4Lease -ScopeId $s.ScopeId -ErrorAction SilentlyContinue)
        if ($leases.Count -eq 0) {
            Write-Host "  (Sin concesiones activas)"
        } else {
            $leases | Select-Object IPAddress, HostName, ClientId, AddressState | Format-Table -AutoSize
        }
    }
}

# ─────────────────────────────────────────────
# OPCION 6 – DESINSTALAR
# ─────────────────────────────────────────────

function Desinstalar-DHCP {
    $confirm = (Read-Host "¿Desinstalar DHCP? Esto eliminara toda la configuracion. (s/n)").Trim().ToLower()
    if ($confirm -ne "s") { Write-Host "Operacion cancelada."; return }

    Write-Host "Desinstalando..."
    dism /online /disable-feature /featurename:DHCPServer /norestart | Out-Null
    Uninstall-WindowsFeature DHCP -IncludeManagementTools -Confirm:$false | Out-Null
    Write-Host "DHCP desinstalado."
}

# ─────────────────────────────────────────────
# PUNTO DE ENTRADA
# ─────────────────────────────────────────────

function Main {
    Assert-Admin

    do {
        Menu-Principal
        $OPC = (Read-Host "Opcion").Trim()

        try {
            switch ($OPC) {
                "1" { Verificar-DHCP }
                "2" { Instalar-DHCP }
                "3" { Configurar-Scope }
                "4" { Gestionar-Scopes }
                "5" { Monitoreo-Clientes }
                "6" { Desinstalar-DHCP }
                "7" { break }
                default { Write-Host "Opcion no valida." }
            }
        } catch {
            Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        }

        if ($OPC -ne "7") { Read-Host "`nENTER para continuar..." }

    } while ($OPC -ne "7")
}

# Ejecutar programa
Main
