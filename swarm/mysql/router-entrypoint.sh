#!/bin/bash
set -Eeuo pipefail

password="$(cat /run/secrets/mysql-root-password)"
ca="/run/secrets/mysql-ca.crt"
directory="/tmp/mysqlrouter"
rm -rf "$directory"

deadline=$((SECONDS + 300))
while ((SECONDS < deadline)); do
  if mysqlrouter --bootstrap=mysql-0:3306 \
    --user=root \
    --password="$password" \
    --directory="$directory" \
    --conf-base-port=3306 \
    --conf-use-sockets=false \
    --ssl-mode=REQUIRED \
    --ssl-ca="$ca" >/dev/null 2>&1; then
    exec mysqlrouter --config="$directory/mysqlrouter.conf"
  fi
  rm -rf "$directory"
  sleep 5
done
echo "MySQL Router could not bootstrap against the cluster within 300 seconds." >&2
exit 1
