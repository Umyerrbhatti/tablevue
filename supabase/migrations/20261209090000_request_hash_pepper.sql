-- ============================================================================
-- TableVue · Migration 0007ad · Request hashes peppered; request keys purged after 7 days (Tariq L-f)
-- Runs after 0007ac. Idempotent. READY FOR QA, NOT LIVE.
-- L-f (Low, before go-live): floor_request_keys.request_hash was an unsalted md5 of the request
-- (create_staff_reservation included an md5 of the guest request text, which a dictionary could
-- reverse). Both create_staff_reservation and move_reservation_tables now use app.hash_key
-- (HMAC-SHA256 with the vault pepper, as booking requests do). The key is also bound to the
-- restaurant/reservation inside the hash.
-- Keys older than 7 days are purged daily (app.purge_floor_request_keys, cron
-- tv_purge_floor_request_keys); a replay after that is treated as a new request.
-- Existing rows hold md5 hashes: they are deleted here (nothing is live; a replay of an old key
-- would otherwise get TV409).
-- seat_request_keys (0007n) hashes only table ids (no personal data) and is unchanged.
-- ============================================================================
begin;

delete from public.floor_request_keys where request_hash ~ '^[0-9a-f]{32}$';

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
  v_hash := app.hash_key('move|' || r.id || '|' || coalesce(array_to_string(p_table_ids, ','), '') || '|' || p_reason_code);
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

create or replace function public.create_staff_reservation(
  p_restaurant_id     uuid,
  p_starts_at         timestamptz,
  p_party_size        int,
  p_idempotency_key   text,
  p_guest_id          uuid default null,
  p_source            text default 'phone',
  p_guest_request     text default null,
  p_table_ids         uuid[] default null,
  p_override_reason   text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare rest public.restaurants; sp public.service_periods; r public.reservations; v_prev public.floor_request_keys;
        v_hash text; v_local timestamp; v_booked int := 0; v_cap int; v_kind text; v_mgr boolean;
        v_stay interval; v_hold interval; v_result jsonb; v_n int;
begin
  if not app.has_role(p_restaurant_id, 'host') then raise exception 'not_found' using errcode = 'P0002'; end if;
  if p_party_size is null or p_party_size not between 1 and 50 then
    raise exception 'party_size must be 1-50' using errcode = '22023';
  end if;
  if p_starts_at is null then raise exception 'starts_at required' using errcode = '22023'; end if;
  if p_idempotency_key is null or length(p_idempotency_key) not between 8 and 100 then
    raise exception 'invalid_idempotency_key' using errcode = '22023';
  end if;
  if p_override_reason is not null and p_override_reason not in
     ('vip_guest','private_event','kitchen_agreed','large_party_agreed','service_recovery') then
    raise exception 'invalid_reason_code' using errcode = '22023';
  end if;
  select * into strict rest from public.restaurants where id = p_restaurant_id;
  if p_table_ids is not null then
    select coalesce(array_agg(distinct x order by x), '{}') into p_table_ids from unnest(p_table_ids) x;
  end if;

  -- C6 idempotency
  v_hash := app.hash_key(concat_ws('|', 'create', p_restaurant_id, p_starts_at::text, p_party_size, p_guest_id, p_source,
                                   coalesce(p_guest_request, ''), array_to_string(p_table_ids, ','), p_override_reason));
  select * into v_prev from public.floor_request_keys
   where restaurant_id = p_restaurant_id and idempotency_key = p_idempotency_key;
  if v_prev.reservation_id is not null then
    if v_prev.rpc <> 'create_staff_reservation' or v_prev.request_hash <> v_hash then
      raise exception 'idempotency_conflict' using errcode = 'TV409';
    end if;
    return v_prev.result || jsonb_build_object('result', 'replay');
  end if;

  -- C4 back-dating
  if p_starts_at < now() - interval '2 hours' then
    raise exception 'backdate_limit: a booking can start at most 2 hours in the past' using errcode = '22023';
  end if;
  if p_guest_id is not null and not exists (select 1 from public.guests g where g.id = p_guest_id and g.org_id = rest.org_id) then
    raise exception 'guest not found' using errcode = 'P0002';
  end if;

  -- C2 cover cap
  v_local := p_starts_at at time zone rest.timezone;
  select s.* into sp from public.service_periods s
   where s.restaurant_id = p_restaurant_id and s.active
     and extract(dow from v_local)::smallint = any (s.weekdays)
     and case when s.last_seating >= s.first_seating
              then v_local::time between s.first_seating and s.last_seating
              else v_local::time >= s.first_seating or v_local::time <= s.last_seating end
   order by s.sort_order, s.first_seating limit 1;
  v_hold := make_interval(mins => coalesce((rest.settings -> 'online_booking' ->> 'pending_hold_minutes')::int, 20));
  select coalesce(sum(x.party_size), 0)::int into v_booked from public.reservations x
   where x.restaurant_id = p_restaurant_id
     and (x.status in ('booked','confirmed','arrived','seated')
          or (x.status = 'pending' and x.created_at > now() - v_hold))
     and x.starts_at >= p_starts_at - interval '15 minutes' and x.starts_at < p_starts_at + interval '15 minutes';
  if sp.id is null then
    v_kind := 'outside_service';
  else
    v_cap := sp.covers_cap_per_30;
    if v_booked + p_party_size > v_cap then v_kind := 'over_cover_cap'; end if;
  end if;

  -- C3 override
  if v_kind is not null then
    v_mgr := app.has_role(p_restaurant_id, 'manager');
    if not v_mgr then
      raise exception '%: a manager override is needed', v_kind using errcode = '22023',
        hint = format('covers_booked=%s covers_cap=%s', v_booked, coalesce(v_cap::text, 'none'));
    end if;
    if p_override_reason is null then
      raise exception '%: an override needs a reason code', v_kind using errcode = '22023';
    end if;
  elsif p_override_reason is not null then
    raise exception 'no override is needed for this booking' using errcode = '22023';
  end if;

  insert into public.reservations (restaurant_id, guest_id, party_size, starts_at, status, source, guest_request, service_period_id)
  values (p_restaurant_id, p_guest_id, p_party_size, p_starts_at, 'confirmed', coalesce(p_source, 'phone'),
          nullif(btrim(p_guest_request), ''), sp.id)
  returning * into r;

  -- C5 tables
  if p_table_ids is not null and cardinality(p_table_ids) > 0 then
    select count(*) into v_n from public.tables where id = any (p_table_ids) and restaurant_id = p_restaurant_id;
    if v_n <> cardinality(p_table_ids) then raise exception 'table not found at this restaurant' using errcode = 'P0002'; end if;
    if exists (select 1 from public.tables where id = any (p_table_ids) and config_status <> 'active') then
      raise exception 'table_blocked' using errcode = '22023';
    end if;
    if r.starts_at < now() and r.ends_at > now() and exists (select 1 from public.table_sessions s
         where s.table_id = any (p_table_ids) and s.cleared_at is null) then
      raise exception 'table_occupied' using errcode = '22023';
    end if;
    if cardinality(p_table_ids) > 1 and not app.tables_joined(p_restaurant_id, p_table_ids) then
      raise exception 'tables_not_joined' using errcode = '22023';
    end if;
    if (select coalesce(sum(seats_max), 0) from public.tables where id = any (p_table_ids)) < p_party_size then
      raise exception 'not_enough_seats' using errcode = '22023';
    end if;
    begin
      insert into public.reservation_tables (reservation_id, table_id, restaurant_id, during)
      select r.id, x, r.restaurant_id, tstzrange(r.starts_at, r.ends_at, '[)') from unnest(p_table_ids) x;
    exception when exclusion_violation then raise exception 'table_conflict' using errcode = '22023';
    end;
  end if;

  if v_kind is not null then
    insert into public.reservation_overrides (reservation_id, restaurant_id, kind, reason_code, approved_by, covers_booked, covers_cap)
    values (r.id, r.restaurant_id, v_kind, p_override_reason, (select auth.uid()), v_booked, v_cap);
  end if;
  insert into public.audit_log (org_id, restaurant_id, table_name, row_key, action, changes, actor_user_id)
  values (r.org_id, r.restaurant_id, 'reservations', r.id::text, 'INSERT',
          jsonb_build_object('action', 'staff_create', 'party_size', r.party_size, 'source', r.source,
                             'backdated', r.starts_at < now(), 'override', v_kind, 'reason_code', p_override_reason,
                             'covers_booked', v_booked, 'covers_cap', v_cap), (select auth.uid()));

  v_result := jsonb_build_object('result', 'created', 'reservation_id', r.id, 'confirmation_code', r.confirmation_code,
                                 'starts_at', r.starts_at, 'ends_at', r.ends_at, 'service_period_id', sp.id,
                                 'covers_booked', v_booked, 'covers_cap', v_cap, 'override', v_kind,
                                 'tables', coalesce(to_jsonb(p_table_ids), '[]'::jsonb));
  insert into public.floor_request_keys (restaurant_id, idempotency_key, rpc, reservation_id, request_hash, result)
  values (r.restaurant_id, p_idempotency_key, 'create_staff_reservation', r.id, v_hash, v_result);
  return v_result;
end $$;

create or replace function app.purge_floor_request_keys() returns int
language sql security definer set search_path = '' as $$
  with d as (delete from public.floor_request_keys where created_at < now() - interval '7 days' returning 1)
  select count(*)::int from d
$$;
revoke all on function app.purge_floor_request_keys() from public, anon, authenticated;
grant execute on function app.purge_floor_request_keys() to service_role;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $q$select cron.schedule('tv_purge_floor_request_keys', '41 3 * * *', 'select app.purge_floor_request_keys()')$q$;
  else
    raise notice 'pg_cron not installed: schedule app.purge_floor_request_keys daily (deploy checklist)';
  end if;
end $$;

commit;
