#!/usr/bin/env bash
# Despliega en Kubernetes (k3s) los componentes del cluster ACB - Prototipo 4:
#   Operation, Gateway y GPS, cada uno con 2 copias y 2 HAProxy (uno por maquina).
# Se corre en el nodo A (servidor k3s). Se puede correr varias veces.
#
# Uso:
#   bash cluster/desplegar-k8s.sh --nodo-a-ip 192.168.1.26 [--tls-dir DIR] [--reiniciar]
#
#   --reiniciar  reinicia las copias para que tomen cambios de certificados o .env
#
# Las bases y Auth/Users/Routes/Paths siguen en docker-compose del nodo A; los
# componentes en Kubernetes los alcanzan por la IP del nodo A, con TLS verificado.
# Antes de este script: copiar las configuraciones de cluster/compose a cada repo,
# correr cluster/certificado-redis-gps.sh y Start-ACB.sh.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
admin_dir="$(cd "$here/.." && pwd)"
gateway_dir="$(cd "$admin_dir/.." && pwd)/gatewayACB"
geoloca_dir="$(cd "$admin_dir/.." && pwd)/geolocaACB"
tls_dir="${ACB_TLS_DIR:-$HOME/.local/share/ACB/tls-dev}"
nodo_a_ip="${ACB_NODO_A_IP:-}"
reiniciar=0

while (($#)); do
  case "$1" in
    --nodo-a-ip) nodo_a_ip="${2:-}"; shift 2 ;;
    --tls-dir) tls_dir="${2:-}"; shift 2 ;;
    --reiniciar) reiniciar=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $1" >&2; exit 1 ;;
  esac
done

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$nodo_a_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Falta --nodo-a-ip (IPv4 del nodo A)."
command -v kubectl >/dev/null 2>&1 || fail "kubectl no esta disponible (se instala con k3s)."
kubectl get nodes >/dev/null 2>&1 || fail "kubectl no responde. Corre este script en el nodo A (servidor k3s)."
for f in ca.crt operations.crt operations.key gateway.crt gateway.key gps.crt gps.key; do
  [[ -r "$tls_dir/$f" ]] || fail "No se puede leer $tls_dir/$f"
done
[[ -r "$gateway_dir/.env" ]] || fail "No se encuentra $gateway_dir/.env (lo crea Start-ACB.sh)."
[[ -r "$geoloca_dir/docker-compose.nodo-a.yml" ]] || fail "Falta $geoloca_dir/docker-compose.nodo-a.yml (copiarlo de cluster/compose)."
command -v docker >/dev/null 2>&1 || fail "Se necesita docker para leer la configuracion de GPS."
command -v python3 >/dev/null 2>&1 || fail "Se necesita python3."

pg_pass="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$admin_dir/.env" 2>/dev/null | tail -n 1)"
pg_pass="${pg_pass:-root_postgres_pass}"

apply_generated() { kubectl apply -f - >/dev/null; }

step "Espacio de nombres"
kubectl apply -f "$here/k8s/00-base.yaml"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

step "Configuracion y secretos"
printf '127.0.0.1 localhost\n%s acb_postgres_db acb_postgres_replica_1\n' "$nodo_a_ip" > "$tmp/hosts"
kubectl -n acb create configmap acb-hosts --from-file=hosts="$tmp/hosts" \
  --dry-run=client -o yaml | apply_generated
kubectl -n acb create configmap acb-operations-lb \
  --from-file=operations-lb.cfg="$here/k8s/operations-lb.cfg" \
  --dry-run=client -o yaml | apply_generated
kubectl -n acb create configmap acb-gateway-lb \
  --from-file=gateway-lb.cfg="$here/k8s/gateway-lb.cfg" \
  --dry-run=client -o yaml | apply_generated
kubectl -n acb create secret generic acb-tls \
  --from-file=ca.crt="$tls_dir/ca.crt" \
  --from-file=operations.crt="$tls_dir/operations.crt" \
  --from-file=operations.key="$tls_dir/operations.key" \
  --from-file=gateway.crt="$tls_dir/gateway.crt" \
  --from-file=gateway.key="$tls_dir/gateway.key" \
  --from-file=gps.crt="$tls_dir/gps.crt" \
  --from-file=gps.key="$tls_dir/gps.key" \
  --dry-run=client -o yaml | apply_generated
printf '%s' "$pg_pass" > "$tmp/pg-password"
kubectl -n acb create secret generic acb-operation-db --from-file=password="$tmp/pg-password" \
  --dry-run=client -o yaml | apply_generated
# .env del Gateway sin comentarios ni comillas (docker-compose las quita; kubectl no).
sed -e 's/\r$//' "$gateway_dir/.env" \
  | grep -E '^[A-Za-z_][A-Za-z0-9_]*=' \
  | sed -E "s/^([^=]+)=\"(.*)\"$/\1=\2/; s/^([^=]+)='(.*)'$/\1=\2/" > "$tmp/gateway.env"
kubectl -n acb create secret generic acb-gateway-env --from-env-file="$tmp/gateway.env" \
  --dry-run=client -o yaml | apply_generated
# Variables de GPS tal como las calcula docker-compose de geolocaACB (con su .env).
(cd "$geoloca_dir" && docker compose --profile k8s -f docker-compose.yml -f docker-compose.nodo-a.yml \
  config --format json) | python3 -c '
import json, sys
env = json.load(sys.stdin)["services"]["acb_gps_lo"].get("environment") or {}
for k, v in env.items():
    if v is None or "\n" in str(v):
        continue
    print(f"{k}={v}")
' > "$tmp/gps.env"
[[ -s "$tmp/gps.env" ]] || fail "No se pudo leer la configuracion de GPS de geolocaACB."
kubectl -n acb create secret generic acb-gps-env --from-env-file="$tmp/gps.env" \
  --dry-run=client -o yaml | apply_generated
kubectl -n acb create configmap acb-gps-policies \
  --from-file=tracking-policies.yaml="$geoloca_dir/acb_gps_lo/config/tracking-policies.yaml" \
  --dry-run=client -o yaml | apply_generated
kubectl -n acb create configmap acb-gps-lb \
  --from-file=gps-lb.cfg="$here/k8s/gps-lb.cfg" \
  --dry-run=client -o yaml | apply_generated
echo "OK"

step "Operation (2 copias + 2 HAProxy)"
kubectl apply -f "$here/k8s/operation.yaml"

step "Gateway (2 copias + 2 HAProxy)"
sed "s/__NODO_A_IP__/$nodo_a_ip/g" "$here/k8s/gateway.yaml" | kubectl apply -f -

step "GPS (2 copias + 2 HAProxy)"
sed "s/__NODO_A_IP__/$nodo_a_ip/g" "$here/k8s/gps.yaml" | kubectl apply -f -

if ((reiniciar)); then
  step "Reiniciando copias"
  kubectl -n acb rollout restart deployment/acb-operation deployment/acb-operations-lb \
    deployment/acb-gateway deployment/acb-gateway-lb deployment/acb-gps deployment/acb-gps-lb
fi

step "Esperando a que esten listas"
for d in acb-operations-lb acb-operation acb-gateway-lb acb-gateway acb-gps-lb acb-gps; do
  kubectl -n acb rollout status "deployment/$d" --timeout=420s
done

step "Donde quedo cada copia"
kubectl -n acb get pods -o wide
