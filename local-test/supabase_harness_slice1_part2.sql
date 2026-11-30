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
(35,$q$B1$q$,$q$out:booked$q$,'authenticated','1',$q$m1@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'10:00'),tt.k(1))->>'code'$q$),
(40,$q$B6$q$,$q$out:booked$q$,'authenticated','2',$q$m2@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'one_way',null,tt.k(3))->>'code'$q$),
(41,$q$B7$q$,$q$out:booked$q$,'authenticated','3',$q$m3@test.local$q$,true,null,null,$q$select public.create_booking(tt.trip(1),'round_trip',tt.slot(1,'14:00'),tt.k(4))->>'code'$q$),
(105,$q$E1$q$,$q$out:accepted$q$,'authenticated','S',$q$sup@test.local$q$,true,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(20))->>'result'$q$),
(106,$q$E2$q$,$q$out:Member|678|true$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select (r->>'first_name') || '|' || (r->>'phone_last3') || '|' || (r::text !~ 'One' and r::text !~ '01012345678')::text from (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(21)) r) x$q$),
(107,$q$E3$q$,$q$out:duplicate|sup|1$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select (r->>'result') || '|' || (r->>'recorded_by') || '|' || (select count(*) from public.attendance_events) from (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(21)) r) x$q$),
(108,$q$E4$q$,$q$out:accepted|true$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select (r->>'result') || '|' || (r->>'replayed') from (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'outbound',tt.k(20)) r) x$q$),
(109,$q$E5$q$,$q$err:different request$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(20))$q$),
(110,$q$E6$q$,$q$err:not assigned$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(22))$q$),
(111,$q$E7$q$,$q$out:accepted$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(22))->>'result'$q$),
(112,$q$E8$q$,$q$err:staff only$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(22))$q$),
(113,$q$E9$q$,$q$err:permission denied$q$,'anon','',$q$$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr','x','outbound',tt.k(22))$q$),
(114,$q$E10$q$,$q$out:no_outbound$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'return',tt.k(23))->>'result'$q$),
(115,$q$E11$q$,$q$out:accepted$q$,'authenticated','S',$q$sup@test.local$q$,true,null,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member One',1),'return',tt.k(24))->>'result'$q$),
(116,$q$E12$q$,$q$out:not_booked$q$,'authenticated','S',$q$sup@test.local$q$,false,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(25))$q$,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'return',tt.k(26))->>'result'$q$),
(117,$q$E13$q$,$q$out:2$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.record_attendance(tt.trip(4),'qr',tt.tok('Member One',1),'outbound',tt.k(27)); select public.record_attendance(tt.trip(4),'qr',tt.tok('Member One',1),'outbound',tt.k(28))$q$,$q$select count(*) from public.scan_attempts where result='wrong_trip' and booking_id = tt.booking('Member One',1)$q$),
(118,$q$E14$q$,$q$out:invalid|8$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.record_attendance(tt.trip(1),'qr','not-a-real-token','outbound',tt.k(29))$q$,$q$select (r->>'result') || '|' || (select length(token_hash_prefix) from public.scan_attempts where result='invalid' order by created_at desc limit 1) from (select public.record_attendance(tt.trip(1),'qr','another-wrong-token','outbound',tt.k(30)) r) x$q$),
(119,$q$E15$q$,$q$out:accepted$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'code',tt.code('Member Three',1),'outbound',tt.k(31))->>'result'$q$),
(120,$q$E16$q$,$q$out:accepted$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'code',lower(tt.code('Member Three',1)),'outbound',tt.k(31))->>'result'$q$),
(121,$q$E17$q$,$q$out:not_booked$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'code','ZZZZZZ','outbound',tt.k(32))->>'result'$q$),
(122,$q$E18$q$,$q$out:rate_limited$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.settings set value='3' where key='scan_failed_limit'; select 1;$q$,$q$select public.record_attendance(tt.trip(1),'code','AAAAAA','outbound',tt.k(33)); select public.record_attendance(tt.trip(1),'code','BBBBBB','outbound',tt.k(34)); select public.record_attendance(tt.trip(1),'code','CCCCCC','outbound',tt.k(35))$q$,$q$select public.record_attendance(tt.trip(1),'code',tt.code('Member Three',1),'outbound',tt.k(36))->>'result'$q$),
(123,$q$E19$q$,$q$out:not_booked$q$,'authenticated','T',$q$sup2@test.local$q$,false,$q$update public.settings set value='3' where key='scan_failed_limit'; insert into public.scan_attempts(trip_id, staff_id, method, result) select tt.trip(1), tt.sup('sup@test.local'), 'code', 'not_booked' from generate_series(1,5);$q$,null,$q$select public.record_attendance(tt.trip(4),'code','AAAAAA','outbound',tt.k(33))->>'result'$q$),
(124,$q$E20$q$,$q$out:accepted$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select public.record_attendance(tt.trip(1),'search',tt.booking('Member Three',1)::text,'outbound',tt.k(37))->>'result'$q$),
(125,$q$E21$q$,$q$out:invalid|wrong_trip$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select (select public.record_attendance(tt.trip(1),'search','nope','outbound',tt.k(38))->>'result') || '|' || (select public.record_attendance(tt.trip(3),'search',tt.booking('Member One',1)::text,'outbound',tt.k(39))->>'result')$q$),
(126,$q$E22$q$,$q$out:not_booked$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.cancel_booking(tt.booking('Member Three',1))$q$,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(41))->>'result'$q$),
(127,$q$E23$q$,$q$out:window_closed$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(42))->>'result'$q$),
(128,$q$E24$q$,$q$out:accepted|true$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,null,$q$select (r->>'result') || '|' || (r->>'late') from (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(43), now() - interval '90 minutes', 'internet was down') r) x$q$),
(129,$q$E25$q$,$q$out:window_closed$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(44), now() - interval '30 minutes', 'internet was down')->>'result'$q$),
(130,$q$E26$q$,$q$out:window_closed|window_closed$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,null,$q$select (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(45), null, 'reason')->>'result') || '|' || (select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(46), now() - interval '90 minutes', '  ')->>'result')$q$),
(131,$q$E27$q$,$q$out:internet was down$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(47), now() - interval '90 minutes', 'internet was down')$q$,$q$select late_entry_reason from public.attendance_events where booking_id = tt.booking('Member Three',1)$q$),
(132,$q$E28$q$,$q$err:permission denied$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$insert into public.attendance_events(booking_id, trip_id, direction, method, occurred_at) values (tt.booking('Member Three',1), tt.trip(1), 'outbound', 'search', now())$q$,null),
(133,$q$E29$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,null,$q$update public.attendance_events set method = 'search'$q$,null),
(134,$q$E30$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,null,$q$delete from public.attendance_events$q$,null),
(135,$q$E31$q$,$q$err:outbound ride must be recorded first$q$,'postgres','O',$q$owner@test.local$q$,false,null,$q$insert into public.attendance_events(booking_id, trip_id, direction, return_slot_id, method, occurred_at) values (tt.booking('Member Three',1), tt.trip(1), 'return', tt.slot(1,'14:00'), 'search', now())$q$,null),
(136,$q$E32$q$,$q$err:window is closed$q$,'postgres','O',$q$owner@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 hour' where id = tt.trip(1);$q$,$q$insert into public.attendance_events(booking_id, trip_id, direction, method, occurred_at) values (tt.booking('Member Three',1), tt.trip(1), 'outbound', 'search', now())$q$,null),
(137,$q$E33$q$,$q$out:2|0$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select (select count(*) from public.attendance_events)::text || '|' || (select count(*) from public.attendance_events where booking_id <> tt.booking('Member One',1))::text$q$),
(138,$q$E34$q$,$q$out:0$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select count(*) from public.attendance_events$q$),
(139,$q$E35$q$,$q$out:true|0$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select ((select count(*) from public.scan_attempts) > 0)::text || '|0'$q$),
(140,$q$E36$q$,$q$out:0$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select count(*) from public.scan_attempts$q$),
(141,$q$E37$q$,$q$err:append-only$q$,'postgres','',$q$$q$,false,null,$q$delete from public.scan_attempts$q$,null),
(142,$q$E38$q$,$q$out:accepted$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select result from public.scan_attempts where booking_id = tt.booking('Member One',1) order by created_at limit 1$q$),
(143,$q$V1$q$,$q$out:present|present$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member One',1)$q$),
(144,$q$V2$q$,$q$out:pending|not_evaluated$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member Three',1)$q$),
(145,$q$V3$q$,$q$out:absent|not_evaluated$q$,'authenticated','O',$q$owner@test.local$q$,false,$q$update public.trips set outbound_window_end = now() - interval '1 minute' where id = tt.trip(1);$q$,null,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member Three',1)$q$),
(146,$q$V4$q$,$q$out:pending|not_evaluated$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member Two',1)$q$),
(147,$q$V5$q$,$q$out:present|absent$q$,'authenticated','O',$q$owner@test.local$q$,false,$q$update public.trip_return_slots set return_window_end = now() - interval '1 minute' where id = tt.slot(1,'14:00');$q$,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Three',1),'outbound',tt.k(50))$q$,$q$select outbound_state || '|' || return_state from public.booking_attendance where booking_id = tt.booking('Member Three',1)$q$),
(148,$q$V6$q$,$q$out:1$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select count(*) from public.booking_attendance$q$),
(149,$q$V7$q$,$q$out:120.00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select expected_total from public.trip_expected_cash where trip_id = tt.trip(1)$q$),
(150,$q$V8$q$,$q$out:210.00$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.record_attendance(tt.trip(1),'qr',tt.tok('Member Two',1),'outbound',tt.k(51))$q$,$q$select expected_total from public.trip_expected_cash where trip_id = tt.trip(1)$q$),
(151,$q$V9$q$,$q$out:0|0$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select (select count(*) from public.trip_expected_cash)::text || '|0'$q$),
(152,$q$V10$q$,$q$out:3|0|0$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select count(*)::text || '|' || count(full_name)::text || '|' || count(phone)::text from public.trip_roster(tt.trip(1))$q$),
(153,$q$V11$q$,$q$out:678$q$,'authenticated','S',$q$sup@test.local$q$,false,null,null,$q$select phone_last3 from public.trip_roster(tt.trip(1)) where first_name = 'Member' and phone_last3 is not null$q$),
(154,$q$V12$q$,$q$out:Member One|01012345678$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select full_name || '|' || phone from public.trip_roster(tt.trip(1)) where phone is not null$q$),
(155,$q$V13$q$,$q$err:owner or assigned supervisor only$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select * from public.trip_roster(tt.trip(1))$q$),
(156,$q$V14$q$,$q$err:owner or assigned supervisor only$q$,'authenticated','1',$q$m1@test.local$q$,false,null,null,$q$select * from public.trip_roster(tt.trip(1))$q$),
(157,$q$P1$q$,$q$out:changed$q$,'authenticated','3',$q$m3@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))->>'code'$q$),
(158,$q$P2$q$,$q$out:unchanged$q$,'authenticated','3',$q$m3@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'14:00'))->>'code'$q$),
(159,$q$P3$q$,$q$out:window_closed$q$,'authenticated','3',$q$m3@test.local$q$,false,$q$update public.trips set booking_closes_at = now() - interval '1 second' where id = tt.trip(1);$q$,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))->>'code'$q$),
(160,$q$P4$q$,$q$out:not_found$q$,'authenticated','2',$q$m2@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))->>'code'$q$),
(161,$q$P5$q$,$q$out:changed$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set trip_date = (now() at time zone 'Africa/Cairo')::date where id = tt.trip(1);$q$,null,$q$select public.change_return_slot(tt.booking('Member Three',0), tt.slot(0,'10:00'))->>'code'$q$),
(162,$q$P6$q$,$q$out:not_trip_day$q$,'authenticated','S',$q$sup@test.local$q$,false,$q$update public.trips set booking_closes_at = now() - interval '1 second' where id = tt.trip(1);$q$,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))->>'code'$q$),
(163,$q$P7$q$,$q$out:not_found$q$,'authenticated','T',$q$sup2@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))->>'code'$q$),
(164,$q$P8$q$,$q$out:return_recorded$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member One',1), tt.slot(1,'14:00'))->>'code'$q$),
(165,$q$P9$q$,$q$out:one_way$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Two',1), tt.slot(1,'14:00'))->>'code'$q$),
(166,$q$P10$q$,$q$out:invalid_return_slot$q$,'authenticated','3',$q$m3@test.local$q$,false,null,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(4,'09:00'))->>'code'$q$),
(167,$q$P12$q$,$q$out:t$q$,'authenticated','O',$q$owner@test.local$q$,false,null,$q$select public.change_return_slot(tt.booking('Member Three',1), tt.slot(1,'10:00'))$q$,$q$select changed_fields @> array['return_slot_id'] and not (after ? 'qr_token') and not (after ? 'booking_code') from public.audit_log where action='bookings.update' order by id desc limit 1$q$),
(168,$q$AU1$q$,$q$out:0$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select count(*) from public.audit_log where action='bookings.insert' and (after ? 'qr_token' or after ? 'booking_code')$q$),
(169,$q$AU2$q$,$q$out:3$q$,'authenticated','O',$q$owner@test.local$q$,false,null,null,$q$select count(*) from public.audit_log where action='bookings.insert'$q$)
  ) v(n,name,expect,role,key,email,commit,root,pre,query) order by n loop
    res := pg_temp.chk(r.name, r.expect, r.role, r.key, r.email, r.commit, r.root, r.pre, r.query);
    if res = 'PASS' then npass := npass + 1; else nfail := nfail + 1; rep := rep || res || E'\n'; end if;
  end loop;
  raise exception E'TOTAL: %  PASS: %  FAIL: %\n%', npass+nfail, npass, nfail, rep;
end $do$;