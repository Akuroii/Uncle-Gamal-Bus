-- Shared test setup for suite 003 and its Supabase harness (disposable databases only).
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
