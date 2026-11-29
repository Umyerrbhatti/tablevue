\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
-- 0007m: guest blacklist after 3 strikes in a row (LEGAL-BLOCKED). Checks per rule B1-B5.
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a1'),('00000000-0000-0000-0000-0000000000a3'),
 ('00000000-0000-0000-0000-0000000000a6'),('00000000-0000-0000-0000-0000000000a7') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values
 ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed'),
 ('20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','Cielo','cielo');
insert into staff_profiles (id,org_id,user_id,display_name,org_role) values
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a1','Owner','owner'),
 ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A','member'),
 ('30000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a6','Manager A','member'),
 ('30000000-0000-0000-0000-000000000007','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a7','Manager B','member');
insert into staff_restaurant_access (staff_id,restaurant_id,org_id,role) values
 ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host'),
 ('30000000-0000-0000-0000-000000000006','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','manager'),
 ('30000000-0000-0000-0000-000000000007','20000000-0000-0000-0000-00000000000b','10000000-0000-0000-0000-000000000001','manager');
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Guest One','+966500000001','20000000-0000-0000-0000-00000000000a'),
 ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Guest Two','+966500000002','20000000-0000-0000-0000-00000000000a');
-- B5: a no-show from before deploy has no event, so it never counts.
select 'BL00 events before any status change: ' || count(*) || ' (expect 0)' from guest_attendance_events;
create or replace function pg_temp.bk(p_id int, p_guest text) returns uuid language sql as $$
  insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status)
  values (('60000000-0000-0000-0000-' || lpad(p_id::text,12,'0'))::uuid,'20000000-0000-0000-0000-00000000000a',
          ('50000000-0000-0000-0000-' || lpad(p_guest,12,'0'))::uuid,2,now()+make_interval(days => p_id),'confirmed') returning id $$;
-- Open web request from Guest One's phone, made before any block.
insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
 ('60000000-0000-0000-0000-000000000900','20000000-0000-0000-0000-00000000000a',2,now()+interval '9 days','pending','website');
insert into booking_requests (reservation_id,restaurant_id,full_name,phone_e164) values
 ('60000000-0000-0000-0000-000000000900','20000000-0000-0000-0000-00000000000a','Guest One','+966500000001');

-- B1: only guest-initiated cancellations and no-shows are strikes.
select pg_temp.bk(1,'1') \g /dev/null
select pg_temp.bk(2,'1') \g /dev/null
select pg_temp.bk(3,'1') \g /dev/null
select pg_temp.bk(4,'1') \g /dev/null
update reservations set status='cancelled', cancelled_by='restaurant' where id='60000000-0000-0000-0000-000000000001';
update reservations set status='cancelled' where id='60000000-0000-0000-0000-000000000002';
select case when app.guest_strike_streak('50000000-0000-0000-0000-000000000001') = 0
  then 'NOTICE BL01 PASS restaurant-side and unrecorded cancellations are not strikes' else 'NOTICE BL01 FAIL' end;
do $$ begin update reservations set cancelled_by='guest' where id='60000000-0000-0000-0000-000000000004'; raise exception 'BL02 FAIL';
exception when check_violation then raise notice 'BL02 PASS cancelled_by only on a cancelled booking'; end $$;
update reservations set status='cancelled', cancelled_by='guest' where id='60000000-0000-0000-0000-000000000003';
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000004';
select case when app.guest_strike_streak('50000000-0000-0000-0000-000000000001') = 2 and not app.guest_is_blocked('50000000-0000-0000-0000-000000000001')
  then 'NOTICE BL03 PASS guest cancellation + no-show = 2 strikes, not blocked yet' else 'NOTICE BL03 FAIL' end;
-- Reset: any arrived/seated/completed booking.
select pg_temp.bk(5,'1') \g /dev/null
update reservations set status='arrived' where id='60000000-0000-0000-0000-000000000005';
select case when app.guest_strike_streak('50000000-0000-0000-0000-000000000001') = 0
  then 'NOTICE BL04 PASS an arrived booking resets the streak' else 'NOTICE BL04 FAIL' end;
-- Three in a row -> blocked.
select pg_temp.bk(6,'1') \g /dev/null
select pg_temp.bk(7,'1') \g /dev/null
select pg_temp.bk(8,'1') \g /dev/null
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000006';
update reservations set status='cancelled', cancelled_by='guest' where id='60000000-0000-0000-0000-000000000007';
select case when not app.guest_is_blocked('50000000-0000-0000-0000-000000000001')
  then 'NOTICE BL05 PASS 2 strikes after a reset do not block' else 'NOTICE BL05 FAIL' end;
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000008';
select case when app.guest_is_blocked('50000000-0000-0000-0000-000000000001')
  then 'NOTICE BL06 PASS third strike in a row blocks the guest (group-wide)' else 'NOTICE BL06 FAIL' end;
select case when (select count(*) from guest_blocks where action='blocked' and reason_code='auto_streak_3' and actor_user_id is null) = 1
  then 'NOTICE BL07 PASS auto block recorded once, actor = system' else 'NOTICE BL07 FAIL' end;

-- B4: online refused neutrally; host cannot link a web request to a blocked guest; desk booking allowed with warning.
do $$ begin
  insert into reservations (id,restaurant_id,party_size,starts_at,status,source) values
   ('60000000-0000-0000-0000-000000000901','20000000-0000-0000-0000-00000000000a',2,now()+interval '10 days','pending','website');
  insert into booking_requests (reservation_id,restaurant_id,full_name,phone_e164) values
   ('60000000-0000-0000-0000-000000000901','20000000-0000-0000-0000-00000000000a','G1','+966500000001');
  raise exception 'BL08 FAIL';
exception when sqlstate '22023' then
  if sqlerrm = 'please_call_restaurant' then raise notice 'BL08 PASS online request from a blocked guest refused with a neutral message';
  else raise notice 'BL08 FAIL %', sqlerrm; end if;
end $$;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
do $$ begin perform public.confirm_booking_request('60000000-0000-0000-0000-000000000900','existing'); raise exception 'BL09 FAIL';
exception when sqlstate '22023' then if sqlerrm like 'guest_blocked%' then raise notice 'BL09 PASS host cannot link a web request to a blocked guest'; else raise notice 'BL09 FAIL %', sqlerrm; end if; end $$;
select case when (public.guest_block_status('50000000-0000-0000-0000-000000000001')->>'blocked')::boolean
  then 'NOTICE BL10 PASS staff see the block warning' else 'NOTICE BL10 FAIL' end;
reset role;
select pg_temp.bk(9,'1') \g /dev/null
select 'NOTICE BL11 PASS desk/phone booking for a blocked guest still allowed' where exists
  (select 1 from reservations where id='60000000-0000-0000-0000-000000000009');

-- B3: host refused (logged), manager of an unrelated restaurant refused, manager/owner can unblock (audited).
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select case when public.unblock_guest('50000000-0000-0000-0000-000000000001','staff_error')->>'result' = 'forbidden'
  then 'NOTICE BL12 PASS host cannot unblock' else 'NOTICE BL12 FAIL' end;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a7',false) \g /dev/null
select case when public.unblock_guest('50000000-0000-0000-0000-000000000001','staff_error')->>'result' = 'forbidden'
  then 'NOTICE BL13 PASS manager with no link to the guest cannot unblock' else 'NOTICE BL13 FAIL' end;
reset role;
select case when (select count(*) from audit_log where table_name='guest_blocks' and action='DENIED') = 2
  then 'NOTICE BL14 PASS both refused unblocks are logged' else 'NOTICE BL14 FAIL' end;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a6',false) \g /dev/null
do $$ begin perform public.unblock_guest('50000000-0000-0000-0000-000000000001','because'); raise exception 'BL15 FAIL';
exception when sqlstate '22023' then raise notice 'BL15 PASS unblock needs a reason code'; end $$;
select case when public.unblock_guest('50000000-0000-0000-0000-000000000001','guest_contacted')->>'result' = 'ok'
  then 'NOTICE BL16 PASS manager unblocks' else 'NOTICE BL16 FAIL' end;
reset role;
select case when not app.guest_is_blocked('50000000-0000-0000-0000-000000000001')
   and (select count(*) from audit_log where table_name='guest_blocks' and action='INSERT'
          and changes->>'action'='unblocked' and changes->>'reason_code'='guest_contacted'
          and actor_user_id='00000000-0000-0000-0000-0000000000a6') = 1
  then 'NOTICE BL17 PASS unblock audited with actor and reason code' else 'NOTICE BL17 FAIL' end;
do $$ begin update guest_blocks set reason_code='staff_error'; raise exception 'BL18 FAIL';
exception when insufficient_privilege then raise notice 'BL18 PASS block history is append-only'; end $$;
-- Streak restarts after unblock.
select case when app.guest_strike_streak('50000000-0000-0000-0000-000000000001') = 0
  then 'NOTICE BL19 PASS streak restarts from zero after unblock' else 'NOTICE BL19 FAIL' end;
select pg_temp.bk(10,'1') \g /dev/null
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000010';
select case when not app.guest_is_blocked('50000000-0000-0000-0000-000000000001')
  then 'NOTICE BL20 PASS one new strike after unblock does not re-block' else 'NOTICE BL20 FAIL' end;
-- Owner can unblock too (block Guest Two first).
select pg_temp.bk(21,'2') \g /dev/null
select pg_temp.bk(22,'2') \g /dev/null
select pg_temp.bk(23,'2') \g /dev/null
update reservations set status='no_show' where id in ('60000000-0000-0000-0000-000000000021','60000000-0000-0000-0000-000000000022','60000000-0000-0000-0000-000000000023');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
select case when public.unblock_guest('50000000-0000-0000-0000-000000000002','manager_discretion')->>'result' = 'ok'
  then 'NOTICE BL21 PASS owner unblocks' else 'NOTICE BL21 FAIL' end;
reset role;
select case when (select count(*) from audit_log where table_name='guest_blocks'
                   and changes::text ~* 'Guest One|Guest Two|\+9665') = 0
  then 'NOTICE BL22 PASS block audit rows carry codes only, no names or phones' else 'NOTICE BL22 FAIL' end;
-- Erasure removes block history with the guest.
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false) \g /dev/null
select public.erase_guest('50000000-0000-0000-0000-000000000002') \g /dev/null
reset role;
select case when not exists (select 1 from guest_blocks where guest_id='50000000-0000-0000-0000-000000000002')
             and not exists (select 1 from guest_attendance_events where guest_id='50000000-0000-0000-0000-000000000002')
  then 'NOTICE BL23 PASS erasure removes the guest''s strikes and blocks' else 'NOTICE BL23 FAIL' end;

-- P-7 (Rami): a mistaken third no-show, corrected, reverses the strike and lifts the automatic block.
insert into guests (id,org_id,full_name,phone_e164,created_at_restaurant_id) values
 ('50000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','Guest Three','+966500000003','20000000-0000-0000-0000-00000000000a');
select pg_temp.bk(31,'3') \g /dev/null
select pg_temp.bk(32,'3') \g /dev/null
select pg_temp.bk(33,'3') \g /dev/null
update reservations set status='no_show' where id in ('60000000-0000-0000-0000-000000000031','60000000-0000-0000-0000-000000000032');
update reservations set status='no_show' where id='60000000-0000-0000-0000-000000000033';
select 'BL24a blocked after the mistaken third no-show: ' || app.guest_is_blocked('50000000-0000-0000-0000-000000000003');
update reservations set status='confirmed' where id='60000000-0000-0000-0000-000000000033';
select case when not app.guest_is_blocked('50000000-0000-0000-0000-000000000003')
             and app.guest_strike_streak('50000000-0000-0000-0000-000000000003') = 2
             and (select reason_code = 'auto_strike_reversed' and actor_user_id is null from guest_blocks
                   where guest_id='50000000-0000-0000-0000-000000000003' order by id desc limit 1)
  then 'NOTICE BL24 PASS correcting the mistaken no-show reverses the strike and lifts the automatic block'
  else 'NOTICE BL24 FAIL' end;
select pg_temp.bk(34,'3') \g /dev/null
update reservations set status='cancelled', cancelled_by='guest' where id='60000000-0000-0000-0000-000000000034';
select case when app.guest_is_blocked('50000000-0000-0000-0000-000000000003')
  then 'NOTICE BL25 PASS the two remaining strikes still count: a real third strike re-blocks' else 'NOTICE BL25 FAIL' end;
update reservations set cancelled_by='restaurant' where id='60000000-0000-0000-0000-000000000034';
select case when not app.guest_is_blocked('50000000-0000-0000-0000-000000000003')
  then 'NOTICE BL26 PASS correcting who cancelled (guest -> restaurant) also reverses the strike' else 'NOTICE BL26 FAIL' end;
-- Each automatic reversal leaves an audit row (codes only).
select case when (select count(*) from audit_log where table_name='guest_blocks'
                   and changes->>'reason_code'='auto_strike_reversed') = 2
  then 'NOTICE BL27 PASS each automatic reversal is audited' else 'NOTICE BL27 FAIL' end;
