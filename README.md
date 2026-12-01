# عم جمال — Bus booking dashboard

Mobile-first, Arabic-only (RTL) Next.js app on Supabase. Rules and constraints: see `CLAUDE.md`.

## Layout
- `app/`, `lib/`, `proxy.ts` — Next.js (App Router). Browser/server Supabase clients, Google sign-in, registration, home.
- `supabase/migrations/` — the only SQL that runs on Supabase (7 migrations, slice 1 complete).
- `local-test/` — LOCAL-ONLY database tests (own throwaway PostgreSQL, guarded against remote targets).
- `docs/` — slice status, deferred list, the 18 Nov design document (reference).

## Run the web app against the TEST project

1. Copy `.env.example` to `.env.local`, then fill in the project URL and the **publishable** key (Dashboard -> Project Settings -> API Keys). Never use the secret / service_role key. If either value is missing, the app cannot connect to Supabase, so authentication and database-backed features will not work.
2. Google Cloud Console -> OAuth client (type **Web application**). Authorized redirect URI = `https://<project-ref>.supabase.co/auth/v1/callback` (this is Supabase's URL, not the app's). Copy the Client ID and Client Secret.
3. Supabase Dashboard (test project) -> Authentication -> Providers: enable **Google** with that Client ID and Client Secret; turn **off** email/password sign-up and anonymous sign-ins.
   - Authentication -> URL Configuration:
     - Site URL: `http://localhost:3000`
     - Redirect URLs: `http://localhost:3000/**`
4. Install dependencies and start the app:
   - `npm install`
   - `npm run dev`
   - Windows PowerShell users: if `npm` is blocked by the execution policy, use `npm.cmd install` followed by `npm.cmd run dev`.
5. First owner (once, SQL editor, test project only): run:
   ```sql
   insert into public.staff (email, role)
   values ('<owner google email>', 'owner');
   ```
   Then sign in with that Google account.

   Supervisors: the owner adds a `staff` row with their Google email (an owner screen for this is not built yet); they are linked on first sign-in.

## Vercel Preview (test project only)

- Add the same two environment variables under the **Preview** environment only. Do not add them to Production yet.
- Supabase -> Authentication -> URL Configuration -> Redirect URLs: add `https://*-<vercel-team-or-account-slug>.vercel.app/**`.

## Not done yet

Owner/supervisor/member screens beyond login, registration and the home page; deployment (Vercel); slices 2-3. The database for slice 1 is finished and tested — see `docs/slice1-status.md`.
