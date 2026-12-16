\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007r2: stored slip = summary (no free text), agent prints full text built at print time, counsel gate, S-a.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3'),
 ('00000000-0000-0000-0000-0000000000a6'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000d1')
 on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into agents (id,org_id,restaurant_id,kind,name,auth_user_id) values
 ('70000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','print','Kilo printer','00000000-0000-0000-0000-0000000000d1');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Layla Haddad','+966500000001','20000000-0000-0000-0000-00000000000a');
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-00000000000a','20000000-0000-0000-0000-00000000000a','T12',4);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now()+interval '2 hours','confirmed'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '3 hours','confirmed');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-00000000000a');
create temp table k (n text primary key, v uuid); grant all on k to authenticated, service_role;

-- Host A adds two notes; Seat 2's consent is then withdrawn.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 1','peanuts','anaphylaxis',true,'Carries pen in bag','in_person','v1') \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 2','milk','mild',false,null,'in_person','v1') \g /dev/null
reset role;
insert into consents (guest_id,reservation_id,subject_label,purpose,granted,source,evidence)
values (null,'60000000-0000-0000-0000-000000000001','Seat 2','health_data_allergy',false,'in_person','withdrawn at table');

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
-- R1: the generic RPC cannot carry a notes slip, and health keys are refused on other kinds (R4).
do $$ begin perform public.enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','notes_slip','{}'); raise exception 'NS01 FAIL';
exception when sqlstate '22023' then raise notice 'NS01 PASS generic enqueue refuses kind notes_slip'; end $$;
do $$ begin perform public.enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','chit','{"allergen_code":"peanuts"}'); raise exception 'NS02 FAIL';
exception when check_violation then raise notice 'NS02 PASS health keys refused in a chit payload (allow-list)'; end $$;
do $$ begin perform public.enqueue_print_job('20000000-0000-0000-0000-00000000000a','bar-1','chit','{"items":[{"name":"Mezze","notes":"no onions"}]}');
raise notice 'NS03 PASS ordinary chit item notes still accepted'; end $$;
-- Host prints: one server-side step creates the job and the record.
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
-- N4: counsel gate closed -> no slip.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.enqueue_notes_slip('60000000-0000-0000-0000-000000000001','bar-1'); raise notice 'SS01 FAIL';
exception when insufficient_privilege then raise notice 'SS01 PASS no slip prints before counsel approves the EN/AR consent wording'; end $$;
reset role;
select pg_temp.chk('SS02 the gate is not readable or writable by clients',
  (has_table_privilege('authenticated','public.legal_gates','select') or has_table_privilege('authenticated','public.legal_gates','update'))::text, 'false');
update legal_gates set approved_at = now(), approved_by = 'counsel (simulated in test)' where gate = 'slip_consent_wording';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into k select 'job', public.enqueue_notes_slip('60000000-0000-0000-0000-000000000001','bar-1');
reset role;
-- N2: the stored record is a summary.
select pg_temp.chk('SS03 stored record keeps seat, allergen, severity, EpiPen',
  (select (n->>'seat') || '/' || (n->>'allergen_code') || '/' || (n->>'severity') || '/' || (n->>'epipen')
     from notes_slip_records, jsonb_array_elements(content->'notes') n), 'Seat 1/peanuts/anaphylaxis/true');
select pg_temp.chk('SS04 stored record holds no free-text note',
  (select (content::text ~* 'pen in bag' or exists (select 1 from jsonb_array_elements(content->'notes') n where n ? 'note'))::text from notes_slip_records), 'false');
-- The printer still prints the full text, built at print time.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \g /dev/null
select count(*) from claim_print_jobs(10) \g /dev/null
select pg_temp.chk('SS05 the claiming agent gets the full text for printing',
  public.get_notes_slip((select v from k where n='job'))->'notes'->0->>'note', 'Carries pen in bag');
reset role;
select pg_temp.chk('SS06 printing stored nothing more (record still summary-only)',
  (select (content::text ~* 'pen in bag')::text from notes_slip_records), 'false');
insert into k select 'rec', id from notes_slip_records limit 1;
-- N1: managers view; hosts do not (floor manager = manager, temporary).
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('SS07 manager views the past slip (summary)',
  public.get_notes_slip_record((select v from k where n='rec'))->'content'->'notes'->0->>'severity', 'anaphylaxis');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('SS08 host cannot view past slips', public.get_notes_slip_record((select v from k where n='rec'))->>'result', 'not_found');
reset role;
