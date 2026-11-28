\set ON_ERROR_STOP 1
\pset tuples_only on
\pset format unaligned
insert into auth.users (id) values ('00000000-0000-0000-0000-0000000000a3') on conflict do nothing;
insert into organizations (id,name,slug) values ('10000000-0000-0000-0000-000000000001','Kilo Group','kilo');
insert into restaurants (id,org_id,name,slug) values ('20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','Kilo Jeddah','kilo-jed');
insert into staff_profiles (id,org_id,user_id,display_name) values ('30000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-0000000000a3','Host A');
insert into staff_restaurant_access values ('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-00000000000a','10000000-0000-0000-0000-000000000001','host');
insert into guests (id,org_id,full_name) values ('50000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Ahmed Al-Rashidi');
insert into reservations (id,restaurant_id,guest_id,party_size,starts_at,status,guest_request) values
 ('60000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-00000000000a','50000000-0000-0000-0000-000000000001',2,now()+interval '1 day','confirmed','Severe peanut allergy, carries EpiPen');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a3',false);
update reservations set guest_request = 'Shellfish allergy too' where id='60000000-0000-0000-0000-000000000001';
insert into reservation_staff_notes (reservation_id, body) values ('60000000-0000-0000-0000-000000000001','Guest mentioned diabetes, no sugar');
update reservations set status='booked' where id='60000000-0000-0000-0000-000000000001';
reset role;
select 'AR01 audit rows written: ' || count(*) from audit_log where table_name in ('reservations','reservation_staff_notes');
select 'AR02 no health or free text in the audit log: ' || bool_and(changes::text !~* 'peanut|epipen|shellfish|diabetes|sugar') from audit_log;
select 'AR03 the change itself is still recorded: ' ||
  exists (select 1 from audit_log where table_name='reservations' and action='UPDATE' and changes->'guest_request'->>'changed' = 'true')
  || ', non-sensitive values kept: ' ||
  exists (select 1 from audit_log where table_name='reservations' and changes->'status'->>'new' = 'booked');
