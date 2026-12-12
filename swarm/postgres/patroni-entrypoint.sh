#!/bin/sh
set -eu

: "${PATRONI_MEMBER:?PATRONI_MEMBER is required}"

mkdir -p /run/acb-patroni /run/acb-pg-tls "$PGDATA"
chown postgres:postgres /run/acb-patroni /run/acb-pg-tls "$PGDATA"

cp /run/secrets/acb_pg_tls_cert /run/acb-pg-tls/postgres.crt
cp /run/secrets/acb_pg_tls_key /run/acb-pg-tls/postgres.key
cp /run/secrets/acb_pg_tls_ca /run/acb-pg-tls/ca.crt
chown postgres:postgres /run/acb-pg-tls/*
chmod 0644 /run/acb-pg-tls/postgres.crt /run/acb-pg-tls/ca.crt
chmod 0600 /run/acb-pg-tls/postgres.key

python3 /usr/local/bin/acb-render-patroni
chown postgres:postgres /run/acb-patroni/patroni.yml

exec su-exec postgres /opt/patroni/bin/patroni /run/acb-patroni/patroni.yml
