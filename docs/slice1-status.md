# Slice 1 database: design (18 Nov doc, sections 4-7) vs what is applied on the test project

Source: `Pasted text(20261118-142406).txt`. Later approved decisions win over that document.

## Tables in slice 1 (all applied, RLS on, append-only where the design says so)
| Design table | Status |
|---|---|
| faculties, settings, staff, members, operating_exceptions, audit_log, idempotency_keys | done (migrations 1-3, 5) |
| trips (4.2 incl. booking window, outbound window, cancel fields) | done (4, 5) |
| trip_return_slots (+ return_window_end), trip_supervisors | done (4, 5) |
| bookings (self, daily cash, round_trip/one_way, qr token, short code, idempotency key) | done (6) |
| booking_charges (base now; return_leg_upgrade / correction columns exist, writers are slice 3) | done (6) |
| attendance_events, scan_attempts | done (7) |

## Functions and reads
create_trip, cancel_trip, operating_days, get_bookable_trips, my_bookings, create_booking, cancel_booking, change_return_slot,
record_attendance (qr | code | search, late entry, rate lock, idempotent), trip_roster (masked for supervisors),
views booking_attendance and trip_expected_cash (security_invoker). All server-side; clock = server, Africa/Cairo.

## Deliberately NOT created (needed only by later slices; added by ALTER, no rebuild)
- Slice 2: terms, subscriptions, subscription_payments, credit_movements, ride_approvals; bookings.subscription_id / approval_id,
  pay_method credit|unresolved, source walk_in_member; subscription_balance, subscription_effective_status, pending_financial_decisions.
- Slice 3: cash_ledger, attendance_corrections; guests (member_id null, guest_name/phone), return_leg_upgrade writer,
  uncollected_charges, supervisor_settlement, daily_roster; "corrected" branch of booking_attendance.
- Why slice 1 needs none of them: a daily cash booking has no credit and no approval; attendance corrections and cash handover are slice 3.

## Deviations from the design text (and why)
- `trip_bookable` is a private function plus the `get_bookable_trips()` RPC, not a view: a view that reads supervisors for a member
  would have to be SECURITY DEFINER (Supabase lint 0010 = ERROR).
- `operating_days` is a function (same reason).
- Trip status values are scheduled/cancelled as in the design (group 2 had used open; renamed in migration 5).
- Settings names kept from group 1 (`outbound_absence_grace_minutes` etc.) instead of the design's `*_extra_grace_minutes`.

## Values that are suggestions, editable in settings, not yet approved by the owner
- `scan_failed_limit` 10 and `scan_failed_window_seconds` 60 (design says "e.g. 10 per minute").
- `outbound_absence_grace_minutes` / `return_absence_grace_minutes` seeded 60 (owner setting; design says default 0, later notes suggest 1 hour).

## Known edge
- On the one Friday a year Egypt moves the clock forward at 00:00, "00:01" does not exist: the booking window then closes at the instant
  22:01 UTC the previous day (01:01 local). Verified against the tz database (test T3).
