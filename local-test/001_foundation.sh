#!/usr/bin/env bash
cd "$(dirname "$0")"; source ./lib.sh
assert_local "$DB"
root() { $P -c "$1" 2>&1; }
FAC="(select id from public.faculties where name='اقليمي')"

# ---- setup (superuser, committed) ----
$P >/dev/null <<SQL
insert into auth.users (id, email, email_confirmed_at) values
 ('$OWNER','owner@test.local',now()), ('$SUP','sup@test.local',now()), ('$M1','m1@test.local',now()),
 ('$M2','m2@test.local',now()), ('$STR','stranger@test.local',now()), ('$SUP2','sup@test.local',now()),
 ('$UNC','unc@test.local',null), ('$FORGE','forge@test.local',now()), ('$LINK','link@test.local',now());
insert into auth.identities (user_id, provider, identity_data)
 select id, 'google', jsonb_build_object('email', email) from auth.users where id not in ('$UNC','$FORGE','$LINK');
insert into auth.identities (user_id, provider, identity_data) values
 ('$UNC','google','{"email":"unc@test.local"}'), ('$LINK','google','{"email":"someone.else@test.local"}');
insert into public.staff (email, role) values ('owner@test.local','owner'), ('sup@test.local','supervisor'),
 ('unc@test.local','supervisor'), ('forge@test.local','supervisor'), ('link@test.local','supervisor');
insert into public.faculties (name, active) values ('قديمة', false);
SQL

echo "== A. structure"
check "A1 every public table has RLS enabled" "out:0" postgres "" "" false rollback \
 "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity;"
check "A2 anon cannot execute any function in public/app" "out:0" postgres "" "" false rollback \
 "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'EXECUTE');"
check "A3 anon has no privilege on any public table" "out:0" postgres "" "" false rollback \
 "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER');"
check "A4 authenticated has no TRUNCATE/REFERENCES/TRIGGER" "out:0" postgres "" "" false rollback \
 "select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER');"
check "A5 every SECURITY DEFINER function pins search_path" "out:0" postgres "" "" false rollback \
 "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not exists (select 1 from unnest(coalesce(p.proconfig,'{}'::text[])) c where c like 'search_path=%');"
check "A6 settings seeded (16 keys incl. scan lock)" "out:16" postgres "" "" false rollback "select count(*) from public.settings;"
check "A7 faculties seeded (2 active)" "out:2" postgres "" "" false rollback "select count(*) from public.faculties where active;"

echo "== B. anon (visitor)"
for t in faculties settings staff members operating_exceptions audit_log idempotency_keys; do
  check "B anon cannot select $t" "err:permission denied" anon "" "" false rollback "select count(*) from public.$t;"
done
check "B anon cannot insert faculties" "err:permission denied" anon "" "" false rollback "insert into public.faculties(name) values ('x');"
check "B anon cannot call get_public_settings" "err:permission denied" anon "" "" false rollback "select public.get_public_settings();"
check "B anon cannot call register_member" "err:permission denied" anon "" "" false rollback "select public.register_member('Ahmed Ali');"
check "B anon cannot call claim_staff_account" "err:permission denied" anon "" "" false rollback "select public.claim_staff_account();"

echo "== C. signed-in user with no role"
for t in staff settings audit_log members operating_exceptions; do
  check "C stranger sees 0 rows in $t" "out:0" authenticated $STR stranger@test.local true rollback "select count(*) from public.$t;"
done
check "C stranger cannot insert faculties (RLS)" "err:row-level security" authenticated $STR stranger@test.local true rollback "insert into public.faculties(name) values ('x');"
check "C stranger update on settings affects 0 rows" "out:0" authenticated $STR stranger@test.local true rollback \
 "with u as (update public.settings set value='1' where key='one_way_price' returning 1) select count(*) from u;"
check "C stranger cannot claim staff account" "err:no staff invitation" authenticated $STR stranger@test.local true rollback "select public.claim_staff_account();"
check "C register_member rejects 1-char name" "err:members_full_name_check" authenticated $STR stranger@test.local true rollback "select public.register_member('A', null, $FAC);"
check "C register_member rejects bad phone" "err:members_phone_check" authenticated $STR stranger@test.local true rollback "select public.register_member('Ahmed Ali','abc', $FAC);"
check "C register_member requires a faculty" "err:active faculty is required" authenticated $STR stranger@test.local true rollback "select public.register_member('Ahmed Ali');"
check "C register_member rejects an inactive faculty" "err:active faculty is required" authenticated $STR stranger@test.local true rollback "select public.register_member('Ahmed Ali', null, (select id from public.faculties where not active));"
check "C register_member rejects an unknown faculty" "err:active faculty is required" authenticated $STR stranger@test.local true rollback "select public.register_member('Ahmed Ali', null, gen_random_uuid());"

echo "== D. members"
check "D M1 registers" "ok" authenticated $M1 m1@test.local true commit "select public.register_member('Member One','010 1234-5678', $FAC);"
check "D M1 register is idempotent (same row, no duplicate)" "out:1" authenticated $M1 m1@test.local true commit \
 "select public.register_member('Member One Again'); select count(*) from public.members where auth_user_id='$M1';"
check "D M1 phone normalized" "out:01012345678" authenticated $M1 m1@test.local true rollback "select phone from public.members;"
check "D M2 registers" "ok" authenticated $M2 m2@test.local true commit "select public.register_member('Member Two', null, $FAC);"
check "D M1 sees only own row" "out:1" authenticated $M1 m1@test.local true rollback "select count(*) from public.members;"
check "D M1 sees own name" "out:Member One" authenticated $M1 m1@test.local true rollback "select full_name from public.members;"
check "D M1 can edit own name" "out:1" authenticated $M1 m1@test.local true rollback \
 "with u as (update public.members set full_name='Member Uno' where auth_user_id='$M1' returning 1) select count(*) from u;"
check "D M1 cannot edit M2" "out:0" authenticated $M1 m1@test.local true rollback \
 "with u as (update public.members set full_name='Hacked' where auth_user_id='$M2' returning 1) select count(*) from u;"
check "D M1 cannot change own faculty" "err:permission denied" authenticated $M1 m1@test.local true rollback "update public.members set faculty_id=(select id from public.faculties where name='زراعي');"
check "D M1 cannot change own status" "err:permission denied" authenticated $M1 m1@test.local true rollback "update public.members set status='blocked';"
check "D M1 cannot re-link auth_user_id" "err:permission denied" authenticated $M1 m1@test.local true rollback "update public.members set auth_user_id='$M2';"
check "D M1 cannot insert members directly" "err:permission denied" authenticated $M1 m1@test.local true rollback "insert into public.members(full_name) values ('Fake Person');"
check "D M1 cannot delete members" "err:permission denied" authenticated $M1 m1@test.local true rollback "delete from public.members;"
for t in staff settings audit_log operating_exceptions; do
  check "D M1 sees 0 rows in $t" "out:0" authenticated $M1 m1@test.local true rollback "select count(*) from public.$t;"
done
check "D M1 reads public prices via RPC" "out:90" authenticated $M1 m1@test.local true rollback "select public.get_public_settings()->>'one_way_price';"
check "D RPC does not leak internal settings" "out:f" authenticated $M1 m1@test.local true rollback "select public.get_public_settings() ? 'payment_grace_days';"
check "D M1 cannot read idempotency_keys" "err:permission denied" authenticated $M1 m1@test.local true rollback "select * from public.idempotency_keys;"

echo "== E. staff claim"
check "E unconfirmed Google account cannot claim" "err:verified Google" authenticated $UNC unc@test.local true rollback "select public.claim_staff_account();"
check "E forged user_metadata.email_verified is ignored (no Google identity)" "err:verified Google" authenticated $FORGE forge@test.local true rollback "select public.claim_staff_account();"
check "E Google identity with a different email cannot claim" "err:verified Google" authenticated $LINK link@test.local true rollback "select public.claim_staff_account();"
check "E JWT email claim is not trusted (token says owner@, account is stranger)" "err:verified Google|no staff invitation" authenticated $STR owner@test.local true rollback "select public.claim_staff_account();"
check "E owner claims" "out:owner" authenticated $OWNER owner@test.local true commit "select (public.claim_staff_account()).role;"
check "E supervisor claims" "out:supervisor" authenticated $SUP sup@test.local true commit "select (public.claim_staff_account()).role;"
check "E same row cannot be claimed twice" "err:no staff invitation" authenticated $SUP2 sup@test.local true rollback "select public.claim_staff_account();"
check "E uninvited email cannot claim" "err:no staff invitation" authenticated $STR stranger@test.local true rollback "select public.claim_staff_account();"
check "E claiming is idempotent for the owner of the row" "out:supervisor" authenticated $SUP sup@test.local true rollback "select (public.claim_staff_account()).role;"

echo "== F. supervisor"
check "F supervisor sees 0 members" "out:0" authenticated $SUP sup@test.local true rollback "select count(*) from public.members;"
check "F supervisor reads settings (16)" "out:16" authenticated $SUP sup@test.local true rollback "select count(*) from public.settings;"
check "F supervisor cannot insert faculties" "err:row-level security" authenticated $SUP sup@test.local true rollback "insert into public.faculties(name) values ('x');"
check "F supervisor update on settings affects 0 rows" "out:0" authenticated $SUP sup@test.local true rollback \
 "with u as (update public.settings set value='1' where key='one_way_price' returning 1) select count(*) from u;"
check "F supervisor sees 0 audit rows" "out:0" authenticated $SUP sup@test.local true rollback "select count(*) from public.audit_log;"
check "F supervisor sees only own staff row" "out:1" authenticated $SUP sup@test.local true rollback "select count(*) from public.staff;"
check "F supervisor cannot add staff" "err:row-level security" authenticated $SUP sup@test.local true rollback "insert into public.staff(email, role) values ('x@test.local','supervisor');"
check "F supervisor cannot promote self" "out:0" authenticated $SUP sup@test.local true rollback \
 "with u as (update public.staff set role='owner' where auth_user_id='$SUP' returning 1) select count(*) from u;"
check "F supervisor cannot add operating exception" "err:row-level security" authenticated $SUP sup@test.local true rollback \
 "insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+5,'closed','x');"

echo "== G. owner"
check "G owner adds a faculty and the audit row names the owner" "out:1" authenticated $OWNER owner@test.local true rollback \
 "insert into public.faculties(name) values ('كلية جديدة'); select count(*) from public.audit_log where action='faculties.insert' and actor_id='$OWNER' and actor_role='owner';"
check "G owner sets absence grace to 300" "ok" authenticated $OWNER owner@test.local true rollback "update public.settings set value='300' where key='outbound_absence_grace_minutes';"
check "G absence grace 301 rejected" "err:settings_absence_grace_range" authenticated $OWNER owner@test.local true rollback "update public.settings set value='301' where key='return_absence_grace_minutes';"
check "G absence grace -1 rejected" "err:settings_absence_grace_range" authenticated $OWNER owner@test.local true rollback "update public.settings set value='-1' where key='return_absence_grace_minutes';"
check "G absence grace non-number rejected" "err:settings_absence_grace_range" authenticated $OWNER owner@test.local true rollback "update public.settings set value='\"abc\"' where key='return_absence_grace_minutes';"
check "G settings update stamps updated_by" "out:t" authenticated $OWNER owner@test.local true rollback \
 "update public.settings set value='95' where key='one_way_price'; select updated_by='$OWNER' from public.settings where key='one_way_price';"
check "G owner adds supervisor; email normalized" "out:sup2@test.local" authenticated $OWNER owner@test.local true rollback \
 "insert into public.staff(email, role) values (' Sup2@Test.Local ','supervisor'); select email from public.staff where email like 'sup2%';"
check "G second active owner rejected (no backup owner)" "err:staff_single_active_owner" authenticated $OWNER owner@test.local true rollback \
 "insert into public.staff(email, role) values ('backup@test.local','owner');"
check "G owner cannot deactivate the only owner" "err:cannot be demoted" authenticated $OWNER owner@test.local true rollback "update public.staff set active=false where role='owner';"
check "G owner cannot demote self" "err:cannot be demoted" authenticated $OWNER owner@test.local true rollback "update public.staff set role='supervisor' where role='owner';"
check "G owner sees both members" "out:2" authenticated $OWNER owner@test.local true rollback "select count(*) from public.members;"
check "G owner reads audit log" "out:t" authenticated $OWNER owner@test.local true rollback "select count(*) > 0 from public.audit_log;"
check "G owner cannot UPDATE audit_log" "err:permission denied" authenticated $OWNER owner@test.local true rollback "update public.audit_log set action='x';"
check "G owner cannot DELETE audit_log" "err:permission denied" authenticated $OWNER owner@test.local true rollback "delete from public.audit_log;"
check "G owner adds operating exception" "ok" authenticated $OWNER owner@test.local true commit \
 "insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+3,'closed','عطلة');"
check "G exception reason cannot be blank" "err:operating_exceptions_reason_check" authenticated $OWNER owner@test.local true rollback \
 "insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+4,'closed','  ');"
check "G duplicate exception date rejected" "err:operating_exceptions_date_key" authenticated $OWNER owner@test.local true rollback \
 "insert into public.operating_exceptions(exception_date, kind, reason) values (current_date+3,'extra','dup');"
check "G exception created_by defaults to the owner" "out:t" authenticated $OWNER owner@test.local true rollback \
 "select created_by='$OWNER' from public.operating_exceptions limit 1;"
check "G supervisor cannot delete the exception" "out:0" authenticated $SUP sup@test.local true rollback \
 "with d as (delete from public.operating_exceptions returning 1) select count(*) from d;"
check "G owner duplicate faculty rejected" "err:faculties_name_key" authenticated $OWNER owner@test.local true rollback "insert into public.faculties(name) values ('اقليمي');"
check "G owner cannot delete members or staff" "err:permission denied" authenticated $OWNER owner@test.local true rollback "delete from public.members;"
check "G owner cannot re-link member accounts directly" "err:permission denied" authenticated $OWNER owner@test.local true rollback "update public.members set auth_user_id=null;"

echo "== H. append-only audit_log"
check "H superuser UPDATE blocked by trigger" "err:append-only" postgres "" "" false rollback "update public.audit_log set action='x';"
check "H superuser DELETE blocked by trigger" "err:append-only" postgres "" "" false rollback "delete from public.audit_log;"
check "H superuser TRUNCATE blocked by trigger" "err:append-only" postgres "" "" false rollback "truncate public.audit_log;"
check "H service_role UPDATE blocked" "err:append-only" service_role "" "" false rollback "update public.audit_log set action='x';"
check "H service_role DELETE blocked" "err:append-only" service_role "" "" false rollback "delete from public.audit_log;"

echo "== I. idempotency_keys"
check "I service_role can insert" "ok" service_role "" "" false rollback \
 "insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('$M1',gen_random_uuid(),'create_booking','h','accepted');"
check "I same (actor,key) rejected" "err:duplicate key" service_role "" "" false rollback \
 "insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('$M1','11111111-1111-1111-1111-111111111111','x','h','accepted'); insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('$M1','11111111-1111-1111-1111-111111111111','x','h','accepted');"
check "I bad outcome rejected" "err:idempotency_keys_outcome_check" service_role "" "" false rollback \
 "insert into public.idempotency_keys(actor_id,key,operation,request_hash,outcome) values ('$M1',gen_random_uuid(),'x','h','maybe');"

echo "== J. audit_log keeps no personal data"
check "J no email/phone/name values in members or staff audit rows" "out:0" authenticated $OWNER owner@test.local true rollback \
 "select count(*) from public.audit_log where entity_type in ('members','staff') and (coalesce(before::text,'') || coalesce(after::text,'')) ~ '(@|0101|Member)';"
check "J members insert is audited with an entity id" "out:2" authenticated $OWNER owner@test.local true rollback \
 "select count(*) from public.audit_log where action='members.insert' and entity_id is not null;"
check "J phone change records the field name but not the values" "out:t" postgres "" "" false rollback \
 "update public.members set phone='01099999999' where full_name='Member One'; select changed_fields @> array['phone'] and coalesce(after::text,'') !~ '0109' and coalesce(before::text,'') !~ '0101' from public.audit_log where action='members.update' order by id desc limit 1;"
check "J settings change keeps entity id and the non-personal value change" "out:one_way_price:95" authenticated $OWNER owner@test.local true rollback \
 "update public.settings set value='95' where key='one_way_price'; select entity_id || ':' || (after->>'value') from public.audit_log where action='settings.update' order by id desc limit 1;"

summary
