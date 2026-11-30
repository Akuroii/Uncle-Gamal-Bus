-- Group 1: foundation (identity, settings, audit, idempotency).
-- Decisions applied: 3 roles only (owner, supervisor, member); RLS on every table;
-- append-only audit_log; no backup owner (DB-enforced single active owner).

create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated;

-- ---------- tables ----------
create table public.faculties (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint faculties_name_key unique (name)
);

create table public.settings (
  key text primary key,
  value jsonb not null,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  constraint settings_absence_grace_range check (
    case when key in ('outbound_absence_grace_minutes', 'return_absence_grace_minutes')
      then jsonb_typeof(value) = 'number' and (value #>> '{}')::numeric between 0 and 300
      else true end)
);

create table public.staff (
  id uuid primary key default gen_random_uuid(),
  email text not null,
  auth_user_id uuid unique references auth.users (id) on delete set null,
  role text not null check (role in ('owner', 'supervisor')),
  active boolean not null default true,
  added_by uuid,
  created_at timestamptz not null default now(),
  constraint staff_email_normalized check (email = lower(btrim(email)) and email <> '')
);
create unique index staff_email_key on public.staff (email);
-- Decision: no backup owner. At most one active owner, enforced by the database.
create unique index staff_single_active_owner on public.staff ((true)) where role = 'owner' and active;

create table public.members (
  id uuid primary key default gen_random_uuid(),
  auth_user_id uuid unique references auth.users (id) on delete set null,
  full_name text not null check (char_length(btrim(full_name)) >= 2),
  phone text check (phone is null or phone ~ '^[0-9+]{7,15}$'),
  email text,
  faculty_id uuid references public.faculties (id),
  status text not null default 'active' check (status in ('active', 'blocked')),
  created_at timestamptz not null default now()
);
create index members_full_name_idx on public.members (lower(full_name));
create index members_phone_idx on public.members (phone);

create table public.operating_exceptions (
  id uuid primary key default gen_random_uuid(),
  exception_date date not null,
  kind text not null check (kind in ('closed', 'extra')),
  reason text not null check (char_length(btrim(reason)) > 0),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  constraint operating_exceptions_date_key unique (exception_date)
);

create table public.audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid,
  actor_role text,
  action text not null,
  entity_type text not null,
  entity_id text,
  before jsonb,
  after jsonb,
  request_id text,
  changed_fields text[],                   -- column NAMES that changed on UPDATE (never values of personal columns)
  created_at timestamptz not null default now()
);
create index audit_log_entity_idx on public.audit_log (entity_type, entity_id);
create index audit_log_actor_idx on public.audit_log (actor_id, created_at);

create table public.idempotency_keys (
  actor_id uuid not null,
  key uuid not null,
  operation text not null,
  request_hash text not null,
  client_reported_at timestamptz,          -- untrusted client info, never used for decisions
  received_at timestamptz not null default now(),
  outcome text not null check (outcome in ('accepted', 'rejected')),
  reject_code text,
  result jsonb,
  primary key (actor_id, key)
);

-- ---------- private helper functions (schema app, not exposed by the API) ----------
create function app.staff_role() returns text
language sql stable security definer set search_path = '' as $$
  select s.role from public.staff s where s.auth_user_id = auth.uid() and s.active limit 1
$$;
create function app.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(app.staff_role() = 'owner', false)
$$;
create function app.is_staff() returns boolean
language sql stable security definer set search_path = '' as $$
  select app.staff_role() is not null
$$;
create function app.current_member_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select m.id from public.members m where m.auth_user_id = auth.uid()
$$;

create function app.write_audit(p_action text, p_entity_type text, p_entity_id text, p_before jsonb, p_after jsonb,
                                p_changed text[] default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.audit_log (actor_id, actor_role, action, entity_type, entity_id, before, after, request_id, changed_fields)
  values (auth.uid(),
          coalesce(app.staff_role(), case when app.current_member_id() is not null then 'member' end, 'system'),
          p_action, p_entity_type, p_entity_id, p_before, p_after,
          nullif(current_setting('app.request_id', true), ''), p_changed);
end $$;

-- Trigger args: (1) primary-key column, (2) optional comma-separated personal columns that must never be stored.
-- UPDATE stores only the changed non-personal columns; INSERT/DELETE store the row minus the personal columns.
create function app.audit_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_pk text := coalesce(tg_argv[0], 'id');
  v_redact text[] := string_to_array(coalesce(tg_argv[1], ''), ',');
  v_o jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_n jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_id text;
  v_changed text[];
begin
  v_id := coalesce(v_n, v_o) ->> v_pk;
  if tg_op = 'UPDATE' then
    select array_agg(k order by k) into v_changed
    from jsonb_object_keys(v_n) k where v_n -> k is distinct from v_o -> k;
    v_o := (select coalesce(jsonb_object_agg(k, v_o -> k), '{}'::jsonb) from unnest(coalesce(v_changed, '{}')) k where k <> all (v_redact));
    v_n := (select coalesce(jsonb_object_agg(k, v_n -> k), '{}'::jsonb) from unnest(coalesce(v_changed, '{}')) k where k <> all (v_redact));
  else
    v_o := v_o - v_redact;
    v_n := v_n - v_redact;
  end if;
  perform app.write_audit(tg_table_name || '.' || lower(tg_op), tg_table_name,
                          v_id, v_o, v_n, v_changed);
  return case when tg_op = 'DELETE' then old else new end;
end $$;

create function app.forbid_modification() returns trigger language plpgsql as $$
begin
  raise exception 'table % is append-only', tg_table_name using errcode = '42501';
end $$;

create function app.normalize_staff() returns trigger language plpgsql as $$
begin
  new.email := lower(btrim(new.email));
  if tg_op = 'INSERT' then new.added_by := auth.uid(); end if;
  return new;
end $$;

create function app.protect_last_owner() returns trigger language plpgsql as $$
begin
  if old.role = 'owner' and old.active and (new.role <> 'owner' or not new.active) then
    raise exception 'the active owner cannot be demoted or deactivated here (owner transfer is an administrator action)'
      using errcode = '42501';
  end if;
  return new;
end $$;

create function app.touch_settings() returns trigger language plpgsql as $$
begin
  new.updated_by := auth.uid();
  new.updated_at := now();
  return new;
end $$;

-- ---------- triggers ----------
create trigger audit_log_no_update_delete before update or delete on public.audit_log
  for each row execute function app.forbid_modification();
create trigger audit_log_no_truncate before truncate on public.audit_log
  for each statement execute function app.forbid_modification();

create trigger staff_normalize before insert or update on public.staff
  for each row execute function app.normalize_staff();
create trigger staff_protect_owner before update on public.staff
  for each row execute function app.protect_last_owner();
create trigger settings_touch before update on public.settings
  for each row execute function app.touch_settings();

create trigger faculties_audit after insert or update or delete on public.faculties
  for each row execute function app.audit_row('id');
create trigger settings_audit after insert or update or delete on public.settings
  for each row execute function app.audit_row('key');
create trigger staff_audit after insert or update or delete on public.staff
  for each row execute function app.audit_row('id', 'email');
create trigger members_audit after insert or update or delete on public.members
  for each row execute function app.audit_row('id', 'full_name,phone,email');
create trigger operating_exceptions_audit after insert or update or delete on public.operating_exceptions
  for each row execute function app.audit_row('id');

-- ---------- function privileges for helpers ----------
revoke all on all functions in schema app from public, anon, authenticated;
grant execute on function app.staff_role(), app.is_owner(), app.is_staff(), app.current_member_id() to authenticated;

-- ---------- RLS + grants ----------
alter table public.faculties enable row level security;
alter table public.settings enable row level security;
alter table public.staff enable row level security;
alter table public.members enable row level security;
alter table public.operating_exceptions enable row level security;
alter table public.audit_log enable row level security;
alter table public.idempotency_keys enable row level security;

revoke all on public.faculties, public.settings, public.staff, public.members,
  public.operating_exceptions, public.audit_log, public.idempotency_keys from anon, authenticated;

-- faculties: everyone signed in reads; owner writes
grant select on public.faculties to authenticated;
grant insert (name, active), update (name, active) on public.faculties to authenticated;
create policy faculties_select on public.faculties for select to authenticated using (true);
create policy faculties_owner_insert on public.faculties for insert to authenticated with check (app.is_owner());
create policy faculties_owner_update on public.faculties for update to authenticated
  using (app.is_owner()) with check (app.is_owner());

-- settings: staff read, owner updates values only (new keys come from migrations)
grant select on public.settings to authenticated;
grant update (value) on public.settings to authenticated;
create policy settings_staff_select on public.settings for select to authenticated using (app.is_staff());
create policy settings_owner_update on public.settings for update to authenticated
  using (app.is_owner()) with check (app.is_owner());

-- staff: own row or owner reads; owner writes (auth_user_id only changes through claim_staff_account)
grant select on public.staff to authenticated;
grant insert (email, role), update (email, role, active) on public.staff to authenticated;
create policy staff_select on public.staff for select to authenticated
  using (auth_user_id = auth.uid() or app.is_owner());
create policy staff_owner_insert on public.staff for insert to authenticated with check (app.is_owner());
create policy staff_owner_update on public.staff for update to authenticated
  using (app.is_owner()) with check (app.is_owner());

-- members: own row or owner reads; a member edits only name and phone on their own row (faculty is chosen once at registration)
grant select on public.members to authenticated;
grant update (full_name, phone) on public.members to authenticated;
create policy members_select on public.members for select to authenticated
  using (auth_user_id = auth.uid() or app.is_owner());
create policy members_update_own on public.members for update to authenticated
  using (auth_user_id = auth.uid()) with check (auth_user_id = auth.uid());

-- operating_exceptions: staff read, owner writes
grant select, delete on public.operating_exceptions to authenticated;
grant insert (exception_date, kind, reason), update (kind, reason) on public.operating_exceptions to authenticated;
create policy operating_exceptions_select on public.operating_exceptions for select to authenticated using (app.is_staff());
create policy operating_exceptions_owner_insert on public.operating_exceptions for insert to authenticated with check (app.is_owner());
create policy operating_exceptions_owner_update on public.operating_exceptions for update to authenticated
  using (app.is_owner()) with check (app.is_owner());
create policy operating_exceptions_owner_delete on public.operating_exceptions for delete to authenticated using (app.is_owner());

-- audit_log: owner reads; nobody writes directly
grant select on public.audit_log to authenticated;
create policy audit_log_owner_select on public.audit_log for select to authenticated using (app.is_owner());

-- idempotency_keys: no policies and no grants. Only SECURITY DEFINER functions touch it.

-- ---------- public RPCs (atomic or privileged operations only) ----------
create function public.get_public_settings() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  from public.settings
  where auth.uid() is not null
    and key in ('one_way_price', 'round_trip_price', 'monthly_unit_price', 'term_unit_price',
                'min_monthly_days', 'min_term_days', 'booking_open_time', 'booking_close_time', 'default_depart_time')
$$;

create function public.register_member(p_full_name text, p_phone text default null, p_faculty_id uuid default null)
returns public.members language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_row public.members;
  v_phone text;
begin
  if v_uid is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select * into v_row from public.members where auth_user_id = v_uid;
  if found then return v_row; end if;
  if p_faculty_id is null or not exists (select 1 from public.faculties f where f.id = p_faculty_id and f.active) then
    raise exception 'an active faculty is required' using errcode = '22023';
  end if;
  v_phone := nullif(regexp_replace(coalesce(p_phone, ''), '[\s-]', '', 'g'), '');
  begin
    insert into public.members (auth_user_id, full_name, phone, email, faculty_id)
    values (v_uid, btrim(p_full_name), v_phone, auth.jwt() ->> 'email', p_faculty_id)
    returning * into v_row;
  exception when unique_violation then
    select * into v_row from public.members where auth_user_id = v_uid;
  end;
  return v_row;
end $$;

-- Trust source: auth.users.email_confirmed_at plus a Google identity whose email equals the account email.
-- Nothing is read from the JWT's user_metadata (the signed-in user can edit it).
create function public.claim_staff_account() returns public.staff
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_row public.staff;
begin
  if v_uid is null then raise exception 'not authenticated' using errcode = '28000'; end if;
  select * into v_row from public.staff where auth_user_id = v_uid;
  if found then return v_row; end if;
  select lower(btrim(u.email)) into v_email
  from auth.users u
  where u.id = v_uid
    and u.email_confirmed_at is not null
    and exists (select 1 from auth.identities i
                where i.user_id = u.id and i.provider = 'google'
                  and lower(btrim(i.identity_data ->> 'email')) = lower(btrim(u.email)));
  if v_email is null or v_email = '' then
    raise exception 'a verified Google account is required' using errcode = '42501';
  end if;
  update public.staff set auth_user_id = v_uid
  where email = v_email and auth_user_id is null and active
  returning * into v_row;
  if not found then raise exception 'no staff invitation for this account' using errcode = '42501'; end if;
  return v_row;
end $$;

revoke all on function public.get_public_settings() from public, anon;
revoke all on function public.register_member(text, text, uuid) from public, anon;
revoke all on function public.claim_staff_account() from public, anon;
grant execute on function public.get_public_settings() to authenticated;
grant execute on function public.register_member(text, text, uuid) to authenticated;
grant execute on function public.claim_staff_account() to authenticated;

-- ---------- seed data (all editable from settings, none hard-coded in code) ----------
insert into public.faculties (name) values ('اقليمي'), ('زراعي');
insert into public.settings (key, value) values
  ('one_way_price', '90'), ('round_trip_price', '120'),
  ('monthly_unit_price', '110'), ('term_unit_price', '100'),
  ('min_monthly_days', '8'), ('min_term_days', '32'),
  ('pre_confirm_limit', '2'), ('payment_grace_days', '7'),
  ('outbound_absence_grace_minutes', '60'), ('return_absence_grace_minutes', '60'),
  ('booking_open_time', '"17:00"'), ('booking_close_time', '"00:01"'),
  ('default_depart_time', '"07:15"'), ('weekly_days', '[]');
