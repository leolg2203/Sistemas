#!/bin/bash
# ─────────────────────────────────────────────
# Script de Gestion DHCP - isc-dhcp-server
# Ubuntu 24.04 LTS
# ─────────────────────────────────────────────

DHCP_CONF="/etc/dhcp/dhcpd.conf"
DHCP_DEFAULT="/etc/default/isc-dhcp-server"
DHCP_SVC="isc-dhcp-server"

# ─────────────────────────────────────────────
# COLORES
# ─────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # Sin color

# ─────────────────────────────────────────────
# FUNCIONES AUXILIARES
# ─────────────────────────────────────────────

pausa() {
    echo ""
    read -rp "ENTER para continuar..." _
}

validar_ip() {
    local ip="$1"
    local regex='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    if [[ ! "$ip" =~ $regex ]]; then return 1; fi
    IFS='.' read -r a b c d <<< "$ip"
    for oct in $a $b $c $d; do
        if (( oct < 0 || oct > 255 )); then return 1; fi
    done
    # Bloquea 0.x, 127.x, 224+
    if (( a == 0 || a == 127 || a >= 224 )); then return 1; fi
    return 0
}

leer_ip() {
    local label="$1"
    local ip=""
    while true; do
        read -rp "$label: " ip
        ip=$(echo "$ip" | xargs)
        if validar_ip "$ip"; then
            echo "$ip"
            return
        fi
        echo -e "${RED}IP invalida. Intenta de nuevo.${NC}" >&2
    done
}

leer_ip_opcional() {
    local label="$1"
    local ip=""
    while true; do
        read -rp "$label: " ip
        ip=$(echo "$ip" | xargs)
        if [[ -z "$ip" ]]; then
            echo ""
            return
        fi
        if validar_ip "$ip"; then
            echo "$ip"
            return
        fi
        echo -e "${YELLOW}IP invalida. Intenta de nuevo o presiona ENTER para omitir.${NC}" >&2
    done
}

leer_entero() {
    local label="$1" min="$2" max="$3" val=""
    while true; do
        read -rp "$label: " val
        val=$(echo "$val" | xargs)
        if [[ "$val" =~ ^[0-9]+$ ]] && (( val >= min && val <= max )); then
            echo "$val"
            return
        fi
        echo -e "${RED}Valor invalido. Ingresa un numero entre $min y $max.${NC}" >&2
    done
}

# Calcula mascara y clase automaticamente
calcular_mascara() {
    local ip="$1"
    local primer_octeto
    primer_octeto=$(echo "$ip" | cut -d'.' -f1)
    if (( primer_octeto >= 1 && primer_octeto <= 126 )); then
        echo "255.0.0.0|8|A"
    elif (( primer_octeto >= 128 && primer_octeto <= 191 )); then
        echo "255.255.0.0|16|B"
    else
        echo "255.255.255.0|24|C"
    fi
}

# Calcula la direccion de red (ScopeId) aplicando la mascara
calcular_network() {
    local ip="$1" mask="$2"
    IFS='.' read -r i1 i2 i3 i4 <<< "$ip"
    IFS='.' read -r m1 m2 m3 m4 <<< "$mask"
    echo "$(( i1 & m1 )).$(( i2 & m2 )).$(( i3 & m3 )).$(( i4 & m4 ))"
}

# Incrementa el ultimo octeto en 1
inc_ip() {
    local ip="$1"
    IFS='.' read -r a b c d <<< "$ip"
    echo "$a.$b.$c.$(( d + 1 ))"
}

es_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}Este script debe ejecutarse como root (sudo).${NC}"
        exit 1
    fi
}

# ─────────────────────────────────────────────
# MENU PRINCIPAL
# ─────────────────────────────────────────────

menu_principal() {
    clear
    echo "========================================="
    echo "           ADMINISTRACION DHCP"
    echo "========================================="
    echo " 1. Verificar instalacion"
    echo " 2. Instalar DHCP"
    echo " 3. Configurar ambito (Scope)"
    echo " 4. Gestionar ambitos existentes"
    echo " 5. Monitoreo de clientes"
    echo " 6. Desinstalar DHCP"
    echo " 7. Salir"
    echo "========================================="
}

# ─────────────────────────────────────────────
# OPCION 1 - VERIFICAR
# ─────────────────────────────────────────────

verificar_dhcp() {
    echo ""
    if dpkg -l | grep -q "^ii.*isc-dhcp-server"; then
        echo -e "Estado  : ${GREEN}Instalado${NC}"
        local estado
        estado=$(systemctl is-active $DHCP_SVC 2>/dev/null)
        echo "Servicio: $estado"
    else
        echo -e "Estado  : ${RED}NO instalado${NC}"
    fi
}

# ─────────────────────────────────────────────
# OPCION 2 - INSTALAR
# ─────────────────────────────────────────────

instalar_dhcp() {
    echo ""
    echo "Instalando isc-dhcp-server..."
    apt-get update -qq
    apt-get install -y isc-dhcp-server
    systemctl enable $DHCP_SVC
    echo -e "${GREEN}DHCP instalado correctamente.${NC}"
}

# ─────────────────────────────────────────────
# OPCION 3 - CONFIGURAR SCOPE
# ─────────────────────────────────────────────

configurar_scope() {
    echo ""

    # Listar interfaces activas
    mapfile -t IFACES < <(ip -o link show up | awk -F': ' '{print $2}' | grep -v lo)
    if [[ ${#IFACES[@]} -eq 0 ]]; then
        echo -e "${RED}No hay interfaces de red activas.${NC}"
        return
    fi
    
    echo "Interfaces disponibles:"
    for i in "${!IFACES[@]}"; do
        echo "  $((i+1)). ${IFACES[i]}"
    done
    
    local idx
    idx=$(leer_entero "Selecciona interfaz (numero)" 1 ${#IFACES[@]})
    local IFACE="${IFACES[$((idx-1))]}"
    
    # Nombre del scope
    read -rp "Nombre del ambito (ej: Red_Oficina): " NOMBRE_SCOPE
    NOMBRE_SCOPE=$(echo "$NOMBRE_SCOPE" | xargs)
    [[ -z "$NOMBRE_SCOPE" ]] && NOMBRE_SCOPE="DHCP_Scope"
    
    # IP Servidor
    local IP_SRV
    IP_SRV=$(leer_ip "IP Servidor (inicio de rango)")
    
    # Calcular mascara automaticamente
    local info_mask
    info_mask=$(calcular_mascara "$IP_SRV")
    local MASK PREFIJO CLASE
    IFS='|' read -r MASK PREFIJO CLASE <<< "$info_mask"
    
    echo -e "Clase ${CLASE} detectada -> Mascara: ${CYAN}${MASK}${NC} (/${PREFIJO})"
    read -rp "¿Usar esta mascara? (s/n): " confirmar
    confirmar=$(echo "$confirmar" | xargs | tr '[:upper:]' '[:lower:]')
    if [[ "$confirmar" != "s" ]]; then
        while true; do
            read -rp "Ingresa mascara manualmente: " MASK
            MASK=$(echo "$MASK" | xargs)
            if validar_ip "$MASK"; then break; fi
            echo -e "${RED}Mascara invalida.${NC}"
        done
        # Calcular prefijo manualmente
        PREFIJO=0
        IFS='.' read -r m1 m2 m3 m4 <<< "$MASK"
        for oct in $m1 $m2 $m3 $m4; do
            bits=$(python3 -c "print(bin($oct).count('1'))")
            (( PREFIJO += bits ))
        done
    fi

    # IP Final
    local IP_FIN
    IP_FIN=$(leer_ip "IP Final del rango")

    # Opcionales
    local GW DNS1 DNS2
    GW=$(leer_ip_opcional "Puerta de Enlace (ENTER para omitir)")
    DNS1=$(leer_ip_opcional "DNS 1            (ENTER para omitir)")
    DNS2=$(leer_ip_opcional "DNS 2            (ENTER para omitir)")

    local TIEMPO
    TIEMPO=$(leer_entero "Segundos de concesion (ej: 86400)" 60 604800)

    # Calcular red y pool
    local NETWORK IP_START
    NETWORK=$(calcular_network "$IP_SRV" "$MASK")
    IP_START=$(inc_ip "$IP_SRV")

    # Asignar IP estatica al servidor en la interfaz elegida
    ip addr flush dev "$IFACE" 2>/dev/null
    ip addr add "${IP_SRV}/${PREFIJO}" dev "$IFACE"
    ip link set "$IFACE" up

    if [[ -n "$GW" ]]; then
        ip route del default 2>/dev/null
        ip route add default via "$GW"
    fi

    # Construir linea DNS
    local dns_line=""
    if [[ -n "$DNS1" && -n "$DNS2" ]]; then
        dns_line="$DNS1, $DNS2"
    elif [[ -n "$DNS1" ]]; then
        dns_line="$DNS1"
    fi

    # ─────────────────────────────────────────
    # CORRECCIÓN: Escribir config DHCP con todas
    # las opciones DENTRO del bloque subnet {}
    # ─────────────────────────────────────────
    {
        echo "# Generado por menu_dhcp.sh"
        echo "# Ambito: $NOMBRE_SCOPE"
        echo ""
        echo "default-lease-time $TIEMPO;"
        echo "max-lease-time $TIEMPO;"
        echo "authoritative;"
        echo ""
        echo "subnet $NETWORK netmask $MASK {"
        echo "    range $IP_START $IP_FIN;"
        [[ -n "$GW" ]]       && echo "    option routers $GW;"
        [[ -n "$dns_line" ]] && echo "    option domain-name-servers $dns_line;"
        echo "}"
    } > "$DHCP_CONF"

    # Configurar interfaz en isc-dhcp-server
    if [[ -f "$DHCP_DEFAULT" ]]; then
        sed -i "s/^INTERFACESv4=.*/INTERFACESv4=\"$IFACE\"/" "$DHCP_DEFAULT"
        # Si no existe la linea, agregarla
        grep -q "^INTERFACESv4=" "$DHCP_DEFAULT" || echo "INTERFACESv4=\"$IFACE\"" >> "$DHCP_DEFAULT"
    fi

    systemctl restart $DHCP_SVC
    local estado
    estado=$(systemctl is-active $DHCP_SVC)

    echo ""
    echo "========================================="
    echo -e " ${GREEN}Scope configurado exitosamente${NC}"
    echo "-----------------------------------------"
    echo " Nombre   : $NOMBRE_SCOPE"
    echo " Red      : $NETWORK"
    echo " IP Srv   : $IP_SRV"
    echo " Pool     : $IP_START - $IP_FIN"
    echo " Mascara  : $MASK (/$PREFIJO)"
    echo " Lease    : $TIEMPO segundos"
    [[ -n "$GW" ]]   && echo " Gateway  : $GW"
    [[ -n "$DNS1" ]] && echo " DNS1     : $DNS1"
    [[ -n "$DNS2" ]] && echo " DNS2     : $DNS2"
    echo " Servicio : $estado"
    echo "========================================="
}

# ─────────────────────────────────────────────
# OPCION 4 - GESTIONAR SCOPES EXISTENTES
# ─────────────────────────────────────────────

gestionar_scopes() {
    echo ""
    if [[ ! -f "$DHCP_CONF" ]]; then
        echo "No existe archivo de configuracion DHCP."
        return
    fi

    # Extraer subnets del archivo de configuracion
    mapfile -t SUBNETS < <(grep -oP 'subnet \K[\d.]+' "$DHCP_CONF")

    if [[ ${#SUBNETS[@]} -eq 0 ]]; then
        echo "No hay ambitos configurados en este servidor."
        return
    fi

    echo "========================================="
    echo " AMBITOS EXISTENTES"
    echo "========================================="
    for i in "${!SUBNETS[@]}"; do
        local net="${SUBNETS[$i]}"
        local mask range_start range_end
        mask=$(awk "/subnet $net netmask/{print \$4}" "$DHCP_CONF" | tr -d '{')
        range_start=$(awk "/subnet $net/,/\}/" "$DHCP_CONF" | grep 'range' | awk '{print $2}')
        range_end=$(awk "/subnet $net/,/\}/" "$DHCP_CONF" | grep 'range' | awk '{print $3}' | tr -d ';')
        echo " $((i+1)). Red: $net  Mascara: $mask  Rango: $range_start - $range_end"
    done

    echo "-----------------------------------------"
    echo " E. Eliminar un ambito"
    echo " T. Eliminar TODOS los ambitos"
    echo " V. Volver al menu principal"
    echo "========================================="

    read -rp "Opcion: " sub
    sub=$(echo "$sub" | tr '[:lower:]' '[:upper:]' | xargs)

    case "$sub" in
        E)
            local idx
            idx=$(leer_entero "Numero de ambito a eliminar" 1 ${#SUBNETS[@]})
            local net="${SUBNETS[$((idx-1))]}"
            read -rp "¿Eliminar ambito $net? (s/n): " conf
            conf=$(echo "$conf" | tr '[:upper:]' '[:lower:]' | xargs)
            if [[ "$conf" == "s" ]]; then
                # Eliminar bloque subnet del archivo
                python3 - "$DHCP_CONF" "$net" <<'PYEOF'
import sys, re
conf_file, target_net = sys.argv[1], sys.argv[2]
with open(conf_file, 'r') as f:
    content = f.read()
# Elimina el bloque subnet completo
pattern = rf'subnet\s+{re.escape(target_net)}\s+netmask[^{{}}]*\{{[^}}]*\}}'
new_content = re.sub(pattern, '', content, flags=re.DOTALL)
with open(conf_file, 'w') as f:
    f.write(new_content)
PYEOF
                systemctl restart $DHCP_SVC
                echo -e "${GREEN}Ambito $net eliminado.${NC}"
            else
                echo "Operacion cancelada."
            fi
            ;;
        T)
            read -rp "¿Eliminar TODOS los ambitos? (s/n): " conf
            conf=$(echo "$conf" | tr '[:upper:]' '[:lower:]' | xargs)
            if [[ "$conf" == "s" ]]; then
                # Dejar solo el encabezado sin bloques subnet
                python3 - "$DHCP_CONF" <<'PYEOF'
import sys, re
conf_file = sys.argv[1]
with open(conf_file, 'r') as f:
    content = f.read()
new_content = re.sub(r'subnet\s+[\d.]+\s+netmask[^{{}}]*\{{[^}}]*\}}', '', content, flags=re.DOTALL)
with open(conf_file, 'w') as f:
    f.write(new_content)
PYEOF
                systemctl restart $DHCP_SVC
                echo -e "${GREEN}Todos los ambitos eliminados.${NC}"
            else
                echo "Operacion cancelada."
            fi
            ;;
        V)
            return
            ;;
        *)
            echo -e "${YELLOW}Opcion no valida.${NC}"
            ;;
    esac
}

# ─────────────────────────────────────────────
# OPCION 5 - MONITOREO
# ─────────────────────────────────────────────

monitoreo_clientes() {
    echo ""
    local leases_file="/var/lib/dhcp/dhcpd.leases"

    if [[ ! -f "$leases_file" ]]; then
        echo "No se encontro archivo de leases."
        return
    fi

    echo "========================================="
    echo " CONCESIONES ACTIVAS"
    echo "========================================="

    # Parsear leases activos
    python3 - "$leases_file" <<'PYEOF'
import sys, re
from datetime import datetime

with open(sys.argv[1]) as f:
    content = f.read()

leases = {}
blocks = re.findall(r'lease ([\d.]+) \{(.+?)\}', content, re.DOTALL)

for ip, block in blocks:
    ends_match     = re.search(r'ends \d+ (.+?);', block)
    host_match     = re.search(r'client-hostname "(.+?)";', block)
    mac_match      = re.search(r'hardware ethernet (.+?);', block)
    binding_match  = re.search(r'binding state (\w+);', block)

    if binding_match and binding_match.group(1) == 'active':
        ends_str     = ends_match.group(1) if ends_match else 'N/A'
        host         = host_match.group(1) if host_match else '(sin nombre)'
        mac          = mac_match.group(1) if mac_match else 'N/A'
        leases[ip] = {'host': host, 'mac': mac, 'expires': ends_str}

if not leases:
    print(" (Sin concesiones activas)")
else:
    print(f"{'IP':<18} {'Hostname':<25} {'MAC':<20} {'Expira (UTC)':<20}")
    print(f"{'-'*18} {'-'*25} {'-'*20} {'-'*20}")
    for ip, d in sorted(leases.items()):
        print(f"{ip:<18} {d['host']:<25} {d['mac']:<20} {d['expires']:<20}")
PYEOF

    echo ""
    echo "Estado del servicio: $(systemctl is-active $DHCP_SVC)"
    echo "========================================="
}

# ─────────────────────────────────────────────
# OPCION 6 - DESINSTALAR
# ─────────────────────────────────────────────

desinstalar_dhcp() {
    echo ""
    read -rp "¿Desinstalar DHCP? Esto eliminara toda la configuracion. (s/n): " conf
    conf=$(echo "$conf" | tr '[:upper:]' '[:lower:]' | xargs)
    if [[ "$conf" != "s" ]]; then echo "Operacion cancelada."; return; fi

    systemctl stop $DHCP_SVC 2>/dev/null
    apt-get remove --purge -y isc-dhcp-server
    apt-get autoremove -y
    rm -f "$DHCP_CONF"
    echo -e "${GREEN}DHCP desinstalado correctamente.${NC}"
}

# ─────────────────────────────────────────────
# PUNTO DE ENTRADA
# ─────────────────────────────────────────────

main() {
    es_root

    while true; do
        menu_principal
        read -rp "Opcion: " OPC
        OPC=$(echo "$OPC" | xargs)

        case "$OPC" in
            1) verificar_dhcp   ; pausa ;;
            2) instalar_dhcp    ; pausa ;;
            3) configurar_scope ; pausa ;;
            4) gestionar_scopes ; pausa ;;
            5) monitoreo_clientes; pausa ;;
            6) desinstalar_dhcp ; pausa ;;
            7) echo "Saliendo..."; exit 0 ;;
            *) echo -e "${YELLOW}Opcion no valida.${NC}"; pausa ;;
        esac
    done
}

# Ejecutar programa
main
