-- ============================================================================
-- TableVue · Migration 0007q · Walk-in waitlist (waitlist_entries), RPC-only writes, 24 h phone purge
-- RENUMBERED 16 Dec (was 20261130100000): applied after the MVP stack so version order matches intent.
-- Runs after 0007o. Idempotent. READY FOR QA, NOT LIVE. Tariq reviews before go-live.
-- Tariq's minimum bar:
--   W1 No client write path except RPCs: clients get SELECT only (host+ at the restaurant).
--   W2 The phone number is kept 24 h only: app.purge_waitlist_phones() clears it, scheduled by
--      pg_cron (tv_purge_waitlist_phones); without pg_cron a deploy-checklist notice is raised.
--   W3 The audit log records only present/len for the phone and the party name (sensitive keys).
-- Flow: add_to_waitlist -> (notify_waitlist_entry) -> seat_waitlist_entry (creates a confirmed
-- walk_in booking, records the arrivals, seats it through seat_reservation, 0007n) or
-- close_waitlist_entry (left / cancelled).
-- Open (not decided here): whether the party NAME should also be cleared after 24 h.
-- ============================================================================
begin;

create table if not exists public.waitlist_entries (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null,
  restaurant_id      uuid not null,
  party_name         text not null check (length(btrim(party_name)) between 1 and 60),
  party_size         int  not null check (party_size between 1 and 30),
  phone_e164         text check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  quoted_wait_min    int  check (quoted_wait_min between 0 and 600),
  status             text not null default 'waiting'
                     check (status in ('waiting','notified','seated','left','cancelled')),
  reservation_id     uuid,
  created_by         uuid,
  created_at         timestamptz not null default now(),
  notified_at        timestamptz,
  closed_at          timestamptz,
  phone_purged_at    timestamptz,
  foreign key (org_id, restaurant_id)         references public.restaurants (org_id, id) on delete cascade,
  foreign key (restaurant_id, reservation_id) references public.reservations (restaurant_id, id) on delete set null (reservation_id),
  constraint waitlist_rest_id_uq unique (restaurant_id, id),
  check ((status in ('seated','left','cancelled')) = (closed_at is not null)),
  check (status <> 'seated' or reservation_id is not null)
);
create index if not exists waitlist_open_idx on public.waitlist_entries (restaurant_id, created_at)
  where status in ('waiting','notified');
create index if not exists waitlist_phone_purge_idx on public.waitlist_entries (created_at)
  where phone_e164 is not null;

-- table_sessions.waitlist_entry_id existed without a constraint (0002); link it now.
alter table public.table_sessions drop constraint if exists table_sessions_waitlist_fk;
alter table public.table_sessions add constraint table_sessions_waitlist_fk
  foreign key (restaurant_id, waitlist_entry_id) references public.waitlist_entries (restaurant_id, id)
  on delete set null (waitlist_entry_id);

-- W1: read-only for clients.
alter table public.waitlist_entries enable row level security;
revoke all on public.waitlist_entries from public, anon, authenticated;
grant select on public.waitlist_entries to authenticated;
drop policy if exists waitlist_select on public.waitlist_entries;
create policy waitlist_select on public.waitlist_entries for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop trigger if exists waitlist_no_truncate on public.waitlist_entries;
create trigger waitlist_no_truncate before truncate on public.waitlist_entries
  for each statement execute function app.forbid_truncate();

-- W3: phone and party name are audited as present/len only.
create or replace function app.audit_sensitive_keys() returns text[]
language sql immutable set search_path = '' as $$
  select array['guest_request','guest_request_original','body','comment','notes','note',
               'allergen_code','severity','epipen_carried','evidence','reason','waived_reason',
               'phone_e164','party_name']
$$;
create or replace function app.audit_text_allowlist() returns text[]
language sql immutable set search_path = '' as $$
  select array[
    'deposit_policies.currency','deposit_policies.model','deposit_policies.terms_text',
    'deposits.currency','deposits.external_ref','deposits.method','deposits.model','deposits.status',
    'guest_allergens.source','guest_tags.source','reservation_tags.source',
    'invoices.invoice_hash','invoices.invoice_type','invoices.previous_hash','invoices.qr_payload','invoices.zatca_status',
    'reservations.cancelled_by',
    'reservations.confirmation_code','reservations.source','reservations.status',
    'restaurants.booking_slug','restaurants.cr_number','restaurants.name','restaurants.settings',
    'restaurants.slug','restaurants.timezone','restaurants.vat_number',
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key',
    'waitlist_entries.status']
$$;
revoke all on function app.audit_text_allowlist() from public, anon;
drop trigger if exists waitlist_audit on public.waitlist_entries;
create trigger waitlist_audit after insert or update on public.waitlist_entries
  for each row execute function app.audit_row('status','party_size','phone_e164','party_name','reservation_id');

-- ---------------------------------------------------------------------------
-- RPCs (host+ at the restaurant)
-- ---------------------------------------------------------------------------
create or replace function public.add_to_waitlist(
  p_restaurant_id uuid, p_party_name text, p_party_size int, p_phone text default null, p_quoted_wait_min int default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_phone text; v_id uuid;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'no access to restaurant' using errcode = '42501';
  end if;
  select org_id into strict v_org from public.restaurants where id = p_restaurant_id;
  v_phone := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g'), '');
  insert into public.waitlist_entries (org_id, restaurant_id, party_name, party_size, phone_e164, quoted_wait_min, created_by)
  values (v_org, p_restaurant_id, btrim(p_party_name), p_party_size, v_phone, p_quoted_wait_min, (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.notify_waitlist_entry(p_entry_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.waitlist_entries;
begin
  select * into w from public.waitlist_entries where id = p_entry_id for update;
  if w.id is null or not app.has_role(w.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if w.status <> 'waiting' then raise exception 'entry is %', w.status using errcode = '22023'; end if;
  update public.waitlist_entries set status = 'notified', notified_at = now() where id = w.id;
  -- Sending the SMS/WhatsApp is out of scope here (messaging consent work, 0008).
  return jsonb_build_object('result', 'notified', 'has_phone', w.phone_e164 is not null);
end $$;

create or replace function public.close_waitlist_entry(p_entry_id uuid, p_outcome text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.waitlist_entries;
begin
  if p_outcome not in ('left','cancelled') then raise exception 'invalid outcome' using errcode = '22023'; end if;
  select * into w from public.waitlist_entries where id = p_entry_id for update;
  if w.id is null or not app.has_role(w.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if w.status not in ('waiting','notified') then raise exception 'entry is %', w.status using errcode = '22023'; end if;
  update public.waitlist_entries set status = p_outcome, closed_at = now() where id = w.id;
  return jsonb_build_object('result', p_outcome);
end $$;

-- Seat a waiting party: confirmed walk_in booking -> arrivals -> seat_reservation (all rules of 0007n).
create or replace function public.seat_waitlist_entry(p_entry_id uuid, p_table_ids uuid[], p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare w public.waitlist_entries; v_res uuid; v_seat jsonb;
begin
  select * into w from public.waitlist_entries where id = p_entry_id for update;
  if w.id is null or not app.has_role(w.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if w.status not in ('waiting','notified') then raise exception 'entry is %', w.status using errcode = '22023'; end if;
  insert into public.reservations (restaurant_id, party_size, starts_at, status, source)
  values (w.restaurant_id, w.party_size, now(), 'confirmed', 'walk_in')
  returning id into v_res;
  perform public.record_arrival(v_res, w.party_size, 'wl-arrive-' || w.id::text);
  v_seat := public.seat_reservation(v_res, p_table_ids, p_idempotency_key);
  update public.table_sessions set waitlist_entry_id = w.id
   where reservation_id = v_res and cleared_at is null;
  update public.waitlist_entries set status = 'seated', closed_at = now(), reservation_id = v_res where id = w.id;
  return jsonb_build_object('result', 'seated', 'reservation_id', v_res, 'seat', v_seat);
end $$;

-- ---------------------------------------------------------------------------
-- W2: phone kept 24 h only
-- ---------------------------------------------------------------------------
create or replace function app.purge_waitlist_phones() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  update public.waitlist_entries set phone_e164 = null, phone_purged_at = now()
   where phone_e164 is not null and created_at < now() - interval '24 hours';
  get diagnostics v_n = row_count;
  return v_n;
end $$;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_waitlist_phones', '7 * * * *', 'select app.purge_waitlist_phones()')$q$;
  else
    raise notice 'pg_cron not installed: schedule app.purge_waitlist_phones hourly (deploy checklist)';
  end if;
end $$;

revoke all on function app.purge_waitlist_phones() from public, anon, authenticated;
grant execute on function app.purge_waitlist_phones() to service_role;
revoke all on function public.add_to_waitlist(uuid, text, int, text, int), public.notify_waitlist_entry(uuid),
  public.close_waitlist_entry(uuid, text), public.seat_waitlist_entry(uuid, uuid[], text) from public, anon;
grant execute on function public.add_to_waitlist(uuid, text, int, text, int), public.notify_waitlist_entry(uuid),
  public.close_waitlist_entry(uuid, text), public.seat_waitlist_entry(uuid, uuid[], text) to authenticated;

commit;
