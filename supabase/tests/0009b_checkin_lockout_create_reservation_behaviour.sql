-- UNREVIEWED DRAFT. Behaviour tests for 20261207100000_checkin_lockout_create_reservation.sql (local throwaway PG16 only).
\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3'),('00000000-0000-0000-0000-0000000000a5'),('00000000-0000-0000-0000-0000000000a4') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo'),
                                                ('10000000-0000-0000-0000-000000000002','Lima Group','lima');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','Lima Riyadh','lima-ruh');
insert into staff_profiles (id,org_id,user_id,display_name) values
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A'),
 ('30000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a5','Host C'),
 ('30000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-0000000000a4','Host Lima');
insert into staff_restaurant_access values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000005','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000002','host');
insert into guests (id,org_id,full_name,phone_e164) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi','+966504405504'),
 ('50000000-0000-0000-0000-000000000009','10000000-0000-0000-0000-000000000002','Lima Guest','+966509999999');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed');
create temp table tok (name text primary key, v text);
grant all on tok to authenticated, service_role;
create temp table res (name text primary key, v jsonb);
grant all on res to authenticated, service_role;

-- ---------- A. check-in lockout ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into tok values ('r1', issue_guest_token('60000000-0000-0000-0000-000000000001'));
select 'L01 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'result') <> 'not_found'
                      then 'PASS a valid scan works before any failures' else 'FAIL valid scan' end;
do $$ declare i int; begin
  for i in 1..4 loop perform check_in_by_token('20000000-0000-0000-0000-00000000000a','WRONG-TOKEN-' || i); end loop; end $$;
select 'L02 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a','WRONG-TOKEN-5')->>'result') = 'not_found'
                      then 'PASS 5th failure still answered not_found' else 'FAIL 5th' end;
select 'L03 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'result') = 'locked'
                      then 'PASS after 5 failures in 60 s even a valid token is locked' else 'FAIL not locked' end;
select 'L04 ' || case when ((check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'))->>'retry_after_s')::int between 1 and 30)
                      then 'PASS lock reports retry_after_s (1-30)' else 'FAIL retry_after_s' end;
select 'L05 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),1,'key-l05-0001','ipad-x')->>'result') = 'locked'
                      then 'PASS the confirm path is locked too' else 'FAIL confirm not locked' end;
reset role;
select 'L06 ' || case when (select arrived_count from reservations where id='60000000-0000-0000-0000-000000000001') = 0
                      then 'PASS a locked call changed nothing' else 'FAIL arrivals changed while locked' end;
-- another host on a different device is not locked by Host A's failures
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a5',false) \g /dev/null
select 'L07 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),1,'key-l07-0001','ipad-y')->>'result') in ('partial','arrived')
                      then 'PASS another host on another device is not locked' else 'FAIL other host locked' end;
reset role;
-- the lock is per device too: Host C on Host A's device after the device failed 5 times
insert into checkin_attempts (restaurant_id,result,actor,device_id,created_at)
select '20000000-0000-0000-0000-00000000000a','not_found',null,'ipad-door', now() from generate_series(1,5);
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a5',false) \g /dev/null
select 'L08 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),1,'key-l08-0001','ipad-door')->>'result') = 'locked'
                      then 'PASS a device with 5 failures is locked for every user' else 'FAIL device not locked' end;
reset role;
-- expiry: 5 failures whose last one is older than 30 s no longer lock (checkin_attempts is append-only,
-- so the aged failures are inserted with old timestamps on a fresh device)
insert into checkin_attempts (restaurant_id,result,actor,device_id,created_at)
select '20000000-0000-0000-0000-00000000000a','not_found',null,'ipad-old', now() - interval '45 seconds' from generate_series(1,5);
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a5',false) \g /dev/null
select 'L09 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',(select v from tok where name='r1'),1,'key-l09-0001','ipad-old')->>'result') <> 'locked'
                      then 'PASS the lock lifts 30 s after the last failure' else 'FAIL still locked' end;
do $$ begin perform check_in_by_token('20000000-0000-0000-0000-00000000000b','anything');
  raise notice 'L10 FAIL host checked in at another org';
exception when insufficient_privilege then raise notice 'L10 PASS no check-in at another org''s restaurant'; end $$;
reset role;

-- ---------- B. create_reservation ----------
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into res values ('c1', create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-c1-0001',
  p_full_name=>'Noura Saleh', p_phone_e164=>'+966 55 123 4567', p_guest_request=>'Window seat'));
select 'C01 ' || case when (select v->>'result' from res where name='c1') = 'created' and (select v->>'status' from res where name='c1') = 'confirmed'
                      then 'PASS host creates a confirmed booking' else 'FAIL ' || (select v::text from res where name='c1') end;
insert into res values ('c1b', create_reservation('20000000-0000-0000-0000-00000000000a',2,(select (v->>'starts_at')::timestamptz from res where name='c1'),'key-c1-0001',
  p_full_name=>'Noura Saleh', p_phone_e164=>'+966 55 123 4567', p_guest_request=>'Window seat'));
select 'C02 ' || case when (select v->>'result' from res where name='c1b') = 'existing'
                          and (select v->>'reservation_id' from res where name='c1b') = (select v->>'reservation_id' from res where name='c1')
                      then 'PASS same key + same request returns the same booking (no duplicate)' else 'FAIL retry' end;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',6,now()+interval '2 days','key-c1-0001', p_full_name=>'Noura Saleh');
  raise notice 'C03 FAIL key reused for a different request';
exception when sqlstate '22023' then raise notice 'C03 PASS same key, different request -> idempotency_conflict'; end $$;
reset role;
select 'C04 ' || case when exists (select 1 from reservations r join guests g on g.id=r.guest_id
                                    where r.id=(select (v->>'reservation_id')::uuid from res where name='c1')
                                      and g.phone_e164='+966551234567' and g.org_id='10000000-0000-0000-0000-000000000001')
                       and exists (select 1 from guest_restaurant_links where restaurant_id='20000000-0000-0000-0000-00000000000a'
                                      and guest_id=(select guest_id from reservations where id=(select (v->>'reservation_id')::uuid from res where name='c1')))
                      then 'PASS guest created in the org, phone normalised, linked to the restaurant' else 'FAIL guest' end;
select 'C05 ' || case when (select created_by from reservations where id=(select (v->>'reservation_id')::uuid from res where name='c1')) = '30000000-0000-0000-0000-000000000003'
                      then 'PASS created_by is the host' else 'FAIL created_by' end;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into res values ('c6', create_reservation('20000000-0000-0000-0000-00000000000a',4,now()+interval '3 hours','key-c6-0001',
  p_guest_id=>'50000000-0000-0000-0000-000000000001', p_status=>'booked'));
select 'C06 ' || case when (select v->>'status' from res where name='c6') = 'booked' then 'PASS existing guest by id, status booked' else 'FAIL c6' end;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','key-c7-0001', p_guest_id=>'50000000-0000-0000-0000-000000000009');
  raise notice 'C07 FAIL used a guest from another org';
exception when sqlstate 'P0002' then raise notice 'C07 PASS another org''s guest looks not found'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000b',2,now()+interval '1 day','key-c8-0001', p_full_name=>'X');
  raise notice 'C08 FAIL created at another org''s restaurant';
exception when insufficient_privilege then raise notice 'C08 PASS no booking at another org''s restaurant'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','key-c9-0001', p_full_name=>'X', p_status=>'seated');
  raise notice 'C09 FAIL created as seated';
exception when sqlstate '22023' then raise notice 'C09 PASS cannot create as seated (arrive and seat via the RPCs)'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',0,now()+interval '1 day','key-c10-001', p_full_name=>'X');
  raise notice 'C10 FAIL party 0';
exception when sqlstate '22023' then raise notice 'C10 PASS party size 1-50'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()-interval '2 hours','key-c11-001', p_full_name=>'X');
  raise notice 'C11 FAIL booking in the past';
exception when sqlstate '22023' then raise notice 'C11 PASS no bookings in the past (15 min grace)'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','short', p_full_name=>'X');
  raise notice 'C12 FAIL short key';
exception when sqlstate '22023' then raise notice 'C12 PASS idempotency key required (8-100)'; end $$;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','key-c13-001');
  raise notice 'C13 FAIL anonymous phone booking';
exception when sqlstate '22023' then raise notice 'C13 PASS a name or guest is required unless walk-in'; end $$;
insert into res values ('c14', create_reservation('20000000-0000-0000-0000-00000000000a',3,now(),'key-c14-001', p_source=>'walk_in'));
select 'C14 ' || case when (select v->>'result' from res where name='c14') = 'created' then 'PASS anonymous walk-in now' else 'FAIL walk-in' end;
-- Host A is still locked from section A (5 scan failures < 60 s ago), so Host C checks this one in.
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a5',false) \g /dev/null
select 'C15 ' || case when (check_in_by_token('20000000-0000-0000-0000-00000000000a',issue_guest_token((select (v->>'reservation_id')::uuid from res where name='c14')),3,'key-c15-0001','ipad-z')->>'result') = 'arrived'
                      then 'PASS a created booking checks in through the normal flow' else 'FAIL check-in of created booking' end;
reset role;
set role anon;
do $$ begin perform create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '1 day','key-c16-001', p_full_name=>'X');
  raise notice 'C16 FAIL anon created a booking';
exception when insufficient_privilege then raise notice 'C16 PASS anon cannot create bookings'; end $$;
reset role;
select 'C17 ' || case when not has_table_privilege('authenticated','reservation_create_requests','select')
                      then 'PASS idempotency table not readable by clients' else 'FAIL table readable' end;
