-- Slice 1, step A: finish `trips` per design 4.2 (booking window, attendance window, cancel fields) and
-- add the settings and helpers the booking functions need. Does not edit any earlier migration.

-- ---------- helpers (private) ----------
create function app.setting_text(p_key text) returns text
language sql stable security definer set search_path = '' as $$
  select s.value #>> '{}' from public.settings s where s.key = p_key
$$;
create function app.setting_int(p_key text) returns integer
language sql stable security definer set search_path = '' as $$
  select (s.value #>> '{}')::numeric::integer from public.settings s where s.key = p_key
$$;
create function app.setting_time(p_key text) returns time
language sql stable security definer set search_path = '' as $$
  select (s.value #>> '{}')::time from public.settings s where s.key = p_key
$$;
-- Cairo wall-clock -> instant (DST handled by the tz database).
create function app.cairo_ts(p_day date, p_time time) returns timestamptz
language sql stable set search_path = '' as $$
  select (p_day + p_time) at time zone 'Africa/Cairo'
$$;
create function app.my_staff_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select s.id from public.staff s where s.auth_user_id = auth.uid() and s.active limit 1
$$;
create function app.is_trip_supervisor(p_trip uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.trip_supervisors ts join public.staff s on s.id = ts.staff_id
                 where ts.trip_id = p_trip and s.auth_user_id = auth.uid() and s.active and s.role = 'supervisor')
$$;
-- a trip is open to booking only with at least one return time, one active supervisor and not cancelled
create function app.trip_bookable(p_trip uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.trips t where t.id = p_trip and t.status = 'scheduled')
     and exists (select 1 from public.trip_return_slots s where s.trip_id = p_trip)
     and exists (select 1 from public.trip_supervisors ts join public.staff st on st.id = ts.staff_id
                 where ts.trip_id = p_trip and st.active and st.role = 'supervisor')
$$;
revoke all on function app.setting_text(text), app.setting_int(text), app.setting_time(text), app.cairo_ts(date, time),
  app.my_staff_id(), app.is_trip_supervisor(uuid), app.trip_bookable(uuid) from public, anon, authenticated;
grant execute on function app.my_staff_id(), app.is_trip_supervisor(uuid) to authenticated;   -- used by RLS policies

-- ---------- settings: new scan-lock keys and value shapes for the keys slice 1 reads ----------
-- scan lock numbers are PROPOSED in design 4.9 ("e.g. 10 per minute"); editable by the owner.
insert into public.settings (key, value) values ('scan_failed_limit', '10'), ('scan_failed_window_seconds', '60');
alter table public.settings add constraint settings_slice1_shape check (
  case
    when key in ('one_way_price', 'round_trip_price') then
      case when jsonb_typeof(value) = 'number' then (value #>> '{}')::numeric > 0 else false end
    when key in ('scan_failed_limit', 'scan_failed_window_seconds') then
      case when jsonb_typeof(value) = 'number'
        then (value #>> '{}')::numeric >= 1 and (value #>> '{}')::numeric = trunc((value #>> '{}')::numeric)
        else false end
    when key in ('booking_open_time', 'booking_close_time', 'default_depart_time') then
      case when jsonb_typeof(value) = 'string' then (value #>> '{}') ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' else false end
    else true end);

-- ---------- trips: design 4.2 columns ----------
alter table public.trips drop constraint trips_status_check;
update public.trips set status = 'scheduled' where status = 'open';
alter table public.trips alter column status set default 'scheduled';
alter table public.trips add constraint trips_status_check check (status in ('scheduled', 'cancelled'));
alter table public.trips
  add column booking_opens_at timestamptz,
  add column booking_closes_at timestamptz,
  add column outbound_window_end timestamptz,
  add column cancel_reason text,
  add column cancelled_by uuid,
  add column cancelled_at timestamptz;
update public.trips t set
  booking_opens_at = app.cairo_ts(t.trip_date - 1, app.setting_time('booking_open_time')),
  booking_closes_at = app.cairo_ts(t.trip_date, app.setting_time('booking_close_time')),
  outbound_window_end = app.cairo_ts(t.trip_date, t.depart_time) + make_interval(mins => app.setting_int('outbound_absence_grace_minutes'));
alter table public.trips
  alter column booking_opens_at set not null,
  alter column booking_closes_at set not null,
  alter column outbound_window_end set not null,
  add constraint trips_window_order check (booking_closes_at > booking_opens_at),
  add constraint trips_cancel_fields check ((status = 'cancelled') =
    (cancelled_at is not null and cancelled_by is not null and cancel_reason is not null and btrim(cancel_reason) <> ''));
create index trips_status_date_idx on public.trips (status, trip_date);

-- ---------- return slots: attendance window + composite key for bookings ----------
alter table public.trip_return_slots add column return_window_end timestamptz;
update public.trip_return_slots s set return_window_end =
  app.cairo_ts((select t.trip_date from public.trips t where t.id = s.trip_id), s.return_time)
  + make_interval(mins => app.setting_int('return_absence_grace_minutes'));
alter table public.trip_return_slots alter column return_window_end set not null;
alter table public.trip_return_slots add constraint trip_return_slots_id_trip_key unique (id, trip_id);

create function app.fill_slot_window() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.return_window_end := app.cairo_ts((select t.trip_date from public.trips t where t.id = new.trip_id), new.return_time)
                           + make_interval(mins => app.setting_int('return_absence_grace_minutes'));
  return new;
end $$;
revoke all on function app.fill_slot_window() from public, anon, authenticated;
create trigger trip_return_slots_window before insert on public.trip_return_slots
  for each row execute function app.fill_slot_window();

-- ---------- read access: owner, or the supervisor assigned to the trip (members come with bookings) ----------
drop policy trips_staff_select on public.trips;
drop policy trip_return_slots_staff_select on public.trip_return_slots;
drop policy trip_supervisors_staff_select on public.trip_supervisors;
create policy trips_select on public.trips for select to authenticated
  using (app.is_owner() or app.is_trip_supervisor(id));
create policy trip_return_slots_select on public.trip_return_slots for select to authenticated
  using (app.is_owner() or app.is_trip_supervisor(trip_id));
create policy trip_supervisors_select on public.trip_supervisors for select to authenticated
  using (app.is_owner() or staff_id = app.my_staff_id());

-- ---------- create_trip: same signature, now fills the windows ----------
create or replace function public.create_trip(p_trip_date date, p_return_times time[], p_supervisor_ids uuid[], p_depart_time time default null)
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
  v_depart := coalesce(p_depart_time, app.setting_time('default_depart_time'));
  begin
    insert into public.trips (trip_date, depart_time, booking_opens_at, booking_closes_at, outbound_window_end)
    values (p_trip_date, v_depart,
            app.cairo_ts(p_trip_date - 1, app.setting_time('booking_open_time')),
            app.cairo_ts(p_trip_date, app.setting_time('booking_close_time')),
            app.cairo_ts(p_trip_date, v_depart) + make_interval(mins => app.setting_int('outbound_absence_grace_minutes')))
    returning * into v_trip;
  exception when unique_violation then
    raise exception 'a trip already exists for this date' using errcode = '23505';
  end;
  insert into public.trip_return_slots (trip_id, return_time)
    select v_trip.id, t from unnest(p_return_times) t;
  insert into public.trip_supervisors (trip_id, staff_id)
    select v_trip.id, s from (select distinct unnest(p_supervisor_ids) s) x;
  return v_trip;
end $$;
