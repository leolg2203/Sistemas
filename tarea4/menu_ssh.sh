#!/bin/bash
# ─────────────────────────────────────────────
# Script de Gestion SSH - openssh-server
# Ubuntu 24.04 LTS
# ─────────────────────────────────────────────

# Variables
SSH_CONF="/etc/ssh/sshd_config"
SSH_SVC="ssh"

# Colores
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

es_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${RED}Este script debe ejecutarse como root (sudo).${NC}"
        exit 1
    fi
}

# ─────────────────────────────────────────────
# MENUS
# ─────────────────────────────────────────────

menu_principal() {
    clear
    echo "========================================="
    echo "           ADMINISTRACION SSH"
    echo "========================================="
    echo " 1. Verificar instalacion y estado"
    echo " 2. Instalar SSH"
    echo " 3. Cambiar puerto SSH"
    echo " 4. Gestionar seguridad (Root/Pass)"
    echo " 5. Monitoreo de conexiones activas"
    echo " 6. Desinstalar SSH"
    echo " 7. Salir"
    echo "========================================="
}

# ─────────────────────────────────────────────
# OPCIONES
# ─────────────────────────────────────────────

verificar_ssh() {
    echo ""
    if dpkg -l | grep -q "^ii.*openssh-server"; then
        echo -e "Estado  : ${GREEN}Instalado${NC}"
        local estado
        estado=$(systemctl is-active $SSH_SVC 2>/dev/null)
        echo "Servicio: $estado"
        local puerto
        puerto=$(grep "^Port " $SSH_CONF | awk '{print $2}')
        [[ -z "$puerto" ]] && puerto="22 (default)"
        echo "Puerto  : $puerto"
    else
        echo -e "Estado  : ${RED}NO instalado${NC}"
    fi
}

instalar_ssh() {
    echo ""
    echo "Instalando openssh-server..."
    apt-get update -qq
    apt-get install -y openssh-server
    systemctl enable --now $SSH_SVC
    echo -e "${GREEN}SSH instalado y activado.${NC}"
}

configurar_puerto() {
    echo ""
    read -rp "Ingresa el nuevo puerto (ej: 2222): " PUERTO
    if [[ ! "$PUERTO" =~ ^[0-9]+$ ]] || (( PUERTO < 1 || PUERTO > 65535 )); then
        echo -e "${RED}Puerto invalido.${NC}"
        return
    fi

    # Realizar el cambio
    sed -i "s/^#Port .*/Port $PUERTO/" $SSH_CONF
    sed -i "s/^Port .*/Port $PUERTO/" $SSH_CONF
    # Si no existe, agregarlo
    grep -q "^Port " $SSH_CONF || echo "Port $PUERTO" >> $SSH_CONF

    systemctl restart $SSH_SVC
    echo -e "${GREEN}Puerto cambiado a $PUERTO.${NC}"
    echo -e "${YELLOW}Recuerda actualizar tu firewall si es necesario.${NC}"
}

gestionar_seguridad() {
    echo ""
    echo "Configuracion de Seguridad:"
    echo " 1. Permitir Login de Root (s/n)"
    echo " 2. Permitir Autenticacion por Password (s/n)"
    read -rp "Opcion: " SEG_OPC

    case "$SEG_OPC" in
        1)
            read -rp "¿Permitir Root Login? (s/n): " CONF
            local VAL="no"
            [[ "$CONF" == "s" ]] && VAL="yes"
            sed -i "s/^PermitRootLogin.*/PermitRootLogin $VAL/" $SSH_CONF
            grep -q "^PermitRootLogin" $SSH_CONF || echo "PermitRootLogin $VAL" >> $SSH_CONF
            ;;
        2)
            read -rp "¿Permitir Password Auth? (s/n): " CONF
            local VAL="no"
            [[ "$CONF" == "s" ]] && VAL="yes"
            sed -i "s/^PasswordAuthentication.*/PasswordAuthentication $VAL/" $SSH_CONF
            grep -q "^PasswordAuthentication" $SSH_CONF || echo "PasswordAuthentication $VAL" >> $SSH_CONF
            ;;
        *) return ;;
    esac

    systemctl restart $SSH_SVC
    echo -e "${GREEN}Configuracion actualizada.${NC}"
}

monitorear_conexiones() {
    echo ""
    echo "========================================="
    echo "       CONEXIONES SSH ACTIVAS"
    echo "========================================="
    who | grep "pts/"
    echo "-----------------------------------------"
    ss -tnp | grep "sshd"
    echo "========================================="
}

desinstalar_ssh() {
    echo ""
    read -rp "¿Desinstalar SSH? (s/n): " CONF
    if [[ "$CONF" == "s" ]]; then
        apt-get purge -y openssh-server
        apt-get autoremove -y
        echo -e "${GREEN}SSH desinstalado.${NC}"
    else
        echo "Operacion cancelada."
    fi
}

# ─────────────────────────────────────────────
# PUNTO DE ENTRADA
# ─────────────────────────────────────────────

main() {
    es_root

    while true; do
        menu_principal
        read -rp "Opcion: " OPC
        case "$OPC" in
            1) verificar_ssh   ; pausa ;;
            2) instalar_ssh    ; pausa ;;
            3) configurar_puerto; pausa ;;
            4) gestionar_seguridad; pausa ;;
            5) monitorear_conexiones; pausa ;;
            6) desinstalar_ssh ; pausa ;;
            7) echo "Saliendo..."; exit 0 ;;
            *) echo -e "${YELLOW}Opcion no valida.${NC}"; pausa ;;
        esac
    done
}

main
