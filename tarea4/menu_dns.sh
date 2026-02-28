#!/bin/bash
# ─────────────────────────────────────────────
# Script de Gestion DNS - BIND9
# Ubuntu 24.04 LTS
# ─────────────────────────────────────────────

BIND_CONF="/etc/bind/named.conf.local"
BIND_OPTIONS="/etc/bind/named.conf.options"
ZONES_DIR="/etc/bind"
DNS_SVC="bind9"

# ─────────────────────────────────────────────
# COLORES
# ─────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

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
    if [[ ! $ip =~ $regex ]]; then return 1; fi
    IFS='.' read -r a b c d <<< "$ip"
    for oct in $a $b $c $d; do
        if (( oct < 0 || oct > 255 )); then return 1; fi
    done
    return 0
}

leer_ip_opcional() {
    local label="$1"
    local ip=""
    while true; do
        read -rp "$label: " ip
        ip=$(echo "$ip" | xargs)
        if [[ -z "$ip" ]]; then echo ""; return; fi
        if validar_ip "$ip"; then echo "$ip"; return; fi
        echo -e "${YELLOW}IP invalida. Intenta de nuevo o presiona ENTER para omitir.${NC}" >&2
    done
}

leer_ip() {
    local label="$1"
    local ip=""
    while true; do
        read -rp "$label: " ip
        ip=$(echo "$ip" | xargs)
        if validar_ip "$ip"; then echo "$ip"; return; fi
        echo -e "${RED}IP invalida. Intenta de nuevo.${NC}" >&2
    done
}

es_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}Este script debe ejecutarse como root (sudo).${NC}"
        exit 1
    fi
}

zona_existe() {
    local dom="$1"
    grep -q "zone \"$dom\"" "$BIND_CONF" 2>/dev/null
}

# ─────────────────────────────────────────────
# MENUS
# ─────────────────────────────────────────────

menu_principal() {
    clear
    echo "========================================="
    echo "          ADMINISTRACION DNS"
    echo "========================================="
    echo " 1. Verificar instalacion"
    echo " 2. Instalar DNS"
    echo " 3. Configurar DNS (Forwarder)"
    echo " 4. ABC Dominios"
    echo " 5. Salir"
    echo "========================================="
}

menu_abc() {
    echo ""
    echo "========================================="
    echo "           ABC DOMINIOS"
    echo "========================================="
    echo " 1. Listar dominios"
    echo " 2. Agregar dominio"
    echo " 3. Eliminar dominio"
    echo " 4. Consultar dominio"
    echo " 5. Volver al menu principal"
    echo "========================================="
}

gestionar_abc() {
    while true; do
        menu_abc
        read -rp "Opcion: " sub
        sub=$(echo "$sub" | xargs)
        case "$sub" in
            1) listar_dominios  ; pausa ;;
            2) agregar_dominio  ; pausa ;;
            3) borrar_dominio   ; pausa ;;
            4) consultar_dns    ; pausa ;;
            5) break ;;
            *) echo -e "${YELLOW}Opcion no valida.${NC}"; pausa ;;
        esac
    done
}

# ─────────────────────────────────────────────
# OPCION 1 - VERIFICAR
# ─────────────────────────────────────────────

verificar_dns() {
    echo ""
    if dpkg -l | grep -q "^ii.*bind9 "; then
        echo -e "Estado  : ${GREEN}Instalado${NC}"
        local estado
        estado=$(systemctl is-active $DNS_SVC 2>/dev/null)
        echo "Servicio: $estado"
        # Mostrar forwarders — extraer solo IPs dentro del bloque forwarders {}
        if [[ -f "$BIND_OPTIONS" ]]; then
            local fwds
            fwds=$(awk '/forwarders\s*\{/,/\}/' "$BIND_OPTIONS" \
                   | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}')
            if [[ -n "$fwds" ]]; then
                echo "Forwarders configurados:"
                echo "$fwds" | while read -r f; do echo "  - $f"; done
            else
                echo "Forwarders: (ninguno configurado)"
            fi
        fi
    else
        echo -e "Estado  : ${RED}NO instalado${NC}"
    fi

    # Si el servicio falla, mostrar diagnóstico detallado
    if [[ $(systemctl is-active $DNS_SVC 2>/dev/null) == "failed" ]]; then
        echo -e "\n${RED}--- DIAGNOSTICO DE ERROR ---${NC}"
        echo "Verificando sintaxis de archivos..."
        named-checkconf -z 2>&1
        echo -e "\nUltimas lineas del log (journalctl):"
        journalctl -u $DNS_SVC -n 10 --no-pager
    fi
}

# ─────────────────────────────────────────────
# OPCION 2 - INSTALAR
# ─────────────────────────────────────────────

instalar_dns() {
    echo ""
    echo "Instalando bind9..."
    apt-get update -qq
    apt-get install -y bind9 bind9utils bind9-doc dnsutils
    systemctl enable $DNS_SVC
    systemctl start  $DNS_SVC
    echo -e "${GREEN}DNS (bind9) instalado correctamente.${NC}"
}

# ─────────────────────────────────────────────
# OPCION 3 - CONFIGURAR FORWARDER
# ─────────────────────────────────────────────

configurar_dns() {
    echo ""
    local forward
    forward=$(leer_ip_opcional "IP Forwarder (ej: 8.8.8.8, ENTER para omitir)")
    if [[ -z "$forward" ]]; then
        echo "Configuracion de forwarder omitida."
        return
    fi

    # Reescribir named.conf.options completo con sintaxis valida para bind9/Ubuntu 24.04
    # Es mas seguro que intentar modificar el archivo existente con regex
    cat > "$BIND_OPTIONS" << OPTEOF
options {
	directory "/var/cache/bind";

	forwarders {
		$forward;
	};
	forward only;

	dnssec-validation no;
	auth-nxdomain no;
	listen-on-v6 { any; };
	allow-query { any; };
	recursion yes;
};
OPTEOF

    # Verificar sintaxis del archivo completo de named
    local check
    check=$(named-checkconf 2>&1)
    if [[ -z "$check" ]]; then
        systemctl restart $DNS_SVC
        sleep 1
        local svc
        svc=$(systemctl is-active $DNS_SVC)
        echo -e "${GREEN}Forwarder configurado: $forward${NC}"
        echo "Servicio DNS: $svc"
    else
        echo -e "${RED}ERROR de sintaxis en la configuracion:${NC}"
        echo "$check"
        echo "Revisa manualmente: $BIND_OPTIONS"
    fi
}
# ─────────────────────────────────────────────
# ABC - 1. LISTAR DOMINIOS
# ─────────────────────────────────────────────

listar_dominios() {
    echo ""
    echo "========================================="
    echo " DOMINIOS CONFIGURADOS"
    echo "========================================="

    if [[ ! -f "$BIND_CONF" ]]; then
        echo " (No hay dominios configurados)"
        return
    fi

    local zonas
    mapfile -t zonas < <(grep -oP 'zone "\K[^"]+' "$BIND_CONF")

    if [[ ${#zonas[@]} -eq 0 ]]; then
        echo " (No hay dominios configurados)"
    else
        printf "  %-35s %s\n" "ZONA" "TIPO"
        printf "  %-35s %s\n" "----" "----"
        for z in "${zonas[@]}"; do
            local tipo
            tipo=$(awk "/zone \"$z\"/,/\}/" "$BIND_CONF" | grep -oP 'type \K\w+')
            printf "  %-35s %s\n" "$z" "$tipo"
        done
    fi
    echo "========================================="
}

# ─────────────────────────────────────────────
# ABC - 2. AGREGAR DOMINIO
# ─────────────────────────────────────────────

agregar_dominio() {
    echo ""

    read -rp "Nombre del dominio (ej: midominio.local): " dom
    dom=$(echo "$dom" | xargs)
    if [[ -z "$dom" ]]; then
        echo -e "${RED}Nombre de dominio invalido.${NC}"
        return
    fi

    if zona_existe "$dom"; then
        echo -e "${YELLOW}El dominio '$dom' ya existe.${NC}"
        read -rp "¿Deseas sobreescribir los registros? (s/n): " sobrescribir
        sobrescribir=$(echo "$sobrescribir" | tr '[:upper:]' '[:lower:]' | xargs)
        if [[ "$sobrescribir" != "s" ]]; then return; fi
    fi

    echo ""
    echo "¿Como deseas asignar la IP al dominio?"
    echo " 1. Ingresar IP manualmente"
    echo " 2. Detectar automaticamente desde interfaz de red"
    read -rp "Opcion: " modo_ip
    modo_ip=$(echo "$modo_ip" | xargs)

    local ip=""

    if [[ "$modo_ip" == "1" ]]; then
        ip=$(leer_ip "Ingresa la IP para el dominio")

    elif [[ "$modo_ip" == "2" ]]; then
        mapfile -t adapters < <(ip -o link show up | awk -F': ' '{print $2}' | grep -v lo)
        if [[ ${#adapters[@]} -eq 0 ]]; then
            echo -e "${RED}No se encontraron interfaces activas.${NC}"
            return
        fi
        echo ""
        echo "Interfaces disponibles:"
        for i in "${!adapters[@]}"; do
            echo "  $((i+1)). ${adapters[$i]}"
        done
        local idx
        while true; do
            read -rp "Selecciona una interfaz (numero): " idx
            idx=$(echo "$idx" | xargs)
            if [[ "$idx" =~ ^[0-9]+$ ]] && (( idx >= 1 && idx <= ${#adapters[@]} )); then break; fi
            echo -e "${RED}Opcion invalida.${NC}"
        done
        local iface="${adapters[$((idx-1))]}"
        ip=$(ip -4 addr show "$iface" | grep -oP '(?<=inet\s)[\d.]+' | grep -v '169\.' | head -1)
        if [[ -z "$ip" ]]; then
            echo -e "${RED}No se pudo obtener IP de la interfaz seleccionada.${NC}"
            return
        fi
        echo -e "IP detectada: ${CYAN}$ip${NC}"
    else
        echo -e "${RED}Opcion invalida.${NC}"
        return
    fi

    read -rp "¿Agregar registro www?  (s/n): " add_www
    read -rp "¿Agregar registro ftp?  (s/n): " add_ftp
    read -rp "¿Agregar registro mail? (s/n): " add_mail
    add_www=$(echo "$add_www"  | tr '[:upper:]' '[:lower:]' | xargs)
    add_ftp=$(echo "$add_ftp"  | tr '[:upper:]' '[:lower:]' | xargs)
    add_mail=$(echo "$add_mail" | tr '[:upper:]' '[:lower:]' | xargs)

    local zone_file="$ZONES_DIR/db.$dom"
    # Serial YYYYMMDDNN — maximo 10 digitos validos para bind9
    local serial
    serial=$(date +%Y%m%d01)

    # Generar archivo de zona con sintaxis estricta para bind9
    {
        echo "\$TTL 86400"
        echo "@ IN SOA ns.$dom. admin.$dom. ("
        echo "    $serial ; Serial"
        echo "    3600    ; Refresh"
        echo "    1800    ; Retry"
        echo "    604800  ; Expire"
        echo "    86400 ) ; Negative TTL"
        echo ""
        echo "@ IN NS  ns.$dom."
        echo "@ IN A   $ip"
        echo "ns IN A   $ip"
        [[ "$add_www"  == "s" ]] && echo "www  IN A $ip"
        [[ "$add_ftp"  == "s" ]] && echo "ftp  IN A $ip"
        [[ "$add_mail" == "s" ]] && echo "mail IN A $ip"
    } > "$zone_file"

    # La configuración de options se maneja de forma segura en la Opción 3 del menú.

    # Eliminar bloque existente antes de reescribir
    if zona_existe "$dom"; then
        python3 -c "
import sys, re
conf = '$BIND_CONF'
dom  = '$dom'
with open(conf, 'r') as f:
    c = f.read()
    c = re.sub(r'zone\s+"' + re.escape(dom) + r'"\s*\{(?:[^{}]|\{[^{}]*\})*\};?\s*', '', c, flags=re.DOTALL)
with open(conf, 'w') as f:
    f.write(c)
"
    fi

    # Agregar bloque zona — "primary" es el nombre correcto en bind9 >= 9.16
    {
        echo ""
        echo "zone \"$dom\" {"
        echo "    type primary;"
        echo "    file \"$zone_file\";"
        echo "    allow-query { any; };"
        echo "};"
    } >> "$BIND_CONF"

    # Verificar sintaxis antes de reiniciar
    local check_zone check_conf
    check_zone=$(named-checkzone "$dom" "$zone_file" 2>&1)
    check_conf=$(named-checkconf 2>&1)

    if echo "$check_zone" | grep -q "OK" && [[ -z "$check_conf" ]]; then
        systemctl restart $DNS_SVC
        sleep 1
        local svc_status
        svc_status=$(systemctl is-active $DNS_SVC)

        local registros="@ , ns"
        [[ "$add_www"  == "s" ]] && registros+=" , www"
        [[ "$add_ftp"  == "s" ]] && registros+=" , ftp"
        [[ "$add_mail" == "s" ]] && registros+=" , mail"

        echo ""
        echo -e "${GREEN}=========================================${NC}"
        echo " Dominio configurado exitosamente"
        echo "-----------------------------------------"
        echo " Dominio   : $dom"
        echo " IP        : $ip"
        echo " Registros : $registros"
        echo " Archivo   : $zone_file"
        echo " Servicio  : $svc_status"
        echo -e "${GREEN}=========================================${NC}"
    else
        echo -e "${RED}ERROR: Problema de sintaxis detectado.${NC}"
        echo ""
        echo "--- named-checkzone ---"
        echo "$check_zone"
        if [[ -n "$check_conf" ]]; then
            echo "--- named-checkconf ---"
            echo "$check_conf"
        fi
        echo "Corrige manualmente: $zone_file"
    fi
}

# ─────────────────────────────────────────────
# ABC - 3. ELIMINAR DOMINIO
# ─────────────────────────────────────────────

borrar_dominio() {
    echo ""

    if [[ ! -f "$BIND_CONF" ]]; then
        echo -e "${YELLOW}No hay dominios configurados.${NC}"
        return
    fi

    # Listar zonas disponibles
    mapfile -t zonas < <(grep -oP 'zone "\K[^"]+' "$BIND_CONF")
    if [[ ${#zonas[@]} -eq 0 ]]; then
        echo -e "${YELLOW}No hay dominios configurados para eliminar.${NC}"
        return
    fi

    echo "Dominios disponibles:"
    for i in "${!zonas[@]}"; do
        echo "  $((i+1)). ${zonas[$i]}"
    done

    read -rp "Escribe el nombre exacto del dominio a eliminar: " dom
    dom=$(echo "$dom" | xargs)
    if [[ -z "$dom" ]]; then echo "Nombre invalido."; return; fi

    if ! zona_existe "$dom"; then
        echo -e "${RED}ERROR: El dominio '$dom' no existe en este servidor DNS.${NC}"
        return
    fi

    read -rp "¿Confirmas eliminar '$dom'? (s/n): " conf
    conf=$(echo "$conf" | tr '[:upper:]' '[:lower:]' | xargs)
    if [[ "$conf" != "s" ]]; then echo "Operacion cancelada."; return; fi

    # Obtener ruta del archivo de zona antes de borrar
    local zone_file
    zone_file=$(awk "/zone \"$dom\"/,/\}/" "$BIND_CONF" | grep -oP 'file "\K[^"]+')

    # Eliminar bloque de zona de named.conf.local
    python3 - "$BIND_CONF" "$dom" <<'PYEOF'
import sys, re
conf, dom = sys.argv[1], sys.argv[2]
with open(conf, 'r') as f:
    content = f.read()
# Regex que soporta un nivel de anidamiento y limpia mejor los espacios
pattern = rf'zone\s+"{re.escape(dom)}"\s*\{{(?:[^{{}}]|\{{[^{{}}]*\}})*\}};?\s*'
content = re.sub(pattern, '', content, flags=re.DOTALL).strip()
with open(conf, 'w') as f:
    f.write(content + "\n")
PYEOF

    # Eliminar archivo de zona si existe
    if [[ -n "$zone_file" && -f "$zone_file" ]]; then
        rm -f "$zone_file"
    fi

    systemctl restart $DNS_SVC
    echo -e "${GREEN}Dominio '$dom' eliminado correctamente.${NC}"
}

# ─────────────────────────────────────────────
# ABC - 4. CONSULTAR DOMINIO
# ─────────────────────────────────────────────

consultar_dns() {
    echo ""
    read -rp "Dominio o IP a consultar: " dom
    dom=$(echo "$dom" | xargs)
    if [[ -z "$dom" ]]; then echo "Entrada invalida."; return; fi

    echo ""
    if ! dig "$dom" +noall +answer +authority 2>/dev/null; then
        echo -e "${RED}No se pudo resolver '$dom'.${NC}"
    fi
    echo ""
    # Intentar tambien con nslookup para mayor detalle
    nslookup "$dom" 2>/dev/null || true
}

# ─────────────────────────────────────────────
# REPARAR CONFIGURACION
# ─────────────────────────────────────────────

reparar_config() {
    echo -e "\n${YELLOW}Intentando reparar errores comunes en $BIND_CONF...${NC}"
    if [[ ! -f "$BIND_CONF" ]]; then
        echo "Archivo no encontrado."
        return
    fi
    # Respaldar
    cp "$BIND_CONF" "${BIND_CONF}.bak"
    
    # Limpiar líneas vacías extras y posibles llaves huérfanas o errores de sintaxis comunes
    # Este script de python intenta normalizar el archivo y balancear llaves
    python3 - "$BIND_CONF" <<'PYEOF'
import sys, re
conf = sys.argv[1]
with open(conf, 'r') as f:
    lines = f.readlines()

content = "".join(lines)
# 1. Asegurar espacio antes de llaves
content = re.sub(r'(?<=[^\s])\{', r' {', content)

# 2. Contar llaves y eliminar cierres huérfanos
balanced_content = ""
open_braces = 0
for char in content:
    if char == '{':
        open_braces += 1
        balanced_content += char
    elif char == '}':
        if open_braces > 0:
            open_braces -= 1
            balanced_content += char
        else:
            # Ignorar llave de cierre si no hay apertura
            continue
    else:
        balanced_content += char

# 3. Asegurar punto y coma después de llaves de cierre
# Pero solo si no tiene ya uno
content = re.sub(r'\}(?!\s*;)', '};', balanced_content)

# 4. Limpieza final de duplicados
content = re.sub(r';+', ';', content)
content = re.sub(r'\n\s*\n', '\n', content)

with open(conf, 'w') as f:
    f.write(content.strip() + "\n")
PYEOF

    echo "Verificando resultado..."
    if named-checkconf "$BIND_CONF" 2>/dev/null; then
        echo -e "${GREEN}Configuracion reparada y valida.${NC}"
        systemctl reset-failed $DNS_SVC
        systemctl restart $DNS_SVC
    else
        echo -e "${RED}Aun hay errores. Intentando limpieza profunda...${NC}"
        # Si falla, simplemente eliminamos cualquier línea que empiece con } o }; y no tenga {
        sed -i '/^\s*\};/d' "$BIND_CONF"
        sed -i '/^\s*\}/d' "$BIND_CONF"
        if named-checkconf "$BIND_CONF" 2>/dev/null; then
             echo -e "${GREEN}Limpieza profunda exitosa.${NC}"
             systemctl restart $DNS_SVC
        else
             named-checkconf "$BIND_CONF"
        fi
    fi
}

reset_config() {
    echo -e "${RED}ADVERTENCIA: Esto borrara todos los dominios configurados.${NC}"
    read -rp "¿Confirmas restaurar el archivo original? (s/n): " confirm
    if [[ "$confirm" == "s" ]]; then
        cat > "$BIND_CONF" <<EOF
// Do any local configuration here
// Consider adding the 1918 zones here, if they are not used in your
// organization
//include "/etc/bind/zones.rfc1918";
EOF
        echo -e "${GREEN}Configuracion reseteada.${NC}"
        systemctl restart $DNS_SVC
    fi
}

# ─────────────────────────────────────────────
# MOSTRAR CONFIGURACION
# ─────────────────────────────────────────────

mostrar_config() {
    echo -e "\n--- CONTENIDO DE $BIND_CONF ---"
    if [[ -f "$BIND_CONF" ]]; then
        cat -n "$BIND_CONF"
    else
        echo "Archivo no encontrado."
    fi
}

# ─────────────────────────────────────────────
# PUNTO DE ENTRADA
# ─────────────────────────────────────────────

main() {
    es_root

    while true; do
        menu_principal
        echo " 6. Reparar configuracion (syntax fix)"
        echo " 7. Ver archivo named.conf.local"
        echo " 8. Resetear configuracion (BORRA TODO)"
        echo "========================================="
        read -rp "Seleccione: " op
        op=$(echo "$op" | xargs)

        case "$op" in
            1) verificar_dns  ; pausa ;;
            2) instalar_dns   ; pausa ;;
            3) configurar_dns ; pausa ;;
            6) reparar_config ; pausa ;;
            7) mostrar_config ; pausa ;;
            8) reset_config   ; pausa ;;

            4) gestionar_abc ;;

            5) echo "Saliendo..."; exit 0 ;;
            *) echo -e "${YELLOW}Opcion no valida.${NC}"; pausa ;;
        esac
    done
}

# Ejecutar programa
main
