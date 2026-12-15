-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009h (draft) · create_reservation becomes a thin wrapper over
-- create_staff_reservation (lead decisions B2, 9 Dec)
-- Runs after 20261211090000_message_guard_request_is_health. Idempotent.
--
-- Why: 0007z closes raw INSERT on reservations for staff so the cover cap, the manager override and
-- the 2 h back-date limit cannot be skipped. 0009b's create_reservation is SECURITY DEFINER and
-- inserted directly, so it skipped all three. It must land before (or with) 0007z in production.
--
-- Decisions (lead, 9 Dec):
--   W1 Hosts book through public.create_staff_reservation: cover cap, manager override (reason code),
--      2 h back-date limit, optional tables. The wrapper keeps the guest step (org-scoped guest or
--      upsert_guest; only walk-ins may be anonymous), the rate limit and request_flagged.
--      0009b's 15-minute back-date window is gone (create_staff_reservation's 2 h applies).
--   W2 p_status: only 'confirmed' or null (staff bookings are confirmed); anything else -> 22023.
--   W3 The idempotency key is passed straight through to floor_request_keys (create_staff_reservation
--      replays or raises TV409). reservation_create_requests is kept for one job only: its peppered
--      hash also covers the guest identity inputs (name, phone, email) that create_staff_reservation
--      never sees, so a retry under the same key with a different guest is refused instead of
--      creating or touching a second guest record; a true replay returns before upsert_guest runs.
--      Same 7-day purge (0009c). Conflict errcode is now TV409, as in create_staff_reservation.
--   W4 p_table_ids and p_override_reason are pass-through parameters (signature change: 13 args).
--   W5 request_flagged uses app.request_is_health (one matcher, tag-scope words never flag).
--   W6 service_role (imports) keeps a direct insert: create_staff_reservation is host-only, and
--      0007z leaves service_role's INSERT in place. Imports are always 'confirmed' and get no cap.
-- ============================================================================
begin;

drop function if exists public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text);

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
  p_status          text    default null,
  p_guest_request   text    default null,
  p_table_ids       uuid[]  default null,
  p_override_reason text    default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_guest uuid; v_hash text; v_prev public.reservation_create_requests;
        r public.reservations; v_svc boolean := app.is_service(); v_res jsonb;
begin
  if not (v_svc or app.has_role(p_restaurant_id, 'host')) then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  if not v_svc then
    perform app.rate_limit('create_res:' || (select auth.uid())::text, 60, interval '1 minute');
  end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'idempotency key is required' using errcode = '22023';
  end if;
  -- W2
  if p_status is not null and p_status <> 'confirmed' then
    raise exception 'a staff booking is created as confirmed' using errcode = '22023';
  end if;
  if coalesce(p_source, '') not in ('phone','walk_in','guest_app','website','google','instagram','concierge','portal') then
    raise exception 'unknown source' using errcode = '22023';
  end if;
  if p_guest_request is not null and length(p_guest_request) > 2000 then
    raise exception 'guest request too long' using errcode = '22023';
  end if;
  if p_starts_at is not null and p_starts_at > now() + interval '366 days' then
    raise exception 'start time must be at most a year ahead' using errcode = '22023';
  end if;

  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;

  -- W3: wrapper-level replay / conflict (covers the guest identity inputs).
  v_hash := app.hash_key(concat_ws('|', 'create_reservation', p_restaurant_id, p_idempotency_key, p_party_size, p_starts_at,
                         p_guest_id, lower(btrim(p_full_name)), p_phone_e164, lower(p_email), p_source, p_guest_request,
                         array_to_string(p_table_ids, ','), p_override_reason));
  select * into v_prev from public.reservation_create_requests
   where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    select * into r from public.reservations where id = v_prev.reservation_id;
    return jsonb_build_object('result', 'replay', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                              'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at,
                              'request_flagged', app.request_is_health(v_org, coalesce(r.guest_request, '')));
  end if;

  -- Guest: an existing guest must be in this restaurant's org; otherwise create/match via upsert_guest.
  if p_guest_id is not null then
    if not exists (select 1 from public.guests where id = p_guest_id and org_id = v_org and deleted_at is null) then
      raise exception 'guest not found' using errcode = 'P0002';   -- same error for other orgs: no oracle
    end if;
    v_guest := p_guest_id;
  elsif nullif(btrim(coalesce(p_full_name, '')), '') is not null then
    v_guest := public.upsert_guest(p_restaurant_id, p_full_name, p_phone_e164, p_email);
  elsif p_source <> 'walk_in' then
    raise exception 'a guest or a name is required (only walk-ins may be anonymous)' using errcode = '22023';
  end if;

  if v_svc then
    -- W6: imports.
    if p_party_size is null or p_party_size not between 1 and 50 then
      raise exception 'party size must be 1 to 50' using errcode = '22023';
    end if;
    if p_table_ids is not null or p_override_reason is not null then
      raise exception 'tables and overrides are staff-only' using errcode = '22023';
    end if;
    insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request)
    values (p_restaurant_id, v_guest, p_party_size, p_starts_at, 'confirmed', p_source, nullif(p_guest_request, ''))
    returning * into r;
    v_res := jsonb_build_object('result', 'created');
  else
    -- W1: cover cap, override, back-date limit, tables, floor_request_keys idempotency.
    v_res := public.create_staff_reservation(p_restaurant_id, p_starts_at, p_party_size, p_idempotency_key,
                                             v_guest, p_source, nullif(p_guest_request, ''), p_table_ids, p_override_reason);
    select * into strict r from public.reservations where id = (v_res ->> 'reservation_id')::uuid;
  end if;

  if v_guest is not null then
    insert into public.guest_restaurant_links (guest_id, restaurant_id, org_id)
    values (v_guest, p_restaurant_id, v_org)
    on conflict (guest_id, restaurant_id) do update set last_seen_at = now();
  end if;

  insert into public.reservation_create_requests (restaurant_id, idempotency_key, reservation_id, request_hash)
  values (p_restaurant_id, p_idempotency_key, r.id, v_hash);

  return v_res || jsonb_build_object('reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                                     'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at,
                                     'request_flagged', app.request_is_health(v_org, coalesce(r.guest_request, '')));
end $$;
revoke all on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text, uuid[], text)
  from public, anon;
grant execute on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text, uuid[], text)
  to authenticated, service_role;

commit;
