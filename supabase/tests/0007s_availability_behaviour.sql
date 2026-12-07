\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007s: availability engine for create-reservation.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug,timezone) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed','Asia/Riyadh'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo','Asia/Riyadh');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host');
insert into service_periods (id,restaurant_id,name,first_seating,last_seating,slot_minutes,covers_cap_per_30) values
 ('80000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','Dinner','18:00','20:00',30,10);
insert into tables (id,restaurant_id,label,seats_min,seats_max,config_status) values
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',1,2,'active'),
 ('40000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','T4',2,4,'active'),
 ('40000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','T6',4,6,'active'),
 ('40000000-0000-0000-0000-000000000008','20000000-0000-0000-0000-00000000000a','T8',1,8,'blocked');
-- Test day: 3 days ahead (Riyadh). A party of 4 holds T4 at 19:00 (stay 90 min -> 20:30).
create temp table d as select ((now() at time zone 'Asia/Riyadh')::date + 3) as day;
grant select on d to authenticated;
insert into reservations (id,restaurant_id,party_size,starts_at,status)
select '60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a',4,
       (day + time '19:00') at time zone 'Asia/Riyadh','confirmed' from d;
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000004');
create or replace function pg_temp.av(p_party int, p_time text, p_sp uuid default null) returns text language sql as $$
  select coalesce((select array_to_string(free_table_labels, ',') || '|' || covers_booked || '|' || pacing_ok || '|' || available
                     from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), p_party, p_sp)
                    where local_time = p_time), 'no-slot') $$;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV01 one row per seating slot of the service (18:00-20:00 every 30 min)',
  (select string_agg(local_time, ',' order by starts_at) from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), 2)),
  '18:00,18:30,19:00,19:30,20:00');
select pg_temp.chk('AV02 party 2 at 20:00: T4 still held by the 19:00 booking until 20:30; T6 (min 4) excluded', pg_temp.av(2,'20:00'), 'T2|0|true|true');
select pg_temp.chk('AV03 party 2 at 18:00: T4 busy because the 75-min stay overlaps the 19:00 booking', pg_temp.av(2,'18:00'), 'T2|0|true|true');
select pg_temp.chk('AV04 party 2 at 19:00: T4 held, pacing counts the 4 covers', pg_temp.av(2,'19:00'), 'T2|4|true|true');
select pg_temp.chk('AV05 party 6 at 19:00: only T6 fits; 4+6 = cap 10 still ok', pg_temp.av(6,'19:00'), 'T6|4|true|true');
select pg_temp.chk('AV06 party 7, no join map yet: no single table fits -> not available', pg_temp.av(7,'18:00'), '|0|true|false');
select pg_temp.chk('AV07 blocked table T8 is never offered',
  (select count(*)::text from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), 3)
    where '40000000-0000-0000-0000-000000000008' = any (free_table_ids)), '0');
reset role;
-- Pacing: another 5 covers at 19:00 without a table.
insert into reservations (id,restaurant_id,party_size,starts_at,status)
select '60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',5,(day + time '19:10') at time zone 'Asia/Riyadh','booked' from d;
-- A cancelled booking holds nothing.
insert into reservations (id,restaurant_id,party_size,starts_at,status)
select '60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a',2,(day + time '18:00') at time zone 'Asia/Riyadh','confirmed' from d;
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000002');
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000003';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV08 pacing: 9 covers within +-15 min, party 2 exceeds cap 10 -> not available', pg_temp.av(2,'19:00'), 'T2|9|false|false');
select pg_temp.chk('AV09 a cancelled booking frees its table and covers', pg_temp.av(2,'18:00'), 'T2|0|true|true');
select pg_temp.chk('AV10 service filter: unknown service id returns no slots',
  (select count(*)::text from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), 2, gen_random_uuid())), '0');
select pg_temp.chk('AV11 service filter: the Dinner id returns its 5 slots',
  (select count(*)::text from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), 2, '80000000-0000-0000-0000-000000000001')), '5');
reset role;
update service_periods set weekdays = array[((extract(dow from (select day from d))::int + 1) % 7)::smallint];
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV12 a service not running that weekday yields no slots',
  (select count(*)::text from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), 2)), '0');
select pg_temp.chk('AV13 a past date yields no slots',
  (select count(*)::text from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d) - 30, 2)), '0');
do $$ begin perform public.get_availability('20000000-0000-0000-0000-00000000000a', current_date, 0); raise notice 'AV14 FAIL';
exception when sqlstate '22023' then raise notice 'AV14 PASS party size must be 1-50'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform public.get_availability('20000000-0000-0000-0000-00000000000a', current_date, 2); raise notice 'AV15 FAIL';
exception when sqlstate 'P0002' then raise notice 'AV15 PASS host of another restaurant gets not_found'; end $$;
reset role;
set role anon;
do $$ begin perform public.get_availability('20000000-0000-0000-0000-00000000000a', current_date, 2); raise notice 'AV16 FAIL';
exception when insufficient_privilege then raise notice 'AV16 PASS anon cannot call it'; end $$;
reset role;
-- A restaurant day without bookings offers every fitting table.
reset role;
update service_periods set weekdays = '{0,1,2,3,4,5,6}';
delete from reservation_tables; update reservations set status='cancelled' where status <> 'cancelled';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV17 empty evening: party 2 gets T2 and T4 (smallest first)', pg_temp.av(2,'19:00'), 'T2,T4|0|true|true');
reset role;

update service_periods set covers_cap_per_30 = 40;   -- combination tests are about tables, not pacing
-- Combinations (MVP). Join map: T2-T4, T4-T6, T6-T8 (T8 is blocked). T2 and T6 are not joinable.
insert into table_joins (restaurant_id,table_a,table_b) values
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000004'),
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000006'),
 ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000006','40000000-0000-0000-0000-000000000008');
create or replace function pg_temp.combo(p_party int, p_time text) returns text language sql as $$
  select coalesce((select coalesce((select string_agg(x->>'labels', ' ' order by ord) from jsonb_array_elements(combinations) with ordinality e(x, ord)), '')
                          || '|' || available
                     from public.get_availability('20000000-0000-0000-0000-00000000000a', (select day from d), p_party)
                    where local_time = p_time), 'no-slot') $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV18 party 8: T4+T6 offered (10 seats); a blocked table is never joined', pg_temp.combo(8,'19:00'), '["T4", "T6"] ["T2", "T4", "T6"]|true');
select pg_temp.chk('AV19 party 11: needs three connected tables T2+T4+T6', pg_temp.combo(11,'19:00'), '["T2", "T4", "T6"]|true');
select pg_temp.chk('AV20 party 13: more than every joinable set seats -> no option', pg_temp.combo(13,'19:00'), '|false');
select pg_temp.chk('AV21 party 2: a fitting single table means no combination is offered', pg_temp.combo(2,'19:00'), '|true');
do $$ begin insert into table_joins (restaurant_id,table_a,table_b) values
  ('20000000-0000-0000-0000-00000000000a','40000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000006'); raise notice 'AV22 FAIL';
exception when insufficient_privilege then raise notice 'AV22 PASS a host cannot edit the join map (managers only)'; end $$;
reset role;
-- T4 held again at 19:00: the only joins left are T6-T8 (blocked) -> party 8 has no option.
insert into reservations (id,restaurant_id,party_size,starts_at,status)
select '60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',3,(day + time '19:00') at time zone 'Asia/Riyadh','confirmed' from d;
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000004');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('AV23 a busy middle table breaks the chain: T2 and T6 are not joinable -> no option', pg_temp.combo(8,'19:00'), '|false');
reset role;
