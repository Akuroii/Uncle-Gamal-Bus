#!/usr/bin/env bash
# usage: fresh_db.sh <dbname>   (creates a clean LOCAL DB: shim + all migrations). Never run against a remote database.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/guard.sh"
db="$1"
assert_local postgres
psql -X -q -d postgres -c "drop database if exists $db" -c "create database $db" >/dev/null
assert_local "$db"
psql -X -q -d "$db" -v ON_ERROR_STOP=1 -f "$here/shim.sql" >/dev/null
for f in "$here"/../supabase/migrations/*.sql; do psql -X -q -d "$db" -v ON_ERROR_STOP=1 -f "$f" >/dev/null; done
