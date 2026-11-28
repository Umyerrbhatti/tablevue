-- ============================================================================
-- TableVue · Migration 0006 · Guest links, check-in, booking requests, contract alignment, hardening
-- Target: Supabase, PostgreSQL 15+. Runs after 0005.2. Idempotent.
-- LOCAL BUILD-AND-TEST ONLY until Umair approves. Not applied anywhere.
--
--  1. Status contract: pending added (canonical: pending, booked, confirmed, arrived, seated, completed,
--     no_show, cancelled). Channels: WhatsApp and email only (SMS values removed).
--  2. TRUNCATE guards on append-only tables for every role, including service_role (QA X09).
--  3. Per-table DML grants for authenticated (security ruling: defence in depth).
--  4. Restaurant settings: online_booking, public contact, guest_link_ttl_hours; validated and audited.
--  5. Guest link tokens: server-issued 128-bit, SHA-256 hash only, tombstones, revoke triggers.
--  6. RPCs: issue_guest_token, check_in_by_token (authenticated host+);
--           get_guest_reservation, get_booking_page, create_booking_request (service_role only).
-- Not included (waiting on decisions): floor-plan persistence, host access to allergen notes.
-- ============================================================================
begin;

do $$ begin
  if to_regprocedure('public.erase_guest(uuid,text)') is null then
    raise exception 'Migrations 0002-0005.2 must be applied first';
  end if;
end $$;

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------------
-- 1. Status and channel contract
-- ---------------------------------------------------------------------------
alter table public.reservations drop constraint if exists reservations_status_check;
alter table public.reservations add constraint reservations_status_check check (status in
  ('pending','booked','confirmed','arrived','seated','completed','no_show','cancelled'));

alter table public.reviews drop constraint if exists reviews_source_check;
alter table public.reviews add constraint reviews_source_check check (source in
  ('host','guest-whatsapp','guest-email','guest-app'));

alter table public.consents drop constraint if exists consents_purpose_check;
alter table public.consents add constraint consents_purpose_check check (purpose in
  ('service','marketing_whatsapp','marketing_email','health_data_allergy','feedback_request'));

-- ---------------------------------------------------------------------------
-- 2. TRUNCATE is never allowed on append-only and financial tables, for any role
-- ---------------------------------------------------------------------------
create or replace function app.forbid_truncate() returns trigger
language plpgsql set search_path = '' as $$
begin raise exception '% cannot be truncated', tg_table_name using errcode = 'insufficient_privilege'; end $$;

do $$
declare t text;
begin
  foreach t in array array['audit_log','payments','invoices','invoice_counters','comps','consents',
                           'deposit_terms_versions','table_session_events','deposits','reservations']
  loop
    execute format('drop trigger if exists %I on public.%I', t || '_no_truncate', t);
    execute format('create trigger %I before truncate on public.%I for each statement execute function app.forbid_truncate()',
                   t || '_no_truncate', t);
  end loop;
end $$;
revoke truncate on all tables in schema public from service_role;

-- ---------------------------------------------------------------------------
-- 3. Per-table DML for authenticated (SELECT stays table-level; RLS decides rows)
-- ---------------------------------------------------------------------------
revoke insert, update, delete on all tables in schema public from authenticated;
alter default privileges in schema public revoke insert, update, delete on tables from authenticated;

grant update                 on public.organizations           to authenticated;
grant insert, update         on public.restaurants             to authenticated;
grant insert, update, delete on public.staff_profiles          to authenticated;
grant insert, update, delete on public.staff_restaurant_access to authenticated;
grant insert, delete         on public.guests                  to authenticated;
grant update (full_name, phone_e164, email, created_at_restaurant_id, marketing_opt_in_at, deleted_at)
                             on public.guests                  to authenticated;
grant insert, update, delete on public.tables                  to authenticated;
grant insert, update, delete on public.reservations            to authenticated;
grant insert, update, delete on public.reservation_staff_notes to authenticated;
grant insert, update, delete on public.reservation_tables      to authenticated;
grant insert, update, delete on public.table_sessions          to authenticated;
grant insert, update, delete on public.tags                    to authenticated;
grant insert, delete         on public.guest_tags              to authenticated;
grant insert, delete         on public.reservation_tags        to authenticated;
grant insert, update, delete on public.allergy_terms           to authenticated;
grant insert, update, delete on public.reviews                 to authenticated;
grant insert, update, delete on public.service_periods         to authenticated;
grant insert, update, delete on public.deposit_policies        to authenticated;
grant insert, update         on public.deposits                to authenticated;
grant insert, update, delete on public.guest_allergens         to authenticated;
grant insert                 on public.table_session_events    to authenticated;
grant insert                 on public.payments                to authenticated;
grant insert, update, delete on public.check_splits            to authenticated;
grant insert                 on public.comps                   to authenticated;
grant insert                 on public.consents                to authenticated;
grant insert, update, delete on public.data_requests           to authenticated;
-- No client writes at all: audit_log, guest_restaurant_links, pos_integrations, webhook_endpoints,
-- integration_jobs, allergen_catalog, pos_checks, invoices, invoice_counters, daily_covers,
-- deposit_terms_versions, agents, print_jobs, and the 0006 tables below.

-- ---------------------------------------------------------------------------
-- 4. Restaurant settings: online booking, public contact, guest link lifetime
-- ---------------------------------------------------------------------------
alter table public.restaurants add column if not exists booking_slug text;
alter table public.restaurants drop constraint if exists restaurants_booking_slug_format;
alter table public.restaurants add constraint restaurants_booking_slug_format
  check (booking_slug is null or booking_slug ~ '^[a-z0-9][a-z0-9-]{2,59}$');
create unique index if not exists restaurants_booking_slug_uq on public.restaurants (booking_slug)
  where booking_slug is not null;

create or replace function app.json_str_ok(v jsonb, max_len int) returns boolean
language sql immutable set search_path = '' as $$
  select case when v is null or v = 'null'::jsonb then true
              when jsonb_typeof(v) <> 'string' then false
              else length(v #>> '{}') <= max_len end
$$;
create or replace function app.json_bool_ok(v jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select v is null or v = 'null'::jsonb or jsonb_typeof(v) = 'boolean'
$$;

create or replace function app.restaurant_settings_ok(s jsonb)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when s is null then true
    when jsonb_typeof(s) <> 'object' then false
    when not app.json_num_in(s -> 'business_day_cutoff_hour', 0, 6) then false
    when not app.json_num_in(s -> 'guest_link_ttl_hours', 1, 168) then false
    when s -> 'guest_flags' is not null and (jsonb_typeof(s -> 'guest_flags') <> 'object'
         or not (app.json_num_in(s -> 'guest_flags' -> 'frequent_visits', 1, 1000)
             and app.json_num_in(s -> 'guest_flags' -> 'cancel_count',    1, 1000)
             and app.json_num_in(s -> 'guest_flags' -> 'cancel_rate_pct', 0, 100, false)
             and app.json_num_in(s -> 'guest_flags' -> 'min_bookings',    1, 1000)
             and app.json_num_in(s -> 'guest_flags' -> 'no_show_count',   1, 1000))) then false
    when s -> 'online_booking' is not null and (jsonb_typeof(s -> 'online_booking') <> 'object'
         or not (app.json_bool_ok(s -> 'online_booking' -> 'open')
             and app.json_num_in(s -> 'online_booking' -> 'max_party', 1, 50)
             and app.json_num_in(s -> 'online_booking' -> 'lead_minutes', 0, 1440)
             and app.json_num_in(s -> 'online_booking' -> 'advance_days', 1, 365)
             and app.json_str_ok(s -> 'online_booking' -> 'large_msg', 500)
             and (s -> 'online_booking' -> 'contact' is null
                  or s -> 'online_booking' ->> 'contact' in ('phone','email','both')))) then false
    when s -> 'public' is not null and (jsonb_typeof(s -> 'public') <> 'object'
         or not (app.json_str_ok(s -> 'public' -> 'address', 300)
             and app.json_str_ok(s -> 'public' -> 'phone', 30)
             and app.json_str_ok(s -> 'public' -> 'email', 120)
             and app.json_str_ok(s -> 'public' -> 'maps_query', 300))) then false
    else true
  end
$$;

create or replace trigger restaurants_settings_audit after update of settings, timezone, name, booking_slug
  on public.restaurants for each row execute function app.audit_row('settings','timezone','name','booking_slug');

-- ---------------------------------------------------------------------------
-- 5. Guest link tokens
-- ---------------------------------------------------------------------------
create table if not exists public.reservation_guest_tokens (
  token_hash      bytea primary key check (length(token_hash) = 32),   -- SHA-256 of the token string
  reservation_id  uuid not null,
  restaurant_id   uuid not null,
  created_by      uuid,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz not null,
  revoked_at      timestamptz,
  revoke_reason   text,
  last_used_at    timestamptz,
  use_count       int not null default 0,
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete cascade
);
create unique index if not exists guest_tokens_one_active on public.reservation_guest_tokens (reservation_id)
  where revoked_at is null;
alter table public.reservation_guest_tokens enable row level security;   -- no policies: RPC access only
revoke all on public.reservation_guest_tokens from anon, authenticated;

-- Tombstones: identity columns never change; a revoked token can never be revived or extended.
create or replace function app.guest_tokens_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if pg_trigger_depth() > 1 then return old; end if;   -- cascade from reservation delete
    raise exception 'guest tokens are kept as tombstones' using errcode = '42501';
  end if;
  if new.token_hash <> old.token_hash or new.reservation_id <> old.reservation_id
     or new.restaurant_id <> old.restaurant_id or new.created_at <> old.created_at then
    raise exception 'guest token identity is immutable' using errcode = '42501';
  end if;
  if old.revoked_at is not null and (new.revoked_at is distinct from old.revoked_at
                                     or new.expires_at > old.expires_at) then
    raise exception 'a revoked guest token cannot be revived or extended' using errcode = '42501';
  end if;
  return new;
end $$;
create or replace trigger guest_tokens_protect before update or delete on public.reservation_guest_tokens
  for each row execute function app.guest_tokens_protect();

create or replace function app.guest_link_ttl(p_restaurant uuid) returns interval
language sql stable security definer set search_path = '' as $$
  select make_interval(hours => coalesce((settings ->> 'guest_link_ttl_hours')::int, 24))
  from public.restaurants where id = p_restaurant
$$;

create or replace function app.token_hash(p_token text) returns bytea
language sql immutable set search_path = '' as $$
  select sha256(convert_to(coalesce(p_token, ''), 'UTF8'))
$$;

-- Revoke on cancel, no-show, un-confirm and guest erasure; keep valid through arrival and completion.
create or replace function app.reservations_guest_tokens_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_reason text;
begin
  if new.status in ('cancelled','no_show') and new.status is distinct from old.status then
    v_reason := new.status;
  elsif old.status = 'confirmed' and new.status in ('booked','pending') then
    v_reason := 'unconfirmed';
  elsif old.guest_id is not null and new.guest_id is null then
    v_reason := 'guest_erased';
  end if;
  if v_reason is not null then
    update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = v_reason
     where reservation_id = new.id and revoked_at is null;
  elsif new.ends_at is distinct from old.ends_at then
    update public.reservation_guest_tokens set expires_at = new.ends_at + app.guest_link_ttl(new.restaurant_id)
     where reservation_id = new.id and revoked_at is null;
  end if;
  return null;
end $$;
create or replace trigger reservations_guest_tokens_sync
  after update of status, guest_id, ends_at on public.reservations
  for each row execute function app.reservations_guest_tokens_sync();

-- Simple fixed-window rate limiter for RPCs.
create table if not exists public.rpc_rate_limits (
  bucket        text not null,
  window_start  timestamptz not null,
  hits          int not null default 0,
  primary key (bucket, window_start)
);
alter table public.rpc_rate_limits enable row level security;
revoke all on public.rpc_rate_limits from anon, authenticated;

create or replace function app.rate_limit(p_bucket text, p_limit int, p_window interval) returns void
language plpgsql security definer set search_path = '' as $$
declare v_start timestamptz := to_timestamp(floor(extract(epoch from now()) / extract(epoch from p_window))
                                            * extract(epoch from p_window));
        v_hits int;
begin
  insert into public.rpc_rate_limits (bucket, window_start, hits) values (p_bucket, v_start, 1)
  on conflict (bucket, window_start) do update set hits = public.rpc_rate_limits.hits + 1
  returning hits into v_hits;
  if v_hits > p_limit then
    raise exception 'rate_limited' using errcode = 'TV429';
  end if;
end $$;

-- 5a. Issue (host+ or server). Returns the raw token exactly once.
create or replace function public.issue_guest_token(p_reservation_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_token text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or (not app.is_service() and not app.has_role(r.restaurant_id, 'host')) then
    raise exception 'reservation not found' using errcode = 'P0002';
  end if;
  if r.status <> 'confirmed' then
    raise exception 'only confirmed bookings get a guest link' using errcode = '22023';
  end if;
  update public.reservation_guest_tokens set revoked_at = now(), revoke_reason = 'reissued'
   where reservation_id = r.id and revoked_at is null;
  v_token := rtrim(translate(encode(extensions.gen_random_bytes(16), 'base64'), '+/', '-_'), '=');
  insert into public.reservation_guest_tokens (token_hash, reservation_id, restaurant_id, created_by, expires_at)
  values (app.token_hash(v_token), r.id, r.restaurant_id, (select auth.uid()),
          r.ends_at + app.guest_link_ttl(r.restaurant_id));
  return v_token;
end $$;

-- 5b. Check-in at the host stand. The device never looks codes up itself.
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; v_result text; v_tables text[]; v_first text;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  perform app.rate_limit('checkin:' || coalesce((select auth.uid())::text, 'service'), 30, interval '1 minute');

  select * into t from public.reservation_guest_tokens
   where token_hash = app.token_hash(p_token) and revoked_at is null and expires_at > now()
     and restaurant_id = p_restaurant_id;
  if t.token_hash is null then return jsonb_build_object('result', 'not_found'); end if;

  select * into r from public.reservations where id = t.reservation_id for update;
  if r.status in ('cancelled','no_show') then return jsonb_build_object('result', 'not_found'); end if;

  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;

  if app.business_date(r.restaurant_id, r.starts_at) <> app.business_date(r.restaurant_id, now()) then
    return jsonb_build_object('result', 'wrong_day',
      'booking_date', app.business_date(r.restaurant_id, r.starts_at));
  end if;

  v_result := case r.status when 'confirmed' then 'arrived' when 'arrived' then 'already_arrived'
                            when 'seated' then 'seated' when 'completed' then 'completed'
                            else 'not_confirmed' end;
  if v_result = 'arrived' then
    update public.reservations set status = 'arrived' where id = r.id and status = 'confirmed';
  end if;

  select array_agg(tb.label order by tb.label) into v_tables
    from public.reservation_tables rt join public.tables tb on tb.id = rt.table_id
   where rt.reservation_id = r.id and rt.is_active;
  select split_part(g.full_name, ' ', 1) into v_first from public.guests g where g.id = r.guest_id;
  return jsonb_build_object('result', v_result, 'reservation_id', r.id, 'guest_first', v_first,
                            'party_size', r.party_size, 'tables', coalesce(to_jsonb(v_tables), '[]'::jsonb));
end $$;

-- 5c. Guest page (server only, behind the Edge Function). Whitelisted fields; null for anything invalid.
create or replace function public.get_guest_reservation(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.reservation_guest_tokens; r public.reservations; rest public.restaurants;
        d public.deposits; v_terms text; v_local timestamp; v_first text;
begin
  select * into t from public.reservation_guest_tokens
   where token_hash = app.token_hash(p_token) and revoked_at is null and expires_at > now();
  if t.token_hash is null then return null; end if;
  select * into r from public.reservations where id = t.reservation_id;
  if r.status in ('cancelled','no_show') then return null; end if;
  select * into rest from public.restaurants where id = r.restaurant_id;
  select * into d from public.deposits where reservation_id = r.id order by created_at desc limit 1;
  if d.terms_version is not null then
    select terms_text into v_terms from public.deposit_terms_versions
     where policy_id = d.terms_policy_id and version = d.terms_version;
  end if;
  select split_part(g.full_name, ' ', 1) into v_first from public.guests g where g.id = r.guest_id;
  update public.reservation_guest_tokens set last_used_at = now(), use_count = use_count + 1
   where token_hash = t.token_hash;
  v_local := r.starts_at at time zone rest.timezone;
  return jsonb_build_object(
    'ref', r.confirmation_code,
    'status', r.status,
    'guest_first', v_first,
    'date', to_char(v_local, 'YYYY-MM-DD'),
    'time', to_char(v_local, 'HH24:MI'),
    'duration_min', (extract(epoch from (r.ends_at - r.starts_at)) / 60)::int,
    'covers', r.party_size,
    'restaurant', jsonb_build_object('name', rest.name,
                                     'address', rest.settings -> 'public' ->> 'address',
                                     'phone', rest.settings -> 'public' ->> 'phone',
                                     'maps_query', rest.settings -> 'public' ->> 'maps_query'),
    'terms', case when v_terms is null then null else jsonb_build_object(
               'version', d.terms_version, 'text', v_terms,
               'accepted', d.terms_accepted, 'accepted_at', d.terms_accepted_at) end,
    'deposit', case when d.id is null or d.amount = 0 then null
                    else jsonb_build_object('amount', d.amount, 'currency', d.currency, 'status', d.status) end);
end $$;

-- ---------------------------------------------------------------------------
-- 6. Online booking (server only, behind the Edge Function)
-- ---------------------------------------------------------------------------
-- Bookable slots for a business date, in the restaurant's timezone, after lead time and pacing.
create or replace function app.booking_slots(p_restaurant uuid, p_date date, p_party int default 1)
returns table (starts_at timestamptz, local_time text, service_name text)
language plpgsql stable security definer set search_path = '' as $$
declare rest public.restaurants; v_lead int; sp record; m int; v_end int; v_ts timestamptz; v_booked int;
begin
  select * into rest from public.restaurants where id = p_restaurant;
  v_lead := coalesce((rest.settings -> 'online_booking' ->> 'lead_minutes')::int, 60);
  for sp in select * from public.service_periods s
             where s.restaurant_id = p_restaurant and s.active
               and extract(dow from p_date)::smallint = any (s.weekdays)
             order by s.sort_order, s.first_seating loop
    m := (extract(epoch from sp.first_seating) / 60)::int;
    v_end := (extract(epoch from sp.last_seating) / 60)::int + case when sp.last_seating < sp.first_seating then 1440 else 0 end;
    while m <= v_end loop
      v_ts := (p_date::timestamp + make_interval(mins => m)) at time zone rest.timezone;
      if v_ts >= now() + make_interval(mins => v_lead) then
        select coalesce(sum(x.party_size), 0) into v_booked from public.reservations x
         where x.restaurant_id = p_restaurant
           and x.status in ('pending','booked','confirmed','arrived','seated')
           and x.starts_at >= v_ts - interval '15 minutes' and x.starts_at < v_ts + interval '15 minutes';
        if v_booked + greatest(p_party, 1) <= sp.covers_cap_per_30 then
          starts_at := v_ts;
          local_time := to_char(p_date::timestamp + make_interval(mins => m), 'HH24:MI');
          service_name := sp.name;
          return next;
        end if;
      end if;
      m := m + sp.slot_minutes;
    end loop;
  end loop;
end $$;

create or replace function public.get_booking_page(p_booking_slug text, p_date date, p_party int default 2)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare rest public.restaurants; ob jsonb; pub jsonb; v_open boolean; v_today date; v_contact text; v_slots jsonb;
begin
  select * into rest from public.restaurants where booking_slug = p_booking_slug;
  if rest.id is null then return null; end if;
  ob := coalesce(rest.settings -> 'online_booking', '{}');
  pub := coalesce(rest.settings -> 'public', '{}');
  v_open := coalesce((ob ->> 'open')::boolean, false);
  v_contact := coalesce(ob ->> 'contact', 'both');
  v_today := app.business_date(rest.id, now());
  if v_open and p_date between v_today and v_today + coalesce((ob ->> 'advance_days')::int, 30)
     and p_party between 1 and coalesce((ob ->> 'max_party')::int, 8) then
    select coalesce(jsonb_agg(jsonb_build_object('starts_at', s.starts_at, 'time', s.local_time, 'service', s.service_name)
                              order by s.starts_at), '[]') into v_slots
      from app.booking_slots(rest.id, p_date, p_party) s;
  else
    v_slots := '[]';
  end if;
  return jsonb_build_object(
    'restaurant', jsonb_build_object('name', rest.name, 'address', pub ->> 'address', 'maps_query', pub ->> 'maps_query',
                                     'phone', case when v_contact in ('phone','both') then pub ->> 'phone' end,
                                     'email', case when v_contact in ('email','both') then pub ->> 'email' end),
    'open', v_open,
    'max_party', coalesce((ob ->> 'max_party')::int, 8),
    'large_msg', ob ->> 'large_msg',
    'today', v_today,
    'advance_days', coalesce((ob ->> 'advance_days')::int, 30),
    'date', p_date,
    'slots', v_slots);
end $$;

create table if not exists public.booking_request_keys (
  restaurant_id    uuid not null references public.restaurants (id) on delete cascade,
  idempotency_key  text not null check (length(idempotency_key) between 8 and 100),
  reservation_id   uuid not null,
  created_at       timestamptz not null default now(),
  primary key (restaurant_id, idempotency_key)
);
alter table public.booking_request_keys enable row level security;
revoke all on public.booking_request_keys from anon, authenticated;

-- The guest can only ask. Status is always pending, source always website.
create or replace function public.create_booking_request(
  p_booking_slug text, p_starts_at timestamptz, p_party_size int, p_name text, p_phone text,
  p_email text, p_request text, p_health_consent boolean, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare rest public.restaurants; ob jsonb; v_phone text; v_guest uuid; v_res public.reservations;
        v_prev uuid; v_request text := nullif(btrim(coalesce(p_request, '')), ''); v_health boolean;
begin
  select * into rest from public.restaurants where booking_slug = p_booking_slug;
  if rest.id is null then raise exception 'not_found' using errcode = 'P0002'; end if;

  select reservation_id into v_prev from public.booking_request_keys
   where restaurant_id = rest.id and idempotency_key = p_idempotency_key;
  if v_prev is not null then
    return (select jsonb_build_object('request_ref', confirmation_code, 'status', 'pending')
              from public.reservations where id = v_prev);
  end if;

  ob := coalesce(rest.settings -> 'online_booking', '{}');
  if not coalesce((ob ->> 'open')::boolean, false) then
    raise exception 'booking_closed' using errcode = '22023';
  end if;
  if p_party_size is null or p_party_size < 1 or p_party_size > coalesce((ob ->> 'max_party')::int, 8) then
    raise exception 'party_size_not_allowed' using errcode = '22023';
  end if;
  if coalesce(length(btrim(p_name)), 0) not between 1 and 120 then
    raise exception 'invalid_name' using errcode = '22023';
  end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');
  if v_phone !~ '^\+[1-9][0-9]{7,14}$' then raise exception 'invalid_phone' using errcode = '22023'; end if;
  if p_email is not null and btrim(p_email) <> '' and p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid_email' using errcode = '22023';
  end if;
  if length(coalesce(v_request, '')) > 1000 then raise exception 'request_too_long' using errcode = '22023'; end if;
  if not exists (select 1 from app.booking_slots(rest.id, app.business_date(rest.id, p_starts_at), p_party_size) s
                  where s.starts_at = p_starts_at)
     or app.business_date(rest.id, p_starts_at) > app.business_date(rest.id, now()) + coalesce((ob ->> 'advance_days')::int, 30) then
    raise exception 'slot_unavailable' using errcode = '22023';
  end if;

  -- Health data (allergies) needs explicit consent before it is stored.
  v_health := v_request is not null and exists (
    select 1 from public.allergy_terms t
     where t.is_active and (t.org_id is null or t.org_id = rest.org_id) and v_request ~* t.pattern);
  if v_health and not coalesce(p_health_consent, false) then
    raise exception 'health_consent_required' using errcode = '22023';
  end if;

  perform app.rate_limit('booking:' || rest.id || ':' || v_phone, 3, interval '1 day');

  select id into v_guest from public.guests
   where org_id = rest.org_id and phone_e164 = v_phone and deleted_at is null;
  if v_guest is null then
    insert into public.guests (org_id, full_name, phone_e164, email, created_at_restaurant_id)
    values (rest.org_id, btrim(p_name), v_phone, nullif(btrim(p_email), '')::extensions.citext, rest.id)
    returning id into v_guest;
  end if;

  insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request)
  values (rest.id, v_guest, p_party_size, p_starts_at, 'pending', 'website', v_request)
  returning * into v_res;

  if v_health then
    insert into public.consents (guest_id, purpose, granted, source, evidence)
    values (v_guest, 'health_data_allergy', true, 'web', 'booking request ' || v_res.confirmation_code);
  end if;
  insert into public.booking_request_keys (restaurant_id, idempotency_key, reservation_id)
  values (rest.id, p_idempotency_key, v_res.id);
  return jsonb_build_object('request_ref', v_res.confirmation_code, 'status', 'pending');
end $$;

-- ---------------------------------------------------------------------------
-- 7. EXECUTE grants (0005.2 made EXECUTE an allowlist)
-- ---------------------------------------------------------------------------
revoke all on function public.issue_guest_token(uuid), public.check_in_by_token(uuid, text),
  public.get_guest_reservation(text), public.get_booking_page(text, date, int),
  public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text)
  from public, anon, authenticated;
grant execute on function public.issue_guest_token(uuid), public.check_in_by_token(uuid, text)
  to authenticated, service_role;
grant execute on function public.get_guest_reservation(text), public.get_booking_page(text, date, int),
  public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text)
  to service_role;
grant execute on all functions in schema app to authenticated, service_role;
revoke execute on function app.tag_guest_allergy(uuid), app.refresh_guest_rating(uuid), app.seed_org_tags(uuid),
  app.rate_limit(text, int, interval), app.booking_slots(uuid, date, int) from authenticated;

commit;
