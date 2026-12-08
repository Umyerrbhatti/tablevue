\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007w: create_staff_reservation (cover cap, manager override with reason, back-dating up to 2 h).
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo'),('10000000-0000-0000-0000-000000000002','Other','other');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Layla Haddad','+966500004321','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000002','Elsewhere','+966500001111',null);
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:59',10);
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',4),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','T3',4);
create temp table t0 as select date_trunc('hour', now()) + interval '3 hours' v;   -- a slot later today or tomorrow
grant select on t0 to authenticated;
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.mk(k text, party int, rsn text default null, at timestamptz default null, tbl uuid[] default null) returns jsonb language sql as $$
  select public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', coalesce(at, (select v from t0)), party, k,
           null, 'phone', null, tbl, rsn) $$;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('CS01 host creates a confirmed booking under the cap', (select (j->>'result') || '/' || (j->>'covers_cap')
  from pg_temp.mk('cs-key-00001', 6) j), 'created/10');
select pg_temp.chk('CS02 status confirmed, staff creator recorded, service period set',
  (select status || '/' || (created_by is not null) || '/' || (service_period_id is not null) from reservations where party_size = 6), 'confirmed/true/true');
select pg_temp.chk('CS03 idempotent replay returns the first booking', (select (j->>'result') || '/' || ((j->>'reservation_id') = (select id::text from reservations where party_size=6))::text
  from pg_temp.mk('cs-key-00001', 6) j), 'replay/true');
do $$ begin perform pg_temp.mk('cs-key-00001', 5); raise notice 'CS04 FAIL';
exception when sqlstate 'TV409' then raise notice 'CS04 PASS same key, different request -> TV409'; end $$;
do $$ begin perform pg_temp.mk('cs-key-00002', 5); raise notice 'CS05 FAIL';
exception when sqlstate '22023' then raise notice 'CS05 PASS host refused over the cover cap (6 + 5 > 10)'; end $$;
do $$ begin perform pg_temp.mk('cs-key-00003', 5, 'vip_guest'); raise notice 'CS06 FAIL';
exception when sqlstate '22023' then raise notice 'CS06 PASS a host cannot override, even with a reason'; end $$;
select pg_temp.chk('CS07 exactly at the cap is allowed (6 + 4 = 10)', pg_temp.mk('cs-key-00004', 4)->>'result', 'created');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
do $$ begin perform pg_temp.mk('cs-key-00005', 2); raise notice 'CS08 FAIL';
exception when sqlstate '22023' then raise notice 'CS08 PASS manager over the cap without a reason is refused'; end $$;
do $$ begin perform pg_temp.mk('cs-key-00006', 2, 'because I said so'); raise notice 'CS09 FAIL';
exception when sqlstate '22023' then raise notice 'CS09 PASS free-text reason refused (reason codes only)'; end $$;
select pg_temp.chk('CS10 manager override with a reason code', (select (j->>'result') || '/' || (j->>'override') from pg_temp.mk('cs-key-00007', 2, 'vip_guest') j), 'created/over_cover_cap');
select pg_temp.chk('CS11 override recorded: who, reason, numbers',
  (select kind || '/' || reason_code || '/' || approved_by || '/' || covers_booked || '/' || covers_cap from reservation_overrides),
  'over_cover_cap/vip_guest/00000000-0000-0000-0000-0000000000a6/10/10');
do $$ begin perform pg_temp.mk('cs-key-00008', 2, 'vip_guest', (select v from t0) + interval '2 hours'); raise notice 'CS12 FAIL';
exception when sqlstate '22023' then raise notice 'CS12 PASS a reason without a need for override is refused'; end $$;
-- Back-dating.
select pg_temp.chk('CS13 back-dated 1 h 50 min is allowed', (select (j->>'result') from pg_temp.mk('cs-key-00009', 2, null, now() - interval '110 minutes') j), 'created');
do $$ begin perform pg_temp.mk('cs-key-00010', 2, null, now() - interval '121 minutes'); raise notice 'CS14 FAIL';
exception when sqlstate '22023' then raise notice 'CS14 PASS back-dating beyond 2 h is refused'; end $$;
do $$ begin perform pg_temp.mk('cs-key-00011', 2, 'vip_guest', now() - interval '3 hours'); raise notice 'CS15 FAIL';
exception when sqlstate '22023' then raise notice 'CS15 PASS an override does not lift the 2 h back-date limit'; end $$;
-- Tables.
select pg_temp.chk('CS16 booking with a table', (select j->>'tables' from pg_temp.mk('cs-key-00012', 2, null, (select v from t0) + interval '4 hours', array['40000000-0000-0000-0000-000000000001']::uuid[]) j),
  '["40000000-0000-0000-0000-000000000001"]');
do $$ begin perform pg_temp.mk('cs-key-00013', 2, null, (select v from t0) + interval '4 hours 30 minutes', array['40000000-0000-0000-0000-000000000001']::uuid[]); raise notice 'CS17 FAIL';
exception when sqlstate '22023' then raise notice 'CS17 PASS overlapping table booking -> table_conflict'; end $$;
select pg_temp.chk('CS18 the failed booking left nothing behind',
  (select count(*)::text from reservations where starts_at = (select v from t0) + interval '4 hours 30 minutes'), '0');
do $$ begin perform pg_temp.mk('cs-key-00014', 6, null, (select v from t0) + interval '6 hours', array['40000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000003']::uuid[]); raise notice 'CS19 FAIL';
exception when sqlstate '22023' then raise notice 'CS19 PASS unjoined tables refused'; end $$;
-- Guests and access.
do $$ begin perform public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', (select v from t0) + interval '8 hours', 2, 'cs-key-00015',
  '50000000-0000-0000-0000-000000000009'); raise notice 'CS20 FAIL';
exception when sqlstate 'P0002' then raise notice 'CS20 PASS a guest of another org is refused'; end $$;
do $$ begin perform pg_temp.mk('short', 2); raise notice 'CS26 FAIL';
exception when sqlstate '22023' then raise notice 'CS26 PASS short idempotency key refused up front'; end $$;
do $$ begin perform public.move_reservation_tables((select id from reservations where party_size = 6), array['40000000-0000-0000-0000-000000000002']::uuid[], 'short', 'guest_request'); raise notice 'CS27 FAIL';
exception when sqlstate '22023' then raise notice 'CS27 %', case when sqlerrm = 'invalid_idempotency_key' then 'PASS move refuses a short key first' else 'FAIL got: ' || sqlerrm end; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform pg_temp.mk('cs-key-00016', 2); raise notice 'CS21 FAIL';
exception when sqlstate 'P0002' then raise notice 'CS21 PASS host of another restaurant gets not_found'; end $$;
select pg_temp.chk('CS22 overrides not visible to a host', (select count(*)::text from reservation_overrides), '0');
reset role;
select pg_temp.chk('CS23 audit: staff_create rows with backdated flag and override, no guest data',
  (select count(*) filter (where changes->>'action'='staff_create') || '/' || count(*) filter (where (changes->>'backdated')::boolean)
          || '/' || count(*) filter (where changes->>'override' = 'over_cover_cap') from audit_log where table_name='reservations' and action='INSERT'), '5/1/1');
update service_periods set active = false;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform pg_temp.mk('cs-key-00017', 2, null, (select v from t0) + interval '9 hours'); raise notice 'CS24 FAIL';
exception when sqlstate '22023' then raise notice 'CS24 PASS outside service: host refused'; end $$;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('CS25 outside service: manager with a reason, recorded as outside_service',
  (select (j->>'override') || '/' || coalesce(j->>'service_period_id','null') from pg_temp.mk('cs-key-00018', 2, 'private_event', (select v from t0) + interval '9 hours') j), 'outside_service/null');
reset role;
