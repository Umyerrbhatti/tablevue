-- Minimal local stand-in for the Supabase objects the migration relies on.
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists auth;
create schema if not exists extensions;
create table if not exists auth.users (id uuid primary key default gen_random_uuid(), email text);
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema public, auth, extensions to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
-- auth.jwt(): not used by migrations 0002-0005.1, provided for completeness.
create or replace function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
grant execute on function auth.jwt() to anon, authenticated, service_role;
-- Assumptions vs real Supabase:
--  * Roles anon / authenticated / service_role exist; service_role has BYPASSRLS.
--  * auth.uid() reads request.jwt.claim.sub (tests set it with set_config(...)); NULL = service context.
--  * Default privileges grant ALL on public tables/sequences/functions to the three roles (Supabase default).
--  * Schema "extensions" exists; btree_gist, pg_trgm, citext are created WITH SCHEMA extensions by 0002.
--  * Not stubbed: Vault, pg_cron, Realtime, storage. Migrations only store vault secret ids (no FK).
--  * Tests run as superuser for fixtures, then `set role authenticated` / `set role anon` per case.
