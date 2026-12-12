#!/bin/sh
set -eu

database=acb_operation_db
if ! psql --no-password --dbname=postgres --tuples-only --no-align \
    --command="SELECT 1 FROM pg_database WHERE datname = '$database'" | grep -qx 1; then
    createdb --no-password "$database"
fi

psql --no-password --dbname="$database" --set=ON_ERROR_STOP=1 \
    --command='CREATE EXTENSION IF NOT EXISTS postgis'
