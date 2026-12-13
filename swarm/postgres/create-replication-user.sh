#!/bin/sh
set -eu

: "${POSTGRES_REPLICATION_PASSWORD:?Set POSTGRES_REPLICATION_PASSWORD}"
case "$POSTGRES_REPLICATION_PASSWORD" in
    ""|*[!A-Za-z0-9_-]*)
        echo "POSTGRES_REPLICATION_PASSWORD must use only letters, digits, _ or -" >&2
        exit 1
        ;;
esac

psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
    --set=replication_password="$POSTGRES_REPLICATION_PASSWORD" <<'SQL'
SELECT format('CREATE ROLE acb_replicator WITH REPLICATION LOGIN PASSWORD %L',
              :'replication_password')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'acb_replicator')\gexec
SQL
