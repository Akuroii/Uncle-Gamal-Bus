-- Group 2: trips (trips, return-time slots, assigned supervisors, operating-day logic, atomic trip creation).
-- Assumptions (from approved rules, see docs/group2-assumptions.md):
--   settings.weekly_days is a JSON array of ISO weekday numbers (1 = Monday ... 7 = Sunday).
--   An 'extra' exception opens a day, a 'closed' exception closes it, otherwise weekly_days decides.
--   Only the owner creates trips. Members read trips through RPCs added in the bookings group.

-- ---------- weekly_days format ----------
alter table public.settings add constraint settings_weekly_days_shape check (
  case when key = 'weekly_days'
    then jsonb_typeof(value) = 'array' and value <@ '[1,2,3,4,5,6,7]'::jsonb
    else true end);

-- ---------- tables ----------
create table public.trips (
  id uuid primary key default gen_random_uuid(),
  trip_date date not null,
  depart_time time not null,
  status text not null default 'open' check (status in ('open', 'cancelled')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  constraint trips_trip_date_key unique (trip_date)
);

create table public.trip_return_slots (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips (id),
  return_time time not null,
  constraint trip_return_slots_unique unique (trip_id, return_time)
);

create table public.trip_supervisors (
  trip_id uuid not null references public.trips (id),
  staff_id uuid not null references public.staff (id),
  primary key (trip_id, staff_id)
);

-- ---------- private helpers (schema app) ----------
create function app.cairo_today() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'Africa/Cairo')::date
$$;

create function app.is_operating_day(p_day date) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select e.kind = 'extra' from public.operating_exceptions e where e.exception_date = p_day),
    coalesce((select s.value from public.settings s where s.key = 'weekly_days') @> to_jsonb(extract(isodow from p_day)::int), false))
$$;

-- only active supervisors can be assigned to a trip
create function app.check_trip_supervisor() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.staff s where s.id = new.staff_id and s.role = 'supervisor' and s.active) then
    raise exception 'only an active supervisor can be assigned to a trip' using errcode = '22023';
  end if;
  return new;
end $$;

-- a trip keeps at least one return slot and one supervisor
create function app.protect_trip_children() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'trip_supervisors' then
    if not exists (select 1 from public.trip_supervisors x where x.trip_id = old.trip_id and x.staff_id <> old.staff_id) then
      raise exception 'a trip must keep at least one supervisor' using errcode = '23514';
    end if;
  else
    if not exists (select 1 from public.trip_return_slots x where x.trip_id = old.trip_id and x.id <> old.id) then
      raise exception 'a trip must keep at least one return time' using errcode = '23514';
    end if;
  end if;
  return old;
end $$;

-- ---------- triggers ----------
create trigger trip_supervisors_check before insert on public.trip_supervisors
  for each row execute function app.check_trip_supervisor();
create trigger trip_supervisors_keep_one before delete on public.trip_supervisors
  for each row execute function app.protect_trip_children();
create trigger trip_return_slots_keep_one before delete on public.trip_return_slots
  for each row execute function app.protect_trip_children();

create trigger trips_audit after insert or update or delete on public.trips
  for each row execute function app.audit_row('id');
create trigger trip_return_slots_audit after insert or update or delete on public.trip_return_slots
  for each row execute function app.audit_row('id');
create trigger trip_supervisors_audit after insert or update or delete on public.trip_supervisors
  for each row execute function app.audit_row('trip_id');

revoke all on function app.cairo_today(), app.is_operating_day(date), app.check_trip_supervisor(),
  app.protect_trip_children() from public, anon, authenticated;

-- ---------- RLS + grants ----------
alter table public.trips enable row level security;
alter table public.trip_return_slots enable row level security;
alter table public.trip_supervisors enable row level security;
revoke all on public.trips, public.trip_return_slots, public.trip_supervisors from anon, authenticated;

-- staff read all three; trips are created only through create_trip(); owner edits slots/supervisors
grant select on public.trips, public.trip_return_slots, public.trip_supervisors to authenticated;
grant insert (trip_id, return_time), delete on public.trip_return_slots to authenticated;
grant insert (trip_id, staff_id), delete on public.trip_supervisors to authenticated;

create policy trips_staff_select on public.trips for select to authenticated using (app.is_staff());
create policy trip_return_slots_staff_select on public.trip_return_slots for select to authenticated using (app.is_staff());
create policy trip_return_slots_owner_insert on public.trip_return_slots for insert to authenticated with check (app.is_owner());
create policy trip_return_slots_owner_delete on public.trip_return_slots for delete to authenticated using (app.is_owner());
create policy trip_supervisors_staff_select on public.trip_supervisors for select to authenticated using (app.is_staff());
create policy trip_supervisors_owner_insert on public.trip_supervisors for insert to authenticated with check (app.is_owner());
create policy trip_supervisors_owner_delete on public.trip_supervisors for delete to authenticated using (app.is_owner());

-- ---------- public RPCs ----------
-- Operating days for a date range (no exception reasons are exposed).
create function public.operating_days(p_from date, p_to date)
returns table (day date, is_operating boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 370 then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  return query select d::date, app.is_operating_day(d::date)
               from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') d;
end $$;

-- Atomic: trip + return slots + supervisors in one transaction. Owner only.
create function public.create_trip(p_trip_date date, p_return_times time[], p_supervisor_ids uuid[], p_depart_time time default null)
returns public.trips
language plpgsql security definer set search_path = '' as $$
declare
  v_trip public.trips;
  v_depart time;
begin
  if not app.is_owner() then raise exception 'owner only' using errcode = '42501'; end if;
  if p_trip_date is null or p_trip_date < app.cairo_today() then
    raise exception 'trip date is in the past' using errcode = '22023';
  end if;
  if not app.is_operating_day(p_trip_date) then
    raise exception 'not an operating day' using errcode = '22023';
  end if;
  if coalesce(cardinality(p_return_times), 0) = 0 or array_position(p_return_times, null) is not null then
    raise exception 'at least one return time is required' using errcode = '22023';
  end if;
  if coalesce(cardinality(p_supervisor_ids), 0) = 0 or array_position(p_supervisor_ids, null) is not null then
    raise exception 'at least one supervisor is required' using errcode = '22023';
  end if;
  v_depart := coalesce(p_depart_time, (select (s.value #>> '{}')::time from public.settings s where s.key = 'default_depart_time'));
  begin
    insert into public.trips (trip_date, depart_time) values (p_trip_date, v_depart) returning * into v_trip;
  exception when unique_violation then
    raise exception 'a trip already exists for this date' using errcode = '23505';
  end;
  insert into public.trip_return_slots (trip_id, return_time)
    select v_trip.id, t from unnest(p_return_times) t;
  insert into public.trip_supervisors (trip_id, staff_id)
    select v_trip.id, s from (select distinct unnest(p_supervisor_ids) s) x;
  return v_trip;
end $$;

revoke all on function public.operating_days(date, date), public.create_trip(date, time[], uuid[], time) from public, anon;
grant execute on function public.operating_days(date, date), public.create_trip(date, time[], uuid[], time) to authenticated;
