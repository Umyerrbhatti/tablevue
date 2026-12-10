-- ============================================================================
-- TableVue · Migration 0007w · Staff create-reservation RPC (cover cap, manager override, back-dating)
-- Runs after 0007v. Idempotent. READY FOR QA, NOT LIVE.
-- Lead decisions (7 Dec):
--   C1 create_staff_reservation(...) is the staff path for a new booking (phone, walk-in, concierge).
--      Host+ at the restaurant. Status 'confirmed'. Optional guest (same org) and optional tables.
--   C2 Cover cap: covers booked within +-15 min of the start (the same pacing rule as
--      get_availability and online requests) + this party must fit the service period's
--      covers_cap_per_30. A start outside every active service period counts as over the cap.
--   C3 Override: only a manager can exceed the cap (or book outside service), and only with a
--      reason code. The override is stored in reservation_overrides (who, when, reason, the
--      numbers at the time) and written to the audit log. Reason codes, not free text, so no
--      personal data can land in the override record.
--   C4 Back-dating: a start up to 2 hours in the past is allowed (walk-ins entered late);
--      earlier is refused. Recorded as backdated in the audit row.
--   C5 Tables (optional): same restaurant, active, joined when more than one, enough seats;
--      occupied only matters when the stay overlaps now; the GiST EXCLUDE is the final guard.
--   C6 Idempotency: the same key replays the first result; a different request -> TV409.
-- ============================================================================
begin;

create table if not exists public.reservation_overrides (
  id              bigint generated always as identity primary key,
  reservation_id  uuid not null references public.reservations (id) on delete cascade,
  restaurant_id   uuid not null,
  kind            text not null check (kind in ('over_cover_cap','outside_service')),
  reason_code     text not null check (reason_code in
                    ('vip_guest','private_event','kitchen_agreed','large_party_agreed','service_recovery')),
  approved_by     uuid not null,
  covers_booked   int,
  covers_cap      int,
  at              timestamptz not null default now()
);
create index if not exists reservation_overrides_res_idx on public.reservation_overrides (reservation_id);
alter table public.reservation_overrides enable row level security;
revoke all on public.reservation_overrides from public, anon, authenticated;
revoke truncate, update, delete on public.reservation_overrides from service_role;
grant select on public.reservation_overrides to authenticated;
drop policy if exists reservation_overrides_select on public.reservation_overrides;
create policy reservation_overrides_select on public.reservation_overrides for select to authenticated
  using (app.has_role(restaurant_id, 'manager'));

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
  v_hash := md5(concat_ws('|', p_starts_at::text, p_party_size, p_guest_id, p_source, md5(coalesce(p_guest_request, '')),
                          array_to_string(p_table_ids, ','), p_override_reason));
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

revoke all on function public.create_staff_reservation(uuid, timestamptz, int, text, uuid, text, text, uuid[], text) from public, anon;
grant execute on function public.create_staff_reservation(uuid, timestamptz, int, text, uuid, text, text, uuid[], text) to authenticated;

commit;
