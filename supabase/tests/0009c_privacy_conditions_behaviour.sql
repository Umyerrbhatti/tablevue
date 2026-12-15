-- UNREVIEWED DRAFT. Behaviour tests for 20261207110000_privacy_conditions_c8122eb.sql (Tariq C-a..C-e) (local throwaway PG16 only).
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
-- 0009h: create_reservation books through create_staff_reservation, which needs an open service period.
insert into service_periods (restaurant_id,name,first_seating,last_seating,covers_cap_per_30) values
 ('20000000-0000-0000-0000-00000000000a','All day','00:00','23:59:59',100);
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',4,now(),'confirmed');
update restaurants set timezone = 'Asia/Riyadh' where id = '20000000-0000-0000-0000-00000000000a';
create temp table res (name text primary key, v jsonb);
grant all on res to authenticated, service_role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
insert into res values ('a', create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-pa-0001',
  p_full_name=>'Noura Saleh', p_phone_e164=>'+966551234567', p_guest_request=>'Severe peanut allergy please'));
insert into res values ('b', create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-pb-0001',
  p_full_name=>'Huda Saleh', p_phone_e164=>'+966551234568', p_guest_request=>'Window seat'));
reset role;
-- C-a
select 'P01 ' || case when (select count(*) from reservation_create_requests where request_hash ~ '^[0-9a-f]{64}$') = 2
                            and not exists (select 1 from reservation_create_requests where request_hash = md5(concat_ws('|',2)))
                      then 'PASS request_hash is a 64-hex HMAC, not md5' else 'FAIL hash' end;
select 'P02 ' || case when (select request_hash from reservation_create_requests where idempotency_key='key-pa-0001')
                            <> encode(extensions.digest(convert_to(concat_ws('|','20000000-0000-0000-0000-00000000000a','key-pa-0001'),'UTF8'),'sha256'),'hex')
                      then 'PASS hash is peppered (not a plain sha256 of the inputs)' else 'FAIL plain digest' end;
do $$ begin insert into reservation_create_requests (restaurant_id,idempotency_key,reservation_id,request_hash)
  values ('20000000-0000-0000-0000-00000000000a','key-pz-0001',(select (v->>'reservation_id')::uuid from res where name='b'),md5('x'));
  raise notice 'P03 FAIL md5-shaped hash accepted';
exception when check_violation then raise notice 'P03 PASS md5-shaped hash refused by CHECK'; end $$;
insert into reservation_create_requests (restaurant_id,idempotency_key,reservation_id,request_hash,created_at)
values ('20000000-0000-0000-0000-00000000000a','key-old-0001',(select (v->>'reservation_id')::uuid from res where name='b'),repeat('a',64), now() - interval '8 days');
create temp table p as select app.purge_reservation_create_requests() n;
select 'P04 ' || case when (select n from p) = 1 and not exists (select 1 from reservation_create_requests where idempotency_key='key-old-0001')
                            and exists (select 1 from reservation_create_requests where idempotency_key='key-pa-0001')
                      then 'PASS rows older than 7 days purged, recent kept' else 'FAIL 7-day purge' end;
create temp table er as select erase_guest((select guest_id from reservations where id=(select (v->>'reservation_id')::uuid from res where name='a')), 'test') x;
select 'P05 ' || case when not exists (select 1 from reservation_create_requests where idempotency_key='key-pa-0001')
                            and exists (select 1 from reservation_create_requests where idempotency_key='key-pb-0001')
                      then 'PASS erase_guest removes that guest''s retry rows only' else 'FAIL erasure coverage' end;
-- C-b
insert into message_override_log (restaurant_id,template_key,channel,client_health_hit,health_override,server_health_hit,outcome)
values ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',true,true,false,'queued'),
       ('20000000-0000-0000-0000-00000000000a','booking_confirmed','whatsapp',true,false,false,'client_health_hit');
do $$ begin update message_override_log set outcome = 'queued'; raise notice 'P06 FAIL update allowed';
exception when insufficient_privilege then raise notice 'P06 PASS override log refuses UPDATE'; end $$;
do $$ begin delete from message_override_log; raise notice 'P07 FAIL delete allowed';
exception when insufficient_privilege then raise notice 'P07 PASS override log refuses DELETE'; end $$;
do $$ begin truncate message_override_log; raise notice 'P08 FAIL truncate allowed';
exception when insufficient_privilege then raise notice 'P08 PASS override log refuses TRUNCATE (even the owner)'; end $$;
alter table message_override_log disable trigger message_override_log_append_only;
update message_override_log set created_at = now() - interval '13 months' where outcome = 'queued';
alter table message_override_log enable trigger message_override_log_append_only;
create temp table p2 as select app.purge_message_override_log() n;
select 'P09 ' || case when (select n from p2) = 1 and (select count(*) from message_override_log) = 1
                      then 'PASS 12-month purge removes only old rows' else 'FAIL 12-month purge' end;
-- C-c
insert into guests (id,org_id,full_name,phone_e164) values ('50000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','Sara Al-Harbi','+966500000001');
insert into consents (guest_id,purpose,granted,source) values ('50000000-0000-0000-0000-000000000002','service',true,'in_person');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status) values
 ('60000000-0000-0000-0000-000000000077','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000002',4,
  date_trunc('day', now() + interval '1 day') + interval '17 hours 30 minutes','confirmed');   -- 17:30 UTC = 20:30 Riyadh
create temp table o as select * from queue_guest_message('60000000-0000-0000-0000-000000000077','booking_confirmed','whatsapp','{"time":"03:00"}');
select 'P10 ' || case when (select params->>'time' from o) = '20:30'
                      then 'PASS time = starts_at in Asia/Riyadh (20:30), caller''s 03:00 ignored' else 'FAIL time ' || (select params::text from o) end;
create temp table o2 as select * from queue_guest_message('60000000-0000-0000-0000-000000000077','booking_confirmed','whatsapp','{"time":"8pm"}');
select 'P11 ' || case when (select params->>'time' from o2) = '20:30' then 'PASS a malformed caller time is simply replaced' else 'FAIL' end;
-- C-e
select 'P12 ' || case when (select (v->>'request_flagged')::boolean from res where name='a') = true
                            and (select (v->>'request_flagged')::boolean from res where name='b') = false
                      then 'PASS create_reservation returns request_flagged from the server matcher' else 'FAIL request_flagged' end;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false) \g /dev/null
select 'P13 ' || case when (create_reservation('20000000-0000-0000-0000-00000000000a',2,now()+interval '2 days','key-pc-0001',
                              p_full_name=>'Rana', p_guest_request=>'ح س ا س ي ة'))->>'request_flagged' = 'true'
                      then 'PASS request_flagged catches evasions (Arabic spaced letters)' else 'FAIL evasion' end;
reset role;
select 'P14 ' || case when not has_function_privilege('authenticated','app.purge_message_override_log()','execute')
                            and not has_function_privilege('authenticated','app.purge_reservation_create_requests()','execute')
                      then 'PASS purges not callable by clients' else 'FAIL purges exposed' end;
