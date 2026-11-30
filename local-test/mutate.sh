#!/usr/bin/env bash
# Mutation check: break the schema on purpose; the suite MUST fail. usage: mutate.sh <suite.sh>
cd "$(dirname "$0")"; source ./guard.sh; assert_local postgres; suite="$1"; only="${2:-all}"
m() { [ "$only" = all ] || [ "$only" = "$MGROUP" ] || return 0; ./fresh_db.sh bus_mut && psql -X -q -d bus_mut -v ON_ERROR_STOP=1 -c "$2" >/dev/null || { echo "setup failed: $1"; return; }
  out=$(DB=bus_mut ./$suite 2>&1); f=$(echo "$out" | grep -c '^FAIL')
  if [ "$f" -gt 0 ]; then echo "CAUGHT   ($f failing)  $1"; else echo "MISSED   $1"; fi; }
MGROUP=g1
m "anon can read members"                         "grant select on public.members to anon;"
m "RLS disabled on members"                       "alter table public.members disable row level security;"
m "audit_log update trigger dropped"              "drop trigger audit_log_no_update_delete on public.audit_log;"
m "audit_log truncate trigger dropped"            "drop trigger audit_log_no_truncate on public.audit_log;"
m "single-owner index dropped"                    "drop index public.staff_single_active_owner;"
m "register_member executable by anon"            "grant execute on function public.register_member(text,text,uuid) to anon;"
m "members.status updatable by authenticated"     "grant update (status) on public.members to authenticated;"
m "everyone can update settings"                  "create policy bad on public.settings for update to authenticated using (true) with check (true);"
m "staff readable by every signed-in user"        "create policy bad on public.staff for select to authenticated using (true);"
m "idempotency_keys readable by authenticated"    "grant select on public.idempotency_keys to authenticated; create policy bad on public.idempotency_keys for select to authenticated using (true);"
m "absence-grace CHECK removed"                   "alter table public.settings drop constraint settings_absence_grace_range;"
m "last-owner protection removed"                 "drop trigger staff_protect_owner on public.staff;"
m "members.faculty_id updatable by authenticated"  "grant update (faculty_id) on public.members to authenticated;"
m "members audit stores personal data"            "drop trigger members_audit on public.members; create trigger members_audit after insert or update or delete on public.members for each row execute function app.audit_row('id');"
m "SECURITY DEFINER without search_path"          "alter function public.get_public_settings() reset search_path;"
psql -X -q -d postgres -c "drop database if exists bus_mut" >/dev/null
MGROUP=g2
m "anon can read trips"                  "grant select on public.trips to anon;"
m "RLS disabled on trips"                "alter table public.trips disable row level security;"
m "owner can update trips directly"      "grant update on public.trips to authenticated;"
m "last-supervisor protection removed"   "drop trigger trip_supervisors_keep_one on public.trip_supervisors;"
m "last-slot protection removed"         "drop trigger trip_return_slots_keep_one on public.trip_return_slots;"
m "inactive supervisor assignable"       "drop trigger trip_supervisors_check on public.trip_supervisors;"
m "weekly_days CHECK removed"            "alter table public.settings drop constraint settings_weekly_days_shape;"
m "create_trip executable by anon"       "grant execute on function public.create_trip(date,time[],uuid[],time) to anon;"
m "everyone can read trips"              "create policy bad on public.trips for select to authenticated using (true);"
MGROUP=g3
m "anon can read bookings"                 "grant select on public.bookings to anon;"
m "RLS disabled on bookings"               "alter table public.bookings disable row level security;"
m "qr_token readable by authenticated"     "grant select (qr_token) on public.bookings to authenticated;"
m "members can update bookings directly"   "grant update on public.bookings to authenticated;"
m "booking policy open to everyone"        "create policy bad on public.bookings for select to authenticated using (true);"
m "trips visible to every signed-in user"  "create policy bad on public.trips for select to authenticated using (true);"
m "charges can be edited"                  "drop trigger booking_charges_no_change on public.booking_charges;"
m "attendance events can be edited"        "drop trigger attendance_events_no_change on public.attendance_events;"
m "attendance guard trigger removed"       "drop trigger attendance_events_check on public.attendance_events;"
m "booking identity guard removed"         "drop trigger bookings_guard on public.bookings;"
m "create_booking executable by anon"      "grant execute on function public.create_booking(uuid,text,uuid,uuid) to anon;"
m "events insertable by authenticated"     "grant insert on public.attendance_events to authenticated;"
m "views run as owner (not invoker)"       "alter view public.booking_attendance set (security_invoker = false);"

