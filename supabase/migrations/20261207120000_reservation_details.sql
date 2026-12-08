-- ============================================================================
-- TableVue · Migration 0007v · Reservation details model, floor layout and floor state
-- Runs after 0007u. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decisions (7 Dec):
--   D1 Floor layout lives in the database (Maya reads it; no copy on the device): tables gain
--      pos_x, pos_y, width, height, rotation, shape, floor_area (managers edit, as for tables).
--   D2 get_floor_state(restaurant): one tile per table with seats, state, current party and the
--      next booking of the business day.
--   D3 reservation_status_history: append-only, one row per status change (trigger).
--   D4 get_reservation_details(res): booking, guest (masked phone, blocked), status history,
--      request, tables, staff note, allergy markers per seat ("has allergy" + highest severity,
--      never text) and, for managers only, the activity log (audit rows, already redacted).
--   D5 Tariq (final): a FLAGGED guest request (it matches the allergy terms, the same rule as the
--      automatic Allergy tag) follows the 30-day health free-text rule (0007l P3): 30 days after
--      the booking ends its text is cleared and a content-free stub remains. Unflagged requests
--      are kept as today. Stub text: 'request removed: health retention'.
--   D6 Resolved (lead): resolve_flagged_request(res, seat) once the host has moved the details into
--      a per-seat entry; stores resolved_by, resolved_at and the seat, no text. Details expose only
--      has-allergy, highest severity and resolved yes/no. Flagged text is never returned by get_reservation_details (allergy
--      text only in the per-seat panel).
-- ============================================================================
begin;

-- D1 layout
alter table public.tables add column if not exists pos_x numeric(7,2);
alter table public.tables add column if not exists pos_y numeric(7,2);
alter table public.tables add column if not exists width numeric(6,2);
alter table public.tables add column if not exists height numeric(6,2);
alter table public.tables add column if not exists rotation smallint not null default 0;
alter table public.tables add column if not exists shape text not null default 'square';
alter table public.tables add column if not exists floor_area text;
alter table public.tables drop constraint if exists tables_layout_check;
alter table public.tables add constraint tables_layout_check check (
  shape in ('round','square','rect') and rotation between 0 and 359
  and (width is null or width > 0) and (height is null or height > 0)
  and (floor_area is null or length(floor_area) between 1 and 40));

-- D5 flag + stub columns
alter table public.reservations add column if not exists guest_request_flagged boolean not null default false;
alter table public.reservations add column if not exists guest_request_purged_at timestamptz;
-- Resolved (lead, 7 Dec): the host moved the details into a per-seat entry and marked it resolved.
alter table public.reservations add column if not exists request_resolved_at timestamptz;
alter table public.reservations add column if not exists request_resolved_by uuid;
alter table public.reservations add column if not exists request_resolved_seat text;
alter table public.reservations drop constraint if exists reservations_resolved_seat_check;
alter table public.reservations add constraint reservations_resolved_seat_check
  check (request_resolved_seat is null or request_resolved_seat ~ '^(Guest|Seat|Child) [0-9]{1,2}$');
-- The seat label is a fixed format (no free text): reviewed for the audit guard (0007g AC01).
create or replace function app.audit_text_allowlist() returns text[]
language sql immutable set search_path = '' as $$
  select array[
    'deposit_policies.currency','deposit_policies.model','deposit_policies.terms_text',
    'deposits.currency','deposits.external_ref','deposits.method','deposits.model','deposits.status',
    'guest_allergens.source','guest_tags.source','reservation_tags.source',
    'invoices.invoice_hash','invoices.invoice_type','invoices.previous_hash','invoices.qr_payload','invoices.zatca_status',
    'reservations.cancelled_by',
    'reservations.confirmation_code','reservations.source','reservations.status','reservations.request_resolved_seat',
    'restaurants.booking_slug','restaurants.cr_number','restaurants.name','restaurants.settings',
    'restaurants.slug','restaurants.timezone','restaurants.vat_number',
    'reviews.source','tags.applies_to','tags.color','tags.name','tags.system_key']
$$;
revoke all on function app.audit_text_allowlist() from public, anon;

create or replace function app.request_is_health(p_org uuid, p_text text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(btrim(p_text), '') <> '' and exists (
    select 1 from public.allergy_terms t
     where t.is_active and (t.org_id is null or t.org_id = p_org) and p_text ~* t.pattern)
$$;

create or replace function app.reservations_flag_request() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- Only the purge (app.erasure) sets the stub marker; only resolve_flagged_request sets the resolution.
  if tg_op = 'UPDATE' then
    if coalesce(current_setting('app.erasure', true), '') <> 'on' then
      new.guest_request_purged_at := old.guest_request_purged_at;
    end if;
    if coalesce(current_setting('app.request_resolve', true), '') <> 'on' then
      new.request_resolved_at := old.request_resolved_at;
      new.request_resolved_by := old.request_resolved_by;
      new.request_resolved_seat := old.request_resolved_seat;
    end if;
  end if;
  if new.guest_request_purged_at is not null then
    -- The stub keeps the flag (and the resolution).
    if tg_op = 'UPDATE' then new.guest_request_flagged := old.guest_request_flagged; end if;
  elsif tg_op = 'INSERT' or new.guest_request is distinct from old.guest_request
        or new.guest_request_flagged is distinct from old.guest_request_flagged then
    new.guest_request_flagged := app.request_is_health(new.org_id, new.guest_request);
    if tg_op = 'UPDATE' and new.guest_request is distinct from old.guest_request then
      -- A changed request must be resolved again.
      new.request_resolved_at := null; new.request_resolved_by := null; new.request_resolved_seat := null;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists reservations_flag_request on public.reservations;
create trigger reservations_flag_request before insert or update on public.reservations
  for each row execute function app.reservations_flag_request();
-- Existing rows.
update public.reservations r set guest_request_flagged = app.request_is_health(r.org_id, r.guest_request)
 where r.guest_request is not null and not r.guest_request_flagged;

create or replace function app.purge_flagged_requests() returns int
language plpgsql security definer set search_path = '' as $$
declare v_n int;
begin
  perform set_config('app.erasure', 'on', true);   -- lets reservations_before clear guest_request_original
  update public.reservations r
     set guest_request = 'request removed: health retention', guest_request_original = null,
         guest_request_purged_at = now()
   where r.guest_request_flagged and r.guest_request_purged_at is null
          and r.ends_at < now() - interval '30 days';
  get diagnostics v_n = row_count;
  perform set_config('app.erasure', 'off', true);
  return v_n;
end $$;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_flagged_requests', '57 3 * * *', 'select app.purge_flagged_requests()')$q$;
  else
    raise notice 'pg_cron not installed: schedule app.purge_flagged_requests daily (deploy checklist)';
  end if;
end $$;

-- Resolve: the host has recorded the details as a per-seat entry (seat panel) and marks the
-- booking-level flagged request resolved. No text is stored or returned.
create or replace function public.resolve_flagged_request(p_reservation_id uuid, p_seat_label text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations;
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if not r.guest_request_flagged then raise exception 'request is not flagged' using errcode = '22023'; end if;
  if not exists (select 1 from public.reservation_health_notes h
                  where h.reservation_id = r.id and h.seat_label = p_seat_label and h.purged_at is null) then
    raise exception 'no per-seat entry for that seat' using errcode = '22023';
  end if;
  perform set_config('app.request_resolve', 'on', true);
  update public.reservations set request_resolved_at = now(), request_resolved_by = (select auth.uid()),
         request_resolved_seat = p_seat_label where id = r.id;
  perform set_config('app.request_resolve', '', true);
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'reservations', r.id::text, 'UPDATE',
          jsonb_build_object('action', 'request_resolved', 'seat', p_seat_label), (select auth.uid()));
  return jsonb_build_object('result', 'resolved', 'seat', p_seat_label);
end $$;

-- D3 status history
create table if not exists public.reservation_status_history (
  id              bigint generated always as identity primary key,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  restaurant_id   uuid not null,
  from_status     text,
  to_status       text not null,
  actor_user_id   uuid,
  at              timestamptz not null default now()
);
create index if not exists rsh_res_idx on public.reservation_status_history (reservation_id, id);
alter table public.reservation_status_history enable row level security;
revoke all on public.reservation_status_history from public, anon, authenticated;
revoke truncate, update, delete on public.reservation_status_history from service_role;
create or replace function app.reservations_status_history() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' or new.status is distinct from old.status then
    insert into public.reservation_status_history (reservation_id, restaurant_id, from_status, to_status, actor_user_id)
    values (new.id, new.restaurant_id, case when tg_op = 'UPDATE' then old.status end, new.status, (select auth.uid()));
  end if;
  return null;
end $$;
drop trigger if exists reservations_status_history on public.reservations;
create trigger reservations_status_history after insert or update of status on public.reservations
  for each row execute function app.reservations_status_history();

-- D2 floor state
create or replace function public.get_floor_state(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_today date;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_today := app.business_date(p_restaurant_id, now());
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'table_id', t.id, 'label', t.label, 'seats_min', t.seats_min, 'seats_max', t.seats_max,
      'shape', t.shape, 'pos_x', t.pos_x, 'pos_y', t.pos_y, 'width', t.width, 'height', t.height,
      'rotation', t.rotation, 'floor_area', t.floor_area,
      'state', case when t.config_status <> 'active' then t.config_status
                    when cur.reservation_id is not null then 'occupied'
                    when t.service_state = 'dirty' then 'dirty'
                    else 'free' end,
      'current', case when cur.reservation_id is null then null else jsonb_build_object(
                   'reservation_id', cur.reservation_id, 'party_size', cur.party_size,
                   'arrived_count', cur.arrived_count, 'seated_at', cur.seated_at) end,
      'next_booking', (select jsonb_build_object('reservation_id', r.id, 'starts_at', r.starts_at,
                                                  'party_size', r.party_size, 'status', r.status)
                         from public.reservation_tables rt join public.reservations r on r.id = rt.reservation_id
                        where rt.table_id = t.id and rt.is_active and r.status in ('booked','confirmed','arrived')
                          and r.starts_at >= now() - interval '30 minutes'
                          and app.business_date(p_restaurant_id, r.starts_at) = v_today
                        order by r.starts_at limit 1))
      order by t.label)
      from public.tables t
      left join lateral (select s.reservation_id, s.seated_at, r.party_size, r.arrived_count
                           from public.table_sessions s join public.reservations r on r.id = s.reservation_id
                          where s.table_id = t.id and s.cleared_at is null order by s.seated_at desc limit 1) cur on true
     where t.restaurant_id = p_restaurant_id), '[]'::jsonb);
end $$;

-- D4 details
create or replace function public.get_reservation_details(p_reservation_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r public.reservations; g public.guests; v_phone text; v_mgr boolean; v_tz text;
begin
  select * into r from public.reservations where id = p_reservation_id;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  v_mgr := app.has_role(r.restaurant_id, 'manager');
  select timezone into v_tz from public.restaurants where id = r.restaurant_id;
  select * into g from public.guests where id = r.guest_id;
  select coalesce(g.phone_e164, br.phone_e164) into v_phone from public.booking_requests br where br.reservation_id = r.id;
  v_phone := coalesce(v_phone, g.phone_e164);
  return jsonb_build_object(
    'booking', jsonb_build_object(
      'id', r.id, 'confirmation_code', r.confirmation_code, 'status', r.status, 'source', r.source,
      'starts_at', r.starts_at, 'ends_at', r.ends_at,
      'local_date', to_char(r.starts_at at time zone v_tz, 'YYYY-MM-DD'),
      'local_time', to_char(r.starts_at at time zone v_tz, 'HH24:MI'),
      'party_size', r.party_size, 'arrived_count', r.arrived_count, 'no_show_count', r.no_show_count,
      'service_period_id', r.service_period_id, 'cancelled_by', r.cancelled_by),
    'guest', case when g.id is null and v_phone is null then null else jsonb_build_object(
      'guest_id', g.id, 'name', coalesce(g.full_name, (select full_name from public.booking_requests where reservation_id = r.id)),
      'phone_masked', app.mask_phone(v_phone),
      'blocked', case when g.id is null then false else app.guest_is_blocked(g.id) end) end,
    'request', jsonb_build_object(
      'flagged', r.guest_request_flagged,
      'purged', r.guest_request_purged_at is not null,
      'resolved', r.request_resolved_at is not null,
      'resolved_seat', r.request_resolved_seat,
      'resolved_at', r.request_resolved_at,
      -- flagged text is never returned; after the purge the content-free stub is.
      'text', case when r.guest_request_purged_at is not null then r.guest_request
                   when r.guest_request_flagged then null else r.guest_request end),
    'tables', coalesce((select jsonb_agg(jsonb_build_object('table_id', t.id, 'label', t.label) order by t.label)
                          from public.reservation_tables rt join public.tables t on t.id = rt.table_id
                         where rt.reservation_id = r.id and rt.is_active), '[]'::jsonb),
    'status_history', coalesce((select jsonb_agg(jsonb_build_object('from', h.from_status, 'to', h.to_status,
                                                                     'actor', h.actor_user_id, 'at', h.at) order by h.id)
                                  from public.reservation_status_history h where h.reservation_id = r.id), '[]'::jsonb),
    'staff_note', (select n.body from public.reservation_staff_notes n where n.reservation_id = r.id),
    'allergy_markers', coalesce((select jsonb_agg(jsonb_build_object('seat', m.seat_label, 'has_allergy', true,
                                                                      'highest_severity', m.sev) order by m.seat_label)
                                   from (select h.seat_label,
                                                (array['mild','moderate','severe','anaphylaxis'])[max(array_position(
                                                   array['mild','moderate','severe','anaphylaxis'], h.severity))] as sev
                                           from public.reservation_health_notes h
                                          where h.reservation_id = r.id and h.purged_at is null
                                          group by h.seat_label) m), '[]'::jsonb),
    'activity', case when not v_mgr then null else coalesce((
                  select jsonb_agg(jsonb_build_object('at', a.occurred_at, 'table', a.table_name, 'action', a.action,
                                                      'actor', a.actor_user_id, 'changes', a.changes) order by a.id)
                    from public.audit_log a
                   where a.restaurant_id = r.restaurant_id
                     and (a.row_key = r.id::text or a.changes ->> 'reservation_id' = r.id::text)), '[]'::jsonb) end);
end $$;

revoke all on function app.request_is_health(uuid, text), app.reservations_flag_request(), app.purge_flagged_requests(),
  app.reservations_status_history() from public, anon, authenticated;
grant execute on function app.purge_flagged_requests() to service_role;
revoke all on function public.get_floor_state(uuid), public.get_reservation_details(uuid),
  public.resolve_flagged_request(uuid, text) from public, anon;
grant execute on function public.get_floor_state(uuid), public.get_reservation_details(uuid),
  public.resolve_flagged_request(uuid, text) to authenticated;

commit;
