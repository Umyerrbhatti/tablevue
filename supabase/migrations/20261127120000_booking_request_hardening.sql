-- ============================================================================
-- TableVue · Migration 0007a · Online booking request hardening (QA R-01 … R-07)
-- Target: Supabase, PostgreSQL 15+. Runs after 0006.2. Idempotent. ADR-0007 D12–D14.
--
-- R-01 HIGH  Slot exhaustion: a pending web request holds slot capacity for
--            online_booking.pending_hold_minutes (default 20), then stops counting. Open holds are
--            capped per restaurant (online_booking.max_pending_holds, default 20). Per-client limit
--            via p_client_key (the Edge Function passes the IP; only its SHA-256 is kept, and only
--            for the rate-limit window).
-- R-02 HIGH  A web request no longer touches guest profiles. Contact details and health consent
--            stay on public.booking_requests until a host confirms with confirm_booking_request(),
--            choosing to link the existing guest with that phone or to create a new one. Plain
--            status updates out of 'pending' are refused for unlinked requests. After linking, the
--            request's copy of the contact details is cleared (erasure then covers it via the guest).
-- R-03 MED   Idempotency stores a request hash: same key + different payload -> TV409
--            idempotency_conflict; a replay returns the real current status.
-- R-04 MED   service_role gets no TRUNCATE on future tables (default privileges).
-- R-05 LOW   TRUNCATE guards on reservation_guest_tokens, booking_request_keys, booking_requests.
-- R-06 LOW   app.purge_rate_limits() (schedule daily) + same-bucket cleanup on every hit.
-- R-07 LOW   Phone and client buckets are hashed; per-client and hold caps stop quota burning.
-- Status contract unchanged.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- R-04 / R-05: TRUNCATE
-- ---------------------------------------------------------------------------
alter default privileges in schema public revoke truncate on tables from service_role;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'postgres') then
    execute 'alter default privileges for role postgres in schema public revoke truncate on tables from service_role';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- R-02: request-held contact details
-- ---------------------------------------------------------------------------
create table if not exists public.booking_requests (
  reservation_id   uuid primary key references public.reservations (id) on delete cascade,
  restaurant_id    uuid not null references public.restaurants (id) on delete cascade,
  full_name        text check (length(full_name) between 1 and 120),
  phone_e164       text check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  email            text,
  health_consent   boolean not null default false,
  consent_evidence text,
  created_at       timestamptz not null default now(),
  linked_at        timestamptz,
  linked_guest_id  uuid,
  linked_by        uuid,
  check ((linked_at is null) = (linked_guest_id is null))
);
create index if not exists booking_requests_open_idx on public.booking_requests (restaurant_id, created_at)
  where linked_at is null;
alter table public.booking_requests enable row level security;   -- no policies: RPC access only
revoke all on public.booking_requests from anon, authenticated;
revoke truncate on public.booking_requests, public.booking_request_keys, public.reservation_guest_tokens
  from service_role;

alter table public.booking_request_keys add column if not exists request_hash bytea;

do $$ declare t text; begin
  foreach t in array array['reservation_guest_tokens','booking_request_keys','booking_requests'] loop
    execute format('drop trigger if exists %I on public.%I', t || '_no_truncate', t);
    execute format('create trigger %I before truncate on public.%I for each statement execute function app.forbid_truncate()',
                   t || '_no_truncate', t);
  end loop;
end $$;

-- Unlinked web requests can only leave 'pending' through confirm_booking_request (or be cancelled).
create or replace function app.pending_request_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.status = 'pending' and new.status not in ('pending','cancelled')
     and coalesce(current_setting('app.confirming_request', true), '') <> 'on'
     and exists (select 1 from public.booking_requests b
                  where b.reservation_id = new.id and b.linked_at is null) then
    raise exception 'use confirm_booking_request to accept a web request' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists reservations_pending_request_guard on public.reservations;
create trigger reservations_pending_request_guard before update of status on public.reservations
  for each row execute function app.pending_request_guard();

-- ---------------------------------------------------------------------------
-- R-06 / R-07: rate limiter with cleanup; hashed keys
-- ---------------------------------------------------------------------------
create or replace function app.rate_limit(p_bucket text, p_limit int, p_window interval) returns void
language plpgsql security definer set search_path = '' as $$
declare v_start timestamptz := to_timestamp(floor(extract(epoch from now()) / extract(epoch from p_window))
                                            * extract(epoch from p_window));
        v_hits int;
begin
  delete from public.rpc_rate_limits where bucket = p_bucket and window_start < v_start;
  insert into public.rpc_rate_limits (bucket, window_start, hits) values (p_bucket, v_start, 1)
  on conflict (bucket, window_start) do update set hits = public.rpc_rate_limits.hits + 1
  returning hits into v_hits;
  if v_hits > p_limit then
    raise exception 'rate_limited' using errcode = 'TV429';
  end if;
end $$;

create or replace function app.purge_rate_limits() returns int
language sql security definer set search_path = '' as $$
  with d as (delete from public.rpc_rate_limits where window_start < now() - interval '2 days' returning 1)
  select count(*)::int from d
$$;

create or replace function app.hash_key(p text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex')
$$;

-- ---------------------------------------------------------------------------
-- R-01: pacing counts pending only while its hold is live
-- ---------------------------------------------------------------------------
create or replace function app.booking_slots(p_restaurant uuid, p_date date, p_party int default 1)
returns table (starts_at timestamptz, local_time text, service_name text)
language plpgsql stable security definer set search_path = '' as $$
declare rest public.restaurants; v_lead int; v_hold interval; sp record; m int; v_end int; v_ts timestamptz; v_booked int;
begin
  select * into rest from public.restaurants where id = p_restaurant;
  v_lead := coalesce((rest.settings -> 'online_booking' ->> 'lead_minutes')::int, 60);
  v_hold := make_interval(mins => coalesce((rest.settings -> 'online_booking' ->> 'pending_hold_minutes')::int, 20));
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
           and (x.status in ('booked','confirmed','arrived','seated')
                or (x.status = 'pending' and x.created_at > now() - v_hold))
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

-- ---------------------------------------------------------------------------
-- R-01 / R-02 / R-03: create_booking_request
-- ---------------------------------------------------------------------------
drop function if exists public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text);
create or replace function public.create_booking_request(
  p_booking_slug text, p_starts_at timestamptz, p_party_size int, p_name text, p_phone text,
  p_email text, p_request text, p_health_consent boolean, p_idempotency_key text,
  p_client_key text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare rest public.restaurants; ob jsonb; v_phone text; v_res public.reservations; v_prev record;
        v_request text := nullif(btrim(coalesce(p_request, '')), ''); v_health boolean; v_hash bytea;
        v_email text := nullif(btrim(coalesce(p_email, '')), ''); v_open_holds int;
begin
  select * into rest from public.restaurants where booking_slug = p_booking_slug;
  if rest.id is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');

  -- R-03: hash of everything the guest submitted, normalised.
  v_hash := sha256(convert_to(concat_ws('|', p_starts_at::text, p_party_size::text, btrim(coalesce(p_name, '')),
                                        v_phone, lower(coalesce(v_email, '')), coalesce(v_request, ''),
                                        coalesce(p_health_consent, false)::text), 'UTF8'));
  select k.reservation_id, k.request_hash into v_prev from public.booking_request_keys k
   where k.restaurant_id = rest.id and k.idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.request_hash is distinct from v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    return (select jsonb_build_object('request_ref', confirmation_code, 'status', status)
              from public.reservations where id = v_prev.reservation_id);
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
  if v_phone !~ '^\+[1-9][0-9]{7,14}$' then raise exception 'invalid_phone' using errcode = '22023'; end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid_email' using errcode = '22023';
  end if;
  if length(coalesce(v_request, '')) > 1000 then raise exception 'request_too_long' using errcode = '22023'; end if;

  v_health := v_request is not null and exists (
    select 1 from public.allergy_terms t
     where t.is_active and (t.org_id is null or t.org_id = rest.org_id) and v_request ~* t.pattern);
  if v_health and not coalesce(p_health_consent, false) then
    raise exception 'health_consent_required' using errcode = '22023';
  end if;

  -- R-01 / R-07: limits before any capacity is taken. Keys are hashed, never raw.
  if p_client_key is not null then
    perform app.rate_limit('booking-client:' || rest.id || ':' || app.hash_key(p_client_key), 5, interval '1 hour');
  end if;
  perform app.rate_limit('booking-phone:' || rest.id || ':' || app.hash_key(v_phone), 3, interval '1 day');
  perform pg_advisory_xact_lock(hashtextextended('booking-holds:' || rest.id::text, 0));
  select count(*) into v_open_holds from public.reservations x
   where x.restaurant_id = rest.id and x.status = 'pending' and x.source = 'website'
     and x.created_at > now() - make_interval(mins => coalesce((ob ->> 'pending_hold_minutes')::int, 20));
  if v_open_holds >= coalesce((ob ->> 'max_pending_holds')::int, 20) then
    raise exception 'rate_limited' using errcode = 'TV429';
  end if;

  if not exists (select 1 from app.booking_slots(rest.id, app.business_date(rest.id, p_starts_at), p_party_size) s
                  where s.starts_at = p_starts_at)
     or app.business_date(rest.id, p_starts_at) > app.business_date(rest.id, now()) + coalesce((ob ->> 'advance_days')::int, 30) then
    raise exception 'slot_unavailable' using errcode = '22023';
  end if;

  -- R-02: no guest lookup, no profile write, no consent row yet.
  insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request)
  values (rest.id, null, p_party_size, p_starts_at, 'pending', 'website', v_request)
  returning * into v_res;
  insert into public.booking_requests (reservation_id, restaurant_id, full_name, phone_e164, email,
                                       health_consent, consent_evidence)
  values (v_res.id, rest.id, btrim(p_name), v_phone, v_email, v_health,
          case when v_health then 'web booking request ' || v_res.confirmation_code end);
  insert into public.booking_request_keys (restaurant_id, idempotency_key, reservation_id, request_hash)
  values (rest.id, p_idempotency_key, v_res.id, v_hash);
  return jsonb_build_object('request_ref', v_res.confirmation_code, 'status', 'pending');
end $$;

-- ---------------------------------------------------------------------------
-- R-02: host review and confirmation
-- ---------------------------------------------------------------------------
-- What the host sees before accepting: does the phone match an existing guest, and does the name?
create or replace function public.booking_request_match(p_reservation_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare b public.booking_requests; r public.reservations; g public.guests;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select * into b from public.booking_requests where reservation_id = r.id;
  if b.reservation_id is null or b.linked_at is not null then
    return jsonb_build_object('open_request', false);
  end if;
  select * into g from public.guests
   where org_id = r.org_id and phone_e164 = b.phone_e164 and deleted_at is null;
  return jsonb_build_object(
    'open_request', true,
    'request_name', b.full_name,
    'phone_matches_guest', g.id is not null,
    'guest_id', g.id,
    'guest_name', g.full_name,
    'name_matches', g.id is not null and lower(btrim(g.full_name)) = lower(btrim(b.full_name)),
    'health_consent', b.health_consent);
end $$;

-- p_link: 'existing' = attach to the guest with this phone (host has checked it is the same person)
--         'new'      = create a new guest (refused if the phone already belongs to a guest)
create or replace function public.confirm_booking_request(
  p_reservation_id uuid, p_link text, p_status text default 'confirmed')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare b public.booking_requests; r public.reservations; v_guest uuid; v_tag uuid;
begin
  if p_link not in ('existing','new') or p_status not in ('booked','confirmed') then
    raise exception 'invalid_choice' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select * into b from public.booking_requests where reservation_id = r.id for update;
  if b.reservation_id is null or b.linked_at is not null or r.status <> 'pending' then
    raise exception 'not_an_open_request' using errcode = '22023';
  end if;

  select id into v_guest from public.guests
   where org_id = r.org_id and phone_e164 = b.phone_e164 and deleted_at is null;
  if p_link = 'existing' and v_guest is null then
    raise exception 'no_matching_guest' using errcode = '22023';
  elsif p_link = 'new' then
    if v_guest is not null then raise exception 'phone_matches_existing_guest' using errcode = '22023'; end if;
    insert into public.guests (org_id, full_name, phone_e164, email, created_at_restaurant_id)
    values (r.org_id, b.full_name, b.phone_e164, b.email::extensions.citext, r.restaurant_id)
    returning id into v_guest;
  end if;

  if b.health_consent then
    insert into public.consents (guest_id, purpose, granted, source, evidence)
    values (v_guest, 'health_data_allergy', true, 'web', b.consent_evidence || ', linked by host');
  end if;

  perform set_config('app.confirming_request', 'on', true);
  update public.reservations set guest_id = v_guest, status = p_status where id = r.id;
  perform set_config('app.confirming_request', '', true);

  if b.health_consent then
    select id into v_tag from public.tags where org_id = r.org_id and system_key = 'allergy';
    if v_tag is not null then
      insert into public.guest_tags (guest_id, tag_id, org_id, source)
      values (v_guest, v_tag, r.org_id, 'auto') on conflict do nothing;
    end if;
  end if;

  -- Contact details now live on the guest profile only (erasure covers them there).
  update public.booking_requests
     set linked_at = now(), linked_guest_id = v_guest, linked_by = (select auth.uid()),
         full_name = null, phone_e164 = null, email = null
   where reservation_id = r.id;
  return jsonb_build_object('reservation_id', r.id, 'guest_id', v_guest, 'status', p_status, 'link', p_link);
end $$;

-- Unconfirmed requests keep contact details only until 30 days after the requested time.
create or replace function app.purge_booking_requests() returns int
language sql security definer set search_path = '' as $$
  with d as (
    update public.booking_requests b set full_name = null, phone_e164 = null, email = null
      from public.reservations r
     where r.id = b.reservation_id and b.linked_at is null and b.phone_e164 is not null
       and r.starts_at < now() - interval '30 days'
    returning 1)
  select count(*)::int from d
$$;

-- ---------------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------------
revoke all on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text),
  public.booking_request_match(uuid), public.confirm_booking_request(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text)
  to service_role;
grant execute on function public.booking_request_match(uuid), public.confirm_booking_request(uuid, text, text)
  to authenticated, service_role;
revoke all on function app.purge_rate_limits(), app.purge_booking_requests(), app.hash_key(text)
  from public, anon, authenticated;
grant execute on function app.purge_rate_limits(), app.purge_booking_requests() to service_role;
revoke execute on function app.rate_limit(text, int, interval), app.booking_slots(uuid, date, int)
  from authenticated;

commit;
