-- Slice 1, step C: attendance events, scan attempts, QR/code/search check-in, return-time change, read views (design 4.5, 4.7, 4.9).
-- attendance_corrections (slice 3) is not created; the derived state below simply has no "corrected" branch yet.

-- ---------- tables (append-only ledgers) ----------
create table public.attendance_events (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null,
  trip_id uuid not null,
  direction text not null check (direction in ('outbound', 'return')),
  return_slot_id uuid,
  method text not null check (method in ('qr', 'code', 'search')),
  occurred_at timestamptz not null,
  recorded_at timestamptz not null default now(),
  late_entry_reason text,
  recorded_by uuid not null default auth.uid(),
  constraint attendance_events_booking_fk foreign key (booking_id, trip_id) references public.bookings (id, trip_id),
  constraint attendance_events_slot_fk foreign key (return_slot_id, trip_id) references public.trip_return_slots (id, trip_id),
  constraint attendance_events_once unique (booking_id, direction),
  constraint attendance_events_slot_rule check ((direction = 'return') = (return_slot_id is not null)),
  constraint attendance_events_reason_not_blank check (late_entry_reason is null or btrim(late_entry_reason) <> ''),
  constraint attendance_events_not_future check (occurred_at <= recorded_at)
);
create index attendance_events_trip_dir_idx on public.attendance_events (trip_id, direction);

create table public.scan_attempts (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid references public.trips (id),
  staff_id uuid not null references public.staff (id),
  method text not null check (method in ('qr', 'code', 'search')),
  token_hash_prefix text,                        -- never the raw token
  result text not null check (result in ('accepted', 'duplicate', 'not_booked', 'wrong_trip', 'invalid', 'no_outbound', 'window_closed', 'rate_limited')),
  booking_id uuid references public.bookings (id),
  created_at timestamptz not null default now()
);
create index scan_attempts_staff_idx on public.scan_attempts (staff_id, created_at);

-- ---------- triggers ----------
-- DB-level last line of defence for an attendance row: live booking, live trip, assigned staff, return after outbound, window rule.
create function app.check_attendance_event() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_b public.bookings;
  v_t public.trips;
  v_end timestamptz;
begin
  select * into v_b from public.bookings where id = new.booking_id;
  select * into v_t from public.trips where id = new.trip_id;
  if v_b.status <> 'booked' or v_t.status <> 'scheduled' then
    raise exception 'no attendance on a cancelled booking or trip' using errcode = '23514';
  end if;
  if not (app.is_owner() or app.is_trip_supervisor(new.trip_id)) then
    raise exception 'only the owner or an assigned supervisor can record attendance' using errcode = '42501';
  end if;
  if new.direction = 'return' then
    if v_b.direction <> 'round_trip' or new.return_slot_id is distinct from v_b.return_slot_id then
      raise exception 'return attendance needs a round-trip booking and its own return time' using errcode = '23514';
    end if;
    if not exists (select 1 from public.attendance_events e where e.booking_id = new.booking_id and e.direction = 'outbound') then
      raise exception 'the outbound ride must be recorded first' using errcode = '23514';
    end if;
    select s.return_window_end into v_end from public.trip_return_slots s where s.id = new.return_slot_id;
  else
    v_end := v_t.outbound_window_end;
  end if;
  if new.recorded_at > v_end and (new.late_entry_reason is null or new.occurred_at > v_end) then
    raise exception 'the recording window is closed' using errcode = '23514';
  end if;
  return new;
end $$;
revoke all on function app.check_attendance_event() from public, anon, authenticated;
create trigger attendance_events_check before insert on public.attendance_events
  for each row execute function app.check_attendance_event();
create trigger attendance_events_no_change before update or delete on public.attendance_events
  for each row execute function app.forbid_modification();
create trigger attendance_events_no_truncate before truncate on public.attendance_events
  for each statement execute function app.forbid_modification();
create trigger scan_attempts_no_change before update or delete on public.scan_attempts
  for each row execute function app.forbid_modification();
create trigger scan_attempts_no_truncate before truncate on public.scan_attempts
  for each statement execute function app.forbid_modification();
create trigger attendance_events_audit after insert on public.attendance_events
  for each row execute function app.audit_row('id');

-- ---------- RLS + grants ----------
alter table public.attendance_events enable row level security;
alter table public.scan_attempts enable row level security;
revoke all on public.attendance_events, public.scan_attempts from anon, authenticated;
grant select on public.attendance_events, public.scan_attempts to authenticated;
create policy attendance_events_select on public.attendance_events for select to authenticated
  using (app.is_owner() or app.is_trip_supervisor(trip_id)
         or exists (select 1 from public.bookings b where b.id = booking_id and b.member_id = app.current_member_id()));
create policy scan_attempts_owner_select on public.scan_attempts for select to authenticated using (app.is_owner());

-- ---------- views (security_invoker: they obey the caller's RLS) ----------
-- Derived attendance state (design section 3). Nothing here is stored.
create view public.booking_attendance with (security_invoker = true) as
select b.id as booking_id, b.trip_id, b.member_id, b.status as booking_status, b.direction,
  case when b.status <> 'booked' or t.status = 'cancelled' then 'not_applicable'
       when eo.id is not null then 'present'
       when now() > t.outbound_window_end then 'absent'
       else 'pending' end as outbound_state,
  case when b.status <> 'booked' or t.status = 'cancelled' then 'not_applicable'
       when b.direction <> 'round_trip' or eo.id is null then 'not_evaluated'
       when er.id is not null then 'present'
       when now() > s.return_window_end then 'absent'
       else 'pending' end as return_state,
  eo.occurred_at as outbound_at, er.occurred_at as return_at
from public.bookings b
join public.trips t on t.id = b.trip_id
left join public.trip_return_slots s on s.id = b.return_slot_id
left join public.attendance_events eo on eo.booking_id = b.id and eo.direction = 'outbound'
left join public.attendance_events er on er.booking_id = b.id and er.direction = 'return';

-- Expected cash for a trip (owner only): base + upgrade + corrections of cash bookings that rode (have an outbound event).
create view public.trip_expected_cash with (security_invoker = true) as
select b.trip_id,
  coalesce(sum(c.amount) filter (where c.kind = 'base'), 0) as base_total,
  coalesce(sum(c.amount) filter (where c.kind = 'return_leg_upgrade'), 0) as upgrade_total,
  coalesce(sum(c.amount) filter (where c.kind = 'correction'), 0) as correction_total,
  coalesce(sum(c.amount), 0) as expected_total
from public.bookings b
join public.booking_charges c on c.booking_id = b.id
where b.status = 'booked' and b.pay_method = 'cash' and app.is_owner()
  and exists (select 1 from public.attendance_events e where e.booking_id = b.id and e.direction = 'outbound')
group by b.trip_id;

revoke all on public.booking_attendance, public.trip_expected_cash from anon;
grant select on public.booking_attendance, public.trip_expected_cash to authenticated;

-- ---------- RPCs ----------
-- Check a passenger in/out by QR token, short code, or by picking them from the roster ('search').
-- Business results come back as {ok, result}; every result is logged in scan_attempts; only permission/malformed calls raise.
create function public.record_attendance(p_trip_id uuid, p_method text, p_credential text, p_direction text,
  p_idempotency_key uuid, p_occurred_at timestamptz default null, p_late_reason text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_staff public.staff;
  v_trip public.trips;
  v_booking public.bookings;
  v_member public.members;
  v_event public.attendance_events;
  v_slot public.trip_return_slots;
  v_hash text;
  v_prev jsonb;
  v_result text;
  v_end timestamptz;
  v_occurred timestamptz;
  v_late boolean := false;
  v_fail int;
  v_out jsonb;
begin
  if v_uid is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select * into v_staff from public.staff where auth_user_id = v_uid and active;
  if not found then raise exception 'staff only' using errcode = '42501'; end if;
  if p_method is null or p_method not in ('qr', 'code', 'search') or p_direction is null or p_direction not in ('outbound', 'return')
     or p_credential is null or btrim(p_credential) = '' or p_idempotency_key is null or p_trip_id is null then
    raise exception 'invalid request' using errcode = '22023';
  end if;
  select * into v_trip from public.trips where id = p_trip_id;
  if not found then raise exception 'trip not found' using errcode = '22023'; end if;
  if v_staff.role = 'supervisor' and not app.is_trip_supervisor(p_trip_id) then
    raise exception 'not assigned to this trip' using errcode = '42501';
  end if;
  v_hash := md5(concat_ws('|', p_trip_id, p_method, p_credential, p_direction, p_occurred_at, p_late_reason));
  v_prev := app.idem_lookup(v_uid, p_idempotency_key, 'record_attendance', v_hash);
  if v_prev is not null then return v_prev || jsonb_build_object('replayed', true); end if;

  <<resolve>> loop
    if p_method = 'code' then
      select count(*) into v_fail from public.scan_attempts a
       where a.staff_id = v_staff.id and a.method = 'code' and a.result in ('not_booked', 'invalid', 'wrong_trip')
         and a.created_at > now() - make_interval(secs => app.setting_int('scan_failed_window_seconds'));
      if v_fail >= app.setting_int('scan_failed_limit') then v_result := 'rate_limited'; exit resolve; end if;
      select * into v_booking from public.bookings where trip_id = p_trip_id and booking_code = upper(btrim(p_credential));
      if not found then v_result := 'not_booked'; exit resolve; end if;
    elsif p_method = 'qr' then
      select * into v_booking from public.bookings where qr_token = btrim(p_credential);
      if not found then v_result := 'invalid'; exit resolve; end if;
      if v_booking.trip_id <> p_trip_id then v_result := 'wrong_trip'; exit resolve; end if;
    else
      if btrim(p_credential) !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_result := 'invalid'; exit resolve; end if;
      select * into v_booking from public.bookings where id = btrim(p_credential)::uuid;
      if not found then v_result := 'invalid'; exit resolve; end if;
      if v_booking.trip_id <> p_trip_id then v_result := 'wrong_trip'; exit resolve; end if;
    end if;
    if v_booking.status <> 'booked' or v_trip.status <> 'scheduled' then v_result := 'not_booked'; exit resolve; end if;
    if p_direction = 'return' then
      if v_booking.direction <> 'round_trip' then v_result := 'not_booked'; exit resolve; end if;
      if not exists (select 1 from public.attendance_events e where e.booking_id = v_booking.id and e.direction = 'outbound') then
        v_result := 'no_outbound'; exit resolve;
      end if;
      select * into v_slot from public.trip_return_slots where id = v_booking.return_slot_id;
      v_end := v_slot.return_window_end;
    else
      v_end := v_trip.outbound_window_end;
    end if;
    select * into v_event from public.attendance_events where booking_id = v_booking.id and direction = p_direction;
    if found then v_result := 'duplicate'; exit resolve; end if;
    if now() > v_end then
      -- after the window: only a late entry with a written reason and an actual time before the window ended
      if p_late_reason is null or btrim(p_late_reason) = '' or p_occurred_at is null or p_occurred_at > v_end or p_occurred_at > now() then
        v_result := 'window_closed'; exit resolve;
      end if;
      v_late := true;
      v_occurred := p_occurred_at;
    else
      v_occurred := now();
    end if;
    begin
      insert into public.attendance_events (booking_id, trip_id, direction, return_slot_id, method, occurred_at, late_entry_reason, recorded_by)
      values (v_booking.id, p_trip_id, p_direction, case when p_direction = 'return' then v_booking.return_slot_id end,
              p_method, v_occurred, case when v_late then btrim(p_late_reason) end, v_uid)
      returning * into v_event;
      v_result := 'accepted';
    exception when unique_violation then          -- two supervisors at the same moment: one event only
      select * into v_event from public.attendance_events where booking_id = v_booking.id and direction = p_direction;
      v_result := 'duplicate';
    end;
    exit resolve;
  end loop;

  insert into public.scan_attempts (trip_id, staff_id, method, token_hash_prefix, result, booking_id)
  values (p_trip_id, v_staff.id, p_method,
          case when p_method = 'qr' then left(encode(sha256(convert_to(btrim(p_credential), 'utf8')), 'hex'), 8) end,
          v_result, v_booking.id);

  v_out := jsonb_build_object('ok', v_result = 'accepted', 'result', v_result);
  if v_booking.id is not null and v_result in ('accepted', 'duplicate', 'no_outbound', 'window_closed') then
    select * into v_member from public.members where id = v_booking.member_id;
    v_out := v_out || jsonb_build_object(
      'first_name', split_part(btrim(v_member.full_name), ' ', 1),
      'phone_last3', right(v_member.phone, 3),
      'faculty', (select f.name from public.faculties f where f.id = v_member.faculty_id),
      'booking_direction', v_booking.direction,
      'return_time', (select s.return_time from public.trip_return_slots s where s.id = v_booking.return_slot_id),
      'direction', p_direction);
  end if;
  if v_result in ('accepted', 'duplicate') then
    v_out := v_out || jsonb_build_object('event_at', v_event.recorded_at, 'late', v_event.late_entry_reason is not null);
  end if;
  if v_result = 'duplicate' then
    v_out := v_out || jsonb_build_object('recorded_by',
      split_part(coalesce((select s.email from public.staff s where s.auth_user_id = v_event.recorded_by), 'owner'), '@', 1));
  end if;
  perform app.idem_store(v_uid, p_idempotency_key, 'record_attendance', v_hash,
                         case when v_result = 'accepted' then 'accepted' else 'rejected' end,
                         case when v_result <> 'accepted' then v_result end, v_out);
  return v_out;
end $$;

-- Change a round-trip passenger's return time. Member: own booking until the booking window closes.
-- Assigned supervisor: on the trip day. Owner: any time. Never after the return ride was recorded.
create function public.change_return_slot(p_booking_id uuid, p_new_slot_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_b public.bookings;
  v_trip public.trips;
  v_slot public.trip_return_slots;
  v_own boolean;
  v_owner boolean := app.is_owner();
  v_sup boolean;
  v_ok boolean;
begin
  if auth.uid() is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found then return jsonb_build_object('ok', false, 'code', 'not_found'); end if;
  v_own := v_b.member_id is not distinct from app.current_member_id();
  v_sup := app.is_trip_supervisor(v_b.trip_id);
  if not (v_own or v_owner or v_sup) then return jsonb_build_object('ok', false, 'code', 'not_found'); end if;
  select * into v_trip from public.trips where id = v_b.trip_id;
  if v_b.status <> 'booked' then return jsonb_build_object('ok', false, 'code', 'not_booked'); end if;
  if v_b.direction <> 'round_trip' then return jsonb_build_object('ok', false, 'code', 'one_way'); end if;
  select * into v_slot from public.trip_return_slots where id = p_new_slot_id and trip_id = v_b.trip_id;
  if not found then return jsonb_build_object('ok', false, 'code', 'invalid_return_slot'); end if;
  if v_slot.id = v_b.return_slot_id then return jsonb_build_object('ok', true, 'code', 'unchanged'); end if;
  if exists (select 1 from public.attendance_events e where e.booking_id = v_b.id and e.direction = 'return') then
    return jsonb_build_object('ok', false, 'code', 'return_recorded');
  end if;
  v_ok := (v_own and now() < v_trip.booking_closes_at) or v_owner
          or (v_sup and (now() at time zone 'Africa/Cairo')::date = v_trip.trip_date);
  if not v_ok then
    return jsonb_build_object('ok', false, 'code', case when v_own and not v_sup then 'window_closed' else 'not_trip_day' end);
  end if;
  if not v_own or v_sup or v_owner then
    if v_slot.return_window_end <= now() then return jsonb_build_object('ok', false, 'code', 'slot_passed'); end if;
  end if;
  update public.bookings set return_slot_id = p_new_slot_id where id = v_b.id;
  return jsonb_build_object('ok', true, 'code', 'changed');
end $$;

-- A trip's passengers. Supervisors get the first name and last 3 phone digits only; the owner also gets name and phone.
create function public.trip_roster(p_trip_id uuid)
returns table (booking_id uuid, first_name text, phone_last3 text, full_name text, phone text, faculty text,
               booking_direction text, return_time time, booking_status text, outbound_state text, return_state text,
               outbound_at timestamptz, return_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare v_owner boolean := app.is_owner();
begin
  if not (v_owner or app.is_trip_supervisor(p_trip_id)) then
    raise exception 'owner or assigned supervisor only' using errcode = '42501';
  end if;
  return query
    select b.id, split_part(btrim(m.full_name), ' ', 1), right(m.phone, 3),
           case when v_owner then m.full_name end, case when v_owner then m.phone end,
           f.name, b.direction, s.return_time, b.status, ba.outbound_state, ba.return_state, ba.outbound_at, ba.return_at
    from public.bookings b
    join public.members m on m.id = b.member_id
    left join public.faculties f on f.id = m.faculty_id
    left join public.trip_return_slots s on s.id = b.return_slot_id
    join public.booking_attendance ba on ba.booking_id = b.id
    where b.trip_id = p_trip_id
    order by b.created_at;
end $$;

revoke all on function public.record_attendance(uuid, text, text, text, uuid, timestamptz, text),
  public.change_return_slot(uuid, uuid), public.trip_roster(uuid) from public, anon;
grant execute on function public.record_attendance(uuid, text, text, text, uuid, timestamptz, text),
  public.change_return_slot(uuid, uuid), public.trip_roster(uuid) to authenticated;
