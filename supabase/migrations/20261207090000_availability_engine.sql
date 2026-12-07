-- ============================================================================
-- TableVue · Migration 0007s · Availability engine for create-reservation (staff)
-- Runs after 0007o. Idempotent. READY FOR QA, NOT LIVE.
-- public.get_availability(restaurant, date, party_size, service_period default all) returns, for
-- every seating slot of the date's active service periods:
--   * pacing: covers already booked within +-15 min of the slot vs covers_cap_per_30 (same rule
--     as app.booking_slots for online requests; held pending web requests count);
--   * free single tables for the party for the whole stay [slot, slot + duration), where
--     duration = the default a booking of that size gets (<=2: 75, <=4: 90, else 120 min,
--     as in app.reservations_before), a table is free when it is active, seats_min <= party
--     <= seats_max, has no overlapping active reservation_tables row (the same rule the GiST
--     EXCLUDE enforces at seating), and, for a slot starting within that duration from now,
--     no open table_session;
--   * available = pacing ok AND at least one free table.
-- Staff only (host+ at the restaurant); the online lead-time rule does not apply here.
-- Combinations (MVP, lead decision 7 Dec): when no single free table fits the party, the
-- engine offers combinations of 2-4 free tables that are connected in the restaurant's
-- join map (public.table_joins: pairs of tables that can be pushed together), with combined
-- seats_max >= party, the same stay rule and no overlap. seats_min is not applied to a
-- combination (decision 28 Nov, 0007n). Up to 3 options, fewest tables then fewest spare seats.
-- Not in this version: per-table turn times, and holding a slot while the host fills the form.
-- ============================================================================
begin;

-- Join map: which tables can be combined (undirected pair, stored once with table_a < table_b).
create table if not exists public.table_joins (
  restaurant_id uuid not null,
  table_a       uuid not null,
  table_b       uuid not null,
  created_by    uuid default auth.uid(),
  created_at    timestamptz not null default now(),
  primary key (restaurant_id, table_a, table_b),
  check (table_a < table_b),
  foreign key (restaurant_id, table_a) references public.tables (restaurant_id, id) on delete cascade,
  foreign key (restaurant_id, table_b) references public.tables (restaurant_id, id) on delete cascade
);
alter table public.table_joins enable row level security;
revoke all on public.table_joins from public, anon, authenticated;
grant select, insert, delete on public.table_joins to authenticated;
drop policy if exists table_joins_select on public.table_joins;
create policy table_joins_select on public.table_joins for select to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('host')));
drop policy if exists table_joins_write on public.table_joins;
create policy table_joins_write on public.table_joins for insert to authenticated
  with check (restaurant_id in (select app.accessible_restaurant_ids('manager')));
drop policy if exists table_joins_delete on public.table_joins;
create policy table_joins_delete on public.table_joins for delete to authenticated
  using (restaurant_id in (select app.accessible_restaurant_ids('manager')));

create or replace function app.default_stay_minutes(p_party int) returns int
language sql immutable set search_path = '' as $$
  select case when p_party <= 2 then 75 when p_party <= 4 then 90 else 120 end
$$;

drop function if exists public.get_availability(uuid, date, int, uuid);
create or replace function public.get_availability(
  p_restaurant_id uuid, p_date date, p_party_size int, p_service_period_id uuid default null)
returns table (starts_at timestamptz, local_time text, service_period_id uuid, service_name text,
               covers_booked int, covers_cap int, pacing_ok boolean,
               free_table_ids uuid[], free_table_labels text[], combinations jsonb, available boolean)
language plpgsql stable security definer set search_path = '' as $$
declare rest public.restaurants; sp record; m int; v_end int; v_ts timestamptz; v_stay interval;
        v_hold interval;
begin
  if not app.has_role(p_restaurant_id, 'host') then
    raise exception 'not_found' using errcode = 'P0002';
  end if;
  if p_party_size is null or p_party_size not between 1 and 50 then
    raise exception 'party_size must be 1-50' using errcode = '22023';
  end if;
  select * into strict rest from public.restaurants where id = p_restaurant_id;
  v_stay := make_interval(mins => app.default_stay_minutes(p_party_size));
  v_hold := make_interval(mins => coalesce((rest.settings -> 'online_booking' ->> 'pending_hold_minutes')::int, 20));

  for sp in select * from public.service_periods s
             where s.restaurant_id = p_restaurant_id and s.active
               and (p_service_period_id is null or s.id = p_service_period_id)
               and extract(dow from p_date)::smallint = any (s.weekdays)
             order by s.sort_order, s.first_seating loop
    m := (extract(epoch from sp.first_seating) / 60)::int;
    v_end := (extract(epoch from sp.last_seating) / 60)::int + case when sp.last_seating < sp.first_seating then 1440 else 0 end;
    while m <= v_end loop
      v_ts := (p_date::timestamp + make_interval(mins => m)) at time zone rest.timezone;
      if v_ts >= now() - interval '15 minutes' then
        starts_at := v_ts;
        local_time := to_char(p_date::timestamp + make_interval(mins => m), 'HH24:MI');
        service_period_id := sp.id;
        service_name := sp.name;
        covers_cap := sp.covers_cap_per_30;
        select coalesce(sum(x.party_size), 0)::int into covers_booked from public.reservations x
         where x.restaurant_id = p_restaurant_id
           and (x.status in ('booked','confirmed','arrived','seated')
                or (x.status = 'pending' and x.created_at > now() - v_hold))
           and x.starts_at >= v_ts - interval '15 minutes' and x.starts_at < v_ts + interval '15 minutes';
        pacing_ok := covers_booked + p_party_size <= sp.covers_cap_per_30;
        select coalesce(array_agg(t.id order by t.seats_max, t.label), '{}'),
               coalesce(array_agg(t.label order by t.seats_max, t.label), '{}')
          into free_table_ids, free_table_labels
          from public.tables t
         where t.restaurant_id = p_restaurant_id and t.config_status = 'active'
           and t.seats_min <= p_party_size and t.seats_max >= p_party_size
           and not exists (select 1 from public.reservation_tables rt
                            where rt.table_id = t.id and rt.is_active
                              and rt.during && tstzrange(v_ts, v_ts + v_stay, '[)'))
           and not (v_ts < now() + v_stay
                    and exists (select 1 from public.table_sessions s where s.table_id = t.id and s.cleared_at is null));
        -- Combinations only when no single free table fits.
        combinations := '[]'::jsonb;
        if cardinality(free_table_ids) = 0 then
          with recursive free as (
            select t.id, t.label, t.seats_max from public.tables t
             where t.restaurant_id = p_restaurant_id and t.config_status = 'active'
               and not exists (select 1 from public.reservation_tables rt
                                where rt.table_id = t.id and rt.is_active
                                  and rt.during && tstzrange(v_ts, v_ts + v_stay, '[)'))
               and not (v_ts < now() + v_stay
                        and exists (select 1 from public.table_sessions s where s.table_id = t.id and s.cleared_at is null))
          ), adj as (
            select j.table_a as x, j.table_b as y from public.table_joins j where j.restaurant_id = p_restaurant_id
            union all
            select j.table_b, j.table_a from public.table_joins j where j.restaurant_id = p_restaurant_id
          ), grow (ids, seats) as (
            select array[f.id], f.seats_max from free f
            union
            select (select array_agg(e order by e) from unnest(g.ids || f.id) e), g.seats + f.seats_max
              from grow g
              join adj a on a.x = any (g.ids)
              join free f on f.id = a.y
             where not (f.id = any (g.ids)) and cardinality(g.ids) < 4
          ), opts as (
            select distinct ids, seats from grow
             where cardinality(ids) >= 2 and seats >= p_party_size
          )
          select coalesce(jsonb_agg(jsonb_build_object(
                   'table_ids', to_jsonb(o.ids),
                   'labels', (select to_jsonb(array_agg(t.label order by t.label)) from public.tables t where t.id = any (o.ids)),
                   'seats', o.seats) order by cardinality(o.ids), o.seats, o.ids), '[]'::jsonb)
            into combinations
            from (select * from opts order by cardinality(ids), seats, ids limit 3) o;
        end if;
        available := pacing_ok and (cardinality(free_table_ids) > 0 or jsonb_array_length(combinations) > 0);
        return next;
      end if;
      m := m + sp.slot_minutes;
    end loop;
  end loop;
end $$;

revoke all on function app.default_stay_minutes(int) from public, anon, authenticated;

revoke all on function public.get_availability(uuid, date, int, uuid) from public, anon;
grant execute on function public.get_availability(uuid, date, int, uuid) to authenticated;

commit;
