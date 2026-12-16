\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ao: bookings outside every service period: count (default) / exclude (+ exceptions) / block.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug,timezone) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','Asia/Riyadh');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','Dinner','18:00','23:00',50);
create temp table d as select (current_date + 3) as v;
grant select on d to authenticated;
create or replace function pg_temp.at(hhmm text) returns timestamptz language sql as $$
  select ((select v from d)::timestamp + hhmm::time) at time zone 'Asia/Riyadh' $$;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
-- One booking in Dinner (19:00, 4 covers) and one outside every period (15:00, 2 covers, an import).
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,pg_temp.at('19:00'),'confirmed','phone'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',2,pg_temp.at('15:00'),'confirmed','portal');
select pg_temp.chk('CO01 the 15:00 booking has no service period',
  (select (service_period_id is null)::text from reservations where id='60000000-0000-0000-0000-000000000002'), 'true');
-- (a) default: count under a "no period" row.
select public.refresh_daily_covers('20000000-0000-0000-0000-00000000000a', (select v from d)) \g /dev/null
select pg_temp.chk('CO02 default (setting absent) = count: Dinner 4, no-period 2',
  (select string_agg(coalesce(sp.name,'no period') || ' ' || dc.booked_covers, ', ' order by sp.name nulls last)
     from daily_covers dc left join service_periods sp on sp.id = dc.service_period_id
    where dc.business_date = (select v from d)), 'Dinner 4, no period 2');
select pg_temp.chk('CO03 refresh is repeatable (no duplicate no-period row)',
  (select public.refresh_daily_covers('20000000-0000-0000-0000-00000000000a', (select v from d)))::text
  || '/' || (select count(*) from daily_covers where business_date = (select v from d))::text, '2/2');
-- (b) exclude: not counted, but listed.
update restaurants set settings = settings || '{"covers_outside_service":"exclude"}';
select public.refresh_daily_covers('20000000-0000-0000-0000-00000000000a', (select v from d)) \g /dev/null
select pg_temp.chk('CO04 exclude: only Dinner is counted',
  (select string_agg(coalesce(sp.name,'no period') || ' ' || dc.booked_covers, ', ')
     from daily_covers dc left join service_periods sp on sp.id = dc.service_period_id
    where dc.business_date = (select v from d)), 'Dinner 4');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('CO05 exclude: the manager sees the booking in the exceptions list (not counted)',
  (select string_agg(local_time || '/' || party_size || '/' || source || '/' || counted::text, ',')
     from public.get_covers_exceptions('20000000-0000-0000-0000-00000000000a', (select v from d))), '15:00/2/portal/false');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.get_covers_exceptions('20000000-0000-0000-0000-00000000000a', current_date); raise notice 'CO06 FAIL';
exception when sqlstate 'P0002' then raise notice 'CO06 PASS hosts cannot read the exceptions list'; end $$;
reset role;
-- (c) block: refused at create and when moved outside.
update restaurants set settings = settings || '{"covers_outside_service":"block"}';
do $$ begin
  insert into reservations (restaurant_id,party_size,starts_at,status,source)
  values ('20000000-0000-0000-0000-00000000000a',2,pg_temp.at('14:00'),'confirmed','portal');
  raise notice 'CO07 FAIL';
exception when sqlstate '22023' then raise notice 'CO07 PASS block: a booking outside every period is refused, imports included'; end $$;
do $$ begin
  update reservations set starts_at = pg_temp.at('16:00'), ends_at = pg_temp.at('17:30') where id = '60000000-0000-0000-0000-000000000001';
  raise notice 'CO08 FAIL';
exception when sqlstate '22023' then raise notice 'CO08 PASS block: moving a booking outside every period is refused'; end $$;
insert into reservations (id,restaurant_id,party_size,starts_at,status,source)
values ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',2,pg_temp.at('20:00'),'confirmed','phone');
select pg_temp.chk('CO09 block: a booking inside a period is still accepted',
  (select (service_period_id is not null)::text from reservations where id='60000000-0000-0000-0000-000000000003'), 'true');
update reservations set party_size = 3 where id='60000000-0000-0000-0000-000000000002';
select pg_temp.chk('CO10 block: existing outside bookings are not touched by unrelated edits',
  (select party_size::text from reservations where id='60000000-0000-0000-0000-000000000002'), '3');
update restaurants set settings = settings - 'covers_outside_service';
update reservations set starts_at = pg_temp.at('21:00'), ends_at = pg_temp.at('22:30') where id = '60000000-0000-0000-0000-000000000002';
select pg_temp.chk('CO12 moving a booking recomputes its period (15:00 none -> 21:00 Dinner)',
  (select coalesce(sp.name,'none') from reservations r left join service_periods sp on sp.id = r.service_period_id
    where r.id='60000000-0000-0000-0000-000000000002'), 'Dinner');
update reservations set starts_at = pg_temp.at('16:00'), ends_at = pg_temp.at('17:30') where id = '60000000-0000-0000-0000-000000000002';
select pg_temp.chk('CO13 ... and back out of every period (21:00 Dinner -> 16:00 none, not a stale Dinner)',
  (select coalesce(sp.name,'none') from reservations r left join service_periods sp on sp.id = r.service_period_id
    where r.id='60000000-0000-0000-0000-000000000002'), 'none');
do $$ begin update restaurants set settings = settings || '{"covers_outside_service":"maybe"}'; raise notice 'CO11 FAIL';
exception when check_violation then raise notice 'CO11 PASS only count / exclude / block are accepted'; end $$;
