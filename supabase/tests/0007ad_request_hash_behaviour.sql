\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007ad: peppered request hashes (Tariq L-f) and the 7-day key purge.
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
select public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', (select v from t0), 2, 'rh-key-00001', null, 'phone', 'Severe nut allergy') \g /dev/null
reset role;
select pg_temp.chk('RH01 stored hash is HMAC-SHA256 (64 hex), not md5',
  (select length(request_hash) || '/' || (request_hash ~ '^[0-9a-f]{64}$')::text from floor_request_keys where idempotency_key='rh-key-00001'), '64/true');
select pg_temp.chk('RH02 hash is not the unsalted digest of the request',
  (select (request_hash <> encode(sha256(convert_to('Severe nut allergy','UTF8')),'hex') and request_hash !~ md5('Severe nut allergy'))::text
     from floor_request_keys where idempotency_key='rh-key-00001'), 'true');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('RH03 replay of the same request still replays',
  public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', (select v from t0), 2, 'rh-key-00001', null, 'phone', 'Severe nut allergy')->>'result', 'replay');
do $$ begin perform public.create_staff_reservation('20000000-0000-0000-0000-00000000000a', (select v from t0), 2, 'rh-key-00001', null, 'phone', 'Severe nut allergy!'); raise notice 'RH04 FAIL';
exception when sqlstate 'TV409' then raise notice 'RH04 PASS a different request text under the same key -> TV409'; end $$;
reset role;
update floor_request_keys set created_at = now() - interval '8 days' where idempotency_key='rh-key-00001';
insert into floor_request_keys (restaurant_id, idempotency_key, rpc, reservation_id, request_hash, result)
select restaurant_id, 'rh-key-00002', rpc, reservation_id, request_hash, result from floor_request_keys where idempotency_key='rh-key-00001';
update floor_request_keys set created_at = now() - interval '6 days' where idempotency_key='rh-key-00002';
select pg_temp.chk('RH05 purge removes one key (the 8-day-old one)', app.purge_floor_request_keys()::text, '1');
select pg_temp.chk('RH05b the 6-day-old key is kept', (select string_agg(idempotency_key, ',') from floor_request_keys), 'rh-key-00002');
select pg_temp.chk('RH06 no md5-format hashes remain after the migration',
  (select count(*)::text from floor_request_keys where request_hash ~ '^[0-9a-f]{32}$'), '0');
select pg_temp.chk('RH07 purge is not callable by clients',
  has_function_privilege('authenticated','app.purge_floor_request_keys()','execute')::text, 'false');
