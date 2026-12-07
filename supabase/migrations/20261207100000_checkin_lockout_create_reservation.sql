-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009b (draft) · MVP server functions: check-in lockout + create_reservation
-- Runs after 20261207090000_message_templates_contract. Idempotent.
--
-- A. Check-in brute-force lockout (server side of Maya's CHECKIN_LIMIT: 5 failures / 60 s, lock 30 s).
--    check_in_by_token already rate-limits every call (30/min per user, 0007d) and logs each failure to
--    checkin_attempts (append-only). This adds: once the same staff user OR the same device has 5
--    not_found failures in 60 s at a restaurant, further scans there return {result:'locked',
--    retry_after_s} for 30 s from the last failure, without touching tokens. Same rule for every
--    caller except service_role.
-- B. create_reservation: the host-side create RPC for the MVP. Until now the iPad inserted rows
--    directly (allowed by 0007o's insert guard). The RPC does the same insert with server checks:
--    tenant role, guest in the same org (or created via upsert_guest), party/time limits,
--    status pending|booked|confirmed, idempotency key, rate limit. Direct inserts keep working.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- A. Lockout
-- ---------------------------------------------------------------------------
create index if not exists checkin_attempts_lockout_idx
  on public.checkin_attempts (restaurant_id, created_at) where result = 'not_found';

create or replace function app.checkin_locked(p_restaurant uuid, p_device text)
returns int language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); v_n int; v_last timestamptz;
begin
  if app.is_service() then return 0; end if;
  select count(*), max(created_at) into v_n, v_last
    from public.checkin_attempts
   where restaurant_id = p_restaurant and result = 'not_found' and created_at > now() - interval '60 seconds'
     and ((v_uid is not null and actor = v_uid) or (p_device is not null and device_id = left(p_device, 64)));
  if v_n >= 5 and v_last > now() - interval '30 seconds' then
    return greatest(1, ceil(extract(epoch from (v_last + interval '30 seconds' - now())))::int);
  end if;
  return 0;
end $$;
revoke all on function app.checkin_locked(uuid, text) from public, anon, authenticated;

-- Lookup (scan): same signature and behaviour as 0007b, plus the lockout. No device on lookups,
-- so the lock keys on the staff user.
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_wait int;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  v_wait := app.checkin_locked(p_restaurant_id, null);
  if v_wait > 0 then
    return jsonb_build_object('result', 'locked', 'retry_after_s', v_wait);
  end if;
  return app.check_in(p_restaurant_id, p_token, null, null, null);
end $$;

-- Confirm (count arrivals): same contract as 0007b, plus the lockout (user or device).
create or replace function public.check_in_by_token(p_restaurant_id uuid, p_token text, p_count int,
                                                    p_idempotency_key text, p_device_id text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_wait int;
begin
  if p_count is null or p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'count and idempotency key are required' using errcode = '22023';
  end if;
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  v_wait := app.checkin_locked(p_restaurant_id, p_device_id);
  if v_wait > 0 then
    return jsonb_build_object('result', 'locked', 'retry_after_s', v_wait);
  end if;
  return app.check_in(p_restaurant_id, p_token, p_count, p_idempotency_key, p_device_id);
end $$;
revoke all on function public.check_in_by_token(uuid, text) from public, anon;
revoke all on function public.check_in_by_token(uuid, text, int, text, text) from public, anon;
grant execute on function public.check_in_by_token(uuid, text) to authenticated, service_role;
grant execute on function public.check_in_by_token(uuid, text, int, text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- B. create_reservation
-- ---------------------------------------------------------------------------
create table if not exists public.reservation_create_requests (
  restaurant_id   uuid not null references public.restaurants (id) on delete cascade,
  idempotency_key text not null check (length(idempotency_key) between 8 and 100),
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  request_hash    text not null,
  created_at      timestamptz not null default now(),
  primary key (restaurant_id, idempotency_key)
);
alter table public.reservation_create_requests enable row level security;   -- no policies: via the RPC only
revoke all on public.reservation_create_requests from anon, authenticated;

create or replace function public.create_reservation(
  p_restaurant_id   uuid,
  p_party_size      int,
  p_starts_at       timestamptz,
  p_idempotency_key text,
  p_guest_id        uuid    default null,
  p_full_name       text    default null,
  p_phone_e164      text    default null,
  p_email           text    default null,
  p_source          text    default 'phone',
  p_status          text    default 'confirmed',
  p_guest_request   text    default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_guest uuid; v_hash text; v_prev public.reservation_create_requests;
        r public.reservations;
begin
  if not (app.is_service() or app.has_role(p_restaurant_id, 'host')) then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  if not app.is_service() then
    perform app.rate_limit('create_res:' || (select auth.uid())::text, 60, interval '1 minute');
  end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'idempotency key is required' using errcode = '22023';
  end if;
  if p_party_size is null or p_party_size not between 1 and 50 then
    raise exception 'party size must be 1 to 50' using errcode = '22023';
  end if;
  if p_starts_at is null or p_starts_at < now() - interval '15 minutes' or p_starts_at > now() + interval '366 days' then
    raise exception 'start time must be from 15 minutes ago up to a year ahead' using errcode = '22023';
  end if;
  if coalesce(p_status, '') not in ('pending','booked','confirmed') then
    raise exception 'a new booking starts as pending, booked or confirmed' using errcode = '22023';
  end if;
  if coalesce(p_source, '') not in ('phone','walk_in','guest_app','website','google','instagram','concierge','portal') then
    raise exception 'unknown source' using errcode = '22023';
  end if;
  if p_guest_request is not null and length(p_guest_request) > 2000 then
    raise exception 'guest request too long' using errcode = '22023';
  end if;

  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;

  -- Idempotency: the same key returns the same booking; a different request under the same key is refused.
  v_hash := md5(concat_ws('|', p_party_size, p_starts_at, p_guest_id, lower(btrim(p_full_name)),
                          p_phone_e164, lower(p_email), p_source, p_status, p_guest_request));
  select * into v_prev from public.reservation_create_requests
   where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = '22023';
    end if;
    select * into r from public.reservations where id = v_prev.reservation_id;
    return jsonb_build_object('result', 'existing', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                              'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at);
  end if;

  -- Guest: an existing guest must be in this restaurant's org; otherwise create/match via upsert_guest.
  if p_guest_id is not null then
    if not exists (select 1 from public.guests where id = p_guest_id and org_id = v_org and deleted_at is null) then
      raise exception 'guest not found' using errcode = 'P0002';   -- same error for other orgs: no oracle
    end if;
    v_guest := p_guest_id;
    insert into public.guest_restaurant_links (guest_id, restaurant_id, org_id)
    values (v_guest, p_restaurant_id, v_org)
    on conflict (guest_id, restaurant_id) do update set last_seen_at = now();
  elsif nullif(btrim(coalesce(p_full_name, '')), '') is not null then
    v_guest := public.upsert_guest(p_restaurant_id, p_full_name, p_phone_e164, p_email);
  elsif p_source <> 'walk_in' then
    raise exception 'a guest or a name is required (only walk-ins may be anonymous)' using errcode = '22023';
  end if;

  insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request)
  values (p_restaurant_id, v_guest, p_party_size, p_starts_at, p_status, p_source, nullif(p_guest_request, ''))
  returning * into r;

  insert into public.reservation_create_requests (restaurant_id, idempotency_key, reservation_id, request_hash)
  values (p_restaurant_id, p_idempotency_key, r.id, v_hash);

  return jsonb_build_object('result', 'created', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                            'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at);
end $$;
revoke all on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  from public, anon;
grant execute on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  to authenticated, service_role;

commit;
