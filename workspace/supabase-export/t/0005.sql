\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: reuse the org/restaurant pattern from the 0002 tests.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),
 ('00000000-0000-0000-0000-0000000000d1'),('00000000-0000-0000-0000-0000000000d2'),('00000000-0000-0000-0000-0000000000d3')
 on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo') on conflict do nothing;
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo') on conflict do nothing;
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A') on conflict do nothing;
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host') on conflict do nothing;
insert into agents (id,org_id,restaurant_id,kind,name,auth_user_id) values
 ('70000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','print','Kilo printer 1','00000000-0000-0000-0000-0000000000d1'),
 ('70000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000b','print','Cielo printer','00000000-0000-0000-0000-0000000000d2'),
 ('70000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','print','Kilo printer 2','00000000-0000-0000-0000-0000000000d3');

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select 'A1 host enqueues: ' || (enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','chit','{"guest":"Leilani","party":3,"table":"T12","allergy":true}') is not null);
select enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','chit','{"n":2}') is not null;
do $$ begin perform enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','chit','{"phone":"+966500000000"}');
  raise exception 'A2 FAIL'; exception when check_violation then raise notice 'A2 PASS phone in payload rejected'; end $$;
do $$ begin perform enqueue_print_job('20000000-0000-0000-0000-00000000000b','x','test','{}');
  raise exception 'A3 FAIL'; exception when insufficient_privilege then raise notice 'A3 PASS host cannot print at another restaurant'; end $$;
do $$ begin perform claim_print_jobs(5);
  raise exception 'A4 FAIL'; exception when insufficient_privilege then raise notice 'A4 PASS staff user cannot claim jobs'; end $$;
reset role;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d2',false);
select 'A5 Cielo device claims Kilo jobs: ' || count(*) || ' (expect 0)' from claim_print_jobs(10);
select 'A6 Cielo device can read Kilo jobs: ' || count(*) || ' (expect 0)' from print_jobs;
reset role;

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false);
select 'A7 heartbeat returns server time: ' || (agent_heartbeat('1.0.0','{"printers":["bar-1"]}') is not null);
create temp table c1 as select * from claim_print_jobs(1);
select 'A8 device 1 claimed: ' || count(*) from c1;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d3',false);
select 'A9 device 2 gets the other job only (no double print): ' || count(*) || ' (expect 1)' from claim_print_jobs(10) j where j.id not in (select id from c1);
do $$ begin perform complete_print_job((select id from c1), true);
  raise exception 'A10 FAIL'; exception when no_data_found then raise notice 'A10 PASS device cannot complete a job it did not claim'; end $$;
do $$ begin update print_jobs set status='done'; raise exception 'A11 FAIL';
exception when insufficient_privilege then raise notice 'A11 PASS no direct UPDATE on print_jobs'; end $$;
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false);
select 'A12 failure returns job to queue: ' || status from complete_print_job((select id from c1), false, 'paper out');
select 'A13 retry then success: ' || status from complete_print_job((select id from claim_print_jobs(1) limit 1), true);
reset role;
update agents set is_active=false where id='70000000-0000-0000-0000-000000000001';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false);
do $$ begin perform agent_heartbeat('1.0.0'); raise exception 'A14 FAIL';
exception when insufficient_privilege then raise notice 'A14 PASS deactivated device locked out immediately'; end $$;
reset role;
