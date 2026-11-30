#!/usr/bin/env bash
# LOCAL ONLY. Parallel sessions against the DB left by 003_slice1.sh (trip D has no bookings yet).
cd "$(dirname "$0")"; source ./lib.sh
assert_local "$DB"
SUP2=00000000-0000-0000-0000-0000000000a3; M3=00000000-0000-0000-0000-0000000000b3
pass=0; fail=0
ok() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "PASS  $1"; else fail=$((fail+1)); echo "FAIL  $1  (expected '$3', got '$2')"; fi; }
sess() { # uid email sql
  psql -X -q -At -d "$DB" <<SQL 2>&1 | grep -v '^$' | tail -1
begin;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"$1","email":"$2","role":"authenticated"}', true) \\gset
$3
commit;
SQL
}
Q() { psql -X -q -At -d "$DB" -c "$1"; }
TD="(select id from public.trips where trip_date=(now() at time zone 'Africa/Cairo')::date + 4)"
SD="(select id from public.trip_return_slots where trip_id=$TD limit 1)"

# 1. ten parallel requests, SAME key, one member -> one booking, every call answers ok
rm -f /tmp/par.*; for i in $(seq 1 10); do sess $M1 m1@test.local "select (public.create_booking($TD,'round_trip',$SD,'00000000-0000-0000-0000-000000000501')->>'ok');" > /tmp/par.$i & done; wait
ok "same key x10: one booking" "$(Q "select count(*) from public.bookings where trip_id=$TD and member_id=(select id from public.members where full_name='Member One')")" "1"
ok "same key x10: every answer ok=true" "$(cat /tmp/par.* | sort | uniq -c | tr -s ' \n' ' ')" " 10 true "
ok "same key x10: one charge" "$(Q "select count(*) from public.booking_charges c join public.bookings b on b.id=c.booking_id where b.trip_id=$TD and b.member_id=(select id from public.members where full_name='Member One')")" "1"
ok "same key x10: one idempotency row" "$(Q "select count(*) from public.idempotency_keys where key='00000000-0000-0000-0000-000000000501'")" "1"

# 2. ten parallel requests, DIFFERENT keys, one member -> still one booking
rm -f /tmp/par.*; for i in $(seq 1 10); do sess $M2 m2@test.local "select (public.create_booking($TD,'one_way',null,'00000000-0000-0000-0000-0000000006$(printf %02d $i)')->>'code');" > /tmp/par.$i & done; wait
ok "different keys x10: one booking" "$(Q "select count(*) from public.bookings where trip_id=$TD and member_id=(select id from public.members where full_name='Member Two') and status='booked'")" "1"
ok "different keys x10: 1 booked, 9 already_booked" "$(cat /tmp/par.* | sort | uniq -c | tr -s ' \n' ' ')" " 9 already_booked 1 booked "
ok "different keys x10: one charge" "$(Q "select count(*) from public.booking_charges c join public.bookings b on b.id=c.booking_id where b.trip_id=$TD and b.member_id=(select id from public.members where full_name='Member Two')")" "1"

# 3. two supervisors, five scans each, same QR -> one event
TOK=$(Q "select tt.tok('Member One', 4)")
rm -f /tmp/par.*; for i in 1 2 3 4 5; do
  sess $SUP2 sup2@test.local "select public.record_attendance($TD,'qr','$TOK','outbound','00000000-0000-0000-0000-0000000007$(printf %02d $i)')->>'result';" > /tmp/par.a$i &
  sess $OWNER owner@test.local "select public.record_attendance($TD,'qr','$TOK','outbound','00000000-0000-0000-0000-0000000008$(printf %02d $i)')->>'result';" > /tmp/par.b$i &
done; wait
ok "10 scans of one QR: one event" "$(Q "select count(*) from public.attendance_events where trip_id=$TD and direction='outbound'")" "1"
ok "10 scans of one QR: 1 accepted, 9 duplicate" "$(cat /tmp/par.* | sort | uniq -c | tr -s ' \n' ' ')" " 1 accepted 9 duplicate "

# 4. cancel the trip while 10 members' sessions keep booking -> nothing stays booked afterwards
rm -f /tmp/par.*
for i in 1 2 3 4 5 6; do sess $M3 m3@test.local "select (public.create_booking($TD,'one_way',null,'00000000-0000-0000-0000-0000000009$(printf %02d $i)')->>'code');" > /tmp/par.m$i & done
sess $OWNER owner@test.local "select public.cancel_trip($TD,'race test')->>'code';" > /tmp/par.owner &
wait
ok "cancel racing bookings: no live booking left on the cancelled trip" "$(Q "select count(*) from public.bookings where trip_id=$TD and status='booked'")" "0"
ok "cancel racing bookings: trip is cancelled" "$(Q "select status from public.trips where id=$TD")" "cancelled"
echo; echo "CONCURRENCY: PASS $pass FAIL $fail"
