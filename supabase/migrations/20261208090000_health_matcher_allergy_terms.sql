-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009d (draft) · One health matcher: built-in rules UNION allergy_terms
-- Runs after 20261207110000_privacy_conditions_c8122eb. Idempotent.
--
-- Idris (via lead, 8 Dec): the flag source is public.allergy_terms (on main since 0002); make the message
-- guard and request_flagged use it so they match reservations.guest_request_flagged after 0007v.
-- Done as a UNION, not a replacement: allergy_terms alone lacks the conditions and allergens Tariq/Rami
-- required (diabetic, pregnant, asthma, walnut, almond, hazelnut...), the evasion normalisation and
-- the mixed-script rule (Rami F-3, MS suite). Replacing it would weaken the server control.
--   app.tv_has_health_words_org(org, text) = built-in matcher OR any active allergy_terms row
--   (global or the org's own) matching the raw text, its normalised form, or the normalised form with
--   separators removed (same evasion handling as the built-in matcher).
-- Proposal for 0007v: app.request_is_health(org, text) := app.tv_has_health_words_org(org, text),
-- so there is literally one function. Until then, allergy_terms edits apply to both sides.
-- ============================================================================
begin;

create or replace function app.tv_has_health_words_org(p_org uuid, p text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare n text;
  -- Tag-scope words: halal, kosher, zabiha, jain + Arabic (lead ruling, 10 Dec): religious dietary preferences are not health data and must not
  -- flag. Removed before matching, so "halal" alone passes but "halal, peanut allergy" is still flagged.
  -- Same list as Idris's request_is_health strip (fix/g4c-health-tags).
  tag_scope constant text := '\m(halal|kosher|zabiha|zabihah|jain)\M';
  tag_scope_ar constant text := '(^|[^[:alnum:]])(و|ف|ب)?(ال)?(حلال|كوشر|ذبيحه|ذبيحة|جاين|جايني)(?=$|[^[:alnum:]])';
begin
  if coalesce(btrim(p), '') = '' then return false; end if;
  p := regexp_replace(regexp_replace(p, tag_scope, ' ', 'gi'), tag_scope_ar, '\1 ', 'g');
  if btrim(p) = '' then return false; end if;
  if app.tv_has_health_words(p) then return true; end if;
  n := app.tv_norm_ar(app.tv_norm_text(p, 'i'));
  n := regexp_replace(regexp_replace(n, tag_scope, ' ', 'gi'), tag_scope_ar, '\1 ', 'g');
  return exists (select 1 from public.allergy_terms t
                  where t.is_active and t.scope = 'all' and (t.org_id is null or t.org_id = p_org)   -- tag-scope rows never flag (Rami TG7h; scope from 0007aj)
                    and (p ~* t.pattern or n ~* t.pattern
                         or regexp_replace(n, '[^[:alnum:]]+', ' ', 'g') ~* t.pattern
                         or regexp_replace(n, '[^[:alnum:]]+', '', 'g') ~* t.pattern));   -- k.i.w.i, k i w i
end $$;
revoke all on function app.tv_has_health_words_org(uuid, text) from public, anon, authenticated;

create or replace function app.message_outbox_param_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v text; t text; req text; req_trim text; v_rname text; v_org uuid;
begin
  select name, org_id into v_rname, v_org from public.restaurants where id = new.restaurant_id;
  select lower(trim(coalesce(r.guest_request,''))) into req_trim from public.reservations r where r.id = new.reservation_id;
  select lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req from public.reservations r where r.id = new.reservation_id;
  for k, v, t in select key, value #>> '{}', jsonb_typeof(value) from jsonb_each(new.params) loop
    if t not in ('string','number') then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    if length(v) > 200 or v ~ '[\r\n\t]' then
      raise exception 'param_shape' using errcode = '22023';
    end if;
    continue when k = 'restaurant_name' and v = v_rname;
    if app.tv_has_health_words_org(v_org, v) or app.tv_has_mixed_script(v) then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then
      raise exception 'param_health_content' using errcode = '22023';
    end if;
  end loop;
  return new;
end $$;

create or replace function app.message_params_health_hit(p_params jsonb, p_restaurant uuid, p_reservation uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare k text; v text; req text; req_trim text; v_rname text; v_org uuid;
begin
  select name, org_id into v_rname, v_org from public.restaurants where id = p_restaurant;
  select lower(trim(coalesce(r.guest_request,''))),
         lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req_trim, req from public.reservations r where r.id = p_reservation;
  for k, v in select key, value #>> '{}' from jsonb_each(p_params) loop
    continue when k = 'restaurant_name' and v = v_rname;
    if app.tv_has_health_words_org(v_org, v) or app.tv_has_mixed_script(v) then return true; end if;
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then return true; end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then return true; end if;
  end loop;
  return false;
end $$;
revoke all on function app.message_params_health_hit(jsonb, uuid, uuid) from public, anon, authenticated;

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
  -- C-a (Tariq): peppered HMAC (app.hash_key), never a plain digest of contact details.
  v_hash := app.hash_key(concat_ws('|', p_restaurant_id, p_idempotency_key, p_party_size, p_starts_at, p_guest_id,
                         lower(btrim(p_full_name)), p_phone_e164, lower(p_email), p_source, p_status, p_guest_request));
  select * into v_prev from public.reservation_create_requests
   where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = '22023';
    end if;
    select * into r from public.reservations where id = v_prev.reservation_id;
    return jsonb_build_object('result', 'existing', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                              'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at,
                              'request_flagged', app.tv_has_health_words_org(v_org, coalesce(r.guest_request, '')));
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

  -- C-e (Tariq): the server's own verdict on the request text, so the iPad flag matches the server.
  return jsonb_build_object('result', 'created', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                            'status', r.status, 'starts_at', r.starts_at, 'ends_at', r.ends_at,
                            'request_flagged', app.tv_has_health_words_org(v_org, coalesce(p_guest_request, '')));
end $$;
revoke all on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  from public, anon;
grant execute on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  to authenticated, service_role;

commit;
