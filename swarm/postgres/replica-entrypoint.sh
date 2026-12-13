#!/bin/sh
set -eu

: "${POSTGRES_REPLICATION_PASSWORD:?Set POSTGRES_REPLICATION_PASSWORD}"
: "${PG_REPLICA_SLOT:?Set PG_REPLICA_SLOT}"
: "${POSTGRES_UPSTREAM_HOST:=acb_postgres_db}"

case "$POSTGRES_UPSTREAM_HOST" in
    ""|*[!A-Za-z0-9._-]*)
        echo "POSTGRES_UPSTREAM_HOST must be a DNS name or IPv4 address" >&2
        exit 1
        ;;
esac
case "$PG_REPLICA_SLOT" in
    ""|*[!A-Za-z0-9._-]*)
        echo "PG_REPLICA_SLOT contains unsupported characters" >&2
        exit 1
        ;;
esac

if [ ! -s "$PGDATA/PG_VERSION" ]; then
    export PGSSLMODE=verify-full
    export PGSSLROOTCERT=/run/acb-tls/ca.crt
    until pg_isready --host="$POSTGRES_UPSTREAM_HOST" --username=acb_replicator --dbname=replication; do
        sleep 2
    done
    mkdir -p /var/lib/postgresql
    chown postgres:postgres /var/lib/postgresql
    printf '%s:5432:replication:acb_replicator:%s\n' "$POSTGRES_UPSTREAM_HOST" \
        "$POSTGRES_REPLICATION_PASSWORD" > /var/lib/postgresql/.pgpass
    chown postgres:postgres /var/lib/postgresql/.pgpass
    chmod 0600 /var/lib/postgresql/.pgpass
    su-exec postgres env \
        PGPASSFILE=/var/lib/postgresql/.pgpass \
        PGSSLMODE=verify-full \
        PGSSLROOTCERT=/run/acb-tls/ca.crt \
        pg_basebackup \
        --host="$POSTGRES_UPSTREAM_HOST" \
        --username=acb_replicator \
        --dbname=dbname=replication \
        --pgdata="$PGDATA" \
        --wal-method=stream \
        --write-recovery-conf \
        --create-slot \
        --slot="$PG_REPLICA_SLOT" \
        --checkpoint=fast
fi

if [ -f "$PGDATA/standby.signal" ]; then
    mkdir -p /var/lib/postgresql
    printf '%s:5432:replication:acb_replicator:%s\n' "$POSTGRES_UPSTREAM_HOST" \
        "$POSTGRES_REPLICATION_PASSWORD" > /var/lib/postgresql/.pgpass
    chown postgres:postgres /var/lib/postgresql/.pgpass
    chmod 0600 /var/lib/postgresql/.pgpass
    auto_conf="$PGDATA/postgresql.auto.conf"
    temp_conf="$auto_conf.tmp"
    if [ -f "$auto_conf" ]; then
        awk '!/^(primary_conninfo|primary_slot_name) =/' "$auto_conf" > "$temp_conf"
    else
        : > "$temp_conf"
    fi
    printf "primary_conninfo = 'host=%s port=5432 user=acb_replicator dbname=replication sslmode=verify-full sslrootcert=/run/acb-tls/ca.crt passfile=/var/lib/postgresql/.pgpass'\n" \
        "$POSTGRES_UPSTREAM_HOST" >> "$temp_conf"
    printf "primary_slot_name = '%s'\n" "$PG_REPLICA_SLOT" >> "$temp_conf"
    chown postgres:postgres "$temp_conf"
    mv "$temp_conf" "$auto_conf"
fi

cp /run/acb-tls/postgres.key /tmp/acb-postgres.key
chown postgres:postgres /tmp/acb-postgres.key
chmod 0600 /tmp/acb-postgres.key
exec docker-entrypoint.sh postgres \
    -c ssl=on \
    -c ssl_cert_file=/run/acb-tls/postgres.crt \
    -c ssl_key_file=/tmp/acb-postgres.key \
    -c ssl_ca_file=/run/acb-tls/ca.crt \
    -c hba_file=/run/acb-tls/pg_hba.conf
