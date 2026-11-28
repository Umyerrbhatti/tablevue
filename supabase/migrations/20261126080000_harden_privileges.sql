-- ============================================================================
-- TableVue · Migration 0005.2 · Privilege hardening (security review items A and B)
-- Target: Supabase, PostgreSQL 15+. Runs after 0005.1. Idempotent. Defect fix.
--
-- A (Critical, reproduced): Supabase default privileges give authenticated TRUNCATE on public tables.
--   TRUNCATE ignores RLS and row triggers: a signed-in host could wipe reservations and, via CASCADE,
--   payments, invoices, comps and session events.
-- B (High, latent): EXECUTE on functions defaults to PUBLIC, and app.is_service() was "auth.uid() is null",
--   which is also true for anon. Any SECURITY DEFINER path reachable by anon would have run as the server.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- A. No TRUNCATE / REFERENCES / TRIGGER for API roles, now and for future tables
-- ---------------------------------------------------------------------------
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
alter default privileges in schema public revoke truncate, references, trigger on tables from anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'postgres') then
    execute 'alter default privileges for role postgres in schema public
             revoke truncate, references, trigger on tables from anon, authenticated';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- B1. is_service(): based on the role the request runs as, not on a missing user id.
--     PostgREST sets the role per request (anon / authenticated / service_role). Migrations,
--     pg_cron and the SQL editor run with no SET ROLE ('none') as a non-API login.
--     current_setting('role') is the caller's role even inside SECURITY DEFINER functions.
-- ---------------------------------------------------------------------------
create or replace function app.is_service() returns boolean
language sql stable set search_path = '' as $$
  select current_setting('role') = 'service_role'
      or (current_setting('role') = 'none'
          and session_user::text not in ('authenticator', 'anon', 'authenticated'))
$$;

-- ---------------------------------------------------------------------------
-- B2. Function EXECUTE is an allowlist.
-- ---------------------------------------------------------------------------
revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'postgres') then
    execute 'alter default privileges for role postgres in schema public
             revoke execute on functions from public, anon, authenticated';
  end if;
end $$;

-- Staff RPCs (each checks the caller's role inside).
grant execute on function
  public.upsert_guest(uuid, text, text, text),
  public.erase_guest(uuid, text),
  public.enqueue_print_job(uuid, text, text, jsonb, uuid),
  public.deposit_quote(uuid, uuid, int, int),
  public.guest_flags(uuid, uuid),
  public.guest_flags_for_restaurant(uuid)
  to authenticated, service_role;
-- Device RPCs (each checks for an active agent inside).
grant execute on function
  public.agent_heartbeat(text, jsonb),
  public.claim_print_jobs(int, int),
  public.complete_print_job(uuid, boolean, text)
  to authenticated, service_role;
-- Server-only.
grant execute on function
  public.reserve_invoice(uuid, uuid, text, numeric, numeric),
  public.finalize_invoice(uuid, text, text),
  public.refresh_daily_covers(uuid, date)
  to service_role;

-- app schema: not exposed by PostgREST; anon has no USAGE. Close PUBLIC anyway, keep what
-- policies, defaults and CHECKs need for authenticated, and take away internal mutators.
revoke execute on all functions in schema app from public, anon;
grant execute on all functions in schema app to authenticated, service_role;
revoke execute on function app.tag_guest_allergy(uuid), app.refresh_guest_rating(uuid),
  app.seed_org_tags(uuid) from authenticated;
alter default privileges in schema app revoke execute on functions from public, anon;

commit;
