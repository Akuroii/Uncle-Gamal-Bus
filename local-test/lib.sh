#!/usr/bin/env bash
# Tiny test harness. Each test runs SQL as a given role/JWT inside a transaction.
source "$(dirname "${BASH_SOURCE[0]}")/guard.sh"
DB=${DB:-bus}
P="psql -X -q -At -d $DB -v ON_ERROR_STOP=1"
pass=0; fail=0; FAILS=()
OWNER=00000000-0000-0000-0000-0000000000a1
SUP=00000000-0000-0000-0000-0000000000a2
M1=00000000-0000-0000-0000-0000000000b1
M2=00000000-0000-0000-0000-0000000000b2
STR=00000000-0000-0000-0000-0000000000c1
SUP2=00000000-0000-0000-0000-0000000000c2
UNC=00000000-0000-0000-0000-0000000000c3     # Google identity, email NOT confirmed
FORGE=00000000-0000-0000-0000-0000000000c4   # password account, no Google identity
LINK=00000000-0000-0000-0000-0000000000c5    # Google identity with a different email than the account

# run_sql role uid email verified end(rollback|commit) sql
run_sql() {
  local role="$1" uid="$2" email="$3" ver="$4" endw="$5" sql="$6"
  $P 2>&1 <<SQL
begin;
set local role $role;
select set_config('request.jwt.claims', json_build_object('sub', nullif('$uid',''), 'email', '$email', 'role', '$role', 'user_metadata', json_build_object('email_verified', $ver))::text, true) as c \gset
$sql
$endw;
SQL
}

# check name expect role uid email verified end sql
#   expect: ok | err:<regex> | out:<exact last line>
check() {
  local name="$1" expect="$2"; shift 2
  local out rc last
  out=$(run_sql "$@"); rc=$?
  last=$(printf '%s\n' "$out" | grep -v '^$' | tail -1)
  local good=0
  case "$expect" in
    ok)   [ $rc -eq 0 ] && good=1 ;;
    err:*) [ $rc -ne 0 ] && printf '%s' "$out" | grep -Eqi "${expect#err:}" && good=1 ;;
    out:*) [ $rc -eq 0 ] && [ "$last" = "${expect#out:}" ] && good=1 ;;
  esac
  if [ $good -eq 1 ]; then pass=$((pass+1)); echo "PASS  $name"
  else fail=$((fail+1)); FAILS+=("$name"); echo "FAIL  $name  (expected $expect; got rc=$rc: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200))"; fi
}
# run_sql_r / checkr: same as check, plus ROOT sql that runs as the owner role of the connection (setup/clock moves) inside the same transaction
run_sql_r() {
  local role="$1" uid="$2" email="$3" ver="$4" endw="$5" rootsql="$6" sql="$7"
  $P 2>&1 <<SQL
begin;
$rootsql
set local role $role;
select set_config('request.jwt.claims', json_build_object('sub', nullif('$uid',''), 'email', '$email', 'role', '$role', 'user_metadata', json_build_object('email_verified', $ver))::text, true) as c \\gset
$sql
$endw;
SQL
}
checkr() {
  local name="$1" expect="$2"; shift 2
  local out rc last good=0
  out=$(run_sql_r "$@"); rc=$?
  last=$(printf '%s\n' "$out" | grep -v '^$' | tail -1)
  case "$expect" in
    ok)   [ $rc -eq 0 ] && good=1 ;;
    err:*) [ $rc -ne 0 ] && printf '%s' "$out" | grep -Eqi "${expect#err:}" && good=1 ;;
    out:*) [ $rc -eq 0 ] && [ "$last" = "${expect#out:}" ] && good=1 ;;
  esac
  if [ $good -eq 1 ]; then pass=$((pass+1)); echo "PASS  $name"
  else fail=$((fail+1)); FAILS+=("$name"); echo "FAIL  $name  (expected $expect; got rc=$rc: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-240))"; fi
}
as_anon()  { echo "anon '' '' false"; }
summary() { echo; echo "TOTAL: $((pass+fail))  PASS: $pass  FAIL: $fail"; for f in "${FAILS[@]}"; do echo " - $f"; done; [ $fail -eq 0 ]; }
