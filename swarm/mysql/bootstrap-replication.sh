#!/bin/sh
set -eu

: "${MYSQL_ROOT_PASSWORD:?Set MYSQL_ROOT_PASSWORD}"
: "${MYSQL_REPLICATION_PASSWORD:?Set MYSQL_REPLICATION_PASSWORD}"
: "${BOOTSTRAP_CONFIRM_EMPTY_REPLICAS:?Set to YES only for new empty replica volumes}"

if [ "$BOOTSTRAP_CONFIRM_EMPTY_REPLICAS" != "YES" ]; then
    echo "Refusing to overwrite replicas without explicit confirmation" >&2
    exit 1
fi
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
    status=$(mysql_cmd "$host" -Nse "SHOW REPLICA STATUS" 2>/dev/null || true)
    if [ -n "$status" ]; then
        echo "$host already has replication configured; skipping seed"
        continue
    fi
    database_count=$(mysql_cmd "$host" -Nse \
        "SELECT COUNT(*) FROM information_schema.schemata
         WHERE schema_name NOT IN ('information_schema','mysql','performance_schema','sys')")
    case "$database_count" in
        ""|*[!0-9]*)
            echo "Could not verify that $host has no application databases" >&2
            exit 1
            ;;
        0) ;;
        *)
            echo "$host contains application databases without replication; refusing to reseed" >&2
            exit 1
            ;;
    esac
    mysql_cmd "$host" -e "SET GLOBAL super_read_only=OFF; SET GLOBAL read_only=OFF"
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
done
