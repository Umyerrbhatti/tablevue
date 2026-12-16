-- ============================================================================
-- TableVue · Migration 0007ao · Bookings outside every service period: per-restaurant rule
-- Runs after 0007an. Idempotent. READY FOR QA, NOT LIVE.
-- Umair (16 Dec, from Rami's Low item): refresh_daily_covers dropped bookings with no service period
-- (outside every period, e.g. service_role imports or manager "outside_service" overrides), so
-- they silently vanished from covers. The restaurant team now chooses, per restaurant:
--   settings.covers_outside_service =
--     'count'   (DEFAULT, when absent) counted in daily_covers under a "no period" row
--               (service_period_id null);
--     'exclude' not counted (the old behaviour), but listed by get_covers_exceptions();
--     'block'   a booking that falls outside every period is refused when created or moved
--               (22023 'outside_service_period'), for every writer incl. the manager override in
--               create_staff_reservation and service_role imports.
--   get_covers_exceptions(restaurant, business_date) lists those bookings in every mode
--   (manager+, no guest name or contact): the review list for 'exclude', a check for the others.
-- daily_covers: service_period_id becomes nullable; the key becomes
-- UNIQUE NULLS NOT DISTINCT (restaurant_id, service_period_id, business_date).
-- Bug fixed on the way (found by CO08): reservations_assign_period only filled an EMPTY period, so a
-- booking moved to another time kept its old period (e.g. moved from 19:00 to 16:00 still "Dinner"),
-- landing in the wrong covers bucket. A time change now recomputes the period unless the same
-- UPDATE sets service_period_id explicitly.
-- ============================================================================
begin;

-- Setting
alter table public.restaurants drop constraint if exists restaurants_covers_outside_service_ok;
alter table public.restaurants add constraint restaurants_covers_outside_service_ok check (
  settings -> 'covers_outside_service' is null
  or settings ->> 'covers_outside_service' in ('count','exclude','block'));
create or replace function app.covers_outside_service_mode(p_restaurant uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select settings ->> 'covers_outside_service' from public.restaurants where id = p_restaurant), 'count')
$$;
revoke all on function app.covers_outside_service_mode(uuid) from public, anon, authenticated;

-- daily_covers: allow the "no period" row
alter table public.daily_covers drop constraint if exists daily_covers_pkey;
alter table public.daily_covers alter column service_period_id drop not null;
alter table public.daily_covers drop constraint if exists daily_covers_uq;
alter table public.daily_covers add constraint daily_covers_uq
  unique nulls not distinct (restaurant_id, service_period_id, business_date);

-- 'count' / 'exclude'
create or replace function public.refresh_daily_covers(p_restaurant_id uuid, p_business_date date)
returns int language plpgsql security definer set search_path = '' as $$
declare v_tz text; v_cut int; v_rows int; v_mode text;
begin
  select timezone, (settings ->> 'business_day_cutoff_hour')::int into strict v_tz, v_cut
    from public.restaurants where id = p_restaurant_id;
  v_mode := app.covers_outside_service_mode(p_restaurant_id);
  delete from public.daily_covers where restaurant_id = p_restaurant_id and business_date = p_business_date;
  insert into public.daily_covers (restaurant_id, service_period_id, business_date, reservations, booked_covers,
                                   seated_covers, completed_covers, no_shows, no_show_covers, cancellations, refreshed_at)
  select r.restaurant_id, r.service_period_id, p_business_date,
         count(*) filter (where r.status not in ('cancelled','no_show')),
         coalesce(sum(r.party_size) filter (where r.status not in ('cancelled','no_show')), 0),
         coalesce(sum(r.arrived_count) filter (where r.status = 'seated'), 0),
         coalesce(sum(r.arrived_count) filter (where r.status = 'completed'), 0),
         count(*) filter (where r.status = 'no_show'),
         coalesce(sum(r.no_show_count) filter (where r.status in ('completed','no_show')), 0),
         count(*) filter (where r.status = 'cancelled'),
         now()
    from public.reservations r
   where r.restaurant_id = p_restaurant_id
     and (r.service_period_id is not null or v_mode = 'count')
     and r.starts_at >= (p_business_date::timestamp - interval '1 day') at time zone v_tz
     and r.starts_at <  (p_business_date::timestamp + interval '2 days') at time zone v_tz
     and app.business_date_at(r.starts_at, v_tz, v_cut) = p_business_date
   group by r.restaurant_id, r.service_period_id;
  get diagnostics v_rows = row_count;
  return v_rows;
end $$;

create or replace function public.get_covers_exceptions(p_restaurant_id uuid, p_business_date date)
returns table (reservation_id uuid, confirmation_code text, local_time text, party_size int, status text,
               source text, counted boolean)
language plpgsql stable security definer set search_path = '' as $$
declare v_tz text; v_cut int; v_mode text;
begin
  if not app.has_role(p_restaurant_id, 'manager') then raise exception 'not_found' using errcode = 'P0002'; end if;
  select timezone, (settings ->> 'business_day_cutoff_hour')::int into strict v_tz, v_cut
    from public.restaurants where id = p_restaurant_id;
  v_mode := app.covers_outside_service_mode(p_restaurant_id);
  return query
  select r.id, r.confirmation_code, to_char(r.starts_at at time zone v_tz, 'HH24:MI'), r.party_size, r.status,
         r.source, v_mode = 'count'
    from public.reservations r
   where r.restaurant_id = p_restaurant_id and r.service_period_id is null
     and r.starts_at >= (p_business_date::timestamp - interval '1 day') at time zone v_tz
     and r.starts_at <  (p_business_date::timestamp + interval '2 days') at time zone v_tz
     and app.business_date_at(r.starts_at, v_tz, v_cut) = p_business_date
   order by r.starts_at;
end $$;
revoke all on function public.get_covers_exceptions(uuid, date) from public, anon;
grant execute on function public.get_covers_exceptions(uuid, date) to authenticated;

-- Recompute the period when the time changes (see header).
create or replace function app.reservations_assign_period() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_local timestamp; v_bdate date;
begin
  if tg_op = 'UPDATE' and new.starts_at is distinct from old.starts_at
     and new.service_period_id is not distinct from old.service_period_id then
    new.service_period_id := null;
  end if;
  if new.service_period_id is not null then return new; end if;
  select new.starts_at at time zone r.timezone,
         app.business_date_at(new.starts_at, r.timezone, (r.settings ->> 'business_day_cutoff_hour')::int)
    into v_local, v_bdate
    from public.restaurants r where r.id = new.restaurant_id;
  -- Weekday of the business date, so a 00:30 cover on Saturday belongs to Friday's dinner.
  select sp.id into new.service_period_id
    from public.service_periods sp
   where sp.restaurant_id = new.restaurant_id and sp.active
     and extract(dow from v_bdate)::smallint = any (sp.weekdays)
     and case when sp.first_seating <= sp.last_seating
              then v_local::time between sp.first_seating and sp.last_seating
              else v_local::time >= sp.first_seating or v_local::time <= sp.last_seating end
   order by sp.sort_order limit 1;
  return new;
end $$;

-- 'block': runs after reservations_assign_period (trigger names sort: assign_period < outside_service_block).
create or replace function app.reservations_outside_service_block() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.service_period_id is null and new.status not in ('cancelled','no_show','completed')
     and (tg_op = 'INSERT' or new.starts_at is distinct from old.starts_at)
     and app.covers_outside_service_mode(new.restaurant_id) = 'block' then
    raise exception 'outside_service_period: this restaurant does not take bookings outside its service periods'
      using errcode = '22023';
  end if;
  return new;
end $$;
revoke all on function app.reservations_outside_service_block() from public, anon, authenticated;
drop trigger if exists reservations_outside_service_block on public.reservations;
create trigger reservations_outside_service_block before insert or update of starts_at, service_period_id on public.reservations
  for each row execute function app.reservations_outside_service_block();

commit;
