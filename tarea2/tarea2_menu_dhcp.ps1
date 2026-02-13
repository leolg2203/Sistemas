<# 
Menu:
1) Verificar instalacion
2) Instalar DHCP (reinstalar / desinstalar si ya existe)
3) Monitor (estado + config guardada + leases)
4) Restart
5) Salir
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$StateFile = Join-Path $env:ProgramData "dhcp_menu.state.json"
$DhcpServiceName = "DHCPServer"

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $p.IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)) {
        throw "Ejecuta PowerShell COMO ADMINISTRADOR."
    }
}

function Pause-Enter {
    Write-Host ""
    Read-Host "Enter para continuar" | Out-Null
}

function Is-DhcpInstalled {
    try {
        $f = Get-WindowsFeature -Name DHCP -ErrorAction Stop
        return [bool]$f.Installed
    } catch {
        return $false
    }
}

function Install-DhcpSilent {
    Install-WindowsFeature -Name DHCP -IncludeManagementTools | Out-Null
    Start-Service $DhcpServiceName -ErrorAction SilentlyContinue
}

function Uninstall-DhcpSilent {
    Stop-Service $DhcpServiceName -ErrorAction SilentlyContinue
    Uninstall-WindowsFeature -Name DHCP | Out-Null
}

function Test-IPv4([string]$ip) {
    if ([string]::IsNullOrWhiteSpace($ip)) { return $false }
    if ($ip -notmatch '^([0-9]{1,3}\.){3}[0-9]{1,3}$') { return $false }
    $parts = $ip.Split('.')
    foreach ($p in $parts) {
        if ($p -notmatch '^\d+$') { return $false }
        $n = [int]$p
        if ($n -lt 0 -or $n -gt 255) { return $false }
    }
    if ($ip -eq "0.0.0.0" -or $ip -eq "255.255.255.255") { return $false }
    return $true
}

function Read-IPv4([string]$prompt) {
    while ($true) {
        $v = Read-Host "$prompt"
        if (Test-IPv4 $v) { return $v }
        Write-Host "IP invalida."
    }
}

function Read-IPv4Optional([string]$prompt) {
    while ($true) {
        $v = Read-Host "$prompt (Enter para omitir)"
        if ([string]::IsNullOrWhiteSpace($v)) { return "" }
        if (Test-IPv4 $v) { return $v }
        Write-Host "IP invalida."
    }
}

function Read-Int([string]$prompt) {
    while ($true) {
        $v = Read-Host "$prompt"
        if ($v -match '^\d+$') { return [int]$v }
        Write-Host "Numero invalido."
    }
}

function IpToInt([string]$ip) {
    $p = $ip.Split('.') | ForEach-Object { [uint32]$_ }
    return ([uint32]($p[0] -shl 24) + [uint32]($p[1] -shl 16) + [uint32]($p[2] -shl 8) + [uint32]$p[3])
}

function IntToIp([uint32]$n) {
    $a = ($n -shr 24) -band 255
    $b = ($n -shr 16) -band 255
    $c = ($n -shr 8)  -band 255
    $d = $n -band 255
    return "$a.$b.$c.$d"
}

function MaskFromIpClassful([string]$ip) {
    $a = [int]($ip.Split('.')[0])
    if ($a -ge 1 -and $a -le 126) { return "255.0.0.0" }
    if ($a -ge 128 -and $a -le 191) { return "255.255.0.0" }
    if ($a -ge 192 -and $a -le 223) { return "255.255.255.0" }
    return "255.255.255.0"
}

function MaskToPrefix([string]$mask) {
    $bits = 0
    foreach ($o in $mask.Split('.')) {
        switch ([int]$o) {
            255 { $bits += 8 }
            254 { $bits += 7 }
            252 { $bits += 6 }
            248 { $bits += 5 }
            240 { $bits += 4 }
            224 { $bits += 3 }
            192 { $bits += 2 }
            128 { $bits += 1 }
            0   { $bits += 0 }
            default { return 24 }
        }
    }
    return $bits
}

function NetworkOf([string]$ip, [string]$mask) {
    $ipi = IpToInt $ip
    $mi  = IpToInt $mask
    return ([uint32]($ipi -band $mi))
}

function Same-Subnet([string]$ip1, [string]$ip2, [string]$mask) {
    return (NetworkOf $ip1 $mask) -eq (NetworkOf $ip2 $mask)
}

function Calc-SubnetBase([string]$ip, [string]$mask) {
    return (IntToIp (NetworkOf $ip $mask))
}

function Pick-Interface {
    $adapters = Get-NetAdapter | Where-Object { $_.Status -ne "Disabled" } | Sort-Object -Property Name
    if (-not $adapters) { throw "No se encontraron interfaces de red." }

    Write-Host "`n-- Interfaces detectadas --"
    for ($i=0; $i -lt $adapters.Count; $i++) {
        $a = $adapters[$i]
        Write-Host ("{0}) {1}  (Status: {2}, Mac: {3})" -f ($i+1), $a.Name, $a.Status, $a.MacAddress)
    }

    while ($true) {
        $n = Read-Host "Selecciona interfaz (1-$($adapters.Count))"
        if ($n -match '^\d+$') {
            $idx = [int]$n - 1
            if ($idx -ge 0 -and $idx -lt $adapters.Count) {
                return $adapters[$idx].Name
            }
        }
        Write-Host "Opcion invalida."
    }
}

function Save-State($obj) {
    $json = $obj | ConvertTo-Json -Depth 6
    $dir = Split-Path $StateFile -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $json | Set-Content -Path $StateFile -Encoding UTF8
}

function Load-State {
    if (Test-Path $StateFile) {
        try { return (Get-Content $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}


function Verify-Installation {
    if (Is-DhcpInstalled) { Write-Host "DHCP esta instalado." }
    else { Write-Host "DHCP NO esta instalado." }
}

function Configure-ScopeInteractive {
    if (-not (Is-DhcpInstalled)) {
        Write-Host "DHCP NO esta instalado. Instala primero."
        return $false
    }

    Import-Module DhcpServer -ErrorAction Stop

    Write-Host ""
    $scopeName = Read-Host "Scope (nombre descriptivo)"
    if ([string]::IsNullOrWhiteSpace($scopeName)) { $scopeName = "Scope-1" }

    $iface = Pick-Interface

    $startIp = Read-IPv4 "Rango inicial (esta IP se queda fija en el servidor)"
    $endIp   = Read-IPv4 "Rango final"

    $mask   = MaskFromIpClassful $startIp
    $prefix = MaskToPrefix $mask

    if (-not (Same-Subnet $startIp $endIp $mask)) {
        Write-Host "Inicio y fin no estan en el mismo segmento (mask $mask)."
        return $false
    }

    if (([uint32](IpToInt $startIp)) -ge ([uint32](IpToInt $endIp))) {
        Write-Host "Rango inicial debe ser menor que rango final."
        return $false
    }


    $leaseS = Read-Int "Lease (segundos)"
    # Min 60s, Max 31536000s (365 dias). Default 86400s (24h)
    if ($leaseS -lt 60 -or $leaseS -gt 31536000) { $leaseS = 86400 }
    $leaseTs = New-TimeSpan -Seconds $leaseS

    $gw   = Read-IPv4Optional "Gateway/Router"
    if ($gw -and -not (Same-Subnet $startIp $gw $mask)) {
        Write-Host "Gateway no esta en el mismo segmento. Se omitira."
        $gw = ""
    }

    $dns1 = Read-IPv4Optional "DNS primario"
    $dns2 = Read-IPv4Optional "DNS secundario"
    if ($dns1 -and -not (Same-Subnet $startIp $dns1 $mask)) {
        Write-Host "DNS primario no esta en el mismo segmento. Se omitira."
        $dns1 = ""
    }
    if ($dns2 -and -not (Same-Subnet $startIp $dns2 $mask)) {
        Write-Host "DNS secundario no esta en el mismo segmento. Se omitira."
        $dns2 = ""
    }

    $serverIp = $startIp
    $poolStartInt = [uint32]((IpToInt $startIp) + 1)
    if ($poolStartInt -gt [uint32](IpToInt $endIp)) {
        Write-Host "No hay IPs para asignar: inicio+1 es mayor que fin."
        return $false
    }
    $poolStartIp = IntToIp $poolStartInt

    $subnetBase = Calc-SubnetBase $startIp $mask
    $scopeId    = $subnetBase


    try {
        $existing = Get-NetIPAddress -InterfaceAlias $iface -AddressFamily IPv4 -ErrorAction SilentlyContinue
        foreach ($e in $existing) {
            if ($e.PrefixOrigin -ne "WellKnown") {
                Remove-NetIPAddress -InterfaceAlias $iface -IPAddress $e.IPAddress -Confirm:$false -ErrorAction SilentlyContinue
            }
        }

        New-NetIPAddress -InterfaceAlias $iface -IPAddress $serverIp -PrefixLength $prefix -ErrorAction Stop | Out-Null

        if ($gw) {
            New-NetRoute -InterfaceAlias $iface -DestinationPrefix "0.0.0.0/0" -NextHop $gw -ErrorAction SilentlyContinue | Out-Null
        }

        $dnsList = @()
        if ($dns1) { $dnsList += $dns1 }
        if ($dns2) { $dnsList += $dns2 }
        if ($dnsList.Count -gt 0) {
            Set-DnsClientServerAddress -InterfaceAlias $iface -ServerAddresses $dnsList -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Host "No se pudo aplicar IP estatica en la interfaz: $($_.Exception.Message)"
        return $false
    }

    try {
        $existingScope = Get-DhcpServerv4Scope -ErrorAction SilentlyContinue | Where-Object { $_.ScopeId.IPAddressToString -eq $scopeId }
        if ($existingScope) {
            Remove-DhcpServerv4Scope -ScopeId $existingScope.ScopeId -Force -ErrorAction SilentlyContinue
        }

        Add-DhcpServerv4Scope -Name $scopeName -StartRange $poolStartIp -EndRange $endIp -SubnetMask $mask -State Active | Out-Null
        Set-DhcpServerv4Scope -ScopeId $scopeId -LeaseDuration $leaseTs | Out-Null

        if ($gw) {
            Set-DhcpServerv4OptionValue -ScopeId $scopeId -Router $gw | Out-Null
        }

        $dnsOpt = @()
        if ($dns1) { $dnsOpt += $dns1 }
        if ($dns2) { $dnsOpt += $dns2 }
        if ($dnsOpt.Count -gt 0) {
            Set-DhcpServerv4OptionValue -ScopeId $scopeId -DnsServer $dnsOpt | Out-Null
        }

        Set-Service $DhcpServiceName -StartupType Automatic -ErrorAction SilentlyContinue
        Restart-Service $DhcpServiceName -ErrorAction SilentlyContinue

        Save-State ([pscustomobject]@{
            SCOPE      = $scopeName
            IFACE      = $iface
            SERVER_IP  = $serverIp
            MASK       = $mask
            PREFIX     = $prefix
            SUBNET     = $subnetBase
            POOL_START = $poolStartIp
            POOL_END   = $endIp
            LEASE_S    = $leaseS
            GW         = $gw
            DNS1       = $dns1
            DNS2       = $dns2
        })

        Write-Host "Configuracion aplicada."
        return $true
    } catch {
        Write-Host "No se pudo aplicar configuracion DHCP: $($_.Exception.Message)"
        return $false
    }
}

function Monitor {
    Write-Host "Servicio:"
    $svc = Get-Service $DhcpServiceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq "Running") { Write-Host "Estado: ACTIVO" }
    else { Write-Host "Estado: INACTIVO" }

    Write-Host ""
    $st = Load-State
    if ($st) {
        Write-Host ("Scope: {0}" -f $st.SCOPE)
        Write-Host ("Interfaz: {0}" -f $st.IFACE)
        Write-Host ("IP servidor: {0}/{1}" -f $st.SERVER_IP, $st.PREFIX)
        Write-Host ("Mascara: {0}" -f $st.MASK)
        Write-Host ("Subred: {0}" -f $st.SUBNET)
        Write-Host ("Rango DHCP: {0} - {1}" -f $st.POOL_START, $st.POOL_END)
        Write-Host ("Lease segundos: {0}" -f $st.LEASE_S)
        Write-Host ("Gateway: {0}" -f $st.GW)
        Write-Host ("DNS1: {0}" -f $st.DNS1)
        Write-Host ("DNS2: {0}" -f $st.DNS2)
    } else {
        Write-Host "No hay configuracion guardada aun."
    }

    Write-Host ""
    Write-Host "Leases (ultimas 20):"
    if ($st) {
        try {
            Import-Module DhcpServer -ErrorAction Stop
            $leases = Get-DhcpServerv4Lease -ScopeId $st.SUBNET -ErrorAction SilentlyContinue |
                      Sort-Object -Property LeaseExpiryTime |
                      Select-Object -Last 20

            if ($leases) {
                $leases | ForEach-Object {
                    $hn = $_.HostName
                    if ([string]::IsNullOrWhiteSpace($hn)) { $hn = "-" }
                    "{0}  {1}  {2}" -f $_.IPAddress, $_.AddressState, $hn
                } | Write-Host
            } else {
                Write-Host "No hay leases aun."
            }
        } catch {
            Write-Host "No se pudo leer leases: $($_.Exception.Message)"
        }
    } else {
        Write-Host "No hay scope para consultar leases."
    }
}

function Restart-ServiceDhcp {
    Restart-Service $DhcpServiceName -ErrorAction SilentlyContinue
    $svc = Get-Service $DhcpServiceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq "Running") { Write-Host "Reiniciado: OK" }
    else { Write-Host "Reiniciado: ERROR" }
}

function Install-MenuFlow {
    if (Is-DhcpInstalled) {
        Write-Host "DHCP ya esta instalado."
        Write-Host "1) Reinstalar"
        Write-Host "2) Desinstalar"
        Write-Host "3) Volver"
        $a = Read-Host "> "
        switch ($a) {
            "1" {
                Uninstall-DhcpSilent
                Install-DhcpSilent
            }
            "2" {
                Uninstall-DhcpSilent
                Write-Host "Desinstalado."
                return
            }
            default { return }
        }
    } else {
        Install-DhcpSilent
    }

    if (-not (Configure-ScopeInteractive)) {
        Write-Host "No se pudo aplicar configuracion."
    }
}

# ===================== Menu =====================
try {
    Assert-Admin
} catch {
    Write-Host $_.Exception.Message
    exit 1
}

while ($true) {
    Write-Host ""
    Write-Host "1) Verificar instalacion"
    Write-Host "2) Instalar DHCP"
    Write-Host "3) Monitor"
    Write-Host "4) Restart"
    Write-Host "5) Salir"
    $op = Read-Host "> "

    switch ($op) {
        "1" { Verify-Installation; Pause-Enter }
        "2" { Install-MenuFlow; Pause-Enter }
        "3" { Monitor; Pause-Enter }
        "4" { Restart-ServiceDhcp; Pause-Enter }
        "5" { exit 0 }
        default { Write-Host "Opcion invalida" }
    }
}
```
