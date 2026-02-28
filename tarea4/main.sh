#!/bin/bash
# ─────────────────────────────────────────────
# MENU GENERAL DE ADMINISTRACION DE RED
# ─────────────────────────────────────────────

# Colores
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

pausa() {
    echo ""
    read -rp "Presiona ENTER para volver al menu general..." _
}

mostrar_menu() {
    clear
    echo "========================================="
    echo "       GESTION DE SERVICIOS DE RED"
    echo "========================================="
    echo " 1. Administracion DNS (BIND9)"
    echo " 2. Administracion DHCP (ISC-DHCP)"
    echo " 3. Administracion SSH (OpenSSH)"
    echo " 4. Salir"
    echo "========================================="
}

while true; do
    mostrar_menu
    read -rp "Selecciona una opcion: " OPC

    case "$OPC" in
        1)
            if [[ -f "./menu_dns.sh" ]]; then
                bash ./menu_dns.sh
            else
                echo -e "${RED}Error: menu_dns.sh no encontrado.${NC}"
                pausa
            fi
            ;;
        2)
            if [[ -f "./menu_dhcp.sh" ]]; then
                bash ./menu_dhcp.sh
            else
                echo -e "${RED}Error: menu_dhcp.sh no encontrado.${NC}"
                pausa
            fi
            ;;
        3)
            if [[ -f "./menu_ssh.sh" ]]; then
                bash ./menu_ssh.sh
            else
                echo -e "${RED}Error: menu_ssh.sh no encontrado.${NC}"
                pausa
            fi
            ;;
        4)
            echo "Saliendo..."
            exit 0
            ;;
        *)
            echo -e "${RED}Opcion no valida.${NC}"
            sleep 1
            ;;
    esac
done
