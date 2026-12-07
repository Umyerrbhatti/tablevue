-- ============================================================================
-- TableVue · Migration 0007t · Floor operations through RPCs only (Rami gate, lead 7 Dec)
-- Runs after 0007s. Idempotent. READY FOR QA, NOT LIVE.
--   F1 Staff lose raw INSERT/UPDATE/DELETE on reservation_tables and table_sessions; table
--      assignment, seating, moves and combines go through RPCs that write audit rows.
--   F2 assign_reservation_tables(res, tables): set/replace the tables of a booking not yet seated.
--   F3 move_reservation_tables(res, tables, idempotency_key, reason_code): move a seated party;
--      vacated tables are marked dirty (mark_table_ready resets them).
--   F4 combine_tables(res, add_tables): join more tables to a seated party.
--   F5 seat_reservation refuses more than one table unless they are connected in the join map.
-- Common rules: tables in the booking's restaurant, active, not occupied by another party's open
-- session, more than one table connected in public.table_joins, enough seats for the party, and
-- no overlapping booking (the reservation_tables GiST EXCLUDE is the final guard).
-- ============================================================================
begin;

-- Are these tables one connected group in the join map?
create or replace function app.tables_joined(p_restaurant_id uuid, p_ids uuid[]) returns boolean
language sql stable security definer set search_path = '' as $$
  with recursive adj as (
    select table_a x, table_b y from public.table_joins where restaurant_id = p_restaurant_id
    union all select table_b, table_a from public.table_joins where restaurant_id = p_restaurant_id
  ), reach (id) as (
    select p_ids[1]
    union
    select a.y from reach r join adj a on a.x = r.id where a.y = any (p_ids)
  )
  select (select count(*) from reach) = (select count(distinct x) from unnest(p_ids) x)
$$;

-- Shared checks. p_party = covers to seat; p_res = the booking (its own rows/sessions do not conflict).
create or replace function app.check_tables_for(p_res public.reservations, p_ids uuid[], p_party int) returns void
language plpgsql stable security definer set search_path = '' as $$
declare v_n int;
begin
  if p_ids is null or cardinality(p_ids) = 0 then raise exception 'no tables chosen' using errcode = '22023'; end if;
  select count(*) into v_n from public.tables where id = any (p_ids) and restaurant_id = p_res.restaurant_id;
  if v_n <> (select count(distinct x) from unnest(p_ids) x) then
    raise exception 'table not found at this restaurant' using errcode = 'P0002';
  end if;
  if exists (select 1 from public.tables where id = any (p_ids) and config_status <> 'active') then
    raise exception 'table_blocked' using errcode = '22023';
  end if;
  if exists (select 1 from public.table_sessions s where s.table_id = any (p_ids) and s.cleared_at is null
              and s.reservation_id is distinct from p_res.id) then
    raise exception 'table_occupied' using errcode = '22023';
  end if;
  if cardinality(p_ids) > 1 and not app.tables_joined(p_res.restaurant_id, p_ids) then
    raise exception 'tables_not_joined' using errcode = '22023';
  end if;
  if (select coalesce(sum(seats_max), 0) from public.tables where id = any (p_ids)) < p_party then
    raise exception 'not_enough_seats' using errcode = '22023';
  end if;
end $$;

create or replace function app.floor_audit(p_res public.reservations, p_action text, p_changes jsonb) returns void
language sql security definer set search_path = '' as $$
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (p_res.org_id, p_res.restaurant_id, 'reservation_tables', p_res.id::text, 'UPDATE',
          jsonb_build_object('action', p_action) || p_changes, (select auth.uid()))
$$;

-- F2
create or replace function public.assign_reservation_tables(p_reservation_id uuid, p_table_ids uuid[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_old uuid[];
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if r.status not in ('pending','booked','confirmed','arrived') then
    raise exception 'use move_reservation_tables for a seated party (status %)', r.status using errcode = '22023';
  end if;
  select array_agg(distinct x order by x) into p_table_ids from unnest(p_table_ids) x;
  perform app.check_tables_for(r, p_table_ids, r.party_size);
  select coalesce(array_agg(table_id order by table_id), '{}') into v_old from public.reservation_tables where reservation_id = r.id;
  delete from public.reservation_tables where reservation_id = r.id and not (table_id = any (p_table_ids));
  begin
    insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
    select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(p_table_ids) x
    on conflict (reservation_id, table_id) do nothing;
  exception when exclusion_violation then raise exception 'table_conflict' using errcode = '22023';
  end;
  perform app.floor_audit(r, 'assign', jsonb_build_object('from', to_jsonb(v_old), 'to', to_jsonb(p_table_ids)));
  return jsonb_build_object('result', 'assigned', 'tables', to_jsonb(p_table_ids));
end $$;

-- F3 (lead, 7 Dec): one move RPC, Maya's signature. Retires move_table / move_seated_party.
-- Refusal order: seated only -> blocked or occupied (and tables not joined) -> not_enough_seats
-- -> table_conflict; an idempotent replay returns the first result. Vacated tables are marked
-- dirty (tables.service_state) and every change appends a table_session_event.
alter table public.tables add column if not exists service_state text not null default 'ready';
alter table public.tables drop constraint if exists tables_service_state_check;
alter table public.tables add constraint tables_service_state_check check (service_state in ('ready','dirty'));

create table if not exists public.floor_request_keys (
  restaurant_id   uuid not null references public.restaurants (id) on delete cascade,
  idempotency_key text not null check (length(idempotency_key) between 8 and 100),
  rpc             text not null,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  request_hash    text not null,
  result          jsonb not null,
  created_at      timestamptz not null default now(),
  primary key (restaurant_id, idempotency_key)
);
alter table public.floor_request_keys enable row level security;
revoke all on public.floor_request_keys from public, anon, authenticated;

drop function if exists public.move_seated_party(uuid, uuid[], text);
create or replace function public.move_reservation_tables(
  p_reservation uuid, p_table_ids uuid[], p_idempotency_key text, p_reason_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_old uuid[]; v_sid uuid; v_t uuid; v_hash text; v_prev public.floor_request_keys;
        v_result jsonb;
begin
  if p_reason_code not in ('guest_request','table_issue','combine_party','staff_error','service_flow') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into r from public.reservations where id = p_reservation for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  select array_agg(distinct x order by x) into p_table_ids from unnest(p_table_ids) x;
  v_hash := md5(coalesce(array_to_string(p_table_ids, ','), '') || '|' || p_reason_code);
  select * into v_prev from public.floor_request_keys
   where restaurant_id = r.restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.rpc <> 'move_reservation_tables' or v_prev.reservation_id <> r.id or v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    return v_prev.result || jsonb_build_object('result', 'replay');
  end if;
  -- 1 seated only
  if r.status <> 'seated' then raise exception 'not_seated' using errcode = '22023'; end if;
  -- 2-4 blocked/occupied/joined, seats (app.check_tables_for raises in that order)
  perform app.check_tables_for(r, p_table_ids, greatest(r.arrived_count, 1));
  select coalesce(array_agg(table_id order by table_id), '{}') into v_old
    from public.table_sessions where reservation_id = r.id and cleared_at is null;
  if v_old = p_table_ids then raise exception 'party is already at these tables' using errcode = '22023'; end if;
  -- 5 table_conflict (EXCLUDE) before anything is changed
  delete from public.reservation_tables where reservation_id = r.id and not (table_id = any (p_table_ids));
  begin
    insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
    select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(p_table_ids) x
    on conflict (reservation_id, table_id) do update set is_active = true;
  exception when exclusion_violation then raise exception 'table_conflict' using errcode = '22023';
  end;
  -- Leave the old tables (dirty), open the new ones.
  insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
  select r.restaurant_id, s.id, r.id, s.table_id, 'moved', (select auth.uid()),
         jsonb_build_object('reason_code', p_reason_code, 'direction', 'out', 'to', to_jsonb(p_table_ids))
    from public.table_sessions s where s.reservation_id = r.id and s.cleared_at is null and not (s.table_id = any (p_table_ids));
  update public.tables set service_state = 'dirty'
   where id in (select table_id from public.table_sessions
                 where reservation_id = r.id and cleared_at is null and not (table_id = any (p_table_ids)));
  update public.table_sessions set cleared_at = now()
   where reservation_id = r.id and cleared_at is null and not (table_id = any (p_table_ids));
  foreach v_t in array p_table_ids loop
    if not exists (select 1 from public.table_sessions where reservation_id = r.id and table_id = v_t and cleared_at is null) then
      insert into public.table_sessions (restaurant_id, table_id, reservation_id, party_size, seated_by)
      values (r.restaurant_id, v_t, r.id, greatest(r.arrived_count, 1), (select auth.uid())) returning id into v_sid;
      insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
      values (r.restaurant_id, v_sid, r.id, v_t, 'moved', (select auth.uid()),
              jsonb_build_object('reason_code', p_reason_code, 'direction', 'in', 'from', to_jsonb(v_old)));
    end if;
  end loop;
  perform app.floor_audit(r, 'move', jsonb_build_object('from', to_jsonb(v_old), 'to', to_jsonb(p_table_ids), 'reason_code', p_reason_code));
  v_result := jsonb_build_object('result', 'moved', 'from', to_jsonb(v_old), 'to', to_jsonb(p_table_ids));
  insert into public.floor_request_keys (restaurant_id, idempotency_key, rpc, reservation_id, request_hash, result)
  values (r.restaurant_id, p_idempotency_key, 'move_reservation_tables', r.id, v_hash, v_result);
  return v_result;
end $$;

-- A dirty table is reset by staff once it is laid again.
create or replace function public.mark_table_ready(p_table_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.tables;
begin
  select * into t from public.tables where id = p_table_id for update;
  if t.id is null or not app.has_role(t.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  update public.tables set service_state = 'ready' where id = t.id;
  return jsonb_build_object('result', 'ready');
end $$;

-- F4
create or replace function public.combine_tables(p_reservation_id uuid, p_add_table_ids uuid[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_cur uuid[]; v_all uuid[]; v_sid uuid; v_t uuid;
begin
  select * into r from public.reservations where id = p_reservation_id for update;
  if r.id is null or not app.has_role(r.restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if r.status <> 'seated' then raise exception 'party is not seated' using errcode = '22023'; end if;
  select coalesce(array_agg(table_id), '{}') into v_cur from public.table_sessions where reservation_id = r.id and cleared_at is null;
  select array_agg(distinct x order by x) into p_add_table_ids from unnest(p_add_table_ids) x where not (x = any (v_cur));
  if p_add_table_ids is null then raise exception 'no new tables to add' using errcode = '22023'; end if;
  v_all := v_cur || p_add_table_ids;
  perform app.check_tables_for(r, v_all, greatest(r.arrived_count, 1));
  begin
    insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
    select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(p_add_table_ids) x
    on conflict (reservation_id, table_id) do update set is_active = true;
  exception when exclusion_violation then raise exception 'table_conflict' using errcode = '22023';
  end;
  foreach v_t in array p_add_table_ids loop
    insert into public.table_sessions (restaurant_id, table_id, reservation_id, party_size, seated_by)
    values (r.restaurant_id, v_t, r.id, greatest(r.arrived_count, 1), (select auth.uid())) returning id into v_sid;
    insert into public.table_session_events (restaurant_id, table_session_id, reservation_id, table_id, event, actor_user_id, meta)
    values (r.restaurant_id, v_sid, r.id, v_t, 'moved', (select auth.uid()), jsonb_build_object('combined_with', to_jsonb(v_cur)));
  end loop;
  perform app.floor_audit(r, 'combine', jsonb_build_object('from', to_jsonb(v_cur), 'added', to_jsonb(p_add_table_ids)));
  return jsonb_build_object('result', 'combined', 'tables', to_jsonb(v_all));
end $$;

-- F5: seat_reservation with the join check (body otherwise as 0007n).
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

  -- 0007t: more than one table must be connected in the restaurant's join map.
  if cardinality(p_table_ids) > 1 and not app.tables_joined(r.restaurant_id, p_table_ids) then
    raise exception 'tables_not_joined' using errcode = '22023';
  end if;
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


-- F1: no raw DML for staff.
revoke insert, update, delete on public.reservation_tables, public.table_sessions from authenticated, anon;

revoke all on function app.tables_joined(uuid, uuid[]), app.check_tables_for(public.reservations, uuid[], int),
  app.floor_audit(public.reservations, text, jsonb) from public, anon, authenticated;
revoke all on function public.assign_reservation_tables(uuid, uuid[]), public.move_reservation_tables(uuid, uuid[], text, text), public.mark_table_ready(uuid),
  public.combine_tables(uuid, uuid[]) from public, anon;
grant execute on function public.assign_reservation_tables(uuid, uuid[]), public.move_reservation_tables(uuid, uuid[], text, text), public.mark_table_ready(uuid),
  public.combine_tables(uuid, uuid[]) to authenticated;

commit;
