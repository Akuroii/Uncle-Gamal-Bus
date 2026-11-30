#!/usr/bin/env bash
cd "$(dirname "$0")"; source ./lib.sh
assert_local "$DB"
D0="(now() at time zone 'Africa/Cairo')::date"
SUPID="(select id from public.staff where email='sup@test.local')"
SUP2ID="(select id from public.staff where email='sup2@test.local')"
OLDID="(select id from public.staff where email='old@test.local')"
OWNID="(select id from public.staff where email='owner@test.local')"
TRIP="(select id from public.trips limit 1)"

# ---- setup (superuser, committed) ----
$P >/dev/null <<SQL
insert into auth.users (id, email, email_confirmed_at) values
 ('$OWNER','owner@test.local',now()), ('$SUP','sup@test.local',now()), ('$STR','stranger@test.local',now());
insert into auth.identities (user_id, provider, identity_data)
 select id, 'google', jsonb_build_object('email', email) from auth.users;
insert into public.staff (email, role, active) values ('owner@test.local','owner',true), ('sup@test.local','supervisor',true),
 ('sup2@test.local','supervisor',true), ('old@test.local','supervisor',false);
SQL
check "setup owner claims" "out:owner" authenticated $OWNER owner@test.local true commit "select (public.claim_staff_account()).role;"
check "setup supervisor claims" "out:supervisor" authenticated $SUP sup@test.local true commit "select (public.claim_staff_account()).role;"
check "W1 owner sets weekly_days to every day" "ok" authenticated $OWNER owner@test.local true commit "update public.settings set value='[1,2,3,4,5,6,7]' where key='weekly_days';"

echo "== A. structure (re-run for the new tables)"
check "A1 every public table has RLS enabled" "out:0" postgres "" "" false rollback "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity;"
check "A2 anon cannot execute any function in public/app" "out:0" postgres "" "" false rollback "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'EXECUTE');"
check "A3 anon has no privilege on any public table" "out:0" postgres "" "" false rollback "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER');"
check "A4 authenticated has no TRUNCATE/REFERENCES/TRIGGER" "out:0" postgres "" "" false rollback "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER');"
check "A5 every function in public/app pins search_path" "out:0" postgres "" "" false rollback "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and not exists (select 1 from unnest(coalesce(p.proconfig,'{}'::text[])) c where c like 'search_path=%');"
check "A6 no public sequence is usable by anon/authenticated" "out:0" postgres "" "" false rollback "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace, (values ('anon'),('authenticated')) r(x) where n.nspname='public' and c.relkind='S' and has_sequence_privilege(r.x, c.oid, 'USAGE,SELECT,UPDATE');"
check "A7 Cairo clock helper" "out:t" postgres "" "" false rollback "select app.cairo_today() = (now() at time zone 'Africa/Cairo')::date;"

echo "== W. weekly_days format"
check "W2 string rejected" "err:settings_weekly_days_shape" authenticated $OWNER owner@test.local true rollback "update public.settings set value='\"mon\"' where key='weekly_days';"
check "W3 zero rejected" "err:settings_weekly_days_shape" authenticated $OWNER owner@test.local true rollback "update public.settings set value='[0]' where key='weekly_days';"
check "W4 eight rejected" "err:settings_weekly_days_shape" authenticated $OWNER owner@test.local true rollback "update public.settings set value='[8]' where key='weekly_days';"
check "W5 object rejected" "err:settings_weekly_days_shape" authenticated $OWNER owner@test.local true rollback "update public.settings set value='{\"a\":1}' where key='weekly_days';"
check "W6 empty array accepted" "ok" authenticated $OWNER owner@test.local true rollback "update public.settings set value='[]' where key='weekly_days';"
check "W7 supervisor cannot change weekly_days" "out:0" authenticated $SUP sup@test.local true rollback "with u as (update public.settings set value='[1]' where key='weekly_days' returning 1) select count(*) from u;"

echo "== O. operating_days"
check "O1 every day open: 7 of 7" "out:7" authenticated $STR stranger@test.local true rollback "select count(*) from public.operating_days($D0, $D0 + 6) where is_operating;"
check "O2 weekly_days [1]: exactly one of 7 days" "out:1" authenticated $OWNER owner@test.local true rollback "update public.settings set value='[1]' where key='weekly_days'; select count(*) from public.operating_days($D0, $D0 + 6) where is_operating;"
check "O3 closed exception closes the day" "out:f" authenticated $OWNER owner@test.local true rollback "insert into public.operating_exceptions(exception_date, kind, reason) values ($D0 + 1, 'closed', 'x'); select is_operating from public.operating_days($D0 + 1, $D0 + 1);"
check "O4 extra exception opens a day outside weekly_days" "out:t" authenticated $OWNER owner@test.local true rollback "update public.settings set value='[]' where key='weekly_days'; insert into public.operating_exceptions(exception_date, kind, reason) values ($D0 + 1, 'extra', 'x'); select is_operating from public.operating_days($D0 + 1, $D0 + 1);"
check "O5 reversed range rejected" "err:invalid date range" authenticated $STR stranger@test.local true rollback "select * from public.operating_days($D0 + 3, $D0);"
check "O6 range over 370 days rejected" "err:invalid date range" authenticated $STR stranger@test.local true rollback "select * from public.operating_days($D0, $D0 + 400);"
check "O7 anon cannot call operating_days" "err:permission denied" anon "" "" false rollback "select * from public.operating_days($D0, $D0 + 1);"

echo "== T. create_trip"
check "T1 owner creates tomorrow's trip" "out:scheduled" authenticated $OWNER owner@test.local true commit "select (public.create_trip($D0 + 1, array['10:00','14:00']::time[], array[$SUPID])).status;"
check "T2 depart_time defaults to the setting" "out:07:15:00" authenticated $OWNER owner@test.local true rollback "select depart_time::text from public.trips;"
check "T3 two return slots stored" "out:2" authenticated $OWNER owner@test.local true rollback "select count(*) from public.trip_return_slots;"
check "T4 one supervisor stored" "out:1" authenticated $OWNER owner@test.local true rollback "select count(*) from public.trip_supervisors;"
check "T5 audit names the owner for the trip" "out:1" authenticated $OWNER owner@test.local true rollback "select count(*) from public.audit_log where action='trips.insert' and actor_role='owner' and actor_id='$OWNER';"
check "T6 second trip for the same date rejected" "err:already exists" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 1, array['10:00']::time[], array[$SUPID]);"
check "T7 past date rejected" "err:in the past" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 - 1, array['10:00']::time[], array[$SUPID]);"
check "T8 non-operating day rejected" "err:not an operating day" authenticated $OWNER owner@test.local true rollback "insert into public.operating_exceptions(exception_date, kind, reason) values ($D0 + 2, 'closed', 'x'); select public.create_trip($D0 + 2, array['10:00']::time[], array[$SUPID]);"
check "T9 no supervisor rejected" "err:at least one supervisor" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[]::uuid[]);"
check "T10 no return time rejected" "err:at least one return time" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array[]::time[], array[$SUPID]);"
check "T11 inactive supervisor rejected" "err:active supervisor" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$OLDID]);"
check "T12 the owner cannot be assigned as supervisor" "err:active supervisor" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$OWNID]);"
check "T13 failed creation leaves no trip behind" "out:1" authenticated $OWNER owner@test.local true rollback "select count(*) from public.trips;"
check "T14 explicit depart time accepted" "out:07:30:00" authenticated $OWNER owner@test.local true rollback "select (public.create_trip($D0 + 3, array['10:00']::time[], array[$SUPID], '07:30')).depart_time::text;"
check "T15 supervisor cannot create trips" "err:owner only" authenticated $SUP sup@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$SUPID]);"
check "T16 member/stranger cannot create trips" "err:owner only" authenticated $STR stranger@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$SUPID]);"
check "T17 anon cannot create trips" "err:permission denied" anon "" "" false rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$SUPID]);"
check "T18 duplicate supervisor ids are collapsed" "out:1" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array['10:00']::time[], array[$SUPID, $SUPID]); select count(*) from public.trip_supervisors where trip_id=(select id from public.trips where trip_date=$D0 + 3);"
check "T19 duplicate return times rejected" "err:trip_return_slots_unique" authenticated $OWNER owner@test.local true rollback "select public.create_trip($D0 + 3, array['10:00','10:00']::time[], array[$SUPID]);"

echo "== R. access and last-child protection"
check "R1 supervisor sees the trip" "out:1" authenticated $SUP sup@test.local true rollback "select count(*) from public.trips;"
check "R2 supervisor sees slots and assignments" "out:3" authenticated $SUP sup@test.local true rollback "select (select count(*) from public.trip_return_slots) + (select count(*) from public.trip_supervisors);"
check "R3 stranger sees nothing" "out:0" authenticated $STR stranger@test.local true rollback "select (select count(*) from public.trips) + (select count(*) from public.trip_return_slots) + (select count(*) from public.trip_supervisors);"
check "R4 supervisor cannot add a slot (RLS)" "err:row-level security" authenticated $SUP sup@test.local true rollback "insert into public.trip_return_slots(trip_id, return_time) values ($TRIP, '16:00');"
check "R5 owner cannot insert trips directly" "err:permission denied" authenticated $OWNER owner@test.local true rollback "insert into public.trips(trip_date, depart_time) values ($D0 + 5, '07:15');"
check "R6 owner cannot update trips" "err:permission denied" authenticated $OWNER owner@test.local true rollback "update public.trips set status='cancelled';"
check "R7 owner cannot delete trips" "err:permission denied" authenticated $OWNER owner@test.local true rollback "delete from public.trips;"
check "R8 owner adds a slot" "ok" authenticated $OWNER owner@test.local true rollback "insert into public.trip_return_slots(trip_id, return_time) values ($TRIP, '16:00');"
check "R9 owner cannot remove the last supervisor" "err:at least one supervisor" authenticated $OWNER owner@test.local true rollback "delete from public.trip_supervisors;"
check "R10 owner swaps supervisors (add second, remove first)" "out:1" authenticated $OWNER owner@test.local true rollback "insert into public.trip_supervisors(trip_id, staff_id) values ($TRIP, $SUP2ID); delete from public.trip_supervisors where staff_id=$SUPID; select count(*) from public.trip_supervisors;"
check "R11 owner cannot remove the last return slot" "err:at least one return time" authenticated $OWNER owner@test.local true rollback "delete from public.trip_return_slots where return_time='10:00'; delete from public.trip_return_slots where return_time='14:00';"
check "R12 direct insert of an inactive supervisor rejected" "err:active supervisor" authenticated $OWNER owner@test.local true rollback "insert into public.trip_supervisors(trip_id, staff_id) values ($TRIP, $OLDID);"
check "R13 supervisor cannot delete assignments" "out:0" authenticated $SUP sup@test.local true rollback "with d as (delete from public.trip_supervisors returning 1) select count(*) from d;"
check "R14 supervisor audit entity id is the trip id" "out:1" authenticated $OWNER owner@test.local true rollback "select count(*) from public.audit_log where action='trip_supervisors.insert' and entity_id=(select id::text from public.trips);"

summary
