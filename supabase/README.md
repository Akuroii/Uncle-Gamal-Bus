# Uncle Gamal bus dashboard — database (slice 1, group 1)

Files in `supabase/` are the ONLY files meant for a Supabase project:
- `migrations/20261125000050_extensions.sql` — `btree_gist` (needed later for the no-overlap constraint).
- `migrations/20261125000100_foundation.sql` — faculties, settings, staff, members, operating_exceptions,
  audit_log (append-only, no personal data), idempotency_keys, RLS, grants, audit triggers, 3 RPCs.

Everything local-only lives in `../local-test/` (outside `supabase/`, so `supabase db push` / `supabase test db` never see it).

## Group-1 decisions applied after review
- `claim_staff_account()` trusts only `auth.users.email_confirmed_at` + a Google row in `auth.identities`
  whose email equals the account email. It never reads `user_metadata` (users can edit it).
- `audit_log` stores no email, phone or name. UPDATE rows keep the changed column NAMES (`changed_fields`) and
  only changed non-personal values; members/staff personal columns are dropped from every snapshot.
- Faculty is chosen once at registration (`register_member` requires an ACTIVE faculty); members cannot update it.
- Phone stays optional, uniqueness policy unchanged (decision still open, see `../docs/group1-deferred.md`).

## First-owner bootstrap (manual, once)
Insert the owner's Google email as an active `owner` row in `staff` (SQL editor, service role).
The owner signs in with Google and the app calls `claim_staff_account()`.

## Migrations (applied in this order on the test project `cfxhpcefsukgdoefsgyp`)
| # | File | Content |
|---|---|---|
| 1 | `20261125000050_extensions.sql` | btree_gist |
| 2 | `20261125000100_foundation.sql` | identity, settings, audit, idempotency |
| 3 | `20261126000100_group1_hardening.sql` | audit sequence privileges, search_path on 4 trigger functions |
| 4 | `20261126000200_group2_trips.sql` | trips, return slots, trip supervisors, `operating_days()`, `create_trip()` |
| 5 | `20261127000100_slice1_trips_extend.sql` | booking/attendance windows, cancel fields, scan-lock settings, setting shapes |
| 6 | `20261127000200_slice1_bookings.sql` | bookings, booking_charges, create/cancel booking, cancel_trip, get_bookable_trips, my_bookings |
| 7 | `20261127000300_slice1_attendance.sql` | attendance_events, scan_attempts, record_attendance, change_return_slot, trip_roster, views |
(Supabase stamps connector-applied migrations with its own version numbers; names match. `supabase db push` has not been exercised.)

Slice 1 database is complete. See `../docs/slice1-status.md` for the design-to-database map and what is left for slices 2-3.
