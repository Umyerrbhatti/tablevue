-- ============================================================================
-- TableVue · Migration 0007c · Fixes from QA (Rami) and security (Tariq) review of 0007a/0007b
-- Target: Supabase, PostgreSQL 15+. Runs after 0007b. Idempotent.
--
-- N-1 MED  A plain UPDATE of reservations.guest_id could attach an unconfirmed web request to a
--          guest profile. The guard now covers status AND guest_id.
-- N-2 MED  Guards relied on custom settings (app.confirming_request, app.arrival_rpc,
--          app.health_purge) that any SQL session can set. Guards now check the executing role:
--          statements run by anon/authenticated are checked; the RPCs run as the owner
--          (SECURITY DEFINER), which a client cannot become. Applies to 0007a and 0007b guards.
-- N-4 LOW  create_booking_request requires p_client_key (fail closed).
-- N-5 MED  Purges are scheduled with pg_cron when available (else: deploy checklist item).
-- M-1 MED  Rate-limit buckets and the idempotency hash use HMAC-SHA-256 with a server-side
--          pepper (Vault secret 'tv_rate_limit_pepper' if present, else a locked table), not a
--          plain SHA-256 that can be reversed by enumerating phone numbers.
-- L-1      On confirmation the consent keeps the request's original time and references the
--          request; it is not dated by the confirming host.
-- Match    booking_request_match shows the full name only if the guest is already linked to the
--          host's restaurant; otherwise first name + last initial. Every lookup is audited
--          (no PII in the audit row).
-- Status   no_show is refused once anyone has arrived (use completed: the rest are counted as
--          no-show covers).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- M-1: peppered keys
-- ---------------------------------------------------------------------------
create table if not exists app.secrets (
  name   text primary key,
  value  bytea not null,
  created_at timestamptz not null default now()
);
revoke all on app.secrets from public, anon, authenticated, service_role;
insert into app.secrets (name, value) values ('rate_limit_pepper', extensions.gen_random_bytes(32))
on conflict (name) do nothing;

create or replace function app.pepper() returns bytea
language plpgsql stable security definer set search_path = '' as $$
declare v bytea;
begin
  if to_regclass('vault.decrypted_secrets') is not null then
    execute 'select convert_to(decrypted_secret, ''UTF8'') from vault.decrypted_secrets where name = $1'
       into v using 'tv_rate_limit_pepper';
  end if;
  if v is null then select value into v from app.secrets where name = 'rate_limit_pepper'; end if;
  return v;
end $$;

create or replace function app.hash_key(p text) returns text
language sql stable security definer set search_path = '' as $$
  select encode(extensions.hmac(convert_to(coalesce(p, ''), 'UTF8'), app.pepper(), 'sha256'), 'hex')
$$;
revoke all on function app.pepper(), app.hash_key(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- N-1 / N-2: web request guard on status and guest_id, by executing role
-- ---------------------------------------------------------------------------
create or replace function app.has_unlinked_request(p_reservation uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.booking_requests b where b.reservation_id = p_reservation and b.linked_at is null)
$$;
revoke all on function app.has_unlinked_request(uuid) from public, anon;
grant execute on function app.has_unlinked_request(uuid) to authenticated, service_role;

-- SECURITY INVOKER on purpose: current_user is the client role for direct statements and the
-- function owner when the change comes from confirm_booking_request.
create or replace function app.pending_request_guard() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if current_user::text in ('authenticated','anon')
     and ((old.status = 'pending' and new.status not in ('pending','cancelled'))
          or new.guest_id is distinct from old.guest_id)
     and app.has_unlinked_request(new.id) then
    raise exception 'use confirm_booking_request to accept a web request' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists reservations_pending_request_guard on public.reservations;
create trigger reservations_pending_request_guard before update of status, guest_id on public.reservations
  for each row execute function app.pending_request_guard();

-- ---------------------------------------------------------------------------
-- N-2: arrival / party-size guard by executing role; no_show after arrivals refused
-- ---------------------------------------------------------------------------
create or replace function app.reservations_arrivals_before() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if current_user::text in ('authenticated','anon') then
    if new.arrived_count is distinct from old.arrived_count or new.no_show_count is distinct from old.no_show_count then
      raise exception 'arrived_count is changed only by check-in or record_arrival' using errcode = '42501';
    end if;
    if new.party_size is distinct from old.party_size then
      raise exception 'party size is changed only by change_party_size' using errcode = '42501';
    end if;
    -- Client-set log metadata is ignored for direct statements.
    perform set_config('app.arrival_method', '', true);
    perform set_config('app.arrival_reason', '', true);
    perform set_config('app.arrival_key', '', true);
    perform set_config('app.arrival_device', '', true);
    perform set_config('app.arrival_token', '', true);
  end if;

  if new.status in ('arrived','seated') and old.status not in ('arrived','seated') and new.arrived_count = 0 then
    new.arrived_count := new.party_size;
    perform set_config('app.arrival_method', 'status_default', true);
  end if;
  if new.arrived_count > 0 and new.status = 'confirmed' and old.arrived_count = 0 then
    new.status := 'arrived';
  elsif new.arrived_count = 0 and old.arrived_count > 0 and new.status = 'arrived' then
    new.status := 'confirmed';
  end if;
  if new.status = 'completed' and old.status <> 'completed' then
    if new.arrived_count = 0 then
      raise exception 'no arrivals recorded: mark the booking as no_show' using errcode = '22023';
    end if;
    new.no_show_count := new.party_size - new.arrived_count;
  elsif new.status = 'no_show' and old.status <> 'no_show' then
    if new.arrived_count > 0 then
      raise exception 'guests have arrived: complete the booking instead (the rest count as no-show covers)'
        using errcode = '22023';
    end if;
    new.no_show_count := new.party_size;
  end if;
  return new;
end $$;

-- Health notes: only the purge (running as owner) may clear content.
create or replace function app.health_notes_protect() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if pg_trigger_depth() > 1 then return old; end if;
    raise exception 'health notes are purged, not deleted' using errcode = '42501';
  end if;
  if current_user::text in ('authenticated','anon','service_role')
     or coalesce(current_setting('app.health_purge', true), '') <> 'on' then
    raise exception 'health notes are immutable' using errcode = '42501';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- N-4 / M-1: create_booking_request (client key required; peppered hashes)
-- ---------------------------------------------------------------------------
create or replace function public.create_booking_request(
  p_booking_slug text, p_starts_at timestamptz, p_party_size int, p_name text, p_phone text,
  p_email text, p_request text, p_health_consent boolean, p_idempotency_key text,
  p_client_key text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare rest public.restaurants; ob jsonb; v_phone text; v_res public.reservations; v_prev record;
        v_request text := nullif(btrim(coalesce(p_request, '')), ''); v_health boolean; v_hash bytea;
        v_email text := nullif(btrim(coalesce(p_email, '')), ''); v_open_holds int;
begin
  if coalesce(btrim(p_client_key), '') = '' then
    raise exception 'client_key_required' using errcode = '22023';
  end if;
  select * into rest from public.restaurants where booking_slug = p_booking_slug;
  if rest.id is null then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');

  v_hash := extensions.hmac(convert_to(concat_ws('|', p_starts_at::text, p_party_size::text, btrim(coalesce(p_name, '')),
                                        v_phone, lower(coalesce(v_email, '')), coalesce(v_request, ''),
                                        coalesce(p_health_consent, false)::text), 'UTF8'), app.pepper(), 'sha256');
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

  perform app.rate_limit('booking-client:' || rest.id || ':' || app.hash_key(p_client_key), 5, interval '1 hour');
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
-- Match view (masked unless the guest is already visible to this restaurant) + audit
-- ---------------------------------------------------------------------------
create or replace function public.booking_request_match(p_reservation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare b public.booking_requests; r public.reservations; g public.guests; v_visible boolean; v_class text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  select * into b from public.booking_requests where reservation_id = r.id;
  if b.reservation_id is null or b.linked_at is not null then
    return jsonb_build_object('open_request', false);
  end if;
  select * into g from public.guests where org_id = r.org_id and phone_e164 = b.phone_e164 and deleted_at is null;
  v_visible := g.id is not null and exists (select 1 from public.guest_restaurant_links l
                                             where l.guest_id = g.id and l.restaurant_id = r.restaurant_id);
  v_class := case when g.id is null then 'no_match' when v_visible then 'match_this_restaurant' else 'match_in_group' end;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'booking_request_match', r.id::text, 'INSERT',
          jsonb_build_object('result', v_class), (select auth.uid()));
  return jsonb_build_object(
    'open_request', true,
    'request_name', b.full_name,
    'match', v_class,
    'guest_id', g.id,
    'guest_name', case when g.id is null then null
                       when v_visible then g.full_name
                       else split_part(g.full_name, ' ', 1) || coalesce(' ' || left(nullif(split_part(g.full_name, ' ', 2), ''), 1) || '.', '') end,
    'name_matches', g.id is not null and lower(btrim(g.full_name)) = lower(btrim(b.full_name)),
    'health_consent', b.health_consent,
    'prompt', case when g.id is not null then 'Confirm identity with the guest before linking' end);
end $$;

-- ---------------------------------------------------------------------------
-- L-1: consent keeps the request's time; no settable bypass flag
-- ---------------------------------------------------------------------------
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
    insert into public.consents (guest_id, purpose, granted, source, evidence, recorded_at)
    values (v_guest, 'health_data_allergy', true, 'web',
            b.consent_evidence || ' (request ' || r.id || ', given ' || b.created_at || '; linked by host)',
            b.created_at);
  end if;

  update public.reservations set guest_id = v_guest, status = p_status where id = r.id;

  if b.health_consent then
    select id into v_tag from public.tags where org_id = r.org_id and system_key = 'allergy';
    if v_tag is not null then
      insert into public.guest_tags (guest_id, tag_id, org_id, source)
      values (v_guest, v_tag, r.org_id, 'auto') on conflict do nothing;
    end if;
  end if;

  update public.booking_requests
     set linked_at = now(), linked_guest_id = v_guest, linked_by = (select auth.uid()),
         full_name = null, phone_e164 = null, email = null
   where reservation_id = r.id;
  return jsonb_build_object('reservation_id', r.id, 'guest_id', v_guest, 'status', p_status, 'link', p_link);
end $$;

-- ---------------------------------------------------------------------------
-- N-5: schedule purges where pg_cron exists (Supabase: enable the extension first)
-- ---------------------------------------------------------------------------
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_rate_limits',     '17 3 * * *', 'select app.purge_rate_limits()')$q$;
    execute $q$select cron.schedule('tv_purge_booking_requests', '27 3 * * *', 'select app.purge_booking_requests()')$q$;
    execute $q$select cron.schedule('tv_purge_health_notes',     '37 3 * * *', 'select app.purge_health_notes()')$q$;
  else
    raise notice 'pg_cron not installed: schedule app.purge_rate_limits, app.purge_booking_requests and app.purge_health_notes daily (deploy checklist)';
  end if;
end $$;

-- Grants (signatures unchanged; re-assert after replace)
revoke all on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text),
  public.booking_request_match(uuid), public.confirm_booking_request(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.create_booking_request(text, timestamptz, int, text, text, text, text, boolean, text, text)
  to service_role;
grant execute on function public.booking_request_match(uuid), public.confirm_booking_request(uuid, text, text)
  to authenticated, service_role;

commit;
