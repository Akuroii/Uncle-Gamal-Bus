# LOCAL TEST ONLY — never run these against Supabase

Throwaway local PostgreSQL 16 with a fake `auth` schema and roles (`shim.sql`).
Every script sources `guard.sh`, which refuses to run unless the server is local AND has no Supabase system roles.
`shim.sql` also aborts by itself if it finds `supabase_admin` / `supabase_auth_admin` / `authenticator`.

    ./start_pg.sh && ./fresh_db.sh bus && DB=bus ./001_foundation.sh
    DB=bus ./001_foundation.sh   (group 1, 103 checks)  |  ./fresh_db.sh g2 && DB=g2 ./002_trips.sh   (group 2, 56 checks)
    ./mutate.sh 001_foundation.sh g1   # 15 mutants; ./mutate.sh 002_trips.sh g2   # 9 mutants. The suite must fail each time.
    ./fresh_db.sh s3 && DB=s3 ./003_slice1.sh && DB=s3 ./concurrency.sh     # slice 1: 170 checks, then parallel sessions (11 checks)
    ./mutate.sh 003_slice1.sh g3     # 13 mutants for slice 1
    supabase_harness*.sql = the suites re-run on the real test project through execute_sql inside one transaction that is rolled back.

A local pass proves SQL logic only. It does NOT prove Supabase Auth, PostgREST, real JWTs or default-privilege behaviour.
