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

-- ---------------------------------------------------------------------------
-- Test helper (0007n): seat a booking through seat_reservation() as the current role, the way
-- the host app does. Uses the booking's assigned tables, else the smallest free active table at
-- the restaurant that fits the arrived party. Raw UPDATE status='seated' is refused for clients.
-- ---------------------------------------------------------------------------
create schema if not exists test;
grant usage on schema test to authenticated, service_role, anon;
create or replace function test.seat(p_reservation_id uuid) returns jsonb
language plpgsql set search_path = '' as $$
declare v_tables uuid[];
begin
  select array_agg(rt.table_id) into v_tables from public.reservation_tables rt
   where rt.reservation_id = p_reservation_id and rt.is_active;
  if v_tables is null then
    select array[t.id] into v_tables
      from public.tables t join public.reservations r on r.restaurant_id = t.restaurant_id
     where r.id = p_reservation_id and t.config_status = 'active'
       and t.seats_max >= case when r.arrived_count > 0 then r.arrived_count else r.party_size end and t.seats_min <= r.party_size
       and not exists (select 1 from public.table_sessions s where s.table_id = t.id and s.cleared_at is null)
       and not exists (select 1 from public.reservation_tables x where x.table_id = t.id and x.is_active
                        and x.reservation_id <> r.id and x.during && tstzrange(r.starts_at, r.ends_at, '[)'))
     order by t.seats_max, t.label limit 1;
  end if;
  return public.seat_reservation(p_reservation_id, v_tables, 'test-seat-' || md5(random()::text));
end $$;
grant execute on function test.seat(uuid) to authenticated, service_role;

-- Test clock (Rami T-1): a fixed-offset zone where it is about midday now, so fixtures that
-- book "now +/- a few hours" stay inside one business day (04:00 cutoff) at any hour of the run.
create or replace function test.midday_tz() returns text language sql stable set search_path = '' as $$
  select 'Etc/GMT' || case when o > 0 then '-' || o::text when o < 0 then '+' || (-o)::text else '' end
    from (select 12 - extract(hour from now() at time zone 'UTC')::int as o) x
$$;
grant execute on function test.midday_tz() to authenticated, service_role;
