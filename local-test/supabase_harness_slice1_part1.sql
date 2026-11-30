-- RUN ONLY ON THE DISPOSABLE TEST PROJECT through execute_sql. One transaction that ends with an exception, so nothing persists.
create function pg_temp.chk(p_name text, p_expect text, p_role text, p_key text, p_email text, p_commit boolean, p_root text, p_pre text, p_query text)
returns text language plpgsql as $f$
declare v_uid text; v_res text; v_norm text; v_err text; v_ok boolean := false; v_state text;
begin
  v_uid := case p_key when 'O' then '00000000-0000-0000-0000-0000000000a1' when 'S' then '00000000-0000-0000-0000-0000000000a2'
    when 'T' then '00000000-0000-0000-0000-0000000000a3' when '1' then '00000000-0000-0000-0000-0000000000b1'
    when '2' then '00000000-0000-0000-0000-0000000000b2' when '3' then '00000000-0000-0000-0000-0000000000b3'
    when 'X' then '00000000-0000-0000-0000-0000000000c1' else '' end;
  begin
    if p_root is not null then execute p_root; end if;
    perform set_config('request.jwt.claims', json_build_object('sub', nullif(v_uid,''), 'email', p_email, 'role', p_role)::text, true);
    if p_role <> 'postgres' then perform set_config('role', p_role, true); end if;
    if p_pre is not null then execute p_pre; end if;
    if p_query is not null then execute p_query into v_res; v_norm := case v_res when 'true' then 't' when 'false' then 'f' else v_res end; end if;
    if p_commit then execute 'reset role'; return case when p_expect = 'ok' or (p_expect like 'out:%' and (v_res = substr(p_expect,5) or v_norm = substr(p_expect,5))) then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||coalesce(v_res,'') end; end if;
    raise exception using errcode = 'P9999', message = coalesce(v_res, '');
  exception when others then
    v_state := sqlstate; v_err := sqlerrm;
  end;
  if v_state = 'P9999' then
    v_ok := p_expect = 'ok' or (p_expect like 'out:%' and (v_err = substr(p_expect, 5) or case v_err when 'true' then 't' when 'false' then 'f' else v_err end = substr(p_expect, 5)));
    return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got ok:'||v_err end;
  end if;
  v_ok := p_expect like 'err:%' and v_err ~* substr(p_expect, 5);
  return case when v_ok then 'PASS' else 'FAIL '||p_name||' expected '||p_expect||' got err:'||left(v_err,160) end;
end $f$;

do $do$
declare r record; res text; rep text := ''; npass int := 0; nfail int := 0;
begin
create schema tt;
grant usage on schema tt to public;
create function tt.k(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function tt.trip(n int) returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.trips where trip_date = (now() at time zone 'Africa/Cairo')::date + n $$;
create function tt.slot(n int, t time) returns uuid language sql stable security definer set search_path = '' as $$
  select s.id from public.trip_return_slots s join public.trips tr on tr.id = s.trip_id
  where tr.trip_date = (now() at time zone 'Africa/Cairo')::date + n and s.return_time = t $$;
create function tt.member(p_name text) returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.members where full_name = p_name $$;
create function tt.sup(p_email text) returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.staff where email = p_email $$;
create function tt.booking(p_name text, n int) returns uuid language sql stable security definer set search_path = '' as $$
  select b.id from public.bookings b join public.members m on m.id = b.member_id
  where m.full_name = p_name and b.trip_id = tt.trip(n) order by b.created_at desc limit 1 $$;
create function tt.tok(p_name text, n int) returns text language sql stable security definer set search_path = '' as $$
  select b.qr_token from public.bookings b join public.members m on m.id = b.member_id
  where m.full_name = p_name and b.trip_id = tt.trip(n) order by b.created_at desc limit 1 $$;
create function tt.code(p_name text, n int) returns text language sql stable security definer set search_path = '' as $$
  select b.booking_code from public.bookings b join public.members m on m.id = b.member_id
  where m.full_name = p_name and b.trip_id = tt.trip(n) order by b.created_at desc limit 1 $$;
grant execute on all functions in schema tt to public;

insert into auth.users (id, email, email_confirmed_at) values
 ('00000000-0000-0000-0000-0000000000a1','owner@test.local',now()), ('00000000-0000-0000-0000-0000000000a2','sup@test.local',now()),
 ('00000000-0000-0000-0000-0000000000a3','sup2@test.local',now()), ('00000000-0000-0000-0000-0000000000b1','m1@test.local',now()),
 ('00000000-0000-0000-0000-0000000000b2','m2@test.local',now()), ('00000000-0000-0000-0000-0000000000b3','m3@test.local',now()),
 ('00000000-0000-0000-0000-0000000000c1','stranger@test.local',now());
insert into auth.identities (user_id, provider, provider_id, identity_data)
 select id, 'google', id::text, jsonb_build_object('email', email) from auth.users;
insert into public.staff (email, role) values ('owner@test.local','owner'), ('sup@test.local','supervisor'), ('sup2@test.local','supervisor');

  for r in select * from (values
(0,$q$setup owner claims$q$,$q$out:owner$q$,'authenticated','O',$q$owner@test.local$q$,true,null,null,$q$select (public.claim_staff_account()).role$q$),
(1,$q$setup supervisor claims$q$,$q$out:supervisor$q$,'authenticated','S',$q$sup@test.local$q$,true,null,null,$q$select (public.claim_staff_account()).role$q$),
(2,$q$setup supervisor 2 claims$q$,$q$out:supervisor$q$,'authenticated','T',$q$sup2@test.local$q$,true,null,null,$q$select (public.claim_staff_account()).role$q$),
(3,$q$setup M1 registers$q$,$q$ok$q$,'authenticated','1',$q$m1@test.local$q$,true,null,null,$q$select public.register_member('Member One','010 1234-5678', (select id from public.faculties where name='اقليمي'))$q$),
(4,$q$setup M2 registers$q$,$q$ok$q$,'authenticated','2',$q$m2@test.local$q$,true,null,null,$q$select public.register_member('Member Two', null, (select id from public.faculties where name='اقليمي'))$q$),
(5,$q$setup M3 registers$q$,$q$ok$q$,'authenticated','3',$q$m3@test.local$q$,true,null,null,$q$select public.register_member('Member Three', null, (select id from public.faculties where name='اقليمي'))$q$),
(6,$q$setup weekly days$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,true,null,$q$update public.settings set value='[1,2,3,4,5,6,7]' where key='weekly_days'$q$,null),
(7,$q$setup trip A (+1d, slots 10:$q$,$q$out:scheduled$q$,'authenticated','O',$q$owner@test.local$q$,true,null,null,$q$select (public.create_trip((now() at time zone 'Africa/Cairo')::date + 1, array['10:00','14:00']::time[], array[tt.sup('sup@test.local')])).status$q$),
(8,$q$setup trip D (+4d, slot 09:0$q$,$q$out:scheduled$q$,'authenticated','O',$q$owner@test.local$q$,true,null,null,$q$select (public.create_trip((now() at time zone 'Africa/Cairo')::date + 4, array['09:00']::time[], array[tt.sup('sup2@test.local')])).status$q$),
(9,$q$setup trip B (+2d) without s$q$,$q$ok$q$,'postgres','',$q$$q$,true,$q$insert into public.trips(trip_date, depart_time, booking_opens_at, booking_closes_at, outbound_window_end) values ((now() at time zone 'Africa/Cairo')::date + 2,'07:15',now(),now()+interval '1 hour',now()+interval '2 hour'), ((now() at time zone 'Africa/Cairo')::date + 3,'07:15',now(),now()+interval '1 hour',now()+interval '2 hour');  insert into public.trip_return_slots(trip_id, return_time) values (tt.trip(2), '10:00');  insert into public.trip_supervisors(trip_id, staff_id) values (tt.trip(3), tt.sup('sup@test.local'));$q$,null,$q$select 1$q$),
(10,$q$setup open booking windows$q$,$q$ok$q$,'postgres','',$q$$q$,true,$q$update public.trips set booking_opens_at = now() - interval '2 hours', booking_closes_at = now() + interval '2 hours', outbound_window_end = now() + interval '3 hours' where trip_date >= (now() at time zone 'Africa/Cairo')::date; update public.trip_return_slots set return_window_end = now() + interval '6 hours';$q$,null,$q$select 1$q$),
(11,$q$A1$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and not c.relrowsecurity$q$),
(12,$q$A2$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'EXECUTE')$q$),
(13,$q$A3$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','v') and has_table_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')$q$),
(14,$q$A4$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and has_table_privilege('authenticated', c.oid, 'TRUNCATE,REFERENCES,TRIGGER')$q$),
(15,$q$A5$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') and not exists (select 1 from unnest(coalesce(p.proconfig,'{}'::text[])) c where c like 'search_path=%')$q$),
(16,$q$A6$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace, (values ('anon'),('authenticated')) r(x) where n.nspname='public' and c.relkind='S' and has_sequence_privilege(r.x, c.oid, 'USAGE,SELECT,UPDATE')$q$),
(17,$q$A7$q$,$q$out:0$q$,'postgres','',$q$$q$,false,null,null,$q$select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='v' and not coalesce((select option_value = 'true' from pg_options_to_table(c.reloptions) where option_name='security_invoker'), false)$q$),
(18,$q$A8$q$,$q$out:f$q$,'postgres','',$q$$q$,false,null,null,$q$select has_column_privilege('authenticated','public.bookings','qr_token','SELECT') or has_column_privilege('authenticated','public.bookings','booking_code','SELECT')$q$),
(19,$q$S1$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='0' where key='one_way_price'$q$,null),
(20,$q$S2$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='"90"' where key='round_trip_price'$q$,null),
(21,$q$S3$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='"soon"' where key='booking_close_time'$q$,null),
(22,$q$S4$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='"24:00"' where key='booking_open_time'$q$,null),
(23,$q$S5$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='0' where key='scan_failed_limit'$q$,null),
(24,$q$S6$q$,$q$err:settings_slice1_shape$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='1.5' where key='scan_failed_window_seconds'$q$,null),
(25,$q$S7$q$,$q$ok$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.settings set value='95' where key='one_way_price'$q$,null),
(26,$q$T1$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select status='scheduled' and booking_closes_at > booking_opens_at from public.trips where id = tt.trip(1)$q$),
(27,$q$T2$q$,$q$out:2031-03-09 15:00:00|2031-03-09 22:01:00|2031-03-10 06:15:00|2031-03-10 13:00:00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.create_trip('2031-03-10', array['14:00']::time[], array[tt.sup('sup@test.local')])$q$,$q$select (t.booking_opens_at at time zone 'UTC')::text || '|' || (t.booking_closes_at at time zone 'UTC')::text || '|' || (t.outbound_window_end at time zone 'UTC')::text || '|' || (select (s.return_window_end at time zone 'UTC')::text from public.trip_return_slots s where s.trip_id = t.id and s.return_time = '14:00') from public.trips t where t.trip_date = '2031-03-10'$q$),
(28,$q$T3$q$,$q$out:2031-04-24 15:00:00|2031-04-24 22:01:00|2031-04-25 05:15:00|2031-04-25 12:00:00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.create_trip('2031-04-25', array['14:00']::time[], array[tt.sup('sup@test.local')])$q$,$q$select (t.booking_opens_at at time zone 'UTC')::text || '|' || (t.booking_closes_at at time zone 'UTC')::text || '|' || (t.outbound_window_end at time zone 'UTC')::text || '|' || (select (s.return_window_end at time zone 'UTC')::text from public.trip_return_slots s where s.trip_id = t.id and s.return_time = '14:00') from public.trips t where t.trip_date = '2031-04-25'$q$),
(29,$q$T4$q$,$q$out:2031-10-30 14:00:00|2031-10-30 22:01:00|2031-10-31 06:15:00|2031-10-31 13:00:00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.create_trip('2031-10-31', array['14:00']::time[], array[tt.sup('sup@test.local')])$q$,$q$select (t.booking_opens_at at time zone 'UTC')::text || '|' || (t.booking_closes_at at time zone 'UTC')::text || '|' || (t.outbound_window_end at time zone 'UTC')::text || '|' || (select (s.return_window_end at time zone 'UTC')::text from public.trip_return_slots s where s.trip_id = t.id and s.return_time = '14:00') from public.trips t where t.trip_date = '2031-10-31'$q$),
(30,$q$T5$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$insert into public.trip_return_slots(trip_id, return_time) values (tt.trip(1), '16:00')$q$,$q$select return_window_end is not null from public.trip_return_slots where trip_id = tt.trip(1) and return_time='16:00'$q$),
(31,$q$T6$q$,$q$out:2$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select count(*) from public.trips$q$),
(32,$q$T7$q$,$q$out:1$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select count(*) from public.trips where id = tt.trip(4)$q$),
(33,$q$T8$q$,$q$err:trips_cancel_fields$q$,'postgres','',$q$$q$,false,null,$q$update public.trips set status='cancelled' where id = tt.trip(1)$q$,null),
(34,$q$T9$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$update public.trips set depart_time='08:00' where id = tt.trip(1)$q$,null),
(35,$q$B1$q$,$q$out:booked$q$,'authenticated','1',$q$m1@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'10:00'),tt.k(1))->>'code'$q$),
(36,$q$B2$q$,$q$out:true$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'10:00'),tt.k(1))->>'replayed'$q$),
(37,$q$B3$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'10:00'),tt.k(1))$q$,$q$select count(*) from public.bookings where trip_id = tt.trip(1) and member_id = tt.member('Member One')$q$),
(38,$q$B4$q$,$q$err:different request$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(1),'one_way',null,tt.k(1))$q$),
(39,$q$B5$q$,$q$out:already_booked$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'14:00'),tt.k(2))->>'code'$q$),
(40,$q$B6$q$,$q$out:booked$q$,'authenticated','2',$q$m2@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'one_way',null,tt.k(3))->>'code'$q$),
(41,$q$B7$q$,$q$out:booked$q$,'authenticated','3',$q$m3@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'14:00'),tt.k(4))->>'code'$q$),
(42,$q$B8$q$,$q$out:120.00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select amount from public.booking_charges where booking_id = tt.booking('Member One',1)$q$),
(43,$q$B9$q$,$q$out:90.00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select amount from public.booking_charges where booking_id = tt.booking('Member Two',1)$q$),
(44,$q$B10$q$,$q$out:120.00$q$,'authenticated','O',$q$owner@test.local$q$,false,$q$update public.settings set value='150' where key='round_trip_price';$q$,null,$q$select amount from public.booking_charges where booking_id = tt.booking('Member One',1)$q$),
(45,$q$B11$q$,$q$out:t$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select length(qr_token)=64 and qr_token ~ '^[0-9a-f]+$' and booking_code ~ '^[ABCDEFGHJKMNPQRSTUVWXYZ2-9]{6}$' from public.my_bookings() where trip_id = tt.trip(1)$q$),
(46,$q$B12$q$,$q$out:1$q$,'authenticated','2',$q$m2@test.local$q$,false,null,null,$q$select count(*) from public.my_bookings()$q$),
(47,$q$B13$q$,$q$out:invalid_return_slot$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'round_trip',null,tt.k(5))->>'code'$q$),
(48,$q$B14$q$,$q$out:invalid_return_slot$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'one_way',tt.slot(4,'09:00'),tt.k(5))->>'code'$q$),
(49,$q$B15$q$,$q$out:invalid_return_slot$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'round_trip',tt.slot(1,'10:00'),tt.k(5))->>'code'$q$),
(50,$q$B16$q$,$q$out:trip_unavailable$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(2),'round_trip',tt.slot(2,'10:00'),tt.k(6))->>'code'$q$),
(51,$q$B17$q$,$q$out:trip_unavailable$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(3),'one_way',null,tt.k(7))->>'code'$q$),
(52,$q$B18$q$,$q$out:window_not_open$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_opens_at = now() + interval '1 hour', booking_closes_at = now() + interval '3 hours' where id = tt.trip(4);$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(8))->>'code'$q$),
(53,$q$B19$q$,$q$out:window_closed$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_closes_at = now() - interval '1 second' where id = tt.trip(4);$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(9))->>'code'$q$),
(54,$q$B20$q$,$q$out:window_closed$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_closes_at = now() where id = tt.trip(4);$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(10))->>'code'$q$),
(55,$q$B21$q$,$q$out:booked$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_closes_at = now() + interval '1 second' where id = tt.trip(4);$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(11))->>'code'$q$),
(56,$q$B22$q$,$q$out:trip_cancelled$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set status='cancelled', cancelled_at=now(), cancelled_by=tt.k(99), cancel_reason='x' where id = tt.trip(4);$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(12))->>'code'$q$),
(57,$q$B23$q$,$q$out:member_blocked$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.members set status='blocked' where full_name='Member One';$q$,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(13))->>'code'$q$),
(58,$q$B24$q$,$q$err:registered member only$q$,'authenticated','X',$q$stranger@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(14))$q$),
(59,$q$B25$q$,$q$err:registered member only$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(14))$q$),
(60,$q$B26$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'one_way',null,tt.k(14))$q$),
(61,$q$B27$q$,$q$err:invalid request$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.create_booking(tt.trip(4),'one_way',null,null)$q$),
(62,$q$B28$q$,$q$out:trip_unavailable|true$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$select public.create_booking(tt.trip(2),'one_way',null,tt.k(15))$q$,$q$select (r->>'code') || '|' || (r->>'replayed') from (select public.create_booking(tt.trip(2),'one_way',null,tt.k(15)) r) x$q$),
(63,$q$C1$q$,$q$out:cancelled$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(64,$q$C2$q$,$q$out:not_found$q$,'authenticated','2',$q$m2@test.local$q$,false,null,null,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(65,$q$C3$q$,$q$err:members and the owner only$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.cancel_booking(tt.booking('Member One',1))$q$),
(66,$q$C4$q$,$q$out:window_closed$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_closes_at = now() - interval '1 second' where id = tt.trip(1);$q$,null,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(67,$q$C5$q$,$q$out:cancelled$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(68,$q$C6$q$,$q$out:already_cancelled$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$select public.cancel_booking(tt.booking('Member One',1))$q$,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(69,$q$C7$q$,$q$out:booked$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$select public.cancel_booking(tt.booking('Member One',1))$q$,$q$select public.create_booking(tt.trip(1),'one_way',null,tt.k(16))->>'code'$q$),
(70,$q$C8$q$,$q$out:0$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(17)); select public.cancel_booking(tt.booking('Member One',1))$q$,$q$select count(*) from public.trip_expected_cash where base_total > 0$q$),
(71,$q$R1$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.bookings$q$),
(72,$q$R2$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select qr_token from public.bookings$q$),
(73,$q$R3$q$,$q$out:3$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select count(*) from public.bookings$q$),
(74,$q$R4$q$,$q$out:0$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select count(*) from public.bookings where trip_id = tt.trip(1)$q$),
(75,$q$R5$q$,$q$out:3$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select count(*) from public.bookings$q$),
(76,$q$R6$q$,$q$out:0$q$,'authenticated','X',$q$stranger@test.local$q$,false,null,null,$q$select (select count(*) from public.bookings) + (select count(*) from public.booking_charges) + (select count(*) from public.trips)$q$),
(77,$q$R7$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$insert into public.bookings(trip_id, member_id, direction, qr_token, booking_code, idempotency_key) values (tt.trip(4), tt.member('Member One'), 'one_way', 'x', 'AAAAAA', tt.k(40))$q$,null),
(78,$q$R8$q$,$q$err:permission denied$q$,'authenticated','1',$q$m1@test.local$q$,false,null,$q$update public.bookings set status='cancelled'$q$,null),
(79,$q$R9$q$,$q$err:permission denied$q$,'authenticated','S',$q$sup@test.local$q$,false,null,$q$update public.bookings set return_slot_id = null$q$,null),
(80,$q$R10$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.booking_charges$q$),
(81,$q$R11$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select count(*) from public.booking_charges$q$),
(82,$q$R12$q$,$q$out:3$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select count(*) from public.booking_charges$q$),
(83,$q$R13$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$insert into public.booking_charges(booking_id, kind, amount) values (tt.booking('Member One',1), 'correction', 5)$q$,null),
(84,$q$R14$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,null,$q$update public.booking_charges set amount = 1$q$,null),
(85,$q$R15$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,null,$q$delete from public.bookings$q$,null),
(86,$q$R16$q$,$q$err:immutable$q$,'postgres','',$q$$q$,false,null,$q$update public.bookings set member_id = tt.member('Member Two') where id = tt.booking('Member One',1)$q$,null),
(87,$q$R17$q$,$q$err:cannot change state$q$,'postgres','',$q$$q$,false,$q$update public.bookings set status='cancelled', cancelled_at=now() where id = tt.booking('Member One',1);$q$,$q$update public.bookings set status='booked', cancelled_at=null where id = tt.booking('Member One',1)$q$,null),
(88,$q$R18$q$,$q$out:2$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.get_bookable_trips()$q$),
(89,$q$R19$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.get_bookable_trips() where my_booking_id is not null$q$),
(90,$q$R20$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,$q$update public.trips set booking_closes_at = now() - interval '1 second' where id = tt.trip(1);$q$,null,$q$select count(*) from public.get_bookable_trips()$q$),
(91,$q$R21$q$,$q$err:registered member only$q$,'authenticated','X',$q$stranger@test.local$q$,false,null,null,$q$select count(*) from public.get_bookable_trips()$q$),
(92,$q$R22$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,null,null,$q$select count(*) from public.get_bookable_trips()$q$),
(93,$q$R23$q$,$q$out:0$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.trip_supervisors$q$),
(94,$q$R24$q$,$q$out:4$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.trip_return_slots$q$),
(95,$q$X1$q$,$q$err:owner only$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.cancel_trip(tt.trip(1), 'x')$q$),
(96,$q$X2$q$,$q$err:owner only$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.cancel_trip(tt.trip(1), 'x')$q$),
(97,$q$X3$q$,$q$err:reason is required$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.cancel_trip(tt.trip(1), '  ')$q$),
(98,$q$X4$q$,$q$out:3$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.cancel_trip(tt.trip(1), 'weather')->>'cancelled_bookings'$q$),
(99,$q$X5$q$,$q$out:0$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select count(*) from public.bookings where trip_id = tt.trip(1) and status = 'booked'$q$),
(100,$q$X6$q$,$q$out:already_cancelled|0$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select (r->>'code') || '|' || (r->>'cancelled_bookings') from (select public.cancel_trip(tt.trip(1), 'again') r) x$q$),
(101,$q$X7$q$,$q$out:not_applicable|not_applicable$q$,'authenticated','O',$q$owner@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '5 hours' where id = tt.trip(1);$q$,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member One',1)$q$),
(102,$q$X8$q$,$q$out:trip_cancelled$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select public.cancel_booking(tt.booking('Member One',1))->>'code'$q$),
(103,$q$X9$q$,$q$out:not_booked$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(18))->>'result'$q$),
(104,$q$X10$q$,$q$out:1$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_trip(tt.trip(1), 'weather')$q$,$q$select count(*) from public.audit_log where action='trips.update' and actor_role='owner' and changed_fields @> array['status']$q$)
  ) v(n,name,expect,role,key,email,commit,root,pre,query) order by n loop
    res := pg_temp.chk(r.name, r.expect, r.role, r.key, r.email, r.commit, r.root, r.pre, r.query);
    if res = 'PASS' then npass := npass + 1; else nfail := nfail + 1; rep := rep || res || E'\n'; end if;
  end loop;
  raise exception E'TOTAL: %  PASS: %  FAIL: %\n%', npass+nfail, npass, nfail, rep;
end $do$;