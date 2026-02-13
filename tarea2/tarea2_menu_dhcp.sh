#!/usr/bin/env bash
set -euo pipefail

SVC="isc-dhcp-server"
STATE_FILE="/var/lib/dhcp/dhcp_menu.state"
NETPLAN_FILE="/etc/netplan/99-dhcp-lab.yaml"
DHCP_DEFAULT="/etc/default/isc-dhcp-server"
DHCP_CONF="/etc/dhcp/dhcpd.conf"
LEASES="/var/lib/dhcp/dhcpd.leases"

need_root() {
  if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    exec sudo -E bash "$0" "$@"
  fi
}

pause() { read -r -p "Enter para continuar..." _; }

is_installed() { dpkg -s isc-dhcp-server >/dev/null 2>&1; }

valid_ipv4() {
  local ip="${1:-}"
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS='.' read -r o1 o2 o3 o4 <<<"$ip"
  for o in "$o1" "$o2" "$o3" "$o4"; do
    [[ "$o" =~ ^[0-9]+$ ]] || return 1
    (( o >= 0 && o <= 255 )) || return 1
  done
  [[ "$ip" != "0.0.0.0" && "$ip" != "255.255.255.255" ]] || return 1
  return 0
}

read_ipv4() {
  local prompt="$1" v
  while true; do
    read -r -p "$prompt: " v
    valid_ipv4 "$v" && { echo "$v"; return 0; }
    echo "IP invalida."
  done
}

read_ipv4_optional() {
  local prompt="$1" v
  while true; do
    read -r -p "$prompt (Enter para omitir): " v
    if [[ -z "$v" ]]; then echo ""; return 0; fi
    valid_ipv4 "$v" && { echo "$v"; return 0; }
    echo "IP invalida."
  done
}

read_int() {
  local prompt="$1" v
  while true; do
    read -r -p "$prompt: " v
    [[ "$v" =~ ^[0-9]+$ ]] && { echo "$v"; return 0; }
    echo "Numero invalido."
  done
}

read_iface() {
  local v
  while true; do
    read -r -p "Interfaz (ej. ens34): " v
    ip link show "$v" >/dev/null 2>&1 && { echo "$v"; return 0; }
    echo "Interfaz no existe."
  done
}

ip_to_int() {
  local ip="$1"
  IFS='.' read -r a b c d <<<"$ip"
  echo $(( (a<<24) + (b<<16) + (c<<8) + d ))
}

int_to_ip() {
  local n="$1"
  echo "$(( (n>>24)&255 )).$(( (n>>16)&255 )).$(( (n>>8)&255 )).$(( n&255 ))"
}

mask_from_ip_classful() {
  local ip="$1" a
  a="${ip%%.*}"
  if (( a >= 1 && a <= 126 )); then echo "255.0.0.0"; return; fi
  if (( a >= 128 && a <= 191 )); then echo "255.255.0.0"; return; fi
  if (( a >= 192 && a <= 223 )); then echo "255.255.255.0"; return; fi
  echo "255.255.255.0"
}

mask_to_prefix() {
  local mask="$1" bits=0 o
  IFS='.' read -r o1 o2 o3 o4 <<<"$mask"
  for o in "$o1" "$o2" "$o3" "$o4"; do
    case "$o" in
      255) bits=$((bits+8)) ;;
      254) bits=$((bits+7)) ;;
      252) bits=$((bits+6)) ;;
      248) bits=$((bits+5)) ;;
      240) bits=$((bits+4)) ;;
      224) bits=$((bits+3)) ;;
      192) bits=$((bits+2)) ;;
      128) bits=$((bits+1)) ;;
      0)   bits=$((bits+0)) ;;
      *) echo "24"; return ;;
    esac
  done
  echo "$bits"
}

network_of() {
  local ip="$1" mask="$2"
  local ipi mi
  ipi=$(ip_to_int "$ip")
  mi=$(ip_to_int "$mask")
  echo $(( ipi & mi ))
}

same_subnet() {
  local ip1="$1" ip2="$2" mask="$3"
  [[ "$(network_of "$ip1" "$mask")" == "$(network_of "$ip2" "$mask")" ]]
}

calc_subnet_base() {
  local ip="$1" mask="$2"
  local neti a b c d
  neti=$(network_of "$ip" "$mask")
  a=$(( (neti>>24) & 255 ))
  b=$(( (neti>>16) & 255 ))
  c=$(( (neti>>8) & 255 ))
  d=$(( neti & 255 ))
  echo "$a.$b.$c.$d"
}

install_silent() {
  DEBIAN_FRONTEND=noninteractive apt-get update -y >/dev/null 2>&1
  DEBIAN_FRONTEND=noninteractive apt-get install -y isc-dhcp-server >/dev/null 2>&1
}

purge_silent() {
  systemctl stop "$SVC" >/dev/null 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get purge -y isc-dhcp-server >/dev/null 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get autoremove -y >/dev/null 2>&1 || true
}

write_netplan_static() {
  local iface="$1" ip="$2" prefix="$3"
  cat > "$NETPLAN_FILE" <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    $iface:
      dhcp4: no
      addresses:
        - $ip/$prefix
EOF
  netplan apply >/dev/null 2>&1
}

write_dhcp_default_iface() {
  local iface="$1"
  if [[ -f "$DHCP_DEFAULT" ]]; then
    sed -i 's/^[[:space:]]*INTERFACESv4=.*/INTERFACESv4="'"$iface"'"/' "$DHCP_DEFAULT" || true
    grep -q '^INTERFACESv4=' "$DHCP_DEFAULT" || echo 'INTERFACESv4="'"$iface"'"' >> "$DHCP_DEFAULT"
  else
    echo 'INTERFACESv4="'"$iface"'"' > "$DHCP_DEFAULT"
  fi
}

write_dhcp_conf() {
  local subnet="$1" mask="$2" pool_start="$3" pool_end="$4" lease_s="$5" gw="$6" dns1="$7" dns2="$8"

  {
    echo "authoritative;"
    echo
    echo "default-lease-time $lease_s;"
    echo "max-lease-time $lease_s;"
    echo
    echo "subnet $subnet netmask $mask {"
    echo "  range $pool_start $pool_end;"
    echo "  option subnet-mask $mask;"
    if [[ -n "$gw" ]]; then
      echo "  option routers $gw;"
    fi
    if [[ -n "$dns1" && -n "$dns2" ]]; then
      echo "  option domain-name-servers $dns1, $dns2;"
    elif [[ -n "$dns1" ]]; then
      echo "  option domain-name-servers $dns1;"
    elif [[ -n "$dns2" ]]; then
      echo "  option domain-name-servers $dns2;"
    fi
    echo "}"
  } > "$DHCP_CONF"
}

configure_scope_interactive() {
  local scope iface start_ip end_ip mask prefix subnet lease_s gw dns1 dns2 server_ip pool_start_int pool_start_ip

  read -r -p "Scope (nombre descriptivo): " scope
  [[ -n "$scope" ]] || scope="Scope-1"

  iface=$(read_iface)

  start_ip=$(read_ipv4 "Rango inicial (esta IP se queda fija en el servidor)")
  end_ip=$(read_ipv4 "Rango final")

  mask=$(mask_from_ip_classful "$start_ip")
  prefix=$(mask_to_prefix "$mask")

  same_subnet "$start_ip" "$end_ip" "$mask" || { echo "Inicio y fin no estan en el mismo segmento (mask $mask)."; return 1; }
  (( $(ip_to_int "$start_ip") < $(ip_to_int "$end_ip") )) || { echo "Rango inicial debe ser menor que rango final."; return 1; }

  # ===== Lease en SEGUNDOS =====
  lease_s=$(read_int "Lease (segundos)")
  # Min 60s, Max 31536000s (365 dias). Default 86400s (24h)
  if (( lease_s < 60 || lease_s > 31536000 )); then
    lease_s=86400
  fi

  gw=$(read_ipv4_optional "Gateway/Router")
  if [[ -n "$gw" ]] && ! same_subnet "$start_ip" "$gw" "$mask"; then
    echo "Gateway no esta en el mismo segmento. Se omitira."
    gw=""
  fi

  dns1=$(read_ipv4_optional "DNS primario")
  dns2=$(read_ipv4_optional "DNS secundario")
  if [[ -n "$dns1" ]] && ! same_subnet "$start_ip" "$dns1" "$mask"; then
    echo "DNS primario no esta en el mismo segmento. Se omitira."
    dns1=""
  fi
  if [[ -n "$dns2" ]] && ! same_subnet "$start_ip" "$dns2" "$mask"; then
    echo "DNS secundario no esta en el mismo segmento. Se omitira."
    dns2=""
  fi

  server_ip="$start_ip"
  pool_start_int=$(( $(ip_to_int "$start_ip") + 1 ))
  (( pool_start_int <= $(ip_to_int "$end_ip") )) || { echo "No hay IPs para asignar: inicio+1 es mayor que fin."; return 1; }
  pool_start_ip=$(int_to_ip "$pool_start_int")

  subnet=$(calc_subnet_base "$start_ip" "$mask")

  write_netplan_static "$iface" "$server_ip" "$prefix"
  write_dhcp_default_iface "$iface"
  write_dhcp_conf "$subnet" "$mask" "$pool_start_ip" "$end_ip" "$lease_s" "$gw" "$dns1" "$dns2"

  dhcpd -t >/dev/null 2>&1 || { echo "Error de sintaxis en dhcpd.conf"; return 1; }

  systemctl enable "$SVC" >/dev/null 2>&1 || true
  systemctl restart "$SVC" >/dev/null 2>&1 || true

  {
    echo "SCOPE=$scope"
    echo "IFACE=$iface"
    echo "SERVER_IP=$server_ip"
    echo "MASK=$mask"
    echo "PREFIX=$prefix"
    echo "SUBNET=$subnet"
    echo "POOL_START=$pool_start_ip"
    echo "POOL_END=$end_ip"
    echo "LEASE_S=$lease_s"
    echo "GW=$gw"
    echo "DNS1=$dns1"
    echo "DNS2=$dns2"
  } > "$STATE_FILE"

  echo "Configuracion aplicada."
  return 0
}

verify_installation() {
  if is_installed; then
    echo "DHCP esta instalado."
  else
    echo "DHCP NO esta instalado."
  fi
}

monitor() {
  echo "Servicio:"
  systemctl is-active "$SVC" >/dev/null 2>&1 && echo "Estado: ACTIVO" || echo "Estado: INACTIVO"
  echo

  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    . "$STATE_FILE"
    echo "Scope: ${SCOPE:-}"
    echo "Interfaz: ${IFACE:-}"
    echo "IP servidor: ${SERVER_IP:-}/${PREFIX:-}"
    echo "Mascara: ${MASK:-}"
    echo "Subred: ${SUBNET:-}"
    echo "Rango DHCP: ${POOL_START:-} - ${POOL_END:-}"
    echo "Lease segundos: ${LEASE_S:-}"
    echo "Gateway: ${GW:-}"
    echo "DNS1: ${DNS1:-}"
    echo "DNS2: ${DNS2:-}"
  else
    echo "No hay configuracion guardada aun."
  fi

  echo
  echo "Leases (ultimas 20):"
  if [[ -f "$LEASES" ]]; then
    awk '
      $1=="lease"{ip=$2}
      $1=="binding" && $2=="state"{st=$3; gsub(";","",st)}
      $1=="client-hostname"{hn=$2; gsub("\"","",hn); gsub(";","",hn)}
      $1=="}"{
        if(ip!=""){print ip" "st" "hn}
        ip=""; st=""; hn=""
      }
    ' "$LEASES" | tail -n 20 || true
  else
    echo "No existe $LEASES"
  fi
}

restart_service() {
  systemctl restart "$SVC" >/dev/null 2>&1 || true
  systemctl is-active "$SVC" >/dev/null 2>&1 && echo "Reiniciado: OK" || echo "Reiniciado: ERROR"
}

install_menu_flow() {
  if is_installed; then
    echo "DHCP ya esta instalado."
    echo "1) Reinstalar"
    echo "2) Desinstalar"
    echo "3) Volver"
    read -r -p "> " a
    case "$a" in
      1)
        purge_silent || true
        if ! install_silent; then echo "Error instalando."; return 1; fi
        ;;
      2)
        purge_silent || true
        echo "Desinstalado."
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  else
    if ! install_silent; then echo "Error instalando."; return 1; fi
  fi

  if ! configure_scope_interactive; then
    echo "No se pudo aplicar configuracion."
    return 1
  fi
  return 0
}

menu() {
  while true; do
    echo
    echo "1) Verificar instalacion"
    echo "2) Instalar DHCP"
    echo "3) Monitor"
    echo "4) Restart"
    echo "5) Salir"
    read -r -p "> " op
    case "$op" in
      1) verify_installation; pause ;;
      2) install_menu_flow; pause ;;
      3) monitor; pause ;;
      4) restart_service; pause ;;
      5) exit 0 ;;
      *) echo "Opcion invalida" ;;
    esac
  done
}

need_root "$@"
menu
