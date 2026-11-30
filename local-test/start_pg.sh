#!/usr/bin/env bash
# The sandbox may stop background services between calls: start Postgres if it is not running.
pg_isready -q 2>/dev/null || { pg_ctlcluster 16 main start 2>/dev/null || service postgresql start >/dev/null 2>&1; }
for i in $(seq 1 20); do pg_isready -q && exit 0; sleep 1; done
echo "postgres did not start" >&2; exit 1
