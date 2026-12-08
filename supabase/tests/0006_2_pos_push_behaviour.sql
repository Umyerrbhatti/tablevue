\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- Fixtures: Kilo with one active POS integration (and one disabled), Cielo with none.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into pos_integrations (id,org_id,restaurant_id,provider,status) values
 ('70000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','foodics','active'),
 ('70000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','revel','disabled');
insert into tables (id,restaurant_id,label,seats_max) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T8',4),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T9',4),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000b','C1',4);
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed','nut allergy'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '3 hours','confirmed',null),
 ('60000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000b','50000000-0000-0000-0000-000000000001',2,now(),'confirmed',null);
create function pg_temp.jobs(r text) returns text language sql as $$
  select coalesce(string_agg(replace(kind,'pos.',''), ',' order by (payload->>'seq')::int), 'none')
    from integration_jobs where kind like 'pos.%' and payload->>'reservation_id' = r $$;

-- P01-P03: nothing before the party is in the venue
update reservations set party_size = 3 where id='60000000-0000-0000-0000-000000000001';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001');
select 'S01 confirmed booking, pre-assigned table, size change: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect none)';

-- S02: arrived with a pre-assigned table -> open
update reservations set status='arrived' where id='60000000-0000-0000-0000-000000000001';
select 'S02 arrived with table: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect open_table)';
-- S03: arrived -> seated, same table/covers -> no new job
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000001';
select 'S03 seated, same table: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect open_table)';
-- S04: table joined -> update
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000002');
select 'S04 table joined: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect open_table,update_table)';
-- S05: covers change -> update
update reservations set party_size = 5 where id='60000000-0000-0000-0000-000000000001';
select 'S05 covers change: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect +update_table)';
-- S06: payload content and minimisation
select 'S06 last payload tables/covers: ' || (payload->'tables')::text || ' / ' || (payload->>'covers')
  from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000001' order by (payload->>'seq')::int desc limit 1;
select 'S07 no name/phone/allergy in any POS payload: ' ||
  not exists (select 1 from integration_jobs where kind like 'pos.%' and payload::text ~* 'Ahmed|Rashidi|504405504|nut|allerg');
select 'S08 disabled integration gets nothing: ' || count(*) || ' (expect 0)' from integration_jobs where integration_id='70000000-0000-0000-0000-000000000002';
-- S09: completed sends nothing
update reservations set status='completed' where id='60000000-0000-0000-0000-000000000001';
select 'S09 completed: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000001') || ' (expect no new job)';

-- S10-S13: seated first, table assigned afterwards; undo
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000002';
select 'S10 seated with no table yet: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000002') || ' (expect none)';
insert into reservation_tables (reservation_id,table_id,during) values ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000002', tstzrange(now()+interval '5 hours', now()+interval '7 hours'));
select 'S11 table number assigned: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000002') || ' (expect open_table)';
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000002';
select 'S12 seating undone: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000002') || ' (expect open_table,cancel_table)';
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000002';
select 'S13 seated again: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000002') || ' (expect +open_table)';
select 'S14 sequence keys unique and ordered: ' || string_agg(payload->>'seq', ',' order by (payload->>'seq')::int)
  from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000002';
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000002';
select 'S15 cancelled after seating: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000002') || ' (expect +cancel_table)';

-- S16: restaurant with no POS -> nothing
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000003';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000003');
select 'S16 restaurant without POS: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000003') || ' (expect none)';

-- S17-S18: host flow through RLS, and staff cannot write the outbox directly
insert into reservations (id,restaurant_id,party_size,starts_at,status) values   -- fixture (0007z: staff create through create_staff_reservation, covered in 0007n/0007w)
 ('60000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a',2,now()+interval '8 hours','confirmed');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
select record_arrival('60000000-0000-0000-0000-000000000004',2,'walkin-s17-0001') \g /dev/null
select assign_reservation_tables('60000000-0000-0000-0000-000000000004', array['40000000-0000-0000-0000-000000000001']::uuid[]) \g /dev/null   -- 0007t: staff assign tables through the RPC
reset role;
select 'S17 host assigns table to arrived walk-in: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000004') || ' (expect open_table)';
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
do $$ begin insert into integration_jobs (org_id,restaurant_id,kind,idempotency_key,payload)
  values ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','pos.open_table','x','{}'); raise exception 'S18 FAIL';
exception when insufficient_privilege then raise notice 'S18 PASS staff cannot write POS jobs directly'; end $$;
do $$ begin perform app.pos_sync_table('60000000-0000-0000-0000-000000000004'); raise exception 'S19 FAIL';
exception when insufficient_privilege then raise notice 'S19 PASS staff cannot call the POS sync function'; end $$;
reset role;

-- S20: table move in ONE transaction (unassign T8, assign T9) -> exactly one consistent update
begin;
delete from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000004';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000002');
commit;
select 'S20 table move in one transaction: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000004')
  || ' / final tables ' || (select string_agg(t->>'label', ',') from integration_jobs j, jsonb_array_elements(j.payload->'tables') t
       where j.payload->>'reservation_id'='60000000-0000-0000-0000-000000000004'
         and (j.payload->>'seq')::int = (select max((payload->>'seq')::int) from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000004'))
  || ' (expect open_table,update_table / T9)';

-- ---------- QA follow-ups P-1, P-2, P-3 ----------
-- S21 (P-1/Z1): all tables removed from a seated party -> cancel_table (no ghost table on the POS)
delete from reservation_tables where reservation_id='60000000-0000-0000-0000-000000000004';
select 'S21 all tables removed: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000004') || ' (expect +cancel_table)';
-- S22: table given back -> open again
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000004','40000000-0000-0000-0000-000000000001');
select 'S22 table assigned again: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000004') || ' (expect +open_table)';
-- S23 (P-1): status seated + table in the same transaction -> one open with the table, not open then update
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a',2,now()+interval '12 hours','confirmed');
begin;
update reservations set status='seated' where id='60000000-0000-0000-0000-000000000005';
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000005','40000000-0000-0000-0000-000000000002');
commit;
select 'S23 seat + assign in one transaction: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000005') || ' (expect open_table)';

-- S24-S26 (P-2): integration paused mid-service, then re-activated
update pos_integrations set status='paused' where id='70000000-0000-0000-0000-000000000001';
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000005';   -- open table cancelled while paused
insert into reservations (id,restaurant_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a',3,now()+interval '16 hours','seated');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000006','40000000-0000-0000-0000-000000000001');
select 'S24 while paused: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000006') || ' (expect none)';
update pos_integrations set status='active' where id='70000000-0000-0000-0000-000000000001';
select 'S25 re-activated: party seated while paused is opened: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000006') || ' (expect open_table)';
select 'S26 re-activated: table cancelled while paused is closed: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000005') || ' (expect open_table,cancel_table)';
select 'S27 re-activation does not duplicate unchanged parties: ' || pg_temp.jobs('60000000-0000-0000-0000-000000000004') || ' (expect unchanged from S22)';

-- S28 (P-3): purging old jobs never reuses a sequence or drops an event
delete from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000006';
update reservations set party_size = 4 where id='60000000-0000-0000-0000-000000000006';
select 'S28 after purge, covers change still sent: ' || kind || ' seq ' || (payload->>'seq') || ' covers ' || (payload->>'covers') || ' (expect pos.update_table seq 2 covers 4)'
  from integration_jobs where payload->>'reservation_id'='60000000-0000-0000-0000-000000000006';
do $$ begin truncate public.pos_sync_state; raise exception 'S29 FAIL';
exception when insufficient_privilege then raise notice 'S29 PASS sync state cannot be truncated'; end $$;
