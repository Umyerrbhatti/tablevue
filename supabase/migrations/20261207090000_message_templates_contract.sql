-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0009a (draft) · MVP message templates + queue_guest_message contract
-- Runs after 20261206090000_message_param_health_guard. Idempotent.
--
-- Sources:
--   Lead decision (7 Dec): value filter = option (a) server guard on top of option (b) typed templates only.
--   Maya's confirmed contract (maya/pdpl-ui/README.md, 6 Dec):
--     queue_guest_message(p_reservation, p_template, p_channel, p_params, p_deposit,
--                         p_client_health_hit, p_health_override); no server_check flag; no link param.
--     Six templates with exact params; table_ready and wait_update seeded INACTIVE (waitlist backend pending).
--   Tariq (29 Nov): restaurant_* filled server-side; "send anyway" is recorded (who, when, recipient; no text)
--     and never skips the server check.
--   Tariq conditional pass on d891238 (7 Dec): M-a pay_link is built server-side from the deposit id, never
--     supplied by the caller; M-b restaurant_name filled server-side; L-a 30-day purge of outbox params/guest_id.
--   Rami MS60: a value-guard refusal through the queue writes a 'blocked' row, block_reason 'health_value',
--     with no value text.
-- The global kill switch (messaging_settings.sends_enabled = false) is NOT touched: every send stays blocked.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. The six MVP templates, both channels. Upsert so the params match the contract exactly.
-- ---------------------------------------------------------------------------
insert into public.message_templates (key, channel, category, consent_purpose, needs_deposit_confirmation, allowed_params, active)
select t.key, c.channel, t.category, t.purpose, false, t.params, t.active
from (values
  ('booking_confirmed',  'transactional', 'service',          array['guest_first_name','party_size','time','restaurant_name'], true),
  ('running_late_check', 'transactional', 'service',          array['guest_first_name','time','restaurant_name'],              true),
  ('reservation_link',   'transactional', 'service',          array['guest_first_name','restaurant_name'],                     true),
  ('feedback_request',   'feedback',      'feedback_request', array['guest_first_name','restaurant_name'],                     true),
  ('table_ready',        'transactional', 'service',          array['guest_first_name','restaurant_name'],                     false),
  ('wait_update',        'transactional', 'service',          array['guest_first_name','wait_minutes','restaurant_name'],      false)
) as t(key, category, purpose, params, active)
cross join (values ('whatsapp'), ('email')) as c(channel)
on conflict (key, channel) do update
  set category = excluded.category, consent_purpose = excluded.consent_purpose,
      needs_deposit_confirmation = excluded.needs_deposit_confirmation,
      allowed_params = excluded.allowed_params, active = excluded.active;

-- M-a (Tariq): the caller never supplies pay_link. The delivery worker builds the pay link from
-- message_outbox.deposit_id at send time (same as reservation_link). amount/currency come from the deposit row.
update public.message_templates set allowed_params = array['restaurant_name','amount','currency']
 where key in ('deposit_topup','deposit_refund');

-- ---------------------------------------------------------------------------
-- 2. "Send anyway" / client-detected health hits: recorded without any message text.
-- ---------------------------------------------------------------------------
create table if not exists public.message_override_log (
  id                 uuid primary key default gen_random_uuid(),
  restaurant_id      uuid not null references public.restaurants (id) on delete cascade,
  reservation_id     uuid references public.reservations (id) on delete set null,
  template_key       text not null,
  channel            text not null check (channel in ('whatsapp','email')),
  client_health_hit  boolean not null,
  health_override    boolean not null,
  server_health_hit  boolean not null,
  outcome            text not null check (outcome ~ '^[a-z_]+$'),
  actor              uuid,
  created_at         timestamptz not null default now()
);
alter table public.message_override_log enable row level security;   -- no policies: service_role / owner only
revoke all on public.message_override_log from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Value guard: a restaurant_name equal to the restaurant's own stored name is server data,
--    so it skips the keyword check ("Fish Market" stays sendable). Everything else is unchanged.
-- ---------------------------------------------------------------------------
create or replace function app.message_outbox_param_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v text; t text; req text; req_trim text; v_rname text;
begin
  select name into v_rname from public.restaurants where id = new.restaurant_id;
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
    if app.tv_has_health_words(v) or app.tv_has_mixed_script(v) then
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

-- Pure check used by the queue function (same rules as the trigger, returns instead of raising).
create or replace function app.message_params_health_hit(p_params jsonb, p_restaurant uuid, p_reservation uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare k text; v text; req text; req_trim text; v_rname text;
begin
  select name into v_rname from public.restaurants where id = p_restaurant;
  select lower(trim(coalesce(r.guest_request,''))),
         lower(coalesce(r.guest_request,'') || ' ' || coalesce(r.guest_request_original,''))
    into req_trim, req from public.reservations r where r.id = p_reservation;
  for k, v in select key, value #>> '{}' from jsonb_each(p_params) loop
    continue when k = 'restaurant_name' and v = v_rname;
    if app.tv_has_health_words(v) or app.tv_has_mixed_script(v) then return true; end if;
    if length(coalesce(req_trim,'')) >= 4 and position(req_trim in lower(v)) > 0 then return true; end if;
    if k <> 'restaurant_name' and length(v) >= 12 and position(lower(v) in coalesce(req,'')) > 0 then return true; end if;
  end loop;
  return false;
end $$;

-- ---------------------------------------------------------------------------
-- 4. queue_guest_message: Maya's contract. The 5-argument version is dropped so a call is never ambiguous.
-- ---------------------------------------------------------------------------
drop function if exists public.queue_guest_message(uuid, text, text, jsonb, uuid);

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
  if p_params ? 'time' and (p_params->>'time') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'param_shape' using errcode = '22023';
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
revoke all on function app.message_params_health_hit(jsonb, uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. L-a (Tariq): 30-day purge of message content and the guest link in the outbox.
--    Keeps the row (template, channel, status, reason, dates) for accountability; drops params and guest_id.
--    Not scheduled here (same as 0007l): the scheduler calls it daily.
-- ---------------------------------------------------------------------------
create or replace function app.purge_message_outbox() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.message_outbox set params = '{}'::jsonb, guest_id = null
   where created_at < now() - interval '30 days' and (params <> '{}'::jsonb or guest_id is not null);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function app.purge_message_outbox() from public, anon, authenticated;

commit;
