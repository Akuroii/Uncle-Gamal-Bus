-- Group 1 hardening (applied after foundation; foundation is not modified).
-- 1) audit_log identity sequence: no direct use by API roles (inserts happen through SECURITY DEFINER code owned by postgres).
revoke all on sequence public.audit_log_id_seq from public, anon, authenticated;

-- 2) Pin search_path on the four invoker trigger functions (Security Advisor 0011).
--    They only use pg_catalog functions and schema-qualified auth.uid().
alter function app.forbid_modification() set search_path = '';
alter function app.normalize_staff() set search_path = '';
alter function app.protect_last_owner() set search_path = '';
alter function app.touch_settings() set search_path = '';
