-- Slice 1, step B: daily cash bookings + their charge (design 4.4), atomic and idempotent RPCs.
-- Not created here (later slices): subscription_id / approval_id columns, credit/unresolved pay methods,
-- guest and walk-in sources, return_leg_upgrade writers. Those arrive by ALTER when their tables exist.

-- ---------- tables ----------
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips (id),
  member_id uuid not null references public.members (id),
  source text not null default 'self' check (source = 'self'),
  direction text not null check (direction in ('round_trip', 'one_way')),
  return_slot_id uuid,
  pay_method text not null default 'cash' check (pay_method = 'cash'),
  status text not null default 'booked' check (status in ('booked', 'cancelled', 'trip_cancelled')),
  qr_token text not null,
  booking_code text not null,
  idempotency_key uuid not null,
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancelled_by uuid,
  constraint bookings_return_slot_fk foreign key (return_slot_id, trip_id) references public.trip_return_slots (id, trip_id),
  constraint bookings_id_trip_key unique (id, trip_id),
  constraint bookings_qr_token_key unique (qr_token),
  constraint bookings_trip_code_key unique (trip_id, booking_code),
  constraint bookings_idempotency_key unique (created_by, idempotency_key),
  constraint bookings_return_slot_rule check ((direction = 'round_trip') = (return_slot_id is not null)),
  constraint bookings_cancel_fields check ((status in ('cancelled', 'trip_cancelled')) = (cancelled_at is not null))
);
-- one live booking per member per trip: no double booking, no double charge
create unique index bookings_one_active_per_member_trip on public.bookings (trip_id, member_id) where status = 'booked';
create index bookings_trip_status_idx on public.bookings (trip_id, status);
create index bookings_member_trip_idx on public.bookings (member_id, trip_id);

create table public.booking_charges (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings (id),
  kind text not null check (kind in ('base', 'return_leg_upgrade', 'correction')),
  amount numeric(10, 2) not null check (amount <> 0),
  correction_of uuid references public.booking_charges (id),
  reason text,
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  idempotency_key uuid,
  constraint booking_charges_positive check (kind = 'correction' or amount > 0),
  constraint booking_charges_correction_fields check
    ((kind = 'correction') = (correction_of is not null and reason is not null and btrim(reason) <> ''))
);
create unique index booking_charges_one_base on public.booking_charges (booking_id) where kind = 'base';
create unique index booking_charges_one_upgrade on public.booking_charges (booking_id) where kind = 'return_leg_upgrade';
create index booking_charges_booking_idx on public.booking_charges (booking_id);

-- ---------- private helpers ----------
create function app.new_qr_token() returns text
language sql volatile set search_path = '' as $$
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')   -- 2 x 122 random bits from the server CSPRNG
$$;
create function app.new_booking_code() returns text
language plpgsql volatile set search_path = '' as $$
declare
  v_alpha constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';    -- no I, L, O, 0, 1
  v_bytes bytea := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
  v_out text := '';
begin
  for i in 0..5 loop
    v_out := v_out || substr(v_alpha, (get_byte(v_bytes, i) % length(v_alpha)) + 1, 1);
  end loop;
  return v_out;
end $$;

-- Idempotency: serialize same (actor,key) callers, replay the stored result, reject key reuse with another request.
create function app.idem_lookup(p_actor uuid, p_key uuid, p_op text, p_hash text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.idempotency_keys;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_actor::text || p_key::text, 0));
  select * into r from public.idempotency_keys where actor_id = p_actor and key = p_key;
  if found then
    if r.operation <> p_op or r.request_hash <> p_hash then
      raise exception 'idempotency key reused with a different request' using errcode = '22023';
    end if;
    return r.result;
  end if;
  return null;
end $$;
create function app.idem_store(p_actor uuid, p_key uuid, p_op text, p_hash text, p_outcome text, p_code text, p_result jsonb) returns void
language sql security definer set search_path = '' as $$
  insert into public.idempotency_keys (actor_id, key, operation, request_hash, outcome, reject_code, result)
  values (p_actor, p_key, p_op, p_hash, p_outcome, p_code, p_result)
$$;

create function app.bookings_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.trip_id <> old.trip_id or new.member_id <> old.member_id or new.source <> old.source
     or new.direction <> old.direction or new.pay_method <> old.pay_method
     or new.qr_token <> old.qr_token or new.booking_code <> old.booking_code
     or new.created_by <> old.created_by or new.created_at <> old.created_at
     or new.idempotency_key <> old.idempotency_key then
    raise exception 'booking identity columns are immutable' using errcode = '42501';
  end if;
  if old.status <> 'booked' and new.status <> old.status then
    raise exception 'a finished booking cannot change state' using errcode = '42501';
  end if;
  return new;
end $$;

revoke all on function app.new_qr_token(), app.new_booking_code(), app.idem_lookup(uuid, uuid, text, text),
  app.idem_store(uuid, uuid, text, text, text, text, jsonb), app.bookings_guard() from public, anon, authenticated;

-- ---------- triggers ----------
create trigger bookings_guard before update on public.bookings
  for each row execute function app.bookings_guard();
create trigger bookings_no_delete before delete or truncate on public.bookings
  for each statement execute function app.forbid_modification();
create trigger booking_charges_no_change before update or delete on public.booking_charges
  for each row execute function app.forbid_modification();
create trigger booking_charges_no_truncate before truncate on public.booking_charges
  for each statement execute function app.forbid_modification();
create trigger bookings_audit after insert or update on public.bookings
  for each row execute function app.audit_row('id', 'qr_token,booking_code');
create trigger booking_charges_audit after insert on public.booking_charges
  for each row execute function app.audit_row('id');

-- ---------- RLS + grants (reads only; every write goes through the RPCs below) ----------
alter table public.bookings enable row level security;
alter table public.booking_charges enable row level security;
revoke all on public.bookings, public.booking_charges from anon, authenticated;
-- qr_token, booking_code and idempotency_key are deliberately not readable directly; members get them from my_bookings()
grant select (id, trip_id, member_id, source, direction, return_slot_id, pay_method, status, created_by, created_at, cancelled_at, cancelled_by)
  on public.bookings to authenticated;
grant select on public.booking_charges to authenticated;

create policy bookings_select on public.bookings for select to authenticated
  using (member_id = app.current_member_id() or app.is_owner() or app.is_trip_supervisor(trip_id));
create policy booking_charges_select on public.booking_charges for select to authenticated
  using (app.is_owner() or exists (select 1 from public.bookings b where b.id = booking_id and b.member_id = app.current_member_id()));

-- members see the trips in their booking window, and any trip they booked
create policy trips_member_select on public.trips for select to authenticated
  using (app.current_member_id() is not null and (
    (status = 'scheduled' and now() >= booking_opens_at and now() < booking_closes_at)
    or exists (select 1 from public.bookings b where b.trip_id = trips.id and b.member_id = app.current_member_id())));
create policy trip_return_slots_member_select on public.trip_return_slots for select to authenticated
  using (exists (select 1 from public.trips t where t.id = trip_id) and app.current_member_id() is not null);

-- ---------- RPCs ----------
-- Trips a member can book right now (no supervisor identities exposed).
create function public.get_bookable_trips()
returns table (trip_id uuid, trip_date date, depart_time time, booking_closes_at timestamptz, return_slots jsonb, my_booking_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_member uuid := app.current_member_id();
begin
  if v_member is null then raise exception 'registered member only' using errcode = '42501'; end if;
  return query
    select t.id, t.trip_date, t.depart_time, t.booking_closes_at,
           (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'return_time', s.return_time) order by s.return_time), '[]'::jsonb)
              from public.trip_return_slots s where s.trip_id = t.id),
           (select b.id from public.bookings b where b.trip_id = t.id and b.member_id = v_member and b.status = 'booked')
    from public.trips t
    where app.trip_bookable(t.id) and now() >= t.booking_opens_at and now() < t.booking_closes_at
    order by t.trip_date;
end $$;

-- The caller's own bookings, including the QR token and short code.
create function public.my_bookings()
returns table (booking_id uuid, trip_id uuid, trip_date date, status text, direction text, return_time time,
               qr_token text, booking_code text, amount numeric, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare v_member uuid := app.current_member_id();
begin
  if v_member is null then raise exception 'registered member only' using errcode = '42501'; end if;
  return query
    select b.id, b.trip_id, t.trip_date, b.status, b.direction, s.return_time, b.qr_token, b.booking_code,
           (select c.amount from public.booking_charges c where c.booking_id = b.id and c.kind = 'base'), b.created_at
    from public.bookings b join public.trips t on t.id = b.trip_id
    left join public.trip_return_slots s on s.id = b.return_slot_id
    where b.member_id = v_member
    order by t.trip_date desc, b.created_at desc;
end $$;

-- Book a daily cash ride. One transaction: booking + charge + idempotency record. Business refusals are returned
-- as {ok:false, code}; only permission/malformed calls raise.
create function public.create_booking(p_trip_id uuid, p_direction text, p_return_slot_id uuid, p_idempotency_key uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_member public.members;
  v_trip public.trips;
  v_hash text;
  v_prev jsonb;
  v_code text;
  v_price numeric;
  v_booking public.bookings;
  v_con text;
  v_try int := 0;
  v_result jsonb;
begin
  if v_uid is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select * into v_member from public.members where auth_user_id = v_uid;
  if not found then raise exception 'registered member only' using errcode = '42501'; end if;
  if p_idempotency_key is null or p_trip_id is null or p_direction is null or p_direction not in ('round_trip', 'one_way') then
    raise exception 'invalid request' using errcode = '22023';
  end if;
  v_hash := md5(concat_ws('|', p_trip_id, p_direction, p_return_slot_id));
  v_prev := app.idem_lookup(v_uid, p_idempotency_key, 'create_booking', v_hash);
  if v_prev is not null then return v_prev || jsonb_build_object('replayed', true); end if;

  <<checks>> loop
    if v_member.status <> 'active' then v_code := 'member_blocked'; exit checks; end if;
    select * into v_trip from public.trips where id = p_trip_id for share;   -- serializes with cancel_trip
    if not found then v_code := 'trip_not_found'; exit checks; end if;
    if v_trip.status = 'cancelled' then v_code := 'trip_cancelled'; exit checks; end if;
    if now() < v_trip.booking_opens_at then v_code := 'window_not_open'; exit checks; end if;
    if now() >= v_trip.booking_closes_at then v_code := 'window_closed'; exit checks; end if;
    if not app.trip_bookable(p_trip_id) then v_code := 'trip_unavailable'; exit checks; end if;
    if p_direction = 'round_trip' then
      if p_return_slot_id is null or not exists (select 1 from public.trip_return_slots s where s.id = p_return_slot_id and s.trip_id = p_trip_id) then
        v_code := 'invalid_return_slot'; exit checks;
      end if;
    elsif p_return_slot_id is not null then
      v_code := 'invalid_return_slot'; exit checks;
    end if;
    if exists (select 1 from public.bookings b where b.trip_id = p_trip_id and b.member_id = v_member.id and b.status = 'booked') then
      v_code := 'already_booked'; exit checks;
    end if;
    v_price := app.setting_text(case when p_direction = 'one_way' then 'one_way_price' else 'round_trip_price' end)::numeric;
    loop
      v_try := v_try + 1;
      begin
        insert into public.bookings (trip_id, member_id, direction, return_slot_id, qr_token, booking_code, idempotency_key, created_by)
        values (p_trip_id, v_member.id, p_direction, p_return_slot_id, app.new_qr_token(), app.new_booking_code(), p_idempotency_key, v_uid)
        returning * into v_booking;
        exit;
      exception when unique_violation then
        get stacked diagnostics v_con = constraint_name;
        if v_con = 'bookings_trip_code_key' and v_try < 8 then
          null;                                   -- code collision inside the trip: draw a new one
        elsif v_con = 'bookings_one_active_per_member_trip' then
          v_code := 'already_booked'; exit;       -- a parallel request with another key won
        else
          raise;
        end if;
      end;
    end loop;
    exit checks;
  end loop;

  if v_code is not null then
    v_result := jsonb_build_object('ok', false, 'code', v_code);
    perform app.idem_store(v_uid, p_idempotency_key, 'create_booking', v_hash, 'rejected', v_code, v_result);
    return v_result;
  end if;
  insert into public.booking_charges (booking_id, kind, amount, created_by, idempotency_key)
  values (v_booking.id, 'base', v_price, v_uid, p_idempotency_key);
  v_result := jsonb_build_object('ok', true, 'code', 'booked', 'booking', jsonb_build_object(
    'id', v_booking.id, 'trip_id', v_booking.trip_id, 'direction', v_booking.direction,
    'return_slot_id', v_booking.return_slot_id, 'qr_token', v_booking.qr_token, 'booking_code', v_booking.booking_code,
    'amount', v_price, 'booking_closes_at', v_trip.booking_closes_at));
  perform app.idem_store(v_uid, p_idempotency_key, 'create_booking', v_hash, 'accepted', null, v_result);
  return v_result;
end $$;

-- Cancel a booking inside the booking window (member: own; owner: any). Supervisors cannot cancel.
create function public.cancel_booking(p_booking_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_b public.bookings;
  v_trip public.trips;
  v_owner boolean := app.is_owner();
begin
  if v_uid is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  if not v_owner and app.current_member_id() is null then raise exception 'members and the owner only' using errcode = '42501'; end if;
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found or not (v_owner or v_b.member_id = app.current_member_id()) then
    return jsonb_build_object('ok', false, 'code', 'not_found');
  end if;
  if v_b.status = 'cancelled' then return jsonb_build_object('ok', true, 'code', 'already_cancelled'); end if;
  if v_b.status = 'trip_cancelled' then return jsonb_build_object('ok', false, 'code', 'trip_cancelled'); end if;
  select * into v_trip from public.trips where id = v_b.trip_id;
  if now() >= v_trip.booking_closes_at then return jsonb_build_object('ok', false, 'code', 'window_closed'); end if;
  update public.bookings set status = 'cancelled', cancelled_at = now(), cancelled_by = v_uid where id = v_b.id;
  return jsonb_build_object('ok', true, 'code', 'cancelled');
end $$;

-- Owner cancels a trip: trip + every live booking in one transaction; repeating it changes nothing more.
create function public.cancel_trip(p_trip_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_trip public.trips;
  v_n int;
begin
  if not app.is_owner() then raise exception 'owner only' using errcode = '42501'; end if;
  if p_reason is null or btrim(p_reason) = '' then raise exception 'a reason is required' using errcode = '22023'; end if;
  select * into v_trip from public.trips where id = p_trip_id for update;
  if not found then raise exception 'trip not found' using errcode = '22023'; end if;
  if v_trip.status = 'cancelled' then return jsonb_build_object('ok', true, 'code', 'already_cancelled', 'cancelled_bookings', 0); end if;
  update public.trips set status = 'cancelled', cancel_reason = btrim(p_reason), cancelled_by = v_uid, cancelled_at = now() where id = p_trip_id;
  update public.bookings set status = 'trip_cancelled', cancelled_at = now(), cancelled_by = v_uid
   where trip_id = p_trip_id and status = 'booked';
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'code', 'cancelled', 'cancelled_bookings', v_n);
end $$;

revoke all on function public.get_bookable_trips(), public.my_bookings(), public.create_booking(uuid, text, uuid, uuid),
  public.cancel_booking(uuid), public.cancel_trip(uuid, text) from public, anon;
grant execute on function public.get_bookable_trips(), public.my_bookings(), public.create_booking(uuid, text, uuid, uuid),
  public.cancel_booking(uuid), public.cancel_trip(uuid, text) to authenticated;
