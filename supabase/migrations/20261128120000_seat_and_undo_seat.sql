-- ============================================================================
-- TableVue · Migration 0007n · Server-enforced seating and 60-second seat undo (scan-to-seat)
-- Runs after 0007m. Idempotent.
-- STATUS: READY FOR QA, NOT LIVE. Do not apply to Supabase until QA sign-off and Umair's go-ahead.
-- Decisions (Umair, 28 Nov; Maya's scan-to-seat build):
--   S1 seat_reservation(res, table_ids, idem_key) is the only client path to 'seated'. A raw
--      client UPDATE of status to 'seated' is refused; service_role is exempt (imports).
--   S2 Rules, checked in one transaction: host+ at the booking's restaurant; every table in that
--      restaurant, active (not blocked / out of service) and not occupied (open table_session);
--      booking confirmed/arrived, today's business date; sum(seats_max) >= the party being seated
--      (arrived_count, or the whole party when nothing was counted: ADR D15, method status_default); a SINGLE table must also satisfy seats_min <= party_size (combined tables
--      skip seats_min); no conflicting booking (reservation_tables GiST EXCLUDE is the final guard).
--   S3 undo_seat(res, reason_code): within 60 s (fixed, server clock) of the latest 'seated' event,
--      by the same staff member, or by a manager/owner with a reason code; refused once a course
--      was fired, the check dropped or it was paid. Appends 'seat_voided' (no deletes of events),
--      clears the sessions it opened, removes the table assignments seating added, sets the
--      status back to 'arrived' and refreshes daily_covers for that business date.
-- Arrivals are unchanged: scan = check_in_by_token(count), desk/undo = record_arrival.
-- ============================================================================
begin;

-- ---------------------------------------------------------------------------
-- 1. New event type
-- ---------------------------------------------------------------------------
alter table public.table_session_events drop constraint if exists table_session_events_event_check;
alter table public.table_session_events add constraint table_session_events_event_check check (event in
  ('seated','course_fired','course_served','check_dropped','paid','cleared','moved','seat_voided'));

-- Idempotency for seat requests.
create table if not exists public.seat_request_keys (
  restaurant_id   uuid not null references public.restaurants (id) on delete cascade,
  idempotency_key text not null check (length(idempotency_key) between 8 and 100),
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  request_hash    text not null,
  created_at      timestamptz not null default now(),
  primary key (restaurant_id, idempotency_key)
);
alter table public.seat_request_keys enable row level security;
revoke all on public.seat_request_keys from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. S1: raw client UPDATE to 'seated' is refused
-- ---------------------------------------------------------------------------
create or replace function app.reservations_seat_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status = 'seated' and old.status is distinct from 'seated'
     and coalesce(current_setting('app.seating', true), '') <> 'on' and not app.is_service() then
    raise exception 'use seat_reservation() to seat a booking' using errcode = '42501';
  end if;
  if old.status = 'seated' and new.status = 'arrived'
     and coalesce(current_setting('app.seat_undo', true), '') <> 'on' and not app.is_service() then
    raise exception 'use undo_seat() to undo a seating' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists reservations_seat_guard on public.reservations;
create trigger reservations_seat_guard before update of status on public.reservations
  for each row execute function app.reservations_seat_guard();

-- ---------------------------------------------------------------------------
-- 3. seat_reservation
-- ---------------------------------------------------------------------------
create or replace function public.seat_reservation(p_reservation_id uuid, p_table_ids uuid[], p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_hash text; v_prev public.seat_request_keys; v_n int; v_seats int;
        v_bad int; t public.tables; v_added uuid[] := '{}'; v_sessions uuid[] := '{}'; v_sid uuid;
        v_seating int;
begin
  if p_table_ids is null or cardinality(p_table_ids) = 0 then
    raise exception 'no tables chosen' using errcode = '22023';
  end if;
  select array_agg(distinct x order by x) into p_table_ids from unnest(p_table_ids) x;
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  v_hash := md5(array_to_string(p_table_ids, ','));
  select * into v_prev from public.seat_request_keys
   where restaurant_id = r.restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.reservation_id <> r.id or v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    return jsonb_build_object('result', 'replay', 'status', r.status);
  end if;

  if r.status not in ('confirmed','arrived') then
    raise exception 'booking is not waiting to be seated (status %)', r.status using errcode = '22023';
  end if;
  if app.business_date(r.restaurant_id, r.starts_at) <> app.business_date(r.restaurant_id, now()) then
    raise exception 'booking is not for today' using errcode = '22023';
  end if;
  -- D15: nothing counted = the whole party (the status trigger records it as status_default).
  v_seating := case when r.arrived_count > 0 then r.arrived_count else r.party_size end;

  -- Tables: same restaurant, active, not occupied.
  select count(*) into v_n from public.tables where id = any (p_table_ids) and restaurant_id = r.restaurant_id;
  if v_n <> cardinality(p_table_ids) then
    raise exception 'table not found at this restaurant' using errcode = 'P0002';
  end if;
  perform 1 from public.tables where id = any (p_table_ids) for update;
  select count(*) into v_bad from public.tables where id = any (p_table_ids) and config_status <> 'active';
  if v_bad > 0 then raise exception 'table_blocked' using errcode = '22023'; end if;
  select count(*) into v_bad from public.table_sessions s
   where s.table_id = any (p_table_ids) and s.cleared_at is null;
  if v_bad > 0 then raise exception 'table_occupied' using errcode = '22023'; end if;

  -- Capacity.
  select coalesce(sum(seats_max), 0) into v_seats from public.tables where id = any (p_table_ids);
  if v_seats < v_seating then raise exception 'not_enough_seats' using errcode = '22023'; end if;
  if cardinality(p_table_ids) = 1 then
    select * into t from public.tables where id = p_table_ids[1];
    if t.seats_min > r.party_size then raise exception 'party_below_table_minimum' using errcode = '22023'; end if;
  end if;

  -- Assign tables (the EXCLUDE constraint rejects a conflicting booking). Only the rows seating
  -- creates are removed again by an undo; tables pre-assigned to the booking stay.
  select coalesce(array_agg(x), '{}') into v_added from unnest(p_table_ids) x
   where not exists (select 1 from public.reservation_tables rt where rt.reservation_id = r.id and rt.table_id = x);
  begin
    insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
    select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(v_added) x;
  exception when exclusion_violation then
    raise exception 'table_conflict' using errcode = '22023';
  end;

  -- Sessions and events.
  foreach v_sid in array p_table_ids loop
    insert into public.table_sessions (restaurant_id, table_id, reservation_id, party_size, seated_by)
    values (r.restaurant_id, v_sid, r.id, v_seating, (select auth.uid()))
    returning id into v_sid;
    v_sessions := v_sessions || v_sid;
  end loop;
  insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
  select r.restaurant_id, s.id, r.id, s.table_id, 'seated', (select auth.uid()),
         jsonb_build_object('sessions', to_jsonb(v_sessions), 'added_tables', to_jsonb(v_added))
    from public.table_sessions s where s.id = any (v_sessions);

  perform set_config('app.seating', 'on', true);
  update public.reservations set status = 'seated' where id = r.id;
  perform set_config('app.seating', '', true);

  insert into public.seat_request_keys (restaurant_id, idempotency_key, reservation_id, request_hash)
  values (r.restaurant_id, p_idempotency_key, r.id, v_hash);
  return jsonb_build_object('result', 'seated', 'tables', to_jsonb(p_table_ids), 'sessions', to_jsonb(v_sessions));
end $$;

-- ---------------------------------------------------------------------------
-- 4. undo_seat
-- ---------------------------------------------------------------------------
create or replace function public.undo_seat(p_reservation_id uuid, p_reason_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; e public.table_session_events; v_sessions uuid[]; v_added uuid[];
        v_uid uuid := (select auth.uid()); v_manager boolean;
begin
  if p_reason_code not in ('wrong_table','wrong_party','guest_moved','staff_error') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if r.status <> 'seated' then raise exception 'booking is not seated' using errcode = '22023'; end if;
  select * into e from public.table_session_events
   where reservation_id = r.id and event = 'seated' order by id desc limit 1;
  if e.id is null then raise exception 'no seating to undo' using errcode = '22023'; end if;
  if exists (select 1 from public.table_session_events x
              where x.reservation_id = r.id and x.event = 'seat_voided' and x.id > e.id) then
    raise exception 'seating already undone' using errcode = '22023';
  end if;
  if now() - e.occurred_at > interval '60 seconds' then
    raise exception 'undo window (60 s) has passed' using errcode = '22023';
  end if;
  v_manager := app.has_role(r.restaurant_id, 'manager');
  if e.actor_user_id is distinct from v_uid and not v_manager then
    raise exception 'only the staff member who seated, or a manager, can undo' using errcode = '42501';
  end if;
  if exists (select 1 from public.table_session_events x
              where x.reservation_id = r.id and x.id > e.id
                and x.event in ('course_fired','course_served','check_dropped','paid')) then
    raise exception 'service has started: use move/clear instead' using errcode = '22023';
  end if;

  select array(select jsonb_array_elements_text(e.meta -> 'sessions')::uuid),
         array(select jsonb_array_elements_text(e.meta -> 'added_tables')::uuid)
    into v_sessions, v_added;
  insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
  select r.restaurant_id, s.id, r.id, s.table_id, 'seat_voided', v_uid,
         jsonb_build_object('reason_code', p_reason_code, 'voided_event', e.id,
                            'by_manager', e.actor_user_id is distinct from v_uid)
    from public.table_sessions s where s.id = any (v_sessions);
  update public.table_sessions set cleared_at = now() where id = any (v_sessions) and cleared_at is null;
  delete from public.reservation_tables where reservation_id = r.id and table_id = any (v_added);

  perform set_config('app.seat_undo', 'on', true);
  update public.reservations set status = 'arrived' where id = r.id;
  perform set_config('app.seat_undo', '', true);
  perform public.refresh_daily_covers(r.restaurant_id, app.business_date(r.restaurant_id, r.starts_at));
  return jsonb_build_object('result', 'undone', 'status', 'arrived');
end $$;

-- ---------------------------------------------------------------------------
-- 5. Grants
-- ---------------------------------------------------------------------------
revoke all on function app.reservations_seat_guard() from public, anon, authenticated;
revoke all on function public.seat_reservation(uuid, uuid[], text), public.undo_seat(uuid, text) from public, anon;
grant execute on function public.seat_reservation(uuid, uuid[], text), public.undo_seat(uuid, text) to authenticated;

commit;
