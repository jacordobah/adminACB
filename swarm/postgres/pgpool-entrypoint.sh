#!/bin/sh
set -eu

password="$(cat /run/secrets/acb_pg_superuser_password)"
if [ -z "$password" ]; then
    echo "The PostgreSQL application password must not be empty" >&2
    exit 64
fi

mkdir -p /run/acb-pgpool
cp /run/secrets/acb_pg_tls_cert /run/acb-pgpool/postgres.crt
cp /run/secrets/acb_pg_tls_key /run/acb-pgpool/postgres.key
cp /run/secrets/acb_pg_tls_ca /run/acb-pgpool/ca.crt
chown pgpool:pgpool /run/acb-pgpool/*
chmod 0644 /run/acb-pgpool/postgres.crt /run/acb-pgpool/ca.crt
chmod 0600 /run/acb-pgpool/postgres.key
printf 'postgres:TEXT:%s\n' "$password" > /run/acb-pgpool/pool_passwd
chown pgpool:pgpool /run/acb-pgpool/pool_passwd
chmod 0600 /run/acb-pgpool/pool_passwd
unset password

write_config() {
    sed \
        -e "s/@WEIGHT0@/$1/g" \
        -e "s/@WEIGHT1@/$2/g" \
        -e "s/@WEIGHT2@/$3/g" \
        /etc/acb-pgpool/pgpool.conf.template > /run/acb-pgpool/pgpool.conf.next
    chown pgpool:pgpool /run/acb-pgpool/pgpool.conf.next
    chmod 0640 /run/acb-pgpool/pgpool.conf.next
    mv /run/acb-pgpool/pgpool.conf.next /run/acb-pgpool/pgpool.conf
}

read_topology() {
    leader=-1
    replicas=""
    count=0
    index=0
    for member in patroni1 patroni2 patroni3; do
        if curl --silent --show-error --fail --max-time 2 \
            "http://${member}:8008/primary" >/dev/null 2>&1; then
            leader=$index
            count=$((count + 1))
        elif curl --silent --show-error --fail --max-time 2 \
            "http://${member}:8008/replica" >/dev/null 2>&1; then
            replicas="${replicas}${index}"
        fi
        index=$((index + 1))
    done
    [ "$count" -eq 1 ]
}

echo "Waiting for Patroni to report exactly one primary"
until read_topology; do
    sleep 5
done

set_weights() {
    w0=0
    w1=0
    w2=0
    for replica in $(printf '%s' "$replicas" | fold -w1); do
        case "$replica" in
            0) w0=1 ;;
            1) w1=1 ;;
            2) w2=1 ;;
        esac
    done
    case "$leader" in
        0) if [ "$w1$w2" = "00" ]; then w0=1; fi ;;
        1) if [ "$w0$w2" = "00" ]; then w1=1; fi ;;
        2) if [ "$w0$w1" = "00" ]; then w2=1; fi ;;
    esac
    write_config "$w0" "$w1" "$w2"
}

set_weights
gosu pgpool /usr/sbin/pgpool -n -f /run/acb-pgpool/pgpool.conf &
pool_pid=$!
trap 'kill "$pool_pid" 2>/dev/null || true; wait "$pool_pid" 2>/dev/null || true' INT TERM

last_topology="$leader:$replicas"
while kill -0 "$pool_pid" 2>/dev/null; do
    sleep 5
    if read_topology; then
        topology="$leader:$replicas"
        if [ "$topology" != "$last_topology" ]; then
            set_weights
            kill -HUP "$pool_pid"
            last_topology="$topology"
            echo "Updated Pgpool read weights for Patroni topology $topology"
        fi
    else
        # With no elected primary, do not route reads to a stale former leader.
        if [ "$last_topology" != "no-primary" ]; then
            write_config 0 0 0
            kill -HUP "$pool_pid"
            last_topology=no-primary
        fi
    fi
done

wait "$pool_pid"
