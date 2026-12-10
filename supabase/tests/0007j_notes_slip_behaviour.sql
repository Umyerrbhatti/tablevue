\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007j: host-printable notes slip + slip records. One test per rule (R1-R6) plus erasure.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3'),
 ('00000000-0000-0000-0000-0000000000a6'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000d1')
 on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
update legal_gates set approved_at = now(), approved_by = 'test fixture (counsel sign-off simulated)' where gate = 'slip_consent_wording';   -- 0007r2 N4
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
insert into k select 'job', public.enqueue_notes_slip('60000000-0000-0000-0000-000000000001','bar-1');
do $$ begin perform public.enqueue_notes_slip('60000000-0000-0000-0000-000000000002','bar-1'); raise exception 'NS04 FAIL';
exception when sqlstate '22023' then raise notice 'NS04 PASS no slip for a booking without printable notes'; end $$;
reset role;
select case when (select payload = '{}'::jsonb and reservation_id is not null from print_jobs where id=(select v from k where n='job'))
  then 'NOTICE NS05 PASS job payload is empty: notes never travel as client payload' else 'NOTICE NS05 FAIL' end;
select case when (select count(*) from notes_slip_records where print_job_id=(select v from k where n='job')) = 1
  then 'NOTICE NS06 PASS record created in the same step as the job' else 'NOTICE NS06 FAIL' end;
select case when (select guest_id = '50000000-0000-0000-0000-000000000001' from notes_slip_records)
  then 'NOTICE NS07 PASS record is tied to the guest of the booking' else 'NOTICE NS07 FAIL' end;
select case when (select content::text !~ 'Layla|Haddad|966' and content->'tables' = '["T12"]'::jsonb
                       and content ? 'date' and content ? 'time' from notes_slip_records)
  then 'NOTICE NS08 PASS slip shows table, date, time; no guest name or contact' else 'NOTICE NS08 FAIL' end;
select case when (select jsonb_array_length(content->'notes') = 1 and content->'notes'->0->>'seat' = 'Seat 1' from notes_slip_records)
  then 'NOTICE NS09 PASS withdrawn-consent note (Seat 2) not printed' else 'NOTICE NS09 FAIL' end;
do $$ begin insert into notes_slip_records (org_id,restaurant_id,reservation_id,content,note_count)
  values ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','60000000-0000-0000-0000-000000000001','{"guest_name":"x"}',1);
  raise exception 'NS10 FAIL';
exception when check_violation then raise notice 'NS10 PASS a record cannot hold a guest name'; end $$;

-- R6: no direct table reads for any client role; reads go through the audited RPC.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform count(*) from public.notes_slip_records; raise exception 'NS11 FAIL';
exception when insufficient_privilege then raise notice 'NS11 PASS host cannot select slip records directly'; end $$;
reset role;
-- 0007k: all staff roles at the restaurant may view; other restaurants' staff are refused and logged.
create temp table rid as select id from notes_slip_records; grant select on rid to authenticated, service_role;
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select case when (public.get_notes_slip_record((select id from rid))->>'result') = 'not_found'
  then 'NOTICE NS12 PASS host at the restaurant cannot view past records (0007r: managers only)' else 'NOTICE NS12 FAIL' end;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select case when (public.get_notes_slip_record((select id from rid))->'content'->'notes'->0->>'seat') = 'Seat 1'
  then 'NOTICE NS12a PASS manager at the restaurant can view a past record' else 'NOTICE NS12a FAIL' end;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
select case when (public.get_notes_slip_record((select id from rid))::text) = '{"result": "not_found"}'
  then 'NOTICE NS12b PASS host of another restaurant refused (no content returned)' else 'NOTICE NS12b FAIL' end;
select case when (public.get_notes_slip_record(gen_random_uuid())->>'result') = 'not_found'
  then 'NOTICE NS12c PASS unknown record id gets the same not_found answer' else 'NOTICE NS12c FAIL' end;
reset role;
select case when (select count(*) from audit_log where table_name='notes_slip_records' and action='DENIED'
                   and actor_user_id in ('00000000-0000-0000-0000-0000000000a4','00000000-0000-0000-0000-0000000000a3')) = 3
  then 'NOTICE NS12d PASS all refused attempts are logged (other-restaurant host x2, own host x1)' else 'NOTICE NS12d FAIL' end;
select case when (select count(*) from audit_log where action='DENIED' and changes::text ~* 'peanut|anaphylaxis|seat|allergen') = 0
  then 'NOTICE NS12e PASS refusal log rows carry no health text' else 'NOTICE NS12e FAIL' end;

-- R1/R2: the agent reads content only while it holds the claim; error text is not stored.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \g /dev/null
do $$ begin perform public.get_notes_slip((select v from pg_temp.k where n='job')); raise exception 'NS13 FAIL';
exception when sqlstate 'P0002' then raise notice 'NS13 PASS content refused before the claim'; end $$;
select count(*) from claim_print_jobs(10) \g /dev/null
select case when (public.get_notes_slip((select v from k where n='job'))->'notes'->0->>'allergen_code') = 'peanuts'
  then 'NOTICE NS14 PASS claiming agent gets the slip content' else 'NOTICE NS14 FAIL' end;
select (public.complete_print_job((select v from k where n='job'), false, 'jam while printing Seat 1 peanuts')).status \g /dev/null
reset role;
select case when (select error !~ 'peanut' from print_jobs where id=(select v from k where n='job'))
  then 'NOTICE NS15 PASS agent error text not stored for notes slips' else 'NOTICE NS15 FAIL' end;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false) \g /dev/null
select count(*) from claim_print_jobs(10) \g /dev/null
select (public.complete_print_job((select v from k where n='job'), true)).status \g /dev/null
do $$ begin perform public.get_notes_slip((select v from pg_temp.k where n='job')); raise exception 'NS16 FAIL';
exception when sqlstate 'P0002' then raise notice 'NS16 PASS content refused once the job is done'; end $$;
reset role;
select case when (select count(*) from notes_slip_records) = 1
  then 'NOTICE NS17 PASS record kept after printing (retained with the guest)' else 'NOTICE NS17 FAIL' end;

-- R2: append-only.
do $$ begin update notes_slip_records set note_count = 9; raise exception 'NS18 FAIL';
exception when insufficient_privilege then raise notice 'NS18 PASS records cannot be edited'; end $$;
do $$ begin delete from notes_slip_records; raise exception 'NS19 FAIL';
exception when insufficient_privilege then raise notice 'NS19 PASS records are deleted only by guest erasure'; end $$;

-- 0007k: health notes are not purged before erasure (slip records and notes stay until then).
select case when (select count(*) from reservation_health_notes where purged_at is null) = 2
  then 'NOTICE NS19a PASS booking notes are kept until erasure' else 'NOTICE NS19a FAIL' end;

-- R3/R6: service_role read is audited, with no health text.
set role service_role;
select case when (public.get_notes_slip_record((select id from public.notes_slip_records))->>'note_count') = '1'
  then 'NOTICE NS20 PASS service_role can read a record' else 'NOTICE NS20 FAIL' end;
reset role;
select case when (select count(*) from audit_log where table_name='notes_slip_records' and action='ACCESS') = 2
  then 'NOTICE NS21 PASS every successful view is audited (manager, service_role)' else 'NOTICE NS21 FAIL' end;
select case when (select count(*) from audit_log where table_name='notes_slip_records' and action='INSERT') = 1
  then 'NOTICE NS22 PASS print is audited' else 'NOTICE NS22 FAIL' end;
select case when (select count(*) from audit_log where changes::text ~* 'peanut|anaphylaxis|Carries pen|"note"|severity|allergen') = 0
  then 'NOTICE NS23 PASS no health text anywhere in the audit log' else 'NOTICE NS23 FAIL' end;

-- Erasure: records and their print jobs go with the guest, and the deletion is audited.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
select 'NS24 erase counts: ' || (e->>'notes_slip_records_deleted') || ' record(s), ' || (e->>'notes_slip_jobs_deleted') || ' job(s), ' || (e->>'health_notes_purged') || ' health note(s) purged'
  from (select public.erase_guest('50000000-0000-0000-0000-000000000001') e) x;
reset role;
select case when (select count(*) from notes_slip_records) = 0 and (select count(*) from print_jobs where kind='notes_slip') = 0
  then 'NOTICE NS25 PASS erase_guest deleted slip records and their print jobs' else 'NOTICE NS25 FAIL' end;
select case when (select (changes->>'notes_slip_records_deleted')::int = 1 from audit_log
                   where table_name='guests' and action='DELETE' and row_key='50000000-0000-0000-0000-000000000001')
  then 'NOTICE NS26 PASS erasure audit records the slip deletion count' else 'NOTICE NS26 FAIL' end;
select case when (select count(*) from audit_log where changes::text ~* 'peanut|anaphylaxis|Carries pen|Layla') = 0
  then 'NOTICE NS27 PASS no health text or name in the audit log after erasure' else 'NOTICE NS27 FAIL' end;
select case when (select count(*) from print_jobs where kind='chit') = 1
  then 'NOTICE NS28 PASS erasure left unrelated print jobs alone' else 'NOTICE NS28 FAIL' end;
select case when (select count(*) from reservation_health_notes
                   where reservation_id='60000000-0000-0000-0000-000000000001'
                     and (purged_at is null or allergen_code is not null or severity is not null or note is not null)) = 0
  then 'NOTICE NS29 PASS erasure purged the guest booking health notes immediately' else 'NOTICE NS29 FAIL' end;
select case when (select (changes->>'health_notes_purged')::int = 2 from audit_log
                   where table_name='guests' and action='DELETE' and row_key='50000000-0000-0000-0000-000000000001')
  then 'NOTICE NS30 PASS erasure audit records the health-note purge count' else 'NOTICE NS30 FAIL' end;
