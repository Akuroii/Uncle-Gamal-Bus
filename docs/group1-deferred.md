# Deferred after group 1 (recorded, NOT fixed here)

Decisions needed from the owner/user
1. Phone: optional today and not unique. "One registration per phone" is not enforced; an account created without a phone
   bypasses it, so extra accounts can each take the pending-payment early trips. Normalization is also weak (`010…` vs `+2010…`, `+` anywhere).
2. Settings values: only the two absence-grace keys are validated. Prices, times, `weekly_days`, limits accept any JSON.
3. Seed `60` minutes absence grace is a suggested default, not an approved number.

Missing paths (by design for now)
4. No path for the owner to block/unblock a member or correct a member's name/phone/faculty (no grant/policy/RPC).
5. No documented owner-transfer / lock-out recovery (`staff_protect_owner` blocks even administrators; needs a written runbook).
6. Members can rename themselves after booking (audited, but identity at the bus can drift).
7. `claim_staff_account()` returns an inactive staff row without error (app must check `active`).
8. Gmail dotted addresses may not match an invitation typed differently.

Hardening for later groups
9. Every new table/function inherits wide default grants to anon/authenticated/service_role; each group must revoke explicitly and re-run structure tests A1-A5.
10. CONFIRMED on Supabase: `audit_log_id_seq` is usable/updatable by anon and authenticated (inherited default privileges). Not reachable through the API today (no function exposes it), but fix with a one-line REVOKE; not done because it is outside the 3 approved changes.
10b. Security Advisor WARN `function_search_path_mutable` on 4 invoker trigger functions in `app` (forbid_modification, normalize_staff, protect_last_owner, touch_settings). Expected WARN 0029 on the 3 public RPCs is intentional; INFO 0008 on idempotency_keys is intentional.
10c. Local suite check E 'claimed twice' uses a duplicate email (possible only in the shim); the Supabase harness uses an invitation already linked to another account. Keep both until the local suite is aligned.
11. `operating_exceptions.reason` is free text and could hold personal data; no past-date check on exceptions.
12. `idempotency_keys` has no expiry/cleanup. Database timezone is UTC: Cairo-day logic must be explicit in later groups.
13. audit_log still stores actor id and `auth_user_id` (pseudonymous). Legal review pending.
14. Members cannot read operating_exceptions, weekly_days, pre_confirm_limit, payment_grace_days: group 2/4 need a safe view/RPC.

Not verifiable through the connector
15. Auth providers (Google only, password sign-up off, anonymous off), Exposed schemas (`app` not exposed), "Automatically expose new tables".
16. Real JWT/PostgREST behaviour, forged `updateUser` attempt over HTTP, `supabase db push` path (needs CLI/network).

## Added during slice 1 (not blocking)
17. Staff have no display name (only email); the duplicate-scan answer shows the email's local part. Add a name column if the owner wants real names.
18. Members can see trips in their window even when unbookable (no supervisor / no return time); get_bookable_trips() filters correctly, UI must use it.
19. The booking window opens "previous day 17:00" for every trip, including trips after non-operating days.
20. Direct table reads of `bookings` need explicit column lists (qr_token / booking_code / idempotency_key are not selectable); use my_bookings() and trip_roster().
21. Not exercised on Supabase: parallel sessions (done locally only), real Google login, real JWTs through PostgREST, `supabase db push`.
