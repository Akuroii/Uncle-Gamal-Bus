-- RUN ONLY ON THE DISPOSABLE TEST PROJECT through execute_sql. One transaction that ends with an exception, so nothing persists.
create function pg_temp.chk(p_name text, p_expect text, p_role text, p_key text, p_email text, p_ver boolean, p_commit boolean, p_pre text, p_query text)
returns text language plpgsql as $f$
declare v_uid text; v_res text; v_err text; v_ok boolean := false; v_state text;
begin
  v_uid := case p_key when 'O' then '00000000-0000-0000-0000-0000000000a1' when 'S' then '00000000-0000-0000-0000-0000000000a2'
    when '1' then '00000000-0000-0000-0000-0000000000b1' when '2' then '00000000-0000-0000-0000-0000000000b2'
    when 'X' then '00000000-0000-0000-0000-0000000000c1' when 'T' then '00000000-0000-0000-0000-0000000000c2'
    when 'U' then '00000000-0000-0000-0000-0000000000c3' when 'F' then '00000000-0000-0000-0000-0000000000c4'
    when 'L' then '00000000-0000-0000-0000-0000000000c5' else '' end;
  begin
    perform set_config('request.jwt.claims', json_build_object('sub', nullif(v_uid,''), 'email', p_email, 'role', p_role,
            'user_metadata', json_build_object('email_verified', p_ver))::text, true);
    if p_role <> 'postgres' then perform set_config('role', p_role, true); end if;
    if p_pre is not null then execute p_pre; end if;
    if p_query is not null then execute p_query into v_res; v_res := case v_res when 'true' then 't' when 'false' then 'f' else v_res end; end if;
    if p_commit then execute 'reset role'; return case when p_expect = 'ok' or (p_expect like 'out:%' and v_res = substr(p_expect,5)) then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||coalesce(v_res,'') end; end if;
    raise exception using errcode = 'P9999', message = coalesce(v_res, '');
  exception when others then
    v_state := sqlstate; v_err := sqlerrm;
  end;
  if v_state = 'P9999' then
    v_ok := p_expect = 'ok' or (p_expect like 'out:%' and v_err = substr(p_expect, 5));
    return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||v_err end;
  end if;
  v_ok := p_expect like 'err:%' and v_err ~* substr(p_expect, 5);
  return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got err:'||left(v_err,160) end;
end $f$;

do $do$
declare r record; res text; rep text := ''; npass int := 0; nfail int := 0;
begin
  insert into auth.users (id, email, email_confirmed_at) values
   ('00000000-0000-0000-0000-0000000000a1','owner@test.local',now()), ('00000000-0000-0000-0000-0000000000a2','sup@test.local',now()),
   ('00000000-0000-0000-0000-0000000000c1','stranger@test.local',now());
  insert into auth.identities (user_id, provider, provider_id, identity_data)
   select id, 'google', id::text, jsonb_build_object('email', email) from auth.users;
  insert into public.staff (email, role, active) values ('owner@test.local','owner',true), ('sup@test.local','supervisor',true),
   ('sup2@test.local','supervisor',true), ('old@test.local','supervisor',false);
  for r in select * from (values
(1,$q$setup owner claims$q$,$q$out:owner$q$,'authenticated','O',$q$owner@test.local$q$,true,true,null,$q$select (public.claim_staff_account()).role$q$),
(2,$q$setup supervisor claims$q$,$q$out:supervisor$q$,'authenticated','S',$q$sup@test.local$q$,true,true,null,$q$select (public.claim_staff_account()).role$q$),
(3,$q$W1 owner sets weekly_days to every day$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,true,$q$update public.settings set value='[1,2,3,4,5,6,7]' where key='weekly_days'$q$,null),
(4,$q$A1 every public table has RLS enabled$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity$q$),
(5,$q$A2 anon cannot execute any function in public/app$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'EXECUTE')$q$),
(6,$q$A3 anon has no privilege on any public table$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')$q$),
(7,$q$A4 authenticated has no TRUNCATE/REFERENCES/TRIGGER$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER')$q$),
(8,$q$A5 every function in public/app pins search_path$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and not exists (select 1 from unnest(coalesce(p.proconfig,'{}'::text[])) c where c like 'search_path=%')$q$),
(9,$q$A6 no public sequence is usable by anon/authenticated$q$,$q$out:0$q$,'postgres','',$q$$q$,true,false,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace, (values ('anon'),('authenticated')) r(x) where n.nspname='public' and c.relkind='S' and has_sequence_privilege(r.x, c.oid, 'USAGE,SELECT,UPDATE')$q$),
(10,$q$A7 Cairo clock helper$q$,$q$out:t$q$,'postgres','',$q$$q$,true,false,null,$q$select app.cairo_today() = (now() at time zone 'Africa/Cairo')::date$q$),
(11,$q$W2 string rejected$q$,$q$err:settings_weekly_days_shape$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='"mon"' where key='weekly_days'$q$,null),
(12,$q$W3 zero rejected$q$,$q$err:settings_weekly_days_shape$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='[0]' where key='weekly_days'$q$,null),
(13,$q$W4 eight rejected$q$,$q$err:settings_weekly_days_shape$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='[8]' where key='weekly_days'$q$,null),
(14,$q$W5 object rejected$q$,$q$err:settings_weekly_days_shape$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='{"a":1}' where key='weekly_days'$q$,null),
(15,$q$W6 empty array accepted$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='[]' where key='weekly_days'$q$,null),
(16,$q$W7 supervisor cannot change weekly_days$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$with u as (update public.settings set value='[1]' where key='weekly_days' returning 1) select count(*) from u$q$),
(17,$q$O1 every day open: 7 of 7$q$,$q$out:7$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select count(*) from public.operating_days((now() at time zone 'Africa/Cairo')::date, (now() at time zone 'Africa/Cairo')::date + 6) where is_operating$q$),
(18,$q$O2 weekly_days [1]: exactly one of 7 days$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='[1]' where key='weekly_days'$q$,$q$select count(*) from public.operating_days((now() at time zone 'Africa/Cairo')::date, (now() at time zone 'Africa/Cairo')::date + 6) where is_operating$q$),
(19,$q$O3 closed exception closes the day$q$,$q$out:f$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.operating_exceptions(exception_date, kind, reason) values ((now() at time zone 'Africa/Cairo')::date + 1, 'closed', 'x')$q$,$q$select is_operating from public.operating_days((now() at time zone 'Africa/Cairo')::date + 1, (now() at time zone 'Africa/Cairo')::date + 1)$q$),
(20,$q$O4 extra exception opens a day outside weekly_days$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.settings set value='[]' where key='weekly_days'; insert into public.operating_exceptions(exception_date, kind, reason) values ((now() at time zone 'Africa/Cairo')::date + 1, 'extra', 'x')$q$,$q$select is_operating from public.operating_days((now() at time zone 'Africa/Cairo')::date + 1, (now() at time zone 'Africa/Cairo')::date + 1)$q$),
(21,$q$O5 reversed range rejected$q$,$q$err:invalid date range$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select * from public.operating_days((now() at time zone 'Africa/Cairo')::date + 3, (now() at time zone 'Africa/Cairo')::date)$q$),
(22,$q$O6 range over 370 days rejected$q$,$q$err:invalid date range$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select * from public.operating_days((now() at time zone 'Africa/Cairo')::date, (now() at time zone 'Africa/Cairo')::date + 400)$q$),
(23,$q$O7 anon cannot call operating_days$q$,$q$err:permission denied$q$,'anon','',$q$$q$,true,false,null,$q$select * from public.operating_days((now() at time zone 'Africa/Cairo')::date, (now() at time zone 'Africa/Cairo')::date + 1)$q$),
(24,$q$T1 owner creates tomorrow's trip$q$,$q$out:open$q$,'authenticated','O',$q$owner@test.local$q$,true,true,null,$q$select (public.create_trip((now() at time zone 'Africa/Cairo')::date + 1, array['10:00','14:00']::time[], array[(select id from public.staff where email='sup@test.local')])).status$q$),
(25,$q$T2 depart_time defaults to the setting$q$,$q$out:07:15:00$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select depart_time::text from public.trips$q$),
(26,$q$T3 two return slots stored$q$,$q$out:2$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.trip_return_slots$q$),
(27,$q$T4 one supervisor stored$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.trip_supervisors$q$),
(28,$q$T5 audit names the owner for the trip$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.audit_log where action='trips.insert' and actor_role='owner' and actor_id='00000000-0000-0000-0000-0000000000a1'$q$),
(29,$q$T6 second trip for the same date rejected$q$,$q$err:already exists$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 1, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(30,$q$T7 past date rejected$q$,$q$err:in the past$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date - 1, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(31,$q$T8 non-operating day rejected$q$,$q$err:not an operating day$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.operating_exceptions(exception_date, kind, reason) values ((now() at time zone 'Africa/Cairo')::date + 2, 'closed', 'x')$q$,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 2, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(32,$q$T9 no supervisor rejected$q$,$q$err:at least one supervisor$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[]::uuid[])$q$),
(33,$q$T10 no return time rejected$q$,$q$err:at least one return time$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array[]::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(34,$q$T11 inactive supervisor rejected$q$,$q$err:active supervisor$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='old@test.local')])$q$),
(35,$q$T12 the owner cannot be assigned as supervisor$q$,$q$err:active supervisor$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='owner@test.local')])$q$),
(36,$q$T13 failed creation leaves no trip behind$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.trips$q$),
(37,$q$T14 explicit depart time accepted$q$,$q$out:07:30:00$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select (public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')], '07:30')).depart_time::text$q$),
(38,$q$T15 supervisor cannot create trips$q$,$q$err:owner only$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(39,$q$T16 member/stranger cannot create trips$q$,$q$err:owner only$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(40,$q$T17 anon cannot create trips$q$,$q$err:permission denied$q$,'anon','',$q$$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(41,$q$T18 duplicate supervisor ids are collapsed$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00']::time[], array[(select id from public.staff where email='sup@test.local'), (select id from public.staff where email='sup@test.local')])$q$,$q$select count(*) from public.trip_supervisors where trip_id=(select id from public.trips where trip_date=(now() at time zone 'Africa/Cairo')::date + 3)$q$),
(42,$q$T19 duplicate return times rejected$q$,$q$err:trip_return_slots_unique$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select public.create_trip((now() at time zone 'Africa/Cairo')::date + 3, array['10:00','10:00']::time[], array[(select id from public.staff where email='sup@test.local')])$q$),
(43,$q$R1 supervisor sees the trip$q$,$q$out:1$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select count(*) from public.trips$q$),
(44,$q$R2 supervisor sees slots and assignments$q$,$q$out:3$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$select (select count(*) from public.trip_return_slots) + (select count(*) from public.trip_supervisors)$q$),
(45,$q$R3 stranger sees nothing$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,true,false,null,$q$select (select count(*) from public.trips) + (select count(*) from public.trip_return_slots) + (select count(*) from public.trip_supervisors)$q$),
(46,$q$R4 supervisor cannot add a slot (RLS)$q$,$q$err:row-level security$q$,'authenticated','S',$q$sup@test.local$q$,true,false,$q$insert into public.trip_return_slots(trip_id, return_time) values ((select id from public.trips limit 1), '16:00')$q$,null),
(47,$q$R5 owner cannot insert trips directly$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.trips(trip_date, depart_time) values ((now() at time zone 'Africa/Cairo')::date + 5, '07:15')$q$,null),
(48,$q$R6 owner cannot update trips$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$update public.trips set status='cancelled'$q$,null),
(49,$q$R7 owner cannot delete trips$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$delete from public.trips$q$,null),
(50,$q$R8 owner adds a slot$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.trip_return_slots(trip_id, return_time) values ((select id from public.trips limit 1), '16:00')$q$,null),
(51,$q$R9 owner cannot remove the last supervisor$q$,$q$err:at least one supervisor$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$delete from public.trip_supervisors$q$,null),
(52,$q$R10 owner swaps supervisors (add second, remove first)$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.trip_supervisors(trip_id, staff_id) values ((select id from public.trips limit 1), (select id from public.staff where email='sup2@test.local')); delete from public.trip_supervisors where staff_id=(select id from public.staff where email='sup@test.local')$q$,$q$select count(*) from public.trip_supervisors$q$),
(53,$q$R11 owner cannot remove the last return slot$q$,$q$err:at least one return time$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$delete from public.trip_return_slots where return_time='10:00'; delete from public.trip_return_slots where return_time='14:00'$q$,null),
(54,$q$R12 direct insert of an inactive supervisor rejected$q$,$q$err:active supervisor$q$,'authenticated','O',$q$owner@test.local$q$,true,false,$q$insert into public.trip_supervisors(trip_id, staff_id) values ((select id from public.trips limit 1), (select id from public.staff where email='old@test.local'))$q$,null),
(55,$q$R13 supervisor cannot delete assignments$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,true,false,null,$q$with d as (delete from public.trip_supervisors returning 1) select count(*) from d$q$),
(56,$q$R14 supervisor audit entity id is the trip id$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,true,false,null,$q$select count(*) from public.audit_log where action='trip_supervisors.insert' and entity_id=(select id::text from public.trips)$q$)
  ) v(n,name,expect,role,key,email,ver,commit,pre,query) order by n loop
    res := pg_temp.chk(r.name, r.expect, r.role, r.key, r.email, r.ver, r.commit, r.pre, r.query);
    if res = 'PASS' then npass := npass + 1; else nfail := nfail + 1; rep := rep || res || E'\n'; end if;
  end loop;
  raise exception E'TOTAL: %  PASS: %  FAIL: %\n%', npass+nfail, npass, nfail, rep;
end $do$;