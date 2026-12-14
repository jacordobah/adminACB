#!/usr/bin/env bash
# Patron Network Segmentation (P3) llevado a las dos maquinas del cluster.
# Tactica: Limitar acceso (Resistir ataques).
#
# En P3, Paths, GPS, el Gateway y las bases solo eran alcanzables dentro de una maquina.
# Con el cluster, la zona privada pasa a ser "las dos maquinas": cada maquina solo acepta
# en sus puertos internos a la otra maquina del cluster; al resto de la red la rechaza.
# Los nginx (8443 app de guias, 8280 web admin) siguen siendo la unica entrada publica.
#
# Uso (con sudo, en cada maquina):
#   sudo bash cluster/segmentacion-red.sh --rol a --ip-propia 192.168.1.26 --ip-par 192.168.1.11
#   sudo bash cluster/segmentacion-red.sh --rol b --ip-propia 192.168.1.11 --ip-par 192.168.1.26
#   sudo bash cluster/segmentacion-red.sh --ver
#   sudo bash cluster/segmentacion-red.sh --quitar
#
# Las reglas se borran al reiniciar la maquina: hay que correrlo otra vez.
set -euo pipefail

chain=ACB-SEGMENTACION
rol='' ip_propia='' ip_par='' accion=aplicar

while (($#)); do
  case "$1" in
    --rol) rol="${2:-}"; shift 2 ;;
    --ip-propia) ip_propia="${2:-}"; shift 2 ;;
    --ip-par) ip_par="${2:-}"; shift 2 ;;
    --quitar) accion=quitar; shift ;;
    --ver) accion=ver; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $1" >&2; exit 1 ;;
  esac
done

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
((EUID == 0)) || fail "Correr con sudo."
command -v iptables >/dev/null 2>&1 || fail "iptables no esta instalado."

quitar() {
  local ipt rule
  for ipt in iptables ip6tables; do
    command -v "$ipt" >/dev/null 2>&1 || continue
    while read -r rule; do
      [[ -n "$rule" ]] || continue
      eval "$ipt -t raw ${rule/-A PREROUTING/-D PREROUTING}"
    done < <("$ipt" -t raw -S PREROUTING 2>/dev/null | grep -- "-j $chain\$" || true)
    "$ipt" -t raw -F "$chain" 2>/dev/null || true
    "$ipt" -t raw -X "$chain" 2>/dev/null || true
  done
}

ver() {
  iptables -t raw -S PREROUTING | grep -- "$chain" || echo "(sin reglas de segmentacion en IPv4)"
  iptables -t raw -S "$chain" 2>/dev/null || true
  if command -v ip6tables >/dev/null 2>&1; then ip6tables -t raw -S "$chain" 2>/dev/null || true; fi
}

case "$accion" in
  quitar) quitar; echo "Reglas de segmentacion quitadas."; exit 0 ;;
  ver) ver; exit 0 ;;
esac

ipv4='^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
[[ "$ip_propia" =~ $ipv4 ]] || fail "Falta --ip-propia (IPv4 de esta maquina)."
[[ "$ip_par" =~ $ipv4 ]] || fail "Falta --ip-par (IPv4 de la otra maquina del cluster)."

iface="$(ip -o -4 addr show | awk -v ip="$ip_propia" '{split($4, a, "/"); if (a[1] == ip) print $2}' | head -n 1)"
[[ -n "$iface" ]] || fail "Ninguna interfaz tiene la IP $ip_propia."

case "$rol" in
  a)
    # Puertos que solo puede usar la otra maquina del cluster:
    #   bases (3306, 3307 MySQL; 5432, 5433 Postgres; 6390, 6391 Redis GPS con TLS),
    #   Paths 8000, Routes 8082, Users 8083, Auth 8084, API de Kubernetes 6443, kubelet 10250.
    tcp_par='3306,3307,5432,5433,6390,6391,6443,8000,8082,8083,8084,10250'
    # Puertos que nadie de la red puede usar (solo la propia maquina):
    #   Gateway 30562 y Operation 8081 de Kubernetes (se entra por los nginx).
    tcp_cerrados='30562,8081'
    ;;
  b)
    #   Replica tibia de MySQL 3306 (la configura el nodo A), kubelet 10250.
    tcp_par='3306,10250'
    #   Gateway 30562, Operation 8081, replica tibia de Postgres 5434.
    tcp_cerrados='30562,8081,5434'
    ;;
  *) fail "Falta --rol a o --rol b." ;;
esac

quitar
for ipt in iptables ip6tables; do
  command -v "$ipt" >/dev/null 2>&1 || continue
  "$ipt" -t raw -N "$chain"
  "$ipt" -t raw -I PREROUTING 1 -i "$iface" -j "$chain"
done

# IPv4: la otra maquina pasa; el resto de la red se rechaza.
iptables -t raw -A "$chain" -s "$ip_par" -p tcp -m multiport --dports "$tcp_par" -j RETURN
iptables -t raw -A "$chain" -s "$ip_par" -p udp --dport 8472 -j RETURN
iptables -t raw -A "$chain" -p tcp -m multiport --dports "$tcp_par,$tcp_cerrados" -j DROP
# 8472/udp: red interna de Kubernetes (VXLAN) entre las dos maquinas.
iptables -t raw -A "$chain" -p udp --dport 8472 -j DROP

# IPv6: el cluster no lo usa; se cierra todo.
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -t raw -A "$chain" -p tcp -m multiport --dports "$tcp_par,$tcp_cerrados" -j DROP
  ip6tables -t raw -A "$chain" -p udp --dport 8472 -j DROP
fi

printf 'Segmentacion aplicada en %s (rol %s, interfaz %s). Solo %s puede entrar a: %s\n' \
  "$ip_propia" "$rol" "$iface" "$ip_par" "$tcp_par"
printf 'Cerrados para toda la red: %s\n' "$tcp_cerrados"
