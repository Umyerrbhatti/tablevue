-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009c (draft) · Tariq's conditions on c8122eb (7 Dec)
-- Runs after 20261207100000_checkin_lockout_create_reservation. Idempotent.
--   C-a MUST   create_reservation request_hash: peppered HMAC (app.hash_key) instead of plain md5;
--              rows purged after 7 days; erasing a guest deletes the rows for their bookings.
--   C-b SHOULD message_override_log append-only (UPDATE/DELETE/TRUNCATE refused) + 12-month purge.
--   C-c SHOULD booking_confirmed / running_late_check time = starts_at in the restaurant timezone, not the caller's.
--   C-d SHOULD purges scheduled with pg_cron where installed; deploy checklist updated (README).
--   C-e SHOULD create_reservation returns request_flagged = app.tv_has_health_words(guest_request).
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- C-a. Idempotency rows: HMAC, 7-day purge, erasure
-- ---------------------------------------------------------------------------
-- Draft-only table: any row hashed with the old md5 is dropped (it can't be re-keyed; the key only dedupes retries).
delete from public.reservation_create_requests where request_hash !~ '^[0-9a-f]{64}$';
alter table public.reservation_create_requests drop constraint if exists reservation_create_requests_hash_hmac;
alter table public.reservation_create_requests add constraint reservation_create_requests_hash_hmac
  check (request_hash ~ '^[0-9a-f]{64}$');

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
                              'request_flagged', app.tv_has_health_words(coalesce(r.guest_request, '')));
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
                            'request_flagged', app.tv_has_health_words(coalesce(p_guest_request, '')));
end $$;
revoke all on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  from public, anon;
grant execute on function public.create_reservation(uuid, int, timestamptz, text, uuid, text, text, text, text, text, text)
  to authenticated, service_role;

create or replace function app.purge_reservation_create_requests() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from public.reservation_create_requests where created_at < now() - interval '7 days';
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function app.purge_reservation_create_requests() from public, anon, authenticated;

-- Erasure: whatever path deletes a guest (erase_guest included), the retry rows of their bookings go too.
create or replace function app.guest_delete_create_requests() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.reservation_create_requests q
   using public.reservations r
   where r.id = q.reservation_id and r.guest_id = old.id;
  return old;
end $$;
drop trigger if exists guests_delete_create_requests on public.guests;
create trigger guests_delete_create_requests before delete on public.guests
  for each row execute function app.guest_delete_create_requests();
revoke all on function app.guest_delete_create_requests() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- C-b. message_override_log: append-only, 12-month purge
-- ---------------------------------------------------------------------------
create or replace function app.message_override_log_protect() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' and coalesce(current_setting('app.override_log_purge', true), '') = 'on' then
    return old;
  end if;
  raise exception 'message_override_log is append-only' using errcode = '42501';
end $$;
drop trigger if exists message_override_log_append_only on public.message_override_log;
create trigger message_override_log_append_only before update or delete on public.message_override_log
  for each row execute function app.message_override_log_protect();
drop trigger if exists message_override_log_no_truncate on public.message_override_log;
create trigger message_override_log_no_truncate before truncate on public.message_override_log
  for each statement execute function app.message_override_log_protect();
revoke all on function app.message_override_log_protect() from public, anon, authenticated;

create or replace function app.purge_message_override_log() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  perform set_config('app.override_log_purge', 'on', true);
  delete from public.message_override_log where created_at < now() - interval '12 months';
  get diagnostics n = row_count;
  perform set_config('app.override_log_purge', '', true);
  return n;
end $$;
revoke all on function app.purge_message_override_log() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- C-c. queue_guest_message: time from the booking, in the restaurant timezone
-- ---------------------------------------------------------------------------
create or replace function public.queue_guest_message(
  p_reservation uuid, p_template text, p_channel text, p_params jsonb default '{}', p_deposit uuid default null,
  p_client_health_hit boolean default false, p_health_override boolean default false)
returns public.message_outbox
language plpgsql security definer set search_path = '' as $$
declare
  r public.reservations; t public.message_templates; br public.booking_requests;
  g public.guests; v_reason text; v_has_contact boolean; out_row public.message_outbox;
  v_params jsonb; v_first text; v_server_hit boolean;
begin
  if p_channel is null or p_channel not in ('whatsapp','email') then
    raise exception 'channel_not_supported' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation;
  if not found then raise exception 'reservation_not_found' using errcode = 'P0002'; end if;
  -- Hosts call this from the iPad (Maya's msgRequest); the server/webhooks call it as service_role.
  -- Tenant isolation: a host only for their own restaurant (same error as not-found, no existence oracle).
  if not app.is_service() then
    if not app.has_role(r.restaurant_id, 'host') then
      raise exception 'reservation_not_found' using errcode = 'P0002';
    end if;
    perform app.rate_limit('msg:' || (select auth.uid())::text, 30, interval '1 minute');
  end if;
  select * into t from public.message_templates where key = p_template and channel = p_channel;
  if not found then raise exception 'template_not_found' using errcode = 'P0002'; end if;
  if p_params is null or jsonb_typeof(p_params) <> 'object' then
    raise exception 'params_must_be_object' using errcode = '22023';
  end if;
  -- D9 / M-6: only declared parameters, never health data or free text
  if exists (select 1 from jsonb_object_keys(p_params) k where not (k = any (t.allowed_params))) then
    raise exception 'param_not_allowed' using errcode = '22023';
  end if;
  if p_params ? 'wait_minutes' and (p_params->>'wait_minutes') !~ '^[0-9]{1,3}$' then
    raise exception 'param_shape' using errcode = '22023';
  end if;

  select * into br from public.booking_requests where reservation_id = r.id;
  if r.guest_id is not null then
    select * into g from public.guests where id = r.guest_id;
  end if;

  -- Server-filled params (Tariq 29 Nov): names and party size come from the records, never the caller.
  v_params := p_params;
  if 'restaurant_name' = any (t.allowed_params) then
    v_params := v_params || jsonb_build_object('restaurant_name', (select name from public.restaurants where id = r.restaurant_id));
  end if;
  if 'guest_first_name' = any (t.allowed_params) then
    v_first := nullif(split_part(btrim(coalesce(g.full_name, br.full_name, '')), ' ', 1), '');
    v_params := case when v_first is null then v_params - 'guest_first_name'
                     else v_params || jsonb_build_object('guest_first_name', v_first) end;
  end if;
  -- C-c (Tariq): the time is the booking's start in the restaurant's timezone, never the caller's.
  if 'time' = any (t.allowed_params) then
    v_params := v_params || jsonb_build_object('time',
      (select to_char(r.starts_at at time zone x.timezone, 'HH24:MI') from public.restaurants x where x.id = r.restaurant_id));
  end if;
  if 'party_size' = any (t.allowed_params) then
    v_params := v_params || jsonb_build_object('party_size', r.party_size::text);
  end if;
  -- M-a: money comes from the deposit row, never the caller (a missing/foreign deposit is blocked below).
  if ('amount' = any (t.allowed_params) or 'currency' = any (t.allowed_params)) then
    v_params := v_params - 'amount' - 'currency';
    select v_params || jsonb_build_object('amount', to_char(d.amount, 'FM999999990.00'), 'currency', d.currency)
      into v_params from public.deposits d where d.id = p_deposit and d.reservation_id = r.id;
    v_params := coalesce(v_params, p_params - 'amount' - 'currency');
  end if;

  v_server_hit := app.message_params_health_hit(v_params, r.restaurant_id, r.id);

  v_reason := case
    -- the server check is the control; a client hit without "send anyway" is also blocked
    when v_server_hit then 'health_value'
    when coalesce(p_client_health_hit, false) and not coalesce(p_health_override, false) then 'client_health_hit'
    when not coalesce((select sends_enabled from public.messaging_settings), false) then 'legal_signoff_pending'
    when not t.active then 'template_inactive'
    when r.guest_id is null and br.reservation_id is not null and br.linked_at is null
         and t.category <> 'transactional' then 'request_not_linked'
    when r.guest_id is null and br.reservation_id is null then 'no_recipient'
    when g.id is not null and g.deleted_at is not null then 'guest_erased'
    else null end;

  if v_reason is null then
    v_has_contact := case
      when g.id is not null then (p_channel = 'whatsapp' and g.phone_e164 is not null) or (p_channel = 'email' and g.email is not null)
      else (p_channel = 'whatsapp' and br.phone_e164 is not null) or (p_channel = 'email' and nullif(br.email,'') is not null) end;
    v_reason := case
      when not v_has_contact then 'no_contact_for_channel'
      when g.id is not null and not app.consent_granted(g.id, t.consent_purpose) then 'no_consent'
      else null end;
  end if;

  if v_reason is null and t.needs_deposit_confirmation then
    if p_deposit is null or not exists (select 1 from public.deposits d where d.id = p_deposit and d.reservation_id = r.id) then
      v_reason := 'deposit_mismatch';
    elsif not exists (select 1 from public.deposit_provider_confirmations c
                       where c.deposit_id = p_deposit
                         and c.kind = case p_template when 'deposit_refund' then 'refund' else 'topup' end) then
      v_reason := 'payment_not_confirmed';
    end if;
  end if;

  -- Never store health content, even in a blocked row.
  insert into public.message_outbox (restaurant_id, guest_id, reservation_id, deposit_id, template_key, channel,
                                     params, status, block_reason)
  values (r.restaurant_id, r.guest_id, r.id, p_deposit, p_template, p_channel,
          case when v_server_hit then '{}'::jsonb else v_params end,
          case when v_reason is null then 'queued' else 'blocked' end, v_reason)
  returning * into out_row;

  if coalesce(p_client_health_hit, false) or coalesce(p_health_override, false) or v_server_hit then
    insert into public.message_override_log (restaurant_id, reservation_id, template_key, channel, client_health_hit,
                                           health_override, server_health_hit, outcome, actor)
    values (r.restaurant_id, r.id, p_template, p_channel, coalesce(p_client_health_hit, false),
            coalesce(p_health_override, false), v_server_hit, coalesce(v_reason, 'queued'), (select auth.uid()));
  end if;
  return out_row;
end $$;
revoke all on function public.queue_guest_message(uuid, text, text, jsonb, uuid, boolean, boolean) from public, anon, authenticated;
grant execute on function public.queue_guest_message(uuid, text, text, jsonb, uuid, boolean, boolean) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- C-d. Schedule the messaging purges where pg_cron exists (else: README deploy checklist)
-- ---------------------------------------------------------------------------
do $do$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_message_outbox',          '47 3 * * *', 'select app.purge_message_outbox()')$q$;
    execute $q$select cron.schedule('tv_purge_message_override_log',    '52 3 * * *', 'select app.purge_message_override_log()')$q$;
    execute $q$select cron.schedule('tv_purge_reservation_create_reqs', '57 3 * * *', 'select app.purge_reservation_create_requests()')$q$;
  else
    raise notice 'pg_cron not installed: schedule app.purge_message_outbox, app.purge_message_override_log and app.purge_reservation_create_requests daily (deploy checklist)';
  end if;
end $do$;

commit;
