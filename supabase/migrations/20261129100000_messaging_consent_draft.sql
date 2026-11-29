-- ============================================================================
-- UNREVIEWED DRAFT. Do not apply to staging or production.
-- TableVue · Migration 0008 (draft) · Guest messaging: consent, send guard, STOP, templates
-- Runs after 0007n (20261128120000) on the current review branch; built and tested on 0007i (20261127200000). Idempotent.
--
-- Built only from:
--   ADR-0007 D7  : deposit messages go out only after the payment provider's webhook confirms;
--                  two templates, deposit_topup (pay link) and deposit_refund.
--   ADR-0007 D9  : health data is kitchen-only; it never appears in a message.
--   ADR-0007 D13 : a web request keeps its own contact details and consent until a host links it.
--   0006 rule    : channels are WhatsApp and email only (no SMS).
-- Every rule not covered by these sources is an open question (docs/messaging/OPEN_QUESTIONS.md).
-- Where a question is open, this draft chooses the most restrictive behaviour (block the send)
-- and marks the spot with "OPEN Qn".
-- Nothing here sends anything: the guard only writes to message_outbox. Delivery is out of scope.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. Templates
-- ---------------------------------------------------------------------------
create table if not exists public.message_templates (
  key              text not null check (key ~ '^[a-z][a-z0-9_]{2,40}$'),
  channel          text not null check (channel in ('whatsapp','email')),
  category         text not null check (category in ('transactional','marketing','feedback')),
  consent_purpose  text not null check (consent_purpose in
                     ('service','marketing_whatsapp','marketing_email','feedback_request')),
  needs_deposit_confirmation boolean not null default false,
  allowed_params   text[] not null default '{}',
  active           boolean not null default true,
  primary key (key, channel),
  -- marketing templates must ask for the marketing consent of their own channel
  check (category <> 'marketing' or consent_purpose = 'marketing_' || channel),
  check (category <> 'feedback'  or consent_purpose = 'feedback_request'),
  check (category <> 'transactional' or consent_purpose = 'service'),
  -- D9: no health or free-text parameter can ever be declared on a template
  check (not (allowed_params && array['allergen_code','severity','epipen_carried','health_note',
                                      'guest_request','guest_request_original','notes','note','body','comment']))
);
alter table public.message_templates enable row level security;   -- no policies: service_role only
revoke all on public.message_templates from anon, authenticated;

-- Seed: only the templates named in D7. Wording and provider template ids are OPEN Q6.
insert into public.message_templates (key, channel, category, consent_purpose, needs_deposit_confirmation, allowed_params)
values ('deposit_topup',  'whatsapp','transactional','service', true, array['restaurant_name','amount','currency','pay_link']),
       ('deposit_topup',  'email',   'transactional','service', true, array['restaurant_name','amount','currency','pay_link']),
       ('deposit_refund', 'whatsapp','transactional','service', true, array['restaurant_name','amount','currency']),
       ('deposit_refund', 'email',   'transactional','service', true, array['restaurant_name','amount','currency'])
on conflict (key, channel) do nothing;

-- ---------------------------------------------------------------------------
-- 2. Payment provider confirmations (D7). Written by the payment webhook (service_role).
-- ---------------------------------------------------------------------------
create table if not exists public.deposit_provider_confirmations (
  id            uuid primary key default gen_random_uuid(),
  deposit_id    uuid not null references public.deposits (id) on delete restrict,
  kind          text not null check (kind in ('topup','refund')),
  provider_ref  text not null unique check (length(provider_ref) between 1 and 200),
  confirmed_at  timestamptz not null default now()
);
create or replace trigger deposit_provider_confirmations_append_only before update or delete
  on public.deposit_provider_confirmations for each row execute function app.forbid_change();
-- Append-only tables also carry a TRUNCATE guard (catalogue check H27, 0007a suite).
drop trigger if exists deposit_provider_confirmations_no_truncate on public.deposit_provider_confirmations;
create trigger deposit_provider_confirmations_no_truncate before truncate on public.deposit_provider_confirmations
  for each statement execute function app.forbid_truncate();
alter table public.deposit_provider_confirmations enable row level security;
revoke all on public.deposit_provider_confirmations from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Consent: inbound sources for STOP, and the effective-consent reader
-- ---------------------------------------------------------------------------
alter table public.consents drop constraint if exists consents_source_check;
alter table public.consents add constraint consents_source_check check (source in
  ('guest_app','web','phone','in_person','pos','whatsapp_inbound','email_inbound'));

-- Latest row wins (consents is append-only). No row = no consent (OPEN Q1 for 'service').
create or replace function app.consent_granted(p_guest uuid, p_purpose text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select c.granted from public.consents c
                    where c.guest_id = p_guest and c.purpose = p_purpose
                    order by c.recorded_at desc, c.id desc limit 1), false)
$$;
revoke all on function app.consent_granted(uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Outbox (queued or blocked; never sent from the database)
-- ---------------------------------------------------------------------------
create table if not exists public.message_outbox (
  id              uuid primary key default gen_random_uuid(),
  restaurant_id   uuid not null references public.restaurants (id) on delete cascade,
  guest_id        uuid references public.guests (id) on delete set null,
  reservation_id  uuid references public.reservations (id) on delete cascade,
  deposit_id      uuid references public.deposits (id) on delete restrict,
  template_key    text not null,
  channel         text not null check (channel in ('whatsapp','email')),
  params          jsonb not null default '{}' check (jsonb_typeof(params) = 'object'),
  status          text not null check (status in ('queued','blocked')),
  block_reason    text check (block_reason ~ '^[a-z_]+$'),
  created_at      timestamptz not null default now(),
  check ((status = 'blocked') = (block_reason is not null)),
  foreign key (template_key, channel) references public.message_templates (key, channel)
);
-- The recipient address is resolved at delivery time, not stored here (no contact PII at rest).
alter table public.message_outbox enable row level security;
revoke all on public.message_outbox from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4b. Global send block: every send is blocked until legal sign-off.
-- Only a reviewed migration (table owner) can switch it on; service_role cannot.
-- ---------------------------------------------------------------------------
create table if not exists public.messaging_settings (
  singleton      boolean primary key default true check (singleton),
  sends_enabled  boolean not null default false,
  enabled_reason text
);
insert into public.messaging_settings (singleton) values (true) on conflict do nothing;
alter table public.messaging_settings enable row level security;
revoke all on public.messaging_settings from anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Send guard
-- ---------------------------------------------------------------------------
create or replace function public.queue_guest_message(
  p_reservation uuid, p_template text, p_channel text, p_params jsonb default '{}', p_deposit uuid default null)
returns public.message_outbox
language plpgsql security definer set search_path = '' as $$
declare
  r public.reservations; t public.message_templates; br public.booking_requests;
  g public.guests; v_reason text; v_has_contact boolean; out_row public.message_outbox;
begin
  if p_channel is null or p_channel not in ('whatsapp','email') then
    raise exception 'channel_not_supported' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation;
  if not found then raise exception 'reservation_not_found' using errcode = 'P0002'; end if;
  select * into t from public.message_templates where key = p_template and channel = p_channel;
  if not found then raise exception 'template_not_found' using errcode = 'P0002'; end if;
  if p_params is null or jsonb_typeof(p_params) <> 'object' then
    raise exception 'params_must_be_object' using errcode = '22023';
  end if;
  -- D9 / M-6: only declared parameters, never health data or free text
  if exists (select 1 from jsonb_object_keys(p_params) k where not (k = any (t.allowed_params))) then
    raise exception 'param_not_allowed' using errcode = '22023';
  end if;

  select * into br from public.booking_requests where reservation_id = r.id;
  if r.guest_id is not null then
    select * into g from public.guests where id = r.guest_id;
  end if;

  v_reason := case
    when not coalesce((select sends_enabled from public.messaging_settings), false) then 'legal_signoff_pending'
    when not t.active then 'template_inactive'
    -- D13: an unlinked web request has no marketing/feedback consent (OPEN Q4)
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
      -- consent: a linked guest needs a granted row for the template's purpose (OPEN Q1, Q4)
      when g.id is not null and not app.consent_granted(g.id, t.consent_purpose) then 'no_consent'
      -- unlinked web request, transactional only: allowed on the request's own contact (D13, OPEN Q4)
      else null end;
  end if;

  -- D7: deposit messages only after the provider webhook confirmed the payment (OPEN Q3)
  if v_reason is null and t.needs_deposit_confirmation then
    if p_deposit is null or not exists (select 1 from public.deposits d where d.id = p_deposit and d.reservation_id = r.id) then
      v_reason := 'deposit_mismatch';
    elsif not exists (select 1 from public.deposit_provider_confirmations c
                       where c.deposit_id = p_deposit
                         and c.kind = case p_template when 'deposit_refund' then 'refund' else 'topup' end) then
      v_reason := 'payment_not_confirmed';
    end if;
  end if;

  insert into public.message_outbox (restaurant_id, guest_id, reservation_id, deposit_id, template_key, channel,
                                     params, status, block_reason)
  values (r.restaurant_id, r.guest_id, r.id, p_deposit, p_template, p_channel, p_params,
          case when v_reason is null then 'queued' else 'blocked' end, v_reason)
  returning * into out_row;
  return out_row;
end $$;
revoke all on function public.queue_guest_message(uuid, text, text, jsonb, uuid) from public, anon, authenticated;
grant execute on function public.queue_guest_message(uuid, text, text, jsonb, uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 6. STOP handling (inbound webhook calls this as service_role after verifying the provider signature)
-- ---------------------------------------------------------------------------
create table if not exists public.inbound_stop_events (
  provider_message_id text primary key check (length(provider_message_id) between 1 and 200),
  channel        text not null check (channel in ('whatsapp','email')),
  matched_guests int  not null,
  received_at    timestamptz not null default now()
);
alter table public.inbound_stop_events enable row level security;
revoke all on public.inbound_stop_events from anon, authenticated;

-- Returns the number of guest profiles opted out. Replays of the same provider message do nothing.
create or replace function public.handle_inbound_stop(
  p_channel text, p_sender text, p_body text, p_provider_message_id text)
returns int
language plpgsql security definer set search_path = '' as $$
declare v_count int := 0; v_gid uuid;
begin
  if p_channel is null or p_channel not in ('whatsapp','email') then
    raise exception 'channel_not_supported' using errcode = '22023';
  end if;
  if p_provider_message_id is null or btrim(p_provider_message_id) = '' then
    raise exception 'provider_message_id_required' using errcode = '22023';
  end if;
  if exists (select 1 from public.inbound_stop_events where provider_message_id = p_provider_message_id) then
    return 0;
  end if;
  -- Keyword list is OPEN Q2: only the exact word STOP (any case, surrounding spaces) for now.
  if upper(btrim(coalesce(p_body, ''))) <> 'STOP' then
    return 0;
  end if;
  -- Matching across organisations is OPEN Q5: every profile with this address is opted out.
  for v_gid in
    select g.id from public.guests g
     where g.deleted_at is null
       and ((p_channel = 'whatsapp' and g.phone_e164 = p_sender)
         or (p_channel = 'email' and g.email = p_sender::extensions.citext))
  loop
    -- Withdraws marketing for this channel and feedback requests. Service messages: OPEN Q1.
    insert into public.consents (guest_id, org_id, purpose, granted, source, evidence)
    select v_gid, g.org_id, p.purpose, false, p_channel || '_inbound', 'STOP ' || p_provider_message_id
      from public.guests g, (values ('marketing_' || p_channel), ('feedback_request')) p(purpose)
     where g.id = v_gid;
    v_count := v_count + 1;
  end loop;
  insert into public.inbound_stop_events (provider_message_id, channel, matched_guests)
  values (p_provider_message_id, p_channel, v_count);
  return v_count;
end $$;
revoke all on function public.handle_inbound_stop(text, text, text, text) from public, anon, authenticated;
grant execute on function public.handle_inbound_stop(text, text, text, text) to service_role;

revoke truncate on public.messaging_settings, public.message_templates, public.message_outbox, public.deposit_provider_confirmations,
                   public.inbound_stop_events from service_role;
commit;
