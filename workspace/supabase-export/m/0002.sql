-- ============================================================================
-- TableVue · Migration 0002 · Guest CRM, tags, visit feedback, RLS and audit
-- Target : Supabase, PostgreSQL 15+
-- Safe to re-run: every object uses IF NOT EXISTS / OR REPLACE / DROP ... IF EXISTS.
--
-- Also folds in the five database fixes from the architecture review:
--   R1 double-booking      -> reservations.starts_at/ends_at + reservation_tables GiST EXCLUDE
--   R2 secrets in API      -> Vault secret ids + column grants on pos_integrations / webhook_endpoints
--   R3 POS coupling        -> integration_jobs outbox, filled by trigger, drained by a worker
--   R4 tenant isolation    -> composite (tenant, id) FKs everywhere + one access-function family
--   R5 floor state         -> table_sessions, one open session per table
--
-- Assumption: greenfield (no production data). If a pre-0002 reservations table
-- with the old date/time shape exists, the guard below stops the migration.
-- ============================================================================

begin;

-- ---------------------------------------------------------------------------
-- 0. Guard + extensions + helper schema
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regclass('public.reservations') is not null
     and not exists (select 1 from information_schema.columns
                     where table_schema = 'public' and table_name = 'reservations'
                       and column_name = 'starts_at') then
    raise exception 'public.reservations exists in the pre-0002 shape (date/time). '
      'Run the data-migration script first; this migration assumes starts_at/ends_at.';
  end if;
end $$;

create schema if not exists extensions;
create extension if not exists btree_gist with schema extensions;
create extension if not exists pg_trgm    with schema extensions;
create extension if not exists citext     with schema extensions;

create schema if not exists app;          -- NOT exposed through PostgREST
revoke all on schema app from public, anon;
grant usage on schema app to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 1. Tenancy and staff
-- ---------------------------------------------------------------------------
create table if not exists public.organizations (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  slug        text not null unique,
  settings    jsonb not null default '{}',
  created_at  timestamptz not null default now()
);

create table if not exists public.restaurants (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations (id) on delete restrict,
  name        text not null,
  slug        text not null,
  timezone    text not null default 'Asia/Riyadh',
  settings    jsonb not null default '{}',
  created_at  timestamptz not null default now(),
  constraint restaurants_org_id_uq unique (org_id, id),
  constraint restaurants_org_slug_uq unique (org_id, slug)
);

-- org_role 'owner' = every restaurant in the org. 'member' = only restaurants
-- granted in staff_restaurant_access, with a per-restaurant role.
create table if not exists public.staff_profiles (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organizations (id) on delete restrict,
  user_id         uuid not null references auth.users (id) on delete restrict,
  display_name    text not null,
  org_role        text not null default 'member' check (org_role in ('owner','member')),
  is_active       boolean not null default true,
  deactivated_at  timestamptz,
  created_at      timestamptz not null default now(),
  constraint staff_org_id_uq   unique (org_id, id),
  constraint staff_user_org_uq unique (user_id, org_id)
);

create table if not exists public.staff_restaurant_access (
  staff_id       uuid not null,
  restaurant_id  uuid not null,
  org_id         uuid not null,
  role           text not null check (role in ('manager','host')),
  granted_at     timestamptz not null default now(),
  primary key (staff_id, restaurant_id),
  foreign key (org_id, staff_id)      references public.staff_profiles (org_id, id) on delete cascade,
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id)    on delete cascade
);

-- ---------------------------------------------------------------------------
-- 2. Access helpers (SECURITY DEFINER, schema-qualified, evaluated once per query)
--    Ranks: host 1 < manager 2 < owner 3
-- ---------------------------------------------------------------------------
create or replace function app.role_rank(p_role text) returns int
language sql immutable set search_path = '' as $$
  select case p_role when 'host' then 1 when 'manager' then 2 when 'owner' then 3 else 0 end
$$;

create or replace function app.accessible_restaurant_ids(p_min text default 'host')
returns setof uuid language sql stable security definer set search_path = '' as $$
  select r.id
  from public.restaurants r
  join public.staff_profiles s
    on s.org_id = r.org_id and s.user_id = (select auth.uid()) and s.is_active
  where s.org_role = 'owner'
  union
  select a.restaurant_id
  from public.staff_restaurant_access a
  join public.staff_profiles s
    on s.id = a.staff_id and s.user_id = (select auth.uid()) and s.is_active
  where app.role_rank(a.role) >= app.role_rank(p_min)
$$;

create or replace function app.has_role(p_restaurant uuid, p_min text)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_restaurant in (select app.accessible_restaurant_ids(p_min))
$$;

create or replace function app.member_org_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from public.staff_profiles where user_id = (select auth.uid()) and is_active
$$;

create or replace function app.owned_org_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from public.staff_profiles
  where user_id = (select auth.uid()) and is_active and org_role = 'owner'
$$;

-- Service-side writes (Edge Functions with the service role, migrations) have no auth.uid().
create or replace function app.is_service() returns boolean
language sql stable set search_path = '' as $$
  select (select auth.uid()) is null
$$;

-- ---------------------------------------------------------------------------
-- 3. Guests (org-scoped CRM) and per-restaurant visibility links
-- ---------------------------------------------------------------------------
create table if not exists public.guests (
  id                        uuid primary key default gen_random_uuid(),
  org_id                    uuid not null references public.organizations (id) on delete restrict,
  full_name                 text not null check (length(btrim(full_name)) between 1 and 120),
  phone_e164                text check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  email                     extensions.citext,
  created_at_restaurant_id  uuid,
  avg_rating                numeric(3,2),                -- trigger-maintained, read-only to clients
  review_count              int not null default 0,      -- trigger-maintained, read-only to clients
  marketing_opt_in_at       timestamptz,                 -- PDPL consent evidence
  deleted_at                timestamptz,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  constraint guests_org_id_uq unique (org_id, id),
  foreign key (org_id, created_at_restaurant_id) references public.restaurants (org_id, id)
);

-- Which restaurants have served (or registered) this guest. Drives host/manager visibility.
create table if not exists public.guest_restaurant_links (
  guest_id       uuid not null,
  restaurant_id  uuid not null,
  org_id         uuid not null,
  first_seen_at  timestamptz not null default now(),
  last_seen_at   timestamptz not null default now(),
  primary key (guest_id, restaurant_id),
  foreign key (org_id, guest_id)      references public.guests (org_id, id) on delete cascade,
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id) on delete cascade
);

create or replace function app.linked_guest_ids() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select l.guest_id from public.guest_restaurant_links l
  where l.restaurant_id in (select app.accessible_restaurant_ids('host'))
$$;

-- ---------------------------------------------------------------------------
-- 4. Floor plan, reservations, double-booking guard (R1), floor state (R5)
-- ---------------------------------------------------------------------------
create table if not exists public.tables (
  id             uuid primary key default gen_random_uuid(),
  restaurant_id  uuid not null references public.restaurants (id) on delete cascade,
  label          text not null,
  seats_min      int not null default 1,
  seats_max      int not null check (seats_max >= 1),
  section        text,
  config_status  text not null default 'active' check (config_status in ('active','blocked','out_of_service')),
  constraint tables_rest_id_uq    unique (restaurant_id, id),
  constraint tables_rest_label_uq unique (restaurant_id, label),
  constraint tables_seats_ok check (seats_max >= seats_min)
);

create or replace function app.gen_confirmation_code() returns text
language sql volatile set search_path = '' as $$
  select 'TV-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))   -- no pgcrypto needed
$$;

create table if not exists public.reservations (
  id                       uuid primary key default gen_random_uuid(),
  org_id                   uuid not null,
  restaurant_id            uuid not null,
  guest_id                 uuid,
  party_size               int not null check (party_size between 1 and 50),
  starts_at                timestamptz not null,
  ends_at                  timestamptz not null,
  status                   text not null default 'booked'
                           check (status in ('booked','confirmed','arrived','seated','completed','cancelled','no_show')),
  source                   text not null default 'phone'
                           check (source in ('phone','walk_in','guest_app','website','google','instagram','concierge','portal')),
  -- Guest-authored. Original is frozen at booking; later edits are staff-only and audited.
  guest_request            text check (length(guest_request) <= 2000),
  guest_request_original   text,
  guest_request_edited_at  timestamptz,
  guest_request_edited_by  uuid,
  deposit_collected        boolean not null default false,
  confirmation_code        text not null default app.gen_confirmation_code(),
  version                  int not null default 1,        -- optimistic locking: update ... where version = N
  created_by               uuid,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  constraint res_time_ok   check (ends_at > starts_at),
  constraint res_rest_id_uq unique (restaurant_id, id),
  constraint res_code_uq   unique (org_id, confirmation_code),
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id),
  foreign key (org_id, guest_id)      references public.guests (org_id, id) on delete set null (guest_id),
  foreign key (org_id, created_by)    references public.staff_profiles (org_id, id) on delete set null (created_by)
);

-- Staff-only notes live in their own table so a future guest-facing policy on
-- reservations can never leak them through "select=*".
create table if not exists public.reservation_staff_notes (
  reservation_id  uuid primary key,
  restaurant_id   uuid not null,
  org_id          uuid not null,
  body            text not null check (length(body) <= 4000),
  updated_by      uuid,
  updated_at      timestamptz not null default now(),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade,
  foreign key (org_id, restaurant_id)         references public.restaurants (org_id, id)
);

-- One row per table a reservation holds (supports combined tables).
create table if not exists public.reservation_tables (
  reservation_id  uuid not null,
  table_id        uuid not null,
  restaurant_id   uuid not null,
  during          tstzrange not null,
  is_active       boolean not null default true,
  primary key (reservation_id, table_id),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade,
  foreign key (restaurant_id, table_id)       references public.tables (restaurant_id, id),
  constraint reservation_tables_no_overlap
    exclude using gist (table_id with =, during with &&) where (is_active)
);

create table if not exists public.table_sessions (
  id                 uuid primary key default gen_random_uuid(),
  restaurant_id      uuid not null,
  table_id           uuid not null,
  reservation_id     uuid,
  waitlist_entry_id  uuid,
  party_size         int not null check (party_size > 0),
  stage              text not null default 'seated'
                     check (stage in ('seated','appetizer','entree','dessert','check_dropped','paid')),
  seated_by          uuid,
  seated_at          timestamptz not null default now(),
  cleared_at         timestamptz,
  version            int not null default 1,
  foreign key (restaurant_id, table_id)       references public.tables (restaurant_id, id),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id)
);

-- ---------------------------------------------------------------------------
-- 5. Tags: org-scoped catalog + guest and reservation joins
-- ---------------------------------------------------------------------------
create table if not exists public.tags (
  id           uuid primary key default gen_random_uuid(),
  org_id       uuid not null references public.organizations (id) on delete cascade,
  name         text not null check (length(btrim(name)) between 1 and 30),
  color        text not null default '#8A847D' check (color ~ '^#[0-9A-Fa-f]{6}$'),
  applies_to   text not null default 'both' check (applies_to in ('guest','reservation','both')),
  is_system    boolean not null default false,
  system_key   text check (system_key in ('vip','allergy')),
  archived_at  timestamptz,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  constraint tags_org_id_uq unique (org_id, id),
  constraint tags_system_key_ok check ((system_key is null) = (not is_system))
);
create unique index if not exists tags_org_name_uq   on public.tags (org_id, lower(name));
create unique index if not exists tags_org_system_uq on public.tags (org_id, system_key) where system_key is not null;

create table if not exists public.guest_tags (
  guest_id   uuid not null,
  tag_id     uuid not null,
  org_id     uuid not null,
  source     text not null default 'staff' check (source in ('staff','auto','import')),
  added_by   uuid,
  added_at   timestamptz not null default now(),
  primary key (guest_id, tag_id),
  foreign key (org_id, guest_id) references public.guests (org_id, id) on delete cascade,
  foreign key (org_id, tag_id)   references public.tags (org_id, id)   on delete cascade
);

create table if not exists public.reservation_tags (
  reservation_id  uuid not null,
  tag_id          uuid not null,
  org_id          uuid not null,
  restaurant_id   uuid not null,
  source          text not null default 'staff' check (source in ('staff','auto','import')),
  added_by        uuid,
  added_at        timestamptz not null default now(),
  primary key (reservation_id, tag_id),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade,
  foreign key (org_id, restaurant_id)         references public.restaurants (org_id, id),
  foreign key (org_id, tag_id)                references public.tags (org_id, id) on delete cascade
);

-- Allergy keyword patterns (Postgres ARE, case-insensitive). org_id NULL = platform default.
create table if not exists public.allergy_terms (
  id         uuid primary key default gen_random_uuid(),
  org_id     uuid references public.organizations (id) on delete cascade,
  pattern    text not null,
  language   text not null default 'en',
  is_active  boolean not null default true
);
create unique index if not exists allergy_terms_uq
  on public.allergy_terms (coalesce(org_id, '00000000-0000-0000-0000-000000000000'::uuid), pattern);

-- ---------------------------------------------------------------------------
-- 6. Visit feedback
-- ---------------------------------------------------------------------------
create table if not exists public.reviews (
  id                     uuid primary key default gen_random_uuid(),
  org_id                 uuid not null,
  restaurant_id          uuid not null,
  reservation_id         uuid not null,
  guest_id               uuid,
  rating                 smallint not null check (rating between 1 and 5),
  comment                text check (length(comment) <= 2000),
  source                 text not null check (source in ('host','guest-sms','guest-app')),
  follow_up              boolean not null default false,
  follow_up_resolved_at  timestamptz,
  follow_up_resolved_by  uuid,
  created_by             uuid,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  constraint reviews_reservation_uq unique (reservation_id),
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade,
  foreign key (org_id, restaurant_id)         references public.restaurants (org_id, id),
  foreign key (org_id, guest_id)              references public.guests (org_id, id) on delete set null (guest_id)
);

-- ---------------------------------------------------------------------------
-- 7. Audit log (append-only)
-- ---------------------------------------------------------------------------
create table if not exists public.audit_log (
  id             bigint generated always as identity primary key,
  org_id         uuid,
  restaurant_id  uuid,
  table_name     text not null,
  row_key        text not null,
  action         text not null check (action in ('INSERT','UPDATE','DELETE')),
  changes        jsonb not null,
  actor_user_id  uuid,
  occurred_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 8. POS: secrets out of API columns (R2) and outbox (R3)
-- ---------------------------------------------------------------------------
create table if not exists public.pos_integrations (
  id                     uuid primary key default gen_random_uuid(),
  org_id                 uuid not null,
  restaurant_id          uuid not null,
  provider               text not null check (provider in ('foodics','simphony','revel','micros')),
  settings               jsonb not null default '{}',   -- non-secret only (branch id, base url)
  credentials_secret_id  uuid,                          -- vault.secrets.id; decrypted by workers only
  status                 text not null default 'active' check (status in ('active','degraded','paused','disabled')),
  last_synced_at         timestamptz,
  last_error             text,
  created_at             timestamptz not null default now(),
  constraint pos_rest_id_uq unique (restaurant_id, id),
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id)
);
alter table public.pos_integrations add column if not exists credentials_secret_id uuid;

create table if not exists public.webhook_endpoints (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null,
  restaurant_id      uuid not null,
  url                text not null check (url ~ '^https://'),
  events             text[] not null default '{}',
  signing_secret_id  uuid,                              -- vault.secrets.id
  is_active          boolean not null default true,
  created_at         timestamptz not null default now(),
  foreign key (org_id, restaurant_id) references public.restaurants (org_id, id)
);
alter table public.webhook_endpoints add column if not exists signing_secret_id uuid;

create table if not exists public.integration_jobs (
  id                   uuid primary key default gen_random_uuid(),
  org_id               uuid not null,
  restaurant_id        uuid not null,
  integration_id       uuid references public.pos_integrations (id) on delete cascade,
  webhook_endpoint_id  uuid references public.webhook_endpoints (id) on delete cascade,
  kind                 text not null,
  idempotency_key      text not null,
  payload              jsonb not null,
  status               text not null default 'pending'
                       check (status in ('pending','running','succeeded','failed','dead')),
  attempts             int not null default 0,
  max_attempts         int not null default 8,
  next_attempt_at      timestamptz not null default now(),
  last_error           text,
  created_at           timestamptz not null default now(),
  constraint integration_jobs_idem_uq unique (kind, idempotency_key)
);

-- ============================================================================
-- 9. Trigger functions
-- ============================================================================

create or replace function app.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

-- Guests: tenant is immutable, rating fields are trigger-owned.
create or replace function app.guests_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('app.rating_refresh', true), '') <> 'on' then
    if tg_op = 'INSERT' then
      new.avg_rating := null; new.review_count := 0;
    else
      new.avg_rating := old.avg_rating; new.review_count := old.review_count;
    end if;
  end if;
  if tg_op = 'UPDATE' then new.org_id := old.org_id; end if;
  if new.phone_e164 is not null then new.phone_e164 := regexp_replace(new.phone_e164, '[^0-9+]', '', 'g'); end if;
  return new;
end $$;

create or replace function app.guests_link_creator() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.created_at_restaurant_id is not null then
    insert into public.guest_restaurant_links (guest_id, restaurant_id, org_id)
    values (new.id, new.created_at_restaurant_id, new.org_id)
    on conflict (guest_id, restaurant_id) do nothing;
  end if;
  return null;
end $$;

-- Reservations: defaults, tenant immutability, guest_request rules, versioning.
create or replace function app.reservations_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    select r.org_id into strict new.org_id from public.restaurants r where r.id = new.restaurant_id;
    if new.ends_at is null then
      new.ends_at := new.starts_at + make_interval(mins =>
        case when new.party_size <= 2 then 75 when new.party_size <= 4 then 90 else 120 end);
    end if;
    new.guest_request_original := new.guest_request;
    new.guest_request_edited_at := null;
    new.guest_request_edited_by := null;
    new.version := 1;
    if new.created_by is null and (select auth.uid()) is not null then
      select s.id into new.created_by from public.staff_profiles s
      where s.user_id = (select auth.uid()) and s.org_id = new.org_id;
    end if;
    return new;
  end if;

  -- UPDATE
  new.org_id := old.org_id;
  new.restaurant_id := old.restaurant_id;
  new.guest_request_original := old.guest_request_original;
  new.confirmation_code := old.confirmation_code;
  new.created_by := old.created_by;
  if new.guest_request is distinct from old.guest_request then
    if not app.is_service() and not app.has_role(old.restaurant_id, 'host') then
      raise exception 'guest_request is read-only after booking' using errcode = '42501';
    end if;
    new.guest_request_edited_at := now();
    new.guest_request_edited_by := (select auth.uid());
  else
    new.guest_request_edited_at := old.guest_request_edited_at;
    new.guest_request_edited_by := old.guest_request_edited_by;
  end if;
  new.version := old.version + 1;
  new.updated_at := now();
  return new;
end $$;

-- Keep reservation_tables in step with the reservation's time and status.
create or replace function app.reservation_tables_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.reservations;
begin
  select * into strict r from public.reservations where id = new.reservation_id;
  new.restaurant_id := r.restaurant_id;
  new.during := tstzrange(r.starts_at, r.ends_at, '[)');
  new.is_active := r.status in ('booked','confirmed','arrived','seated');
  return new;
end $$;

create or replace function app.reservations_sync_tables() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.reservation_tables rt
     set during = tstzrange(new.starts_at, new.ends_at, '[)'),
         is_active = new.status in ('booked','confirmed','arrived','seated')
   where rt.reservation_id = new.id;
  return null;
end $$;

-- Guest visibility: a booking at a restaurant makes the guest visible to that restaurant's staff.
create or replace function app.reservations_link_guest() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.guest_id is not null then
    insert into public.guest_restaurant_links (guest_id, restaurant_id, org_id)
    values (new.guest_id, new.restaurant_id, new.org_id)
    on conflict (guest_id, restaurant_id) do update set last_seen_at = now();
  end if;
  return null;
end $$;

-- Allergy auto-tag (decision: DB trigger, see data-model note §4).
create or replace function app.reservations_auto_tag_allergy() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_tag uuid;
begin
  if coalesce(btrim(new.guest_request), '') = '' then return null; end if;
  if tg_op = 'UPDATE' and new.guest_request is not distinct from old.guest_request then return null; end if;
  if not exists (select 1 from public.allergy_terms t
                 where t.is_active and (t.org_id is null or t.org_id = new.org_id)
                   and new.guest_request ~* t.pattern) then
    return null;
  end if;
  select id into v_tag from public.tags where org_id = new.org_id and system_key = 'allergy';
  if v_tag is null then return null; end if;
  insert into public.reservation_tags (reservation_id, tag_id, org_id, restaurant_id, source)
  values (new.id, v_tag, new.org_id, new.restaurant_id, 'auto') on conflict do nothing;
  if new.guest_id is not null then
    insert into public.guest_tags (guest_id, tag_id, org_id, source)
    values (new.guest_id, v_tag, new.org_id, 'auto') on conflict do nothing;
  end if;
  return null;
end $$;

-- Outbox (R3): reservation changes become jobs; nothing calls a POS inside the transaction.
create or replace function app.reservations_enqueue_pos() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.integration_jobs (org_id, restaurant_id, integration_id, kind, idempotency_key, payload)
  select new.org_id, new.restaurant_id, p.id, 'pos.sync_reservation',
         p.id || ':' || new.id || ':v' || new.version,
         jsonb_build_object('reservation_id', new.id, 'version', new.version, 'status', new.status)
  from public.pos_integrations p
  where p.restaurant_id = new.restaurant_id and p.status in ('active','degraded')
  on conflict (kind, idempotency_key) do nothing;
  return null;
end $$;

-- Staff notes and join tables: copy tenant ids from the parent, stamp the actor.
create or replace function app.child_of_reservation_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  select r.restaurant_id, r.org_id into strict new.restaurant_id, new.org_id
  from public.reservations r where r.id = new.reservation_id;
  if tg_table_name = 'reservation_staff_notes' then
    new.updated_by := (select auth.uid()); new.updated_at := now();
  else
    if tg_op = 'INSERT' and new.added_by is null then new.added_by := (select auth.uid()); end if;
  end if;
  return new;
end $$;

create or replace function app.guest_tags_before() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  select g.org_id into strict new.org_id from public.guests g where g.id = new.guest_id;
  if new.added_by is null then new.added_by := (select auth.uid()); end if;
  return new;
end $$;

-- System tags (VIP, Allergy) cannot be created, renamed, re-keyed or deleted from the API.
create or replace function app.tags_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if app.is_service() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'INSERT' then
    if new.is_system or new.system_key is not null then
      raise exception 'system tags are managed by TableVue' using errcode = '42501';
    end if;
    new.created_by := (select auth.uid());
    return new;
  elsif tg_op = 'UPDATE' then
    new.org_id := old.org_id;
    new.is_system := old.is_system;
    new.system_key := old.system_key;
    if old.is_system and (new.name is distinct from old.name or new.archived_at is not null) then
      raise exception 'system tags cannot be renamed or archived' using errcode = '42501';
    end if;
    return new;
  else
    if old.is_system then
      raise exception 'system tags cannot be deleted' using errcode = '42501';
    end if;
    return old;
  end if;
end $$;

-- Reviews: tenant/guest come from the reservation; low ratings flag a follow-up.
create or replace function app.reviews_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.reservations;
begin
  select * into strict r from public.reservations where id = new.reservation_id;
  new.org_id := r.org_id;
  new.restaurant_id := r.restaurant_id;
  new.guest_id := r.guest_id;
  if tg_op = 'INSERT' then
    new.follow_up := new.follow_up or new.rating <= 3;
    if new.created_by is null then new.created_by := (select auth.uid()); end if;
    if not app.is_service() and new.source <> 'host' then
      raise exception 'staff can only record source = host' using errcode = '42501';
    end if;
  else
    new.created_by := old.created_by;
    new.source := old.source;
    new.updated_at := now();
    if new.follow_up_resolved_at is not null and old.follow_up_resolved_at is null then
      new.follow_up_resolved_by := (select auth.uid());
    end if;
  end if;
  return new;
end $$;

create or replace function app.refresh_guest_rating(p_guest uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_guest is null then return; end if;
  perform 1 from public.guests where id = p_guest for update;     -- serialise concurrent reviews
  perform set_config('app.rating_refresh', 'on', true);
  update public.guests g
     set avg_rating = s.avg_rating, review_count = s.n
    from (select round(avg(rating)::numeric, 2) as avg_rating, count(*)::int as n
            from public.reviews where guest_id = p_guest) s
   where g.id = p_guest;
  perform set_config('app.rating_refresh', 'off', true);
end $$;

create or replace function app.reviews_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op in ('INSERT','UPDATE') then perform app.refresh_guest_rating(new.guest_id); end if;
  if tg_op in ('UPDATE','DELETE') and (tg_op = 'DELETE' or old.guest_id is distinct from new.guest_id) then
    perform app.refresh_guest_rating(old.guest_id);
  end if;
  return null;
end $$;

-- Generic audit writer. TG_ARGV = columns to diff on UPDATE (empty = snapshot only).
create or replace function app.audit_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  v_new jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
  v_changes jsonb := '{}';
  k text;
begin
  if tg_op = 'UPDATE' then
    foreach k in array tg_argv loop
      if v_old -> k is distinct from v_new -> k then
        v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('old', v_old -> k, 'new', v_new -> k));
      end if;
    end loop;
    if v_changes = '{}' then return null; end if;
  else
    v_changes := v_row;
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values ((v_row ->> 'org_id')::uuid,
          (v_row ->> 'restaurant_id')::uuid,
          tg_table_name,
          coalesce(v_row ->> 'id',
                   concat_ws(':', v_row ->> 'reservation_id', v_row ->> 'guest_id', v_row ->> 'tag_id')),
          tg_op, v_changes, (select auth.uid()));
  return null;
end $$;

create or replace function app.audit_append_only() returns trigger
language plpgsql set search_path = '' as $$
begin raise exception 'audit_log is append-only' using errcode = '42501'; end $$;

-- Seed system + default tags for an org.
create or replace function app.seed_org_tags(p_org uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.tags (org_id, name, color, applies_to, is_system, system_key) values
    (p_org, 'VIP',         '#C9973F', 'guest',       true,  'vip'),
    (p_org, 'Allergy',     '#E05252', 'both',        true,  'allergy'),
    (p_org, 'Regular',     '#3DB87A', 'guest',       false, null),
    (p_org, 'Business',    '#5B9CF6', 'both',        false, null),
    (p_org, 'Window',      '#8B7CF6', 'both',        false, null),
    (p_org, 'Birthday',    '#C77DDB', 'reservation', false, null),
    (p_org, 'Anniversary', '#E8773F', 'reservation', false, null),
    (p_org, 'First visit', '#8A847D', 'reservation', false, null),
    (p_org, 'Press',       '#E8B55A', 'guest',       false, null)
  on conflict do nothing
$$;

create or replace function app.organizations_after_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
begin perform app.seed_org_tags(new.id); return null; end $$;

-- ============================================================================
-- 10. Triggers (CREATE OR REPLACE TRIGGER needs PG 14+)
-- ============================================================================
create or replace trigger organizations_seed_tags after insert on public.organizations
  for each row execute function app.organizations_after_insert();

create or replace trigger guests_protect before insert or update on public.guests
  for each row execute function app.guests_protect();
create or replace trigger guests_touch before update on public.guests
  for each row execute function app.touch_updated_at();
create or replace trigger guests_link_creator after insert on public.guests
  for each row execute function app.guests_link_creator();

create or replace trigger reservations_before before insert or update on public.reservations
  for each row execute function app.reservations_before();
create or replace trigger reservations_sync_tables after update of starts_at, ends_at, status on public.reservations
  for each row execute function app.reservations_sync_tables();
create or replace trigger reservations_link_guest after insert or update of guest_id on public.reservations
  for each row execute function app.reservations_link_guest();
create or replace trigger reservations_auto_tag_allergy after insert or update of guest_request on public.reservations
  for each row execute function app.reservations_auto_tag_allergy();
create or replace trigger reservations_enqueue_pos after insert or update on public.reservations
  for each row execute function app.reservations_enqueue_pos();
create or replace trigger reservations_audit after update of guest_request, status, starts_at, ends_at, party_size, guest_id on public.reservations
  for each row execute function app.audit_row('guest_request','status','starts_at','ends_at','party_size','guest_id');

create or replace trigger reservation_tables_before before insert or update on public.reservation_tables
  for each row execute function app.reservation_tables_before();

create or replace trigger staff_notes_before before insert or update on public.reservation_staff_notes
  for each row execute function app.child_of_reservation_before();
create or replace trigger staff_notes_audit after insert or update or delete on public.reservation_staff_notes
  for each row execute function app.audit_row('body');

create or replace trigger reservation_tags_before before insert on public.reservation_tags
  for each row execute function app.child_of_reservation_before();
create or replace trigger reservation_tags_audit after insert or delete on public.reservation_tags
  for each row execute function app.audit_row();

create or replace trigger guest_tags_before before insert on public.guest_tags
  for each row execute function app.guest_tags_before();
create or replace trigger guest_tags_audit after insert or delete on public.guest_tags
  for each row execute function app.audit_row();

create or replace trigger tags_protect before insert or update or delete on public.tags
  for each row execute function app.tags_protect();
create or replace trigger tags_audit after update or delete on public.tags
  for each row execute function app.audit_row('name','color','applies_to','archived_at');

create or replace trigger reviews_before before insert or update on public.reviews
  for each row execute function app.reviews_before();
create or replace trigger reviews_after after insert or update of rating, guest_id or delete on public.reviews
  for each row execute function app.reviews_after();
create or replace trigger reviews_audit after update or delete on public.reviews
  for each row execute function app.audit_row('rating','comment','follow_up','follow_up_resolved_at');

create or replace trigger audit_log_append_only before update or delete on public.audit_log
  for each row execute function app.audit_append_only();

-- ============================================================================
-- 11. RPC: find-or-create a guest without exposing other restaurants' guests
--     (the phone is unique per org, so a plain INSERT by a host would fail on a
--      guest they cannot see — this resolves it and grants visibility by link).
-- ============================================================================
create or replace function public.upsert_guest(
  p_restaurant_id uuid, p_full_name text, p_phone_e164 text default null, p_email text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_id uuid; v_phone text;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  v_phone := nullif(regexp_replace(coalesce(p_phone_e164, ''), '[^0-9+]', '', 'g'), '');

  select id into v_id from public.guests
   where org_id = v_org and deleted_at is null
     and ((v_phone is not null and phone_e164 = v_phone)
       or (v_phone is null and p_email is not null and email = p_email::extensions.citext))
   limit 1;

  if v_id is null then
    insert into public.guests (org_id, full_name, phone_e164, email, created_at_restaurant_id)
    values (v_org, btrim(p_full_name), v_phone, nullif(p_email, '')::extensions.citext, p_restaurant_id)
    returning id into v_id;
  end if;

  insert into public.guest_restaurant_links (guest_id, restaurant_id, org_id)
  values (v_id, p_restaurant_id, v_org)
  on conflict (guest_id, restaurant_id) do update set last_seen_at = now();
  return v_id;
end $$;
revoke all on function public.upsert_guest(uuid, text, text, text) from public, anon;
grant execute on function public.upsert_guest(uuid, text, text, text) to authenticated;

-- ============================================================================
-- 12. Indexes (FKs are not indexed automatically in Postgres)
-- ============================================================================
-- Access path
create index if not exists sra_restaurant_idx      on public.staff_restaurant_access (restaurant_id);
create index if not exists staff_user_active_idx   on public.staff_profiles (user_id) where is_active;
create index if not exists grl_restaurant_idx      on public.guest_restaurant_links (restaurant_id, guest_id);
-- Search by guest (name fragment, phone fragment such as last 4 digits, exact phone, email)
create unique index if not exists guests_org_phone_uq on public.guests (org_id, phone_e164)
  where phone_e164 is not null and deleted_at is null;
create index if not exists guests_org_email_idx    on public.guests (org_id, email) where email is not null;
create index if not exists guests_name_trgm        on public.guests using gin (full_name extensions.gin_trgm_ops);
create index if not exists guests_phone_trgm       on public.guests using gin (phone_e164 extensions.gin_trgm_ops);
-- Today's book, guest history
create index if not exists res_book_idx            on public.reservations (restaurant_id, starts_at);
create index if not exists res_guest_idx           on public.reservations (guest_id, starts_at desc);
create index if not exists res_tables_table_idx    on public.reservation_tables (table_id);
create index if not exists sessions_open_idx       on public.table_sessions (restaurant_id) where cleared_at is null;
create unique index if not exists one_open_session_per_table on public.table_sessions (table_id) where cleared_at is null;
-- Filter by tag
create index if not exists guest_tags_tag_idx      on public.guest_tags (tag_id, guest_id);
create index if not exists res_tags_tag_idx        on public.reservation_tags (tag_id, restaurant_id);
create index if not exists res_tags_rest_idx       on public.reservation_tags (restaurant_id, reservation_id);
-- Feedback feed by rating / date, follow-up queue, guest history
create index if not exists reviews_feed_idx        on public.reviews (restaurant_id, created_at desc) include (rating);
create index if not exists reviews_rating_idx      on public.reviews (restaurant_id, rating, created_at desc);
create index if not exists reviews_followup_idx    on public.reviews (restaurant_id, created_at desc)
  where follow_up and follow_up_resolved_at is null;
create index if not exists reviews_guest_idx       on public.reviews (guest_id, created_at desc);
-- Audit and outbox
create index if not exists audit_rest_time_idx     on public.audit_log (restaurant_id, occurred_at desc);
create index if not exists audit_org_time_idx      on public.audit_log (org_id, occurred_at desc);
create index if not exists jobs_due_idx            on public.integration_jobs (next_attempt_at) where status in ('pending','failed');

-- ============================================================================
-- 13. Grants and Row Level Security
--     Guest app is on hold: anon gets nothing; no guest-facing policies yet.
-- ============================================================================
do $$
declare t text;
begin
  foreach t in array array[
    'organizations','restaurants','staff_profiles','staff_restaurant_access','guests',
    'guest_restaurant_links','tables','reservations','reservation_staff_notes','reservation_tables',
    'table_sessions','tags','guest_tags','reservation_tags','allergy_terms','reviews','audit_log',
    'pos_integrations','webhook_endpoints','integration_jobs']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;

-- R2: secrets never reachable from the API, even by owners.
revoke all on public.pos_integrations, public.webhook_endpoints, public.integration_jobs,
              public.audit_log, public.guest_restaurant_links from authenticated;
grant select (id, org_id, restaurant_id, provider, settings, status, last_synced_at, last_error, created_at)
  on public.pos_integrations to authenticated;
grant select (id, org_id, restaurant_id, url, events, is_active, created_at)
  on public.webhook_endpoints to authenticated;
grant select on public.audit_log, public.guest_restaurant_links to authenticated;
-- Rating columns are trigger-owned (the trigger also enforces this).
revoke update (avg_rating, review_count) on public.guests from authenticated;

-- Organizations / restaurants / staff
drop policy if exists org_select on public.organizations;
create policy org_select on public.organizations for select to authenticated
  using (id in (select app.member_org_ids()));
drop policy if exists org_update on public.organizations;
create policy org_update on public.organizations for update to authenticated
  using (id in (select app.owned_org_ids())) with check (id in (select app.owned_org_ids()));

drop policy if exists restaurants_select on public.restaurants;
create policy restaurants_select on public.restaurants for select to authenticated
  using (id in (select app.accessible_restaurant_ids('host')));
drop policy if exists restaurants_update on public.restaurants;
create policy restaurants_update on public.restaurants for update to authenticated
  using (id in (select app.accessible_restaurant_ids('manager')))
  with check (id in (select app.accessible_restaurant_ids('manager')));
drop policy if exists restaurants_owner_write on public.restaurants;
create policy restaurants_owner_write on public.restaurants for insert to authenticated
  with check (org_id in (select app.owned_org_ids()));

drop policy if exists staff_select on public.staff_profiles;
create policy staff_select on public.staff_profiles for select to authenticated
  using (user_id = (select auth.uid()) or org_id in (select app.owned_org_ids())
         or id in (select a.staff_id from public.staff_restaurant_access a
                   where a.restaurant_id in (select app.accessible_restaurant_ids('manager'))));
drop policy if exists staff_owner_write on public.staff_profiles;
create policy staff_owner_write on public.staff_profiles for all to authenticated
  using (org_id in (select app.owned_org_ids())) with check (org_id in (select app.owned_org_ids()));

drop policy if exists sra_select on public.staff_restaurant_access;
create policy sra_select on public.staff_restaurant_access for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager'))
         or staff_id in (select s.id from public.staff_profiles s where s.user_id = (select auth.uid())));
drop policy if exists sra_write on public.staff_restaurant_access;
create policy sra_write on public.staff_restaurant_access for all to authenticated
  using (org_id in (select app.owned_org_ids())
         or (role = 'host' and restaurant_id in (select app.accessible_restaurant_ids('manager'))))
  with check (org_id in (select app.owned_org_ids())
         or (role = 'host' and restaurant_id in (select app.accessible_restaurant_ids('manager'))));

-- Guests: owners see the whole org; managers/hosts only guests linked to their restaurants.
drop policy if exists guests_select on public.guests;
create policy guests_select on public.guests for select to authenticated
  using (org_id in (select app.owned_org_ids())
         or id in (select app.linked_guest_ids())
         or created_at_restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists guests_insert on public.guests;
create policy guests_insert on public.guests for insert to authenticated
  with check (org_id in (select app.owned_org_ids())
              or created_at_restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists guests_update on public.guests;
create policy guests_update on public.guests for update to authenticated
  using (org_id in (select app.owned_org_ids()) or id in (select app.linked_guest_ids()))
  with check (org_id in (select app.owned_org_ids()) or id in (select app.linked_guest_ids()));
drop policy if exists guests_delete on public.guests;
create policy guests_delete on public.guests for delete to authenticated
  using (org_id in (select app.owned_org_ids()));

drop policy if exists grl_select on public.guest_restaurant_links;
create policy grl_select on public.guest_restaurant_links for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));

-- Restaurant-scoped operational tables: host+ read/write, owner-only delete.
drop policy if exists tables_select on public.tables;
create policy tables_select on public.tables for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists tables_write on public.tables;
create policy tables_write on public.tables for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));

drop policy if exists res_select on public.reservations;
create policy res_select on public.reservations for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists res_insert on public.reservations;
create policy res_insert on public.reservations for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists res_update on public.reservations;
create policy res_update on public.reservations for update to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists res_delete on public.reservations;
create policy res_delete on public.reservations for delete to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('owner')));

drop policy if exists notes_all on public.reservation_staff_notes;
create policy notes_all on public.reservation_staff_notes for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists rt_all on public.reservation_tables;
create policy rt_all on public.reservation_tables for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

drop policy if exists sessions_all on public.table_sessions;
create policy sessions_all on public.table_sessions for all to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));

-- Tag catalog: every org member reads; host+ creates custom tags; manager+ edits/archives.
drop policy if exists tags_select on public.tags;
create policy tags_select on public.tags for select to authenticated
  using (org_id in (select app.member_org_ids()));
drop policy if exists tags_insert on public.tags;
create policy tags_insert on public.tags for insert to authenticated
  with check (org_id in (select r.org_id from public.restaurants r
                         where r.id in (select app.accessible_restaurant_ids('host'))));
drop policy if exists tags_update on public.tags;
create policy tags_update on public.tags for update to authenticated
  using (org_id in (select r.org_id from public.restaurants r
                    where r.id in (select app.accessible_restaurant_ids('manager'))))
  with check (org_id in (select r.org_id from public.restaurants r
                         where r.id in (select app.accessible_restaurant_ids('manager'))));
drop policy if exists tags_delete on public.tags;
create policy tags_delete on public.tags for delete to authenticated
  using (org_id in (select app.owned_org_ids()));

-- Guest tags: anyone who can see the guest can tag; removing a system tag (VIP/Allergy) needs manager+.
drop policy if exists guest_tags_select on public.guest_tags;
create policy guest_tags_select on public.guest_tags for select to authenticated
  using (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists guest_tags_insert on public.guest_tags;
create policy guest_tags_insert on public.guest_tags for insert to authenticated
  with check (org_id in (select app.owned_org_ids()) or guest_id in (select app.linked_guest_ids()));
drop policy if exists guest_tags_delete on public.guest_tags;
create policy guest_tags_delete on public.guest_tags for delete to authenticated
  using (org_id in (select app.owned_org_ids())
         or (guest_id in (select app.linked_guest_ids())
             and (not exists (select 1 from public.tags t where t.id = tag_id and t.is_system)
                  or exists (select 1 from public.guest_restaurant_links l
                             where l.guest_id = guest_tags.guest_id
                               and l.restaurant_id in (select app.accessible_restaurant_ids('manager'))))));

drop policy if exists res_tags_select on public.reservation_tags;
create policy res_tags_select on public.reservation_tags for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists res_tags_insert on public.reservation_tags;
create policy res_tags_insert on public.reservation_tags for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists res_tags_delete on public.reservation_tags;
create policy res_tags_delete on public.reservation_tags for delete to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager'))
         or (restaurant_id in (select app.accessible_restaurant_ids('host'))
             and not exists (select 1 from public.tags t where t.id = tag_id and t.is_system)));

drop policy if exists allergy_terms_select on public.allergy_terms;
create policy allergy_terms_select on public.allergy_terms for select to authenticated
  using (org_id is null or org_id in (select app.member_org_ids()));
drop policy if exists allergy_terms_owner on public.allergy_terms;
create policy allergy_terms_owner on public.allergy_terms for all to authenticated
  using (org_id in (select app.owned_org_ids())) with check (org_id in (select app.owned_org_ids()));

-- Feedback: host+ reads and records for their restaurants; manager+ edits/resolves; owner deletes.
drop policy if exists reviews_select on public.reviews;
create policy reviews_select on public.reviews for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists reviews_insert on public.reviews;
create policy reviews_insert on public.reviews for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists reviews_update on public.reviews;
create policy reviews_update on public.reviews for update to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')))
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));
drop policy if exists reviews_delete on public.reviews;
create policy reviews_delete on public.reviews for delete to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('owner')));

-- Audit: managers read their restaurants; owners read the org. Writes only via triggers.
drop policy if exists audit_select on public.audit_log;
create policy audit_select on public.audit_log for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager'))
         or org_id in (select app.owned_org_ids()));

-- POS / webhooks: manager+ read safe columns (column grants above). No client writes.
drop policy if exists pos_select on public.pos_integrations;
create policy pos_select on public.pos_integrations for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')));
drop policy if exists webhooks_select on public.webhook_endpoints;
create policy webhooks_select on public.webhook_endpoints for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')));
-- integration_jobs: no policies -> service role only.

-- ============================================================================
-- 14. Seed data
-- ============================================================================
insert into public.allergy_terms (org_id, pattern, language) values
  (null, '\mallerg',          'en'),  -- allergy, allergic
  (null, '\mintoleran',       'en'),
  (null, '\m(coe|ce)liac',    'en'),
  (null, '\mgluten',          'en'),
  (null, '\m(pea)?nuts?\M',   'en'),
  (null, '\mtree ?nut',       'en'),
  (null, '\mlactose',         'en'),
  (null, '\mdairy',           'en'),
  (null, '\mshellfish',       'en'),
  (null, '\msesame',          'en'),
  (null, '\manaphyla',        'en'),
  (null, 'epi-?pen',          'en'),
  (null, 'حساسي',             'ar'),  -- حساسية allergy
  (null, 'جلوتين|غلوتين',      'ar'),  -- gluten
  (null, 'لاكتوز',            'ar'),  -- lactose
  (null, 'مكسرات',            'ar'),  -- nuts
  (null, 'فول سوداني',         'ar'),  -- peanut
  (null, 'سمسم',              'ar'),  -- sesame
  (null, 'قشريات|روبيان|جمبري', 'ar')  -- shellfish / shrimp
on conflict do nothing;

select app.seed_org_tags(o.id) from public.organizations o;

commit;
