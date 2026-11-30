#!/usr/bin/env bash
# Local-test guard: refuse to run against anything that is not a local, throwaway PostgreSQL.
# usage: source guard.sh; assert_local <dbname>
assert_local() {
  local db="${1:-postgres}" v info addr marker
  for v in "${PGHOST:-}" "${PGHOSTADDR:-}"; do
    case "$v" in ""|/*|localhost|127.0.0.1|::1) ;;
      *) echo "REFUSING: PGHOST/PGHOSTADDR is not local. These scripts never run on a remote database." >&2; exit 97 ;;
    esac
  done
  [ -z "${PGSERVICE:-}" ] || { echo "REFUSING: PGSERVICE is set." >&2; exit 97; }
  info=$(psql -X -At -d "$db" -c "select coalesce(host(inet_server_addr()), 'socket') || '|' || (select count(*) from pg_roles where rolname in ('supabase_admin','supabase_auth_admin','authenticator'))" 2>/dev/null) \
    || { echo "REFUSING: cannot connect to a local database '$db'." >&2; exit 97; }
  addr="${info%%|*}"; marker="${info##*|}"
  case "$addr" in socket|127.0.0.1|::1) ;; *) echo "REFUSING: server address is not local." >&2; exit 97 ;; esac
  [ "$marker" = "0" ] || { echo "REFUSING: Supabase system roles found. This is not a local throwaway database." >&2; exit 97; }
}
