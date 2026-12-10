\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007v: layout columns, floor state, status history, reservation details, flagged-request purge.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a4'),('00000000-0000-0000-0000-0000000000a6') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
update restaurants set timezone = test.midday_tz();   -- T-1: fixtures stay inside one business day at any hour
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a4','Host B','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Layla Haddad','+966500004321','20000000-0000-0000-0000-00000000000a');
insert into tables (id,restaurant_id,label,seats_max,pos_x,pos_y,width,height,rotation,shape,floor_area) values
 ('40000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','T1',4,10,20,2,2,0,'round','Terrace'),
 ('40000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a','T2',4,30,20,2,2,45,'square','Terrace'),
 ('40000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','T3',4,50,20,3,2,0,'rect','Main'),
 ('40000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000a','T4',4,null,null,null,null,0,'square',null);
update tables set service_state='dirty' where label='T2';
update tables set config_status='blocked' where label='T3';
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now(),'confirmed','Severe nut allergy, please check the dessert'),
 ('60000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-00000000000a',null,2,now()+interval '3 minutes','confirmed','Window seat please'),
 ('60000000-0000-0000-0000-000000000011','20000000-0000-0000-0000-00000000000a',null,2,now()-interval '32 days','completed','Gluten intolerant'),
 ('60000000-0000-0000-0000-000000000012','20000000-0000-0000-0000-00000000000a',null,2,now()-interval '32 days','completed','Birthday cake at 9'),
 ('60000000-0000-0000-0000-000000000013','20000000-0000-0000-0000-00000000000a',null,2,now()-interval '10 days','completed','Shellfish allergy');
insert into reservation_tables (reservation_id,table_id) values ('60000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000004');
create or replace function pg_temp.chk(id text, got text, want text) returns text language sql as $$
  select 'NOTICE ' || id || case when got = want then ' PASS' else ' FAIL got: ' || coalesce(got,'<null>') end $$;
create or replace function pg_temp.tile(lbl text) returns jsonb language sql as $$
  select e from jsonb_array_elements(public.get_floor_state('20000000-0000-0000-0000-00000000000a')) e where e->>'label' = lbl $$;

do $$ begin update tables set shape='hexagon' where label='T4'; raise notice 'DV01 FAIL';
exception when check_violation then raise notice 'DV01 PASS layout shape is checked'; end $$;
select pg_temp.chk('DV02 flagged on insert (allergy terms), unflagged otherwise',
  (select string_agg(guest_request_flagged::text, ',' order by id) from reservations where id in
   ('60000000-0000-0000-0000-000000000001','60000000-0000-0000-0000-000000000002')), 'true,false');
select pg_temp.chk('DV03 status history: one row on insert',
  (select count(*)::text from reservation_status_history where reservation_id='60000000-0000-0000-0000-000000000001'), '1');

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select public.seat_reservation('60000000-0000-0000-0000-000000000001', array['40000000-0000-0000-0000-000000000001']::uuid[], 'seat-dv-00001') \g /dev/null
select pg_temp.chk('DV04 floor state: occupied, dirty, blocked, free',
  (select string_agg(e->>'label' || '=' || (e->>'state'), ',' order by e->>'label')
     from jsonb_array_elements(public.get_floor_state('20000000-0000-0000-0000-00000000000a')) e), 'T1=occupied,T2=dirty,T3=blocked,T4=free');
select pg_temp.chk('DV05 floor state carries the layout', (select (t->>'pos_x')::numeric || '/' || (t->>'shape') || '/' || (t->>'floor_area') from pg_temp.tile('T1') t), '10.00/round/Terrace');
select pg_temp.chk('DV06 current party on an occupied table', (select t->'current'->>'party_size' from pg_temp.tile('T1') t), '2');
select pg_temp.chk('DV07 next booking on a free table', (select t->'next_booking'->>'reservation_id' from pg_temp.tile('T4') t), '60000000-0000-0000-0000-000000000002');
select pg_temp.chk('DV08 status history after seating', (select string_agg(coalesce(h->>'from','-') || '>' || (h->>'to'), ',')
  from jsonb_array_elements(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'status_history') h), '->confirmed,confirmed>seated');
select pg_temp.chk('DV09 history records the actor', (select h->>'actor' from jsonb_array_elements(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'status_history') h where h->>'to'='seated'), '00000000-0000-0000-0000-0000000000a3');
select pg_temp.chk('DV10 details: masked phone only', (select (d->'guest'->>'phone_masked') || '/' || (d::text ~ '96650')::text
  from public.get_reservation_details('60000000-0000-0000-0000-000000000001') d), '••••4321/false');
select pg_temp.chk('DV11 flagged request text is not returned', (select (d->'request'->>'flagged') || '/' || coalesce(d->'request'->>'text','null') || '/' || (d::text ~* 'nut')::text
  from public.get_reservation_details('60000000-0000-0000-0000-000000000001') d), 'true/null/false');
select pg_temp.chk('DV12 unflagged request text is returned', public.get_reservation_details('60000000-0000-0000-0000-000000000002')->'request'->>'text', 'Window seat please');
select pg_temp.chk('DV13 tables listed', (select string_agg(t->>'label', ',') from jsonb_array_elements(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'tables') t), 'T1');
select pg_temp.chk('DV14 host does not get the activity log', coalesce(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->>'activity', 'null'), 'null');
-- Resolve: needs a per-seat entry first.
do $$ begin perform public.resolve_flagged_request('60000000-0000-0000-0000-000000000001','Seat 1'); raise notice 'DV15 FAIL';
exception when sqlstate '22023' then raise notice 'DV15 PASS resolve refused without a per-seat entry'; end $$;
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 1','peanuts','anaphylaxis',true,'Carries pen in bag','in_person','v1') \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 1','milk','mild',false,null,'in_person','v1') \g /dev/null
select public.add_health_note('60000000-0000-0000-0000-000000000001','Seat 2','milk','moderate',false,null,'in_person','v1') \g /dev/null
select pg_temp.chk('DV16 allergy markers: has allergy + highest severity per seat, no text',
  (select string_agg((m->>'seat') || ':' || (m->>'has_allergy') || ':' || (m->>'highest_severity'), ',')
     from jsonb_array_elements(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'allergy_markers') m)
  || '/' || (public.get_reservation_details('60000000-0000-0000-0000-000000000001')::text ~* 'pen in bag|peanut')::text,
  'Seat 1:true:anaphylaxis,Seat 2:true:moderate/false');
select pg_temp.chk('DV17 resolve after the per-seat entry', public.resolve_flagged_request('60000000-0000-0000-0000-000000000001','Seat 1')->>'result', 'resolved');
select pg_temp.chk('DV18 details show resolved yes + seat', (select (d->'request'->>'resolved') || '/' || (d->'request'->>'resolved_seat')
  from public.get_reservation_details('60000000-0000-0000-0000-000000000001') d), 'true/Seat 1');
do $$ begin perform public.resolve_flagged_request('60000000-0000-0000-0000-000000000002','Seat 1'); raise notice 'DV19 FAIL';
exception when sqlstate '22023' then raise notice 'DV19 PASS an unflagged request cannot be resolved'; end $$;
-- Clients cannot forge the flag, the stub marker or the resolution.
update reservations set guest_request_flagged=false, guest_request_purged_at=now(), request_resolved_at=null where id='60000000-0000-0000-0000-000000000001';
select pg_temp.chk('DV20 flag/stub/resolution not settable by a raw UPDATE',
  (select guest_request_flagged || '/' || (guest_request_purged_at is null) || '/' || (request_resolved_at is not null)
     from reservations where id='60000000-0000-0000-0000-000000000001'), 'true/true/true');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
select pg_temp.chk('DV21 manager gets the activity log', (jsonb_array_length(public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'activity') > 0)::text, 'true');
select pg_temp.chk('DV22 activity log carries no request or note text',
  ((public.get_reservation_details('60000000-0000-0000-0000-000000000001')->'activity')::text ~* 'nut|pen in bag')::text, 'false');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a4',false) \g /dev/null
do $$ begin perform public.get_reservation_details('60000000-0000-0000-0000-000000000001'); raise notice 'DV23 FAIL';
exception when sqlstate 'P0002' then raise notice 'DV23 PASS host of another restaurant gets not_found (details)'; end $$;
do $$ begin perform public.get_floor_state('20000000-0000-0000-0000-00000000000a'); raise notice 'DV24 FAIL';
exception when sqlstate 'P0002' then raise notice 'DV24 PASS host of another restaurant gets not_found (floor)'; end $$;
select pg_temp.chk('DV25 status history table not readable by clients',
  (select count(*)::text from (select has_table_privilege('authenticated','public.reservation_status_history','select') p) x where p), '0');
reset role;
-- D5 purge.
select pg_temp.chk('DV26 purge clears only flagged requests older than 30 days', app.purge_flagged_requests()::text, '1');
select pg_temp.chk('DV27 flagged: stub kept, original cleared, flag kept',
  (select guest_request || '/' || coalesce(guest_request_original,'null') || '/' || guest_request_flagged || '/' || (guest_request_purged_at is not null)
     from reservations where id='60000000-0000-0000-0000-000000000011'), 'request removed: health retention/null/true/true');
select pg_temp.chk('DV28 unflagged old request kept', (select guest_request from reservations where id='60000000-0000-0000-0000-000000000012'), 'Birthday cake at 9');
select pg_temp.chk('DV29 flagged request inside 30 days kept', (select guest_request from reservations where id='60000000-0000-0000-0000-000000000013'), 'Shellfish allergy');
select pg_temp.chk('DV30 purge is idempotent', app.purge_flagged_requests()::text, '0');
select pg_temp.chk('DV31 no purged text left in the audit log', (select count(*)::text from audit_log where changes::text ~* 'gluten'), '0');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select pg_temp.chk('DV32 details show the stub after the purge', (select (d->'request'->>'purged') || '/' || (d->'request'->>'text')
  from public.get_reservation_details('60000000-0000-0000-0000-000000000011') d), 'true/request removed: health retention');
reset role;
