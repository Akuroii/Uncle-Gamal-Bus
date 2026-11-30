# CLAUDE.md — Uncle Gamal Bus Dashboard

## What this is
A mobile-first, Arabic-only (RTL) web app to manage bus bookings, subscriptions, attendance, and cash for a small bus service.
Roles: Owner (manager), Supervisors, Members/passengers.
Stack: GitHub, Next.js + TypeScript, Vercel, Supabase (Postgres + Auth). Cloudflare later.

## Source of truth
`docs/BUSINESS_RULES.md` defines the rules (NOT in this repo yet: add it). Do not invent business rules.
If code, this file, and the rules doc disagree: STOP and ask. Do not pick silently.

## Working rules (Karpathy guidelines)
1. **Think before coding.** State assumptions. If several interpretations exist, list them and ask. If a simpler approach exists, say so. If something is unclear, stop and name it.
2. **Simplicity first.** Minimum code that solves the task. No speculative features, abstractions for single use, or "flexibility" nobody asked for.
3. **Surgical changes.** Touch only what the task needs. Match existing style. Do not refactor or reformat unrelated code. Mention unrelated problems; do not fix them.
4. **Goal-driven execution.** Before coding, write a short plan with a check for each step: `1. [step] -> verify: [check]`. Write the failing test first for critical flows. Do not say "done" without running the checks.

## Money and data invariants (never break these)
- Financial and audit records are **append-only**: payments, cash ledger, ride-credit movements, attendance events, audit log. No UPDATE or DELETE from app roles. A correction is a new row that references the original.
- Balances (ride credits, supervisor cash) are **derived from movements**, never a number someone can edit.
- Creating a booking and deducting a credit happen in **one database transaction**.
- Database constraints enforce: one booking per person per trip, one outbound and one return check-in per booking, no double credit deduction.
- Expected cash is **computed on the server** from records. Supervisors never type prices.
- Every sensitive action is checked **on the server**. RLS is enabled on every table. The service-role key never reaches the browser. The frontend is for display only.
- Mutating requests use idempotency keys (booking, check-in, cash handover). Never show "success" before the server confirms.
- Every state change records who did it and when.
- All times use the server clock in `Africa/Cairo`, never the user's device clock. Test midnight boundaries and DST changes.
- Prices, minimums, limits, term dates, return times, and the faculty list live in a settings table. Never hard-code them.

## Scope guard (v1)
Out of scope unless the owner approves it in writing: online payments, Stripe, OTP/SMS, offline scanning, push notifications, advanced PDF/reports, no-show penalties, booking more than one day ahead, dependants/multi-passenger accounts, extra roles.

## Build process
- Build in small slices. Slice 1: login + trip + booking + scan. Test each slice before starting the next.
- Show the plan before editing files. Do not change project structure without a stated reason.
- Never commit secrets. Use environment variables.

## UI rules
- Arabic only, RTL. Design for a 360px-wide phone first (98% of users are on phones).
- One column, large tap targets (44px minimum), simple words, clear loading and error states.
- Tables become cards on mobile. PDF is for printing only.
- Scan result shows first name and last 3 digits of the phone only.
- Show the return-time choice and the trip's cutoff time clearly. Booking closes at 00:01.

## Privacy
Collect the minimum: name, optional phone, Google email. Do not log personal data. Do not send data to third parties. Hosting is outside Egypt; legal review is pending before real launch.

## When unsure
Ask one clear question with your recommended answer. State assumptions at the top of your reply.
