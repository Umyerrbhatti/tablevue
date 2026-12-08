-- ============================================================================
-- TableVue · Migration 0007x · Idempotency key validated up front (Rami, move gate, Low item a)
-- Runs after 0007w. Idempotent. READY FOR QA, NOT LIVE.
-- move_reservation_tables checked the key length (8-100) only through the floor_request_keys
-- constraint at the very end: a short key did all the work, then failed with a raw constraint
-- error (rolled back). It is now refused first with 'invalid_idempotency_key' (22023).
-- Item b (order-sensitive v_old = p_table_ids) needs no change: p_table_ids is normalised with
-- array_agg(distinct x order by x) before the comparison, and v_old is sorted the same way.
-- ============================================================================
begin;
create or replace function public.move_reservation_tables(
  p_reservation uuid, p_table_ids uuid[], p_idempotency_key text, p_reason_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.reservations; v_old uuid[]; v_sid uuid; v_t uuid; v_hash text; v_prev public.floor_request_keys;
        v_result jsonb;
begin
  if p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'invalid_idempotency_key' using errcode = '22023';
  end if;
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

commit;
