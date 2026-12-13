#!/bin/sh
set -eu

: "${MYSQL_ROOT_PASSWORD:?Set MYSQL_ROOT_PASSWORD}"
: "${MYSQL_REPLICATION_PASSWORD:?Set MYSQL_REPLICATION_PASSWORD}"

case "$MYSQL_REPLICATION_PASSWORD" in
    ""|*[!A-Za-z0-9_-]*)
        echo "MYSQL_REPLICATION_PASSWORD must use only letters, digits, _ or -" >&2
        exit 1
        ;;
esac
if [ "${#MYSQL_REPLICATION_PASSWORD}" -gt 32 ]; then
    echo "MYSQL_REPLICATION_PASSWORD must be at most 32 characters" >&2
    exit 1
fi

mysql_cmd() {
    host=$1
    shift
    mysql --connect-timeout=5 --ssl-mode=VERIFY_IDENTITY \
        --ssl-ca=/run/acb-tls/ca.crt -h "$host" -uroot \
        --password="$MYSQL_ROOT_PASSWORD" "$@"
}

replica_status() {
    mysql_cmd "$1" -e "SHOW REPLICA STATUS\G" 2>/dev/null || true
}

replica_field() {
    status=$1
    field=$2
    printf '%s\n' "$status" | sed -n "s/^[[:space:]]*${field}: //p" | head -n 1
}

wait_for_replication() {
    host=$1
    attempt=0
    status=$(replica_status "$host")
    while [ "$attempt" -lt 60 ]; do
        status=$(replica_status "$host")
        io=$(replica_field "$status" "Replica_IO_Running")
        sql=$(replica_field "$status" "Replica_SQL_Running")
        lag=$(replica_field "$status" "Seconds_Behind_Source")
        if [ "$io" = "Yes" ] && [ "$sql" = "Yes" ] && \
           { [ -z "$lag" ] || [ "$lag" = "NULL" ] || [ "$lag" = "0" ]; }; then
            echo "$host: replicacion activa"
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 1
    done
    echo "$host: la replicacion no quedo activa" >&2
    printf '%s\n' "$status" >&2
    return 1
}

ensure_replication_running() {
    host=$1
    status=$(replica_status "$host")
    io=$(replica_field "$status" "Replica_IO_Running")
    sql=$(replica_field "$status" "Replica_SQL_Running")
    if [ "$io" != "Yes" ] || [ "$sql" != "Yes" ]; then
        echo "$host: replicacion configurada pero inactiva; intentando iniciarla"
        mysql_cmd "$host" -e "START REPLICA" 2>/dev/null || true
    fi
    wait_for_replication "$host"
}

seed_replica() {
    host=$1
    echo "$host: replica vacia; sembrando desde acb_mysql_db"
    # La replica pudo ejecutar GTIDs propios al crear bases vacias en el pasado.
    # Se limpian antes de importar el dump para que GTID_PURGED no entre en conflicto.
    mysql_cmd "$host" -e \
        "SET GLOBAL super_read_only=OFF; SET GLOBAL read_only=OFF; RESET MASTER;"

    dump=/tmp/acb-mysql-replica.sql
    trap 'rm -f "$dump"' EXIT HUP INT TERM
    mysqldump --ssl-mode=VERIFY_IDENTITY \
        --ssl-ca=/run/acb-tls/ca.crt -h acb_mysql_db -uroot \
        --password="$MYSQL_ROOT_PASSWORD" --all-databases \
        --single-transaction --set-gtid-purged=ON --routines --events --triggers \
        > "$dump"
    mysql --connect-timeout=5 --ssl-mode=VERIFY_IDENTITY \
            --ssl-ca=/run/acb-tls/ca.crt -h "$host" -uroot \
            --password="$MYSQL_ROOT_PASSWORD" < "$dump"
    rm -f "$dump"
    trap - EXIT HUP INT TERM

    # Crear las bases de aplicacion antes de que arranquen los microservicios.
    # SQL_LOG_BIN=0 evita generar GTIDs locales en la replica.
    mysql_cmd "$host" -e \
        "SET SESSION SQL_LOG_BIN=0;
         CREATE DATABASE IF NOT EXISTS acb_users_db;
         CREATE DATABASE IF NOT EXISTS acb_routes_db;
         CREATE DATABASE IF NOT EXISTS acb_auth_db;"

    mysql_cmd "$host" -e \
        "CHANGE REPLICATION SOURCE TO
           SOURCE_HOST='acb_mysql_db',
           SOURCE_PORT=3306,
           SOURCE_USER='replicator',
           SOURCE_PASSWORD='$MYSQL_REPLICATION_PASSWORD',
           SOURCE_AUTO_POSITION=1,
           SOURCE_SSL=1,
           SOURCE_SSL_CA='/run/acb-tls/ca.crt',
           SOURCE_SSL_VERIFY_SERVER_CERT=1;
         START REPLICA;
         SET PERSIST read_only=ON;
         SET PERSIST super_read_only=ON;"
    wait_for_replication "$host"
}

for host in acb_mysql_db acb_mysql_replica_1 acb_mysql_replica_2; do
    until mysql_cmd "$host" -e "SELECT 1" >/dev/null 2>&1; do
        sleep 2
    done
done

mysql_cmd acb_mysql_db -e \
    "CREATE USER IF NOT EXISTS 'replicator'@'%' IDENTIFIED BY '$MYSQL_REPLICATION_PASSWORD';
     ALTER USER 'replicator'@'%' IDENTIFIED BY '$MYSQL_REPLICATION_PASSWORD';
     GRANT REPLICATION SLAVE ON *.* TO 'replicator'@'%';"

for host in acb_mysql_replica_1 acb_mysql_replica_2; do
    status=$(replica_status "$host")
    if [ -n "$status" ]; then
        echo "$host: replicacion ya configurada; verificando"
        ensure_replication_running "$host"
        continue
    fi

    table_count=$(mysql_cmd "$host" -Nse \
        "SELECT COUNT(*) FROM information_schema.tables
         WHERE table_schema NOT IN ('information_schema','mysql','performance_schema','sys')")
    case "$table_count" in
        ""|*[!0-9]*)
            echo "$host: no se pudo verificar si tiene tablas de aplicacion" >&2
            exit 1
            ;;
        0)
            seed_replica "$host"
            ;;
        *)
            echo "$host: contiene $table_count tablas de aplicacion sin replicacion; no se sobrescribe" >&2
            echo "Revisa manualmente o recrea el volumen de la replica." >&2
            exit 1
            ;;
    esac
done

echo "Bootstrap de replicacion MySQL completado"
