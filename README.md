# عم جمال — Bus booking dashboard

Mobile-first, Arabic-only (RTL) Next.js app on Supabase. Rules and constraints: see `CLAUDE.md`.

## Layout
- `app/`, `lib/`, `proxy.ts` — Next.js (App Router). Browser/server Supabase clients, Google sign-in, registration, home.
- `supabase/migrations/` — the only SQL that runs on Supabase (7 migrations, slice 1 complete).
- `local-test/` — LOCAL-ONLY database tests (own throwaway PostgreSQL, guarded against remote targets).
- `docs/` — slice status, deferred list, the 18 Nov design document (reference).

## Run the web app against the TEST project
1. `cp .env.example .env.local` and paste the **publishable** key (Dashboard → Project Settings → API Keys). Never the secret / service_role key.
2. Supabase Dashboard (test project) → Authentication → Providers: enable **Google** only; turn **off** email/password sign-up and anonymous sign-ins.
   URL configuration: Site URL `http://localhost:3000`, redirect URL `http://localhost:3000/auth/callback`.
3. `npm install && npm run dev`
4. First owner (once, SQL editor, test project only): `insert into public.staff (email, role) values ('<owner google email>', 'owner');` then sign in with that Google account.
   Supervisors: the owner adds a `staff` row with their Google email (an owner screen for this is not built yet); they are linked on first sign-in.

## Not done yet
Owner/supervisor/member screens beyond login, registration and the home page; deployment (Vercel); slices 2-3. The database for slice 1 is finished and tested — see `docs/slice1-status.md`.
