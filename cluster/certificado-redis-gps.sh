#!/usr/bin/env bash
# Crea el certificado TLS de Redis GPS (redis-gps.crt / redis-gps.key), firmado por la
# misma CA del proyecto (ca.crt / ca.key). No modifica ningun certificado existente.
# Se corre en el nodo A, despues de que Start-ACB.sh haya creado los certificados.
#
# Uso:
#   bash cluster/certificado-redis-gps.sh [--tls-dir DIR] [--renovar]
set -euo pipefail

tls_dir="${ACB_TLS_DIR:-$HOME/.local/share/ACB/tls-dev}"
renovar=0
while (($#)); do
  case "$1" in
    --tls-dir) tls_dir="${2:-}"; shift 2 ;;
    --renovar) renovar=1; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "Opcion desconocida: $1" >&2; exit 1 ;;
  esac
done

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
command -v openssl >/dev/null 2>&1 || fail "openssl no esta instalado."
[[ -r "$tls_dir/ca.crt" && -r "$tls_dir/ca.key" ]] || fail "No se encuentran ca.crt y ca.key en $tls_dir"

crt="$tls_dir/redis-gps.crt"
key="$tls_dir/redis-gps.key"
if [[ -s "$crt" && -s "$key" ]] && ((!renovar)); then
  if openssl verify -CAfile "$tls_dir/ca.crt" "$crt" >/dev/null 2>&1; then
    echo "Ya existe $crt firmado por la CA actual. Nada que hacer."
    exit 0
  fi
  echo "El certificado existente no es de la CA actual; se crea uno nuevo."
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/ext.cnf" <<'EXT'
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:acb-gps-redis, DNS:acb-gps-redis-replica-1, DNS:acb_gps_redis, DNS:acb_gps_redis_replica_1
EXT
openssl req -new -newkey rsa:2048 -nodes -keyout "$tmp/redis-gps.key" \
  -subj "/CN=acb-gps-redis" -out "$tmp/redis-gps.csr" 2>/dev/null
openssl x509 -req -in "$tmp/redis-gps.csr" -CA "$tls_dir/ca.crt" -CAkey "$tls_dir/ca.key" \
  -set_serial "0x$(openssl rand -hex 16)" -days 825 -sha256 \
  -extfile "$tmp/ext.cnf" -out "$tmp/redis-gps.crt" 2>/dev/null
install -m 644 "$tmp/redis-gps.crt" "$crt"
install -m 644 "$tmp/redis-gps.key" "$key"
openssl verify -CAfile "$tls_dir/ca.crt" "$crt"
echo "Certificado de Redis GPS creado en $crt"
